import Foundation

public struct LensSlot: Equatable, Sendable {
    public var focalMm: Int
    public var name: String
    public var xpd10: Int

    public init(focalMm: Int = 0, name: String = "", xpd10: Int = 0) {
        self.focalMm = focalMm
        self.name = name
        self.xpd10 = xpd10
    }
}

public struct LensFormEntry: Equatable, Sendable {
    public var focal: String
    public var name: String
    public var xpd10: Int

    public init(focal: String, name: String, xpd10: Int) {
        self.focal = focal
        self.name = name
        self.xpd10 = xpd10
    }
}

public struct LensConfigError: Error, LocalizedError, Equatable, Sendable {
    public let message: String

    public init(message: String) {
        self.message = message
    }

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? {
        message
    }
}

public enum LensConfigDecodeError: Error, LocalizedError, Equatable, Sendable {
    case noConfigBlock
    case duplicateMagic
    case truncatedBlock
    case unexpectedHeader
    case corruptSlot(Int)

    public var errorDescription: String? {
        switch self {
        case .noConfigBlock:
            return "no lens configuration block found in adapter firmware"
        case .duplicateMagic:
            return "multiple configuration blocks found in adapter firmware"
        case .truncatedBlock:
            return "configuration block runs past end of firmware"
        case .unexpectedHeader:
            return "configuration block has an unexpected header"
        case .corruptSlot(let index):
            return "slot \(index) has corrupt or unsupported lens data"
        }
    }
}

public struct LensPreset: Codable, Equatable, Sendable {
    public struct Slot: Codable, Equatable, Sendable {
        public var focalMm: Int
        public var name: String
        public var xpd10: Int

        public init(focalMm: Int = 0, name: String = "", xpd10: Int = 0) {
            self.focalMm = focalMm
            self.name = name
            self.xpd10 = xpd10
        }
    }

    public var version: Int
    public var hwVersion: Int
    public var slots: [Slot]

    public init(version: Int = 1, hwVersion: Int, slots: [Slot]) {
        self.version = version
        self.hwVersion = hwVersion
        self.slots = slots
    }

    public init(from config: LensConfig) {
        self.version = 1
        self.hwVersion = config.hwVersion
        self.slots = config.slots.map {
            Slot(focalMm: $0.focalMm, name: $0.name, xpd10: $0.xpd10)
        }
    }

    public func toFormEntries() -> [LensFormEntry] {
        slots.map { slot in
            LensFormEntry(
                focal: slot.focalMm > 0 ? String(slot.focalMm) : "",
                name: slot.name,
                xpd10: slot.focalMm > 0 ? slot.xpd10 : OpticalFile.autoXpd(focalMm: 50)
            )
        }
    }

    public func encodeJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decodeJSON(_ data: Data) throws -> (preset: LensPreset, config: LensConfig) {
        let preset = try JSONDecoder().decode(LensPreset.self, from: data)
        guard preset.version == 1 else {
            throw LensConfigError("Unsupported preset version: \(preset.version)")
        }
        let entries = preset.toFormEntries()
        let config = try LensConfig.fromForm(hwVersion: preset.hwVersion, entries: entries).get()
        return (preset, config)
    }
}

/// The 2,908-byte lens configuration block (`struct lens_cfg` in `src/lens_cfg.h`)
/// read by the firmware at boot. Matches v2.5.0 `tools/win_updater/src/LensConfig.cs`
/// and `tools/win_updater/cfgblock.py` byte-for-byte.
public struct LensConfig: Equatable, Sendable {
    public static let magic = Data("CfgAnchor\0".utf8)
    public static let slotCount = 8
    public static let nameField = 64
    public static let nameMax = nameField - 1
    public static let slotSize = 2 + nameField + OpticalFile.size
    public static let headerSize = 12
    public static let size = headerSize + slotCount * slotSize

    public static let focalMinMm = 8
    public static let focalMaxMm = 600
    public static let defaultName = "Community EA9 Adapter"
    public static let hwVersions = [2, 1]

    /// The aperture that selects each slot on the camera (`lens_cfg.c AP_SEL`).
    public static let slotApertures = ["f2.5", "f2.8", "f3.2", "f3.5", "f4.0", "f4.5", "f5.0", "f5.6"]
    /// The aperture that resets motor homing on the camera (`lens_cfg.c AP_HOME_RESET`).
    public static let homeResetAperture = "f6.3"

    public let hwVersion: Int
    public let slots: [LensSlot]

    private init(hwVersion: Int, slots: [LensSlot]) {
        self.hwVersion = hwVersion
        self.slots = slots
    }

    /// Validates and normalizes form input following v2.5.0 `spec.md` and `LensConfig.cs`.
    /// Set slots stay in their configured row (slot 0 may be empty; firmware falls back to first set slot).
    public static func fromForm(
        hwVersion: Int,
        entries: [LensFormEntry]
    ) -> Result<LensConfig, LensConfigError> {
        guard hwVersions.contains(hwVersion) else {
            return .failure(LensConfigError(message: Strings.chooseHwVersion))
        }
        guard entries.count == slotCount else {
            return .failure(
                LensConfigError(message: "Invalid entries count: expected \(slotCount), got \(entries.count)")
            )
        }

        var slots = Array(repeating: LensSlot(), count: slotCount)
        for i in 0..<entries.count {
            let whereSlot = Strings.inSlot(slotApertures[i])
            let focalText = entries[i].focal.trimmingCharacters(in: .whitespacesAndNewlines)
            if focalText.isEmpty {
                continue
            }
            guard let mm = Int(focalText), mm >= 0 else {
                return .failure(LensConfigError(message: Strings.focalWhole(where: whereSlot)))
            }
            if mm == 0 {
                continue
            }
            if mm < focalMinMm || mm > focalMaxMm {
                return .failure(
                    LensConfigError(message: Strings.focalRange(where: whereSlot, min: focalMinMm, max: focalMaxMm))
                )
            }
            var name = entries[i].name.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty {
                name = defaultName
            }
            if let nameError = checkName(name, whereSlot: whereSlot) {
                return .failure(LensConfigError(message: nameError))
            }
            if !OpticalFile.xpdChoices.contains(entries[i].xpd10) {
                return .failure(LensConfigError(message: Strings.chooseXpd(where: whereSlot)))
            }
            slots[i] = LensSlot(focalMm: mm, name: name, xpd10: entries[i].xpd10)
        }

        let hasAnySet = slots.contains { $0.focalMm != 0 }
        if !hasAnySet {
            return .failure(LensConfigError(message: Strings.noLens))
        }

        return .success(LensConfig(hwVersion: hwVersion, slots: slots))
    }

    /// Returns `nil` if `name` is valid printable ASCII within `nameMax` characters, else the user-facing error message.
    public static func checkName(_ name: String, whereSlot: String) -> String? {
        if name.count > nameMax {
            return Strings.nameTooLong(where: whereSlot, max: nameMax)
        }
        if !name.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value <= 0x7E }) {
            return Strings.nameAscii(where: whereSlot)
        }
        return nil
    }

    /// Encodes the 2,908-byte `CfgAnchor` block identical to `v2.5.0` `cfgblock.py pack()`.
    public func encode() throws -> Data {
        guard Self.hwVersions.contains(hwVersion) else {
            throw LensConfigError(message: Strings.chooseHwVersion)
        }
        guard slots.count == Self.slotCount else {
            throw LensConfigError(message: "Invalid slot count: expected \(Self.slotCount), got \(slots.count)")
        }

        var buffer = Data(count: Self.size)
        buffer.replaceSubrange(0..<Self.magic.count, with: Self.magic)
        buffer[10] = UInt8(hwVersion)
        buffer[11] = 0

        for i in 0..<Self.slotCount {
            let slot = slots[i]
            let offset = Self.headerSize + i * Self.slotSize
            buffer[offset] = UInt8(slot.focalMm & 0xFF)
            buffer[offset + 1] = UInt8((slot.focalMm >> 8) & 0xFF)

            if let nameError = Self.checkName(slot.name, whereSlot: "") {
                throw LensConfigError(message: nameError)
            }
            let nameBytes = Data(slot.name.utf8)
            buffer.replaceSubrange((offset + 2)..<(offset + 2 + nameBytes.count), with: nameBytes)

            if slot.focalMm != 0 {
                let optical = try OpticalFile.build(focalMm: slot.focalMm, xpd10: slot.xpd10)
                let opticalOffset = offset + 2 + Self.nameField
                buffer.replaceSubrange(opticalOffset..<(opticalOffset + OpticalFile.size), with: optical)
            }
        }

        return buffer
    }

    /// One line per configured slot (trailing newline on each line), for the confirmation dialog.
    public func describe() -> String {
        var result = Strings.descAdapter(hwVersion) + "\n"
        for i in 0..<min(slots.count, Self.slotCount) {
            let slot = slots[i]
            if slot.focalMm != 0 {
                result += Strings.descSlot(
                    aperture: Self.slotApertures[i],
                    focal: slot.focalMm,
                    xpd: OpticalFile.xpdText(slot.xpd10),
                    name: slot.name
                ) + "\n"
            }
        }
        return result
    }

    /// Scans an application flash slice in ascending address order for `CfgAnchor\0`, returning the
    /// lowest-offset structurally & optically valid `LensConfig` block.
    ///
    /// Live adapter flash (`0x05000..<0x16000`) can legitimately retain a stale historical `CfgAnchor`
    /// in unerased tail pages beyond the active firmware image; because the running app always starts
    /// at `0x05000`, the lowest-offset valid block belongs to the active firmware.
    public static func decode(fromAppFlash data: Data) throws -> LensConfig {
        let bytes = data.startIndex == 0 ? data : Data(data)
        var searchStart = 0
        var firstError: LensConfigDecodeError?

        while searchStart + magic.count <= bytes.count,
              let range = bytes.range(of: magic, in: searchStart..<bytes.count)
        {
            let at = range.lowerBound
            searchStart = at + 1
            do {
                return try decodeSingleBlock(in: bytes, at: at)
            } catch let err as LensConfigDecodeError {
                if firstError == nil {
                    firstError = err
                }
            }
        }

        if let firstError {
            throw firstError
        }
        throw LensConfigDecodeError.noConfigBlock
    }

    private static func decodeSingleBlock(in bytes: Data, at: Int) throws -> LensConfig {
        guard at + size <= bytes.count else {
            throw LensConfigDecodeError.truncatedBlock
        }
        let hw = Int(bytes[at + 10])
        let pad = bytes[at + 11]
        guard hwVersions.contains(hw) && pad == 0 else {
            throw LensConfigDecodeError.unexpectedHeader
        }

        var decodedSlots: [LensSlot] = []
        decodedSlots.reserveCapacity(slotCount)
        for i in 0..<slotCount {
            let offset = at + headerSize + i * slotSize
            let mm = Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
            let nameSlice = bytes[(offset + 2)..<(offset + 2 + nameField)]
            guard nameSlice.last == 0 else {
                throw LensConfigDecodeError.corruptSlot(i)
            }
            let nulIdx = nameSlice.firstIndex(of: 0) ?? nameSlice.endIndex
            guard let name = String(bytes: nameSlice[nameSlice.startIndex..<nulIdx], encoding: .ascii),
                  checkName(name, whereSlot: "") == nil
            else {
                throw LensConfigDecodeError.corruptSlot(i)
            }
            let optOffset = offset + 2 + nameField
            let optSlice = Data(bytes[optOffset..<(optOffset + OpticalFile.size)])
            if mm == 0 {
                guard optSlice.allSatisfy({ $0 == 0 }) else {
                    throw LensConfigDecodeError.corruptSlot(i)
                }
                decodedSlots.append(LensSlot())
            } else {
                guard mm >= focalMinMm && mm <= focalMaxMm,
                      let xpd10 = OpticalFile.xpd10(fromOptical: optSlice),
                      let expected = try? OpticalFile.build(focalMm: mm, xpd10: xpd10),
                      expected == optSlice
                else {
                    throw LensConfigDecodeError.corruptSlot(i)
                }
                decodedSlots.append(LensSlot(focalMm: mm, name: name, xpd10: xpd10))
            }
        }
        return LensConfig(hwVersion: hw, slots: decodedSlots)
    }
}
