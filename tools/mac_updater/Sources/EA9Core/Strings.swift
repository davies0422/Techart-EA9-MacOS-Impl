import Foundation

/// Every text the user sees, in English and Chinese, matching v2.5.0 `tools/win_updater/src/Strings.cs` verbatim.
/// Errors from the USB and firmware layers are diagnostics and stay in English.
public enum Strings {
    public static var isChinese: Bool = detectSystemChinese()

    public static func detectSystemChinese(preferredLanguages: [String] = Locale.preferredLanguages) -> Bool {
        guard let primary = preferredLanguages.first?.lowercased() else {
            return false
        }
        return primary == "zh" || primary.hasPrefix("zh-") || primary.hasPrefix("zh_")
    }

    private static func t(_ en: String, _ zh: String) -> String {
        isChinese ? zh : en
    }

    private static func versionTriple(_ version: [UInt8]) -> String {
        let v0 = version.indices.contains(0) ? version[0] : 0
        let v1 = version.indices.contains(1) ? version[1] : 0
        let v2 = version.indices.contains(2) ? version[2] : 0
        return "\(v0).\(v1).\(v2)"
    }

    // MARK: - Main window

    public static func title(version: [UInt8]) -> String {
        let v = versionTriple(version)
        return t("Community EA9 Firmware Updater: v\(v)",
                 "Community EA9 固件更新工具：v\(v)")
    }

    public static var releaseNotes: String {
        t("Release notes", "更新说明")
    }

    public static func notesUnavailable(_ reason: String) -> String {
        t("(release notes unavailable: \(reason))",
          "（无法读取更新说明：\(reason)）")
    }

    public static var adapterVersion: String {
        t("Adapter version", "转接环版本")
    }

    public static var howToChoose: String {
        t("How to choose?", "如何选择？")
    }

    public static var howToChooseXpd: String {
        t("How to choose the exit pupil?",
          "如何选择出瞳距离？")
    }

    public static var howToSwitch: String {
        t("How to switch lenses?", "如何切换镜头？")
    }

    public static var colAperture: String {
        t("Aperture", "光圈")
    }

    public static var colFocal: String {
        t("Focal Length (mm)", "焦距 (mm)")
    }

    public static var colName: String {
        t("Lens Name", "镜头名称")
    }

    public static var colXpd: String {
        t("Exit Pupil (mm)", "出瞳距离 (mm)")
    }

    public static var homeReset: String {
        t("Reset motor homing", "重置马达归位")
    }

    public static var adapter: String {
        t("Adapter", "转接环")
    }

    public static var writeFirmware: String {
        t("Write firmware", "写入固件")
    }

    // MARK: - Adapter and status line

    public static var checking: String {
        t("Checking...", "正在检查…")
    }

    public static var notConnected: String {
        t("Not connected", "未连接")
    }

    public static var notResponding: String {
        t("Not responding", "无响应")
    }

    public static func connected(version: [UInt8]) -> String {
        let v = versionTriple(version)
        return t("Connected, bootloader version \(v)",
                 "已连接，引导程序版本 \(v)")
    }

    public static var firmwareWritten: String {
        t("Firmware written", "固件已写入")
    }

    public static var lookingForAdapter: String {
        t("Looking for the adapter...",
          "正在查找转接环…")
    }

    public static func damaged(_ reason: String) -> String {
        t("This updater is damaged and cannot write: \(reason)",
          "此更新工具已损坏，无法写入：\(reason)")
    }

    public static var pleaseConnect: String {
        t("Please connect the adapter to this computer by USB.",
          "请用 USB 线将转接环连接到这台电脑。")
    }

    public static var adapterFound: String {
        t("Adapter found, reading its version...",
          "已找到转接环，正在读取版本…")
    }

    public static func noAnswer(_ reason: String) -> String {
        t("The adapter did not answer (\(reason)). Unplug it and plug it in again.",
          "转接环没有响应（\(reason)）。请拔下后重新插上。")
    }

    public static func readyToWrite(version: [UInt8]) -> String {
        let v = versionTriple(version)
        return t("Ready to write firmware \(v).",
                 "可以写入固件 \(v)。")
    }

    public static func lookingFailed(_ reason: String) -> String {
        t("Looking for the adapter failed: \(reason)",
          "查找转接环失败：\(reason)")
    }

    public static func preparing(version: [UInt8]) -> String {
        let v = versionTriple(version)
        return t("Found the adapter (bootloader record \(v)). Preparing...",
                 "已找到转接环（引导程序记录 \(v)），正在准备…")
    }

    public static var writing: String {
        t("Writing firmware...", "正在写入固件…")
    }

    public static var done: String {
        t("Done. Unplug the USB cable.", "完成。请拔下 USB 线。")
    }

    public static func failed(_ reason: String) -> String {
        t("Failed: \(reason)", "失败：\(reason)")
    }

    // MARK: - Dialogs

    public static func confirm(_ description: String) -> String {
        t(
            "The firmware will now be written to the adapter with this configuration:\n\n\(description)\n" +
            "Do not unplug the USB cable or close this window until it finishes.",
            "即将按以下配置把固件写入转接环：\n\n\(description)\n" +
            "写入完成前，请勿拔下 USB 线，也不要关闭本窗口。"
        )
    }

    public static var success: String {
        t(
            "The firmware was written successfully.\n\nUnplug the USB cable now.",
            "固件写入成功。\n\n现在请拔下 USB 线。"
        )
    }

    public static func writeFailed(_ reason: String) -> String {
        t("Writing the firmware failed.\n\n\(reason)",
          "固件写入失败。\n\n\(reason)")
    }

    public static var notFound: String {
        t(
            "The adapter was not found.\n\nConnect it to this computer's USB port.",
            "未找到转接环。\n\n请将它连接到这台电脑的 USB 接口。"
        )
    }

    public static var pleaseWait: String {
        t("Please wait until the firmware has been written.",
          "请等待固件写入完成。")
    }

    // MARK: - Help pages

    public static var ok: String {
        t("OK", "确定")
    }

    public static func pictureUnavailable(_ reason: String) -> String {
        t("(picture unavailable: \(reason))",
          "（无法显示图片：\(reason)）")
    }

    public static var helpAdapterTitle: String {
        t("Adapter Version", "转接环版本")
    }

    public static var helpDifference: String {
        t("What is the difference", "有什么区别")
    }

    public static var helpDifferenceText: String {
        t(
            "Version 1 has less room past infinity than version 2. To focus at infinity, " +
            "version 1 has to retract all the way to its end stop. On version 2 the firmware " +
            "does not need to, which is easier on the mechanism and gives it a longer life.",
            "版本 1 在无穷远之外的余量比版本 2 小。为了对焦到无穷远，版本 1 必须一直退到机械限位；" +
            "版本 2 的固件则不需要这样做，对机构的磨损更小，寿命也更长。"
        )
    }

    public static var helpHowToChoose: String {
        t("How to choose", "如何选择")
    }

    public static var helpAdapterChoose: String {
        t(
            "Only if your adapter is version 1 hardware (see the picture) " +
            "and it cannot focus at infinity, try version 1.",
            "只有当你的转接环是版本 1 的硬件（见上图），并且无法对焦到无穷远时，才尝试选择版本 1。"
        )
    }

    public static var helpFocalTitle: String {
        t("Switching Lenses", "切换镜头")
    }

    public static var helpMultipleText: String {
        t(
            "Enter each lens's details in the row of the aperture you want to use for it. " +
            "To change lenses, set the camera to that aperture and press the shutter: the " +
            "adapter will restart and switch to that lens's details. Remember to set the " +
            "aperture back to its widest value before you shoot again.",
            "把每支镜头的信息填在你想用来选择它的那个光圈所在的行。换镜头时，把相机设为对应的光圈" +
            "并按下快门：转接环会重启，并切换到这支镜头的信息。再次拍摄前，记得把光圈调回最大。"
        )
    }

    public static var helpHomeResetText: String {
        t(
            "f6.3 resets the motor homing: set the camera to f6.3 and press the shutter. The " +
            "adapter restarts and finds its infinity end stop again. Do this if focus at " +
            "infinity is off.",
            "f6.3 用来重置马达归位：把相机设为 f6.3 并按下快门，转接环会重启，并重新寻找无穷远限位。" +
            "如果无穷远对焦不准，可以这样做一次。"
        )
    }

    public static var helpXpdTitle: String {
        t("Exit Pupil", "出瞳距离")
    }

    public static var helpXpdText: String {
        t(
            "The exit pupil distance affects how accurately phase-detect autofocus works. " +
            "Usually the exact optical data of a lens is not known; then follow these rules:\n\n" +
            "1. Start with a value close to the focal length (one is selected for you when you " +
            "enter the focal length).\n\n" +
            "2. If you are not happy with how the camera focuses toward the edges of the frame, " +
            "try a smaller or a larger value.\n\n" +
            "3. Rangefinder lenses usually have a shorter exit pupil distance than SLR lenses, and " +
            "lenses with better image quality usually have a longer one.",
            "出瞳距离会影响相位对焦的准确性。多数情况下你无法得知镜头精确的光学参数，" +
            "可以按以下原则选择：\n\n" +
            "1. 先选一个与焦距相近的数值（输入焦距后会自动选好）。\n\n" +
            "2. 如果对相机在画面边缘的对焦效果不满意，尝试减小或增大这个数值。\n\n" +
            "3. 通常旁轴镜头的出瞳距离比单反镜头短；画质更好的镜头，出瞳距离通常更长。"
        )
    }

    // MARK: - Lens configuration

    public static var chooseHwVersion: String {
        t("Choose a hardware version.", "请选择硬件版本。")
    }

    public static func inSlot(_ aperture: String) -> String {
        t(" in the \(aperture) row", "\(aperture) 那一行的")
    }

    public static func focalWhole(where slot: String) -> String {
        t("The focal length\(slot) must be a whole number of millimetres.",
          "\(slot)焦距必须是整数（单位 mm）。")
    }

    public static func focalRange(where slot: String, min: Int, max: Int) -> String {
        t("The focal length\(slot) must be from \(min) to \(max) mm.",
          "\(slot)焦距必须在 \(min) 到 \(max) mm 之间。")
    }

    public static func nameTooLong(where slot: String, max: Int) -> String {
        t("The lens name\(slot) can be at most \(max) characters.",
          "\(slot)镜头名称最多 \(max) 个字符。")
    }

    public static func nameAscii(where slot: String) -> String {
        t(
            "The lens name\(slot) can only use English letters, digits, spaces and common symbols.",
            "\(slot)镜头名称只允许输入英文字母、数字和符号。"
        )
    }

    public static var noLens: String {
        t(
            "No lens is configured: enter the focal length of at least one slot.",
            "尚未配置镜头：请至少在一行中输入焦距。"
        )
    }

    public static func descAdapter(_ hwVersion: Int) -> String {
        t("Adapter version: \(hwVersion)", "转接环版本：\(hwVersion)")
    }

    public static func chooseXpd(where slot: String) -> String {
        t("Choose an exit pupil\(slot).", "请选择\(slot)出瞳距离。")
    }

    public static func descSlot(aperture: String, focal: Int, xpd: String, name: String) -> String {
        t("\(aperture): \(focal) mm, exit pupil \(xpd) mm, \"\(name)\"",
          "\(aperture)：\(focal) mm，出瞳 \(xpd) mm，“\(name)”")
    }

    // MARK: - Presets & 128 KB Flash Backup/Restore

    public static var presetsMenu: String {
        t("Presets", "镜头预设")
    }

    public static var readFromAdapter: String {
        t("Read from Adapter", "从转接环读取")
    }

    public static var loadPreset: String {
        t("Load Preset...", "加载预设…")
    }

    public static var savePreset: String {
        t("Save Preset...", "保存预设…")
    }

    public static var flashBackupMenu: String {
        t("Flash Backup", "固件备份")
    }

    public static var backupFlash: String {
        t("Backup 128 KB Flash...", "备份 128 KB 闪存…")
    }

    public static var restoreBackup: String {
        t("Restore Backup...", "恢复备份…")
    }

    public static var readingConfig: String {
        t("Reading lens configuration from adapter...", "正在从转接环读取镜头配置…")
    }

    public static var configLoadedFromAdapter: String {
        t("Loaded lens configuration from adapter.", "已从转接环读取镜头配置。")
    }

    public static var noConfigOnAdapter: String {
        t(
            "No Community EA9 lens configuration was found on this adapter (it may be running stock Techart firmware). Your current form entries were kept.",
            "未在转接环上找到社区版镜头配置（可能正在运行官方原版固件）。当前表单内容已保留。"
        )
    }

    public static func readConfigFailed(_ reason: String) -> String {
        t("Reading configuration from adapter failed.\n\n\(reason)",
          "从转接环读取配置失败。\n\n\(reason)")
    }

    public static var presetLoaded: String {
        t("Loaded lens preset.", "已加载镜头预设。")
    }

    public static var presetSaved: String {
        t("Saved lens preset.", "已保存镜头预设。")
    }

    public static func presetFailed(_ reason: String) -> String {
        t("Lens preset error.\n\n\(reason)",
          "镜头预设操作失败。\n\n\(reason)")
    }

    public static var backingUpFlash: String {
        t("Backing up 128 KB flash...", "正在备份 128 KB 闪存…")
    }

    public static func backupSuccess(_ path: String, sha256: String) -> String {
        t(
            "Full 128 KB flash backup saved to:\n\(path)\n\nSHA-256: \(sha256)\n\nNo write command was sent.",
            "完整 128 KB 闪存备份已保存到：\n\(path)\n\nSHA-256：\(sha256)\n\n本次未发送任何写入指令。"
        )
    }

    public static func backupFailed(_ reason: String) -> String {
        t("Flash backup failed.\n\n\(reason)",
          "闪存备份失败。\n\n\(reason)")
    }

    public static func restoreConfirm(fileName: String, sha256: String) -> String {
        t(
            "Restore the application firmware (0x05000–0x16000) from:\n\(fileName)\n\nSHA-256: \(sha256)\n\nThe USB bootloader is not modified. Do not unplug the USB cable or close this window until it finishes.",
            "即将从以下备份恢复应用区固件（0x05000–0x16000）：\n\(fileName)\n\nSHA-256：\(sha256)\n\nUSB 引导程序不会被修改。恢复完成前，请勿拔下 USB 线或关闭本窗口。"
        )
    }

    public static var restoringFlash: String {
        t("Restoring application firmware...", "正在恢复应用区固件…")
    }

    public static var restoreSuccess: String {
        t(
            "Backup restored successfully to the application region.\n\nUnplug the USB cable now.",
            "应用区固件已从备份恢复成功。\n\n现在请拔下 USB 线。"
        )
    }

    public static func restoreFailed(_ reason: String) -> String {
        t("Restoring backup failed.\n\n\(reason)",
          "恢复备份失败。\n\n\(reason)")
    }
}
