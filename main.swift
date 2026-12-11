import Cocoa
import Carbon

// FloatChat: non-activating floating Gemini chat panel (Option+Space).
// Key: Keychain service "floatchat-gemini". Overrides: ~/FloatChat/model.txt, prompt.txt

let defaultModel = "gemini-3.5-flash-lite"
let preferredModels = ["gemini-3.5-flash-lite", "gemini-3.1-flash-lite", "gemini-3.5-flash", "gemini-flash-latest"]
let defaultPrompt = "Answer as briefly as possible. Give the shortest correct answer: a few words or one sentence unless more is strictly necessary. No preamble, no filler, no follow-up offers."
let apiBase = "https://generativelanguage.googleapis.com/v1beta"
let requestDeadline: TimeInterval = 45

func fcPath(_ name: String) -> String { NSHomeDirectory() + "/FloatChat/" + name }
func readTrimmed(_ name: String) -> String {
    ((try? String(contentsOfFile: fcPath(name), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
}
func systemPrompt() -> String { let s = readTrimmed("prompt.txt"); return s.isEmpty ? defaultPrompt : s }
func currentModel() -> String { let s = readTrimmed("model.txt"); return s.isEmpty ? defaultModel : s }

// Failure log (no message content): timestamp + reason only.
func logError(_ m: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(m)\n"
    let path = fcPath("errors.log")
    if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(Data(line.utf8)); h.closeFile() }
    else { try? line.write(toFile: path, atomically: true, encoding: .utf8) }
}

struct FCError: LocalizedError { let msg: String; var errorDescription: String? { msg } }

func loadKeyFromKeychain() throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    p.arguments = ["find-generic-password", "-s", "floatchat-gemini", "-w"]
    let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let k = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if p.terminationStatus != 0 || k.isEmpty {
        throw FCError(msg: "No API key found. In Terminal run: security add-generic-password -a \"$USER\" -s floatchat-gemini -w")
    }
    return k
}

func runProc(_ exe: String, _ args: [String]) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
    p.standardOutput = Pipe(); p.standardError = Pipe()
    try? p.run(); p.waitUntilExit()
}

final class FloatPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              let key = event.charactersIgnoringModifiers else { return super.performKeyEquivalent(with: event) }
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
    var sendBtn: NSButton!
    var hotKeyRef: EventHotKeyRef?
    var history: [(role: String, text: String, image: String?)] = []
    var busy = false
    var currentTask: Task<Void, Never>?
    var cachedKey: String?
    var availableModels: Set<String>?

    let baseFont = NSFont.systemFont(ofSize: 12)
    let boldFont = NSFont.boldSystemFont(ofSize: 12)
    lazy var italicFont = NSFontManager.shared.convert(NSFont.systemFont(ofSize: 11), toHaveTrait: .italicFontMask)
    let dim = NSColor(white: 1, alpha: 0.5)

    // MARK: setup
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
        input.onSend = { [weak self] in self?.sendClicked() }
        input.onEscape = { [weak self] in self?.escapePressed() }
        iScroll.documentView = input

        func iconButton(_ symbol: String, _ size: CGFloat, _ tint: NSColor, _ tip: String, _ action: Selector) -> NSButton {
            let b = NSButton()
            b.isBordered = false
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
            b.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
            b.contentTintColor = tint
            b.imagePosition = .imageOnly
            b.target = self; b.action = action; b.toolTip = tip
            return b
        }
        sendBtn = iconButton("arrow.up.circle.fill", 26, .white, "Send (Enter). While waiting: stop (Esc)", #selector(sendClicked))
        let camBtn = iconButton("camera.viewfinder", 20, NSColor(white: 1, alpha: 0.75), "Send a screenshot of the screen with the active window", #selector(shotClicked))
        let winBtn = iconButton("macwindow", 18, NSColor(white: 1, alpha: 0.75), "Send a screenshot of the active window", #selector(shotWindowClicked))

        let content = NSView()
        let all: [NSView] = [tScroll, iScroll, sendBtn, camBtn, winBtn]
        all.forEach { content.addSubview($0); $0.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            tScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 6),
            tScroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -6),
            tScroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 4),
            tScroll.bottomAnchor.constraint(equalTo: iScroll.topAnchor, constant: -6),
            iScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
            iScroll.trailingAnchor.constraint(equalTo: winBtn.leadingAnchor, constant: -4),
            iScroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
            iScroll.heightAnchor.constraint(equalToConstant: 44),
            winBtn.trailingAnchor.constraint(equalTo: camBtn.leadingAnchor, constant: -2),
            camBtn.trailingAnchor.constraint(equalTo: sendBtn.leadingAnchor, constant: -2),
            sendBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            sendBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
            sendBtn.widthAnchor.constraint(equalToConstant: 30), sendBtn.heightAnchor.constraint(equalToConstant: 30),
            camBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            camBtn.widthAnchor.constraint(equalToConstant: 26), camBtn.heightAnchor.constraint(equalToConstant: 26),
            winBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            winBtn.widthAnchor.constraint(equalToConstant: 26), winBtn.heightAnchor.constraint(equalToConstant: 26),
        ])
        panel.contentView = content
        panel.initialFirstResponder = input

        note("Enter sends · Esc hides/stops · /clear\n")
        let status = registerHotKey()
        if status != noErr {
            panel.makeKeyAndOrderFront(nil)
            warn("Option+Space is taken by another app, so the hotkey is disabled. Quit that app or tell your assistant to change the hotkey.")
            logError("hotkey registration failed: \(status)")
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.ensureOnScreen()
        }
        Task { await self.refreshModels() }
    }

    // MARK: transcript helpers
    func append(_ s: String, bold: Bool = false, color: NSColor = .white) {
        transcript.textStorage?.append(NSAttributedString(string: s, attributes: [.font: bold ? boldFont : baseFont, .foregroundColor: color]))
        transcript.scrollToEndOfDocument(nil)
    }
    func note(_ s: String) { append(s, color: dim) }
    func warn(_ s: String) {
        transcript.textStorage?.append(NSAttributedString(string: "\n⚠ \(s)\n", attributes: [.font: italicFont, .foregroundColor: NSColor(white: 1, alpha: 0.65)]))
        transcript.scrollToEndOfDocument(nil)
    }

    func render(_ s: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for (i, rawLine) in s.components(separatedBy: "\n").enumerated() {
            var line = rawLine
            var lineBold = false
            if let r = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) { line.removeSubrange(r); lineBold = true }
            if let r = line.range(of: #"^(\s*)[\*\-]\s+"#, options: .regularExpression) {
                let indent = line[r].prefix { $0 == " " }
                line.replaceSubrange(r, with: indent + "• ")
            }
            if i > 0 { out.append(NSAttributedString(string: "\n")) }
            for (j, p) in line.components(separatedBy: "**").enumerated() {
                let b = lineBold || j % 2 == 1
                out.append(NSAttributedString(string: p, attributes: [.font: b ? boldFont : baseFont, .foregroundColor: NSColor.white]))
            }
        }
        return out
    }

    // MARK: window placement
    func ensureOnScreen() {
        let frames = NSScreen.screens.map { $0.visibleFrame }
        let f = panel.frame
        let ok = frames.contains { let i = $0.intersection(f); return i.width > 80 && i.height > 60 }
        if !ok, let main = NSScreen.main?.visibleFrame {
            var nf = f
            nf.size.width = min(nf.width, main.width - 40); nf.size.height = min(nf.height, main.height - 40)
            nf.origin = NSPoint(x: main.maxX - nf.width - 20, y: main.minY + 20)
            panel.setFrame(nf, display: true)
        }
    }

    func toggle() {
        if panel.isVisible { panel.orderOut(nil) }
        else { ensureOnScreen(); panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(input) }
    }

    func registerHotKey() -> OSStatus {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { (NSApp.delegate as? AppDelegate)?.toggle() }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x46434854), id: 1)
        return RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    // MARK: models
    func refreshModels() async {
        guard let key = try? await getKey() else { return }
        var req = URLRequest(url: URL(string: "\(apiBase)/models?pageSize=200")!)
        req.timeoutInterval = 10
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = j["models"] as? [[String: Any]] else { return }
        var set = Set<String>()
        for m in models {
            if let name = m["name"] as? String, let methods = m["supportedGenerationMethods"] as? [String],
               methods.contains("generateContent") { set.insert(name.replacingOccurrences(of: "models/", with: "")) }
        }
        if !set.isEmpty { availableModels = set }
    }

    func modelChain() -> [String] {
        var chain: [String] = []
        for m in [currentModel()] + preferredModels where !chain.contains(m) { chain.append(m) }
        if let avail = availableModels {
            let f = chain.filter { avail.contains($0) }
            if !f.isEmpty { return f }
            let skip = ["tts", "image", "live", "transcribe", "omni", "robotics", "computer", "customtools"]
            let alt = avail.filter { $0.hasPrefix("gemini-") && $0.contains("flash") && !skip.contains(where: $0.contains) }.sorted()
            if !alt.isEmpty { return Array(alt.prefix(3)) }
        }
        return chain
    }

    func getKey() async throws -> String {
        if let k = cachedKey { return k }
        let k = try await Task.detached { try loadKeyFromKeychain() }.value
        cachedKey = k
        return k
    }

    // MARK: chat
    func setBusy(_ b: Bool) {
        busy = b
        sendBtn.image = NSImage(systemSymbolName: b ? "stop.circle.fill" : "arrow.up.circle.fill", accessibilityDescription: nil)
    }
    func escapePressed() { if busy { cancelRequest() } else { panel.orderOut(nil) } }
    func cancelRequest() { currentTask?.cancel() }
    @objc func sendClicked() {
        if busy { cancelRequest(); return }
        submit(); panel.makeFirstResponder(input)
    }

    func submit(withImage image: String? = nil, overrideText: String? = nil) {
        var text = overrideText ?? input.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if (text.isEmpty && image == nil) || busy { return }
        let typedText = text
        if image != nil && text.isEmpty { text = "Answer or solve what is shown on the screen." }
        if image == nil { input.string = "" }
        if text == "/clear" && image == nil { history.removeAll(); transcript.string = ""; note("Cleared.\n"); return }

        if image != nil { for i in history.indices { history[i].image = nil } }
        history.append((role: "user", text: text, image: image))
        if history.count > 20 { history.removeFirst(history.count - 20) }
        while history.first?.role == "model" { history.removeFirst() }
        let shown = image != nil ? "[screenshot] " + typedText : text
        append("\nYou: ", bold: true); append((shown.count > 40 ? String(shown.prefix(40)) + "…" : shown) + "\n")
        append("\nGemini: ", bold: true)
        let startLoc = transcript.textStorage?.length ?? 0
        let snapshot = history
        setBusy(true)

        currentTask = Task { @MainActor in
            var reply = ""
            var usedModel = ""
            var failed = false
            let clearOutput: @MainActor () -> Void = {
                if let ts = self.transcript.textStorage, ts.length >= startLoc {
                    ts.deleteCharacters(in: NSRange(location: startLoc, length: ts.length - startLoc))
                }
            }
            do {
                let key = try await self.getKey()
                if self.availableModels == nil { await self.refreshModels() }
                let chain = self.modelChain()
                let contents = snapshot.map { m -> [String: Any] in
                    var parts: [[String: Any]] = []
                    if let img = m.image { parts.append(["inline_data": ["mime_type": "image/jpeg", "data": img]]) }
                    parts.append(["text": m.text])
                    return ["role": m.role, "parts": parts]
                }
                let body = try JSONSerialization.data(withJSONObject: [
                    "contents": contents,
                    "systemInstruction": ["parts": [["text": systemPrompt()]]],
                ] as [String: Any])
                let deadline = Date().addingTimeInterval(requestDeadline)
                var lastErr = "no response"
                var finished = false

                modelLoop: for (mi, model) in chain.enumerated() {
                    for attempt in 0..<2 {
                        try Task.checkCancellation()
                        if Date() > deadline { lastErr = "timed out after \(Int(requestDeadline))s (\(lastErr))"; break modelLoop }
                        clearOutput()
                        self.append(mi == 0 && attempt == 0 ? "thinking…" : "retrying (\(model))…", color: self.dim)
                        var req = URLRequest(url: URL(string: "\(apiBase)/models/\(model):streamGenerateContent?alt=sse")!)
                        req.httpMethod = "POST"
                        req.timeoutInterval = 20
                        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
                        req.httpBody = body
                        do {
                            let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                            if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                                var raw = ""
                                for try await l in bytes.lines { raw += l + "\n"; if raw.count > 4000 { break } }
                                var msg = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                                if let d = raw.data(using: .utf8),
                                   let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                                   let e = j["error"] as? [String: Any], let m = e["message"] as? String { msg = m }
                                lastErr = "HTTP \(http.statusCode) (\(model)): \(msg)"
                                logError(lastErr.prefix(200).description)
                                switch http.statusCode {
                                case 404, 429: continue modelLoop            // other models have their own quota/availability
                                case 500, 503, 504:
                                    try await Task.sleep(nanoseconds: UInt64(1_000_000_000) << UInt64(attempt))
                                    continue
                                default: throw FCError(msg: lastErr)          // 400/401/403: retrying cannot help
                                }
                            }
                            clearOutput()
                            usedModel = model
                            for try await line in bytes.lines {
                                try Task.checkCancellation()
                                guard line.hasPrefix("data:") else { continue }
                                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                                guard let d = payload.data(using: .utf8),
                                      let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                                      let cands = j["candidates"] as? [[String: Any]],
                                      let parts = (cands.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]] else { continue }
                                for p in parts { if let t = p["text"] as? String { reply += t; self.append(t) } }
                            }
                            finished = true
                            break modelLoop
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch let e as FCError {
                            throw e
                        } catch {
                            if (error as? URLError)?.code == .cancelled { throw CancellationError() }
                            lastErr = "\(model): \(error.localizedDescription)"
                            logError(lastErr)
                            if !reply.isEmpty { failed = true; finished = true; break modelLoop }   // keep partial answer
                            try await Task.sleep(nanoseconds: UInt64(800_000_000) << UInt64(attempt))
                        }
                    }
                }
                if !finished { throw FCError(msg: lastErr) }
                if reply.isEmpty { clearOutput(); self.note("(empty response)") }
                else if let ts = self.transcript.textStorage {
                    ts.replaceCharacters(in: NSRange(location: startLoc, length: ts.length - startLoc), with: self.render(reply))
                }
                if failed { self.warn("connection dropped, answer may be cut off") }
                self.history.append((role: "model", text: reply.isEmpty ? "(empty response)" : reply, image: nil))
                if !usedModel.isEmpty { self.note("\n· \(usedModel)\n") }
            } catch is CancellationError {
                clearOutput()
                self.note("(stopped)\n")
                if self.history.last?.role == "user" { self.history.removeLast() }
            } catch {
                clearOutput()
                self.warn(error.localizedDescription)
                if self.history.last?.role == "user" { self.history.removeLast() }
            }
            self.setBusy(false)
            self.currentTask = nil
        }
    }

    // MARK: screenshots
    func ensureScreenAccess() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        _ = CGRequestScreenCaptureAccess()
        warn("Screen Recording is not allowed for FloatChat. Turn it on in System Settings > Privacy & Security > Screen Recording, then try again.")
        return false
    }

    func activeWindow() -> (id: Int, bounds: CGRect)? {
        guard let front = NSWorkspace.shared.frontmostApplication,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list {
            guard (w[kCGWindowOwnerPID as String] as? Int32) == front.processIdentifier,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let wid = w[kCGWindowNumber as String] as? Int,
                  let bd = w[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bd as CFDictionary), rect.height > 50 else { continue }
            return (wid, rect)
        }
        return nil
    }

    func displayNumber(containing rect: CGRect?) -> Int {
        guard let rect = rect else { return 1 }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16); var n: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &n)
        let c = CGPoint(x: rect.midX, y: rect.midY)
        for i in 0..<Int(n) where CGDisplayBounds(ids[i]).contains(c) { return i + 1 }
        return 1
    }

    func finishShot(path: String, typed: String) {
        defer { try? FileManager.default.removeItem(atPath: path) }
        guard let data = FileManager.default.contents(atPath: path), data.count > 0 else {
            warn("Screenshot failed (check Screen Recording permission).")
            return
        }
        input.string = ""
        submit(withImage: data.base64EncodedString(), overrideText: typed)
    }

    @objc func shotClicked() {
        if busy || !ensureScreenAccess() { return }
        let typed = input.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = displayNumber(containing: activeWindow()?.bounds)   // display of the active window
        panel.orderOut(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            let path = NSTemporaryDirectory() + "floatchat-shot.jpg"
            try? FileManager.default.removeItem(atPath: path)
            runProc("/usr/sbin/screencapture", ["-x", "-D", String(display), "-t", "jpg", path])
            runProc("/usr/bin/sips", ["-Z", "1600", path])
            self.panel.makeKeyAndOrderFront(nil)
            self.panel.makeFirstResponder(self.input)
            self.finishShot(path: path, typed: typed)
        }
    }

    @objc func shotWindowClicked() {
        if busy || !ensureScreenAccess() { return }
        let typed = input.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let win = activeWindow() else { warn("No active window found."); return }
        let path = NSTemporaryDirectory() + "floatchat-win.jpg"
        try? FileManager.default.removeItem(atPath: path)
        runProc("/usr/sbin/screencapture", ["-x", "-o", "-l", String(win.id), "-t", "jpg", path])
        runProc("/usr/bin/sips", ["-Z", "1600", path])
        finishShot(path: path, typed: typed)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
