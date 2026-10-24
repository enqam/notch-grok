// nudge: macOS pop-ups for notch-grok.
//
//   nudge toast   --title T --msg M [--strikes N] [--secs 90] [--sound Glass]
//   nudge alert   --title T --msg M [--strikes N] [--secs 600]   (centered; strikes>0 adds a pulsing red screen edge)
//   nudge overlay --title T --msg M [--strikes N] [--wait 30] [--image photo.jpg]
//   nudge jail    --title T --msg M --app "App Name" [--url host1|host2] --until <unix> [--wait 30]
//   any mode:     [--stats "Label=Value|Label=Value"] [--quiet] [--snap out.png --snapafter 1.0]
//
// toast:   floating card, top-right, every Space. Click or wait to dismiss.
// alert:   centered card, takes focus; Return or the button closes it.
// overlay: full-screen on every display. Locked for --wait seconds, then type your next action to close.
//          The commitment goes to ../state/commitments.log. The screen goes flat red; with --image it
//          becomes the mirror: the photo full-bleed, the message set over it like a title card.
// jail:    overlay first, then until --until: whenever --app is frontmost (and, for browsers, the
//          active tab matches --url), the overlay comes back and the app gets hidden.
//          Typing "override: <reason>" ends the jail; the reason goes to ../state/overrides.log.
// --stats: the numbers, in one strip: label over value. a/b values (3/8) and percentages get a progress bar.
// --quiet: for class. toast/alert/overlay become a small silent corner card that fades out (no sound,
//          no focus steal, no red edge, nothing logged); jail stays a jail, just silent.
// --emoji: accepted for compatibility and ignored. Emoji in the text are stripped; there are no icons.
// Severity (colour on the data only): toast = calm (blue), alert = warning (amber), strikes = red;
// overlay = the whole screen red; jail = black with red.
// Kill switch: touch ../state/nudge.off (overlay/jail degrade to toast), or `pkill -f nudge/nudge`.
// Build: ./build.sh
import AppKit
import ImageIO

let argv = CommandLine.arguments
func arg(_ k: String, _ d: String = "") -> String {
    if let i = argv.firstIndex(of: "--" + k), i + 1 < argv.count { return argv[i + 1] }
    return d
}
// A bare switch that also tolerates a value (callers may pass `--quiet True`).
func flag(_ k: String) -> Bool {
    guard let i = argv.firstIndex(of: "--" + k) else { return false }
    guard i + 1 < argv.count, !argv[i + 1].hasPrefix("--") else { return true }
    return !["0", "false", "no", "off"].contains(argv[i + 1].lowercased())
}

// No Apple emoji anywhere: drop emoji-presentation characters (and their joiners/selectors) from all text.
func clean(_ s: String) -> String {
    let sc = Array(s.unicodeScalars)
    var out = String.UnicodeScalarView()
    for (i, u) in sc.enumerated() {
        let p = u.properties
        if [0xFE0F, 0xFE0E, 0x200D, 0x20E3].contains(u.value) || (0xE0020...0xE007F).contains(u.value) { continue }
        if p.isEmojiPresentation || p.isEmojiModifier { continue }
        if p.isEmoji && u.value > 0x7F && i + 1 < sc.count && sc[i + 1].value == 0xFE0F { continue }
        out.append(u)
    }
    return String(out).components(separatedBy: "\n")
        .map { $0.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ") }
        .joined(separator: "\n")
}

var mode = argv.count > 1 ? argv[1] : "toast"
let title = clean(arg("title", "notch-grok"))
let msg = clean(arg("msg"))
let strikes = Int(arg("strikes", "0")) ?? 0
let quiet = flag("quiet")
let snapping = !arg("snap").isEmpty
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

func play(_ name: String) {
    guard !quiet && !snapping else { return }  // snaps are test renders: never make noise
    NSSound(named: NSSound.Name(name))?.play()
}

func clock(_ fmt: String, _ d: Date = Date()) -> String {
    let f = DateFormatter(); f.dateFormat = fmt; f.locale = Locale(identifier: "en_GB"); return f.string(from: d)
}


// MARK: design tokens
//
// House style (taste-skill rules): one face (SF Pro), sentence case, flat opaque surfaces, no gradients,
// glows, blur, icon chips or tracked caps. Colour goes on the data and on at most one control.
// The only gradient is the neutral scrim that keeps type legible over the mirror photo.

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
    rgb(CGFloat((v >> 16) & 255) / 255, CGFloat((v >> 8) & 255) / 255, CGFloat(v & 255) / 255, a)
}
enum Sev { case calm, warn, red }
let sev: Sev = strikes > 0 || mode == "overlay" || mode == "jail" ? .red : mode == "alert" ? .warn : .calm
let accent: NSColor = { switch sev {
    case .calm: return hex(0x7FA8FF)
    case .warn: return hex(0xF5A524)
    case .red: return hex(0xFF4D4F)
} }()
let positive = hex(0x3FC07A)
let surface = hex(0x161616), edge = hex(0x2C2C2C)
let ink = hex(0xFFFFFF), bodyInk = hex(0xE4E4E4), muted = hex(0xB4B4B4), faint = hex(0x949494)
let redField = hex(0xB0131A), blackField = hex(0x0B0B0B)
// --lead/--meta: a card about something else (the morning recap of last night) names itself instead of a strike.
let lead: String = !arg("lead").isEmpty ? arg("lead") : strikes > 3 ? "Strike \(strikes)" : strikes > 0 ? "Strike \(strikes) of 3" : ""

func font(_ size: CGFloat, _ w: NSFont.Weight, tab: Bool = false) -> NSFont {
    tab ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: w) : NSFont.systemFont(ofSize: size, weight: w)
}

func styled(_ s: String, _ size: CGFloat, _ w: NSFont.Weight = .regular, _ c: NSColor = ink, kern: CGFloat = 0,
            line: CGFloat = 1, align: NSTextAlignment = .left, tab: Bool = false) -> NSMutableAttributedString {
    let p = NSMutableParagraphStyle()
    p.lineHeightMultiple = line; p.alignment = align; p.lineBreakMode = .byWordWrapping
    return NSMutableAttributedString(string: s, attributes: [.font: font(size, w, tab: tab), .foregroundColor: c, .kern: kern, .paragraphStyle: p])
}

// "Strike 2 of 3 · 00:12": the lead in weight (and colour when it matters), the rest quiet.
func metaLine(_ leadText: String, _ rest: String, _ size: CGFloat, leadColor: NSColor, restColor: NSColor) -> NSMutableAttributedString {
    let a = styled(leadText, size, .semibold, leadColor)
    if !rest.isEmpty { a.append(styled("  ·  " + rest, size, .regular, restColor)) }
    return a
}

func measure(_ a: NSAttributedString, _ w: CGFloat) -> CGFloat {
    ceil(a.boundingRect(with: NSSize(width: w, height: 1e5), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
}

// MARK: --stats

// Label=Value. "3/8" → "3 of 8" + bar + "5 to go"; "75%" → bar; "@2026-10-26T08:30" (or @unix) → live countdown.
struct Stat { let label: String; let big: String; let small: String; let frac: Double?; let left: String?; let target: Date? }

func match(_ pattern: String, _ s: String) -> [String]? {
    guard let re = try? NSRegularExpression(pattern: pattern),
          let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
    return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
}

func num(_ s: String) -> Double? { Double(s.replacingOccurrences(of: ",", with: ".")) }
func numText(_ d: Double) -> String { d == d.rounded() ? String(Int(d)) : String(format: "%.1f", d) }

func parseTarget(_ s: String) -> Date? {
    if let u = Double(s) { return Date(timeIntervalSince1970: u) }
    for fmt in ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm"] {
        let f = DateFormatter(); f.dateFormat = fmt; f.locale = Locale(identifier: "en_US_POSIX")
        if let d = f.date(from: s) { return d }
    }
    return nil
}

// Countdown as (number, unit) pairs: 3d 8h 04m (12s).
func countdown(_ to: Date, seconds: Bool) -> [(String, String)] {
    let t = max(0, Int(to.timeIntervalSinceNow))
    let d = t / 86400, h = t % 86400 / 3600, m = t % 3600 / 60, s = t % 60
    var out: [(String, String)] = []
    if d > 0 { out.append((String(d), "d")) }
    if d > 0 || h > 0 { out.append((String(h), "h")) }
    out.append((out.isEmpty ? String(m) : String(format: "%02d", m), "m"))
    if seconds { out.append((String(format: "%02d", s), "s")) }
    return out
}

let stats: [Stat] = clean(arg("stats")).split(separator: "|").compactMap { part in
    let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
    guard kv.count == 2, !kv[1].isEmpty else { return nil }
    let (label, v) = (kv[0], kv[1])
    if v.hasPrefix("@"), let d = parseTarget(String(v.dropFirst())) {
        return Stat(label: label, big: "", small: "", frac: nil, left: nil, target: d)
    }
    if let m = match(#"^(\d+(?:[.,]\d+)?)\s*/\s*(\d+(?:[.,]\d+)?)\s*(.*)$"#, v), let a = num(m[1]), let b = num(m[2]), b > 0 {
        return Stat(label: label, big: m[1], small: " of " + m[2] + (m[3].isEmpty ? "" : " " + m[3]), frac: a / b,
                    left: a >= b ? "Done" : "\(numText(b - a)) to go", target: nil)
    }
    if let m = match(#"^(\d+(?:[.,]\d+)?)\s*%$"#, v), let a = num(m[1]) {
        return Stat(label: label, big: m[1], small: "%", frac: a / 100, left: a >= 100 ? "Done" : "\(numText(100 - a))% to go", target: nil)
    }
    if let m = match(#"^([-+]?\d+(?:[.,]\d+)?)\s+(\S.*)$"#, v) {
        return Stat(label: label, big: m[1], small: " " + m[2], frac: nil, left: nil, target: nil)
    }
    return Stat(label: label, big: v, small: "", frac: nil, left: nil, target: nil)
}

// MARK: views

class Flip: NSView { override var isFlipped: Bool { true } }

final class Text: Flip {
    var attr: NSAttributedString { didSet { needsDisplay = true } }
    init(_ a: NSAttributedString) { attr = a; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    func fit(_ w: CGFloat) -> CGFloat { measure(attr, w) }
    override func draw(_ r: NSRect) {
        attr.draw(with: bounds, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
    }
}

final class Fill: Flip {
    var color: NSColor; var radius: CGFloat
    init(_ c: NSColor, radius: CGFloat = 0) { color = c; self.radius = radius; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) { color.setFill(); NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill() }
}

// The card itself: one flat surface and a 1px edge so a dark card still reads on a dark desktop.
final class Panel: Flip {
    let radius: CGFloat
    init(radius: CGFloat) { self.radius = radius; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) {
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        surface.setFill(); p.fill()
        edge.setStroke(); p.lineWidth = 1; p.stroke()
    }
}

// The numbers: one strip, label over value, cells split by 1px dividers. No tiles, no icons.
// A fraction reads as "3 of 8", a bar, and what's left in words ("5 to go").
struct StripStyle {
    let label, value, gap, bar, rowTop: CGFloat
    let labelColor, unitColor, valueColor, divider, track, data: NSColor
    var seconds = false
}

final class Strip: Flip {
    let s: StripStyle
    var perRow = 1, rowH: CGFloat = 0, anyBar = false
    var timer: Timer?
    init(_ s: StripStyle) { self.s = s; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {  // live countdowns tick
        guard window != nil, timer == nil, stats.contains(where: { $0.target != nil }) else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.needsDisplay = true }
    }

    func cellW(_ n: Int, _ w: CGFloat) -> CGFloat { w / CGFloat(n) }
    func inner(_ n: Int, _ w: CGFloat) -> CGFloat { cellW(n, w) - (n > 2 ? 2 * s.gap : s.gap) }
    func labelAttr(_ st: Stat) -> NSMutableAttributedString { styled(st.label, s.label, .medium, s.labelColor, line: 1.1) }
    func captionH() -> CGFloat { ceil(styled("5 to go", s.label, .semibold).size().height) }
    func valueAttr(_ st: Stat, _ size: CGFloat) -> NSMutableAttributedString {
        let unit = max(11, size * 0.5)
        if let t = st.target {
            let a = NSMutableAttributedString()
            for (i, (n, u)) in countdown(t, seconds: s.seconds).enumerated() {
                a.append(styled((i > 0 ? " " : "") + n, size, .semibold, s.valueColor, kern: -size * 0.02, tab: true))
                a.append(styled(u, unit, .medium, s.unitColor, tab: true))
            }
            return a
        }
        let a = styled(st.big, size, .semibold, s.valueColor, kern: -size * 0.02, tab: true)
        if !st.small.isEmpty {
            let frac = st.frac != nil  // "of 8" stays readable: it's half the message
            a.append(styled(st.small, frac ? max(12, size * 0.58) : unit, frac ? .semibold : .regular,
                            frac ? s.valueColor.withAlphaComponent(0.72) : s.unitColor, tab: true))
        }
        return a
    }
    func fittedValue(_ st: Stat, _ w: CGFloat) -> NSMutableAttributedString {
        var size = s.value, a = valueAttr(st, size)
        while a.size().width > w && size > 10 { size -= 1; a = valueAttr(st, size) }
        return a
    }

    func fit(_ w: CGFloat) -> CGFloat {
        guard !stats.isEmpty else { return 0 }
        var n = min(stats.count, 4)
        let word = stats.flatMap { $0.label.split(separator: " ") }.map { styled(String($0), s.label, .medium).size().width }.max() ?? 0
        let widest = stats.map { valueAttr($0, s.value * 0.8).size().width }.max() ?? 0
        while n > 1 && inner(n, w) < max(word, widest) + 2 { n -= 1 }
        let rows = Int(ceil(Double(stats.count) / Double(n)))
        perRow = Int(ceil(Double(stats.count) / Double(rows)))  // balance: 4 → 2+2, not 3+1
        let iw = inner(perRow, w)
        let two = measure(styled("A\nA", s.label, .medium, line: 1.1), 100)
        let lh = stats.map { min(measure(labelAttr($0), iw), two) }.max() ?? 0
        anyBar = stats.contains { $0.frac != nil }
        rowH = s.rowTop + lh + s.label * 0.45 + ceil(valueAttr(stats[0], s.value).size().height) + (anyBar ? 10 + s.bar + 6 + captionH() : 0)
            + (rows > 1 ? s.rowTop * 0.6 : 0)
        return CGFloat(rows) * rowH
    }

    override func draw(_ dirty: NSRect) {
        let rows = Int(ceil(Double(stats.count) / Double(perRow)))
        let two = measure(styled("A\nA", s.label, .medium, line: 1.1), 100)
        let vf = font(s.value, .semibold, tab: true)
        let below = (anyBar ? 10 + s.bar + 6 + captionH() : 0) + (rows > 1 ? s.rowTop * 0.6 : 0)
        for r in 0..<rows {
            let y0 = CGFloat(r) * rowH
            s.divider.setFill(); NSRect(x: 0, y: y0, width: bounds.width, height: 1).fill()
            let inRow = min(perRow, stats.count - r * perRow)
            let cw = bounds.width / CGFloat(inRow)
            for c in 0..<inRow {
                let st = stats[r * perRow + c]
                let x = CGFloat(c) * cw + (c == 0 ? 0 : s.gap)
                let iw = (CGFloat(c) + 1) * cw - (c == inRow - 1 ? 0 : s.gap) - x  // clear of the dividers on both sides
                if c > 0 { s.divider.setFill(); NSRect(x: CGFloat(c) * cw, y: y0 + s.rowTop, width: 1, height: rowH - s.rowTop).fill() }
                labelAttr(st).draw(with: NSRect(x: x, y: y0 + s.rowTop, width: iw, height: two),
                                   options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
                // values share one baseline across the row, whatever size they were fitted to
                let base = y0 + rowH - below + vf.descender
                let v = fittedValue(st, iw)
                let f = v.attribute(.font, at: 0, effectiveRange: nil) as! NSFont
                v.draw(at: NSPoint(x: x, y: base - f.ascender))
                if let fr = st.frac {
                    let done = fr >= 1
                    let col = done && s.data != ink ? positive : s.data
                    let track = NSRect(x: x, y: y0 + rowH - below + 10, width: iw, height: s.bar)
                    s.track.setFill(); NSBezierPath(roundedRect: track, xRadius: s.bar / 2, yRadius: s.bar / 2).fill()
                    var bar = track; bar.size.width = max(s.bar, track.width * CGFloat(min(1, max(0, fr))))
                    col.setFill(); NSBezierPath(roundedRect: bar, xRadius: s.bar / 2, yRadius: s.bar / 2).fill()
                    styled(st.left ?? "", s.label, .semibold, col).draw(at: NSPoint(x: x, y: track.maxY + 6))
                }
            }
        }
    }
}

final class Pill: NSButton {
    var fill = NSColor.white, label = NSColor.black
    override var isFlipped: Bool { true }
    override func draw(_ r: NSRect) {
        (isHighlighted ? fill.blended(withFraction: 0.15, of: .black)! : fill).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let t = styled(title, 15, .semibold, label, align: .center)
        let th = measure(t, bounds.width)
        t.draw(with: NSRect(x: 0, y: (bounds.height - th) / 2, width: bounds.width, height: th), options: [.usesLineFragmentOrigin])
    }
}

class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: toast / alert / quiet card

// Strike alerts: a solid red frame round every screen, pulsing. Flat, no glow.
enum Kind { case toast, alert, quiet }

class Card: NSObject {
    let kind: Kind
    var win: NSWindow!
    var edges: [NSWindow] = []
    var closing = false
    init(_ k: Kind) { kind = k }

    func show() {
        let q = kind == .quiet, al = kind == .alert
        let w: CGFloat = q ? 300 : al ? 520 : 380
        let pad: CGFloat = q ? 16 : al ? 28 : 20
        let radius: CGFloat = q ? 14 : al ? 20 : 16
        let tSize: CGFloat = q ? 15 : al ? 26 : 19
        let bSize: CGFloat = q ? 13 : al ? 15 : 14
        let iw = w - 2 * pad
        let data = q ? hex(0xD0D0D0) : accent  // quiet: lower volume, no colour

        let card = Panel(radius: radius)
        var y = pad

        let meta = Text(metaLine(lead, arg("meta").isEmpty ? clock("HH:mm") : arg("meta"), q ? 12 : 13, leadColor: strikes > 0 && !q ? accent : muted, restColor: faint))
        let mh = meta.fit(iw); meta.frame = NSRect(x: pad, y: y, width: iw, height: mh); card.addSubview(meta)
        y += mh + (q ? 6 : al ? 12 : 8)

        let t = Text(styled(title, tSize, .semibold, ink, kern: -tSize * (al ? 0.022 : 0.012), line: 1.04))
        let th = t.fit(iw); t.frame = NSRect(x: pad, y: y, width: iw, height: th); card.addSubview(t)
        y += th

        if !msg.isEmpty {
            y += q ? 4 : al ? 10 : 6
            let ba = styled(msg, bSize, .regular, q ? muted : bodyInk, line: 1.22)
            var bh = measure(ba, iw)
            if q { bh = min(bh, measure(styled("A\nA\nA", bSize, .regular, muted, line: 1.22), iw)) }  // quiet: 3 lines max
            let b = Text(ba); b.frame = NSRect(x: pad, y: y, width: iw, height: bh); card.addSubview(b)
            y += bh
        }

        if !stats.isEmpty {
            y += q ? 12 : al ? 22 : 16
            let st = Strip(StripStyle(label: q ? 11 : 12, value: q ? 18 : al ? 28 : 22, gap: q ? 10 : 14, bar: q ? 4 : 5, rowTop: q ? 10 : 14,
                                      labelColor: faint, unitColor: faint, valueColor: ink, divider: edge, track: hex(0x2C2C2C), data: data))
            let h = st.fit(iw); st.frame = NSRect(x: pad, y: y, width: iw, height: h); card.addSubview(st)
            y += h
        }

        if al {
            y += 24
            let b = Pill(title: strikes > 0 ? "On it" : "Let's go", target: self, action: #selector(close))
            b.isBordered = false; b.keyEquivalent = "\r"
            b.fill = strikes > 0 ? accent : ink
            b.label = strikes > 0 ? .white : .black
            let bw = max(128, ceil(styled(b.title, 15, .semibold).size().width) + 56)
            b.frame = NSRect(x: w - pad - bw, y: y, width: bw, height: 40); card.addSubview(b)
            y += 40
        }
        y += pad
        let h = y
        card.frame = NSRect(x: 0, y: 0, width: w, height: h)
        if !arg("by").isEmpty {  // who wrote the words (--by), lowkey in the bottom-left corner
            let by = Text(styled(arg("by"), 9.5, .regular, faint))
            let bh = by.fit(iw / 2); by.frame = NSRect(x: pad, y: h - pad / 2 - bh / 2, width: iw / 2, height: bh); card.addSubview(by)
        }

        let sf = NSScreen.main!
        let frame = al ? NSRect(x: sf.frame.midX - w / 2, y: sf.frame.midY - h / 2 + 70, width: w, height: h)
                       : NSRect(x: sf.visibleFrame.maxX - w - 12, y: sf.visibleFrame.maxY - h - 12, width: w, height: h)
        if al {
            if strikes > 0 { showEdges() }
            win = KeyWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            win.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        } else {
            win = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            win.level = .statusBar
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            card.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(close)))
        }
        win.isOpaque = false; win.backgroundColor = .clear; win.hasShadow = true  // it floats, so it casts one
        win.appearance = NSAppearance(named: .darkAqua)
        win.contentView = card

        // entrance: toast slides in from the right, alert rises a little, quiet just fades
        win.alphaValue = 0
        win.setFrame(kind == .toast ? frame.offsetBy(dx: 28, dy: 0) : al ? frame.offsetBy(dx: 0, dy: -10) : frame, display: false)
        if al { win.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) } else { win.orderFrontRegardless() }
        NSAnimationContext.runAnimationGroup { c in
            c.duration = q ? 0.4 : 0.28
            c.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            win.animator().alphaValue = q ? 0.96 : 1
            win.animator().setFrame(frame, display: true)
        }
        if kind == .toast && strikes > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.wiggle() } }
        let secs = Double(arg("secs", q ? "12" : al ? "600" : "90")) ?? 90
        DispatchQueue.main.asyncAfter(deadline: .now() + secs) { self.close() }
    }

    // Four 7-pt strips per screen, not one transparent full-screen window: a see-through window covering the whole
    // display made WindowServer re-blend every frame (~100% CPU, ~40 fps; seen 24 Oct).
    func showEdges() {
        let t: CGFloat = 7
        for screen in NSScreen.screens {
            let f = screen.frame
            for r in [NSRect(x: f.minX, y: f.minY, width: f.width, height: t), NSRect(x: f.minX, y: f.maxY - t, width: f.width, height: t),
                      NSRect(x: f.minX, y: f.minY, width: t, height: f.height), NSRect(x: f.maxX - t, y: f.minY, width: t, height: f.height)] {
                let e = NSWindow(contentRect: r, styleMask: [.borderless], backing: .buffered, defer: false)
                e.level = .statusBar
                e.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
                e.isOpaque = true; e.backgroundColor = accent; e.ignoresMouseEvents = true; e.hasShadow = false
                e.alphaValue = 0
                e.orderFrontRegardless()
                edges.append(e)
            }
        }
        pulse(6)
    }

    func pulse(_ n: Int) {
        guard n > 0 else { NSAnimationContext.runAnimationGroup { c in c.duration = 0.5; edges.forEach { $0.animator().alphaValue = 0.6 } }; return }
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.32; c.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            edges.forEach { $0.animator().alphaValue = n % 2 == 0 ? 0.15 : 1 }
        }, completionHandler: { self.pulse(n - 1) })
    }

    func wiggle() {
        let f = win.frame
        var steps: [CGFloat] = [-10, 10, -7, 7, -3, 3, 0]
        func next() {
            guard !steps.isEmpty else { return }
            let dx = steps.removeFirst()
            NSAnimationContext.runAnimationGroup({ c in c.duration = 0.045; win.animator().setFrame(f.offsetBy(dx: dx, dy: 0), display: true) },
                                                 completionHandler: next)
        }
        next()
    }

    @objc func close() {
        guard !closing else { return }
        closing = true
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = kind == .quiet ? 0.8 : 0.2
            win.animator().alphaValue = 0
            edges.forEach { $0.animator().alphaValue = 0 }
        }, completionHandler: { NSApp.terminate(nil) })
    }
}

// MARK: overlay / jail

// --image: the mirror. Decoded once at screen resolution (the source photos are up to 28 MB).
func loadImage(_ path: String) -> CGImage? {
    guard !path.isEmpty, let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
    let px = (NSScreen.screens.map { max($0.frame.width, $0.frame.height) * $0.backingScaleFactor }.max() ?? 3000) * 1.12
    let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                              kCGImageSourceThumbnailMaxPixelSize: px, kCGImageSourceShouldCacheImmediately: true]
    return CGImageSourceCreateThumbnailAtIndex(src, 0, o as CFDictionary)
}

// A meme (anything under memes/, or a .json sequence there) is set beside the words, never under them:
//   {"frames": ["close.jpg", "wide.jpg"], "hold": 1.8, "focus": [0.2, 0.8, 3.0]}
// shows frame 1, then cuts to frame 2 and pulls back from focus (x, y from the top-left, zoom) to the whole picture.
struct Meme { let frames: [CGImage]; let hold: Double; let focus: (CGFloat, CGFloat, CGFloat)?; var align: [CGFloat] = [] }
let meme: Meme? = {
    let path = arg("image")
    if path.lowercased().hasSuffix(".json") {
        guard let d = FileManager.default.contents(atPath: path),
              let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let names = j["frames"] as? [String] else { return nil }
        let dir = URL(fileURLWithPath: path).deletingLastPathComponent()
        let frames = names.compactMap { loadImage(dir.appendingPathComponent($0).path) }
        guard !frames.isEmpty else { return nil }
        let f = (j["focus"] as? [Double]).flatMap { $0.count == 3 ? (CGFloat($0[0]), CGFloat($0[1]), CGFloat($0[2])) : nil }
        return Meme(frames: frames, hold: j["hold"] as? Double ?? 1.8, focus: f,
                    align: (j["align"] as? [Double] ?? []).map { CGFloat($0) })  // per frame: 0 keeps the left, 1 the right
    }
    guard path.contains("/memes/"), let img = loadImage(path) else { return nil }
    return Meme(frames: [img], hold: 0, focus: nil)
}()
let mirror: CGImage? = meme == nil ? loadImage(arg("image")) : nil
// A meme drawn for the screen (close to its shape, dark space left for the words) goes full-bleed like a photo.
let memeFull: Bool = {
    guard let mm = meme, let sc = NSScreen.main?.frame else { return false }
    let sr = sc.width / sc.height
    return mm.frames.allSatisfy { let r = CGFloat($0.width) / CGFloat($0.height); return max(r / sr, sr / r) < 1.12 }
}()

// "beach-house-01.jpg" → "Beach House"
let mirrorCaption: String = {
    var n = URL(fileURLWithPath: arg("image")).deletingPathExtension().lastPathComponent
    if let r = n.range(of: #"-\d{1,2}$"#, options: .regularExpression) { n.removeSubrange(r) }
    return n.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
}()

final class ImageFill: NSView {
    var img: CGImage { didSet { needsDisplay = true } }
    var fit = false
    var alignX: CGFloat = 0.5  // where a crop keeps the picture: 1 = its right edge (memes: the wall is on the right)
    init(_ i: CGImage) { img = i; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let iw = CGFloat(img.width), ih = CGFloat(img.height)
        let s = fit ? min(bounds.width / iw, bounds.height / ih) : max(bounds.width / iw, bounds.height / ih)
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: (bounds.width - iw * s) * alignX, y: (bounds.height - ih * s) / 2, width: iw * s, height: ih * s))
    }
}

// Neutral scrim under the type on the photo (the one gradient the house rules allow): heavy at the
// bottom where the words sit, light at the top for the meta line, the middle of the photo left alone.
final class Scrim: NSView {
    override func draw(_ r: NSRect) {
        let b = bounds
        NSGradient(colors: [NSColor(white: 0, alpha: 0.9), NSColor(white: 0, alpha: 0.72), NSColor(white: 0, alpha: 0.25),
                            NSColor(white: 0, alpha: 0), NSColor(white: 0, alpha: 0.35)],
                   atLocations: [0, 0.32, 0.6, 0.82, 1], colorSpace: .sRGB)!.draw(in: b, angle: 90)
        NSGradient(colors: [NSColor(white: 0, alpha: 0.62), NSColor(white: 0, alpha: 0.4), NSColor(white: 0, alpha: 0)],
                   atLocations: [0, 0.5, 1], colorSpace: .sRGB)!
            .draw(in: NSRect(x: 0, y: 0, width: b.width * 0.75, height: b.height), angle: 0)
    }
}

// Colours for one full-screen surface: the red field, the black jail, or the photo.
struct Look { let ground: NSColor?; let body, faint, divider, track, data: NSColor }
let lookRed = Look(ground: redField, body: NSColor(white: 1, alpha: 0.9), faint: NSColor(white: 1, alpha: 0.72),
                   divider: NSColor(white: 1, alpha: 0.3), track: NSColor(white: 1, alpha: 0.28), data: ink)
let lookJail = Look(ground: blackField, body: bodyInk, faint: faint, divider: edge, track: hex(0x2C2C2C), data: accent)
let lookMeme = Look(ground: blackField, body: bodyInk, faint: faint, divider: edge, track: hex(0x2C2C2C), data: accent)
let lookPhoto = Look(ground: nil, body: NSColor(white: 1, alpha: 0.9), faint: NSColor(white: 1, alpha: 0.75),
                     divider: NSColor(white: 1, alpha: 0.32), track: NSColor(white: 1, alpha: 0.3), data: ink)

class Overlay: NSObject, NSTextFieldDelegate {
    var wins: [KeyWindow] = []
    var field: NSTextField!
    var hint: Text!
    var countdown: Text!
    var lockNote: Text!
    var underline: Fill!
    var barTrack: Fill!
    var bar: Fill!
    var remaining = 0
    var meta = lead
    var look = lookRed
    var onDone: ((String) -> Void)?
    var visible: Bool { !wins.isEmpty }

    func show(wait: Int, ttl: String, body: String, prompt: String) {
        remaining = wait
        let photo = mirror != nil || memeFull
        let L = photo ? lookPhoto : meme != nil ? lookMeme : look
        for (i, screen) in NSScreen.screens.enumerated() {
            let W = screen.frame.width, H = screen.frame.height
            let w = KeyWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            w.isOpaque = false
            w.backgroundColor = .clear
            w.appearance = NSAppearance(named: .darkAqua)
            let root = Flip(frame: NSRect(origin: .zero, size: screen.frame.size))
            root.wantsLayer = true
            root.layer?.backgroundColor = (L.ground ?? .black).cgColor
            root.layer?.masksToBounds = true
            let m = round(max(56, W * 0.065))

            if let img = mirror {
                let iv = ImageFill(img); iv.frame = root.bounds; iv.wantsLayer = true
                iv.layerContentsRedrawPolicy = .onSetNeedsDisplay; iv.layerContentsPlacement = .scaleProportionallyToFill
                root.addSubview(iv)
                root.addSubview(Scrim(frame: root.bounds))
                let cap = Text(styled(mirrorCaption, 15, .regular, L.faint, align: .right))
                let ch = cap.fit(W); cap.frame = NSRect(x: m, y: H - m * 0.75 - ch, width: W - 2 * m, height: ch); root.addSubview(cap)
                if !snapping {  // slow push-in
                    let end = root.bounds.insetBy(dx: -W * 0.05, dy: -H * 0.05)
                    DispatchQueue.main.async {
                        NSAnimationContext.runAnimationGroup { c in c.duration = 60; c.timingFunction = CAMediaTimingFunction(name: .easeOut); iv.animator().frame = end }
                    }
                }
            }

            // meme: the picture owns the right side, full height; the words get the left column
            var memeW: CGFloat = 0
            if let mm = meme {
                memeW = memeFull ? 0 : round(W * 0.56)
                let area = memeFull ? root.bounds : NSRect(x: W - memeW, y: 0, width: memeW, height: H)
                let box = Flip(frame: area); box.wantsLayer = true; box.layer?.masksToBounds = true
                let first = mm.frames[0]
                let iv = ImageFill(first); iv.frame = box.bounds; iv.wantsLayer = true; iv.alignX = mm.align.first ?? 1
                iv.layerContentsRedrawPolicy = .onSetNeedsDisplay; iv.layerContentsPlacement = .scaleProportionallyToFill
                // fill the column unless that would crop more than ~20% of the picture
                let ar = CGFloat(first.width) / CGFloat(first.height), br = area.width / area.height
                iv.fit = max(ar / br, br / ar) > 1.25
                box.addSubview(iv); root.addSubview(box)
                if memeFull { root.addSubview(Scrim(frame: root.bounds)) }
                if mm.frames.count > 1 && !snapping || mm.frames.count > 1 && Double(arg("snapafter", "1")) ?? 1 > mm.hold {
                    DispatchQueue.main.asyncAfter(deadline: .now() + mm.hold) {
                        iv.img = mm.frames[1]
                        iv.alignX = mm.align.count > 1 ? mm.align[1] : 1
                        let r2 = CGFloat(mm.frames[1].width) / CGFloat(mm.frames[1].height)
                        iv.fit = max(r2 / br, br / r2) > 1.25
                        guard let (fx, fy, z) = mm.focus else { return }
                        let b = box.bounds
                        iv.frame = NSRect(x: b.width / 2 - fx * b.width * z, y: b.height / 2 - fy * b.height * z, width: b.width * z, height: b.height * z)
                        if snapping { iv.frame = b; return }
                        NSAnimationContext.runAnimationGroup { c in
                            c.duration = 1.3; c.timingFunction = CAMediaTimingFunction(controlPoints: 0.6, 0, 0.2, 1)
                            iv.animator().frame = b
                        }
                    }
                }
            }

            // meta, top-left: "Strike 2 of 3 · Thu 22 Oct, 00:12"
            let mt = Text(metaLine(meta, clock("EEE d MMM, HH:mm"), 17, leadColor: L.data == accent ? accent : ink, restColor: L.faint))
            let mth = mt.fit(W); mt.frame = NSRect(x: m, y: m * 0.75, width: W - memeW - 2 * m, height: mth); root.addSubview(mt)
            if !arg("by").isEmpty {  // who wrote the words (--by), lowkey in the bottom-left corner
                let by = Text(styled(arg("by"), 11, .regular, L.faint))
                let bh = by.fit(W / 3); by.frame = NSRect(x: m, y: H - m * 0.5 - bh, width: W / 3, height: bh); root.addSubview(by)
            }

            // red/black field: the type owns the whole width; photo: the left part, the picture keeps the rest
            let cw: CGFloat = memeFull ? W * 0.42 : photo ? min(1040, W * 0.62) : meme != nil ? W - memeW - 1.6 * m : W - 2 * m
            let titleSize = photo ? min(104, max(48, round(W * 0.05))) : meme != nil ? min(96, max(44, round(W * 0.042)))
                                  : min(176, max(64, round(W * 0.084)))
            var items: [(NSView, CGFloat, CGFloat, CGFloat)] = []  // view, gap before, height, width

            let tA = styled(ttl, titleSize, .bold, ink, kern: -titleSize * 0.035, line: 0.96)
            let tw = cw
            items.append((Text(tA), 0, measure(tA, tw) + 4, tw))

            if !body.isEmpty {
                let bs = min(26, max(19, round(W * 0.0145)))
                let bA = styled(body, bs, .regular, L.body, line: 1.28)
                let bw = min(cw, 820)
                items.append((Text(bA), 24, measure(bA, bw), bw))
            }

            if !stats.isEmpty {
                var ss = StripStyle(label: 17, value: photo ? 52 : 60, gap: 24, bar: 8, rowTop: 18,
                                    labelColor: L.faint, unitColor: L.faint, valueColor: ink, divider: L.divider, track: L.track, data: L.data)
                ss.seconds = meme == nil
                let st = Strip(ss)
                let sw = photo ? min(cw, 1040) : cw
                items.append((st, 48, st.fit(sw), sw))
            }

            let aw = min(cw, 760), ah: CGFloat = 92
            let act = Flip()
            items.append((act, 44, ah, aw))

            let total = items.reduce(0) { $0 + $1.1 + $1.2 }
            var y = photo ? max(m * 1.6, H - m * 1.4 - total) : max(m * 1.6, round((H - total) / 2))
            for (v, gap, h, width) in items {
                y += gap
                v.frame = NSRect(x: m, y: y, width: width, height: h)
                root.addSubview(v)
                y += h
            }

            if i == 0 {
                // locked phase: "Sit with it." + seconds + a draining bar
                lockNote = Text(styled("Sit with it.", 19, .medium, L.body))
                lockNote.frame = NSRect(x: 0, y: 0, width: aw / 2, height: 26)
                countdown = Text(styled("", 19, .semibold, ink, align: .right, tab: true))
                countdown.frame = NSRect(x: aw / 2, y: 0, width: aw / 2, height: 26)
                barTrack = Fill(L.track, radius: 2); barTrack.frame = NSRect(x: 0, y: 40, width: aw, height: 4)
                bar = Fill(L.data, radius: 2); bar.frame = barTrack.frame; bar.wantsLayer = true
                // open phase: the commitment line
                field = NSTextField(frame: NSRect(x: -2, y: 0, width: aw + 4, height: 44))
                field.font = font(30, .medium)
                field.textColor = ink
                field.isBordered = false; field.isBezeled = false; field.drawsBackground = false
                field.focusRingType = .none
                field.placeholderAttributedString = styled(prompt, 30, .medium, NSColor(white: 1, alpha: 0.45))
                field.delegate = self
                underline = Fill(L.data, radius: 1); underline.frame = NSRect(x: 0, y: 50, width: aw, height: 2)
                hint = Text(styled("Return to commit. At least three words.", 15, .regular, L.faint))
                hint.frame = NSRect(x: 0, y: 64, width: aw, height: 22)
                [field, underline, hint].forEach { $0.isHidden = true }
                [lockNote, countdown, barTrack, bar, field, underline, hint].forEach { act.addSubview($0) }
                if wait > 0 {
                    var end = bar.frame; end.size.width = 0
                    DispatchQueue.main.async {
                        NSAnimationContext.runAnimationGroup { c in c.duration = Double(wait); c.timingFunction = CAMediaTimingFunction(name: .linear); self.bar.animator().frame = end }
                    }
                }
            }
            w.contentView = root
            w.alphaValue = 0
            w.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { c in c.duration = 0.4; w.animator().alphaValue = 1 }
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
            countdown.attr = styled("\(remaining)s", 19, .semibold, ink, align: .right, tab: true)
            remaining -= 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.tick() }
        } else {
            [lockNote, countdown, barTrack, bar].forEach { $0?.isHidden = true }
            [field, underline, hint].forEach { $0?.isHidden = false }
            wins.first?.makeFirstResponder(field)
            (field.currentEditor() as? NSTextView)?.insertionPointColor = ink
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
            hint.attr = styled("Real sentence. What exactly are you doing next?", 15, .semibold, ink)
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

switch quiet && mode != "jail" ? "quiet" : mode {
case "quiet":
    let c = Card(.quiet)
    c.show()
    keep = c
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
    let untilText = clock("HH:mm", Date(timeIntervalSince1970: until))
    let o = Overlay()
    o.meta = "\(jailed) locked until \(untilText)"
    o.look = lookJail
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
    let warn = "\(msg)\n\n\(jailed) is jailed until \(untilText). Open it and this comes back."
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
    let a = Card(.alert)
    a.show()
    keep = a
default:
    play(arg("sound", strikes > 0 ? "Sosumi" : "Glass"))
    let t = Card(.toast)
    t.show()
    keep = t
}
if snapping {  // testing: render to PNG and quit
    DispatchQueue.main.asyncAfter(deadline: .now() + (Double(arg("snapafter", "1.0")) ?? 1.0)) {
        if let c = keep as? Card { snap(c.win.contentView, arg("snap")) }
        if let o = keep as? Overlay { snap(o.wins.first?.contentView, arg("snap")) }
        NSApp.terminate(nil)
    }
}
app.run()
