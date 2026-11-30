import Foundation

/// Diagnostic errors from the firmware image and resource layer.
/// Messages stay in English, matching `v2.5.0` `tools/win_updater/src/Firmware.cs` verbatim.
public enum FirmwareError: Error, LocalizedError, Equatable, Sendable {
    case missingResource(String)
    case noConfigBlock
    case duplicateMagic
    case truncatedBlock
    case unexpectedHeader(offset: Int)
    case unterminatedName(offset: Int)

    public var errorDescription: String? {
        switch self {
        case .missingResource(let name):
            return "missing embedded resource: \(name)"
        case .noConfigBlock:
            return "the firmware has no lens configuration block"
        case .duplicateMagic:
            return "the firmware holds the configuration magic more than once"
        case .truncatedBlock:
            return "the lens configuration block runs past the end of the firmware"
        case .unexpectedHeader(let offset):
            return "the lens configuration block at 0x\(String(offset, radix: 16)) has an unexpected header"
        case .unterminatedName(let offset):
            return "the lens configuration block at 0x\(String(offset, radix: 16)) has an unterminated name"
        }
    }
}

/// The bundled release firmware image and its embedded `CfgAnchor` lens configuration block.
/// Mirrors `v2.5.0` `tools/win_updater/src/Firmware.cs`.
public struct Firmware: Sendable {
    /// The version START declares to the bootloader (what `ea9flash.py --check` reports).
    public static let declaredVersion: [UInt8] = [2, 5, 0]

    public let image: Data
    public let cfgOffset: Int

    /// Locates the `CfgAnchor` configuration block in `image` and validates its header and slot names.
    public init(image: Data) throws {
        let normalized = image.startIndex == 0 ? image : Data(image)
        let offset = try Self.findConfig(in: normalized)
        self.image = normalized
        self.cfgOffset = offset
    }

    /// Loads `firmware.bin` from `bundle`.
    public static func loadBundled(bundle: Bundle = .main) throws -> Firmware {
        try Firmware(image: loadResource(named: "firmware.bin", bundle: bundle))
    }

    /// Loads the release notes (`changelog.zh.txt` or `changelog.txt`) from `bundle`.
    public static func loadChangelog(
        isChinese: Bool = Strings.isChinese,
        bundle: Bundle = .main
    ) throws -> String {
        let name = isChinese ? "changelog.zh.txt" : "changelog.txt"
        let data = try loadResource(named: name, bundle: bundle)
        return String(decoding: data, as: UTF8.self)
    }

    /// Loads a named resource from `bundle` by splitting its filename and extension.
    public static func loadResource(named name: String, bundle: Bundle = .main) throws -> Data {
        guard !name.isEmpty else {
            throw FirmwareError.missingResource(name)
        }
        let nsName = name as NSString
        let ext = nsName.pathExtension
        let resource = ext.isEmpty ? name : nsName.deletingPathExtension
        guard let url = bundle.url(forResource: resource, withExtension: ext.isEmpty ? nil : ext) else {
            throw FirmwareError.missingResource(name)
        }
        return try Data(contentsOf: url)
    }

    /// Returns a copy of `image` with `config` encoded in place at `cfgOffset`.
    public func patch(with config: LensConfig) throws -> Data {
        let block = try config.encode()
        var outImage = image
        outImage.replaceSubrange(cfgOffset..<(cfgOffset + block.count), with: block)
        return outImage
    }

    private static func findConfig(in image: Data) throws -> Int {
        let magic = LensConfig.magic
        guard let firstRange = image.range(of: magic) else {
            throw FirmwareError.noConfigBlock
        }
        let found = firstRange.lowerBound
        let nextStart = found + 1
        if nextStart + magic.count <= image.count,
           image.range(of: magic, in: nextStart..<image.count) != nil
        {
            throw FirmwareError.duplicateMagic
        }
        if found + LensConfig.size > image.count {
            throw FirmwareError.truncatedBlock
        }
        let hw = Int(image[found + 10])
        let pad = image[found + 11]
        if !LensConfig.hwVersions.contains(hw) || pad != 0 {
            throw FirmwareError.unexpectedHeader(offset: found)
        }
        for i in 0..<LensConfig.slotCount {
            let nameOffset = found + LensConfig.headerSize + i * LensConfig.slotSize + 2
            if image[nameOffset + LensConfig.nameField - 1] != 0 {
                throw FirmwareError.unterminatedName(offset: found)
            }
        }
        return found
    }
}
