import EA9Core
import Foundation
import XCTest

final class FirmwareTests: XCTestCase {
    private static let imageSize = 8192
    private static let defaultOffset = 0x1000

    private func makeConfig(
        hwVersion: Int = 2,
        focal: String = "50",
        name: String = "Initial Lens",
        xpd10: Int = 450
    ) throws -> LensConfig {
        var entries = (0..<LensConfig.slotCount).map { _ in
            LensFormEntry(focal: "", name: "", xpd10: 0)
        }
        entries[0] = LensFormEntry(focal: focal, name: name, xpd10: xpd10)
        return try LensConfig.fromForm(hwVersion: hwVersion, entries: entries).get()
    }

    private func makeSyntheticImage(
        config: LensConfig? = nil,
        offset: Int = defaultOffset,
        size: Int = imageSize
    ) throws -> (image: Data, encodedConfig: Data) {
        let cfg = try config ?? makeConfig()
        let encoded = try cfg.encode()
        var image = Data((0..<size).map { UInt8(($0 &* 37 &+ 13) & 0xFF) })
        image.replaceSubrange(offset..<(offset + encoded.count), with: encoded)
        return (image, encoded)
    }

    func testDeclaredVersion() {
        XCTAssertEqual(Firmware.declaredVersion, [2, 5, 0])
    }

    func testFindConfigAndPatchPreservesSurroundingBytes() throws {
        let (originalImage, originalBlock) = try makeSyntheticImage()
        let fw = try Firmware(image: originalImage)

        XCTAssertEqual(fw.cfgOffset, Self.defaultOffset)
        XCTAssertEqual(fw.image, originalImage)

        var multiEntries = (0..<LensConfig.slotCount).map { _ in
            LensFormEntry(focal: "", name: "", xpd10: 0)
        }
        multiEntries[0] = LensFormEntry(focal: "35", name: "Summicron 35", xpd10: 325)
        multiEntries[2] = LensFormEntry(focal: "90", name: "Elmarit 90", xpd10: 600)
        let newCfg = try LensConfig.fromForm(hwVersion: 1, entries: multiEntries).get()
        let expectedNewBlock = try newCfg.encode()

        let patched = try fw.patch(with: newCfg)

        XCTAssertEqual(patched.count, originalImage.count)
        XCTAssertEqual(
            patched[Self.defaultOffset..<(Self.defaultOffset + LensConfig.size)],
            expectedNewBlock
        )
        XCTAssertEqual(
            patched[0..<Self.defaultOffset],
            originalImage[0..<Self.defaultOffset]
        )
        XCTAssertEqual(
            patched[(Self.defaultOffset + LensConfig.size)..<patched.count],
            originalImage[(Self.defaultOffset + LensConfig.size)..<originalImage.count]
        )

        // Ensure fw.image was not mutated by patch(with:)
        XCTAssertEqual(fw.image, originalImage)
        XCTAssertEqual(
            fw.image[Self.defaultOffset..<(Self.defaultOffset + LensConfig.size)],
            originalBlock
        )
    }

    func testRejectsMissingMagic() throws {
        let blankImage = Data((0..<Self.imageSize).map { UInt8($0 & 0xFF) })

        for candidate in [blankImage, Data()] {
            XCTAssertThrowsError(try Firmware(image: candidate)) { error in
                XCTAssertEqual(error as? FirmwareError, .noConfigBlock)
                XCTAssertEqual(
                    (error as? LocalizedError)?.errorDescription,
                    "the firmware has no lens configuration block"
                )
            }
        }
    }

    func testRejectsDuplicateMagic() throws {
        var (image, _) = try makeSyntheticImage()
        image.replaceSubrange(0x100..<(0x100 + LensConfig.magic.count), with: LensConfig.magic)

        XCTAssertThrowsError(try Firmware(image: image)) { error in
            XCTAssertEqual(error as? FirmwareError, .duplicateMagic)
            XCTAssertEqual(
                (error as? LocalizedError)?.errorDescription,
                "the firmware holds the configuration magic more than once"
            )
        }
    }

    func testRejectsTruncatedBlock() throws {
        let (fullImage, _) = try makeSyntheticImage()
        let truncated = fullImage.prefix(Self.defaultOffset + LensConfig.size - 1)

        XCTAssertThrowsError(try Firmware(image: Data(truncated))) { error in
            XCTAssertEqual(error as? FirmwareError, .truncatedBlock)
            XCTAssertEqual(
                (error as? LocalizedError)?.errorDescription,
                "the lens configuration block runs past the end of the firmware"
            )
        }
    }

    func testRejectsInvalidHwVersion() throws {
        for badHw: UInt8 in [0, 3, 255] {
            var (image, _) = try makeSyntheticImage()
            image[Self.defaultOffset + 10] = badHw

            XCTAssertThrowsError(try Firmware(image: image)) { error in
                XCTAssertEqual(error as? FirmwareError, .unexpectedHeader(offset: Self.defaultOffset))
                XCTAssertEqual(
                    (error as? LocalizedError)?.errorDescription,
                    "the lens configuration block at 0x1000 has an unexpected header"
                )
            }
        }
    }

    func testRejectsNonZeroPadAndFormatsLowercaseHexOffset() throws {
        let hexOffset = 0x1a00
        var (image, _) = try makeSyntheticImage(offset: hexOffset, size: hexOffset + LensConfig.size + 64)
        image[hexOffset + 11] = 1

        XCTAssertThrowsError(try Firmware(image: image)) { error in
            XCTAssertEqual(error as? FirmwareError, .unexpectedHeader(offset: hexOffset))
            XCTAssertEqual(
                (error as? LocalizedError)?.errorDescription,
                "the lens configuration block at 0x1a00 has an unexpected header"
            )
        }
    }

    func testRejectsUnterminatedSlotName() throws {
        for slotIndex in [0, 3, LensConfig.slotCount - 1] {
            var (image, _) = try makeSyntheticImage()
            let lastNameByte =
                Self.defaultOffset
                + LensConfig.headerSize
                + slotIndex * LensConfig.slotSize
                + 2
                + LensConfig.nameField
                - 1
            image[lastNameByte] = UInt8(ascii: "X")

            XCTAssertThrowsError(try Firmware(image: image)) { error in
                XCTAssertEqual(error as? FirmwareError, .unterminatedName(offset: Self.defaultOffset))
                XCTAssertEqual(
                    (error as? LocalizedError)?.errorDescription,
                    "the lens configuration block at 0x1000 has an unterminated name"
                )
            }
        }
    }

    func testAcceptsHwVersion1And2() throws {
        for hw in LensConfig.hwVersions {
            let cfg = try makeConfig(hwVersion: hw)
            let (image, _) = try makeSyntheticImage(config: cfg)
            let fw = try Firmware(image: image)
            XCTAssertEqual(fw.cfgOffset, Self.defaultOffset)
        }
    }

    func testAcceptsDataSliceWithNonZeroStartIndex() throws {
        let (image, _) = try makeSyntheticImage()
        var padded = Data(repeating: 0xAA, count: 32)
        padded.append(image)
        let slice = padded[32..<padded.count]
        XCTAssertEqual(slice.startIndex, 32)

        let fw = try Firmware(image: slice)
        XCTAssertEqual(fw.cfgOffset, Self.defaultOffset)

        let newCfg = try makeConfig(hwVersion: 1, focal: "35", name: "Sliced", xpd10: 350)
        let patched = try fw.patch(with: newCfg)
        XCTAssertEqual(patched.count, image.count)
        XCTAssertEqual(
            patched[Self.defaultOffset..<(Self.defaultOffset + LensConfig.size)],
            try newCfg.encode()
        )
    }

    func testAcceptsBlockEndingExactlyAtImageEnd() throws {
        let exactSize = Self.defaultOffset + LensConfig.size
        let (image, _) = try makeSyntheticImage(offset: Self.defaultOffset, size: exactSize)
        let fw = try Firmware(image: image)
        XCTAssertEqual(fw.cfgOffset, Self.defaultOffset)

        let newCfg = try makeConfig(hwVersion: 1, focal: "28", name: "Edge Fit", xpd10: 225)
        let patched = try fw.patch(with: newCfg)
        XCTAssertEqual(patched.count, exactSize)
        XCTAssertEqual(patched[Self.defaultOffset..<exactSize], try newCfg.encode())
    }

    func testLoadResourceBundledAndChangelog() throws {
        let originalIsChinese = Strings.isChinese
        defer { Strings.isChinese = originalIsChinese }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EA9FirmwareTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: tempDir)
        }

        let (image, _) = try makeSyntheticImage()
        try image.write(to: tempDir.appendingPathComponent("firmware.bin"))
        try Data("Firmware 2.5 English notes\n".utf8)
            .write(to: tempDir.appendingPathComponent("changelog.txt"))
        try Data("固件 2.5 中文更新说明\n".utf8)
            .write(to: tempDir.appendingPathComponent("changelog.zh.txt"))

        let bundle = try XCTUnwrap(Bundle(url: tempDir))

        let loadedRaw = try Firmware.loadResource(named: "firmware.bin", bundle: bundle)
        XCTAssertEqual(loadedRaw, image)

        let bundledFw = try Firmware.loadBundled(bundle: bundle)
        XCTAssertEqual(bundledFw.cfgOffset, Self.defaultOffset)
        XCTAssertEqual(bundledFw.image, image)

        let enNotes = try Firmware.loadChangelog(isChinese: false, bundle: bundle)
        XCTAssertEqual(enNotes, "Firmware 2.5 English notes\n")

        let zhNotes = try Firmware.loadChangelog(isChinese: true, bundle: bundle)
        XCTAssertEqual(zhNotes, "固件 2.5 中文更新说明\n")

        Strings.isChinese = true
        XCTAssertEqual(try Firmware.loadChangelog(bundle: bundle), "固件 2.5 中文更新说明\n")
        Strings.isChinese = false
        XCTAssertEqual(try Firmware.loadChangelog(bundle: bundle), "Firmware 2.5 English notes\n")

        for missing in ["missing.bin", ""] {
            XCTAssertThrowsError(try Firmware.loadResource(named: missing, bundle: bundle)) { error in
                XCTAssertEqual(error as? FirmwareError, .missingResource(missing))
                XCTAssertEqual(
                    (error as? LocalizedError)?.errorDescription,
                    "missing embedded resource: \(missing)"
                )
            }
        }
    }
}
