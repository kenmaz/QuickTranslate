import SwiftUI

@main
struct QuickTranslateApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var hotKeyManager: HotKeyManager!
    private let hotKeyStatusItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let accessibilitySettingsItem = NSMenuItem(title: "アクセシビリティ設定を開く…", action: #selector(openAccessibilitySettings), keyEquivalent: "")
    private let inputMonitoringSettingsItem = NSMenuItem(title: "入力監視の設定を開く…", action: #selector(openInputMonitoringSettings), keyEquivalent: "")
    private var translationWindowController: TranslationWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Dockアイコンを非表示
        NSApp.setActivationPolicy(.accessory)

        setupMenuBar()
        setupHotKey()
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "translate", accessibilityDescription: "QuickTranslate")
        }

        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "翻訳ウインドウを開く", action: #selector(openTranslationWindow), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "クリップボードから翻訳 (⌘C×2)", action: #selector(translateFromClipboard), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(hotKeyStatusItem)
        menu.addItem(accessibilitySettingsItem)
        menu.addItem(inputMonitoringSettingsItem)
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "QuickTranslateについて", action: #selector(showAboutPanel), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "終了", action: #selector(quitApp), keyEquivalent: "q"))
        menu.delegate = self
        statusItem.menu = menu
    }

    /// メニューを開くたびにショートカットの状態を反映する
    func menuNeedsUpdate(_ menu: NSMenu) {
        var needsPermission = false
        switch HotKeyManager.status {
        case .active:
            hotKeyStatusItem.title = "⌘C×2: 有効"
        case .permissionMissing:
            hotKeyStatusItem.title = "⚠️ ⌘C×2: 権限がありません (下のどちらかを許可)"
            needsPermission = true
        case .blockedBySecureInput(let appName):
            let owner = appName.map { " (おそらく \($0))" } ?? ""
            hotKeyStatusItem.title = "⚠️ ⌘C×2: 他のアプリ\(owner)がキー入力を保護中のため使えません"
        case .tapUnavailable:
            hotKeyStatusItem.title = "⚠️ ⌘C×2: キー入力の監視を開始できません (再試行中)"
        }
        accessibilitySettingsItem.isHidden = !needsPermission
        inputMonitoringSettingsItem.isHidden = !needsPermission
    }

    @objc private func openAccessibilitySettings() {
        openPrivacySettings("Privacy_Accessibility")
    }

    @objc private func openInputMonitoringSettings() {
        HotKeyManager.requestInputMonitoring()
        openPrivacySettings("Privacy_ListenEvent")
    }

    private func openPrivacySettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func setupHotKey() {
        hotKeyManager = HotKeyManager()
        hotKeyManager.register { [weak self] in
            self?.translateFromClipboard()
        }
    }

    @objc private func openTranslationWindow() {
        showTranslationWindow(original: "", result: "", isError: false)
    }

    @objc private func translateFromClipboard() {
        let pasteboard = NSPasteboard.general
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else {
            showTranslationWindow(original: "", result: "クリップボードにテキストがありません", isError: true)
            return
        }

        showTranslationWindow(original: text, result: nil, isError: false)
        translateText(text)
    }

    private func translateText(_ text: String, source: TranslationLanguage? = nil, target: TranslationLanguage? = nil) {
        Task {
            do {
                let result: TranslationResult
                if #available(macOS 26.0, *) {
                    result = try await AppleTranslator().translate(text: text, source: source, target: target)
                } else {
                    throw NSError(domain: "QuickTranslate", code: 1, userInfo: [NSLocalizedDescriptionKey: "Apple Translation requires macOS 26.0 or later. Please download translation languages in System Settings > General > Language & Region > Translation Languages."])
                }
                await MainActor.run {
                    self.translationWindowController?.updateResult(result.text, sourceLanguage: result.sourceLanguage, targetLanguage: result.targetLanguage)
                }
            } catch {
                await MainActor.run {
                    if let setupError = error as? AppleTranslatorError, setupError.isSetupError {
                        self.showLanguageSetupAlert(error: setupError)
                    }
                    self.translationWindowController?.updateResult("エラー: \(error.localizedDescription)")
                    self.translationWindowController?.setError(true)
                }
            }
        }
    }

    private func showTranslationWindow(original: String, result: String?, isError: Bool) {
        if translationWindowController == nil {
            translationWindowController = TranslationWindowController()
            translationWindowController?.onTranslate = { [weak self] text, source, target in
                self?.translationWindowController?.updateForRetranslation(original: text)
                self?.translateText(text, source: source, target: target)
            }
            translationWindowController?.onClose = {
                NSApp.setActivationPolicy(.accessory)
            }
        }
        translationWindowController?.show(original: original, result: result, isError: isError)
        activateApp()
    }

    private func showLanguageSetupAlert(error: AppleTranslatorError) {
        let alert = NSAlert()
        alert.messageText = "翻訳言語がインストールされていません"
        alert.informativeText = "Apple翻訳を使用するには、システム設定から翻訳言語をダウンロードしてください。\n\nシステム設定 > 一般 > 言語と地域 > 翻訳言語"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "システム設定を開く")
        alert.addButton(withTitle: "閉じる")

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            if let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    private func activateApp() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func showAboutPanel() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
