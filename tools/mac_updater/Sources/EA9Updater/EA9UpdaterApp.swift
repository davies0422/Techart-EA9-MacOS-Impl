import AppKit
import EA9Core
import Foundation
import SwiftUI

@main
enum EA9UpdaterEntryPoint {
    static func main() {
        let cliArgs = Array(CommandLine.arguments.dropFirst())
        if let idx = cliArgs.firstIndex(of: "--patch-test") {
            let exitCode = runPatchTestCLI(args: Array(cliArgs.dropFirst(idx + 1)))
            exit(exitCode)
        }
        if cliArgs.contains("--patch") {
            let exitCode = runPatchCLI(args: cliArgs.filter { $0 != "--patch" })
            exit(exitCode)
        }
        if cliArgs.contains("--dump") {
            let exitCode = runDumpCLI(args: cliArgs.filter { $0 != "--dump" })
            exit(exitCode)
        }
        if cliArgs.contains("--check") {
            let unknown = cliArgs.filter { $0 != "--check" && $0 != "--verbose" }
            if !unknown.isEmpty {
                fputs("Usage: EA9Updater --check [--verbose]\nUnknown argument(s): \(unknown.joined(separator: " "))\n", stderr)
                exit(2)
            }
            let verbose = cliArgs.contains("--verbose")
            let exitCode = runCheckCLI(verbose: verbose)
            exit(exitCode)
        }
        EA9UpdaterApp.main()
    }

    private static func runPatchTestCLI(args: [String]) -> Int32 {
        guard args.count == 2 else {
            fputs("Usage: EA9Updater --patch-test <in.bin> <out.bin>\n", stderr)
            return 2
        }
        let inURL = URL(fileURLWithPath: args[0])
        let outURL = URL(fileURLWithPath: args[1])

        var entries = Array(
            repeating: LensFormEntry(focal: "", name: "", xpd10: 0),
            count: LensConfig.slotCount
        )
        entries[0] = LensFormEntry(focal: "35", name: "Summicron 35", xpd10: 325)
        entries[1] = LensFormEntry(focal: "50", name: "Sonnar 50", xpd10: 475)

        let config: LensConfig
        switch LensConfig.fromForm(hwVersion: 2, entries: entries) {
        case .success(let value):
            config = value
        case .failure(let error):
            fputs("Patch test config error: \(error.localizedDescription)\n", stderr)
            return 1
        }

        do {
            let inputData = try Data(contentsOf: inURL)
            let firmware = try Firmware(image: inputData)
            let patched = try firmware.patch(with: config)
            try patched.write(to: outURL, options: .atomic)
            return 0
        } catch {
            fputs("Patch test failed: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    private static func runPatchCLI(args: [String]) -> Int32 {
        do {
            let opts = try PatchCLI.parse(args)
            let firmware: Firmware
            if let inPath = opts.inPath {
                let data = try Data(contentsOf: URL(fileURLWithPath: inPath))
                firmware = try Firmware(image: data)
            } else {
                firmware = try Firmware.loadBundled()
            }
            let patched = try firmware.patch(with: opts.config)
            try patched.write(to: URL(fileURLWithPath: opts.outPath), options: .atomic)
            print("Patched \(patched.count) bytes -> \(opts.outPath)")
            print(opts.config.describe())
            return 0
        } catch {
            fputs("Patch failed: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    private static func runDumpCLI(args: [String]) -> Int32 {
        var outPath: String?
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--out":
                i += 1
                guard i < args.count, !args[i].isEmpty else {
                    fputs("Usage: EA9Updater --dump --out <path>\n", stderr)
                    return 2
                }
                outPath = args[i]
            default:
                fputs("Usage: EA9Updater --dump --out <path>\nUnknown argument: \(args[i])\n", stderr)
                return 2
            }
            i += 1
        }
        guard let outPath else {
            fputs("Usage: EA9Updater --dump --out <path>\nMissing required --out <path>\n", stderr)
            return 2
        }

        let backend = IOKitHidBackend()
        do {
            let devices = try backend.findDevices(vid: Flasher.vid, pid: Flasher.pid)
            guard let first = devices.first else {
                fputs(
                    "Adapter not found (VID 0x0483, PID 0x575A). Connect the adapter to USB (off camera).\n",
                    stderr
                )
                return 1
            }
            let data = try backend.readFlash(
                registryID: first.registryID,
                start: 0,
                length: FlashBackup.flashSize
            ) { _ in }
            let url = URL(fileURLWithPath: outPath)
            try FlashBackup.writeBackupAtomically(data: data, to: url)
            print("Saved \(data.count) bytes -> \(outPath)")
            print("SHA-256: \(FlashBackup.sha256Hex(data))")
            return 0
        } catch {
            fputs("Dump failed: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    private static func runCheckCLI(verbose: Bool) -> Int32 {
        let backend = IOKitHidBackend()
        let logger: (@Sendable (String) -> Void)?
        if verbose {
            logger = { line in
                fputs(line + "\n", stderr)
            }
        } else {
            logger = nil
        }
        do {
            let devices = try backend.findDevices(vid: Flasher.vid, pid: Flasher.pid)
            guard let first = devices.first else {
                fputs(
                    "Adapter not found (VID 0x0483, PID 0x575A). Connect the adapter to USB (off camera).\n",
                    stderr
                )
                return 1
            }
            let version = try backend.checkBootloaderVersion(
                registryID: first.registryID,
                logger: logger
            )
            let v0 = version.indices.contains(0) ? version[0] : 0
            let v1 = version.indices.contains(1) ? version[1] : 0
            let v2 = version.indices.contains(2) ? version[2] : 0
            print("Connected, bootloader version \(v0).\(v1).\(v2)")
            return 0
        } catch {
            fputs("Check failed: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor var canCloseHandler: (@MainActor () -> Bool)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let allowed = MainActor.assumeIsolated {
            canCloseHandler?() ?? true
        }
        return allowed ? .terminateNow : .terminateCancel
    }
}

struct EA9UpdaterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel: UpdaterViewModel

    init() {
        let loadedFirmware: Firmware?
        let firmwareError: String?
        do {
            loadedFirmware = try Firmware.loadBundled()
            firmwareError = nil
        } catch {
            loadedFirmware = nil
            firmwareError = error.localizedDescription
        }

        let vm = UpdaterViewModel(
            firmware: loadedFirmware,
            firmwareError: firmwareError,
            hidBackend: IOKitHidBackend(),
            initialChinese: Strings.detectSystemChinese()
        )
        _viewModel = StateObject(wrappedValue: vm)
    }

    var body: some Scene {
        WindowGroup {
            MainView(viewModel: viewModel)
                .onAppear {
                    appDelegate.canCloseHandler = { [weak viewModel] in
                        viewModel?.canCloseWindow() ?? true
                    }
                }
        }
        .defaultSize(width: 920, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
