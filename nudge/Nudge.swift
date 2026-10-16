// nudge: macOS pop-ups for notch-grok.
//
//   nudge alert   --title T --msg M [--emoji E] [--strikes N] [--secs 600]   (centered; strikes>0 adds a pulsing red screen edge)
//   nudge toast   --title T --msg M [--emoji E] [--strikes N] [--secs 90] [--sound Glass]
//   nudge overlay --title T --msg M [--emoji E] [--strikes N] [--wait 30]
//   nudge jail    --title T --msg M --app "App Name" [--url host1|host2] --until <unix> [--emoji E]
//
// toast:   floating card, top-right, every Space. Click or wait to dismiss.
// overlay: full-screen on every display. Locked for --wait seconds, then type your next action to close.
//          The commitment goes to ../state/commitments.log.
// jail:    overlay first, then until --until: whenever --app is frontmost (and, for browsers, the
//          active tab matches --url), the overlay comes back and the app gets hidden.
//          Typing "override: <reason>" ends the jail; the reason goes to ../state/overrides.log.
// Kill switch: touch ../state/nudge.off (overlay/jail degrade to toast), or `pkill -f nudge/nudge`.
import AppKit

let argv = CommandLine.arguments
func arg(_ k: String, _ d: String = "") -> String {
    if let i = argv.firstIndex(of: "--" + k), i + 1 < argv.count { return argv[i + 1] }
    return d
}
var mode = argv.count > 1 ? argv[1] : "toast"
let title = arg("title", "notch-grok")
let msg = arg("msg")
let emoji = arg("emoji", "🫵")
let strikes = Int(arg("strikes", "0")) ?? 0
let stateDir = URL(fileURLWithPath: argv[0]).resolvingSymlinksInPath()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("state")
if mode != "toast" && FileManager.default.fileExists(atPath: stateDir.appendingPathComponent("nudge.off").path) {
    mode = "toast"
}

func appendLog(_ name: String, _ line: String) {
    let url = stateDir.appendingPathComponent(name)
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let text = "\(f.string(from: Date())) \(line.replacingOccurrences(of: "\n", with: " "))\n"
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(text.data(using: .utf8)!); h.closeFile() }
    else { try? text.write(to: url, atomically: true, encoding: .utf8) }
}

func play(_ name: String) { NSSound(named: NSSound.Name(name))?.play() }

func label(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .white) -> NSTextField {
    let l = NSTextField(wrappingLabelWithString: s)
    l.font = NSFont.systemFont(ofSize: size, weight: weight)
    l.textColor = color
    l.alignment = .center
    return l
}

func strikeDots(_ n: Int) -> String {
    n <= 0 ? "" : String(repeating: "●", count: min(n, 3)) + String(repeating: "○", count: max(0, 3 - n)) + "  strike \(n)"
}

class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: toast

class Toast: NSObject {
    var win: NSPanel!
    func show() {
        let w: CGFloat = 440, pad: CGFloat = 18
        let screen = NSScreen.main!.visibleFrame
        let body = label(msg, size: 14, color: NSColor(white: 0.92, alpha: 1))
        body.alignment = .left
        body.preferredMaxLayoutWidth = w - 110
        let h = max(130, body.intrinsicContentSize.height + 82)
        win = NSPanel(contentRect: NSRect(x: screen.maxX - w - 16, y: screen.maxY - h - 16, width: w, height: h),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        win.level = .statusBar
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = true
        let v = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        v.material = .hudWindow; v.state = .active; v.blendingMode = .behindWindow
        v.wantsLayer = true; v.layer?.cornerRadius = 18; v.layer?.masksToBounds = true
        v.layer?.borderWidth = 2
        v.layer?.borderColor = (strikes > 0 ? NSColor.systemRed : NSColor.systemOrange).cgColor
        let icon = label(emoji, size: 56)
        icon.frame = NSRect(x: pad, y: h - 86, width: 70, height: 70)
        let t = label(title, size: 17, weight: .heavy)
        t.alignment = .left
        t.frame = NSRect(x: 96, y: h - 44, width: w - 110, height: 24)
        body.frame = NSRect(x: 96, y: 30, width: w - 110, height: h - 78)
        let s = label(strikeDots(strikes), size: 11, weight: .bold, color: .systemRed)
        s.alignment = .left
        s.frame = NSRect(x: 96, y: 8, width: 200, height: 16)
        [icon, t, body, s].forEach { v.addSubview($0) }
        win.contentView = v
        let click = NSClickGestureRecognizer(target: self, action: #selector(close))
        v.addGestureRecognizer(click)
        // slide in
        let final = win.frame
        win.setFrame(final.offsetBy(dx: w + 30, dy: 0), display: false)
        win.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { c in c.duration = 0.35; win.animator().setFrame(final, display: true) }
        let shake = Timer(timeInterval: 0.4, repeats: false) { _ in self.wiggle() }
        RunLoop.main.add(shake, forMode: .common)
        DispatchQueue.main.asyncAfter(deadline: .now() + (Double(arg("secs", "90")) ?? 90)) { self.close() }
    }
    func wiggle() {
        guard strikes > 0 else { return }
        let f = win.frame
        var steps: [CGFloat] = [-12, 12, -9, 9, -5, 5, 0]
        func next() {
            guard !steps.isEmpty else { return }
            let dx = steps.removeFirst()
            NSAnimationContext.runAnimationGroup({ c in c.duration = 0.04; win.animator().setFrame(f.offsetBy(dx: dx, dy: 0), display: true) },
                                                 completionHandler: next)
        }
        next()
    }
    @objc func close() { NSApp.terminate(nil) }
}

// MARK: alert (centered card + pulsing red screen edge)

class EdgeView: NSView {
    var color = NSColor.systemRed
    override func draw(_ r: NSRect) {
        let w: CGFloat = 26
        for i in 0..<Int(w) {
            color.withAlphaComponent(0.9 * pow(1 - CGFloat(i) / w, 2)).setStroke()
            let p = NSBezierPath(rect: bounds.insetBy(dx: CGFloat(i) + 0.5, dy: CGFloat(i) + 0.5))
            p.lineWidth = 1
            p.stroke()
        }
    }
}

class Alert: NSObject {
    var win: KeyWindow!
    var edges: [NSWindow] = []
    func show() {
        let accent: NSColor = strikes > 0 ? .systemRed : .systemOrange
        if strikes > 0 {
            for screen in NSScreen.screens {
                let e = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                e.level = .statusBar
                e.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
                e.isOpaque = false; e.backgroundColor = .clear; e.ignoresMouseEvents = true
                let v = EdgeView(frame: NSRect(origin: .zero, size: screen.frame.size)); v.color = accent
                e.contentView = v
                e.orderFrontRegardless()
                edges.append(e)
            }
            pulse(6)
        }
        let w: CGFloat = 520
        let body = label(msg, size: 15, color: NSColor(white: 0.92, alpha: 1))
        body.preferredMaxLayoutWidth = w - 60
        let bh = body.intrinsicContentSize.height
        let h = 250 + bh
        let sf = NSScreen.main!.frame
        win = KeyWindow(contentRect: NSRect(x: sf.midX - w / 2, y: sf.midY - h / 2 + 80, width: w, height: h),
                        styleMask: [.borderless], backing: .buffered, defer: false)
        win.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.isOpaque = false; win.backgroundColor = .clear; win.hasShadow = true
        let v = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor(calibratedWhite: 0.13, alpha: 0.98).cgColor
        v.layer?.cornerRadius = 22
        v.layer?.borderWidth = 3
        v.layer?.borderColor = accent.cgColor
        let icon = label(emoji, size: 72)
        icon.frame = NSRect(x: 0, y: h - 112, width: w, height: 92)
        let t = label(title, size: 22, weight: .heavy)
        t.frame = NSRect(x: 20, y: h - 150, width: w - 40, height: 30)
        body.frame = NSRect(x: 30, y: 92, width: w - 60, height: bh)
        let s = label(strikeDots(strikes), size: 12, weight: .bold, color: .systemRed)
        s.frame = NSRect(x: 0, y: 66, width: w, height: 16)
        let b = NSButton(title: strikes > 0 ? "On it" : "Let's go", target: self, action: #selector(close))
        b.bezelStyle = .rounded; b.keyEquivalent = "\r"; b.controlSize = .large
        b.frame = NSRect(x: w / 2 - 70, y: 18, width: 140, height: 36)
        [icon, t, body, s, b].forEach { v.addSubview($0) }
        win.contentView = v
        win.alphaValue = 0
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        NSAnimationContext.runAnimationGroup { c in c.duration = 0.2; win.animator().alphaValue = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + (Double(arg("secs", "600")) ?? 600)) { self.close() }
    }
    func pulse(_ n: Int) {
        guard n > 0 else { edges.forEach { $0.animator().alphaValue = 0.55 }; return }
        NSAnimationContext.runAnimationGroup({ c in c.duration = 0.35; edges.forEach { $0.animator().alphaValue = n % 2 == 0 ? 0.15 : 1 } },
                                             completionHandler: { self.pulse(n - 1) })
    }
    @objc func close() { NSApp.terminate(nil) }
}

// MARK: overlay / jail

class Overlay: NSObject, NSTextFieldDelegate {
    var wins: [KeyWindow] = []
    var field: NSTextField!
    var hint: NSTextField!
    var countdown: NSTextField!
    var remaining = 0
    var onDone: ((String) -> Void)?
    var visible: Bool { !wins.isEmpty }

    func show(wait: Int, ttl: String, body: String, prompt: String) {
        remaining = wait
        for (i, screen) in NSScreen.screens.enumerated() {
            let w = KeyWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            w.isOpaque = false
            w.backgroundColor = .clear
            let v = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
            v.wantsLayer = true
            v.layer?.backgroundColor = NSColor(calibratedRed: 0.10, green: 0.0, blue: 0.02, alpha: 0.95).cgColor
            let W = screen.frame.width, H = screen.frame.height, cw: CGFloat = min(900, W - 80), x = (W - cw) / 2
            let icon = label(emoji, size: 120)
            icon.frame = NSRect(x: x, y: H * 0.62, width: cw, height: 150)
            let t = label(ttl, size: 44, weight: .black)
            t.frame = NSRect(x: x, y: H * 0.62 - 70, width: cw, height: 60)
            let b = label(body, size: 22, weight: .medium, color: NSColor(white: 0.9, alpha: 1))
            b.preferredMaxLayoutWidth = cw
            let bh = b.intrinsicContentSize.height
            b.frame = NSRect(x: x, y: H * 0.62 - 90 - bh, width: cw, height: bh)
            let s = label(strikeDots(strikes), size: 15, weight: .bold, color: .systemRed)
            s.frame = NSRect(x: x, y: b.frame.minY - 40, width: cw, height: 22)
            [icon, t, b, s].forEach { v.addSubview($0) }
            if i == 0 {
                countdown = label("", size: 18, weight: .bold, color: .systemOrange)
                countdown.frame = NSRect(x: x, y: s.frame.minY - 50, width: cw, height: 26)
                field = NSTextField(frame: NSRect(x: x + 100, y: s.frame.minY - 60, width: cw - 200, height: 40))
                field.font = NSFont.systemFont(ofSize: 20)
                field.placeholderString = prompt
                field.isHidden = true
                field.delegate = self
                field.focusRingType = .none
                hint = label("Enter to commit. At least 3 words.", size: 13, color: NSColor(white: 0.6, alpha: 1))
                hint.frame = NSRect(x: x, y: field.frame.minY - 30, width: cw, height: 20)
                hint.isHidden = true
                [countdown, field, hint].forEach { v.addSubview($0) }
            }
            w.contentView = v
            w.alphaValue = 0
            w.makeKeyAndOrderFront(nil)
            w.animator().alphaValue = 1
            wins.append(w)
        }
        NSApp.activate(ignoringOtherApps: true)
        wins.first?.makeKey()
        tick()
    }

    func tick() {
        guard visible else { return }
        NSApp.activate(ignoringOtherApps: true)
        if remaining > 0 {
            countdown.stringValue = "You can close this in \(remaining)s. Sit with it."
            remaining -= 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.tick() }
        } else {
            countdown.isHidden = true
            field.isHidden = false
            hint.isHidden = false
            wins.first?.makeFirstResponder(field)
            // keep stealing focus back while open
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.refocus() }
        }
    }

    func refocus() {
        guard visible else { return }
        if NSApp.isActive == false { NSApp.activate(ignoringOtherApps: true); wins.first?.makeKey(); wins.first?.makeFirstResponder(field) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.refocus() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        guard sel == #selector(NSResponder.insertNewline(_:)) else { return false }
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        if text.split(separator: " ").count < 3 {
            hint.stringValue = "Real sentence. What exactly are you doing next?"
            hint.textColor = .systemRed
            play("Funk")
            return true
        }
        hide()
        onDone?(text)
        return true
    }

    func hide() {
        wins.forEach { $0.orderOut(nil) }
        wins = []
    }
}

func frontMatches(app: String, urlPattern: String) -> Bool {
    guard let front = NSWorkspace.shared.frontmostApplication, front.localizedName == app else { return false }
    if urlPattern.isEmpty { return true }
    // Browser: only the matching tab counts.
    let src = "tell application \"\(app)\" to get URL of active tab of front window"
    var err: NSDictionary?
    guard let url = NSAppleScript(source: src)?.executeAndReturnError(&err).stringValue else { return false }
    return urlPattern.split(separator: "|").contains { url.localizedCaseInsensitiveContains($0) }
}

func hideApp(_ app: String) {
    NSWorkspace.shared.runningApplications.filter { $0.localizedName == app }.forEach { $0.hide() }
}

func snap(_ v: NSView?, _ path: String) {
    guard let v = v, !path.isEmpty, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
    v.cacheDisplay(in: v.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}

// MARK: main

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
var keep: AnyObject?

switch mode {
case "overlay":
    play("Sosumi")
    let o = Overlay()
    o.onDone = { text in appendLog("commitments.log", text); NSApp.terminate(nil) }
    o.show(wait: Int(arg("wait", "30")) ?? 30, ttl: title, body: msg, prompt: "Next action, in one sentence…")
    keep = o
    DispatchQueue.main.asyncAfter(deadline: .now() + 900) { NSApp.terminate(nil) }  // safety: never stuck >15 min
case "jail":
    play("Basso")
    let jailed = arg("app"), urls = arg("url")
    let until = Double(arg("until", "0")) ?? 0
    let o = Overlay()
    var overridden = false
    o.onDone = { text in
        if text.lowercased().hasPrefix("override") {
            appendLog("overrides.log", "[\(jailed)] \(text)")
            overridden = true
            NSApp.terminate(nil)
        }
        appendLog("commitments.log", text)
        hideApp(jailed)
    }
    let warn = "\(msg)\n\n\(jailed) is jailed until \(DateFormatter.localizedString(from: Date(timeIntervalSince1970: until), dateStyle: .none, timeStyle: .short)). Open it and this comes back."
    o.show(wait: Int(arg("wait", "30")) ?? 30, ttl: title, body: warn, prompt: "Next action… (or \"override: reason\")")
    keep = o
    Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
        if overridden || Date().timeIntervalSince1970 >= until { NSApp.terminate(nil) }
        if !o.visible && frontMatches(app: jailed, urlPattern: urls) {
            play("Basso")
            o.show(wait: 10, ttl: "Jailed. Close it.", body: "\(jailed) is off-limits until the block ends. You chose this.",
                   prompt: "Next action… (or \"override: reason\")")
        }
    }
case "alert":
    play(arg("sound", strikes > 0 ? "Sosumi" : "Glass"))
    let a = Alert()
    a.show()
    keep = a
default:
    play(arg("sound", strikes > 0 ? "Sosumi" : "Glass"))
    let t = Toast()
    t.show()
    keep = t
}
if !arg("snap").isEmpty {  // testing: render to PNG and quit
    DispatchQueue.main.asyncAfter(deadline: .now() + Double(arg("snapafter", "1.0"))!) {
        if let t = keep as? Toast { snap(t.win.contentView, arg("snap")) }
        if let a = keep as? Alert { snap(a.win.contentView, arg("snap")) }
        if let o = keep as? Overlay { snap(o.wins.first?.contentView, arg("snap")) }
        NSApp.terminate(nil)
    }
}
app.run()
