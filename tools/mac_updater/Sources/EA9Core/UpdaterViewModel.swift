import Combine
import Foundation

/// A validated and patched firmware write awaiting user confirmation.
public struct PendingWrite: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let config: LensConfig
    public let patchedImage: Data
    public let message: String

    public init(id: UUID = UUID(), config: LensConfig, patchedImage: Data, message: String) {
        self.id = id
        self.config = config
        self.patchedImage = patchedImage
        self.message = message
    }
}

/// A validated 128 KB flash backup awaiting user confirmation to restore the app region.
public struct PendingRestore: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let fileName: String
    public let sha256: String
    public let bootloader: Data
    public let appPayload: Data
    public let message: String

    public init(
        id: UUID = UUID(),
        fileName: String,
        sha256: String,
        bootloader: Data,
        appPayload: Data,
        message: String
    ) {
        self.id = id
        self.fileName = fileName
        self.sha256 = sha256
        self.bootloader = bootloader
        self.appPayload = appPayload
        self.message = message
    }
}

/// Modal alerts presented by the updater window.
public enum UpdaterAlert: Equatable, Identifiable, Sendable {
    case info(String)
    case warning(String)
    case error(String)

    public var id: String {
        switch self {
        case .info(let text): return "info:\(text)"
        case .warning(let text): return "warning:\(text)"
        case .error(let text): return "error:\(text)"
        }
    }

    public var message: String {
        switch self {
        case .info(let text), .warning(let text), .error(let text):
            return text
        }
    }
}

/// Modal help sheets matching `v2.5.0` `tools/win_updater/src/HelpPage.cs`.
public enum HelpTopic: String, Equatable, Identifiable, Sendable {
    case adapterVersion
    case focalLength
    case exitPupil

    public var id: String { rawValue }
}

/// ViewModel implementing the complete `v2.5.0` `MainForm.cs` state machine:
/// bilingual text switching, unified 8-slot form validation/sanitization, 2-second USB HID polling,
/// single-`CHECK` per connect, non-blocking firmware write, post-write unplug lock,
/// FIFO modal alert queue, and window close protection while writing.
@MainActor
public final class UpdaterViewModel: ObservableObject {
    public typealias ChangelogLoader = (Bool) throws -> String

    private enum SeenDevice: Equatable {
        case notPolled
        case absent
        case connected(UInt64)
    }

    @Published public var isChinese: Bool {
        didSet {
            Strings.isChinese = isChinese
            refreshLocalizedText()
        }
    }

    @Published public private(set) var releaseNotes: String = ""
    @Published public var hwVersion: Int = 2
    @Published public var slotFocals: [String] = Array(repeating: "", count: LensConfig.slotCount)
    @Published public var slotNames: [String] = Array(repeating: "", count: LensConfig.slotCount)
    @Published public var slotXpds: [Int] = Array(
        repeating: OpticalFile.autoXpd(focalMm: 50),
        count: LensConfig.slotCount
    )

    @Published public private(set) var deviceText: String = ""
    @Published public private(set) var statusText: String = ""
    @Published public private(set) var statusIsProblem: Bool = false
    @Published public private(set) var progress: Double = 0.0
    @Published public private(set) var isBusy: Bool = false
    @Published public private(set) var canWrite: Bool = false
    @Published public private(set) var canUseAdapterActions: Bool = false
    @Published public private(set) var inputsEnabled: Bool = true
    @Published public var pendingConfirmation: PendingWrite?
    @Published public var pendingRestore: PendingRestore?
    @Published public var activeAlert: UpdaterAlert?
    @Published public var activeHelp: HelpTopic?
    private var alertQueue: [UpdaterAlert] = []

    private final class TaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<Void, Never>?

        var hasTask: Bool {
            lock.withLock { task != nil }
        }

        func set(_ newTask: Task<Void, Never>) {
            let previous = lock.withLock { () -> Task<Void, Never>? in
                let old = task
                task = newTask
                return old
            }
            previous?.cancel()
        }

        func cancel() {
            let existing = lock.withLock { () -> Task<Void, Never>? in
                let current = task
                task = nil
                return current
            }
            existing?.cancel()
        }
    }

    private let firmware: Firmware?
    private let changelogLoader: ChangelogLoader
    private let hidBackend: HidBackend

    private var activePollTask: Task<Void, Never>?
    private var deviceOk: Bool = false
    private var seenDevice: SeenDevice = .notPolled
    private var writeGeneration: UInt64 = 0
    private let pollTaskBox = TaskBox()

    private var deviceTextProvider: @MainActor () -> String = { "" }
    private var statusTextProvider: @MainActor () -> String = { "" }

    deinit {
        pollTaskBox.cancel()
    }

    public var windowTitle: String {
        Strings.title(version: Firmware.declaredVersion)
    }

    public init(
        firmware: Firmware?,
        firmwareError: String? = nil,
        changelogLoader: @escaping ChangelogLoader = { isChinese in
            try Firmware.loadChangelog(isChinese: isChinese)
        },
        hidBackend: HidBackend,
        initialChinese: Bool = Strings.detectSystemChinese()
    ) {
        self.firmware = firmware
        self.changelogLoader = changelogLoader
        self.hidBackend = hidBackend
        self.isChinese = initialChinese
        Strings.isChinese = initialChinese

        if firmware != nil {
            self.canWrite = false
            self.inputsEnabled = true
            setDevice { Strings.checking }
            say { Strings.lookingForAdapter }
        } else {
            let reason = firmwareError ?? FirmwareError.missingResource("firmware.bin").localizedDescription
            self.canWrite = false
            self.inputsEnabled = false
            setDevice { "" }
            say({ Strings.damaged(reason) }, problem: true)
        }

        loadReleaseNotes()
    }

    /// Strips any character outside ASCII `'0'...'9'` and clamps to at most 4 characters.
    public func sanitizeFocal(_ raw: String) -> String {
        let digits = raw.unicodeScalars.filter { $0.value >= 0x30 && $0.value <= 0x39 }
        return String(String.UnicodeScalarView(digits.prefix(4)))
    }

    /// Sanitizes a slot's focal length input and updates `slotXpds[index]` only when the sanitized focal length changes to > 0.
    public func onSlotFocalChanged(index: Int, _ newValue: String) {
        guard slotFocals.indices.contains(index) else { return }
        let previous = slotFocals[index]
        let sanitized = sanitizeFocal(newValue)
        if slotFocals[index] != sanitized {
            slotFocals[index] = sanitized
        }
        guard sanitized != previous else { return }
        if let mm = Int(sanitized), mm > 0 {
            slotXpds[index] = OpticalFile.autoXpd(focalMm: mm)
        }
    }

    /// Returns `true` when slot `index` has a focal length above 0 (matching `MainForm.cs` `UpdateSlotNames`).
    public func isSlotActive(_ index: Int) -> Bool {
        guard slotFocals.indices.contains(index) else { return false }
        return (Int(slotFocals[index]) ?? 0) > 0
    }

    /// Starts the 2-second USB polling loop (no-op if firmware is damaged or already running).
    public func startPolling() {
        guard firmware != nil, !pollTaskBox.hasTask else { return }
        let task = Task { [weak self] in
            while !Task.isCancelled {
                if let strongSelf = self {
                    await strongSelf.pollOnce()
                } else {
                    break
                }
                if Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        pollTaskBox.set(task)
    }

    /// Stops the background USB polling loop.
    public func stopPolling() {
        pollTaskBox.cancel()
    }

    /// Runs one USB enumeration pass, issuing read-only `CHECK` only when the connected device changes.
    public func pollOnce() async {
        guard firmware != nil,
              activePollTask == nil,
              !isBusy,
              pendingConfirmation == nil,
              pendingRestore == nil
        else { return }
        let task = Task { @MainActor in
            await self.runPollBody()
        }
        activePollTask = task
        defer {
            if activePollTask == task {
                activePollTask = nil
            }
        }
        await task.value
    }

    private func runPollBody() async {
        let backend = hidBackend
        let devices: [HidDeviceInfo]
        do {
            devices = try await Task.detached(priority: .userInitiated) {
                try backend.findDevices(vid: Flasher.vid, pid: Flasher.pid)
            }.value
        } catch {
            if isBusy { return }
            let reason = error.localizedDescription
            say({ Strings.lookingFailed(reason) }, problem: true)
            return
        }

        let current: SeenDevice = devices.first.map { .connected($0.registryID) } ?? .absent
        if current == seenDevice || isBusy || pendingConfirmation != nil || pendingRestore != nil {
            return
        }

        seenDevice = current
        deviceOk = false
        canWrite = false
        canUseAdapterActions = false

        guard case .connected(let registryID) = current else {
            setDevice { Strings.notConnected }
            say({ Strings.pleaseConnect }, problem: true)
            return
        }

        setDevice { Strings.checking }
        say { Strings.adapterFound }

        let version: [UInt8]
        do {
            version = try await Task.detached(priority: .userInitiated) {
                try backend.checkBootloaderVersion(registryID: registryID)
            }.value
        } catch {
            if isBusy { return }
            let reason = error.localizedDescription
            setDevice { Strings.notResponding }
            say({ Strings.noAnswer(reason) }, problem: true)
            return
        }

        if isBusy { return }
        deviceOk = true
        setDevice { Strings.connected(version: version) }
        say { Strings.readyToWrite(version: Firmware.declaredVersion) }
        canWrite = true
        canUseAdapterActions = true
    }

    /// Validates the form via `LensConfig.fromForm`, patches the bundled firmware, and populates `pendingConfirmation`.
    public func requestWrite() {
        guard let firmware, !isBusy else { return }

        let entries = (0..<LensConfig.slotCount).map { i in
            LensFormEntry(focal: slotFocals[i], name: slotNames[i], xpd10: slotXpds[i])
        }

        let config: LensConfig
        switch LensConfig.fromForm(hwVersion: hwVersion, entries: entries) {
        case .success(let validated):
            config = validated
        case .failure(let error):
            enqueueAlert(.warning(error.message))
            return
        }

        let patchedImage: Data
        do {
            patchedImage = try firmware.patch(with: config)
        } catch {
            enqueueAlert(.error(Strings.writeFailed(error.localizedDescription)))
            return
        }

        pendingConfirmation = PendingWrite(
            config: config,
            patchedImage: patchedImage,
            message: Strings.confirm(config.describe())
        )
    }

    /// Dismisses any pending confirmation dialog without flashing.
    public func cancelPendingWrite() {
        pendingConfirmation = nil
    }

    /// Synchronously claims `pending` and starts flashing in a background task.
    /// Safe even when SwiftUI dismisses the confirmation alert (`cancelPendingWrite()`)
    /// before the async flash work runs.
    @discardableResult
    public func beginConfirmedWrite(_ pending: PendingWrite) -> Task<Void, Never>? {
        guard !isBusy else { return nil }
        if pendingConfirmation?.id == pending.id {
            pendingConfirmation = nil
        }
        setBusy(true)
        progress = 0.0
        return Task {
            await self.performConfirmedWrite(pending)
        }
    }

    /// Executes the confirmed firmware flash for `pendingConfirmation` off the main thread.
    public func confirmWrite() async {
        guard let pending = pendingConfirmation else { return }
        await confirmWrite(pending)
    }

    /// Executes the confirmed firmware flash for an explicit `pending` payload off the main thread.
    public func confirmWrite(_ pending: PendingWrite) async {
        guard !isBusy else { return }
        if pendingConfirmation?.id == pending.id {
            pendingConfirmation = nil
        }
        setBusy(true)
        progress = 0.0
        await performConfirmedWrite(pending)
    }

    private func performConfirmedWrite(_ pending: PendingWrite) async {
        writeGeneration &+= 1
        let gen = writeGeneration

        defer { setBusy(false) }

        // Wait for any in-flight USB poll to finish before opening the HID device for flashing.
        if let inflightPoll = activePollTask {
            await inflightPoll.value
        }

        let backend = hidBackend
        let image = pending.patchedImage
        let declaredVersion = Firmware.declaredVersion

        do {
            try await Task.detached(priority: .userInitiated) {
                try backend.flash(
                    image: image,
                    declaredVersion: declaredVersion,
                    onStage: { stage in
                        Task { @MainActor [weak self] in
                            guard let self, self.writeGeneration == gen else { return }
                            switch stage {
                            case .lookingForAdapter:
                                self.say { Strings.lookingForAdapter }
                            case .preparing(let version):
                                self.say { Strings.preparing(version: version) }
                            case .writing:
                                self.say { Strings.writing }
                            }
                        }
                    },
                    onProgress: { percent in
                        Task { @MainActor [weak self] in
                            guard let self, self.writeGeneration == gen else { return }
                            self.progress = Double(min(max(percent, 0), 100)) / 100.0
                        }
                    }
                )
            }.value

            // Invalidate any in-flight progress/stage tasks before publishing final state.
            writeGeneration &+= 1
            progress = 1.0
            // Keep seenDevice intact so the same USB connection cannot be written twice without unplugging.
            deviceOk = false
            setDevice { Strings.firmwareWritten }
            say { Strings.done }
            enqueueAlert(.info(Strings.success))
        } catch {
            writeGeneration &+= 1
            // Force the next poll tick to re-check the adapter afresh.
            seenDevice = .notPolled
            deviceOk = false

            if let flasherError = error as? FlasherError, flasherError == .deviceNotFound {
                say({ Strings.failed(Strings.notFound) }, problem: true)
                enqueueAlert(.error(Strings.writeFailed(Strings.notFound)))
            } else {
                let reason = error.localizedDescription
                say({ Strings.failed(reason) }, problem: true)
                enqueueAlert(.error(Strings.writeFailed(reason)))
            }
        }
    }

    /// Blocks closing the window while a flash is in progress and alerts the user to wait.
    public func canCloseWindow() -> Bool {
        if isBusy {
            enqueueAlert(.warning(Strings.pleaseWait))
            return false
        }
        return true
    }

    public func dismissActiveAlert() {
        activeAlert = nil
        guard !alertQueue.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.presentNextQueuedAlertIfNeeded()
            }
        }
    }

    private func presentNextQueuedAlertIfNeeded() {
        guard activeAlert == nil, !alertQueue.isEmpty else { return }
        activeAlert = alertQueue.removeFirst()
    }

    private func enqueueAlert(_ alert: UpdaterAlert) {
        if activeAlert == alert || alertQueue.last == alert {
            return
        }
        if activeAlert == nil {
            activeAlert = alert
        } else {
            alertQueue.append(alert)
        }
    }

    private func setBusy(_ on: Bool) {
        isBusy = on
        inputsEnabled = !on && firmware != nil
        canWrite = !on && deviceOk
        canUseAdapterActions = !on && deviceOk
    }

    // MARK: - Presets & Read from Adapter

    public func exportPresetData() throws -> Data {
        let entries = (0..<LensConfig.slotCount).map { i in
            LensFormEntry(focal: slotFocals[i], name: slotNames[i], xpd10: slotXpds[i])
        }
        let config = try LensConfig.fromForm(hwVersion: hwVersion, entries: entries).get()
        return try LensPreset(from: config).encodeJSON()
    }

    public func importPresetData(_ data: Data) throws {
        let (_, config) = try LensPreset.decodeJSON(data)
        applyConfigToForm(config)
        say { Strings.presetLoaded }
    }

    public func savePreset(to url: URL) {
        do {
            let data = try exportPresetData()
            try data.write(to: url, options: .atomic)
            say { Strings.presetSaved }
        } catch let cfgErr as LensConfigError {
            enqueueAlert(.warning(cfgErr.message))
        } catch {
            enqueueAlert(.error(Strings.presetFailed(error.localizedDescription)))
        }
    }

    public func loadPreset(from url: URL) {
        do {
            let data = try Data(contentsOf: url)
            try importPresetData(data)
        } catch let cfgErr as LensConfigError {
            enqueueAlert(.warning(cfgErr.message))
        } catch {
            enqueueAlert(.error(Strings.presetFailed(error.localizedDescription)))
        }
    }

    public func readConfigFromAdapter() async {
        guard !isBusy, case .connected(let registryID) = seenDevice else { return }
        setBusy(true)
        progress = 0.0
        defer { setBusy(false) }

        if let inflightPoll = activePollTask {
            await inflightPoll.value
        }

        say { Strings.readingConfig }
        let backend = hidBackend
        do {
            let appData = try await Task.detached(priority: .userInitiated) {
                try backend.readFlash(
                    registryID: registryID,
                    start: FlashBackup.appBase,
                    length: FlashBackup.appSize
                ) { percent in
                    Task { @MainActor [weak self] in
                        self?.progress = Double(min(max(percent, 0), 100)) / 100.0
                    }
                }
            }.value
            let config = try LensConfig.decode(fromAppFlash: appData)
            applyConfigToForm(config)
            progress = 1.0
            say { Strings.configLoadedFromAdapter }
        } catch let decodeErr as LensConfigDecodeError where decodeErr == .noConfigBlock {
            progress = 0.0
            say({ Strings.readyToWrite(version: Firmware.declaredVersion) })
            enqueueAlert(.warning(Strings.noConfigOnAdapter))
        } catch {
            progress = 0.0
            let reason = error.localizedDescription
            say({ Strings.failed(reason) }, problem: true)
            enqueueAlert(.error(Strings.readConfigFailed(reason)))
        }
    }

    private func applyConfigToForm(_ config: LensConfig) {
        hwVersion = config.hwVersion
        for i in 0..<LensConfig.slotCount {
            let slot = config.slots[i]
            if slot.focalMm > 0 {
                slotFocals[i] = String(slot.focalMm)
                slotNames[i] = slot.name
                slotXpds[i] = slot.xpd10
            } else {
                slotFocals[i] = ""
                slotNames[i] = ""
                slotXpds[i] = OpticalFile.autoXpd(focalMm: 50)
            }
        }
    }

    // MARK: - 128 KB Flash Backup & Restore

    public func backupFlash(to url: URL) async {
        guard !isBusy, case .connected(let registryID) = seenDevice else { return }
        setBusy(true)
        progress = 0.0
        defer { setBusy(false) }

        if let inflightPoll = activePollTask {
            await inflightPoll.value
        }

        say { Strings.backingUpFlash }
        let backend = hidBackend
        do {
            let fullFlash = try await Task.detached(priority: .userInitiated) {
                try backend.readFlash(
                    registryID: registryID,
                    start: 0,
                    length: FlashBackup.flashSize
                ) { percent in
                    Task { @MainActor [weak self] in
                        self?.progress = Double(min(max(percent, 0), 100)) / 100.0
                    }
                }
            }.value
            try FlashBackup.writeBackupAtomically(data: fullFlash, to: url)
            let sha = FlashBackup.sha256Hex(fullFlash)
            progress = 1.0
            say { Strings.readyToWrite(version: Firmware.declaredVersion) }
            enqueueAlert(.info(Strings.backupSuccess(url.path, sha256: sha)))
        } catch {
            progress = 0.0
            let reason = error.localizedDescription
            say({ Strings.failed(reason) }, problem: true)
            enqueueAlert(.error(Strings.backupFailed(reason)))
        }
    }

    public func requestRestore(from url: URL) {
        guard !isBusy else { return }
        do {
            let data = try Data(contentsOf: url)
            let manifestURL = FlashBackup.manifestURL(for: url)
            if FileManager.default.fileExists(atPath: manifestURL.path) {
                let manifestText = try String(contentsOf: manifestURL, encoding: .utf8)
                _ = try FlashBackup.verifyManifest(data: data, manifestText: manifestText)
            }
            let (bootloader, appPayload) = try FlashBackup.validateBackup(data)
            let sha = FlashBackup.sha256Hex(data)
            pendingRestore = PendingRestore(
                fileName: url.lastPathComponent,
                sha256: sha,
                bootloader: bootloader,
                appPayload: appPayload,
                message: Strings.restoreConfirm(fileName: url.lastPathComponent, sha256: sha)
            )
        } catch {
            enqueueAlert(.error(Strings.restoreFailed(error.localizedDescription)))
        }
    }

    public func cancelPendingRestore() {
        pendingRestore = nil
    }

    @discardableResult
    public func beginConfirmedRestore(_ pending: PendingRestore) -> Task<Void, Never>? {
        guard !isBusy else { return nil }
        if pendingRestore?.id == pending.id {
            pendingRestore = nil
        }
        setBusy(true)
        progress = 0.0
        return Task {
            await self.performConfirmedRestore(pending)
        }
    }

    public func confirmRestore() async {
        guard let pending = pendingRestore else { return }
        await confirmRestore(pending)
    }

    public func confirmRestore(_ pending: PendingRestore) async {
        guard !isBusy else { return }
        if pendingRestore?.id == pending.id {
            pendingRestore = nil
        }
        setBusy(true)
        progress = 0.0
        await performConfirmedRestore(pending)
    }

    private func performConfirmedRestore(_ pending: PendingRestore) async {
        guard case .connected(let registryID) = seenDevice else {
            setBusy(false)
            enqueueAlert(.error(Strings.restoreFailed(Strings.notFound)))
            return
        }

        writeGeneration &+= 1
        let gen = writeGeneration
        defer { setBusy(false) }

        if let inflightPoll = activePollTask {
            await inflightPoll.value
        }

        let backend = hidBackend
        let declaredVersion = Firmware.declaredVersion

        do {
            try await Task.detached(priority: .userInitiated) {
                try backend.restoreBackup(
                    registryID: registryID,
                    appPayload: pending.appPayload,
                    expectedBootloader: pending.bootloader,
                    declaredVersion: declaredVersion,
                    onStage: { stage in
                        Task { @MainActor [weak self] in
                            guard let self, self.writeGeneration == gen else { return }
                            switch stage {
                            case .lookingForAdapter:
                                self.say { Strings.lookingForAdapter }
                            case .preparing:
                                self.say { Strings.restoringFlash }
                            case .writing:
                                self.say { Strings.restoringFlash }
                            }
                        }
                    },
                    onProgress: { percent in
                        Task { @MainActor [weak self] in
                            guard let self, self.writeGeneration == gen else { return }
                            self.progress = Double(min(max(percent, 0), 100)) / 100.0
                        }
                    }
                )
            }.value

            writeGeneration &+= 1
            progress = 1.0
            deviceOk = false
            setDevice { Strings.firmwareWritten }
            say { Strings.done }
            enqueueAlert(.info(Strings.restoreSuccess))
        } catch {
            writeGeneration &+= 1
            seenDevice = .notPolled
            deviceOk = false
            let reason = error.localizedDescription
            say({ Strings.failed(reason) }, problem: true)
            enqueueAlert(.error(Strings.restoreFailed(reason)))
        }
    }

    private func setDevice(_ provider: @escaping @MainActor () -> String) {
        deviceTextProvider = provider
        deviceText = provider()
    }

    private func say(_ provider: @escaping @MainActor () -> String, problem: Bool = false) {
        statusTextProvider = provider
        statusText = provider()
        statusIsProblem = problem
    }

    private func refreshLocalizedText() {
        loadReleaseNotes()
        deviceText = deviceTextProvider()
        statusText = statusTextProvider()
    }

    private func loadReleaseNotes() {
        do {
            let raw = try changelogLoader(isChinese)
            releaseNotes = raw.replacingOccurrences(of: "\r\n", with: "\n")
        } catch {
            releaseNotes = Strings.notesUnavailable(error.localizedDescription)
        }
    }
}
