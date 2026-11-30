import CryptoKit
import EA9Core
import XCTest

final class OpticalFileTests: XCTestCase {
    func testAutoXpdBoundariesAndChoices() {
        let cases: [(Int, Int)] = [
            (8, 300),
            (30, 300),
            (31, 350),
            (35, 350),
            (36, 400),
            (40, 400),
            (41, 450),
            (50, 450),
            (51, 500),
            (60, 500),
            (61, 600),
            (600, 600),
        ]
        for (focal, expected) in cases {
            XCTAssertEqual(
                OpticalFile.autoXpd(focalMm: focal),
                expected,
                "autoXpd(\(focal))"
            )
        }
        XCTAssertEqual(OpticalFile.xpdChoices.count, 25)
        XCTAssertEqual(OpticalFile.xpdChoices.first, 200)
        XCTAssertEqual(OpticalFile.xpdChoices.last, 800)
        XCTAssertEqual(OpticalFile.xpdChoices, (0..<25).map { 200 + 25 * $0 })
        XCTAssertEqual(OpticalFile.size, 296)
    }

    func testXpdTextAndParseXpd10() {
        XCTAssertEqual(OpticalFile.xpdText(200), "20")
        XCTAssertEqual(OpticalFile.xpdText(225), "22.5")
        XCTAssertEqual(OpticalFile.xpdText(300), "30")
        XCTAssertEqual(OpticalFile.xpdText(475), "47.5")
        XCTAssertEqual(OpticalFile.xpdText(800), "80")

        XCTAssertEqual(OpticalFile.parseXpd10("20"), 200)
        XCTAssertEqual(OpticalFile.parseXpd10("20.0"), 200)
        XCTAssertEqual(OpticalFile.parseXpd10("22.5"), 225)
        XCTAssertEqual(OpticalFile.parseXpd10(" 45 "), 450)
        XCTAssertEqual(OpticalFile.parseXpd10("47.5"), 475)
        XCTAssertEqual(OpticalFile.parseXpd10("80"), 800)

        XCTAssertNil(OpticalFile.parseXpd10(""))
        XCTAssertNil(OpticalFile.parseXpd10("43"))
        XCTAssertNil(OpticalFile.parseXpd10("47.50"))
        XCTAssertNil(OpticalFile.parseXpd10("17.5"))
        XCTAssertNil(OpticalFile.parseXpd10("82.5"))
        XCTAssertNil(OpticalFile.parseXpd10("abc"))
        XCTAssertNil(OpticalFile.parseXpd10("999999999999999999"))
        XCTAssertNil(OpticalFile.parseXpd10("999999999999999999.5"))
    }

    func testInvalidInputsThrow() {
        let invalidCases: [(Int, Int)] = [
            (0, 450),
            (50, 0),
            (-10, 450),
            (50, -1),
        ]
        for (focal, xpd10) in invalidCases {
            XCTAssertThrowsError(try OpticalFile.build(focalMm: focal, xpd10: xpd10)) { error in
                XCTAssertEqual(error as? OpticalFileError, .invalidParameters(focalMm: focal, xpd10: xpd10))
                XCTAssertNotNil((error as? LocalizedError)?.errorDescription)
            }
        }
    }

    func testGoldenParityWithV250GenOptical() throws {
        let cases: [(Int, Int, String)] = [
            (8, 200, "c7ee980a76fa34ee109e80064bfae45785515d6b67568e63edda4ddd60608838"),
            (25, 225, "fb39d3707c31520fd06821bbf5d369c06152fd3f25bf52ff13a28b362d76b398"),
            (30, 300, "0a75e547a7efe6642a14bff6b15e9f81cf31cdf62cc28ff4d8fe45340a139e1f"),
            (35, 350, "846a19a7a98d890e152882286c8aa2b6b2bf318acfe2117c0b97def72b5c64dd"),
            (40, 400, "39388e2e5b9c6dcea97f163d8cc51c5d321b06f9cefafa309a38c4be4e551eab"),
            (50, 450, "69a6645b2efcb8d3d2bd4252fc15faf5ba7197b0355330a6fce441e39ddfc613"),
            (50, 475, "92b0b181d5e97870f49482eb07f759d526410d2ae289f48de88f9b0f057b80fa"),
            (60, 500, "54cf37b48a2ea8bd66df63d63c792ba1ff0dded09be22376a4833adee3bdb7b0"),
            (70, 600, "f6a94fa46fb22fc9de1aead0a3da5ca9e1b68e1eb57f87f5bc69fa8c730e03ad"),
            (90, 775, "72ffbee53e31b59775dfe9448ebcc65ba26736b3cdbfeb88a3e04f9024567f81"),
            (135, 600, "98be7a66136a31f242416cd005630d379c38025d51681efe867fc5c5ed977901"),
            (600, 800, "f34ab6bd2efe9d45e4d44ba2402c5bf693be2be3b151c7078fbf18a7fc2c0b46"),
        ]

        for (focal, xpd10, expectedDigest) in cases {
            let data = try OpticalFile.build(focalMm: focal, xpd10: xpd10)
            XCTAssertEqual(data.count, OpticalFile.size, "size for (\(focal), \(xpd10))")
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(digest, expectedDigest, "SHA-256 mismatch for (\(focal), \(xpd10))")
        }
    }

    func testStringsLocaleDetection() {
        XCTAssertTrue(Strings.detectSystemChinese(preferredLanguages: ["zh-Hans-CN", "en-US"]))
        XCTAssertTrue(Strings.detectSystemChinese(preferredLanguages: ["zh-Hant-TW"]))
        XCTAssertFalse(Strings.detectSystemChinese(preferredLanguages: ["en-US"]))
        XCTAssertFalse(Strings.detectSystemChinese(preferredLanguages: ["en-US", "zh-Hans-CN"]))
        XCTAssertFalse(Strings.detectSystemChinese(preferredLanguages: []))
    }

    func testStringsBilingualFormatting() {
        let original = Strings.isChinese
        defer { Strings.isChinese = original }

        Strings.isChinese = false
        XCTAssertEqual(Strings.title(version: [2, 5, 0]), "Community EA9 Firmware Updater: v2.5.0")
        XCTAssertEqual(Strings.howToSwitch, "How to switch lenses?")
        XCTAssertEqual(Strings.homeReset, "Reset motor homing")
        XCTAssertEqual(Strings.helpFocalTitle, "Switching Lenses")
        XCTAssertTrue(Strings.helpHomeResetText.contains("f6.3"))
        XCTAssertEqual(
            Strings.focalRange(where: Strings.inSlot("f2.8"), min: 8, max: 600),
            "The focal length in the f2.8 row must be from 8 to 600 mm."
        )
        XCTAssertEqual(
            Strings.descSlot(aperture: "f2.8", focal: 35, xpd: "32.5", name: "M35"),
            "f2.8: 35 mm, exit pupil 32.5 mm, \"M35\""
        )

        Strings.isChinese = true
        XCTAssertEqual(Strings.title(version: [2, 5, 0]), "Community EA9 固件更新工具：v2.5.0")
        XCTAssertEqual(Strings.howToSwitch, "如何切换镜头？")
        XCTAssertEqual(Strings.homeReset, "重置马达归位")
        XCTAssertEqual(Strings.helpFocalTitle, "切换镜头")
        XCTAssertTrue(Strings.helpHomeResetText.contains("f6.3"))
        XCTAssertEqual(
            Strings.focalRange(where: Strings.inSlot("f2.8"), min: 8, max: 600),
            "f2.8 那一行的焦距必须在 8 到 600 mm 之间。"
        )
        XCTAssertEqual(
            Strings.descSlot(aperture: "f2.8", focal: 35, xpd: "32.5", name: "M35"),
            "f2.8：35 mm，出瞳 32.5 mm，“M35”"
        )
    }

    func testXpd10FromOpticalRoundTripsAll25Choices() throws {
        for xpd10 in OpticalFile.xpdChoices {
            let optical = try OpticalFile.build(focalMm: 50, xpd10: xpd10)
            XCTAssertEqual(OpticalFile.xpd10(fromOptical: optical), xpd10, "xpd10=\(xpd10)")
        }
        XCTAssertNil(OpticalFile.xpd10(fromOptical: Data(count: 10)))
        XCTAssertNil(OpticalFile.xpd10(fromOptical: Data(count: OpticalFile.size)))
    }
}
