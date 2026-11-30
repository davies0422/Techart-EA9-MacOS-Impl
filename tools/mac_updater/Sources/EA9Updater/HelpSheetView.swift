import AppKit
import EA9Core
import SwiftUI

struct HelpSheetView: View {
    let topic: HelpTopic
    let isChinese: Bool

    @Environment(\.dismiss) private var dismiss

    private struct HelpSection: Identifiable {
        let id: Int
        let heading: String?
        let body: String
    }

    private var title: String {
        _ = isChinese
        switch topic {
        case .adapterVersion:
            return Strings.helpAdapterTitle
        case .focalLength:
            return Strings.helpFocalTitle
        case .exitPupil:
            return Strings.helpXpdTitle
        }
    }

    private var sections: [HelpSection] {
        _ = isChinese
        switch topic {
        case .adapterVersion:
            return [
                HelpSection(id: 0, heading: Strings.helpDifference, body: Strings.helpDifferenceText),
                HelpSection(id: 1, heading: Strings.helpHowToChoose, body: Strings.helpAdapterChoose)
            ]
        case .focalLength:
            return [
                HelpSection(id: 0, heading: nil, body: Strings.helpMultipleText),
                HelpSection(id: 1, heading: nil, body: Strings.helpHomeResetText)
            ]
        case .exitPupil:
            return [
                HelpSection(id: 0, heading: nil, body: Strings.helpXpdText)
            ]
        }
    }

    private func loadAdapterImage() -> Result<NSImage, Error> {
        do {
            let data = try Firmware.loadResource(named: "hw_version.jpg")
            guard let image = NSImage(data: data) else {
                return .failure(
                    NSError(
                        domain: "EA9Updater",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "invalid image data"]
                    )
                )
            }
            return .success(image)
        } catch {
            return .failure(error)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.title3.bold())

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if topic == .adapterVersion {
                        switch loadAdapterImage() {
                        case .success(let nsImage):
                            Image(nsImage: nsImage)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: 600, maxHeight: 360)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        case .failure(let error):
                            Text(Strings.pictureUnavailable(error.localizedDescription))
                                .foregroundStyle(.secondary)
                        }
                    }

                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 4) {
                            if let heading = section.heading {
                                Text(heading)
                                    .font(.headline)
                            }
                            Text(section.body)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 540)

            HStack {
                Spacer()
                Button(Strings.ok) {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640)
        .onExitCommand {
            dismiss()
        }
    }
}
