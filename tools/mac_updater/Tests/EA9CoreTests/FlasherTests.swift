@testable import EA9Core
import Foundation
import XCTest

private final class MockReportChannel: ReportChannel {
    var sentFrames: [Data] = []
    var drainCallCount = 0
    var queuedIncoming: [Data?] = []
    var onSend: ((Data) -> Data?)?

    func drainIncoming() {
        drainCallCount += 1
        queuedIncoming.removeAll()
    }

    func send(_ payload: Data) throws {
        guard payload.count <= Flasher.reportLength else {
            throw FlasherError.payloadTooLong(length: payload.count, max: Flasher.reportLength)
        }
        var padded = Data(count: Flasher.reportLength)
        if !payload.isEmpty {
            padded.replaceSubrange(0..<payload.count, with: payload)
        }
        sentFrames.append(padded)
        if let reply = onSend?(padded) {
            queuedIncoming.append(reply)
        }
    }

    func receive(timeoutMs: Int) throws -> Data? {
        guard !queuedIncoming.isEmpty else {
            return nil
        }
        return queuedIncoming.removeFirst()
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int] = []

    func append(_ value: Int) {
        lock.withLock { values.append(value) }
    }

    var snapshot: [Int] {
        lock.withLock { values }
    }
}

final class FlasherTests: XCTestCase {
    private static func makeFrame(_ prefix: [UInt8]) -> Data {
        var data = Data(count: Flasher.reportLength)
        data.replaceSubrange(0..<prefix.count, with: prefix)
        return data
    }

    func testConstantsAndPublicTypes() {
        XCTAssertEqual(Flasher.vid, 0x0483)
        XCTAssertEqual(Flasher.pid, 0x575A)
        XCTAssertEqual(Flasher.reportLength, 64)
        XCTAssertEqual(Flasher.timeoutMs, 5000)

        let info = HidDeviceInfo(registryID: 0x1234, productName: "TECHART EA9")
        XCTAssertEqual(info.registryID, 0x1234)
        XCTAssertEqual(info.productName, "TECHART EA9")

        XCTAssertEqual(FlashStage.lookingForAdapter, .lookingForAdapter)
        XCTAssertEqual(FlashStage.preparing(version: [2, 4, 0]), .preparing(version: [2, 4, 0]))
        XCTAssertEqual(FlashStage.writing, .writing)

        let backend: HidBackend = IOKitHidBackend()
        _ = backend
    }

    func testCheckParsesVersionTriplet() throws {
        let channel = MockReportChannel()
        channel.onSend = { _ in
            Self.makeFrame([0x95, 0x27, 0x68, 0x18, 0x02, 0x02, 0x02, 0x04, 0x00])
        }

        let flasher = Flasher(channel: channel)
        let version = try flasher.check()

        XCTAssertEqual(version, [2, 4, 0])
        XCTAssertEqual(channel.sentFrames.count, 1)
        XCTAssertEqual(
            channel.sentFrames[0],
            Self.makeFrame([0x95, 0x27, 0x68, 0x18, 0x02, 0x02])
        )
    }

    func testDrainsStaleInputBeforeCheckAndStart() throws {
        let channel = MockReportChannel()
        let garbage = Data(repeating: 0xEE, count: Flasher.reportLength)

        channel.queuedIncoming.append(garbage)
        channel.onSend = { frame in
            let cmd = [frame[4], frame[5]]
            if cmd == [0x02, 0x02] {
                return Self.makeFrame([0x95, 0x27, 0x68, 0x18, 0x02, 0x02, 0x01, 0x09, 0x00])
            }
            if cmd == [0x01, 0x01] {
                return Self.makeFrame([0x95, 0x27, 0x68, 0x18, 0x01, 0x01])
            }
            return nil
        }

        let flasher = Flasher(channel: channel)
        let version = try flasher.check()
        XCTAssertEqual(version, [1, 9, 0])
        XCTAssertEqual(channel.drainCallCount, 1)

        // Pre-queue another stale garbage report before start(version:)
        channel.queuedIncoming.append(garbage)
        try flasher.start(version: [2, 4, 0])
        XCTAssertEqual(channel.drainCallCount, 2)
        XCTAssertEqual(channel.sentFrames.count, 2)
    }

    func testStartSendsDeclaredVersion() throws {
        let channel = MockReportChannel()
        channel.onSend = { _ in
            Self.makeFrame([0x95, 0x27, 0x68, 0x18, 0x01, 0x01])
        }

        let flasher = Flasher(channel: channel)
        try flasher.start(version: [2, 4, 0])

        XCTAssertEqual(channel.sentFrames.count, 1)
        XCTAssertEqual(
            channel.sentFrames[0],
            Self.makeFrame([0x95, 0x27, 0x68, 0x18, 0x01, 0x01, 0x02, 0x04, 0x00])
        )
    }

    func testWriteExactPaddingNonMultiple() throws {
        let channel = MockReportChannel()
        let ack = Data(repeating: 0x00, count: Flasher.reportLength)
        channel.onSend = { _ in ack }

        let image = Data((0..<1500).map { UInt8(($0 % 251) + 1) })
        let flasher = Flasher(channel: channel)

        var progressCalls: [(Int, Int)] = []
        try flasher.write(image: image) { sent, total in
            progressCalls.append((sent, total))
        }

        // limit = (1500 / 1024) * 1024 + 1024 = 2048; total = 2048 + 64 = 2112 (33 chunks)
        XCTAssertEqual(channel.sentFrames.count, 33)
        XCTAssertTrue(channel.sentFrames.allSatisfy { $0.count == 64 })

        var stream = Data()
        for frame in channel.sentFrames {
            stream.append(frame)
        }
        XCTAssertEqual(stream.count, 2112)
        XCTAssertEqual(stream[0..<1500], image)
        XCTAssertEqual(stream[1500..<2112], Data(repeating: 0x00, count: 2112 - 1500))

        XCTAssertEqual(progressCalls.count, 33)
        for (idx, call) in progressCalls.enumerated() {
            XCTAssertEqual(call.0, (idx + 1) * 64)
            XCTAssertEqual(call.1, 2112)
        }
        XCTAssertEqual(progressCalls.last?.0, 2112)
        XCTAssertEqual(progressCalls.last?.1, 2112)
    }

    func testWriteExactPadding1024Multiple() throws {
        let channel = MockReportChannel()
        let ack = Data(repeating: 0xAA, count: Flasher.reportLength)
        channel.onSend = { _ in ack }

        let imageSize = 16 * 1024 // 16384
        let image = Data((0..<imageSize).map { UInt8(($0 % 251) + 1) })
        let flasher = Flasher(channel: channel)

        var lastProgress: (Int, Int)?
        var progressCount = 0
        try flasher.write(image: image) { sent, total in
            if let prev = lastProgress {
                XCTAssertGreaterThan(sent, prev.0)
                XCTAssertEqual(total, prev.1)
            }
            lastProgress = (sent, total)
            progressCount += 1
        }

        // limit = 16384 + 1024 = 17408; total = 17472 (273 chunks, 1088 trailing zeros)
        XCTAssertEqual(channel.sentFrames.count, 273)
        XCTAssertEqual(progressCount, 273)
        XCTAssertEqual(lastProgress?.0, 17472)
        XCTAssertEqual(lastProgress?.1, 17472)

        var stream = Data()
        for frame in channel.sentFrames {
            stream.append(frame)
        }
        XCTAssertEqual(stream.count, 17472)
        XCTAssertEqual(stream[0..<16384], image)
        XCTAssertEqual(stream[16384..<17472], Data(repeating: 0x00, count: 1088))
    }

    func testWriteHandlesDataSliceWithNonZeroStartIndex() throws {
        let channel = MockReportChannel()
        channel.onSend = { _ in Data(count: Flasher.reportLength) }

        var backing = Data(repeating: 0xFF, count: 16)
        let payload = Data((0..<200).map { UInt8(($0 % 200) + 1) })
        backing.append(payload)
        let slice = backing[16..<backing.count]
        XCTAssertEqual(slice.startIndex, 16)

        let flasher = Flasher(channel: channel)
        try flasher.write(image: slice, progress: nil)

        // limit = 1024, total = 1088 (17 chunks)
        XCTAssertEqual(channel.sentFrames.count, 17)
        var stream = Data()
        for frame in channel.sentFrames {
            stream.append(frame)
        }
        XCTAssertEqual(stream[0..<200], payload)
        XCTAssertEqual(stream[200..<1088], Data(repeating: 0x00, count: 888))
    }

    func testErrorHandling() {
        // 1. Bad magic reply
        do {
            let channel = MockReportChannel()
            channel.onSend = { _ in
                Self.makeFrame([0xDE, 0xAD, 0xBE, 0xEF, 0x02, 0x02, 0x01, 0x02])
            }
            let flasher = Flasher(channel: channel)
            XCTAssertThrowsError(try flasher.check()) { error in
                XCTAssertEqual(
                    error as? FlasherError,
                    .unexpectedReply(hexPrefix: "DE AD BE EF 02 02 01 02")
                )
                XCTAssertEqual(
                    (error as? LocalizedError)?.errorDescription,
                    "unexpected reply from the device: DE AD BE EF 02 02 01 02"
                )
            }
        }

        // 2. Wrong command echo (01 01 when expecting 02 02)
        do {
            let channel = MockReportChannel()
            channel.onSend = { _ in
                Self.makeFrame([0x95, 0x27, 0x68, 0x18, 0x01, 0x01, 0x02, 0x04, 0x00])
            }
            let flasher = Flasher(channel: channel)
            XCTAssertThrowsError(try flasher.check()) { error in
                XCTAssertEqual(
                    error as? FlasherError,
                    .unexpectedCommand(got: "0101", expected: "0202")
                )
                XCTAssertEqual(
                    (error as? LocalizedError)?.errorDescription,
                    "reply for command 0101, expected 0202"
                )
            }
        }

        // 3. nil timeout on check()
        do {
            let channel = MockReportChannel()
            channel.onSend = { _ in nil }
            let flasher = Flasher(channel: channel, timeoutMs: 100)
            XCTAssertThrowsError(try flasher.check()) { error in
                XCTAssertEqual(error as? FlasherError, .noReply)
                XCTAssertEqual(
                    (error as? LocalizedError)?.errorDescription,
                    "no reply from the device"
                )
            }
        }

        // 4. nil timeout mid-stream during write()
        do {
            let channel = MockReportChannel()
            var count = 0
            channel.onSend = { _ in
                count += 1
                // ACK first 3 chunks, then time out on chunk 4 (byte 256 of 1088)
                return count <= 3 ? Data(count: Flasher.reportLength) : nil
            }
            let flasher = Flasher(channel: channel, timeoutMs: 100)
            let image = Data(repeating: 0x42, count: 512)
            XCTAssertThrowsError(try flasher.write(image: image, progress: nil)) { error in
                XCTAssertEqual(
                    error as? FlasherError,
                    .writeTimeout(sent: 256, total: 1088)
                )
                XCTAssertEqual(
                    (error as? LocalizedError)?.errorDescription,
                    "the device stopped answering at byte 256 of 1088"
                )
            }
        }

        // 5. Short reply (fewer than 9 bytes on CHECK)
        do {
            let channel = MockReportChannel()
            channel.onSend = { _ in
                Data([0x95, 0x27, 0x68, 0x18, 0x02, 0x02, 0x01])
            }
            let flasher = Flasher(channel: channel)
            XCTAssertThrowsError(try flasher.check()) { error in
                XCTAssertEqual(
                    error as? FlasherError,
                    .unexpectedReply(hexPrefix: "95 27 68 18 02 02 01")
                )
            }
        }

        // 6. Wrong command echo on start() and nil timeout on start()
        do {
            let channel = MockReportChannel()
            channel.onSend = { _ in
                Self.makeFrame([0x95, 0x27, 0x68, 0x18, 0x02, 0x02])
            }
            let flasher = Flasher(channel: channel)
            XCTAssertThrowsError(try flasher.start(version: [2, 4, 0])) { error in
                XCTAssertEqual(
                    error as? FlasherError,
                    .unexpectedCommand(got: "0202", expected: "0101")
                )
                XCTAssertEqual(
                    (error as? LocalizedError)?.errorDescription,
                    "reply for command 0202, expected 0101"
                )
            }
        }

        do {
            let channel = MockReportChannel()
            channel.onSend = { _ in nil }
            let flasher = Flasher(channel: channel, timeoutMs: 50)
            XCTAssertThrowsError(try flasher.start(version: [2, 4, 0])) { error in
                XCTAssertEqual(error as? FlasherError, .noReply)
            }
        }

        // 7. Invalid version length and IOReturn hex formatting
        do {
            let channel = MockReportChannel()
            let flasher = Flasher(channel: channel)
            XCTAssertThrowsError(try flasher.start(version: [2, 4])) { error in
                XCTAssertEqual(error as? FlasherError, .invalidVersionLength(length: 2))
            }

            let writeErr = FlasherError.writeFailed(code: Int32(bitPattern: 0xE000_02ED))
            XCTAssertEqual(
                writeErr.errorDescription,
                "HID report write failed (IOReturn 0xe00002ed)"
            )
            let openErr = FlasherError.openFailed(code: Int32(bitPattern: 0xE000_02C5))
            XCTAssertEqual(
                openErr.errorDescription,
                "failed to open HID device (IOReturn 0xe00002c5)"
            )
        }
    }

    func testIOKitReportFramingHelpers() throws {
        // Outbound report: bare 64-byte payload with NO leading 0x00 report ID byte
        let checkCmd = Data([0x95, 0x27, 0x68, 0x18, 0x02, 0x02])
        let outReport = try IOKitHidDevice.buildOutputReport(checkCmd)
        XCTAssertEqual(outReport.count, 64)
        XCTAssertEqual(Array(outReport[0..<6]), [0x95, 0x27, 0x68, 0x18, 0x02, 0x02])
        XCTAssertEqual(Array(outReport[6..<64]), [UInt8](repeating: 0, count: 58))

        XCTAssertThrowsError(try IOKitHidDevice.buildOutputReport(Data(repeating: 1, count: 65))) { error in
            XCTAssertEqual(error as? FlasherError, .payloadTooLong(length: 65, max: 64))
        }

        // Inbound 64-byte bare report: preserved as-is
        var bare = [UInt8](repeating: 0, count: 64)
        bare[0] = 0x95
        bare[1] = 0x27
        bare[63] = 0xAB
        let normBare = bare.withUnsafeBufferPointer {
            IOKitHidDevice.normalizeInputReport(reportID: 0, bytes: $0)
        }
        XCTAssertEqual(normBare, Data(bare))

        // Inbound 65-byte report with reportID == 0: leading byte 0 stripped
        var prefixed = [UInt8](repeating: 0, count: 65)
        prefixed[0] = 0x00
        prefixed[1] = 0x95
        prefixed[2] = 0x27
        prefixed[64] = 0xCD
        let normPrefixed = prefixed.withUnsafeBufferPointer {
            IOKitHidDevice.normalizeInputReport(reportID: 0, bytes: $0)
        }
        XCTAssertEqual(normPrefixed.count, 64)
        XCTAssertEqual(normPrefixed[0], 0x95)
        XCTAssertEqual(normPrefixed[1], 0x27)
        XCTAssertEqual(normPrefixed[63], 0xCD)

        // Inbound short report: zero-padded to 64 bytes
        let short: [UInt8] = [0x95, 0x27, 0x68, 0x18, 0x02, 0x02, 0x02, 0x04, 0x00]
        let normShort = short.withUnsafeBufferPointer {
            IOKitHidDevice.normalizeInputReport(reportID: 0, bytes: $0)
        }
        XCTAssertEqual(normShort.count, 64)
        XCTAssertEqual(Array(normShort[0..<9]), short)
        XCTAssertEqual(Array(normShort[9..<64]), [UInt8](repeating: 0, count: 55))
    }

    private final class LogRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []

        func append(_ line: String) {
            lock.lock()
            lines.append(line)
            lock.unlock()
        }

        var snapshot: [String] {
            lock.lock()
            defer { lock.unlock() }
            return lines
        }
    }

    func testVerboseLoggerRecordsTxAndRxHexFrames() throws {
        let channel = MockReportChannel()
        channel.onSend = { frame in
            let cmd = [frame[4], frame[5]]
            if cmd == [0x02, 0x02] {
                return Self.makeFrame([0x95, 0x27, 0x68, 0x18, 0x02, 0x02, 0x02, 0x05, 0x00])
            }
            if cmd == [0x01, 0x01] {
                return Self.makeFrame([0x95, 0x27, 0x68, 0x18, 0x01, 0x01])
            }
            return nil
        }

        let recorder = LogRecorder()
        let flasher = Flasher(channel: channel, logger: { recorder.append($0) })

        let ver = try flasher.check()
        XCTAssertEqual(ver, [2, 5, 0])
        try flasher.start(version: [2, 5, 0])

        let logs = recorder.snapshot
        XCTAssertEqual(logs.count, 4)
        XCTAssertTrue(logs[0].hasPrefix("[TX] 95 27 68 18 02 02 00"))
        XCTAssertTrue(logs[1].hasPrefix("[RX] 95 27 68 18 02 02 02 05 00"))
        XCTAssertTrue(logs[2].hasPrefix("[TX] 95 27 68 18 01 01 02 05 00"))
        XCTAssertTrue(logs[3].hasPrefix("[RX] 95 27 68 18 01 01 00"))
    }

    func testVerboseLoggerRecordsTimeout() {
        let channel = MockReportChannel()
        channel.onSend = { _ in nil }

        let recorder = LogRecorder()
        let flasher = Flasher(channel: channel, timeoutMs: 50, logger: { recorder.append($0) })

        XCTAssertThrowsError(try flasher.check()) { error in
            XCTAssertEqual(error as? FlasherError, .noReply)
        }
        let logs = recorder.snapshot
        XCTAssertEqual(logs.count, 2)
        XCTAssertTrue(logs[0].hasPrefix("[TX] 95 27 68 18 02 02"))
        XCTAssertEqual(logs[1], "[RX] <timeout>")
    }

    func testFormatIOReturnShortHexAndEmptyWrite() throws {
        let shortErr = FlasherError.writeFailed(code: 0x1A)
        XCTAssertEqual(shortErr.errorDescription, "HID report write failed (IOReturn 0x0000001a)")

        // Empty image write: limit = 1024, total = 1088 (17 zero chunks)
        let channel = MockReportChannel()
        channel.onSend = { _ in Data(count: Flasher.reportLength) }
        let flasher = Flasher(channel: channel)
        try flasher.write(image: Data(), progress: nil)
        XCTAssertEqual(channel.sentFrames.count, 17)
        XCTAssertTrue(channel.sentFrames.allSatisfy { $0 == Data(count: 64) })

        // Non-zero startIndex Data slice in buildOutputReport
        let backing = Data([0xAA, 0xBB, 0x95, 0x27, 0x68, 0x18])
        let slice = backing[2..<6]
        let out = try IOKitHidDevice.buildOutputReport(slice)
        XCTAssertEqual(Array(out[0..<4]), [0x95, 0x27, 0x68, 0x18])
        XCTAssertEqual(Array(out[4..<64]), [UInt8](repeating: 0, count: 60))
    }

    func testReadAtAndReadRange() throws {
        let backing = Data((0..<256).map { UInt8($0 & 0xFF) })
        let channel = MockReportChannel()
        channel.onSend = { frame in
            guard frame[0] == 0x95, frame[1] == 0x27, frame[2] == 0x68, frame[3] == 0x18,
                  frame[4] == 0x03, frame[5] == 0x03 else {
                return nil
            }
            let addr = Int(frame[6])
                | (Int(frame[7]) << 8)
                | (Int(frame[8]) << 16)
                | (Int(frame[9]) << 24)
            return Data(backing[addr..<(addr + Flasher.reportLength)])
        }

        let flasher = Flasher(channel: channel)
        let single = try flasher.readAt(address: 64)
        XCTAssertEqual(single, Data(backing[64..<128]))

        let progressRecorder = ProgressRecorder()
        let range = try flasher.readRange(start: 64, length: 100) { pct in
            progressRecorder.append(pct)
        }
        XCTAssertEqual(range, Data(backing[64..<164]))
        XCTAssertEqual(progressRecorder.snapshot.last, 100)
        // First read (100 bytes) + 2 range reads = 3 READ commands
        XCTAssertEqual(channel.sentFrames.count, 3)
    }

    func testReadAtRejectsEchoedReadRequestFrame() {
        let channel = MockReportChannel()
        channel.onSend = { frame in frame } // Simulates bootloader stuck in post-flash DATA echo mode
        let flasher = Flasher(channel: channel)

        XCTAssertThrowsError(try flasher.readAt(address: 0x5000)) { err in
            XCTAssertEqual(err as? FlasherError, .readEchoedRequest)
        }
        XCTAssertEqual(channel.sentFrames.count, 1)
    }

    func testRestoreApplicationVerifiesDualBootloaderReadAndStreamsAppOnly() throws {
        let bootloader = Data((0..<FlashBackup.bootloaderEnd).map { UInt8(($0 &* 19 &+ 3) & 0xFF) })
        let appPayload = Data((0..<FlashBackup.appSize).map { UInt8(($0 &* 29 &+ 5) & 0xFF) })

        // 1. Happy path: 2 bootloader reads, then START, then 1088 64-byte DATA packets, 0 post-START READ/CHECK
        let channel = MockReportChannel()
        var started = false
        var dataSent = Data()
        var postStartNonData = 0
        channel.onSend = { frame in
            if !started && frame[0] == 0x95 && frame[1] == 0x27 && frame[2] == 0x68 && frame[3] == 0x18 {
                if frame[4] == 0x03 && frame[5] == 0x03 {
                    let addr = Int(frame[6]) | (Int(frame[7]) << 8) | (Int(frame[8]) << 16) | (Int(frame[9]) << 24)
                    return Data(bootloader[addr..<(addr + Flasher.reportLength)])
                }
                if frame[4] == 0x01 && frame[5] == 0x01 {
                    started = true
                    return Self.makeFrame([0x95, 0x27, 0x68, 0x18, 0x01, 0x01])
                }
            }
            if started {
                if frame[0] == 0x95 && frame[1] == 0x27 && frame[2] == 0x68 && frame[3] == 0x18
                    && (frame[4] == 0x03 || frame[4] == 0x02) {
                    postStartNonData += 1
                }
                dataSent.append(frame)
                return Data(count: Flasher.reportLength)
            }
            return nil
        }

        let flasher = Flasher(channel: channel)
        try flasher.restoreApplication(
            payload: appPayload,
            declaredVersion: [2, 5, 0],
            expectedBootloader: bootloader,
            onStage: nil,
            onProgress: nil
        )
        XCTAssertTrue(started)
        XCTAssertEqual(postStartNonData, 0)
        XCTAssertEqual(dataSent, appPayload)
        // 2 * (20480 / 64 = 320) READs + 1 START + 1088 DATA = 1729 frames
        XCTAssertEqual(channel.sentFrames.count, 640 + 1 + 1088)

        // 2. Unstable second bootloader read aborts BEFORE START
        let unstableChannel = MockReportChannel()
        var unstableReadCount = 0
        var unstableStarted = false
        unstableChannel.onSend = { frame in
            if frame[4] == 0x03 && frame[5] == 0x03 {
                unstableReadCount += 1
                let addr = Int(frame[6]) | (Int(frame[7]) << 8) | (Int(frame[8]) << 16) | (Int(frame[9]) << 24)
                var chunk = Data(bootloader[addr..<(addr + Flasher.reportLength)])
                if unstableReadCount == 321 { // first packet of second read
                    chunk[10] ^= 0xFF
                }
                return chunk
            }
            if frame[4] == 0x01 && frame[5] == 0x01 {
                unstableStarted = true
            }
            return nil
        }
        let unstableFlasher = Flasher(channel: unstableChannel)
        XCTAssertThrowsError(
            try unstableFlasher.restoreApplication(
                payload: appPayload,
                declaredVersion: [2, 5, 0],
                expectedBootloader: bootloader,
                onStage: nil,
                onProgress: nil
            )
        )
        XCTAssertFalse(unstableStarted)

        // 3. Wrong payload size aborts before touching channel
        let badSizeChannel = MockReportChannel()
        let badSizeFlasher = Flasher(channel: badSizeChannel)
        XCTAssertThrowsError(
            try badSizeFlasher.restoreApplication(
                payload: Data(count: 1024),
                declaredVersion: [2, 5, 0],
                expectedBootloader: bootloader,
                onStage: nil,
                onProgress: nil
            )
        )
        XCTAssertTrue(badSizeChannel.sentFrames.isEmpty)
    }
}
