import Foundation

public enum PatchCLIError: Error, LocalizedError, Equatable, Sendable {
    case usage(String)

    public var errorDescription: String? {
        switch self {
        case .usage(let message):
            return message
        }
    }
}

public struct PatchCLIOptions: Equatable, Sendable {
    public let inPath: String?
    public let outPath: String
    public let config: LensConfig
}

/// Pure argument parser for `EA9Updater --patch ...` so CLI validation is unit-testable.
public enum PatchCLI {
    public static func parse(_ args: [String]) throws -> PatchCLIOptions {
        var inPath: String?
        var outPath: String?
        var hwVersion = 2
        var singleFocal: String?
        var singleXpd10: Int?
        var singleName: String?
        var slotSpecs: [String] = []

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--in":
                i += 1
                guard i < args.count, !args[i].isEmpty else {
                    throw PatchCLIError.usage("Missing value for --in")
                }
                inPath = args[i]
            case "--out":
                i += 1
                guard i < args.count, !args[i].isEmpty else {
                    throw PatchCLIError.usage("Missing value for --out")
                }
                outPath = args[i]
            case "--hw":
                i += 1
                guard i < args.count, let v = Int(args[i]) else {
                    throw PatchCLIError.usage("Invalid value for --hw (expected 1 or 2)")
                }
                hwVersion = v
            case "--focal":
                i += 1
                guard i < args.count else { throw PatchCLIError.usage("Missing value for --focal") }
                singleFocal = args[i]
            case "--xpd":
                i += 1
                guard i < args.count, let v = OpticalFile.parseXpd10(args[i]) else {
                    throw PatchCLIError.usage("Invalid value for --xpd (expected 20..80 in 2.5 mm steps)")
                }
                singleXpd10 = v
            case "--name":
                i += 1
                guard i < args.count else { throw PatchCLIError.usage("Missing value for --name") }
                singleName = args[i]
            case "--slot":
                i += 1
                guard i < args.count else { throw PatchCLIError.usage("Missing value for --slot") }
                slotSpecs.append(args[i])
            default:
                throw PatchCLIError.usage("Unknown argument: \(arg)")
            }
            i += 1
        }

        guard let outPath, !outPath.isEmpty else {
            throw PatchCLIError.usage("Missing required --out <path>")
        }

        if singleFocal != nil && !slotSpecs.isEmpty {
            throw PatchCLIError.usage("Cannot combine --focal with --slot")
        }
        if !slotSpecs.isEmpty && (singleXpd10 != nil || singleName != nil) {
            throw PatchCLIError.usage("Cannot combine --xpd or --name with --slot (set them inside each --slot)")
        }

        var entries = Array(
            repeating: LensFormEntry(focal: "", name: "", xpd10: 0),
            count: LensConfig.slotCount
        )

        if let focal = singleFocal {
            guard let focalMm = Int(focal.trimmingCharacters(in: .whitespaces)) else {
                throw PatchCLIError.usage("Invalid --focal value: \(focal)")
            }
            let xpd10 = singleXpd10 ?? OpticalFile.autoXpd(focalMm: focalMm)
            entries[0] = LensFormEntry(focal: focal, name: singleName ?? "", xpd10: xpd10)
        } else if !slotSpecs.isEmpty {
            var seenSlots = Set<Int>()
            for spec in slotSpecs {
                let parts = spec.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 2 else {
                    throw PatchCLIError.usage("Invalid --slot '\(spec)' (expected aperture:focal[:xpd][:name])")
                }
                let ap = parts[0].lowercased()
                guard let slotIdx = LensConfig.slotApertures.firstIndex(of: ap) else {
                    throw PatchCLIError.usage(
                        "Invalid aperture '\(parts[0])' (expected one of \(LensConfig.slotApertures.joined(separator: ", ")))"
                    )
                }
                guard seenSlots.insert(slotIdx).inserted else {
                    throw PatchCLIError.usage("Duplicate --slot for aperture '\(ap)'")
                }
                let focal = parts[1]
                guard let focalMm = Int(focal.trimmingCharacters(in: .whitespaces)) else {
                    throw PatchCLIError.usage("Invalid focal '\(focal)' in --slot '\(spec)'")
                }
                let xpd10: Int
                if parts.count >= 3 && !parts[2].isEmpty {
                    guard let parsedXpd10 = OpticalFile.parseXpd10(parts[2]) else {
                        throw PatchCLIError.usage(
                            "Invalid xpd '\(parts[2])' in --slot '\(spec)' (expected 20..80 in 2.5 mm steps)"
                        )
                    }
                    xpd10 = parsedXpd10
                } else {
                    xpd10 = OpticalFile.autoXpd(focalMm: focalMm)
                }
                let name = parts.count >= 4 ? parts[3] : ""
                entries[slotIdx] = LensFormEntry(focal: focal, name: name, xpd10: xpd10)
            }
        } else {
            throw PatchCLIError.usage("Specify either --focal <mm> or one or more --slot <ap:focal[:xpd][:name]>")
        }

        switch LensConfig.fromForm(hwVersion: hwVersion, entries: entries) {
        case .success(let config):
            return PatchCLIOptions(inPath: inPath, outPath: outPath, config: config)
        case .failure(let error):
            throw PatchCLIError.usage(error.message)
        }
    }
}
