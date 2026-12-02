// nudge: the notch-grok pop-ups. "Notch line" design, 2 Dec 2026.
//
// A black shape drops out of the notch, shows one line of time and one sentence, and goes back in.
// Three sizes of one shape:
//
//   nudge toast    capsule under the notch. Never takes focus; a click or --secs closes it. Silent unless --sound.
//                  --title T [--trail "until 17:00"] [--glyph ring:0.5 | dots:3/3 | cells:wwieeeeeee]
//                  [--msg "second line"] [--secs 20] [--sound Glass]
//   nudge alert    island under the notch. Return, Esc, Space or a click closes it (keys ignored for 0.6 s).
//                  [--hero "1h 44m" | "@2026-12-02T23:55"] [--note "past 22:30"]
//                  [--line START/END[!hot]] [--seg "S/E[=label][!hot|!past|!dead]|…"] [--waste "S/E[=label]|…"]
//                  [--mark "T[=label]|…"] [--ticks "T[=label]|…"]
//                  seg !past = the part before now is done work (white 75%); !dead = it died (hollow outline);
//                  --waste = hot bars over the track and the blocks (minutes wasted), hot labels on a row of their own.
//                  [--cells wwieeeeeee] --title FACT [--move M | --action M | --msg M] [--secs 600]
//   nudge overlay  the Field, full screen, every display. Locked for --wait seconds (the input's underline fills),
//                  then a commitment of three words or more closes it (→ ../state/commitments.log).
//                  --title H1 [--msg BODY] [--lead "Blocked"] [--line S/E[!hot]] [--image photo.jpg] [--by name]
//   nudge jail     Field, then until --until: whenever --app is frontmost (browsers: the tab matches --url) the
//                  Field comes back and the app is hidden. "override: <reason>" ends it (→ ../state/overrides.log).
//                  --app "App" [--url host1|host2] --until <unix> [--wait 30]
//   any mode:      [--quiet] (capsule at 85%, no sound, fades; jail stays a jail, silent) [--strikes N] (sound only)
//                  [--snap out.png --snapafter 1.0] (render to PNG off-screen and quit)
//   parsed, not drawn (legacy): --rows --stats --action-label --cta --tone --emoji; --meta → capsule trail if ≤18 chars.
//
// Times: local ISO (2026-12-01T22:30), unix seconds, or "now". NOW="YYYY-MM-DD HH:MM" fakes the clock (test renders).
// Kill switch: touch ../state/nudge.off (overlay/jail degrade to a capsule). Callers stop windows by PID.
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

// MARK: clock

func parseTarget(_ raw: String) -> Date? {
    let s = raw.trimmingCharacters(in: .whitespaces)
    if s.lowercased() == "now" { return now() }
    if let u = Double(s) { return Date(timeIntervalSince1970: u) }
    for fmt in ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd HH:mm:ss"] {
        let f = DateFormatter(); f.dateFormat = fmt; f.locale = Locale(identifier: "en_US_POSIX")
        if let d = f.date(from: s) { return d }
    }
    return nil
}
let clockOffset: TimeInterval = {
    guard let s = ProcessInfo.processInfo.environment["NOW"], s.lowercased() != "now", let d = parseTarget(s) else { return 0 }
    return d.timeIntervalSinceNow
}()
func now() -> Date { Date().addingTimeInterval(clockOffset) }
func clock(_ fmt: String, _ d: Date = now()) -> String {
    let f = DateFormatter(); f.dateFormat = fmt; f.locale = Locale(identifier: "en_GB"); return f.string(from: d)
}
// 100 → "1h 40m", 120 → "2h", 40 → "40m"
func dur(_ secs: TimeInterval) -> String {
    let m = max(0, Int(secs / 60))
    if m < 60 { return "\(m)m" }
    return m % 60 == 0 ? "\(m / 60)h" : String(format: "%dh %02dm", m / 60, m % 60)
}
// Countdown as (number, unit) pairs: 3d 8h 04m.
func countdown(_ to: Date) -> [(String, String)] {
    let t = max(0, Int(ceil(to.timeIntervalSince(now()) / 60))) * 60  // whole minutes, rounded up: 16:00:30 → 23:55 is 7h 55m
    let d = t / 86400, h = t % 86400 / 3600, m = t % 3600 / 60
    var out: [(String, String)] = []
    if d > 0 { out.append((String(d), "d")) }
    if d > 0 || h > 0 { out.append((String(h), "h")) }
    out.append((out.isEmpty ? String(m) : String(format: "%02d", m), "m"))
    return out
}

// MARK: arguments

var mode = argv.count > 1 ? argv[1] : "toast"
let title = clean(arg("title", "notch-grok"))
let msg = clean(arg("msg"))
let strikes = Int(arg("strikes", "0")) ?? 0
let quiet = flag("quiet")
let snapping = !arg("snap").isEmpty
let animate = !snapping && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
let stateDir = URL(fileURLWithPath: argv[0]).resolvingSymlinksInPath()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("state")
if mode != "toast" && FileManager.default.fileExists(atPath: stateDir.appendingPathComponent("nudge.off").path) {
    mode = "toast"
}

struct Span { let s: Date; let e: Date; let hot: Bool; var label: String = ""; var past = false; var dead = false }
struct Mark { let t: Date; let label: String }

func parseRange(_ raw: String) -> Span? {
    var s = raw.trimmingCharacters(in: .whitespaces), hot = false, past = false, dead = false, lbl = ""
    while true {  // suffixes, any order, after the label: "S/E=Draft!dead"
        let l = s.lowercased()
        if l.hasSuffix("!hot") { hot = true; s = String(s.dropLast(4)) }
        else if l.hasSuffix("!past") { past = true; s = String(s.dropLast(5)) }
        else if l.hasSuffix("!dead") { dead = true; s = String(s.dropLast(5)) }
        else { break }
        s = s.trimmingCharacters(in: .whitespaces)
    }
    if let eq = s.firstIndex(of: "=") {
        lbl = clean(String(s[s.index(after: eq)...]))
        s = String(s[..<eq])
    }
    let p = s.split(separator: "/", maxSplits: 1).map { String($0) }
    guard p.count == 2, let a = parseTarget(p[0]), let b = parseTarget(p[1]), b > a else { return nil }
    return Span(s: a, e: b, hot: hot, label: lbl, past: past, dead: dead)
}
func parseMark(_ raw: String) -> Mark? {
    let p = raw.split(separator: "=", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
    guard let first = p.first, let t = parseTarget(first) else { return nil }
    return Mark(t: t, label: p.count > 1 ? clean(p[1]) : "")
}

let axis: Span? = parseRange(arg("line"))
let segs: [Span] = arg("seg").split(separator: "|").compactMap { parseRange(String($0)) }
let wastes: [Span] = arg("waste").split(separator: "|").compactMap { parseRange(String($0)) }
let marks: [Mark] = arg("mark").split(separator: "|").compactMap { parseMark(String($0)) }
let tickArg: [Mark] = arg("ticks").split(separator: "|").compactMap { parseMark(String($0)) }
let cellsArg: [Character] = Array(arg("cells").lowercased().filter { "wei".contains($0) }.suffix(10))
let heroArg = arg("hero").trimmingCharacters(in: .whitespaces)
let heroTarget: Date? = heroArg.hasPrefix("@") ? parseTarget(String(heroArg.dropFirst())) : nil
let note = clean(arg("note"))
let captionArg = clean(arg("caption"))  // optional "Left|Right" legend above cells or line
let move: String = !arg("move").isEmpty ? clean(arg("move")) : !arg("action").isEmpty ? clean(arg("action")) : msg
let trail: String = {
    if !arg("trail").isEmpty { return clean(arg("trail")) }
    let m = clean(arg("meta"))
    return m.count <= 18 ? m : ""
}()
let by = clean(arg("by"))

enum Glyph { case ring(CGFloat), dots(Int, Int), bars([Character]) }
let glyph: Glyph? = {
    let p = arg("glyph").split(separator: ":", maxSplits: 1).map { String($0) }
    if p.count == 2 {
        switch p[0].lowercased() {
        case "ring": return .ring(CGFloat(min(1, max(0, Double(p[1]) ?? 1))))
        case "dots":
            let ab = p[1].split(separator: "/").map { Int($0) ?? 0 }
            let done = min(5, max(0, ab.first ?? 0)), of = min(5, max(done, ab.count > 1 ? ab[1] : done))
            return of > 0 ? .dots(done, of) : nil
        case "cells":
            let c = Array(p[1].lowercased().filter { "wei".contains($0) }.suffix(10))
            return c.isEmpty ? nil : .bars(c)
        default: return nil
        }
    }
    return cellsArg.isEmpty ? nil : .bars(cellsArg)
}()

func appendLog(_ name: String, _ line: String) {
    let url = stateDir.appendingPathComponent(name)
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let text = "\(f.string(from: Date())) \(line.replacingOccurrences(of: "\n", with: " "))\n"
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(text.data(using: .utf8)!); h.closeFile() }
    else { try? text.write(to: url, atomically: true, encoding: .utf8) }
}

func play(_ name: String) {
    guard !quiet && !snapping, !name.isEmpty, name.lowercased() != "none" else { return }  // snaps never make noise
    NSSound(named: NSSound.Name(name))?.play()
}

// MARK: tokens
//
// Pure black, opaque, the camera housing's black. White ink at six strengths; two hues in the whole system:
// hot = minutes on entertainment (and a night line's fill in the Field), good = quota-met dots. Work past bedtime
// stays white. Sentences in SF Pro, every numeral and clock time in SF Pro Rounded with monospaced digits.

func ink(_ a: CGFloat) -> NSColor { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: a) }
func hex(_ v: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
}
let hot = hex(0xFF6159), good = hex(0x59D973)
let rimInk = ink(0.14)

func sans(_ size: CGFloat, _ w: NSFont.Weight) -> NSFont { NSFont.systemFont(ofSize: size, weight: w) }
func rounded(_ size: CGFloat, _ w: NSFont.Weight = .medium) -> NSFont {
    let base = NSFont.systemFont(ofSize: size, weight: w)
    let d = (base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor).addingAttributes([
        .featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: 6,      // kNumberSpacingType
                            NSFontDescriptor.FeatureKey.selectorIdentifier: 0]]  // kMonospacedNumbersSelector
    ])
    return NSFont(descriptor: d, size: size) ?? NSFont.monospacedDigitSystemFont(ofSize: size, weight: w)
}

// A text role: font, ink, tracking, line height (CSS-style: the glyphs centred in a box lineH tall).
struct Role { let font: NSFont; let color: NSColor; var kern: CGFloat = 0; let lineH: CGFloat }
func attributed(_ s: String, _ r: Role, align: NSTextAlignment = .left) -> NSAttributedString {
    let p = NSMutableParagraphStyle(); p.alignment = align; p.lineBreakMode = .byTruncatingTail
    var a: [NSAttributedString.Key: Any] = [.font: r.font, .foregroundColor: r.color, .paragraphStyle: p]
    if r.kern != 0 { a[.kern] = r.kern }
    return NSAttributedString(string: s, attributes: a)
}
func textWidth(_ s: String, _ r: Role) -> CGFloat { ceil(attributed(s, r).size().width) }
// Greedy word wrap; anything past maxLines rides on the last line, which truncates with an ellipsis when drawn.
func wrap(_ s: String, _ r: Role, _ w: CGFloat, _ maxLines: Int) -> [String] {
    var lines: [String] = [], cur = ""
    for word in s.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init) {
        let cand = cur.isEmpty ? word : cur + " " + word
        if cur.isEmpty || textWidth(cand, r) <= w { cur = cand } else { lines.append(cur); cur = word }
    }
    if !cur.isEmpty { lines.append(cur) }
    if lines.count > maxLines { lines = Array(lines.prefix(maxLines - 1)) + [lines.dropFirst(maxLines - 1).joined(separator: " ")] }
    return lines
}
// Display type: the same number of lines, as even as they go ("X stays closed / until 17:00.", not an orphan).
func balanced(_ s: String, _ r: Role, _ w: CGFloat, _ maxLines: Int) -> [String] {
    var best = wrap(s, r, w, maxLines)
    guard best.count > 1 && best.count <= maxLines else { return best }
    var tw = w
    while tw > w / 2 {
        tw -= 8
        let l = wrap(s, r, tw, maxLines)
        if l.count != best.count || l.contains(where: { textWidth($0, r) > tw }) { break }
        best = l
    }
    return best
}
func drawLine(_ a: NSAttributedString, x: CGFloat, top: CGFloat, w: CGFloat, lineH: CGFloat) {
    guard a.length > 0, let f = a.attribute(.font, at: 0, effectiveRange: nil) as? NSFont else { return }
    let h = ceil(f.ascender - f.descender)
    a.draw(with: NSRect(x: x, y: top + (lineH - h) / 2, width: w, height: h + 1), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
}
func drawLines(_ lines: [String], _ r: Role, x: CGFloat, top: CGFloat, w: CGFloat, align: NSTextAlignment = .left) {
    for (i, l) in lines.enumerated() { drawLine(attributed(l, r, align: align), x: x, top: top + CGFloat(i) * r.lineH, w: w, lineH: r.lineH) }
}
// How far a role's glyphs hang outside its line box (display type set tighter than its own height).
func overhang(_ r: Role) -> CGFloat { max(0, ceil((r.font.ascender - r.font.descender - r.lineH) / 2)) + 2 }

// Continuous ("squircle") corners, the iOS 7+ curve; orientation-independent. radius ≥ height/2 → capsule.
func shapePath(_ r: NSRect, _ radius: CGFloat) -> NSBezierPath {
    if radius >= r.height / 2 - 0.01 && r.width >= r.height {
        return NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
    }
    let k = min(radius, min(r.width, r.height) / 2 / 1.52866483)
    let c1: CGFloat = 1.52866483, c2: CGFloat = 1.08849323, c3: CGFloat = 0.86840689, c4: CGFloat = 0.66993427,
        c5: CGFloat = 0.06549600, c6: CGFloat = 0.37282392, c7: CGFloat = 0.16426560
    // each corner: the corner point, a unit vector back along the incoming edge, one along the outgoing edge
    let corners: [(NSPoint, NSPoint, NSPoint)] = [
        (NSPoint(x: r.maxX, y: r.minY), NSPoint(x: -1, y: 0), NSPoint(x: 0, y: 1)),
        (NSPoint(x: r.maxX, y: r.maxY), NSPoint(x: 0, y: -1), NSPoint(x: -1, y: 0)),
        (NSPoint(x: r.minX, y: r.maxY), NSPoint(x: 1, y: 0), NSPoint(x: 0, y: -1)),
        (NSPoint(x: r.minX, y: r.minY), NSPoint(x: 0, y: 1), NSPoint(x: 1, y: 0)),
    ]
    func pt(_ c: (NSPoint, NSPoint, NSPoint), _ i: CGFloat, _ o: CGFloat) -> NSPoint {
        NSPoint(x: c.0.x + (i * c.1.x + o * c.2.x) * k, y: c.0.y + (i * c.1.y + o * c.2.y) * k)
    }
    let p = NSBezierPath()
    p.move(to: pt(corners[3], 0, c1))
    for c in corners {
        p.line(to: pt(c, c1, 0))
        p.curve(to: pt(c, c4, c5), controlPoint1: pt(c, c2, 0), controlPoint2: pt(c, c3, 0))
        p.curve(to: pt(c, c5, c4), controlPoint1: pt(c, c6, c7), controlPoint2: pt(c, c7, c6))
        p.curve(to: pt(c, 0, c1), controlPoint1: pt(c, 0, c3), controlPoint2: pt(c, 0, c2))
    }
    p.close()
    return p
}
func pill(_ r: NSRect, _ radius: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius) }

// MARK: views

class Flip: NSView { override var isFlipped: Bool { true } }

// A view that draws with a closure and lets clicks fall through to the shape.
final class Canvas: Flip {
    let paint: (Canvas) -> Void
    init(_ frame: NSRect, _ paint: @escaping (Canvas) -> Void) { self.paint = paint; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) { paint(self) }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
}

// The shape: black, opaque, a 0.5 pt rim at white 14% (what separates black from a dark app).
final class Shape: Flip {
    var radius: CGFloat { didSet { needsDisplay = true } }
    var onKey: ((NSEvent) -> Void)?
    var onClick: (() -> Void)?
    init(radius: CGFloat) { self.radius = radius; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func keyDown(with e: NSEvent) { onKey?(e) }
    override func mouseDown(with e: NSEvent) { onClick?() }
    override func draw(_ r: NSRect) {
        NSColor.black.setFill(); shapePath(bounds, radius).fill()
        let rim = shapePath(bounds.insetBy(dx: 0.25, dy: 0.25), max(0, radius - 0.25))
        rim.lineWidth = 0.5; rimInk.setStroke(); rim.stroke()
    }
}

// ⏎: SF Symbol `return`, 11 pt medium, white 28%. The whole dismissal affordance.
let returnGlyph: NSImage? = {
    guard let sym = NSImage(systemSymbolName: "return", accessibilityDescription: "Return")?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)) else { return nil }
    return NSImage(size: sym.size, flipped: false) { r in
        sym.draw(in: r)
        ink(0.28).setFill(); r.fill(using: .sourceAtop)
        return true
    }
}()

// The line: one horizontal axis of time with labeled segments above, track + blocks in middle, ticks under.
// Track 2 pt at 16%; segments 12 pt, radius 3, min 5 pt (white = work, hot = entertainment); markers 2 × 20.
// A "bed" marker dims the track after it to 8% (those hours do not exist).
// Reality (2 Dec): a block's part before now is white 75% (!past) or a hollow outline (!dead: white 24% stroke over
// white 6%); --waste bars are hot, 14 pt, cut out of whatever they cover by a 1 pt black hairline, and their labels get
// their own hot row under the block names, so the red reads as eating the block; the now marker grows to 2 × 22.
final class TimeLine: Flip {
    static let hasSegLabels: Bool = segs.contains { !$0.label.isEmpty }
    static let hasWasteLabels: Bool = wastes.contains { !$0.label.isEmpty }
    static let reality: Bool = !wastes.isEmpty || segs.contains { $0.past || $0.dead }
    static var segRowY: CGFloat { 0 }
    static var wasteRowY: CGFloat { hasSegLabels ? 16 : 0 }
    static var lineTop: CGFloat {
        if hasWasteLabels { return hasSegLabels ? 36 : 20 }
        return hasSegLabels ? 20 : 4
    }
    static var height: CGFloat { lineTop + 12 + 7 + 14 }
    let span: Span
    var progress: CGFloat = 1 { didSet { needsDisplay = true } }
    init(_ s: Span, frame: NSRect) { span = s; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }

    func x(_ d: Date) -> CGFloat {
        let total = span.e.timeIntervalSince(span.s)
        return total > 0 ? min(bounds.width, max(0, CGFloat(d.timeIntervalSince(span.s) / total) * bounds.width)) : 0
    }

    struct Tick { let x: CGFloat; let text: String; let align: Int }  // align: -1 left, 0 centre, 1 right
    func ticks() -> [Tick] {
        let W = bounds.width
        func label(_ d: Date, _ given: String = "") -> String {
            if !given.isEmpty { return given }
            if let t = tickArg.first(where: { abs($0.t.timeIntervalSince(d)) < 60 && !$0.label.isEmpty }) { return t.label }
            if let m = marks.first(where: { abs($0.t.timeIntervalSince(d)) < 60 && !$0.label.isEmpty }) { return m.label }
            if abs(d.timeIntervalSince(span.s)) < 60 && abs(span.s.timeIntervalSince(now())) < 60 { return "Now" }
            return clock("HH:mm", d)
        }
        var out = [Tick(x: 0, text: label(span.s), align: -1), Tick(x: W, text: label(span.e), align: 1)]
        if !tickArg.isEmpty {
            out += tickArg.map { Tick(x: x($0.t), text: label($0.t, $0.label), align: 0) }
        }
        out += marks.filter { !$0.label.isEmpty }.map { Tick(x: x($0.t), text: $0.label, align: 0) }
        if let last = segs.max(by: { $0.e < $1.e }) { out.append(Tick(x: x(last.e), text: clock("HH:mm", last.e), align: 0)) }
        out += segs.sorted { $0.e.timeIntervalSince($0.s) > $1.e.timeIntervalSince($1.s) }
            .map { Tick(x: x($0.e), text: clock("HH:mm", $0.e), align: 0) }
        // place by priority; drop any label within 8 pt of one already placed
        let role = Role(font: rounded(11), color: ink(0.46), lineH: 14)
        var placed: [(NSRect, Tick)] = []
        for (i, t) in out.enumerated() {
            if i >= 2 && (t.x < 1 || t.x > W - 1) { continue }
            let w = textWidth(t.text, role)
            var xs = [t.align < 0 ? t.x : t.align > 0 ? t.x - w : t.x - w / 2]
            if TimeLine.reality && t.align == 0 { xs += [t.x - w, t.x] }  // reality: a crowded tick sits beside its marker
            for cand in xs {
                let minX = min(W - w, max(0, cand))
                let r = NSRect(x: minX, y: 0, width: w, height: 14)
                if placed.contains(where: { r.minX < $0.0.maxX + 8 && r.maxX + 8 > $0.0.minX }) { continue }
                placed.append((r, Tick(x: minX, text: t.text, align: -1)))
                break
            }
        }
        return placed.map { $0.1 }
    }

    // A label over [x0, x1] on one row: centred, else (fallbacks) flush left / flush right; dropped if it still collides.
    func placeLabel(_ a: NSAttributedString, x0: CGFloat, x1: CGFloat, y: CGFloat, fallbacks: Bool, _ placed: inout [NSRect]) {
        let W = bounds.width, lw = ceil(a.size().width)
        var xs = [x0 < 4 ? 0 : (x0 + x1) / 2 - lw / 2]
        if fallbacks { xs += [x0, x1 - lw] }
        for cand in xs {
            let lx = min(W - lw, max(0, cand))
            let rect = NSRect(x: lx, y: y, width: lw, height: 14)
            if placed.contains(where: { rect.minX < $0.maxX + 8 && rect.maxX + 8 > $0.minX }) { continue }
            placed.append(rect)
            drawLine(a, x: lx, top: y, w: lw + 2, lineH: 14)
            return
        }
    }

    override func draw(_ dirty: NSRect) {
        let W = bounds.width, top = TimeLine.lineTop, mid = top + 6
        let bedX = marks.first { $0.label.lowercased().contains("bed") }.map { x($0.t) } ?? W
        ink(0.18).setFill(); pill(NSRect(x: 0, y: mid - 1, width: bedX, height: 2), 1).fill()
        if bedX < W { ink(0.08).setFill(); pill(NSRect(x: bedX, y: mid - 1, width: W - bedX, height: 2), 1).fill() }

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: -2, y: 0, width: W * progress + 2, height: top + 20)).addClip()
        let n = now()
        var rows: [[NSRect]] = [[], []]  // placed labels: block names, then (own row when both exist) waste
        let wasteRow = TimeLine.hasSegLabels ? 1 : 0
        for s in segs {
            var x0 = x(s.s), x1 = x(s.e)
            if x1 - x0 < 5 { x1 = x0 + 5; if x1 > W { x1 = W; x0 = W - 5 } }
            let r = NSRect(x: x0, y: top, width: x1 - x0, height: 12)
            if !s.hot && (s.past || s.dead) && n > s.s {
                // one pill, two inks: before now (done 75% / dead hollow), after now solid white
                let nx = min(x1, max(x0, x(n)))
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: NSRect(x: x0 - 1, y: top - 1, width: nx - x0 + 1, height: 14)).addClip()
                if s.dead {
                    ink(0.06).setFill(); pill(r, 3).fill()
                    let o = pill(r.insetBy(dx: 0.5, dy: 0.5), 2.5); o.lineWidth = 1; ink(0.24).setStroke(); o.stroke()
                } else {
                    ink(0.75).setFill(); pill(r, 3).fill()
                }
                NSGraphicsContext.restoreGraphicsState()
                if nx < x1 {
                    NSGraphicsContext.saveGraphicsState()
                    NSBezierPath(rect: NSRect(x: nx, y: top - 1, width: x1 - nx + 1, height: 14)).addClip()
                    ink(1).setFill(); pill(r, 3).fill()
                    NSGraphicsContext.restoreGraphicsState()
                }
            } else {
                (s.hot ? hot : ink(1)).setFill(); pill(r, 3).fill()
            }
            if !s.label.isEmpty {
                let lr = Role(font: sans(11, .medium), color: s.hot ? hot : s.dead ? ink(0.5) : ink(0.76), lineH: 14)
                let a = NSMutableAttributedString(attributedString: attributed(s.label, lr))
                if s.dead {
                    a.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: ink(0.5)],
                                    range: NSRange(location: 0, length: a.length))
                }
                placeLabel(a, x0: x0, x1: x1, y: TimeLine.segRowY, fallbacks: false, &rows[0])
            }
        }
        for w in wastes {
            var x0 = x(w.s), x1 = x(w.e)
            if x1 - x0 < 4 { x1 = x0 + 4; if x1 > W { x1 = W; x0 = W - 4 } }
            let r = NSRect(x: x0, y: top - 1, width: x1 - x0, height: 14)
            NSColor.black.setFill(); pill(r.insetBy(dx: -1, dy: -1), 4).fill()  // the hairline where red cuts into white
            hot.setFill(); pill(r, 3).fill()
            if !w.label.isEmpty {
                let lr = Role(font: sans(11, .semibold), color: hot, lineH: 14)
                placeLabel(attributed(w.label, lr), x0: x0, x1: x1, y: TimeLine.wasteRowY, fallbacks: true, &rows[wasteRow])
            }
        }
        for m in marks {
            let mx = min(W - 1, max(1, x(m.t)))
            ink(0.46).setFill(); pill(NSRect(x: mx - 1, y: top - 4, width: 2, height: 20), 1).fill()
        }
        if n.timeIntervalSince(span.s) > 60 && n < span.e {
            let nx = min(W - 1, max(1, x(n)))
            let tall: CGFloat = TimeLine.reality ? 22 : 20
            ink(1).setFill(); pill(NSRect(x: nx - 1, y: top - (tall - 12) / 2, width: 2, height: tall), 1).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        let role = Role(font: rounded(11), color: ink(0.46), lineH: 14)
        for t in ticks() { drawLine(attributed(t.text, role), x: t.x, top: top + 12 + 7, w: textWidth(t.text, role) + 2, lineH: 14) }
    }
}

// Cells: the line counted in minutes. Optional caption row above + 10 squares (23 pt, radius 7, gap 10), oldest left.
final class Cells: Flip {
    let cells: [Character]
    let captionLeft: String, captionRight: String
    var shown = Int.max { didSet { needsDisplay = true } }
    var hasCaption: Bool { !captionLeft.isEmpty || !captionRight.isEmpty }
    var totalHeight: CGFloat { hasCaption ? 20 + 23 : 23 }
    init(_ c: [Character], caption: String = "", frame: NSRect) {
        cells = c
        let parts = caption.split(separator: "|", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
        captionLeft = parts.first ?? ""
        captionRight = parts.count > 1 ? parts[1] : ""
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func draw(_ r: NSRect) {
        var top: CGFloat = 0
        if hasCaption {
            let lr = Role(font: sans(11.5, .medium), color: ink(0.5), lineH: 14)
            let rr = Role(font: rounded(11.5), color: ink(0.72), lineH: 14)
            if !captionLeft.isEmpty { drawLine(attributed(captionLeft, lr), x: 0, top: 0, w: bounds.width * 0.55, lineH: 14) }
            if !captionRight.isEmpty { drawLine(attributed(captionRight, rr, align: .right), x: bounds.width * 0.35, top: 0, w: bounds.width * 0.65, lineH: 14) }
            top = 20
        }
        for (i, c) in cells.enumerated() where i < shown {
            (c == "w" ? ink(0.92) : c == "e" ? hot : ink(0.12)).setFill()
            shapePath(NSRect(x: CGFloat(i) * 33, y: top, width: 23, height: 23), 7).fill()
        }
    }
}

// Hero: the one large number. "1h 44m" → numerals 34 Rounded, units 19 at 62%; the note beside it at 62%.
// "@time" counts down live.
func heroString() -> NSAttributedString {
    var parts: [(String, String)] = []
    if let t = heroTarget { parts = countdown(t) }
    else if let re = try? NSRegularExpression(pattern: #"(\d+(?:[.,:]\d+)?)\s*([^\d\s]*)"#) {
        let s = heroArg as NSString
        parts = re.matches(in: heroArg, range: NSRange(location: 0, length: s.length)).map {
            (s.substring(with: $0.range(at: 1)), s.substring(with: $0.range(at: 2)))
        }
    }
    if parts.isEmpty { parts = [(heroArg, "")] }
    let num = Role(font: rounded(34), color: ink(1), kern: -0.6, lineH: 38)
    let unit = Role(font: rounded(19), color: ink(0.62), lineH: 38)
    let out = NSMutableAttributedString()
    for (i, (n, u)) in parts.enumerated() {
        out.append(attributed(n, num))
        let last = i == parts.count - 1
        if u.isEmpty {
            if !last { out.append(attributed(" ", unit)) }
            continue
        }
        // 1 pt before a unit, 5 after (CSS: margin 0 5 0 1)
        out.addAttribute(.kern, value: 1, range: NSRange(location: out.length - 1, length: 1))
        out.append(attributed(u, unit))
        out.addAttribute(.kern, value: 5, range: NSRange(location: out.length - 1, length: 1))
    }
    if !note.isEmpty {
        out.addAttribute(.kern, value: ((out.attribute(.kern, at: out.length - 1, effectiveRange: nil) as? CGFloat) ?? 0) + 9,
                         range: NSRange(location: out.length - 1, length: 1))
        out.append(attributed(note, Role(font: sans(13.5, .regular), color: ink(0.62), lineH: 38)))
    }
    return out
}

final class Hero: Flip {
    var timer: Timer?
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        guard window != nil, heroTarget != nil, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.needsDisplay = true }
    }
    override func draw(_ r: NSRect) {
        let a = heroString()
        let f = rounded(34)
        // baseline of the 38-pt line box, shared by numerals, units and note
        let base = (38 - (f.ascender - f.descender)) / 2 + f.ascender
        a.draw(with: NSRect(x: 0, y: base - f.ascender, width: bounds.width, height: 44), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

// Capsule glyphs: ring (minutes left out of 60, clockwise from 12), dots (one per exercise), mini bars (cells).
func glyphWidth(_ g: Glyph) -> CGFloat {
    switch g {
    case .ring: return 16
    case .dots(_, let of): return CGFloat(of) * 7 + CGFloat(of - 1) * 4
    case .bars(let c): return CGFloat(c.count) * 3 + CGFloat(c.count - 1) * 2
    }
}
func drawGlyph(_ g: Glyph, x: CGFloat, midY: CGFloat) {
    switch g {
    case .ring(let frac):
        let c = NSPoint(x: x + 8, y: midY)
        let track = NSBezierPath(); track.appendArc(withCenter: c, radius: 6, startAngle: 0, endAngle: 360)
        track.lineWidth = 2
        if frac >= 0.999 { ink(1).setStroke(); track.stroke(); return }
        ink(0.22).setStroke(); track.stroke()
        guard frac > 0.005 else { return }
        let arc = NSBezierPath()  // flipped view: increasing angles run clockwise on screen
        arc.appendArc(withCenter: c, radius: 6, startAngle: -90, endAngle: -90 + 360 * frac, clockwise: false)
        arc.lineWidth = 2; arc.lineCapStyle = .round
        ink(1).setStroke(); arc.stroke()
    case .dots(let done, let of):
        for i in 0..<of {
            (i < done ? good : ink(0.2)).setFill()
            NSBezierPath(ovalIn: NSRect(x: x + CGFloat(i) * 11, y: midY - 3.5, width: 7, height: 7)).fill()
        }
    case .bars(let cells):
        for (i, c) in cells.enumerated() {
            (c == "w" ? ink(1) : c == "e" ? hot : ink(0.16)).setFill()
            pill(NSRect(x: x + CGFloat(i) * 5, y: midY - 6, width: 3, height: 12), 1.5).fill()
        }
    }
}

class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: capsule & island: the shape drops out of the notch

func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
func lerp(_ a: NSRect, _ b: NSRect, _ t: CGFloat) -> NSRect {
    NSRect(x: lerp(a.minX, b.minX, t), y: lerp(a.minY, b.minY, t), width: lerp(a.width, b.width, t), height: lerp(a.height, b.height, t))
}
// Damped spring (damping 0.82), normalised to settle in the animation's time, clamped: no overshoot.
func spring(_ t: Double) -> CGFloat {
    let z = 0.82, w = 5.6, wd = w * (1 - z * z).squareRoot()
    let x = 1 - exp(-z * w * t) * (cos(wd * t) + z / (1 - z * z).squareRoot() * sin(wd * t))
    return CGFloat(min(1, x))
}

// The notch (or, without one, a small slot at the top centre of the menu bar), in screen coordinates.
func notchRect(_ sf: NSScreen) -> NSRect {
    let f = sf.frame, top = sf.safeAreaInsets.top
    if top > 0, let l = sf.auxiliaryTopLeftArea, let r = sf.auxiliaryTopRightArea, r.minX - l.maxX > 40, r.minX - l.maxX < 500 {
        return NSRect(x: l.maxX, y: f.maxY - top, width: r.minX - l.maxX, height: top)
    }
    let mb = max(24, f.maxY - sf.visibleFrame.maxY)
    return NSRect(x: f.midX - 60, y: f.maxY - mb, width: 120, height: mb)
}

class Popup: NSObject {
    var win: NSWindow!
    let shape: Shape
    let content = Flip()
    let finalRadius: CGFloat
    var anim: Timer?
    var closing = false
    var fadeOnly = false
    var restAlpha: CGFloat = 1

    init(radius: CGFloat) { finalRadius = radius; shape = Shape(radius: radius); super.init() }

    func run(_ dur: Double, _ step: @escaping (Double) -> Void, done: @escaping () -> Void) {
        anim?.invalidate()
        let t0 = CACurrentMediaTime()
        step(0)
        let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] tm in
            let p = min(1, (CACurrentMediaTime() - t0) / dur)
            step(p)
            if p >= 1 { tm.invalidate(); self?.anim = nil; done() }
        }
        RunLoop.main.add(t, forMode: .common)
        anim = t
    }

    func center() {
        content.setFrameOrigin(NSPoint(x: round((shape.bounds.width - content.frame.width) / 2),
                                       y: round((shape.bounds.height - content.frame.height) / 2)))
    }

    // Centred on the screen's x, top edge 8 pt below the menu bar (or the notch's safe area).
    func present(_ size: NSSize, key: Bool) {
        let sf = NSScreen.main ?? NSScreen.screens[0]
        let f = sf.frame
        let top = f.maxY - max(sf.safeAreaInsets.top, f.maxY - sf.visibleFrame.maxY) - 8
        let final = NSRect(x: round(f.midX - size.width / 2), y: round(top - size.height), width: size.width, height: size.height)
        if key {
            win = KeyWindow(contentRect: final, styleMask: [.borderless], backing: .buffered, defer: false)
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        } else {
            let p = NSPanel(contentRect: final, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.becomesKeyOnlyIfNeeded = true
            win = p
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        }
        win.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        win.isOpaque = false; win.backgroundColor = .clear; win.hasShadow = true
        win.appearance = NSAppearance(named: .darkAqua)
        win.contentView = shape
        content.frame = NSRect(origin: .zero, size: size)
        shape.addSubview(content)
        center()
        if snapping { return }  // rendered off-screen

        if !animate || fadeOnly {
            win.alphaValue = 0
            show(key)
            NSAnimationContext.runAnimationGroup({ c in c.duration = animate ? 0.4 : 0; win.animator().alphaValue = restAlpha },
                                                 completionHandler: { self.didAppear() })
            return
        }
        // in: from the notch's size and position, spring to the frame (0.38 s); content fades in from 0.12 s
        let start = notchRect(sf)
        content.alphaValue = 0
        shape.radius = 10
        win.setFrame(start, display: false)
        show(key)
        run(0.38, { p in
            let s = spring(p * 1.0)
            self.win.setFrame(lerp(start, final, s), display: true)
            self.shape.radius = lerp(10, self.finalRadius, s)
            self.content.alphaValue = CGFloat(min(1, max(0, (p * 0.38 - 0.12) / 0.2)))
            self.center()
            self.win.invalidateShadow()
        }, done: {
            self.win.setFrame(final, display: true)
            self.shape.radius = self.finalRadius
            self.content.alphaValue = 1
            self.center()
            self.win.invalidateShadow()
            self.didAppear()
        })
    }

    func show(_ key: Bool) {
        if key {
            NSApp.activate()
            win.makeKeyAndOrderFront(nil)
            win.makeFirstResponder(shape)
        } else {
            win.orderFrontRegardless()
        }
    }

    func didAppear() {}
    func willClose() {}

    @objc func close() {
        guard !closing else { return }
        closing = true
        willClose()
        guard animate, let sf = win.screen ?? NSScreen.main else { NSApp.terminate(nil); return }
        if fadeOnly {
            NSAnimationContext.runAnimationGroup({ c in c.duration = 0.8; win.animator().alphaValue = 0 },
                                                 completionHandler: { NSApp.terminate(nil) })
            return
        }
        // out: 0.2 s back into the notch
        let from = win.frame, to = notchRect(sf)
        run(0.2, { p in
            let e = CGFloat(p * p)
            self.win.setFrame(lerp(from, to, e), display: true)
            self.shape.radius = lerp(self.finalRadius, 10, e)
            self.content.alphaValue = max(0, 1 - CGFloat(p) * 2.5)
            self.center()
            self.win.invalidateShadow()
        }, done: { NSApp.terminate(nil) })
    }
}

// Capsule (36 high; two lines 56): glyph 16 → 9 → title → 14 → trail. Hugs its content, max 420 wide.
final class Capsule: Popup {
    init() {
        super.init(radius: msg.isEmpty ? 18 : 22)
        fadeOnly = quiet
        restAlpha = quiet ? 0.85 : 1
    }

    func build() -> NSSize {
        let two = !msg.isEmpty
        let H: CGFloat = two ? 56 : 36
        let padL: CGFloat = glyph == nil ? (two ? 18 : 15) : (two ? 14 : 12), padR: CGFloat = two ? 18 : 15
        let titleR = Role(font: sans(13, .semibold), color: ink(1), kern: -0.1, lineH: 16)
        let secondR = Role(font: sans(12, .regular), color: ink(0.62), lineH: 15)
        let trailR = Role(font: rounded(13), color: ink(0.62), lineH: H)
        let gw = glyph.map { glyphWidth($0) + 9 } ?? 0
        let tw = trail.isEmpty ? 0 : textWidth(trail, trailR) + 14
        let room = 420 - padL - padR - gw - tw
        let textW = min(room, max(textWidth(title, titleR), two ? textWidth(msg, secondR) : 0))
        let W = ceil(padL + gw + textW + tw + padR)
        let g = glyph
        content.addSubview(Canvas(NSRect(x: 0, y: 0, width: W, height: H)) { _ in
            if let g = g { drawGlyph(g, x: padL, midY: H / 2) }
            let tx = padL + gw
            if two {
                let top = (H - 33) / 2
                drawLine(attributed(title, titleR), x: tx, top: top, w: textW, lineH: 16)
                drawLine(attributed(msg, secondR), x: tx, top: top + 18, w: textW, lineH: 15)
            } else {
                drawLine(attributed(title, titleR), x: tx, top: 0, w: textW, lineH: H)
            }
            if !trail.isEmpty { drawLine(attributed(trail, trailR), x: tx + textW + 14, top: 0, w: tw, lineH: H) }
        })
        return NSSize(width: W, height: H)
    }

    func start() {
        shape.onClick = { [weak self] in self?.close() }
        present(build(), key: false)
        let secs = Double(arg("secs", quiet ? "12" : "20")) ?? 20
        DispatchQueue.main.asyncAfter(deadline: .now() + secs) { self.close() }
    }
}

// Island (440 with a hero or a line, 372 otherwise): one gauge, at most one large number, two lines of text.
final class Island: Popup {
    var prevApp: NSRunningApplication?
    var born = CACurrentMediaTime()
    var line: TimeLine?
    var cellsView: Cells?

    init() { super.init(radius: 30) }

    func build() -> NSSize {
        let hasHero = !heroArg.isEmpty, hasCells = !cellsArg.isEmpty
        let W: CGFloat = hasHero || axis != nil ? 440 : 372
        let padX: CGFloat = 26, padY: CGFloat = hasHero || axis != nil || hasCells ? 24 : 22
        let iw = W - 2 * padX
        var y = padY
        if hasHero {
            content.addSubview(Hero(frame: NSRect(x: padX, y: y, width: iw, height: 38)))
            y += 38 + (axis != nil ? (TimeLine.hasSegLabels || TimeLine.hasWasteLabels ? 14 : 16) : 18)
        }
        if let a = axis {
            let l = TimeLine(a, frame: NSRect(x: padX, y: y, width: iw, height: TimeLine.height))
            content.addSubview(l); line = l
            y += TimeLine.height + 18
        }
        if hasCells {
            let c = Cells(cellsArg, caption: captionArg, frame: NSRect(x: padX, y: y, width: 320, height: captionArg.isEmpty ? 23 : 43))
            content.addSubview(c); cellsView = c
            y += c.totalHeight + 18
        }
        let factR = Role(font: sans(17, .semibold), color: ink(1), kern: -0.25, lineH: 22)
        let moveR = Role(font: sans(13.5, .regular), color: ink(0.62), lineH: 18)
        let factLines = wrap(title, factR, iw, 2)
        let moveLines = move.isEmpty ? [] : wrap(move, moveR, iw - 22, 3)  // clear of the ⏎
        let textTop = y
        y += CGFloat(factLines.count) * 22
        if !moveLines.isEmpty { y += 5 + CGFloat(moveLines.count) * 18 }
        y += padY
        let H = y
        content.addSubview(Canvas(NSRect(x: 0, y: 0, width: W, height: H)) { _ in
            drawLines(factLines, factR, x: padX, top: textTop, w: iw)
            drawLines(moveLines, moveR, x: padX, top: textTop + CGFloat(factLines.count) * 22 + 5, w: iw - 22)
            if let g = returnGlyph {
                g.draw(in: NSRect(x: W - 18 - g.size.width, y: H - 15 - g.size.height, width: g.size.width, height: g.size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        })
        return NSSize(width: W, height: H)
    }

    func start() {
        prevApp = NSWorkspace.shared.frontmostApplication
        shape.onClick = { [weak self] in self?.close() }
        shape.onKey = { [weak self] e in
            guard let self = self, CACurrentMediaTime() - self.born > 0.6 else { return }  // a Return already on its way elsewhere
            if [36, 76, 53, 49].contains(e.keyCode) { self.close() }  // Return, Enter, Esc, Space
        }
        let size = build()
        if animate { line?.progress = 0; cellsView?.shown = 0 }
        born = CACurrentMediaTime()
        present(size, key: true)
        let secs = Double(arg("secs", "600")) ?? 600
        DispatchQueue.main.asyncAfter(deadline: .now() + secs) { self.close() }
    }

    // then the line draws left to right in 0.45 s; cells appear oldest to newest, 25 ms apart
    override func didAppear() {
        guard animate else { line?.progress = 1; cellsView?.shown = .max; return }
        if let l = line {
            let t0 = CACurrentMediaTime()
            let t = Timer(timeInterval: 1.0 / 60, repeats: true) { tm in
                let p = min(1, (CACurrentMediaTime() - t0) / 0.45)
                l.progress = CGFloat(1 - pow(1 - p, 3))
                if p >= 1 { tm.invalidate() }
            }
            RunLoop.main.add(t, forMode: .common)
        }
        if let c = cellsView {
            for i in 0..<c.cells.count {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.025 * Double(i)) { c.shown = i + 1 }
            }
        }
    }

    override func willClose() {
        guard !snapping, let p = prevApp, p != NSRunningApplication.current else { return }
        NSApp.yieldActivation(to: p)
        p.activate(options: [])
    }
}

// MARK: the Field (overlay / jail)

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
let mirror: CGImage? = meme == nil && (mode == "overlay" || mode == "jail") ? loadImage(arg("image")) : nil
// A meme drawn for the screen (close to its shape, dark space left for the words) goes full-bleed like a photo.
let memeFull: Bool = {
    guard let mm = meme, let sc = NSScreen.main?.frame else { return false }
    let sr = sc.width / sc.height
    return mm.frames.allSatisfy { let r = CGFloat($0.width) / CGFloat($0.height); return max(r / sr, sr / r) < 1.12 }
}()

// "beach-house-01.jpg" → "Beach House"
let mirrorCaption: String = {
    guard mirror != nil else { return "" }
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

// One neutral scrim: deeper lower-left contrast so commanding display type pops on bright photos too.
final class Scrim: NSView {
    override func draw(_ r: NSRect) {
        let b = bounds
        NSGradient(colors: [NSColor(white: 0, alpha: 0.90), NSColor(white: 0, alpha: 0.68), NSColor(white: 0, alpha: 0.16),
                            NSColor(white: 0, alpha: 0), NSColor(white: 0, alpha: 0.44)],
                   atLocations: [0, 0.34, 0.62, 0.80, 1], colorSpace: .sRGB)!.draw(in: b, angle: 90)
        NSGradient(colors: [NSColor(white: 0, alpha: 0.58), NSColor(white: 0, alpha: 0.28), NSColor(white: 0, alpha: 0)],
                   atLocations: [0, 0.45, 0.78], colorSpace: .sRGB)!.draw(in: b, angle: 0)
    }
}

// The input's underline is the lock timer: it fills left to right in white during --wait; a too-short commitment
// flashes it hot for 0.4 s.
final class Underline: Flip {
    var fill: CGFloat = 0 { didSet { needsDisplay = true } }
    var flash = false { didSet { needsDisplay = true } }
    override func draw(_ r: NSRect) {
        ink(0.24).setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: 2.5).fill()
        (flash ? hot : ink(1)).setFill()
        NSRect(x: 0, y: 0, width: flash ? bounds.width : bounds.width * min(1, max(0, fill)), height: 2.5).fill()
    }
}

// The scrubber: the block (white fill, "1h 40m left") or the night (hot fill, "1h 10m gone"), live.
final class Scrubber: Flip {
    let span: Span
    var timer: Timer?
    init(_ s: Span, frame: NSRect) { span = s; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidMoveToWindow() {
        guard window != nil, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.needsDisplay = true }
    }
    override func draw(_ r: NSRect) {
        let W = bounds.width, n = now(), trackY: CGFloat = 34
        let total = span.e.timeIntervalSince(span.s)
        let p = total > 0 ? CGFloat(min(1, max(0, n.timeIntervalSince(span.s) / total))) : 1
        ink(0.28).setFill(); pill(NSRect(x: 0, y: trackY, width: W, height: 2.5), 1.25).fill()
        (span.hot ? hot : ink(1)).setFill(); pill(NSRect(x: 0, y: trackY - 0.75, width: max(4, W * p), height: 4), 2).fill()
        let mx = min(W - 1.5, max(1.5, W * p))
        ink(1).setFill(); pill(NSRect(x: mx - 1.5, y: trackY + 2 - 10, width: 3, height: 18), 1.5).fill()

        let side = Role(font: rounded(15), color: ink(0.66), lineH: 18)
        let noteR = Role(font: rounded(15, .semibold), color: ink(1), lineH: 18)
        let noteText = span.hot ? "\(dur(min(n, span.e).timeIntervalSince(span.s))) past bed"
                                : "\(dur(ceil(span.e.timeIntervalSince(max(n, span.s)) / 60) * 60)) left"
        let nw = textWidth(noteText, noteR)
        let nx = min(W - nw, max(0, mx - nw / 2))
        let startT = clock("HH:mm", span.s), endT = clock("HH:mm", span.e)
        let sw = textWidth(startT, side), ew = textWidth(endT, side)
        if nx > sw + 14 { drawLine(attributed(startT, side), x: 0, top: 0, w: sw + 2, lineH: 18) }
        if nx + nw < W - ew - 14 { drawLine(attributed(endT, side), x: W - ew, top: 0, w: ew + 2, lineH: 18) }
        drawLine(attributed(noteText, noteR), x: nx, top: 0, w: nw + 2, lineH: 18)
    }
}

final class Overlay: NSObject, NSTextFieldDelegate {
    var wins: [KeyWindow] = []
    var field: NSTextField!
    var underline: Underline!
    var lead = ""
    var scrub: Span? = axis
    var onDone: ((String) -> Void)?
    var visible: Bool { !wins.isEmpty }
    var lockTimer: Timer?

    func show(wait: Int, ttl: String, body: String, prompt: String) {
        let night = { let h = Calendar.current.component(.hour, from: now()); return h >= 21 || h < 6 }()
        for (i, screen) in NSScreen.screens.enumerated() {
            let W = screen.frame.width, H = screen.frame.height
            let w = KeyWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            // opaque: a see-through full-screen window made WindowServer re-blend every frame (24 Oct, ~100% CPU)
            w.isOpaque = true
            w.backgroundColor = .black
            w.appearance = NSAppearance(named: .darkAqua)
            let root = Flip(frame: NSRect(origin: .zero, size: screen.frame.size))
            root.wantsLayer = true
            root.layer?.backgroundColor = NSColor.black.cgColor
            root.layer?.masksToBounds = true
            let m = round(max(56, W * 0.065))

            if let img = mirror {
                let iv = ImageFill(img); iv.frame = root.bounds; iv.wantsLayer = true
                iv.layerContentsRedrawPolicy = .onSetNeedsDisplay; iv.layerContentsPlacement = .scaleProportionallyToFill
                root.addSubview(iv)
                if !snapping && animate {  // slow push-in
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
                if mm.frames.count > 1 && !snapping || mm.frames.count > 1 && Double(arg("snapafter", "1")) ?? 1 > mm.hold {
                    DispatchQueue.main.asyncAfter(deadline: .now() + mm.hold) {
                        iv.img = mm.frames[1]
                        iv.alignX = mm.align.count > 1 ? mm.align[1] : 1
                        let r2 = CGFloat(mm.frames[1].width) / CGFloat(mm.frames[1].height)
                        iv.fit = max(r2 / br, br / r2) > 1.25
                        guard let (fx, fy, z) = mm.focus else { return }
                        let b = box.bounds
                        iv.frame = NSRect(x: b.width / 2 - fx * b.width * z, y: b.height / 2 - fy * b.height * z, width: b.width * z, height: b.height * z)
                        if snapping || !animate { iv.frame = b; return }
                        NSAnimationContext.runAnimationGroup { c in
                            c.duration = 1.3; c.timingFunction = CAMediaTimingFunction(controlPoints: 0.6, 0, 0.2, 1)
                            iv.animator().frame = b
                        }
                    }
                }
            }
            let pictured = mirror != nil || meme != nil
            if pictured && night {  // a sunlit photo at 23:40 should not light the room
                let veil = NSView(frame: root.bounds); veil.wantsLayer = true
                veil.layer?.backgroundColor = NSColor(white: 0, alpha: 0.25).cgColor
                root.addSubview(veil)
            }
            if mirror != nil || memeFull { root.addSubview(Scrim(frame: root.bounds)) }

            // meta, top-left: "Blocked  15:20"; caption, top-right: the photo's name · --by
            let metaTop = round(m * 0.72)
            let leadR = Role(font: sans(17, .semibold), color: ink(0.78), lineH: 22)
            let clockR = Role(font: rounded(17), color: ink(0.55), lineH: 22)
            let leadText = lead
            let metaView = Canvas(NSRect(x: m, y: metaTop, width: W / 2, height: 22)) { _ in
                var x: CGFloat = 0
                if !leadText.isEmpty {
                    drawLine(attributed(leadText, leadR), x: 0, top: 0, w: W / 3, lineH: 22)
                    x = textWidth(leadText, leadR) + 12
                }
                drawLine(attributed(clock("HH:mm"), clockR), x: x, top: 0, w: 90, lineH: 22)
            }
            root.addSubview(metaView)
            let caption = [mirrorCaption, by].filter { !$0.isEmpty }.joined(separator: " · ")
            if !caption.isEmpty {
                let capR = Role(font: sans(13, .regular), color: ink(0.58), lineH: 18)
                root.addSubview(Canvas(NSRect(x: W / 2, y: metaTop + 2, width: W / 2 - m, height: 18)) { c in
                    drawLine(attributed(caption, capR, align: .right), x: 0, top: 0, w: c.bounds.width, lineH: 18)
                })
            }

            // the stack: commanding h1, body, input. Photo / black: wide bold column; meme: left column.
            let col: CGFloat = memeFull ? round(W * 0.46) : meme != nil ? W - memeW - 1.5 * m : min(980, round(W * 0.68))
            let hs: CGFloat = meme != nil && !memeFull ? min(112, max(54, round(W * 0.052))) : min(136, max(84, round(W * 0.072)))
            let h1R = Role(font: sans(hs, .bold), color: ink(1), kern: -0.036 * hs, lineH: round(0.96 * hs))
            let bodyR = Role(font: sans(30, .medium), color: ink(0.90), lineH: 39)
            let h1Lines = balanced(ttl, h1R, col, 3)
            let bodyLines = body.isEmpty ? [] : wrap(body, bodyR, col, 3)
            let inputW = min(820, col), inputH: CGFloat = 44 + 14 + 2.5
            let h1H = CGFloat(h1Lines.count) * h1R.lineH
            let bodyH = bodyLines.isEmpty ? 0 : 22 + CGFloat(bodyLines.count) * 39
            let total = h1H + bodyH + 48 + inputH
            let bottom = H - (scrub != nil ? 196 : 132)
            var y = max(m * 1.5, bottom - total)
            let oh = overhang(h1R)
            root.addSubview(Canvas(NSRect(x: m, y: y - oh, width: col + 48, height: h1H + 2 * oh)) { _ in
                drawLines(h1Lines, h1R, x: 0, top: oh, w: col + 48)
            })
            y += h1H
            if !bodyLines.isEmpty {
                y += 22
                root.addSubview(Canvas(NSRect(x: m, y: y, width: col, height: CGFloat(bodyLines.count) * 39)) { _ in
                    drawLines(bodyLines, bodyR, x: 0, top: 0, w: col)
                })
                y += CGFloat(bodyLines.count) * 39
            }
            y += 48
            let act = Flip(frame: NSRect(x: m, y: y, width: inputW, height: inputH))
            root.addSubview(act)

            if let s = scrub {
                root.addSubview(Scrubber(s, frame: NSRect(x: m, y: H - 76 - 38, width: W - 2 * m, height: 46)))
            }

            if i == 0 {
                field = NSTextField(frame: NSRect(x: -2, y: 0, width: inputW + 4, height: 44))
                field.font = sans(34, .medium)
                field.textColor = ink(1)
                field.isBordered = false; field.isBezeled = false; field.drawsBackground = false
                field.focusRingType = .none
                field.placeholderAttributedString = NSAttributedString(string: prompt, attributes: [.font: sans(34, .medium), .foregroundColor: ink(0.35)])
                field.delegate = self
                field.isEditable = wait <= 0
                underline = Underline(frame: NSRect(x: 0, y: 44 + 14, width: inputW, height: 2.5))
                act.addSubview(field); act.addSubview(underline)
            }
            w.contentView = root
            if !snapping {
                w.alphaValue = 0
                w.makeKeyAndOrderFront(nil)
                NSAnimationContext.runAnimationGroup { c in c.duration = animate ? 0.4 : 0; w.animator().alphaValue = 1 }
            }
            wins.append(w)
        }
        if !snapping { NSApp.activate(); wins.first?.makeKey() }
        lock(wait)
    }

    // Locked for `wait` seconds: the underline fills; when full, the field takes focus.
    func lock(_ wait: Int) {
        lockTimer?.invalidate()
        guard wait > 0 else { unlock(); return }
        let t0 = CACurrentMediaTime(), total = Double(wait)
        var lastActivate = t0
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] tm in
            guard let self = self, self.visible else { tm.invalidate(); return }
            let el = CACurrentMediaTime() - t0
            self.underline.fill = CGFloat(el / total)
            if !snapping && CACurrentMediaTime() - lastActivate >= 1 { NSApp.activate(); lastActivate = CACurrentMediaTime() }
            if el >= total { tm.invalidate(); self.unlock() }
        }
        RunLoop.main.add(t, forMode: .common)
        lockTimer = t
    }

    func unlock() {
        underline.fill = 1
        field.isEditable = true
        if snapping { return }
        wins.first?.makeFirstResponder(field)
        (field.currentEditor() as? NSTextView)?.insertionPointColor = ink(1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.refocus() }  // keep the focus while open
    }

    func refocus() {
        guard visible else { return }
        if NSApp.isActive == false { NSApp.activate(); wins.first?.makeKey(); wins.first?.makeFirstResponder(field) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.refocus() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        guard sel == #selector(NSResponder.insertNewline(_:)) else { return false }
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        if text.split(separator: " ").count < 3 {
            underline.flash = true
            play("Funk")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.underline.flash = false }
            return true
        }
        hide()
        onDone?(text)
        return true
    }

    func hide() {
        lockTimer?.invalidate()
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
    let out = rep.converting(to: .sRGB, renderingIntent: .default) ?? rep  // tokens are sRGB; tag the file so
    try? out.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))  // any viewer shows them
}

// MARK: main

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
var keep: AnyObject?
let fieldLead: String = !arg("lead").isEmpty ? clean(arg("lead")) : strikes > 0 ? "Strike \(strikes)" : ""

switch quiet && mode != "jail" ? "quiet" : mode {
case "overlay":
    play("Sosumi")
    let o = Overlay()
    o.lead = fieldLead
    o.onDone = { text in appendLog("commitments.log", text); NSApp.terminate(nil) }
    o.show(wait: Int(arg("wait", "30")) ?? 30, ttl: title, body: msg, prompt: "Next action, in one sentence…")
    keep = o
    DispatchQueue.main.asyncAfter(deadline: .now() + 900) { NSApp.terminate(nil) }  // safety: never stuck >15 min
case "jail":
    play("Basso")
    let jailed = arg("app"), urls = arg("url")
    let until = Double(arg("until", "0")) ?? 0
    let untilDate = Date(timeIntervalSince1970: until)
    let o = Overlay()
    o.lead = !fieldLead.isEmpty ? fieldLead : "\(jailed) locked"
    if o.scrub == nil && untilDate > now() { o.scrub = Span(s: now(), e: untilDate, hot: false) }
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
    let prompt = "Next action… or \"override: reason\""
    o.show(wait: Int(arg("wait", "30")) ?? 30, ttl: title, body: msg, prompt: prompt)
    keep = o
    Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
        if overridden || Date().timeIntervalSince1970 >= until { NSApp.terminate(nil) }
        if !o.visible && frontMatches(app: jailed, urlPattern: urls) {
            play("Basso")
            o.show(wait: 10, ttl: "\(jailed) is locked.", body: "Until \(clock("HH:mm", untilDate)). Opening it brings this back.", prompt: prompt)
        }
    }
case "alert":
    play(arg("sound", strikes > 0 ? "Sosumi" : "Glass"))
    let a = Island()
    a.start()
    keep = a
default:  // toast, and --quiet anything but a jail: the capsule. Silent unless --sound.
    play(arg("sound"))
    let c = Capsule()
    c.start()
    keep = c
}
if snapping {  // testing: render to PNG and quit
    DispatchQueue.main.asyncAfter(deadline: .now() + (Double(arg("snapafter", "1.0")) ?? 1.0)) {
        if let p = keep as? Popup { snap(p.win.contentView, arg("snap")) }
        if let o = keep as? Overlay { snap(o.wins.first?.contentView, arg("snap")) }
        NSApp.terminate(nil)
    }
}
app.run()
