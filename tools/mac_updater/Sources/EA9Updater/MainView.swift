import AppKit
import EA9Core
import SwiftUI
import UniformTypeIdentifiers

struct MainView: View {
    @ObservedObject var viewModel: UpdaterViewModel

    private let labelColumnWidth: CGFloat = 140

    var body: some View {
        // Touch viewModel.isChinese so SwiftUI invalidates all Strings.* reads on language switch.
        let isChinese = viewModel.isChinese

        VStack(alignment: .leading, spacing: 12) {
            headerRow
            releaseNotesBox
            adapterVersionRow
            lensTableSection
            adapterStatusRow
            actionProgressRow
            statusRow
        }
        .padding(16)
        .frame(minWidth: 700, minHeight: 640)
        .navigationTitle(viewModel.windowTitle)
        .background(
            WindowHookView(
                title: viewModel.windowTitle,
                canClose: { viewModel.canCloseWindow() }
            )
            .frame(width: 0, height: 0)
        )
        .sheet(item: $viewModel.activeHelp) { topic in
            HelpSheetView(topic: topic, isChinese: isChinese)
        }
        .alert(
            viewModel.windowTitle,
            isPresented: Binding(
                get: { viewModel.pendingConfirmation != nil },
                set: { presented in
                    if !presented {
                        viewModel.cancelPendingWrite()
                    }
                }
            ),
            presenting: viewModel.pendingConfirmation
        ) { pending in
            Button(Strings.ok) {
                viewModel.beginConfirmedWrite(pending)
            }
            Button(role: .cancel) {
                viewModel.cancelPendingWrite()
            } label: {
                Text(isChinese ? "取消" : "Cancel")
            }
        } message: { pending in
            Text(pending.message)
        }
        .background(
            Color.clear
                .alert(
                    viewModel.windowTitle,
                    isPresented: Binding(
                        get: { viewModel.pendingRestore != nil },
                        set: { presented in
                            if !presented {
                                viewModel.cancelPendingRestore()
                            }
                        }
                    ),
                    presenting: viewModel.pendingRestore
                ) { pending in
                    Button(Strings.ok) {
                        viewModel.beginConfirmedRestore(pending)
                    }
                    Button(role: .cancel) {
                        viewModel.cancelPendingRestore()
                    } label: {
                        Text(isChinese ? "取消" : "Cancel")
                    }
                } message: { pending in
                    Text(pending.message)
                }
        )
        .background(
            Color.clear
                .alert(
                    viewModel.windowTitle,
                    isPresented: Binding(
                        get: { viewModel.activeAlert != nil },
                        set: { presented in
                            if !presented {
                                viewModel.dismissActiveAlert()
                            }
                        }
                    ),
                    presenting: viewModel.activeAlert
                ) { _ in
                    Button(Strings.ok) {}
                } message: { alert in
                    Text(alert.message)
                }
        )
        .onAppear {
            viewModel.startPolling()
        }
        .onDisappear {
            viewModel.stopPolling()
        }
    }

    private var headerRow: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(Strings.releaseNotes)
                .font(.headline)
            Spacer()
            Picker("", selection: $viewModel.isChinese) {
                Text("English").tag(false)
                Text("中文").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 110)
        }
    }

    private var releaseNotesBox: some View {
        ScrollView {
            Text(viewModel.releaseNotes)
                .font(.system(.body))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .frame(minHeight: 110, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private var adapterVersionRow: some View {
        HStack(spacing: 12) {
            fieldLabel(Strings.adapterVersion)
            Picker("", selection: $viewModel.hwVersion) {
                ForEach(LensConfig.hwVersions, id: \.self) { version in
                    Text("\(version)").tag(version)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 80)
            .disabled(!viewModel.inputsEnabled)

            Button(Strings.howToChoose) {
                viewModel.activeHelp = .adapterVersion
            }
            .buttonStyle(.link)

            Spacer()
        }
    }

    private var lensTableSection: some View {
        VStack(alignment: .trailing, spacing: 6) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text(Strings.colAperture)
                        .fontWeight(.semibold)
                        .frame(minWidth: 68, alignment: .leading)
                    Text(Strings.colFocal)
                        .fontWeight(.semibold)
                        .frame(minWidth: 120, alignment: .leading)
                    Text(Strings.colName)
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(Strings.colXpd)
                        .fontWeight(.semibold)
                        .frame(minWidth: 115, alignment: .leading)
                }

                Divider()
                    .gridCellUnsizedAxes(.horizontal)

                ForEach(0..<LensConfig.slotCount, id: \.self) { index in
                    let active = viewModel.isSlotActive(index)
                    GridRow {
                        Text(LensConfig.slotApertures[index])
                            .monospacedDigit()
                            .frame(minWidth: 68, alignment: .leading)

                        FocalTextField(
                            text: viewModel.slotFocals[index],
                            isEnabled: viewModel.inputsEnabled,
                            onChange: { viewModel.onSlotFocalChanged(index: index, $0) }
                        )
                        .frame(width: 90, height: 22)

                        if active {
                            TextField("", text: $viewModel.slotNames[index])
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: .infinity)
                                .disabled(!viewModel.inputsEnabled)
                        } else {
                            Color.clear
                                .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22)
                        }

                        if active {
                            Picker("", selection: $viewModel.slotXpds[index]) {
                                ForEach(OpticalFile.xpdChoices, id: \.self) { xpd10 in
                                    Text(OpticalFile.xpdText(xpd10)).tag(xpd10)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(width: 86)
                            .disabled(!viewModel.inputsEnabled)
                        } else {
                            Color.clear
                                .frame(width: 86, height: 22)
                        }
                    }
                }

                GridRow {
                    Text(LensConfig.homeResetAperture)
                        .monospacedDigit()
                        .frame(minWidth: 68, alignment: .leading)

                    Text(Strings.homeReset)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .gridCellColumns(3)
                }
                .padding(.top, 2)
            }
            .padding(10)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 6))

            HStack(spacing: 16) {
                Button(Strings.howToSwitch) {
                    viewModel.activeHelp = .focalLength
                }
                .buttonStyle(.link)

                Button(Strings.howToChooseXpd) {
                    viewModel.activeHelp = .exitPupil
                }
                .buttonStyle(.link)
            }
        }
    }

    private var adapterStatusRow: some View {
        HStack(spacing: 12) {
            fieldLabel(Strings.adapter)
            Text(viewModel.deviceText)
            Spacer()
        }
    }

    private var actionProgressRow: some View {
        HStack(spacing: 10) {
            Menu(Strings.presetsMenu) {
                Button(Strings.readFromAdapter) {
                    Task { await viewModel.readConfigFromAdapter() }
                }
                .disabled(!viewModel.canUseAdapterActions)

                Divider()

                Button(Strings.loadPreset) {
                    presentLoadPresetPanel()
                }
                .disabled(!viewModel.inputsEnabled)

                Button(Strings.savePreset) {
                    presentSavePresetPanel()
                }
                .disabled(!viewModel.inputsEnabled)
            }
            .fixedSize()

            Menu(Strings.flashBackupMenu) {
                Button(Strings.backupFlash) {
                    presentBackupSavePanel()
                }
                .disabled(!viewModel.canUseAdapterActions)

                Button(Strings.restoreBackup) {
                    presentRestoreOpenPanel()
                }
                .disabled(!viewModel.canUseAdapterActions)
            }
            .fixedSize()

            Button(Strings.writeFirmware) {
                viewModel.requestWrite()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!viewModel.canWrite)

            ProgressView(value: viewModel.progress, total: 1.0)
                .progressViewStyle(.linear)
                .frame(maxWidth: .infinity)
        }
    }

    private func presentLoadPresetPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            viewModel.loadPreset(from: url)
        }
    }

    private func presentSavePresetPanel() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "ea9-preset.json"
        if panel.runModal() == .OK, let url = panel.url {
            viewModel.savePreset(to: url)
        }
    }

    private func presentBackupSavePanel() {
        let panel = NSSavePanel()
        if let binType = UTType(filenameExtension: "bin") {
            panel.allowedContentTypes = [binType]
        }
        panel.nameFieldStringValue = "ea9-flash-backup.bin"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await viewModel.backupFlash(to: url) }
        }
    }

    private func presentRestoreOpenPanel() {
        let panel = NSOpenPanel()
        if let binType = UTType(filenameExtension: "bin") {
            panel.allowedContentTypes = [binType]
        }
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            viewModel.requestRestore(from: url)
        }
    }

    private var statusRow: some View {
        Text(viewModel.statusText)
            .foregroundColor(viewModel.statusIsProblem ? Color(red: 0.75, green: 0.0, blue: 0.0) : .primary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .frame(width: labelColumnWidth, alignment: .leading)
    }
}

private struct FocalTextField: NSViewRepresentable {
    let text: String
    let isEnabled: Bool
    let onChange: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onChange: onChange)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.isEditable = true
        field.isSelectable = true
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.formatter = FocalDigitFormatter()
        field.delegate = context.coordinator
        field.stringValue = text
        field.isEnabled = isEnabled
        field.setContentHuggingPriority(.defaultHigh, for: .vertical)
        field.setContentCompressionResistancePriority(.defaultHigh, for: .vertical)
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.onChange = onChange
        if nsView.isEnabled != isEnabled {
            nsView.isEnabled = isEnabled
        }
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var onChange: (String) -> Void

        init(onChange: @escaping (String) -> Void) {
            self.onChange = onChange
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let raw = field.stringValue
            let sanitized = FocalDigitFormatter.sanitize(raw)
            if sanitized != raw {
                field.stringValue = sanitized
                if let editor = field.currentEditor() {
                    editor.selectedRange = NSRange(location: sanitized.utf16.count, length: 0)
                }
            }
            onChange(sanitized)
        }
    }
}

private final class FocalDigitFormatter: Formatter {
    static let maxLength = 4

    static func sanitize(_ raw: String) -> String {
        let digits = raw.unicodeScalars.filter { $0.value >= 0x30 && $0.value <= 0x39 }
        return String(String.UnicodeScalarView(digits.prefix(maxLength)))
    }

    override func string(for obj: Any?) -> String? {
        obj as? String
    }

    override func getObjectValue(
        _ obj: AutoreleasingUnsafeMutablePointer<AnyObject?>?,
        for string: String,
        errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?
    ) -> Bool {
        obj?.pointee = string as NSString
        return true
    }

    override func isPartialStringValid(
        _ partialStringPtr: AutoreleasingUnsafeMutablePointer<NSString>,
        proposedSelectedRange proposedSelRangePtr: NSRangePointer?,
        originalString origString: String,
        originalSelectedRange origSelRange: NSRange,
        errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?
    ) -> Bool {
        let partial = partialStringPtr.pointee as String
        let isAlreadyValid = partial.unicodeScalars.count <= Self.maxLength
            && partial.unicodeScalars.allSatisfy { $0.value >= 0x30 && $0.value <= 0x39 }
        if isAlreadyValid {
            return true
        }

        let sanitized = Self.sanitize(partial)
        let proposedLocation = proposedSelRangePtr?.pointee.location ?? partial.utf16.count
        let clampedLocation = min(max(0, proposedLocation), partial.utf16.count)
        let prefixEnd = String.Index(utf16Offset: clampedLocation, in: partial)
        let digitsBeforeCursor = partial[..<prefixEnd].unicodeScalars.filter {
            $0.value >= 0x30 && $0.value <= 0x39
        }.count
        let newCursor = min(digitsBeforeCursor, sanitized.utf16.count)

        partialStringPtr.pointee = sanitized as NSString
        if let proposedSelRangePtr {
            proposedSelRangePtr.pointee = NSRange(location: newCursor, length: 0)
        }
        return false
    }
}

private struct WindowHookView: NSViewRepresentable {
    let title: String
    let canClose: @MainActor () -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(canClose: canClose)
    }

    func makeNSView(context: Context) -> WindowObserverNSView {
        let view = WindowObserverNSView()
        let coordinator = context.coordinator
        view.onWindowAttached = { [weak coordinator] window in
            coordinator?.attach(to: window, title: title)
        }
        return view
    }

    func updateNSView(_ nsView: WindowObserverNSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.windowDelegate.canClose = canClose
        let currentTitle = title
        nsView.onWindowAttached = { [weak coordinator] window in
            coordinator?.attach(to: window, title: currentTitle)
        }
        if let window = nsView.window {
            coordinator.attach(to: window, title: currentTitle)
        }
    }

    @MainActor
    final class Coordinator {
        let windowDelegate: WindowCloseDelegate

        init(canClose: @escaping @MainActor () -> Bool) {
            self.windowDelegate = WindowCloseDelegate(canClose: canClose)
        }

        func attach(to window: NSWindow, title: String) {
            if window.delegate !== windowDelegate {
                windowDelegate.forwardedDelegate = window.delegate
                window.delegate = windowDelegate
            }
            if window.title != title {
                window.title = title
            }
        }
    }
}

private final class WindowObserverNSView: NSView {
    var onWindowAttached: (@MainActor (NSWindow) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            onWindowAttached?(window)
        }
    }
}

@MainActor
private final class WindowCloseDelegate: NSObject, NSWindowDelegate {
    var canClose: @MainActor () -> Bool
    weak var forwardedDelegate: NSWindowDelegate?

    init(canClose: @escaping @MainActor () -> Bool) {
        self.canClose = canClose
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard canClose() else {
            return false
        }
        if let forwarded = forwardedDelegate,
           forwarded !== self,
           forwarded.responds(to: #selector(NSWindowDelegate.windowShouldClose(_:))) {
            return forwarded.windowShouldClose?(sender) ?? true
        }
        return true
    }

    nonisolated override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) {
            return true
        }
        guard Thread.isMainThread else {
            return false
        }
        return MainActor.assumeIsolated {
            if let forwarded = forwardedDelegate, forwarded !== self {
                return forwarded.responds(to: aSelector)
            }
            return false
        }
    }

    nonisolated override func forwardingTarget(for aSelector: Selector!) -> Any? {
        guard Thread.isMainThread else {
            return super.forwardingTarget(for: aSelector)
        }
        return MainActor.assumeIsolated {
            if let forwarded = forwardedDelegate, forwarded !== self, forwarded.responds(to: aSelector) {
                return forwarded
            }
            return super.forwardingTarget(for: aSelector)
        }
    }
}
