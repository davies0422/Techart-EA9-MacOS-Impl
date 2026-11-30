import CryptoKit
import Foundation

public enum FlashBackupError: Error, LocalizedError, Equatable, Sendable {
    case invalidSize(Int)
    case blankBootloader
    case implausibleBootloader
    case invalidStackPointer(UInt32)
    case invalidResetVector(UInt32)
    case malformedManifest
    case checksumMismatch
    case invalidAppPayloadSize(Int)
    case unstableBootloaderRead
    case bootloaderMismatch

    public var errorDescription: String? {
        switch self {
        case .invalidSize(let size):
            return "backup must be exactly 128 KiB (\(FlashBackup.flashSize) bytes), got \(size)"
        case .blankBootloader:
            return "bootloader backup region is blank or erased"
        case .implausibleBootloader:
            return "bootloader backup region has implausibly little data"
        case .invalidStackPointer(let sp):
            return "backup has invalid SAMD21 initial stack pointer (0x\(String(sp, radix: 16)))"
        case .invalidResetVector(let rv):
            return "backup has invalid SAMD21 reset vector (0x\(String(rv, radix: 16)))"
        case .malformedManifest:
            return "missing or malformed SHA-256 manifest"
        case .checksumMismatch:
            return "backup SHA-256 does not match its sidecar manifest"
        case .invalidAppPayloadSize(let size):
            return "restore payload must be exactly \(FlashBackup.appSize) bytes, got \(size)"
        case .unstableBootloaderRead:
            return "bootloader changed between independent reads; check the USB connection"
        case .bootloaderMismatch:
            return "connected adapter bootloader does not match the backup file"
        }
    }
}

/// Validates and atomically stores 128 KB SAMD21 full-flash backups and `.sha256` sidecars.
public enum FlashBackup {
    public static let flashSize = 0x20000
    public static let bootloaderEnd = 0x5000
    public static let appBase = 0x5000
    public static let appEnd = 0x16000
    public static let appSize = appEnd - appBase

    private static let sramStart: UInt32 = 0x20000000
    private static let sramEnd: UInt32 = 0x20004000

    public static func manifestURL(for backupURL: URL) -> URL {
        URL(fileURLWithPath: backupURL.path + ".sha256")
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func makeManifest(for data: Data) -> String {
        sha256Hex(data) + "\n"
    }

    @discardableResult
    public static func verifyManifest(data: Data, manifestText: String) throws -> String {
        let trimmed = manifestText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let firstToken = trimmed.split(whereSeparator: { $0.isWhitespace }).first else {
            throw FlashBackupError.malformedManifest
        }
        let expected = String(firstToken).lowercased()
        guard expected.count == 64,
              expected.unicodeScalars.allSatisfy({
                  ($0.value >= 0x30 && $0.value <= 0x39) || ($0.value >= 0x61 && $0.value <= 0x66)
              })
        else {
            throw FlashBackupError.malformedManifest
        }
        let actual = sha256Hex(data)
        guard actual == expected else {
            throw FlashBackupError.checksumMismatch
        }
        return actual
    }

    public static func validateBackup(_ data: Data) throws -> (bootloader: Data, appPayload: Data) {
        let normalized = data.startIndex == 0 ? data : Data(data)
        guard normalized.count == flashSize else {
            throw FlashBackupError.invalidSize(normalized.count)
        }
        let boot = normalized.prefix(bootloaderEnd)
        if boot.allSatisfy({ $0 == 0xFF }) || boot.allSatisfy({ $0 == 0x00 }) {
            throw FlashBackupError.blankBootloader
        }
        var distinct = Set<UInt8>()
        for byte in boot {
            distinct.insert(byte)
            if distinct.count >= 8 { break }
        }
        if distinct.count < 8 {
            throw FlashBackupError.implausibleBootloader
        }

        let initialSP = readU32(boot, at: 0)
        guard initialSP > sramStart && initialSP <= sramEnd && initialSP % 4 == 0 else {
            throw FlashBackupError.invalidStackPointer(initialSP)
        }

        let resetVector = readU32(boot, at: 4)
        let resetAddr = resetVector & ~1
        guard (resetVector & 1) == 1 && resetAddr > 0 && resetAddr < UInt32(bootloaderEnd) else {
            throw FlashBackupError.invalidResetVector(resetVector)
        }

        let appPayload = Data(normalized[appBase..<appEnd])
        return (Data(boot), appPayload)
    }

    public static func writeBackupAtomically(data: Data, to url: URL) throws {
        _ = try validateBackup(data)
        let manifest = Data(makeManifest(for: data).utf8)
        try data.write(to: url, options: .atomic)
        try manifest.write(to: manifestURL(for: url), options: .atomic)
    }

    private static func readU32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
