import CryptoKit
@testable import EA9Core
import Foundation
import XCTest

final class FlashBackupTests: XCTestCase {
    private func makeValidBackup(
        sp: UInt32 = 0x20003170,
        resetVector: UInt32 = 0x00000401
    ) -> Data {
        var data = Data((0..<FlashBackup.flashSize).map { UInt8(($0 &* 37 &+ 13) & 0xFF) })
        withUnsafeBytes(of: sp.littleEndian) { data.replaceSubrange(0..<4, with: $0) }
        withUnsafeBytes(of: resetVector.littleEndian) { data.replaceSubrange(4..<8, with: $0) }
        return data
    }

    func testValidateBackupAcceptsValidSAMD21Image() throws {
        let image = makeValidBackup()
        let (bootloader, appPayload) = try FlashBackup.validateBackup(image)
        XCTAssertEqual(bootloader.count, FlashBackup.bootloaderEnd)
        XCTAssertEqual(appPayload.count, FlashBackup.appSize)
        XCTAssertEqual(bootloader, image.prefix(FlashBackup.bootloaderEnd))
        XCTAssertEqual(appPayload, image[FlashBackup.appBase..<FlashBackup.appEnd])
    }

    func testValidateBackupRejectsInvalidImages() {
        // Wrong size
        XCTAssertThrowsError(try FlashBackup.validateBackup(Data(count: FlashBackup.flashSize - 1))) { err in
            XCTAssertEqual(err as? FlashBackupError, .invalidSize(FlashBackup.flashSize - 1))
        }

        // All-0xFF or all-0x00 bootloader
        for fill: UInt8 in [0xFF, 0x00] {
            var img = makeValidBackup()
            img.replaceSubrange(0..<FlashBackup.bootloaderEnd, with: Data(repeating: fill, count: FlashBackup.bootloaderEnd))
            XCTAssertThrowsError(try FlashBackup.validateBackup(img)) { err in
                XCTAssertEqual(err as? FlashBackupError, .blankBootloader)
            }
        }

        // Low-entropy bootloader (fewer than 8 distinct bytes)
        var lowEntropy = makeValidBackup()
        lowEntropy.replaceSubrange(8..<FlashBackup.bootloaderEnd, with: Data(repeating: 0xAA, count: FlashBackup.bootloaderEnd - 8))
        XCTAssertThrowsError(try FlashBackup.validateBackup(lowEntropy)) { err in
            XCTAssertEqual(err as? FlashBackupError, .implausibleBootloader)
        }

        // Invalid SP (outside SRAM or unaligned)
        for badSP: UInt32 in [0x20000000, 0x20004004, 0x20003171, 0x00001000] {
            XCTAssertThrowsError(try FlashBackup.validateBackup(makeValidBackup(sp: badSP))) { err in
                XCTAssertEqual(err as? FlashBackupError, .invalidStackPointer(badSP))
            }
        }

        // Invalid reset vector (even / non-Thumb or outside bootloader)
        for badReset: UInt32 in [0x00000001, 0x00000400, 0x00005001] {
            XCTAssertThrowsError(try FlashBackup.validateBackup(makeValidBackup(resetVector: badReset))) { err in
                XCTAssertEqual(err as? FlashBackupError, .invalidResetVector(badReset))
            }
        }
    }

    func testManifestRoundTripAndTamperRejection() throws {
        let image = makeValidBackup()
        let manifest = FlashBackup.makeManifest(for: image)
        let expectedHex = SHA256.hash(data: image).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(FlashBackup.sha256Hex(image), expectedHex)
        XCTAssertEqual(try FlashBackup.verifyManifest(data: image, manifestText: manifest), expectedHex)

        // Tampered data fails
        var modified = image
        modified[FlashBackup.appBase] ^= 0xFF
        XCTAssertThrowsError(try FlashBackup.verifyManifest(data: modified, manifestText: manifest)) { err in
            XCTAssertEqual(err as? FlashBackupError, .checksumMismatch)
        }

        // Malformed manifest fails
        XCTAssertThrowsError(try FlashBackup.verifyManifest(data: image, manifestText: "not-a-sha")) { err in
            XCTAssertEqual(err as? FlashBackupError, .malformedManifest)
        }

        // Atomic write writes both .bin and .bin.sha256
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EA9BackupTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: tmpDir) }

        let outURL = tmpDir.appendingPathComponent("ea9_backup.bin")
        try FlashBackup.writeBackupAtomically(data: image, to: outURL)
        let saved = try Data(contentsOf: outURL)
        let savedManifest = try String(contentsOf: FlashBackup.manifestURL(for: outURL), encoding: .utf8)
        XCTAssertEqual(saved, image)
        XCTAssertEqual(try FlashBackup.verifyManifest(data: saved, manifestText: savedManifest), expectedHex)
    }
}
