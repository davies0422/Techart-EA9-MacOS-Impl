import Foundation

/// Transport abstraction for 64-byte HID reports exchanged with the TECHART bootloader.
public protocol ReportChannel {
    /// Drops any stale buffered incoming reports before issuing a command.
    func drainIncoming()

    /// Sends one report payload (at most 64 bytes; zero-padded to 64 bytes).
    func send(_ payload: Data) throws

    /// Receives one 64-byte report payload, or `nil` if none arrives within `timeoutMs`.
    func receive(timeoutMs: Int) throws -> Data?
}

/// Diagnostic errors from the bootloader protocol and HID transport layers.
/// Messages stay in English, matching `v2.5.0` `tools/win_updater/src/Flasher.cs`.
public enum FlasherError: Error, LocalizedError, Equatable, Sendable {
    case noReply
    case writeTimeout(sent: Int, total: Int)
    case unexpectedReply(hexPrefix: String)
    case unexpectedCommand(got: String, expected: String)
    case payloadTooLong(length: Int, max: Int)
    case invalidVersionLength(length: Int)
    case deviceNotFound
    case deviceClosed
    case managerOpenFailed(code: Int32)
    case openFailed(code: Int32)
    case writeFailed(code: Int32)
    case readEchoedRequest

    public var errorDescription: String? {
        switch self {
        case .noReply:
            return "no reply from the device"
        case .writeTimeout(let sent, let total):
            return "the device stopped answering at byte \(sent) of \(total)"
        case .unexpectedReply(let hexPrefix):
            return "unexpected reply from the device: \(hexPrefix)"
        case .unexpectedCommand(let got, let expected):
            return "reply for command \(got), expected \(expected)"
        case .payloadTooLong(let length, let max):
            return "report payload too long (\(length) bytes, max \(max))"
        case .invalidVersionLength(let length):
            return "version must be 3 bytes, got \(length)"
        case .deviceNotFound:
            return "adapter not found"
        case .deviceClosed:
            return "HID device is closed"
        case .managerOpenFailed(let code):
            return "failed to open IOHIDManager (IOReturn \(Self.formatIOReturn(code)))"
        case .openFailed(let code):
            return "failed to open HID device (IOReturn \(Self.formatIOReturn(code)))"
        case .writeFailed(let code):
            return "HID report write failed (IOReturn \(Self.formatIOReturn(code)))"
        case .readEchoedRequest:
            return "adapter echoed the READ request (unplug and replug the USB cable, then try again)"
        }
    }

    private static func formatIOReturn(_ code: Int32) -> String {
        let unsigned = UInt32(bitPattern: code)
        let hex = String(unsigned, radix: 16, uppercase: false)
        if hex.count < 8 {
            return "0x" + String(repeating: "0", count: 8 - hex.count) + hex
        }
        return "0x" + hex
    }
}

/// The TECHART HID bootloader protocol, ported verbatim from `tools/ea9flash.py` and `Flasher.cs`.
///
/// All frames are 64-byte HID reports (unnumbered report ID 0):
/// - `CHECK`: `95 27 68 18 02 02` -> `95 27 68 18 02 02 vv vv vv ...`
/// - `START`: `95 27 68 18 01 01 vv vv vv` -> `95 27 68 18 01 01 ...`
/// - `DATA`:  `<64 raw firmware bytes>` -> any report = ACK, send next
public struct Flasher {
    public static let vid: UInt16 = 0x0483
    public static let pid: UInt16 = 0x575A
    public static let reportLength = 64
    public static let timeoutMs = 5000

    private static let magic: [UInt8] = [0x95, 0x27, 0x68, 0x18]
    private static let cmdStart: [UInt8] = [0x01, 0x01]
    private static let cmdCheck: [UInt8] = [0x02, 0x02]
    private static let cmdRead: [UInt8] = [0x03, 0x03]

    private let channel: ReportChannel
    private let timeoutMs: Int
    private let logger: (@Sendable (String) -> Void)?

    public init(
        channel: ReportChannel,
        timeoutMs: Int = Flasher.timeoutMs,
        logger: (@Sendable (String) -> Void)? = nil
    ) {
        self.channel = channel
        self.timeoutMs = timeoutMs
        self.logger = logger
    }

    /// `CHECK`: queries the version triplet recorded by the bootloader (read-only).
    public func check() throws -> [UInt8] {
        channel.drainIncoming()
        try sendFrame(Self.command(Self.cmdCheck, args: nil))
        let rep = try expect(Self.cmdCheck)
        guard rep.count >= 9 else {
            throw FlasherError.unexpectedReply(hexPrefix: Self.hexPrefix(rep, maxBytes: 8))
        }
        return [rep[6], rep[7], rep[8]]
    }

    /// `START`: arms the bootloader for a sequential write and records `version` as installed.
    public func start(version: [UInt8]) throws {
        guard version.count == 3 else {
            throw FlasherError.invalidVersionLength(length: version.count)
        }
        channel.drainIncoming()
        try sendFrame(Self.command(Self.cmdStart, args: version))
        _ = try expect(Self.cmdStart)
    }

    /// `DATA`: streams `image` one 64-byte chunk per ACK, padding with zeros up to
    /// `limit = (image.count / 1024) * 1024 + 1024` and stopping after the chunk at `pos == limit`.
    public func write(image: Data, progress: ((Int, Int) -> Void)? = nil) throws {
        let bytes = image.startIndex == 0 ? image : Data(image)
        let limit = (bytes.count / 1024) * 1024 + 1024
        let total = limit + Self.reportLength

        var pos = 0
        while pos <= limit {
            var chunk = Data(count: Self.reportLength)
            if pos < bytes.count {
                let copyCount = min(Self.reportLength, bytes.count - pos)
                chunk.replaceSubrange(0..<copyCount, with: bytes[pos..<(pos + copyCount)])
            }
            try sendFrame(chunk)
            guard try receiveFrame() != nil else {
                throw FlasherError.writeTimeout(sent: pos + Self.reportLength, total: total)
            }
            pos += Self.reportLength
            progress?(pos, total)
        }
    }

    /// `READ`: reads 64 raw flash bytes starting at `address`.
    public func readAt(address: UInt32) throws -> Data {
        var le = address.littleEndian
        let args = withUnsafeBytes(of: &le) { Array($0) }
        let request = Self.command(Self.cmdRead, args: args)
        try sendFrame(request)
        guard let raw = try receiveFrame() else {
            throw FlasherError.noReply
        }
        guard raw.count == Self.reportLength else {
            throw FlasherError.unexpectedReply(hexPrefix: Self.hexPrefix([UInt8](raw), maxBytes: 8))
        }
        let normalized = raw.startIndex == 0 ? raw : Data(raw)
        if normalized == request {
            throw FlasherError.readEchoedRequest
        }
        return normalized
    }

    /// Reads `length` bytes starting at `start` via sequential 64-byte `READ` commands.
    public func readRange(
        start: Int,
        length: Int,
        onProgress: (@Sendable (Int) -> Void)? = nil
    ) throws -> Data {
        guard start >= 0 && length >= 0 && start + length <= FlashBackup.flashSize else {
            throw FlashBackupError.invalidSize(length)
        }
        channel.drainIncoming()
        var output = Data()
        output.reserveCapacity(length)
        var lastPct = -1
        while output.count < length {
            let chunk = try readAt(address: UInt32(start + output.count))
            let take = min(Self.reportLength, length - output.count)
            output.append(chunk.prefix(take))
            if let onProgress, length > 0 {
                let pct = min(100, output.count * 100 / length)
                if pct != lastPct {
                    lastPct = pct
                    onProgress(pct)
                }
            }
        }
        return output
    }

    /// Restores strictly the `0x05000..<0x16000` application partition (`0x11000` bytes).
    /// Verifies two independent reads of `0x00000..<0x05000` match `expectedBootloader` before sending `START`,
    /// and never sends `READ`/`CHECK` after `START` (bootloader remains in DATA mode until unplugged).
    public func restoreApplication(
        payload: Data,
        declaredVersion: [UInt8],
        expectedBootloader: Data,
        onStage: (@Sendable (FlashStage) -> Void)? = nil,
        onProgress: (@Sendable (Int) -> Void)? = nil
    ) throws {
        let bytes = payload.startIndex == 0 ? payload : Data(payload)
        guard bytes.count == FlashBackup.appSize else {
            throw FlashBackupError.invalidAppPayloadSize(bytes.count)
        }
        guard expectedBootloader.count == FlashBackup.bootloaderEnd else {
            throw FlashBackupError.bootloaderMismatch
        }

        onStage?(.lookingForAdapter)
        let firstRead = try readRange(start: 0, length: FlashBackup.bootloaderEnd)
        let secondRead = try readRange(start: 0, length: FlashBackup.bootloaderEnd)
        guard firstRead == secondRead else {
            throw FlashBackupError.unstableBootloaderRead
        }
        guard firstRead == expectedBootloader else {
            throw FlashBackupError.bootloaderMismatch
        }

        onStage?(.preparing(version: declaredVersion))
        try start(version: declaredVersion)
        onStage?(.writing)

        let total = bytes.count
        var lastPct = -1
        var pos = 0
        while pos < total {
            let end = min(pos + Self.reportLength, total)
            try sendFrame(Data(bytes[pos..<end]))
            guard try receiveFrame() != nil else {
                throw FlasherError.writeTimeout(sent: pos + Self.reportLength, total: total)
            }
            pos = end
            if let onProgress {
                let pct = min(100, pos * 100 / total)
                if pct != lastPct {
                    lastPct = pct
                    onProgress(pct)
                }
            }
        }
    }

    private func sendFrame(_ frame: Data) throws {
        if let logger {
            logger("[TX] " + Self.hexPrefix([UInt8](frame), maxBytes: frame.count))
        }
        try channel.send(frame)
    }

    private func receiveFrame() throws -> Data? {
        let raw = try channel.receive(timeoutMs: timeoutMs)
        if let logger {
            if let raw {
                logger("[RX] " + Self.hexPrefix([UInt8](raw), maxBytes: raw.count))
            } else {
                logger("[RX] <timeout>")
            }
        }
        return raw
    }

    private static func command(_ cmd: [UInt8], args: [UInt8]?) -> Data {
        var frame = Data(count: Self.reportLength)
        frame.replaceSubrange(0..<Self.magic.count, with: Self.magic)
        frame.replaceSubrange(Self.magic.count..<(Self.magic.count + cmd.count), with: cmd)
        if let args, !args.isEmpty {
            let start = Self.magic.count + cmd.count
            frame.replaceSubrange(start..<(start + args.count), with: args)
        }
        return frame
    }

    private func expect(_ cmd: [UInt8]) throws -> [UInt8] {
        guard let raw = try receiveFrame() else {
            throw FlasherError.noReply
        }
        let rep = [UInt8](raw)
        guard rep.count >= 6 else {
            throw FlasherError.unexpectedReply(hexPrefix: Self.hexPrefix(rep, maxBytes: 8))
        }
        for i in 0..<Self.magic.count where rep[i] != Self.magic[i] {
            throw FlasherError.unexpectedReply(hexPrefix: Self.hexPrefix(rep, maxBytes: 8))
        }
        if rep[4] != cmd[0] || rep[5] != cmd[1] {
            throw FlasherError.unexpectedCommand(
                got: Self.hexCommand(rep[4], rep[5]),
                expected: Self.hexCommand(cmd[0], cmd[1])
            )
        }
        return rep
    }

    private static func hexPrefix(_ bytes: [UInt8], maxBytes: Int) -> String {
        let count = min(maxBytes, bytes.count)
        return bytes.prefix(count)
            .map { byte -> String in
                let hex = String(byte, radix: 16, uppercase: true)
                return hex.count == 1 ? "0" + hex : hex
            }
            .joined(separator: " ")
    }

    private static func hexCommand(_ hi: UInt8, _ lo: UInt8) -> String {
        let a = String(hi, radix: 16, uppercase: false)
        let b = String(lo, radix: 16, uppercase: false)
        return (a.count == 1 ? "0" + a : a) + (b.count == 1 ? "0" + b : b)
    }
}
