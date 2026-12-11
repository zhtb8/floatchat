import Cocoa
import Carbon

// FloatChat (API version): non-activating floating panel + Gemini API chat.
// Key lives in Keychain: service "floatchat-gemini". Model override: ~/FloatChat/model.txt

let defaultModel = "gemini-3.5-flash-lite"
let defaultPrompt = "Answer as briefly as possible. Give the shortest correct answer: a few words or one sentence unless more is strictly necessary. No preamble, no filler, no follow-up offers."

func systemPrompt() -> String {
    let s = (try? String(contentsOfFile: NSHomeDirectory() + "/FloatChat/prompt.txt", encoding: .utf8))?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return s.isEmpty ? defaultPrompt : s
}

func loadKey() throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    p.arguments = ["find-generic-password", "-s", "floatchat-gemini", "-w"]
    let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
    try p.run(); p.waitUntilExit()
    let k = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if p.terminationStatus != 0 || k.isEmpty {
        throw NSError(domain: "floatchat", code: 1, userInfo: [NSLocalizedDescriptionKey:
            "No API key found. In Terminal run:\nsecurity add-generic-password -a \"$USER\" -s floatchat-gemini -w"])
    }
    return k
}

func currentModel() -> String {
    let s = (try? String(contentsOfFile: NSHomeDirectory() + "/FloatChat/model.txt", encoding: .utf8))?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return s.isEmpty ? defaultModel : s
}

final class FloatPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              let key = event.charactersIgnoringModifiers else {
            return super.performKeyEquivalent(with: event)
        }
        let sel: Selector?
        switch key {
        case "c": sel = #selector(NSText.copy(_:))
        case "v": sel = #selector(NSText.paste(_:))
        case "x": sel = #selector(NSText.cut(_:))
        case "a": sel = #selector(NSText.selectAll(_:))
        case "z": sel = Selector(("undo:"))
        default: sel = nil
        }
        if let sel = sel, NSApp.sendAction(sel, to: nil, from: self) { return true }
        return super.performKeyEquivalent(with: event)
    }
}

final class InputView: NSTextView {
    var onSend: (() -> Void)?
    var onEscape: (() -> Void)?
    override func keyDown(with e: NSEvent) {
        if e.keyCode == 36 || e.keyCode == 76 {
            if e.modifierFlags.contains(.shift) { insertNewline(nil) } else { onSend?() }
            return
        }
        if e.keyCode == 53 { onEscape?(); return }
        super.keyDown(with: e)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var panel: FloatPanel!
    var transcript: NSTextView!
    var input: InputView!
    var hotKeyRef: EventHotKeyRef?
    var history: [(role: String, text: String, image: String?)] = []
    var busy = false

    let baseFont = NSFont.systemFont(ofSize: 12)
    let boldFont = NSFont.boldSystemFont(ofSize: 12)

    func applicationDidFinishLaunching(_ n: Notification) {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w: CGFloat = 250, h: CGFloat = 270
        let rect = NSRect(x: screen.maxX - w - 20, y: screen.minY + 20, width: w, height: h)

        panel = FloatPanel(contentRect: rect,
                           styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.setFrameAutosaveName("FloatChatAPIPanelTiny")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isMovableByWindowBackground = true
        panel.alphaValue = 0.95
        panel.appearance = NSAppearance(named: .darkAqua)

        // transcript
        let tScroll = NSScrollView()
        tScroll.hasVerticalScroller = true
        tScroll.drawsBackground = false
        transcript = NSTextView()
        transcript.isEditable = false
        transcript.isSelectable = true
        transcript.drawsBackground = false
        transcript.textContainerInset = NSSize(width: 6, height: 6)
        transcript.isVerticallyResizable = true
        transcript.isHorizontallyResizable = false
        transcript.autoresizingMask = [.width]
        transcript.textContainer?.widthTracksTextView = true
        tScroll.documentView = transcript

        // input
        let iScroll = NSScrollView()
        iScroll.hasVerticalScroller = false
        iScroll.borderType = .noBorder
        iScroll.wantsLayer = true
        iScroll.layer?.cornerRadius = 8
        iScroll.layer?.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor
        input = InputView()
        input.font = baseFont
        input.isRichText = false
        input.drawsBackground = false
        input.textColor = .white
        input.insertionPointColor = .white
        input.textContainerInset = NSSize(width: 4, height: 6)
        input.isVerticallyResizable = true
        input.autoresizingMask = [.width]
        input.textContainer?.widthTracksTextView = true
        input.onSend = { [weak self] in self?.submit() }
        input.onEscape = { [weak self] in self?.panel.orderOut(nil) }
        iScroll.documentView = input

        let sendBtn = NSButton()
        sendBtn.bezelStyle = .regularSquare
        sendBtn.isBordered = false
        sendBtn.image = NSImage(systemSymbolName: "arrow.up.circle.fill", accessibilityDescription: "Send")
        sendBtn.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 26, weight: .regular)
        sendBtn.contentTintColor = NSColor.white
        sendBtn.imagePosition = .imageOnly
        sendBtn.target = self
        sendBtn.action = #selector(sendClicked)
        sendBtn.toolTip = "Send (Enter)"

        let camBtn = NSButton()
        camBtn.isBordered = false
        camBtn.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Screenshot")
        camBtn.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 20, weight: .regular)
        camBtn.contentTintColor = NSColor(white: 1, alpha: 0.75)
        camBtn.imagePosition = .imageOnly
        camBtn.target = self
        camBtn.action = #selector(shotClicked)
        camBtn.toolTip = "Send a screenshot of your screen (plus any text typed)"

        let winBtn = NSButton()
        winBtn.isBordered = false
        winBtn.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: "Window screenshot")
        winBtn.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        winBtn.contentTintColor = NSColor(white: 1, alpha: 0.75)
        winBtn.imagePosition = .imageOnly
        winBtn.target = self
        winBtn.action = #selector(shotWindowClicked)
        winBtn.toolTip = "Send a screenshot of the active window (plus any text typed)"

        let content = NSView()
        content.addSubview(tScroll); content.addSubview(iScroll); content.addSubview(sendBtn); content.addSubview(camBtn); content.addSubview(winBtn)
        for v in [tScroll, iScroll, sendBtn, camBtn, winBtn] { v.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            tScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 6),
            tScroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -6),
            tScroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 4),
            tScroll.bottomAnchor.constraint(equalTo: iScroll.topAnchor, constant: -6),
            iScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
            iScroll.trailingAnchor.constraint(equalTo: winBtn.leadingAnchor, constant: -4),
            winBtn.trailingAnchor.constraint(equalTo: camBtn.leadingAnchor, constant: -2),
            winBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            winBtn.widthAnchor.constraint(equalToConstant: 26),
            winBtn.heightAnchor.constraint(equalToConstant: 26),
            camBtn.trailingAnchor.constraint(equalTo: sendBtn.leadingAnchor, constant: -2),
            camBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            camBtn.widthAnchor.constraint(equalToConstant: 26),
            camBtn.heightAnchor.constraint(equalToConstant: 26),
            sendBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            sendBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
            sendBtn.widthAnchor.constraint(equalToConstant: 30),
            sendBtn.heightAnchor.constraint(equalToConstant: 30),
            iScroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
            iScroll.heightAnchor.constraint(equalToConstant: 44),
        ])
        panel.contentView = content
        panel.initialFirstResponder = input

        note("Enter sends · Esc hides · /clear\n")
        registerHotKey()
    }

    // MARK: transcript helpers
    func append(_ s: String, bold: Bool = false, color: NSColor = .white) {
        let a = NSAttributedString(string: s, attributes: [.font: bold ? boldFont : baseFont, .foregroundColor: color])
        transcript.textStorage?.append(a)
        transcript.scrollToEndOfDocument(nil)
    }
    func note(_ s: String) { append(s, color: NSColor(white: 1, alpha: 0.5)) }

    // light markdown cleanup: **bold**, headings, bullets
    func render(_ s: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let white = NSColor.white
        for (i, rawLine) in s.components(separatedBy: "\n").enumerated() {
            var line = rawLine
            var lineBold = false
            if let r = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) { line.removeSubrange(r); lineBold = true }
            if let r = line.range(of: #"^(\s*)[\*\-]\s+"#, options: .regularExpression) {
                let indent = line[r].prefix { $0 == " " }
                line.replaceSubrange(r, with: indent + "• ")
            }
            if i > 0 { out.append(NSAttributedString(string: "\n")) }
            let parts = line.components(separatedBy: "**")
            for (j, p) in parts.enumerated() {
                let b = lineBold || j % 2 == 1
                out.append(NSAttributedString(string: p, attributes: [.font: b ? boldFont : baseFont, .foregroundColor: white]))
            }
        }
        return out
    }

    @objc func sendClicked() { submit(); panel.makeFirstResponder(input) }

    @objc func shotClicked() {
        if busy { return }
        let typed = input.string.trimmingCharacters(in: .whitespacesAndNewlines)
        panel.orderOut(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            let path = NSTemporaryDirectory() + "floatchat-shot.jpg"
            try? FileManager.default.removeItem(atPath: path)
            func run(_ exe: String, _ args: [String]) {
                let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
                p.standardOutput = Pipe(); p.standardError = Pipe()
                try? p.run(); p.waitUntilExit()
            }
            run("/usr/sbin/screencapture", ["-x", "-m", "-t", "jpg", path])
            run("/usr/bin/sips", ["-Z", "1600", path])
            self.panel.makeKeyAndOrderFront(nil)
            self.panel.makeFirstResponder(self.input)
            guard let data = FileManager.default.contents(atPath: path), data.count > 0 else {
                self.append("\nScreenshot failed. Allow Screen Recording for FloatChat in System Settings > Privacy & Security.\n", color: NSColor.white)
                return
            }
            try? FileManager.default.removeItem(atPath: path)
            self.input.string = ""
            self.submit(withImage: data.base64EncodedString(), overrideText: typed)
        }
    }

    @objc func shotWindowClicked() {
        if busy { return }
        let typed = input.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let front = NSWorkspace.shared.frontmostApplication,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let win = list.first(where: {
                  ($0[kCGWindowOwnerPID as String] as? Int32) == front.processIdentifier &&
                  ($0[kCGWindowLayer as String] as? Int) == 0 &&
                  (($0[kCGWindowBounds as String] as? [String: Any])?["Height"] as? Double ?? 0) > 50
              }),
              let wid = win[kCGWindowNumber as String] as? Int else {
            append("\nNo active window found.\n", color: NSColor.white); return
        }
        let path = NSTemporaryDirectory() + "floatchat-win.jpg"
        try? FileManager.default.removeItem(atPath: path)
        for (exe, args) in [("/usr/sbin/screencapture", ["-x", "-o", "-l", String(wid), "-t", "jpg", path]),
                            ("/usr/bin/sips", ["-Z", "1600", path])] {
            let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
            p.standardOutput = Pipe(); p.standardError = Pipe()
            try? p.run(); p.waitUntilExit()
        }
        guard let data = FileManager.default.contents(atPath: path), data.count > 0 else {
            append("\nWindow screenshot failed. Allow Screen Recording for FloatChat in System Settings > Privacy & Security.\n", color: NSColor.white); return
        }
        try? FileManager.default.removeItem(atPath: path)
        input.string = ""
        submit(withImage: data.base64EncodedString(), overrideText: typed)
    }

    // MARK: chat
    func submit(withImage image: String? = nil, overrideText: String? = nil) {
        var text = overrideText ?? input.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if (text.isEmpty && image == nil) || busy { return }
        let typedText = text
        if image != nil && text.isEmpty { text = "Answer or solve what is shown on the screen." }
        if image == nil { input.string = "" }
        if text == "/clear" {
            history.removeAll(); transcript.string = ""; note("Cleared.\n"); return
        }
        if image != nil { for i in history.indices { history[i].image = nil } }
        history.append((role: "user", text: text, image: image))
        let shown = image != nil ? "[screenshot] " + typedText : text
        append("\nYou: ", bold: true, color: NSColor.white); append((shown.count > 40 ? String(shown.prefix(40)) + "…" : shown) + "\n")
        append("\nGemini: ", bold: true, color: NSColor.white)
        let startLoc = transcript.textStorage?.length ?? 0
        busy = true
        let snapshot = history
        Task { @MainActor in
            var reply = ""
            do {
                let key = try loadKey()
                var models = [currentModel(), "gemini-3.1-flash-lite", "gemini-3.5-flash", "gemini-flash-latest"]
                models = models.enumerated().filter { models.firstIndex(of: $0.element) == $0.offset }.map { $0.element }
                let contents = snapshot.map { m -> [String: Any] in
                    var parts: [[String: Any]] = []
                    if let img = m.image { parts.append(["inline_data": ["mime_type": "image/jpeg", "data": img]]) }
                    parts.append(["text": m.text])
                    return ["role": m.role, "parts": parts]
                }
                let bodyData = try JSONSerialization.data(withJSONObject: ["contents": contents, "systemInstruction": ["parts": [["text": systemPrompt()]]]] as [String: Any])
                var lastErr = "unknown error"
                var done = false
                outer: for (mi, model) in models.enumerated() {
                    for attempt in 0..<2 {
                        let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):streamGenerateContent?alt=sse")!
                        var req = URLRequest(url: url)
                        req.httpMethod = "POST"
                        req.timeoutInterval = 40
                        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
                        req.httpBody = bodyData
                        let status = mi == 0 && attempt == 0 ? "thinking…" : "retrying (\(model))…"
                        self.append(status, color: NSColor(white: 1, alpha: 0.4))
                        let statusLen = status.count
                        func clearStatus() {
                            if let ts = self.transcript.textStorage, ts.length >= startLoc + statusLen {
                                ts.deleteCharacters(in: NSRange(location: startLoc, length: ts.length - startLoc))
                            }
                        }
                        do {
                            let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                            if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                                var body = ""
                                for try await l in bytes.lines { body += l + "\n" }
                                var msg = body
                                if let d = body.data(using: .utf8),
                                   let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                                   let e = j["error"] as? [String: Any], let m = e["message"] as? String { msg = m }
                                lastErr = "HTTP \(http.statusCode) (\(model)): \(msg)"
                                clearStatus()
                                if [404, 429, 500, 503, 504].contains(http.statusCode) {
                                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                                    continue
                                }
                                break outer
                            }
                            clearStatus()
                            for try await line in bytes.lines {
                                guard line.hasPrefix("data:") else { continue }
                                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                                guard let d = payload.data(using: .utf8),
                                      let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                                      let cands = j["candidates"] as? [[String: Any]],
                                      let parts = (cands.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]] else { continue }
                                for p in parts { if let t = p["text"] as? String { reply += t; self.append(t) } }
                            }
                            done = true
                            break outer
                        } catch {
                            clearStatus()
                            if !reply.isEmpty { throw error }
                            lastErr = "\(model): \(error.localizedDescription)"
                            try? await Task.sleep(nanoseconds: 800_000_000)
                        }
                    }
                }
                if !done { throw NSError(domain: "floatchat", code: 2, userInfo: [NSLocalizedDescriptionKey: lastErr]) }
                if reply.isEmpty { reply = "(empty response)"; self.append(reply, color: NSColor.white) }
                else if let ts = self.transcript.textStorage {
                    let r = NSRange(location: startLoc, length: ts.length - startLoc)
                    ts.replaceCharacters(in: r, with: self.render(reply))
                }
                self.history.append((role: "model", text: reply, image: nil))
            } catch {
                self.append("\n\(error.localizedDescription)\n", color: NSColor.white)
                if self.history.last?.role == "user" { self.history.removeLast() }
            }
            self.append("\n")
            self.busy = false
        }
    }

    func toggle() {
        if panel.isVisible { panel.orderOut(nil) }
        else { panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(input) }
    }

    func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            (NSApp.delegate as? AppDelegate)?.toggle()
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x46434854), id: 1)
        RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &hotKeyRef)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
