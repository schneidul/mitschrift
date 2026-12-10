import Cocoa
import WebKit
import UniformTypeIdentifiers

// Mitschrift – native Mac-App.
// Die Oberfläche ist dieselbe wie in der Android-App (index.html),
// die Erkennung läuft mit Apples Spracherkennung (Speech-Framework).

let burgundy = NSColor(srgbRed: 0x5E / 255.0, green: 0x1A / 255.0, blue: 0x2B / 255.0, alpha: 1)

final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    var window: NSWindow!
    var web: WKWebView!
    var speech: Transcriber!
    var pageReady = false
    var pendingFiles: [URL] = []
    var lang = "de-DE"
    var offline = true

    func applicationDidFinishLaunching(_ note: Notification) {
        buildMenu()

        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "bridge")
        config.websiteDataStore = .default()

        web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 820),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Mitschrift"
        window.titlebarAppearsTransparent = true
        window.backgroundColor = burgundy
        window.minSize = NSSize(width: 380, height: 480)
        window.contentView = web
        window.setFrameAutosaveName("MitschriftHauptfenster")
        if !window.setFrameUsingName("MitschriftHauptfenster") { window.center() }
        window.makeKeyAndOrderFront(nil)

        speech = Transcriber { [weak self] msg in self?.emit(msg) }

        if let index = Bundle.main.url(forResource: "index", withExtension: "html") {
            web.loadFileURL(index, allowingReadAccessTo: index.deletingLastPathComponent())
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    // Audiodateien per "Öffnen mit …" oder aufs Dock-Symbol gezogen
    func application(_ application: NSApplication, open urls: [URL]) {
        if pageReady, let u = urls.first { speech.transcribeFile(u, lang: lang, offline: offline) }
        else { pendingFiles.append(contentsOf: urls) }
    }

    // MARK: Brücke

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let s = message.body as? String, let d = s.data(using: .utf8),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let cmd = o["cmd"] as? String else { return }
        if let l = o["lang"] as? String { lang = l }
        if let off = o["offline"] as? Bool { offline = off }
        switch cmd {
        case "ready":
            pageReady = true
            emit(speech.info(lang: lang))
            if let u = pendingFiles.first { pendingFiles.removeAll(); speech.transcribeFile(u, lang: lang, offline: offline) }
        case "live.start": speech.startLive(lang: lang, offline: offline)
        case "live.stop": speech.stopLive()
        case "file.pick": pickFile()
        case "file.cancel": speech.cancelFile()
        case "copy":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(o["text"] as? String ?? "", forType: .string)
            emit(["type": "toast", "msg": "Kopiert"])
        case "share": share(o["text"] as? String ?? "")
        case "save": save(o["text"] as? String ?? "", name: o["name"] as? String ?? "Mitschrift.txt")
        default: break
        }
    }

    func emit(_ msg: [String: Any]) {
        let run = { [weak self] in
            guard let self = self,
                  let d = try? JSONSerialization.data(withJSONObject: msg),
                  let js = String(data: d, encoding: .utf8) else { return }
            self.web.evaluateJavaScript("window.onNative&&window.onNative(\(js))", completionHandler: nil)
        }
        if Thread.isMainThread { run() } else { DispatchQueue.main.async(execute: run) }
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio, .mpeg4Audio, .mp3, .wav, .aiff, .mpeg4Movie, .quickTimeMovie]
        panel.prompt = "Umwandeln"
        panel.message = "Audiodatei wählen, die in Text umgewandelt werden soll"
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard let self = self, resp == .OK, let u = panel.url else { return }
            self.speech.transcribeFile(u, lang: self.lang, offline: self.offline)
        }
    }

    private func share(_ text: String) {
        let picker = NSSharingServicePicker(items: [text])
        let r = NSRect(x: web.bounds.midX - 1, y: web.bounds.midY - 1, width: 2, height: 2)
        picker.show(relativeTo: r, of: web, preferredEdge: .minY)
    }

    private func save(_ text: String, name: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = name
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let u = panel.url else { return }
            do {
                try text.write(to: u, atomically: true, encoding: .utf8)
                self?.emit(["type": "toast", "msg": "Gespeichert"])
            } catch {
                self?.emit(["type": "error", "title": "Speichern ging nicht", "msg": error.localizedDescription])
            }
        }
    }

    // Links nach außen im normalen Browser öffnen
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = action.request.url, url.scheme != "file", url.scheme != "about" {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    @objc func reload(_ sender: Any?) { pageReady = false; web.reload() }
    @objc func openAudio(_ sender: Any?) { pickFile() }

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Über Mitschrift", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Mitschrift ausblenden", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Mitschrift beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let file = NSMenu(title: "Ablage")
        let o = file.addItem(withTitle: "Audiodatei umwandeln …", action: #selector(openAudio(_:)), keyEquivalent: "o")
        o.target = self
        fileItem.submenu = file
        main.addItem(fileItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Bearbeiten")
        edit.addItem(withTitle: "Widerrufen", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Wiederholen", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Ausschneiden", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Kopieren", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Einsetzen", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Alles auswählen", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let viewItem = NSMenuItem()
        let view = NSMenu(title: "Darstellung")
        let r = view.addItem(withTitle: "Neu laden", action: #selector(reload(_:)), keyEquivalent: "r")
        r.target = self
        viewItem.submenu = view
        main.addItem(viewItem)

        let winItem = NSMenuItem()
        let win = NSMenu(title: "Fenster")
        win.addItem(withTitle: "Im Dock ablegen", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        win.addItem(withTitle: "Zoomen", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        win.addItem(withTitle: "Fenster schließen", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winItem.submenu = win
        main.addItem(winItem)
        NSApp.windowsMenu = win

        NSApp.mainMenu = main
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
