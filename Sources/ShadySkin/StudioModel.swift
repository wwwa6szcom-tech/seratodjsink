import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ShadyCore

@MainActor
final class StudioModel: ObservableObject {
    @Published var theme = Theme()
    @Published private(set) var saved = Theme()
    @Published private(set) var backups: [Backup] = []
    @Published private(set) var inspection: SeratoInspector?
    @Published var status = ""
    @Published var isError = false
    @Published var showingReset = false
    @Published var selectedBackup: Backup?
    @Published var showingRestore = false
    let repository: ThemeRepository

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        repository = ThemeRepository(root: support.appendingPathComponent("SHADY SKIN", isDirectory: true))
        do {
            if let existing = try repository.loadCurrent() {
                try ImageAssets.validate(existing)
                theme = existing
                saved = existing
            }
            backups = try repository.backups()
        } catch { fail(error) }
    }

    var isDirty: Bool { theme != saved }

    func change(_ field: WritableKeyPath<Artwork, Double>, region: Region, value: Double) {
        guard var current = theme[region] else { return }
        current[keyPath: field] = value
        theme[region] = current
    }

    func chooseArtwork(_ region: Region) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        if panel.runModal() != .OK { return }
        guard let url = panel.url else { return }
        attempt {
            let data = try ImageAssets.normalized(url)
            var next = theme
            next[region] = Artwork(image: data, opacity: region.isVinyl ? 1 : 0.8)
            _ = try next.validated()
            theme = next
            notify("图片已载入 / Image loaded")
        }
    }

    func save() {
        attempt {
            try ImageAssets.validate(theme)
            try repository.commit(theme)
            saved = theme
            refreshHistory()
            notify("主题已保存 / Theme saved")
        }
    }

    func applyReplacement(_ next: Theme, message: String) throws {
        try ImageAssets.validate(next)
        try repository.commit(next, preserving: theme)
        theme = next
        saved = next
        refreshHistory()
        notify(message)
    }

    func importTheme() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt {
            guard url.pathExtension.lowercased() == "shadyskin" else { throw ThemeError.unsafeFile }
            let next = try repository.readFile(url)
            try applyReplacement(next, message: "主题已导入，旧主题已备份 / Imported; previous theme backed up")
        }
    }

    func exportTheme() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Theme.shadyskin"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, var url = panel.url else { return }
        if url.pathExtension.lowercased() != "shadyskin" { url.appendPathExtension("shadyskin") }
        attempt {
            try ImageAssets.validate(theme)
            try repository.export(theme, to: url)
            notify("主题已导出 / Theme exported")
        }
    }

    func reset() {
        attempt {
            try applyReplacement(Theme(), message: "已恢复编辑器默认主题 / Studio defaults restored")
        }
    }

    func restore(_ backup: Backup) {
        attempt {
            let next = try repository.loadBackup(id: backup.id)
            try applyReplacement(next, message: "历史主题已恢复 / Backup restored")
        }
    }

    func detect() {
        let locations = [
            URL(fileURLWithPath: "/Applications/Serato DJ Pro.app"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Serato DJ Pro.app")
        ]
        for location in locations {
            if let info = try? SeratoInspector.inspect(location) {
                inspection = info
                notify("已读取安装信息 / Installation inspected")
                return
            }
        }
        chooseSerato()
    }

    func chooseSerato() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt {
            inspection = try SeratoInspector.inspect(url)
            notify("已读取安装信息 / Installation inspected")
        }
    }

    func copyReport() {
        guard let report = inspection?.report else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(report, forType: .string) {
            notify("诊断报告已复制 / Diagnostic report copied")
        }
    }

    func openStorage() {
        attempt {
            try FileManager.default.createDirectory(at: repository.root, withIntermediateDirectories: true)
            NSWorkspace.shared.activateFileViewerSelecting([repository.root])
        }
    }

    private func refreshHistory() {
        // A failed history refresh must not misreport a successful commit as a failed save.
        if let items = try? repository.backups() { backups = items }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { fail(error) }
    }

    private func notify(_ message: String) {
        isError = false
        status = message
    }

    private func fail(_ error: Error) {
        isError = true
        switch error as? ThemeError {
        case .unsupportedSchema: status = "不支持此主题版本 / Unsupported theme version"
        case .invalidName: status = "主题名须为 1–80 个字符 / Theme name must be 1–80 characters"
        case .invalidColor: status = "颜色无效 / Invalid color"
        case .unknownRegion: status = "主题包含未知区域 / Unknown region"
        case .tooLarge: status = "图片或主题过大 / Image or theme too large"
        case .invalidTransform: status = "图片参数无效 / Invalid image settings"
        case .unsafeFile: status = "文件格式或路径无效 / Invalid file or path"
        case .invalidImage: status = "无法读取图片 / Invalid image"
        case nil:
            if error is InspectionError { status = "请选择 Serato DJ Pro.app / Select Serato DJ Pro.app" }
            else { status = "操作失败 / Operation failed: " + error.localizedDescription }
        }
    }
}
