import EA9Core
import Foundation
import XCTest

private final class MockHidBackend: HidBackend, @unchecked Sendable {
    private let lock = NSLock()

    private var _devices: [HidDeviceInfo] = []
    private var _findError: Error?
    private var _findCallCount = 0
    private var _findHandler: (() throws -> [HidDeviceInfo])?
    private var _checkVersion: [UInt8] = [1, 8, 0]
    private var _checkError: Error?
    private var _checkCallCount = 0
    private var _checkedRegistryIDs: [UInt64] = []
    private var _flashError: Error?
    private var _flashedImages: [Data] = []
    private var _flashedVersions: [[UInt8]] = []
    private var _flashHandler: ((Data, [UInt8], @Sendable (FlashStage) -> Void, @Sendable (Int) -> Void) throws -> Void)?
    private var _readFlashData: Data?
    private var _readFlashError: Error?
    private var _restoredPayloads: [(payload: Data, bootloader: Data, version: [UInt8])] = []
    private var _restoreError: Error?

    var devices: [HidDeviceInfo] {
        get { lock.withLock { _devices } }
        set { lock.withLock { _devices = newValue } }
    }

    var findError: Error? {
        get { lock.withLock { _findError } }
        set { lock.withLock { _findError = newValue } }
    }

    var findCallCount: Int {
        lock.withLock { _findCallCount }
    }

    var findHandler: (() throws -> [HidDeviceInfo])? {
        get { lock.withLock { _findHandler } }
        set { lock.withLock { _findHandler = newValue } }
    }

    var checkVersion: [UInt8] {
        get { lock.withLock { _checkVersion } }
        set { lock.withLock { _checkVersion = newValue } }
    }

    var checkError: Error? {
        get { lock.withLock { _checkError } }
        set { lock.withLock { _checkError = newValue } }
    }

    var checkCallCount: Int {
        lock.withLock { _checkCallCount }
    }

    var checkedRegistryIDs: [UInt64] {
        lock.withLock { _checkedRegistryIDs }
    }

    var flashError: Error? {
        get { lock.withLock { _flashError } }
        set { lock.withLock { _flashError = newValue } }
    }

    var flashedImages: [Data] {
        lock.withLock { _flashedImages }
    }

    var flashedVersions: [[UInt8]] {
        lock.withLock { _flashedVersions }
    }

    var flashHandler: ((Data, [UInt8], @Sendable (FlashStage) -> Void, @Sendable (Int) -> Void) throws -> Void)? {
        get { lock.withLock { _flashHandler } }
        set { lock.withLock { _flashHandler = newValue } }
    }

    var readFlashData: Data? {
        get { lock.withLock { _readFlashData } }
        set { lock.withLock { _readFlashData = newValue } }
    }

    var readFlashError: Error? {
        get { lock.withLock { _readFlashError } }
        set { lock.withLock { _readFlashError = newValue } }
    }

    var restoredPayloads: [(payload: Data, bootloader: Data, version: [UInt8])] {
        lock.withLock { _restoredPayloads }
    }

    var restoreError: Error? {
        get { lock.withLock { _restoreError } }
        set { lock.withLock { _restoreError = newValue } }
    }

    func findDevices(vid: UInt16, pid: UInt16) throws -> [HidDeviceInfo] {
        let handler = lock.withLock { () -> (() throws -> [HidDeviceInfo])? in
            _findCallCount += 1
            return _findHandler
        }
        if let handler {
            return try handler()
        }
        return try lock.withLock {
            if let err = _findError {
                throw err
            }
            return _devices
        }
    }

    func checkBootloaderVersion(registryID: UInt64) throws -> [UInt8] {
        try lock.withLock {
            _checkCallCount += 1
            _checkedRegistryIDs.append(registryID)
            if let err = _checkError {
                throw err
            }
            return _checkVersion
        }
    }

    func flash(
        image: Data,
        declaredVersion: [UInt8],
        onStage: @Sendable (FlashStage) -> Void,
        onProgress: @Sendable (Int) -> Void
    ) throws {
        let handler = lock.withLock { () -> ((Data, [UInt8], @Sendable (FlashStage) -> Void, @Sendable (Int) -> Void) throws -> Void)? in
            _flashedImages.append(image)
            _flashedVersions.append(declaredVersion)
            return _flashHandler
        }

        if let handler {
            try handler(image, declaredVersion, onStage, onProgress)
            return
        }

        let err = lock.withLock { _flashError }
        onStage(.lookingForAdapter)
        if let err {
            throw err
        }
        onStage(.preparing(version: checkVersion))
        onStage(.writing)
        onProgress(50)
        onProgress(100)
    }

    func readFlash(
        registryID: UInt64,
        start: Int,
        length: Int,
        onProgress: @Sendable (Int) -> Void
    ) throws -> Data {
        let (err, data) = lock.withLock { (_readFlashError, _readFlashData) }
        if let err { throw err }
        onProgress(100)
        if let data {
            return Data(data[start..<(start + length)])
        }
        return Data(count: length)
    }

    func restoreBackup(
        registryID: UInt64,
        appPayload: Data,
        expectedBootloader: Data,
        declaredVersion: [UInt8],
        onStage: @Sendable (FlashStage) -> Void,
        onProgress: @Sendable (Int) -> Void
    ) throws {
        let err = lock.withLock { () -> Error? in
            _restoredPayloads.append((appPayload, expectedBootloader, declaredVersion))
            return _restoreError
        }
        onStage(.lookingForAdapter)
        if let err { throw err }
        onStage(.preparing(version: declaredVersion))
        onStage(.writing)
        onProgress(100)
    }
}

@MainActor
final class UpdaterViewModelTests: XCTestCase {
    private var previousChinese = false

    override func setUp() {
        super.setUp()
        previousChinese = Strings.isChinese
        Strings.isChinese = false
    }

    override func tearDown() {
        Strings.isChinese = previousChinese
        super.tearDown()
    }

    private func makeSyntheticFirmware() throws -> Firmware {
        var entries = (0..<LensConfig.slotCount).map { _ in
            LensFormEntry(focal: "", name: "", xpd10: 0)
        }
        entries[0] = LensFormEntry(focal: "50", name: "Initial Lens", xpd10: 450)
        let cfg = try LensConfig.fromForm(hwVersion: 2, entries: entries).get()
        let block = try cfg.encode()
        var image = Data((0..<8192).map { UInt8(($0 &* 31 &+ 7) & 0xFF) })
        image.replaceSubrange(0x1000..<(0x1000 + block.count), with: block)
        return try Firmware(image: image)
    }

    private func makeViewModel(
        firmware: Firmware? = nil,
        firmwareError: String? = nil,
        hidBackend: MockHidBackend = MockHidBackend(),
        initialChinese: Bool = false,
        changelogLoader: @escaping (Bool) throws -> String = { zh in
            zh ? "中文更新说明" : "English release notes"
        }
    ) -> UpdaterViewModel {
        UpdaterViewModel(
            firmware: firmware,
            firmwareError: firmwareError,
            changelogLoader: changelogLoader,
            hidBackend: hidBackend,
            initialChinese: initialChinese
        )
    }

    func testDamagedFirmwareDisablesInputsAndWrite() async {
        let backend = MockHidBackend()
        backend.devices = [HidDeviceInfo(registryID: 100, productName: "EA9")]

        let vm = makeViewModel(firmware: nil, firmwareError: "missing", hidBackend: backend, initialChinese: false)

        XCTAssertFalse(vm.inputsEnabled)
        XCTAssertFalse(vm.canWrite)
        XCTAssertTrue(vm.statusIsProblem)
        XCTAssertEqual(vm.statusText, Strings.damaged("missing"))

        // Polling must remain inactive when firmware is damaged.
        await vm.pollOnce()
        XCTAssertEqual(backend.checkCallCount, 0)
        XCTAssertFalse(vm.canWrite)
    }

    func testPollConnectsChecksOnceAndUnplugResets() async throws {
        let fw = try makeSyntheticFirmware()
        let backend = MockHidBackend()
        backend.devices = [HidDeviceInfo(registryID: 100, productName: "EA9")]
        backend.checkVersion = [1, 8, 0]

        let vm = makeViewModel(firmware: fw, hidBackend: backend, initialChinese: false)

        // First poll with device ID 100 calls checkBootloaderVersion once and enables write.
        await vm.pollOnce()
        XCTAssertEqual(backend.checkCallCount, 1)
        XCTAssertEqual(backend.checkedRegistryIDs, [100])
        XCTAssertTrue(vm.canWrite)
        XCTAssertEqual(vm.deviceText, "Connected, bootloader version 1.8.0")
        XCTAssertEqual(vm.statusText, Strings.readyToWrite(version: Firmware.declaredVersion))
        XCTAssertFalse(vm.statusIsProblem)

        // Second poll with the same ID 100 does NOT re-call checkBootloaderVersion.
        await vm.pollOnce()
        XCTAssertEqual(backend.checkCallCount, 1)
        XCTAssertTrue(vm.canWrite)

        // Third poll with empty list resets to Not connected and disables write.
        backend.devices = []
        await vm.pollOnce()
        XCTAssertEqual(backend.checkCallCount, 1)
        XCTAssertFalse(vm.canWrite)
        XCTAssertEqual(vm.deviceText, "Not connected")
        XCTAssertEqual(vm.statusText, Strings.pleaseConnect)
        XCTAssertTrue(vm.statusIsProblem)
    }

    func testWriteSuccessLocksUntilUnplugAndReplug() async throws {
        let fw = try makeSyntheticFirmware()
        let backend = MockHidBackend()
        backend.devices = [HidDeviceInfo(registryID: 100, productName: "EA9")]
        backend.checkVersion = [2, 3, 0]

        let vm = makeViewModel(firmware: fw, hidBackend: backend, initialChinese: false)
        await vm.pollOnce()
        XCTAssertTrue(vm.canWrite)

        // Configure a valid lens in row 0 (f2.5) and request write.
        vm.onSlotFocalChanged(index: 0, "35")
        vm.slotNames[0] = "Summicron 35"
        vm.requestWrite()

        let pending = try XCTUnwrap(vm.pendingConfirmation)
        XCTAssertEqual(pending.config.slots[0].focalMm, 35)
        XCTAssertEqual(pending.config.slots[0].xpd10, 350)
        XCTAssertEqual(pending.config.slots[0].name, "Summicron 35")

        // Confirm write -> flashes patched image, sets progress == 1.0, locks write.
        await vm.confirmWrite()
        XCTAssertNil(vm.pendingConfirmation)
        XCTAssertEqual(backend.flashedImages.count, 1)
        XCTAssertEqual(backend.flashedImages[0], pending.patchedImage)
        XCTAssertEqual(backend.flashedVersions, [Firmware.declaredVersion])
        XCTAssertEqual(vm.progress, 1.0, accuracy: 1e-9)
        XCTAssertFalse(vm.canWrite)
        XCTAssertFalse(vm.isBusy)
        XCTAssertTrue(vm.inputsEnabled)
        XCTAssertEqual(vm.deviceText, Strings.firmwareWritten)
        XCTAssertEqual(vm.statusText, Strings.done)
        XCTAssertFalse(vm.statusIsProblem)
        XCTAssertEqual(vm.activeAlert, .info(Strings.success))

        // Next poll with same ID 100 keeps canWrite == false and does not re-check.
        await vm.pollOnce()
        XCTAssertFalse(vm.canWrite)
        XCTAssertEqual(vm.deviceText, Strings.firmwareWritten)
        XCTAssertEqual(backend.checkCallCount, 1)

        // Unplug then replug with new ID 101 re-checks and re-enables canWrite.
        backend.devices = []
        await vm.pollOnce()
        XCTAssertFalse(vm.canWrite)
        XCTAssertEqual(vm.deviceText, Strings.notConnected)

        backend.devices = [HidDeviceInfo(registryID: 101, productName: "EA9")]
        backend.checkVersion = [2, 5, 0]
        await vm.pollOnce()
        XCTAssertEqual(backend.checkCallCount, 2)
        XCTAssertEqual(backend.checkedRegistryIDs, [100, 101])
        XCTAssertTrue(vm.canWrite)
        XCTAssertEqual(vm.deviceText, "Connected, bootloader version 2.5.0")
    }

    func testWriteFailureReEnablesPollOnNextTick() async throws {
        let fw = try makeSyntheticFirmware()
        let backend = MockHidBackend()
        backend.devices = [HidDeviceInfo(registryID: 100, productName: "EA9")]
        backend.checkVersion = [1, 8, 0]

        let vm = makeViewModel(firmware: fw, hidBackend: backend, initialChinese: false)
        await vm.pollOnce()
        XCTAssertTrue(vm.canWrite)

        vm.onSlotFocalChanged(index: 0, "50")
        vm.requestWrite()
        XCTAssertNotNil(vm.pendingConfirmation)

        let writeErr = FlasherError.writeTimeout(sent: 128, total: 1024)
        backend.flashError = writeErr
        await vm.confirmWrite()

        XCTAssertFalse(vm.isBusy)
        XCTAssertFalse(vm.canWrite)
        XCTAssertTrue(vm.statusIsProblem)
        XCTAssertEqual(vm.statusText, Strings.failed(writeErr.localizedDescription))
        XCTAssertEqual(vm.activeAlert, .error(Strings.writeFailed(writeErr.localizedDescription)))

        // Next poll with the SAME ID 100 re-checks the device because seenDevice was cleared.
        backend.flashError = nil
        await vm.pollOnce()
        XCTAssertEqual(backend.checkCallCount, 2)
        XCTAssertTrue(vm.canWrite)
    }

    func testWriteFailureDeviceNotFoundUsesLocalizedStringsNotFound() async throws {
        let fw = try makeSyntheticFirmware()
        let backend = MockHidBackend()
        backend.devices = [HidDeviceInfo(registryID: 100, productName: "EA9")]

        let vm = makeViewModel(firmware: fw, hidBackend: backend, initialChinese: true)
        await vm.pollOnce()
        vm.onSlotFocalChanged(index: 0, "50")
        vm.requestWrite()

        backend.flashError = FlasherError.deviceNotFound
        await vm.confirmWrite()

        XCTAssertEqual(vm.statusText, Strings.failed(Strings.notFound))
        XCTAssertEqual(vm.activeAlert, .error(Strings.writeFailed(Strings.notFound)))
        XCTAssertTrue(vm.statusText.contains("未找到转接环"))
    }

    func testSanitizeFocalAndAutoXpd() throws {
        let fw = try makeSyntheticFirmware()
        let vm = makeViewModel(firmware: fw, initialChinese: false)

        // Default slotXpds should be 450 (45 mm).
        XCTAssertEqual(vm.slotXpds, Array(repeating: 450, count: LensConfig.slotCount))

        // Start from a non-default XPD so autoXpd change is observable.
        vm.slotXpds[0] = 700
        vm.onSlotFocalChanged(index: 0, "50mm")
        XCTAssertEqual(vm.slotFocals[0], "50")
        XCTAssertEqual(vm.slotXpds[0], 450)

        // Full-width digits must be stripped to empty string.
        vm.onSlotFocalChanged(index: 1, "５０")
        XCTAssertEqual(vm.slotFocals[1], "")

        // Max 4 ASCII digits.
        XCTAssertEqual(vm.sanitizeFocal("123456"), "1234")
        XCTAssertEqual(vm.sanitizeFocal("a35b"), "35")

        // Switching language preserves typed inputs and updates releaseNotes + statusText.
        vm.slotNames[0] = "Summicron 50"
        XCTAssertEqual(vm.releaseNotes, "English release notes")
        XCTAssertEqual(vm.statusText, "Looking for the adapter...")

        vm.isChinese = true
        XCTAssertEqual(vm.slotFocals[0], "50")
        XCTAssertEqual(vm.slotNames[0], "Summicron 50")
        XCTAssertEqual(vm.slotXpds[0], 450)
        XCTAssertEqual(vm.releaseNotes, "中文更新说明")
        XCTAssertEqual(vm.statusText, "正在查找转接环…")
    }

    func testCannotCloseWindowWhileBusy() async throws {
        let fw = try makeSyntheticFirmware()
        let backend = MockHidBackend()
        backend.devices = [HidDeviceInfo(registryID: 100, productName: "EA9")]

        let flashStarted = DispatchSemaphore(value: 0)
        let allowFlashFinish = DispatchSemaphore(value: 0)
        backend.flashHandler = { _, _, onStage, onProgress in
            onStage(.writing)
            onProgress(25)
            flashStarted.signal()
            allowFlashFinish.wait()
            onProgress(100)
        }

        let vm = makeViewModel(firmware: fw, hidBackend: backend, initialChinese: false)
        await vm.pollOnce()
        XCTAssertTrue(vm.canCloseWindow())

        vm.onSlotFocalChanged(index: 0, "50")
        vm.requestWrite()
        XCTAssertNotNil(vm.pendingConfirmation)

        let writeTask = Task {
            await vm.confirmWrite()
        }

        // Wait off-main-actor until flash is actively running so isBusy == true.
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                flashStarted.wait()
                continuation.resume()
            }
        }

        XCTAssertTrue(vm.isBusy)
        XCTAssertFalse(vm.canCloseWindow())
        XCTAssertEqual(vm.activeAlert, .warning(Strings.pleaseWait))

        allowFlashFinish.signal()
        await writeTask.value

        XCTAssertFalse(vm.isBusy)
        XCTAssertTrue(vm.canCloseWindow())
    }

    func testValidationWarningForNonAsciiNameAndUnresponsiveAdapter() async throws {
        let fw = try makeSyntheticFirmware()
        let backend = MockHidBackend()
        backend.devices = [HidDeviceInfo(registryID: 200, productName: "EA9")]
        backend.checkError = FlasherError.noReply

        let vm = makeViewModel(firmware: fw, hidBackend: backend, initialChinese: false)
        await vm.pollOnce()
        XCTAssertFalse(vm.canWrite)
        XCTAssertEqual(vm.deviceText, Strings.notResponding)
        XCTAssertEqual(vm.statusText, Strings.noAnswer(FlasherError.noReply.localizedDescription))
        XCTAssertTrue(vm.statusIsProblem)

        // Slot focal "0" keeps slot inactive (name & XPD hidden).
        vm.onSlotFocalChanged(index: 0, "0")
        XCTAssertFalse(vm.isSlotActive(0))

        // Non-ASCII lens name produces localized warning alert and does not confirm.
        vm.onSlotFocalChanged(index: 0, "50")
        XCTAssertTrue(vm.isSlotActive(0))
        vm.slotNames[0] = "徕卡50"
        vm.requestWrite()

        XCTAssertNil(vm.pendingConfirmation)
        XCTAssertEqual(vm.activeAlert, .warning(Strings.nameAscii(where: Strings.inSlot("f2.5"))))
    }

    func testAlertDismissalBeforeBeginConfirmedWriteStillFlashes() async throws {
        let fw = try makeSyntheticFirmware()
        let backend = MockHidBackend()
        backend.devices = [HidDeviceInfo(registryID: 100, productName: "EA9")]
        backend.checkVersion = [2, 3, 0]

        let vm = makeViewModel(firmware: fw, hidBackend: backend, initialChinese: false)
        await vm.pollOnce()
        vm.onSlotFocalChanged(index: 0, "50")

        // 1. Cancel without confirming must not flash.
        vm.requestWrite()
        XCTAssertNotNil(vm.pendingConfirmation)
        vm.cancelPendingWrite()
        XCTAssertNil(vm.pendingConfirmation)
        await vm.confirmWrite()
        XCTAssertTrue(backend.flashedImages.isEmpty)

        // 2. SwiftUI alert dismissal (isPresented = false -> cancelPendingWrite) before OK action runs.
        vm.requestWrite()
        let pending = try XCTUnwrap(vm.pendingConfirmation)
        vm.cancelPendingWrite()
        XCTAssertNil(vm.pendingConfirmation)

        let task = try XCTUnwrap(vm.beginConfirmedWrite(pending))
        XCTAssertTrue(vm.isBusy)
        XCTAssertFalse(vm.canWrite)
        XCTAssertFalse(vm.inputsEnabled)

        await task.value
        XCTAssertEqual(backend.flashedImages, [pending.patchedImage])
        XCTAssertEqual(vm.progress, 1.0, accuracy: 1e-9)
        XCTAssertEqual(vm.deviceText, Strings.firmwareWritten)
        XCTAssertEqual(vm.statusText, Strings.done)
        XCTAssertEqual(vm.activeAlert, .info(Strings.success))

        // 3. Replug and test the opposite order: OK claims pendingConfirmation before dismissal callback fires.
        backend.devices = []
        await vm.pollOnce()
        backend.devices = [HidDeviceInfo(registryID: 101, productName: "EA9")]
        await vm.pollOnce()

        vm.requestWrite()
        let secondPending = try XCTUnwrap(vm.pendingConfirmation)
        let secondTask = try XCTUnwrap(vm.beginConfirmedWrite(secondPending))
        XCTAssertNil(vm.pendingConfirmation)
        XCTAssertTrue(vm.isBusy)
        vm.cancelPendingWrite() // Late dismissal callback must be a no-op.

        await secondTask.value
        XCTAssertEqual(backend.flashedImages.count, 2)
        XCTAssertEqual(backend.flashedImages[1], secondPending.patchedImage)
    }

    func testManualXpdPreservedWhenSanitizedFocalUnchanged() throws {
        let fw = try makeSyntheticFirmware()
        let vm = makeViewModel(firmware: fw, initialChinese: false)

        // Set slot 0 to "50", override XPD to 72.5 mm (725).
        vm.onSlotFocalChanged(index: 0, "50")
        XCTAssertEqual(vm.slotFocals[0], "50")
        XCTAssertEqual(vm.slotXpds[0], 450)
        vm.slotXpds[0] = 725

        vm.onSlotFocalChanged(index: 0, "50mm")
        XCTAssertEqual(vm.slotFocals[0], "50")
        XCTAssertEqual(vm.slotXpds[0], 725)

        vm.onSlotFocalChanged(index: 0, "50")
        XCTAssertEqual(vm.slotFocals[0], "50")
        XCTAssertEqual(vm.slotXpds[0], 725)

        // Genuine focal change updates slot XPD automatically.
        vm.onSlotFocalChanged(index: 0, "90")
        XCTAssertEqual(vm.slotFocals[0], "90")
        XCTAssertEqual(vm.slotXpds[0], 600)
    }

    func testViewModelDeallocatesAfterStartPollingWithoutStopPolling() async throws {
        let fw = try makeSyntheticFirmware()
        let backend = MockHidBackend()
        let firstPollRan = DispatchSemaphore(value: 0)
        backend.findHandler = {
            firstPollRan.signal()
            return []
        }

        weak var weakVM: UpdaterViewModel?
        do {
            let vm = makeViewModel(firmware: fw, hidBackend: backend, initialChinese: false)
            weakVM = vm
            vm.startPolling()

            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    firstPollRan.wait()
                    continuation.resume()
                }
            }
            // Allow pollOnce() to finish and the polling loop to suspend at Task.sleep.
            try await Task.sleep(nanoseconds: 50_000_000)
            // Intentionally do NOT call vm.stopPolling().
        }

        // Wait briefly for any MainActor cleanup; weakVM must deallocate with no retain cycle.
        for _ in 0..<20 where weakVM != nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNil(weakVM)
    }

    func testPollSkippedDuringPendingConfirmationAndLateFindErrorDoesNotClobberFlash() async throws {
        let fw = try makeSyntheticFirmware()
        let backend = MockHidBackend()
        backend.devices = [HidDeviceInfo(registryID: 100, productName: "EA9")]
        backend.checkVersion = [2, 3, 0]

        let vm = makeViewModel(firmware: fw, hidBackend: backend, initialChinese: false)
        await vm.pollOnce()
        XCTAssertTrue(vm.canWrite)

        // 1. pollOnce() must be skipped while pendingConfirmation != nil.
        vm.onSlotFocalChanged(index: 0, "50")
        vm.requestWrite()
        XCTAssertNotNil(vm.pendingConfirmation)
        let findCallsBefore = backend.findCallCount
        backend.devices = []
        await vm.pollOnce()
        XCTAssertEqual(backend.findCallCount, findCallsBefore)
        XCTAssertTrue(vm.canWrite)
        vm.cancelPendingWrite()

        // 2. An in-flight pollOnce() whose findDevices fails after write begins must:
        //    (a) complete before backend.flash starts (no concurrent USB HID access), and
        //    (b) not clobber flash status when its late findDevices error arrives.
        let findStarted = DispatchSemaphore(value: 0)
        let allowFindFinish = DispatchSemaphore(value: 0)
        let eventLock = NSLock()
        var events: [String] = []

        backend.findHandler = {
            findStarted.signal()
            allowFindFinish.wait()
            eventLock.withLock { events.append("findFailed") }
            throw FlasherError.managerOpenFailed(code: -1)
        }
        backend.flashHandler = { _, _, onStage, onProgress in
            eventLock.withLock { events.append("flashStarted") }
            onStage(.writing)
            onProgress(100)
        }

        let inflightPoll = Task {
            await vm.pollOnce()
        }

        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                findStarted.wait()
                continuation.resume()
            }
        }

        vm.requestWrite()
        let pending = try XCTUnwrap(vm.pendingConfirmation)
        let writeTask = try XCTUnwrap(vm.beginConfirmedWrite(pending))
        XCTAssertTrue(vm.isBusy)

        // Yield briefly to confirm flash has not started while findDevices is still blocked.
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(eventLock.withLock { events }, [])

        allowFindFinish.signal()
        await inflightPoll.value
        await writeTask.value

        XCTAssertEqual(eventLock.withLock { events }, ["findFailed", "flashStarted"])
        XCTAssertFalse(vm.isBusy)
        XCTAssertFalse(vm.statusIsProblem)
        XCTAssertEqual(vm.statusText, Strings.done)
        XCTAssertEqual(vm.deviceText, Strings.firmwareWritten)
        XCTAssertEqual(vm.activeAlert, .info(Strings.success))
    }

    func testPleaseWaitAlertDoesNotSwallowCompletionAlert() async throws {
        let fw = try makeSyntheticFirmware()
        let backend = MockHidBackend()
        backend.devices = [HidDeviceInfo(registryID: 1, productName: "EA9")]
        backend.checkVersion = [2, 5, 0]

        let flashStarted = DispatchSemaphore(value: 0)
        let allowFlashFinish = DispatchSemaphore(value: 0)
        backend.flashHandler = { _, _, onStage, onProgress in
            onStage(.writing)
            flashStarted.signal()
            allowFlashFinish.wait()
            onProgress(100)
        }

        let vm = makeViewModel(firmware: fw, hidBackend: backend, initialChinese: false)
        await vm.pollOnce()
        vm.onSlotFocalChanged(index: 0, "50")
        vm.requestWrite()
        let pending = try XCTUnwrap(vm.pendingConfirmation)
        let writeTask = try XCTUnwrap(vm.beginConfirmedWrite(pending))

        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                flashStarted.wait()
                continuation.resume()
            }
        }

        // User tries to close the window twice while flashing -> pleaseWait warning shown once (deduplicated)
        XCTAssertFalse(vm.canCloseWindow())
        XCTAssertFalse(vm.canCloseWindow())
        XCTAssertEqual(vm.activeAlert, .warning(Strings.pleaseWait))

        // Flash finishes BEFORE user dismisses pleaseWait
        allowFlashFinish.signal()
        await writeTask.value

        XCTAssertEqual(vm.activeAlert, .warning(Strings.pleaseWait))
        // Dismissing clears activeAlert synchronously so SwiftUI commits isPresented=false before re-presenting
        vm.dismissActiveAlert()
        XCTAssertNil(vm.activeAlert)

        // Next run-loop turn presents the queued completion alert (not a duplicate pleaseWait)
        for _ in 0..<20 where vm.activeAlert == nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(vm.activeAlert, .info(Strings.success))

        vm.dismissActiveAlert()
        XCTAssertNil(vm.activeAlert)
        try await Task.sleep(nanoseconds: 15_000_000)
        XCTAssertNil(vm.activeAlert)
    }

    func testPatchCLIValidSingleAndMultiSlotWithHalfMmXpd() throws {
        let singleOpts = try PatchCLI.parse([
            "--hw", "2", "--focal", "35", "--xpd", "32.5", "--name", "Voigtlander 35", "--out", "/tmp/out.bin"
        ])
        XCTAssertEqual(singleOpts.outPath, "/tmp/out.bin")
        XCTAssertEqual(singleOpts.config.hwVersion, 2)
        XCTAssertEqual(singleOpts.config.slots[0].focalMm, 35)
        XCTAssertEqual(singleOpts.config.slots[0].xpd10, 325)
        XCTAssertEqual(singleOpts.config.slots[0].name, "Voigtlander 35")

        // Single --slot in non-zero row must NOT move to slot 0
        let nonZeroSlotOpts = try PatchCLI.parse([
            "--hw", "2", "--slot", "f4.0:50:47.5:Summilux 50", "--out", "/tmp/slot4.bin"
        ])
        XCTAssertEqual(nonZeroSlotOpts.config.slots[0].focalMm, 0)
        XCTAssertEqual(nonZeroSlotOpts.config.slots[4].focalMm, 50)
        XCTAssertEqual(nonZeroSlotOpts.config.slots[4].xpd10, 475)
        XCTAssertEqual(nonZeroSlotOpts.config.slots[4].name, "Summilux 50")

        let multiOpts = try PatchCLI.parse([
            "--in", "/tmp/in.bin",
            "--hw", "1",
            "--slot", "f2.5:35:32.5:Summicron 35",
            "--slot", "f4.0:50",
            "--out", "/tmp/multi.bin"
        ])
        XCTAssertEqual(multiOpts.inPath, "/tmp/in.bin")
        XCTAssertEqual(multiOpts.config.hwVersion, 1)
        XCTAssertEqual(multiOpts.config.slots[0].focalMm, 35)
        XCTAssertEqual(multiOpts.config.slots[0].xpd10, 325)
        XCTAssertEqual(multiOpts.config.slots[4].focalMm, 50)
        XCTAssertEqual(multiOpts.config.slots[4].xpd10, 450)
        XCTAssertEqual(multiOpts.config.slots[4].name, LensConfig.defaultName)
    }

    func testPatchCLIRejectsInvalidInputs() {
        XCTAssertThrowsError(try PatchCLI.parse(["--hw", "2", "--focal", "35"])) { err in
            XCTAssertTrue(err.localizedDescription.contains("--out"))
        }
        XCTAssertThrowsError(try PatchCLI.parse(["--slot", "f1.4:35:35:Bad", "--out", "/tmp/x.bin"])) { err in
            XCTAssertTrue(err.localizedDescription.contains("f1.4"))
        }
        XCTAssertThrowsError(try PatchCLI.parse(["--focal", "35", "--xpd", "43", "--out", "/tmp/x.bin"]))
        XCTAssertThrowsError(try PatchCLI.parse(["--focal", "35", "--xpd", "999999999999999999", "--out", "/tmp/x.bin"]))
        XCTAssertThrowsError(try PatchCLI.parse(["--slot", "f2.5:35:43:BadXpd", "--out", "/tmp/x.bin"]))
        XCTAssertThrowsError(try PatchCLI.parse(["--slot", "f2.5:35", "--xpd", "32.5", "--out", "/tmp/x.bin"]))
        XCTAssertThrowsError(try PatchCLI.parse(["--slot", "f2.5:35", "--name", "MyLens", "--out", "/tmp/x.bin"]))
        XCTAssertThrowsError(try PatchCLI.parse(["--slot", "f2.5:35", "--slot", "f2.5:50", "--out", "/tmp/x.bin"]))
        XCTAssertThrowsError(try PatchCLI.parse(["--in", "", "--focal", "35", "--out", "/tmp/x.bin"]))
        XCTAssertThrowsError(try PatchCLI.parse(["--out", "/tmp/x.bin"]))
    }

    func testReadConfigFromAdapterPopulatesSlotsAndPreservesFormOnStockFirmware() async throws {
        let fw = try makeSyntheticFirmware()
        let backend = MockHidBackend()
        backend.devices = [HidDeviceInfo(registryID: 100, productName: "EA9")]

        var entries = (0..<LensConfig.slotCount).map { _ in LensFormEntry(focal: "", name: "", xpd10: 0) }
        entries[0] = LensFormEntry(focal: "35", name: "Voigtlander 35", xpd10: 325)
        entries[4] = LensFormEntry(focal: "50", name: "Summilux 50", xpd10: 475)
        let adapterCfg = try LensConfig.fromForm(hwVersion: 1, entries: entries).get()
        let block = try adapterCfg.encode()

        var flash = Data(count: FlashBackup.flashSize)
        flash.replaceSubrange((FlashBackup.appBase + 0x500)..<(FlashBackup.appBase + 0x500 + block.count), with: block)
        backend.readFlashData = flash

        let vm = makeViewModel(firmware: fw, hidBackend: backend, initialChinese: false)
        await vm.pollOnce()
        XCTAssertTrue(vm.canUseAdapterActions)

        await vm.readConfigFromAdapter()
        XCTAssertEqual(vm.hwVersion, 1)
        XCTAssertEqual(vm.slotFocals[0], "35")
        XCTAssertEqual(vm.slotNames[0], "Voigtlander 35")
        XCTAssertEqual(vm.slotXpds[0], 325)
        XCTAssertEqual(vm.slotFocals[4], "50")
        XCTAssertEqual(vm.slotNames[4], "Summilux 50")
        XCTAssertEqual(vm.slotXpds[4], 475)
        XCTAssertTrue(vm.canWrite)
        XCTAssertEqual(vm.statusText, Strings.configLoadedFromAdapter)

        // Stock firmware (no CfgAnchor) preserves existing form entries and warns
        backend.readFlashData = Data(count: FlashBackup.flashSize)
        await vm.readConfigFromAdapter()
        XCTAssertEqual(vm.slotFocals[0], "35")
        XCTAssertEqual(vm.slotNames[0], "Voigtlander 35")
        XCTAssertEqual(vm.activeAlert, .warning(Strings.noConfigOnAdapter))
    }

    func testPresetExportAndImportRoundTripAndRejectsCorruptJSON() throws {
        let fw = try makeSyntheticFirmware()
        let vm = makeViewModel(firmware: fw, initialChinese: false)
        vm.hwVersion = 1
        vm.onSlotFocalChanged(index: 0, "35")
        vm.slotNames[0] = "Summicron 35"
        vm.slotXpds[0] = 325
        vm.onSlotFocalChanged(index: 3, "50")
        vm.slotNames[3] = "Sonnar 50"
        vm.slotXpds[3] = 475

        let jsonData = try vm.exportPresetData()

        // Clear form
        vm.hwVersion = 2
        vm.onSlotFocalChanged(index: 0, "")
        vm.slotNames[0] = ""
        vm.onSlotFocalChanged(index: 3, "")
        vm.slotNames[3] = ""

        try vm.importPresetData(jsonData)
        XCTAssertEqual(vm.hwVersion, 1)
        XCTAssertEqual(vm.slotFocals[0], "35")
        XCTAssertEqual(vm.slotNames[0], "Summicron 35")
        XCTAssertEqual(vm.slotXpds[0], 325)
        XCTAssertEqual(vm.slotFocals[3], "50")
        XCTAssertEqual(vm.slotNames[3], "Sonnar 50")
        XCTAssertEqual(vm.slotXpds[3], 475)

        XCTAssertThrowsError(try vm.importPresetData(Data("bad".utf8)))
        XCTAssertEqual(vm.slotFocals[0], "35")
    }

    func testBackupFlashWritesValidatedImageAndSha256() async throws {
        let fw = try makeSyntheticFirmware()
        let backend = MockHidBackend()
        backend.devices = [HidDeviceInfo(registryID: 100, productName: "EA9")]

        var fullFlash = Data((0..<FlashBackup.flashSize).map { UInt8(($0 &* 37 &+ 13) & 0xFF) })
        let sp: UInt32 = 0x20003170
        let rv: UInt32 = 0x00000401
        withUnsafeBytes(of: sp.littleEndian) { fullFlash.replaceSubrange(0..<4, with: $0) }
        withUnsafeBytes(of: rv.littleEndian) { fullFlash.replaceSubrange(4..<8, with: $0) }
        backend.readFlashData = fullFlash

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EA9VMBackup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: tmpDir) }
        let outURL = tmpDir.appendingPathComponent("backup.bin")

        let vm = makeViewModel(firmware: fw, hidBackend: backend, initialChinese: false)
        await vm.pollOnce()
        await vm.backupFlash(to: outURL)

        let saved = try Data(contentsOf: outURL)
        let savedSha = try String(contentsOf: FlashBackup.manifestURL(for: outURL), encoding: .utf8)
        XCTAssertEqual(saved, fullFlash)
        let expectedSha = FlashBackup.sha256Hex(fullFlash)
        XCTAssertEqual(try FlashBackup.verifyManifest(data: saved, manifestText: savedSha), expectedSha)
        XCTAssertEqual(vm.activeAlert, .info(Strings.backupSuccess(outURL.path, sha256: expectedSha)))
        XCTAssertTrue(vm.canWrite)
    }

    func testRestoreBackupVerifiesSha256ConfirmsAndLocksUntilUnplug() async throws {
        let fw = try makeSyntheticFirmware()
        let backend = MockHidBackend()
        backend.devices = [HidDeviceInfo(registryID: 100, productName: "EA9")]

        var fullFlash = Data((0..<FlashBackup.flashSize).map { UInt8(($0 &* 37 &+ 13) & 0xFF) })
        let sp: UInt32 = 0x20003170
        let rv: UInt32 = 0x00000401
        withUnsafeBytes(of: sp.littleEndian) { fullFlash.replaceSubrange(0..<4, with: $0) }
        withUnsafeBytes(of: rv.littleEndian) { fullFlash.replaceSubrange(4..<8, with: $0) }

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EA9VMRestore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: tmpDir) }

        let backupURL = tmpDir.appendingPathComponent("good.bin")
        try FlashBackup.writeBackupAtomically(data: fullFlash, to: backupURL)

        let vm = makeViewModel(firmware: fw, hidBackend: backend, initialChinese: false)
        await vm.pollOnce()

        // Tampered .sha256 rejects BEFORE pendingRestore or touching HID
        let manifestURL = FlashBackup.manifestURL(for: backupURL)
        let validManifest = try String(contentsOf: manifestURL, encoding: .utf8)
        try Data(String(repeating: "0", count: 64).utf8).write(to: manifestURL)
        vm.requestRestore(from: backupURL)
        XCTAssertNil(vm.pendingRestore)
        if case .error = vm.activeAlert { } else { XCTFail("Expected error alert on tampered manifest") }
        vm.dismissActiveAlert()
        try await Task.sleep(nanoseconds: 15_000_000)

        // Restore valid manifest -> pendingRestore populated -> confirmRestore flashes app region and locks write
        try Data(validManifest.utf8).write(to: manifestURL)
        vm.requestRestore(from: backupURL)
        let pending = try XCTUnwrap(vm.pendingRestore)
        XCTAssertEqual(pending.sha256, FlashBackup.sha256Hex(fullFlash))
        XCTAssertEqual(pending.appPayload.count, FlashBackup.appSize)
        XCTAssertEqual(pending.bootloader.count, FlashBackup.bootloaderEnd)

        await vm.confirmRestore()
        XCTAssertNil(vm.pendingRestore)
        XCTAssertEqual(backend.restoredPayloads.count, 1)
        XCTAssertEqual(backend.restoredPayloads[0].payload, pending.appPayload)
        XCTAssertEqual(backend.restoredPayloads[0].bootloader, pending.bootloader)
        XCTAssertFalse(vm.canWrite)
        XCTAssertEqual(vm.deviceText, Strings.firmwareWritten)
        XCTAssertEqual(vm.activeAlert, .info(Strings.restoreSuccess))
    }
}
