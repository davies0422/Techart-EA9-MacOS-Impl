import Foundation
import IOKit
import IOKit.hid

/// Identifies an enumerated HID adapter on macOS.
public struct HidDeviceInfo: Equatable, Hashable, Sendable {
    public let registryID: UInt64
    public let productName: String

    public init(registryID: UInt64, productName: String) {
        self.registryID = registryID
        self.productName = productName
    }
}

/// High-level progress stages emitted while flashing an adapter.
public enum FlashStage: Equatable, Sendable {
    case lookingForAdapter
    case preparing(version: [UInt8])
    case writing
}

/// Abstraction over macOS HID enumeration and bootloader flashing for UI/ViewModel testability.
public protocol HidBackend: Sendable {
    func findDevices(vid: UInt16, pid: UInt16) throws -> [HidDeviceInfo]
    func checkBootloaderVersion(registryID: UInt64) throws -> [UInt8]
    func flash(
        image: Data,
        declaredVersion: [UInt8],
        onStage: @Sendable (FlashStage) -> Void,
        onProgress: @Sendable (Int) -> Void
    ) throws
    func readFlash(
        registryID: UInt64,
        start: Int,
        length: Int,
        onProgress: @Sendable (Int) -> Void
    ) throws -> Data
    func restoreBackup(
        registryID: UInt64,
        appPayload: Data,
        expectedBootloader: Data,
        declaredVersion: [UInt8],
        onStage: @Sendable (FlashStage) -> Void,
        onProgress: @Sendable (Int) -> Void
    ) throws
}

/// C-compatible input report callback registered with `IOHIDDeviceRegisterInputReportCallback`.
private func ioKitInputReportCallback(
    context: UnsafeMutableRawPointer?,
    result: IOReturn,
    sender: UnsafeMutableRawPointer?,
    type: IOHIDReportType,
    reportID: UInt32,
    report: UnsafeMutablePointer<UInt8>,
    reportLength: CFIndex
) {
    guard result == kIOReturnSuccess, let context, reportLength > 0 else {
        return
    }
    let state = Unmanaged<IOKitHidDevice.RunLoopContext>.fromOpaque(context).takeUnretainedValue()
    let buffer = UnsafeBufferPointer(start: report, count: Int(reportLength))
    let payload = IOKitHidDevice.normalizeInputReport(reportID: reportID, bytes: buffer)
    state.enqueue(payload)
}

/// Native macOS `IOKit.hid` transport implementing `ReportChannel` for unnumbered 64-byte HID reports.
///
/// On macOS, `IOHIDDeviceSetReport` for unnumbered reports (`reportID == 0`) takes the bare
/// 64-byte payload with NO leading `0x00` report ID byte.
public final class IOKitHidDevice: ReportChannel {
    fileprivate final class RunLoopContext {
        let device: IOHIDDevice
        let inputBuffer: UnsafeMutablePointer<UInt8>
        let bufferSize: Int

        private let lock = NSLock()
        private var queue: [Data] = []
        private let semaphore = DispatchSemaphore(value: 0)
        private let readySemaphore = DispatchSemaphore(value: 0)
        private let stoppedSemaphore = DispatchSemaphore(value: 0)

        private var runLoop: CFRunLoop?
        private var stopRequested = false
        private var closed = false

        init(device: IOHIDDevice, bufferSize: Int) {
            self.device = device
            self.bufferSize = bufferSize
            self.inputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
            self.inputBuffer.initialize(repeating: 0, count: bufferSize)
        }

        deinit {
            inputBuffer.deinitialize(count: bufferSize)
            inputBuffer.deallocate()
        }

        var isClosed: Bool {
            lock.lock()
            defer { lock.unlock() }
            return closed
        }

        var isStopRequested: Bool {
            lock.lock()
            defer { lock.unlock() }
            return stopRequested
        }

        func startRunLoopThread() {
            let thread = Thread { [self] in
                let rl = CFRunLoopGetCurrent()!
                var sourceContext = CFRunLoopSourceContext()
                let sentinel = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &sourceContext)
                if let sentinel {
                    CFRunLoopAddSource(rl, sentinel, .defaultMode)
                }

                self.lock.lock()
                self.runLoop = rl
                self.lock.unlock()

                let ctxPtr = Unmanaged.passUnretained(self).toOpaque()
                IOHIDDeviceScheduleWithRunLoop(
                    self.device,
                    rl,
                    CFRunLoopMode.defaultMode.rawValue
                )
                IOHIDDeviceRegisterInputReportCallback(
                    self.device,
                    self.inputBuffer,
                    CFIndex(self.bufferSize),
                    ioKitInputReportCallback,
                    ctxPtr
                )

                self.readySemaphore.signal()

                while !self.isStopRequested {
                    CFRunLoopRunInMode(.defaultMode, 0.25, false)
                }

                IOHIDDeviceRegisterInputReportCallback(
                    self.device,
                    self.inputBuffer,
                    CFIndex(self.bufferSize),
                    nil,
                    nil
                )
                IOHIDDeviceUnscheduleFromRunLoop(
                    self.device,
                    rl,
                    CFRunLoopMode.defaultMode.rawValue
                )
                if let sentinel {
                    CFRunLoopRemoveSource(rl, sentinel, .defaultMode)
                    CFRunLoopSourceInvalidate(sentinel)
                }

                self.stoppedSemaphore.signal()
            }
            thread.name = "EA9.IOKitHidDevice.RunLoop"
            thread.start()
            readySemaphore.wait()
        }

        func enqueue(_ payload: Data) {
            lock.lock()
            let shouldSignal = !closed
            if shouldSignal {
                queue.append(payload)
            }
            lock.unlock()
            if shouldSignal {
                semaphore.signal()
            }
        }

        func drainIncoming() {
            lock.lock()
            let dropped = queue.count
            queue.removeAll()
            lock.unlock()
            for _ in 0..<dropped {
                _ = semaphore.wait(timeout: .now())
            }
        }

        func receive(timeoutMs: Int) throws -> Data? {
            let deadline = DispatchTime.now() + .milliseconds(max(0, timeoutMs))
            while true {
                lock.lock()
                if !queue.isEmpty {
                    let report = queue.removeFirst()
                    lock.unlock()
                    _ = semaphore.wait(timeout: .now())
                    return report
                }
                if closed {
                    lock.unlock()
                    throw FlasherError.deviceClosed
                }
                lock.unlock()

                if semaphore.wait(timeout: deadline) == .timedOut {
                    lock.lock()
                    if !queue.isEmpty {
                        let report = queue.removeFirst()
                        lock.unlock()
                        _ = semaphore.wait(timeout: .now())
                        return report
                    }
                    if closed {
                        lock.unlock()
                        throw FlasherError.deviceClosed
                    }
                    lock.unlock()
                    return nil
                }
            }
        }

        func close() {
            lock.lock()
            if closed {
                lock.unlock()
                return
            }
            closed = true
            stopRequested = true
            let rl = runLoop
            lock.unlock()

            // Wake any thread blocked in receive(timeoutMs:).
            semaphore.signal()

            if let rl {
                CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) {
                    CFRunLoopStop(rl)
                }
                CFRunLoopStop(rl)
                CFRunLoopWakeUp(rl)
                if CFRunLoopGetCurrent() !== rl {
                    stoppedSemaphore.wait()
                }
            }

            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
    }

    private let context: RunLoopContext

    /// Opens the HID device identified by `registryID` from the IORegistry.
    public static func open(registryID: UInt64) throws -> IOKitHidDevice {
        guard let matching = IORegistryEntryIDMatching(registryID) else {
            throw FlasherError.deviceNotFound
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else {
            throw FlasherError.deviceNotFound
        }
        defer { IOObjectRelease(service) }

        guard let device = IOHIDDeviceCreate(kCFAllocatorDefault, service) else {
            throw FlasherError.deviceNotFound
        }
        return try IOKitHidDevice(device: device)
    }

    /// Opens an already-created `IOHIDDevice`, allocates its input report buffer, and starts
    /// its background run-loop thread to receive asynchronous input reports.
    public init(device: IOHIDDevice) throws {
        let openResult = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard openResult == kIOReturnSuccess else {
            throw FlasherError.openFailed(code: openResult)
        }

        let maxInput = (IOHIDDeviceGetProperty(device, kIOHIDMaxInputReportSizeKey as CFString) as? Int)
            ?? Flasher.reportLength
        let bufferSize = max(Flasher.reportLength, maxInput)

        let ctx = RunLoopContext(device: device, bufferSize: bufferSize)
        self.context = ctx
        ctx.startRunLoopThread()
    }

    deinit {
        close()
    }

    public func drainIncoming() {
        context.drainIncoming()
    }

    public func send(_ payload: Data) throws {
        guard !context.isClosed else {
            throw FlasherError.deviceClosed
        }
        let buf = try Self.buildOutputReport(payload)
        let result = buf.withUnsafeBufferPointer { ptr -> IOReturn in
            guard let base = ptr.baseAddress else {
                return kIOReturnBadArgument
            }
            // Bare 64-byte payload with NO leading 0x00 report ID byte.
            return IOHIDDeviceSetReport(
                context.device,
                kIOHIDReportTypeOutput,
                CFIndex(0),
                base,
                CFIndex(Flasher.reportLength)
            )
        }
        guard result == kIOReturnSuccess else {
            throw FlasherError.writeFailed(code: result)
        }
    }

    public func receive(timeoutMs: Int) throws -> Data? {
        try context.receive(timeoutMs: timeoutMs)
    }

    public func close() {
        context.close()
    }

    internal static func buildOutputReport(_ payload: Data) throws -> [UInt8] {
        guard payload.count <= Flasher.reportLength else {
            throw FlasherError.payloadTooLong(length: payload.count, max: Flasher.reportLength)
        }
        var buf = [UInt8](repeating: 0, count: Flasher.reportLength)
        if !payload.isEmpty {
            payload.copyBytes(to: &buf, count: payload.count)
        }
        return buf
    }

    internal static func normalizeInputReport(
        reportID: UInt32,
        bytes: UnsafeBufferPointer<UInt8>
    ) -> Data {
        var out = Data(count: Flasher.reportLength)
        let count = bytes.count
        if count == Flasher.reportLength + 1 && reportID == 0 {
            for i in 0..<Flasher.reportLength {
                out[i] = bytes[i + 1]
            }
        } else {
            let copyCount = min(Flasher.reportLength, count)
            for i in 0..<copyCount {
                out[i] = bytes[i]
            }
        }
        return out
    }
}

/// Production macOS `IOKit.hid` implementation of `HidBackend`.
public final class IOKitHidBackend: HidBackend {
    public init() {}

    public func findDevices(vid: UInt16, pid: UInt16) throws -> [HidDeviceInfo] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [String: Any] = [
            kIOHIDVendorIDKey: Int(vid),
            kIOHIDProductIDKey: Int(pid)
        ]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)

        let openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        guard openResult == kIOReturnSuccess else {
            throw FlasherError.managerOpenFailed(code: openResult)
        }
        defer {
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }

        guard let cfSet = IOHIDManagerCopyDevices(manager) else {
            return []
        }

        let devices = Self.extractDevices(from: cfSet)
        var results: [HidDeviceInfo] = []
        results.reserveCapacity(devices.count)

        for device in devices {
            let service = IOHIDDeviceGetService(device)
            var registryID: UInt64 = 0
            if service != IO_OBJECT_NULL {
                let kr = IORegistryEntryGetRegistryEntryID(service, &registryID)
                if kr != KERN_SUCCESS {
                    continue
                }
            } else {
                continue
            }
            let productName = (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String) ?? ""
            results.append(HidDeviceInfo(registryID: registryID, productName: productName))
        }

        results.sort { $0.registryID < $1.registryID }
        return results
    }

    public func checkBootloaderVersion(registryID: UInt64) throws -> [UInt8] {
        try checkBootloaderVersion(registryID: registryID, logger: nil)
    }

    public func checkBootloaderVersion(
        registryID: UInt64,
        logger: (@Sendable (String) -> Void)?
    ) throws -> [UInt8] {
        let dev = try IOKitHidDevice.open(registryID: registryID)
        defer { dev.close() }
        return try Flasher(channel: dev, logger: logger).check()
    }

    public func flash(
        image: Data,
        declaredVersion: [UInt8],
        onStage: @Sendable (FlashStage) -> Void,
        onProgress: @Sendable (Int) -> Void
    ) throws {
        onStage(.lookingForAdapter)
        let devices = try findDevices(vid: Flasher.vid, pid: Flasher.pid)
        guard let first = devices.first else {
            throw FlasherError.deviceNotFound
        }

        let dev = try IOKitHidDevice.open(registryID: first.registryID)
        defer { dev.close() }

        let flasher = Flasher(channel: dev)
        let bootloaderVersion = try flasher.check()
        onStage(.preparing(version: bootloaderVersion))
        try flasher.start(version: declaredVersion)
        onStage(.writing)

        var lastPercent = -1
        try withoutActuallyEscaping(onProgress) { reportProgress in
            try flasher.write(image: image) { sent, total in
                let pct = min(100, sent * 100 / total)
                if pct != lastPercent {
                    lastPercent = pct
                    reportProgress(pct)
                }
            }
        }
    }

    public func readFlash(
        registryID: UInt64,
        start: Int,
        length: Int,
        onProgress: @Sendable (Int) -> Void
    ) throws -> Data {
        let dev = try IOKitHidDevice.open(registryID: registryID)
        defer { dev.close() }
        return try withoutActuallyEscaping(onProgress) { reportProgress in
            try Flasher(channel: dev).readRange(start: start, length: length, onProgress: reportProgress)
        }
    }

    public func restoreBackup(
        registryID: UInt64,
        appPayload: Data,
        expectedBootloader: Data,
        declaredVersion: [UInt8],
        onStage: @Sendable (FlashStage) -> Void,
        onProgress: @Sendable (Int) -> Void
    ) throws {
        let dev = try IOKitHidDevice.open(registryID: registryID)
        defer { dev.close() }
        try withoutActuallyEscaping(onStage) { reportStage in
            try withoutActuallyEscaping(onProgress) { reportProgress in
                try Flasher(channel: dev).restoreApplication(
                    payload: appPayload,
                    declaredVersion: declaredVersion,
                    expectedBootloader: expectedBootloader,
                    onStage: reportStage,
                    onProgress: reportProgress
                )
            }
        }
    }

    private static func extractDevices(from cfSet: CFSet) -> [IOHIDDevice] {
        let count = CFSetGetCount(cfSet)
        guard count > 0 else {
            return []
        }
        let values = UnsafeMutablePointer<UnsafeRawPointer?>.allocate(capacity: count)
        defer { values.deallocate() }
        CFSetGetValues(cfSet, values)

        var devices: [IOHIDDevice] = []
        devices.reserveCapacity(count)
        for i in 0..<count {
            if let raw = values[i] {
                let device = Unmanaged<IOHIDDevice>.fromOpaque(raw).takeUnretainedValue()
                devices.append(device)
            }
        }
        return devices
    }
}
