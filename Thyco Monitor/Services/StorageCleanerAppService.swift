import AppKit
import UniformTypeIdentifiers

struct StorageCleanerAppInfo {
    let url: URL
    let name: String
    let icon: NSImage
}

/// 用户自定义的存储清理 App（路径持久化于 UserDefaults）
enum StorageCleanerAppService {
    private static let pathKey = "storageCleanerAppPath"

    static func savedApp(in defaults: UserDefaults = .standard) -> StorageCleanerAppInfo? {
        guard let path = defaults.string(forKey: pathKey) else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        // 外置卷可能暂时不在线，读取失败不能替用户清除已保存的选择。
        guard url.pathExtension == "app", FileManager.default.fileExists(atPath: path) else { return nil }

        return StorageCleanerAppInfo(
            url: url,
            name: appDisplayName(for: url),
            icon: NSWorkspace.shared.icon(forFile: path)
        )
    }

    @MainActor
    @discardableResult
    static func pickApp(language: AppLanguage) -> StorageCleanerAppInfo? {
        let strings = MonitorStrings(language: language)
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = strings.cleanerPickerPrompt
        panel.message = strings.cleanerPickerMessage

        guard panel.runModal() == .OK, let url = panel.url else { return nil }

        UserDefaults.standard.set(url.path, forKey: pathKey)
        return savedApp()
    }

    @MainActor
    static func openApp(_ app: StorageCleanerAppInfo) async -> Bool {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true

        do {
            _ = try await NSWorkspace.shared.openApplication(at: app.url, configuration: configuration)
            return true
        } catch {
            return false
        }
    }

    static func clearApp(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: pathKey)
    }

    private static func appDisplayName(for url: URL) -> String {
        if let bundle = Bundle(url: url) {
            if let display = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
               !display.isEmpty {
                return display
            }
            if let name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String,
               !name.isEmpty {
                return name
            }
        }
        return url.deletingPathExtension().lastPathComponent
    }
}
