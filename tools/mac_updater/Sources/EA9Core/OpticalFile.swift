import Foundation

public enum OpticalFileError: Error, LocalizedError, Equatable, Sendable {
    case invalidParameters(focalMm: Int, xpd10: Int)
    case invalidSize(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidParameters(let focalMm, let xpd10):
            return "invalid optical file parameters (focalMm=\(focalMm), xpd10=\(xpd10))"
        case .invalidSize(let size):
            return "unexpected optical file size: \(size) bytes"
        }
    }
}

/// Builds the 296-byte message 0x3B optical file (LF) for one slot,
/// bit-for-bit identical to v2.5.0 `tools/gen_optical.py` and `tools/win_updater/src/OpticalFile.cs`.
public enum OpticalFile {
    public static let size = 296

    /// Exit pupil choices in 0.1 mm tenths: 20 to 80 mm in 2.5 mm steps (25 values).
    public static let xpdChoices: [Int] = (0..<25).map { 200 + 25 * $0 }

    private static let travelUm = 4500
    private static let nf = 8
    private static let inf = 0x700
    private static let apEnd = 2645
    private static let vigMin = 30
    private static let vigMax = 70
    private static let lc3 = Int((512.0 * Foundation.log2(1.8)).rounded(.toNearestOrEven))
    private static let ynT1 = [382, 440, 528, 645, 803, 1008]
    private static let ynT2 = [382, 384, 397, 426, 473, 541]

    public static func autoXpd(focalMm: Int) -> Int {
        if focalMm <= 30 { return 300 }
        if focalMm <= 35 { return 350 }
        if focalMm <= 40 { return 400 }
        if focalMm <= 50 { return 450 }
        if focalMm <= 60 { return 500 }
        return 600
    }

    /// Formats a 0.1 mm exit pupil choice without locale-dependent decimal separators: `225 -> "22.5"`, `300 -> "30"`.
    public static func xpdText(_ xpd10: Int) -> String {
        xpd10 % 10 == 0 ? "\(xpd10 / 10)" : "\(xpd10 / 10).\(xpd10 % 10)"
    }

    /// Parses a decimal mm string (e.g. `"45"`, `"47.5"`, `"20.0"`) into 0.1 mm tenths if it matches `xpdChoices`.
    public static func parseXpd10(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        let xpd10: Int
        switch parts.count {
        case 1:
            guard parts[0].unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }),
                  let whole = Int(parts[0])
            else { return nil }
            let (scaled, overflow) = whole.multipliedReportingOverflow(by: 10)
            guard !overflow else { return nil }
            xpd10 = scaled
        case 2:
            guard !parts[0].isEmpty,
                  parts[1].count == 1,
                  parts[0].unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }),
                  parts[1].unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }),
                  let whole = Int(parts[0]),
                  let tenth = Int(parts[1])
            else { return nil }
            let (scaled, mulOverflow) = whole.multipliedReportingOverflow(by: 10)
            guard !mulOverflow else { return nil }
            let (combined, addOverflow) = scaled.addingReportingOverflow(tenth)
            guard !addOverflow else { return nil }
            xpd10 = combined
        default:
            return nil
        }
        return xpdChoices.contains(xpd10) ? xpd10 : nil
    }

    /// Recovers the 0.1 mm exit pupil choice from a 296-byte `LF` optical file's type-0 infinity entry.
    public static func xpd10(fromOptical optical: Data) -> Int? {
        let bytes = optical.startIndex == 0 ? optical : Data(optical)
        guard bytes.count == size else { return nil }
        // LF header (16) + ED chunk header (8) + ED header (8) + block header (10) + closest row (12) = 54
        let t0InfOffset = 16 + 8 + 8 + 10 + 12
        let t0Inf = Int(bytes[t0InfOffset]) | (Int(bytes[t0InfOffset + 1]) << 8)
        return xpdChoices.first { Int((Double($0) * 1.5).rounded(.toNearestOrEven)) == t0Inf }
    }

    /// `src/focus_dist.c focus_log2_q6`, bit for bit.
    private static func log2Q6(_ x: UInt32) -> Int {
        if x == 0 { return 0 }
        var e = 0
        var t = x
        while (t >> 1) != 0 {
            t >>= 1
            e += 1
        }
        var m: UInt32 = e <= 14 ? (x << (14 - e)) : (x >> (e - 14))
        var frac = 0
        for _ in 0..<7 {
            m = (m * m) >> 14
            frac <<= 1
            if m >= (2 << 14) {
                m >>= 1
                frac |= 1
            }
        }
        return ((e << 7) + frac + 1) >> 1
    }

    /// `src/focus_dist.c focus_distance_code`, from an extension in um.
    private static func distCode(xUm: Int, focalMm: Int) -> Int {
        if xUm == 0 { return inf }
        let fUm = UInt64(focalMm) * 1000
        let d = UInt64(focalMm) * (fUm + UInt64(xUm)) / UInt64(xUm)
        let code = 384 + log2Q6(UInt32(clamping: d)) - 638
        return min(max(code, 0), inf)
    }

    /// `xpd10`: exit pupil in 0.1 mm tenths. Uses banker's rounding (`.toNearestOrEven`)
    /// matching Python `round()` and C# `Math.Round`.
    public static func build(focalMm: Int, xpd10: Int) throws -> Data {
        guard focalMm > 0 && xpd10 > 0 else {
            throw OpticalFileError.invalidParameters(focalMm: focalMm, xpd10: xpd10)
        }

        let t0Near = fill(Int((Double(xpd10 + travelUm / 100) * 1.5).rounded(.toNearestOrEven)))
        let t0Inf = fill(Int((Double(xpd10) * 1.5).rounded(.toNearestOrEven)))
        let k = 6.0 - 0.06 * Double(min(max(focalMm, vigMin), vigMax))
        let rise = 512.0 * Foundation.log2(k)
        let span = Double(ynT1[5] - ynT1[0])

        var t1 = [Int](repeating: 0, count: 6)
        var t2 = [Int](repeating: 0, count: 6)
        for c in 0..<6 {
            t1[c] = Int((Double(lc3) + rise * (Double(ynT1[c] - ynT1[0]) / span)).rounded(.toNearestOrEven))
            t2[c] = Int((Double(lc3) + rise * (Double(ynT2[c] - ynT2[0]) / span)).rounded(.toNearestOrEven))
        }
        let endT = [fill(2646), fill(2572)]

        var data = Data()
        data.reserveCapacity(size)

        // LF header; its length is patched below.
        data.append(contentsOf: [UInt8(ascii: "L"), UInt8(ascii: "F")])
        appendU16(&data, 16)
        appendU32(&data, 0)
        appendU32(&data, 0x0b)
        appendU32(&data, 0x9140)

        // ED
        appendChunk(&data, tag: ("E", "D"), length: 8 + 6 * 34)
        appendU16(&data, 6, 1, nf, 2)
        appendBlock(&data, near: t0Near, inf: t0Inf)
        appendBlock(&data, near: t1, inf: t1)
        appendBlock(&data, near: t2, inf: t2)
        appendBlock(&data, near: t0Near, inf: t0Inf)
        appendBlock(&data, near: endT[0], inf: endT[1])
        appendBlock(&data, near: endT[0], inf: endT[1])

        // CS
        appendChunk(&data, tag: ("C", "S"), length: 8 + 2 * nf + 4)
        appendU16(&data, 1, nf, 2, 0)
        for i in 0..<nf {
            let x = (travelUm * (nf - 1 - i) + (nf - 1) / 2) / (nf - 1)
            appendU16(&data, distCode(xUm: x, focalMm: focalMm))
        }
        appendU16(&data, 0, apEnd)

        // LC
        appendChunk(&data, tag: ("L", "C"), length: 12)
        appendU16(&data, 1, 848, 1008, lc3, 3195, 0)

        // Check word placeholder, filled below.
        appendU32(&data, 0)

        guard data.count == size else {
            throw OpticalFileError.invalidSize(data.count)
        }

        writeU32(&data, UInt32(size - 16), at: 4)

        var checkWord: UInt32 = 0
        for offset in stride(from: 0, to: size - 4, by: 4) {
            checkWord ^= readU32(data, at: offset)
        }
        writeU32(&data, checkWord, at: size - 4)

        return data
    }

    private static func fill(_ value: Int) -> [Int] {
        [value, value, value, value, value, value]
    }

    private static func appendU16(_ data: inout Data, _ values: Int...) {
        appendU16(&data, values)
    }

    private static func appendU16(_ data: inout Data, _ values: [Int]) {
        for value in values {
            var le = UInt16(truncatingIfNeeded: value).littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
    }

    private static func appendU32(_ data: inout Data, _ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendChunk(_ data: inout Data, tag: (UnicodeScalar, UnicodeScalar), length: Int) {
        data.append(UInt8(tag.0.value))
        data.append(UInt8(tag.1.value))
        appendU16(&data, 8)
        appendU32(&data, UInt32(length))
    }

    /// One zoom point (0), two focus rows: index 0 (closest) and 7 (infinity).
    private static func appendBlock(_ data: inout Data, near: [Int], inf: [Int]) {
        appendU16(&data, 1, 2, 0, 0, nf - 1)
        appendU16(&data, near)
        appendU16(&data, inf)
    }

    private static func readU32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func writeU32(_ data: inout Data, _ value: UInt32, at offset: Int) {
        data[offset] = UInt8(value & 0xff)
        data[offset + 1] = UInt8((value >> 8) & 0xff)
        data[offset + 2] = UInt8((value >> 16) & 0xff)
        data[offset + 3] = UInt8((value >> 24) & 0xff)
    }
}
