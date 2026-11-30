import CryptoKit
import EA9Core
import XCTest

final class LensConfigTests: XCTestCase {
    private var originalIsChinese = false

    override func setUp() {
        super.setUp()
        originalIsChinese = Strings.isChinese
        Strings.isChinese = false
    }

    override func tearDown() {
        Strings.isChinese = originalIsChinese
        super.tearDown()
    }

    private func emptyEntries() -> [LensFormEntry] {
        (0..<LensConfig.slotCount).map { _ in LensFormEntry(focal: "", name: "", xpd10: 0) }
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func testConstants() {
        XCTAssertEqual(LensConfig.magic, Data("CfgAnchor\0".utf8))
        XCTAssertEqual(LensConfig.magic.count, 10)
        XCTAssertEqual(LensConfig.slotCount, 8)
        XCTAssertEqual(LensConfig.nameField, 64)
        XCTAssertEqual(LensConfig.nameMax, 63)
        XCTAssertEqual(LensConfig.slotSize, 362)
        XCTAssertEqual(LensConfig.headerSize, 12)
        XCTAssertEqual(LensConfig.size, 2908)
        XCTAssertEqual(LensConfig.focalMinMm, 8)
        XCTAssertEqual(LensConfig.focalMaxMm, 600)
        XCTAssertEqual(LensConfig.defaultName, "Community EA9 Adapter")
        XCTAssertEqual(LensConfig.hwVersions, [2, 1])
        XCTAssertEqual(LensConfig.homeResetAperture, "f6.3")
        XCTAssertEqual(
            LensConfig.slotApertures,
            ["f2.5", "f2.8", "f3.2", "f3.5", "f4.0", "f4.5", "f5.0", "f5.6"]
        )
    }

    func testSingleConfiguredSlotStaysInItsOwnRowAndMatchesV250Cfgblock() throws {
        var entries = emptyEntries()
        entries[4] = LensFormEntry(focal: "50", name: "", xpd10: 475)

        let config = try LensConfig.fromForm(hwVersion: 2, entries: entries).get()
        XCTAssertEqual(config.hwVersion, 2)
        XCTAssertEqual(config.slots[0], LensSlot(focalMm: 0, name: "", xpd10: 0))
        XCTAssertEqual(config.slots[4], LensSlot(focalMm: 50, name: LensConfig.defaultName, xpd10: 475))
        for i in 0..<LensConfig.slotCount where i != 4 {
            XCTAssertEqual(config.slots[i], LensSlot(focalMm: 0, name: "", xpd10: 0))
        }

        let encoded = try config.encode()
        XCTAssertEqual(encoded.count, 2908)
        XCTAssertEqual(
            sha256Hex(encoded),
            "019f47ca511d20f73151cd8e6f158fe82289457924c94de7089b73620a91d997"
        )

        let expectedDesc =
            Strings.descAdapter(2) + "\n" +
            Strings.descSlot(aperture: "f4.0", focal: 50, xpd: "47.5", name: LensConfig.defaultName) + "\n"
        XCTAssertEqual(config.describe(), expectedDesc)
    }

    func testEncodeMatchesV250CfgblockMultiHw1() throws {
        var entries = emptyEntries()
        entries[1] = LensFormEntry(focal: "35", name: "Summicron 35", xpd10: 325)
        entries[3] = LensFormEntry(focal: "50", name: "Sonnar 50", xpd10: 475)

        let config = try LensConfig.fromForm(hwVersion: 1, entries: entries).get()
        XCTAssertEqual(config.hwVersion, 1)
        XCTAssertEqual(config.slots[0], LensSlot(focalMm: 0, name: "", xpd10: 0))
        XCTAssertEqual(config.slots[1], LensSlot(focalMm: 35, name: "Summicron 35", xpd10: 325))
        XCTAssertEqual(config.slots[3], LensSlot(focalMm: 50, name: "Sonnar 50", xpd10: 475))

        let encoded = try config.encode()
        XCTAssertEqual(encoded.count, 2908)
        XCTAssertEqual(
            sha256Hex(encoded),
            "8acc5d73ff63cb3eee5b357242f487451fc9f69905e0e6f7c796bf10f696434b"
        )
    }

    func testEmptyOrZeroFocalClearsNameAndXpdAndPreservesSlotIndex() throws {
        var entries = emptyEntries()
        entries[0] = LensFormEntry(focal: "0", name: "Ignored", xpd10: 450)
        entries[1] = LensFormEntry(focal: "35", name: "  Trimmed  ", xpd10: 350)
        entries[2] = LensFormEntry(focal: "", name: "徕卡忽略", xpd10: 999)

        let config = try LensConfig.fromForm(hwVersion: 2, entries: entries).get()
        XCTAssertEqual(config.slots[0], LensSlot(focalMm: 0, name: "", xpd10: 0))
        XCTAssertEqual(config.slots[1], LensSlot(focalMm: 35, name: "Trimmed", xpd10: 350))
        XCTAssertEqual(config.slots[2], LensSlot(focalMm: 0, name: "", xpd10: 0))
    }

    func testInclusiveFocalBounds8And600Succeed() throws {
        var entries = emptyEntries()
        entries[0] = LensFormEntry(focal: "8", name: "Fisheye 8", xpd10: 200)
        entries[7] = LensFormEntry(focal: "600", name: "Tele 600", xpd10: 800)

        let config = try LensConfig.fromForm(hwVersion: 2, entries: entries).get()
        XCTAssertEqual(config.slots[0].focalMm, 8)
        XCTAssertEqual(config.slots[7].focalMm, 600)
        XCTAssertEqual(try config.encode().count, 2908)
    }

    func testValidationErrors() throws {
        // Invalid HW version
        var validEntries = emptyEntries()
        validEntries[0] = LensFormEntry(focal: "50", name: "", xpd10: 450)
        let badHw = LensConfig.fromForm(hwVersion: 3, entries: validEntries)
        XCTAssertEqual(badHw, .failure(LensConfigError(message: Strings.chooseHwVersion)))

        // Wrong entries.count
        let badCount = LensConfig.fromForm(hwVersion: 2, entries: [])
        if case .failure = badCount {
            // expected
        } else {
            XCTFail("Expected wrong entries count to fail")
        }

        // Empty or all-zero slots
        let emptyResult = LensConfig.fromForm(hwVersion: 2, entries: emptyEntries())
        XCTAssertEqual(emptyResult, .failure(LensConfigError(message: Strings.noLens)))

        var zeroEntries = emptyEntries()
        zeroEntries[0] = LensFormEntry(focal: "0", name: "Ignored", xpd10: 450)
        zeroEntries[2] = LensFormEntry(focal: "  ", name: "Ignored", xpd10: 450)
        let zeroResult = LensConfig.fromForm(hwVersion: 2, entries: zeroEntries)
        XCTAssertEqual(zeroResult, .failure(LensConfigError(message: Strings.noLens)))

        // Focal range and whole-number errors in slot 1 (f2.8)
        let slot1Where = Strings.inSlot("f2.8")
        XCTAssertEqual(slot1Where, " in the f2.8 row")

        for outOfRange in ["7", "601"] {
            var entries = emptyEntries()
            entries[1] = LensFormEntry(focal: outOfRange, name: "", xpd10: 450)
            let res = LensConfig.fromForm(hwVersion: 2, entries: entries)
            XCTAssertEqual(
                res,
                .failure(LensConfigError(message: Strings.focalRange(where: slot1Where, min: 8, max: 600))),
                "focal=\(outOfRange)"
            )
        }

        for nonWhole in ["-5", "abc", "50.5"] {
            var entries = emptyEntries()
            entries[1] = LensFormEntry(focal: nonWhole, name: "", xpd10: 450)
            let res = LensConfig.fromForm(hwVersion: 2, entries: entries)
            XCTAssertEqual(
                res,
                .failure(LensConfigError(message: Strings.focalWhole(where: slot1Where))),
                "focal=\(nonWhole)"
            )
        }

        // Non-ASCII lens name
        var nonAsciiEntries = emptyEntries()
        nonAsciiEntries[0] = LensFormEntry(focal: "50", name: "徕卡50", xpd10: 450)
        let slot0Where = Strings.inSlot("f2.5")
        XCTAssertEqual(
            LensConfig.fromForm(hwVersion: 2, entries: nonAsciiEntries),
            .failure(LensConfigError(message: Strings.nameAscii(where: slot0Where)))
        )

        // Control character and DEL (0x7F) in lens name
        for badCharName in ["Leica\u{0007}", "Leica\u{007F}"] {
            var entries = emptyEntries()
            entries[0] = LensFormEntry(focal: "50", name: badCharName, xpd10: 450)
            XCTAssertEqual(
                LensConfig.fromForm(hwVersion: 2, entries: entries),
                .failure(LensConfigError(message: Strings.nameAscii(where: slot0Where)))
            )
        }

        // Name length boundary: 64 fails, 63 succeeds
        let name64 = String(repeating: "A", count: 64)
        var longEntries = emptyEntries()
        longEntries[0] = LensFormEntry(focal: "50", name: name64, xpd10: 450)
        XCTAssertEqual(
            LensConfig.fromForm(hwVersion: 2, entries: longEntries),
            .failure(LensConfigError(message: Strings.nameTooLong(where: slot0Where, max: 63)))
        )

        let name63 = String(repeating: "A", count: 63)
        var okEntries = emptyEntries()
        okEntries[0] = LensFormEntry(focal: "50", name: name63, xpd10: 450)
        let maxLenConfig = try LensConfig.fromForm(hwVersion: 2, entries: okEntries).get()
        XCTAssertEqual(maxLenConfig.slots[0].name, name63)
        let encoded = try maxLenConfig.encode()
        XCTAssertEqual(encoded[14 + 63], 0)

        // Invalid XPD
        var badXpdEntries = emptyEntries()
        badXpdEntries[1] = LensFormEntry(focal: "50", name: "Test", xpd10: 430)
        let badXpd = LensConfig.fromForm(hwVersion: 2, entries: badXpdEntries)
        XCTAssertEqual(badXpd, .failure(LensConfigError(message: Strings.chooseXpd(where: slot1Where))))
    }

    func testDescribeMultipleSlotsBilingual() throws {
        var entries = emptyEntries()
        entries[1] = LensFormEntry(focal: "35", name: "Summicron 35", xpd10: 325)
        entries[3] = LensFormEntry(focal: "50", name: "Sonnar 50", xpd10: 450)
        let config = try LensConfig.fromForm(hwVersion: 1, entries: entries).get()

        Strings.isChinese = false
        XCTAssertEqual(
            config.describe(),
            "Adapter version: 1\n" +
            "f2.8: 35 mm, exit pupil 32.5 mm, \"Summicron 35\"\n" +
            "f3.5: 50 mm, exit pupil 45 mm, \"Sonnar 50\"\n"
        )

        Strings.isChinese = true
        XCTAssertEqual(
            config.describe(),
            "转接环版本：1\n" +
            "f2.8：35 mm，出瞳 32.5 mm，“Summicron 35”\n" +
            "f3.5：50 mm，出瞳 45 mm，“Sonnar 50”\n"
        )
    }

    func testCheckNameDirectly() {
        XCTAssertNil(LensConfig.checkName("Leica M 50mm f/1.4 ~!", whereSlot: ""))
        XCTAssertEqual(
            LensConfig.checkName(String(repeating: "x", count: 64), whereSlot: " in the f2.5 row"),
            Strings.nameTooLong(where: " in the f2.5 row", max: 63)
        )
        XCTAssertEqual(
            LensConfig.checkName("徕卡50", whereSlot: " in the f2.5 row"),
            Strings.nameAscii(where: " in the f2.5 row")
        )
        XCTAssertEqual(
            LensConfig.checkName("Bad\u{007F}", whereSlot: " in the f2.5 row"),
            Strings.nameAscii(where: " in the f2.5 row")
        )
    }

    func testDecodeAppFlashRoundTripsSparseAndHalfMmSlots() throws {
        var entries = emptyEntries()
        entries[0] = LensFormEntry(focal: "35", name: "Summicron 35", xpd10: 325)
        entries[4] = LensFormEntry(focal: "50", name: "Sonnar 50", xpd10: 475)
        let original = try LensConfig.fromForm(hwVersion: 1, entries: entries).get()
        let block = try original.encode()

        var appFlash = Data((0..<FlashBackup.appSize).map { UInt8(($0 &* 13 &+ 7) & 0xFF) })
        appFlash.replaceSubrange(0x0d64..<(0x0d64 + block.count), with: block)

        let decoded = try LensConfig.decode(fromAppFlash: appFlash)
        XCTAssertEqual(decoded, original)
    }

    func testDecodeAppFlashPrefersLowestOffsetValidBlockOverStaleHistoricalBlock() throws {
        var activeEntries = emptyEntries()
        activeEntries[0] = LensFormEntry(focal: "35", name: "Active 35", xpd10: 350)
        let activeConfig = try LensConfig.fromForm(hwVersion: 2, entries: activeEntries).get()
        let activeBlock = try activeConfig.encode()

        var staleEntries = emptyEntries()
        staleEntries[0] = LensFormEntry(focal: "50", name: "Stale 50", xpd10: 450)
        let staleConfig = try LensConfig.fromForm(hwVersion: 1, entries: staleEntries).get()
        let staleBlock = try staleConfig.encode()

        var appFlash = Data(repeating: 0xFF, count: FlashBackup.appSize)
        appFlash.replaceSubrange(0x05d64..<(0x05d64 + activeBlock.count), with: activeBlock)
        appFlash.replaceSubrange(0x0d000..<(0x0d000 + staleBlock.count), with: staleBlock)

        let decoded = try LensConfig.decode(fromAppFlash: appFlash)
        XCTAssertEqual(decoded, activeConfig)
    }

    func testDecodeRejectsStockFirmwareWithoutCfgAnchor() {
        let stockApp = Data((0..<FlashBackup.appSize).map { UInt8($0 & 0xFF) })
        XCTAssertThrowsError(try LensConfig.decode(fromAppFlash: stockApp)) { err in
            XCTAssertEqual(err as? LensConfigDecodeError, .noConfigBlock)
        }
    }

    func testDecodeRejectsCorruptOpticalBytes() throws {
        var entries = emptyEntries()
        entries[2] = LensFormEntry(focal: "35", name: "Summicron", xpd10: 350)
        let original = try LensConfig.fromForm(hwVersion: 2, entries: entries).get()
        var block = try original.encode()
        // Corrupt a byte inside slot 2's 296-byte optical file
        let slot2OptOffset = LensConfig.headerSize + 2 * LensConfig.slotSize + 2 + LensConfig.nameField
        block[slot2OptOffset + 100] ^= 0xFF

        XCTAssertThrowsError(try LensConfig.decode(fromAppFlash: block)) { err in
            XCTAssertEqual(err as? LensConfigDecodeError, .corruptSlot(2))
        }
    }

    func testLensPresetJSONRoundTripAndValidation() throws {
        var entries = emptyEntries()
        entries[0] = LensFormEntry(focal: "35", name: "Voigtlander 35", xpd10: 325)
        entries[5] = LensFormEntry(focal: "90", name: "Elmarit 90", xpd10: 600)
        let config = try LensConfig.fromForm(hwVersion: 2, entries: entries).get()

        let preset = LensPreset(from: config)
        let jsonData = try preset.encodeJSON()
        let (decodedPreset, decodedConfig) = try LensPreset.decodeJSON(jsonData)
        XCTAssertEqual(decodedPreset, preset)
        XCTAssertEqual(decodedConfig, config)

        XCTAssertThrowsError(try LensPreset.decodeJSON(Data("not json".utf8)))

        let badPreset = LensPreset(
            hwVersion: 2,
            slots: [LensPreset.Slot(focalMm: 35, name: "BadXpd", xpd10: 430)] + Array(repeating: .init(), count: 7)
        )
        let badJson = try badPreset.encodeJSON()
        XCTAssertThrowsError(try LensPreset.decodeJSON(badJson))
    }
}
