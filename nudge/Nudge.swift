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
//          The commitment goes to ../state/commitments.log. With --image it becomes the mirror: the photo
//          full-bleed, letterboxed, the message set like a title card.
// jail:    overlay first, then until --until: whenever --app is frontmost (and, for browsers, the
//          active tab matches --url), the overlay comes back and the app gets hidden.
//          Typing "override: <reason>" ends the jail; the reason goes to ../state/overrides.log.
// --stats: big-number tiles. a/b values (3/8) and percentages get a progress ring or bar.
// --quiet: for class. toast/alert/overlay become a small silent corner card that fades out (no sound,
//          no focus steal, no red edge, nothing logged); jail stays a jail, just silent.
// --emoji: accepted for compatibility and ignored. Emoji in the text are stripped; icons are SF Symbols.
// Severity: toast = calm (blue), alert = warning (amber), strikes/overlay/jail = pressure (red).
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

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
enum Sev { case calm, warn, red }
let sev: Sev = strikes > 0 || mode == "overlay" || mode == "jail" ? .red : mode == "alert" ? .warn : .calm
let accent: NSColor = { switch sev {
    case .calm: return rgb(0.47, 0.64, 1.0)
    case .warn: return rgb(1.0, 0.70, 0.26)
    case .red: return rgb(1.0, 0.27, 0.23)
} }()
let mint = rgb(0.30, 0.86, 0.60)
let ink1 = rgb(0.96, 0.96, 0.97), ink2 = NSColor(white: 1, alpha: 0.68), ink3 = NSColor(white: 1, alpha: 0.42)
let symbol: String = mode == "jail" ? "lock.fill" : sev == .red ? "hand.raised.fill" : sev == .warn ? "bolt.fill" : "scope"
let eyebrowText: String = strikes > 3 ? "STRIKE \(strikes)" : strikes > 0 ? "STRIKE \(strikes) OF 3" : "NOTCH-GROK"

func font(_ size: CGFloat, _ w: NSFont.Weight, mono: Bool = false) -> NSFont {
    mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: w) : NSFont.systemFont(ofSize: size, weight: w)
}

func styled(_ s: String, _ size: CGFloat, _ w: NSFont.Weight = .regular, _ c: NSColor = ink1, kern: CGFloat = 0,
            line: CGFloat = 1, align: NSTextAlignment = .left, shadow: Bool = false, mono: Bool = false) -> NSMutableAttributedString {
    let p = NSMutableParagraphStyle()
    p.lineHeightMultiple = line; p.alignment = align; p.lineBreakMode = .byWordWrapping
    var a: [NSAttributedString.Key: Any] = [.font: font(size, w, mono: mono), .foregroundColor: c, .kern: kern, .paragraphStyle: p]
    if shadow {
        let sh = NSShadow(); sh.shadowColor = NSColor(white: 0, alpha: 0.6); sh.shadowBlurRadius = 24; sh.shadowOffset = .zero
        a[.shadow] = sh
    }
    return NSMutableAttributedString(string: s, attributes: a)
}

// Tracked small caps for eyebrows and tile labels.
func caps(_ s: String, _ size: CGFloat, _ c: NSColor, kern: CGFloat = 1.4, align: NSTextAlignment = .left) -> NSMutableAttributedString {
    styled(s.uppercased(), size, .semibold, c, kern: kern, align: align)
}

func measure(_ a: NSAttributedString, _ w: CGFloat) -> CGFloat {
    ceil(a.boundingRect(with: NSSize(width: w, height: 1e5), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
}

// MARK: --stats

struct Stat { let label: String; let big: String; let small: String; let frac: Double? }

func match(_ pattern: String, _ s: String) -> [String]? {
    guard let re = try? NSRegularExpression(pattern: pattern),
          let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
    return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
}

func num(_ s: String) -> Double? { Double(s.replacingOccurrences(of: ",", with: ".")) }

let stats: [Stat] = clean(arg("stats")).split(separator: "|").compactMap { part in
    let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
    guard kv.count == 2, !kv[1].isEmpty else { return nil }
    let (label, v) = (kv[0], kv[1])
    if let m = match(#"^(\d+(?:[.,]\d+)?)\s*/\s*(\d+(?:[.,]\d+)?)\s*(.*)$"#, v), let a = num(m[1]), let b = num(m[2]), b > 0 {
        return Stat(label: label, big: m[1], small: "/" + m[2] + (m[3].isEmpty ? "" : " " + m[3]), frac: a / b)
    }
    if let m = match(#"^(\d+(?:[.,]\d+)?)\s*%$"#, v), let a = num(m[1]) {
        return Stat(label: label, big: m[1], small: "%", frac: a / 100)
    }
    if let m = match(#"^([-+]?\d+(?:[.,]\d+)?)\s+(\S.*)$"#, v) {
        return Stat(label: label, big: m[1], small: " " + m[2], frac: nil)
    }
    return Stat(label: label, big: v, small: "", frac: nil)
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

// SF Symbol in a tinted rounded square.
final class Glyph: Flip {
    let name: String, tint: NSColor
    init(_ name: String, _ tint: NSColor) { self.name = name; self.tint = tint; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) {
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.width * 0.3, yRadius: bounds.width * 0.3)
        tint.withAlphaComponent(0.16).setFill(); p.fill()
        tint.withAlphaComponent(0.30).setStroke(); p.lineWidth = 1; p.stroke()
        let cfg = NSImage.SymbolConfiguration(pointSize: bounds.width * 0.44, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [tint]))
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return }
        let s = img.size
        img.draw(in: NSRect(x: bounds.midX - s.width / 2, y: bounds.midY - s.height / 2, width: s.width, height: s.height),
                 from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

// Strike meter: filled pills for strikes taken, hollow for what's left.
final class Segments: Flip {
    static func width(_ seg: CGFloat) -> CGFloat { let n = CGFloat(max(3, min(strikes, 5))); return n * seg + (n - 1) * 4 }
    override func draw(_ r: NSRect) {
        let total = max(3, min(strikes, 5)), seg = (bounds.width - CGFloat(total - 1) * 4) / CGFloat(total)
        for i in 0..<total {
            let rect = NSRect(x: CGFloat(i) * (seg + 4), y: 0, width: seg, height: bounds.height)
            (i < strikes ? accent : NSColor(white: 1, alpha: 0.16)).setFill()
            NSBezierPath(roundedRect: rect, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        }
    }
}

struct TileStyle { let pad, radius, label, labelKern, value, ring, ringW, gap, minW: CGFloat; let maxPerRow: Int }
let tileQuiet = TileStyle(pad: 8, radius: 10, label: 8, labelKern: 0.3, value: 16, ring: 0, ringW: 0, gap: 6, minW: 60, maxPerRow: 4)
let tileCompact = TileStyle(pad: 11, radius: 12, label: 9.5, labelKern: 0.8, value: 22, ring: 0, ringW: 0, gap: 8, minW: 78, maxPerRow: 4)
let tileRegular = TileStyle(pad: 14, radius: 14, label: 10, labelKern: 1, value: 30, ring: 34, ringW: 4, gap: 10, minW: 104, maxPerRow: 4)
let tileLarge = TileStyle(pad: 20, radius: 20, label: 12, labelKern: 1.3, value: 54, ring: 58, ringW: 6, gap: 14, minW: 190, maxPerRow: 4)

// Big-number tiles: the hard numbers, unmissable.
final class Tiles: Flip {
    let s: TileStyle, glass: Bool
    var perRow = 1, tileH: CGFloat = 0, anyBar = false
    init(_ s: TileStyle, glass: Bool = false) { self.s = s; self.glass = glass; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    func tileW(_ n: Int, _ w: CGFloat) -> CGFloat { (w - CGFloat(n - 1) * s.gap) / CGFloat(n) }
    func useRing(_ tw: CGFloat) -> Bool { s.ring > 0 && tw - 2 * s.pad >= s.ring + 72 }
    func labelAttr(_ st: Stat) -> NSMutableAttributedString { caps(st.label, s.label, ink3, kern: s.labelKern) }
    func labelW(_ tw: CGFloat) -> CGFloat { tw - 2 * s.pad - (useRing(tw) ? s.ring + 8 : 0) }
    func valueAttr(_ st: Stat, _ size: CGFloat) -> NSMutableAttributedString {
        let a = styled(st.big, size, .bold, ink1, kern: -size * 0.035, mono: true)
        if !st.small.isEmpty { a.append(styled(st.small, max(9, size * 0.46), .semibold, ink3, kern: 0)) }
        return a
    }
    func fittedValue(_ st: Stat, _ w: CGFloat) -> NSMutableAttributedString {
        var size = s.value, a = valueAttr(st, size)
        while a.size().width > w && size > 9 { size -= 1; a = valueAttr(st, size) }
        return a
    }

    // Lays out for width w; returns the height.
    func fit(_ w: CGFloat) -> CGFloat {
        guard !stats.isEmpty else { return 0 }
        var n = min(stats.count, s.maxPerRow)
        let word = stats.flatMap { $0.label.split(separator: " ") }.map { caps(String($0), s.label, ink3, kern: s.labelKern).size().width }.max() ?? 0
        while n > 1 && (tileW(n, w) < s.minW || labelW(tileW(n, w)) < word + 2) { n -= 1 }
        let rows = Int(ceil(Double(stats.count) / Double(n)))
        perRow = Int(ceil(Double(stats.count) / Double(rows)))  // balance: 4 → 2+2, not 3+1
        let tw = tileW(perRow, w)
        let one = measure(caps("A", s.label, ink3), 100), two = measure(caps("A\nA", s.label, ink3), 100)
        let lh = stats.map { min(measure(labelAttr($0), labelW(tw)), two) }.max() ?? one
        let vh = ceil(valueAttr(stats[0], s.value).size().height)
        anyBar = stats.contains { $0.frac != nil } && !useRing(tw)
        tileH = max(s.pad + lh + s.pad * 0.5 + vh + (anyBar ? 12 : 0) + s.pad * 0.8, useRing(tw) ? s.ring + 2 * s.pad : 0)
        return CGFloat(rows) * tileH + CGFloat(rows - 1) * s.gap
    }

    override func draw(_ dirty: NSRect) {
        let rows = Int(ceil(Double(stats.count) / Double(perRow)))
        for (i, st) in stats.enumerated() {
            let r = i / perRow, c = i % perRow
            let inRow = r == rows - 1 ? stats.count - r * perRow : perRow
            let tw = tileW(inRow, bounds.width)
            let rect = NSRect(x: CGFloat(c) * (tw + s.gap), y: CGFloat(r) * (tileH + s.gap), width: tw, height: tileH)
            let p = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: s.radius, yRadius: s.radius)
            (glass ? NSColor(white: 0, alpha: 0.38) : NSColor(white: 1, alpha: 0.045)).setFill(); p.fill()
            NSColor(white: 1, alpha: glass ? 0.16 : 0.08).setStroke(); p.lineWidth = 1; p.stroke()

            let ring = st.frac != nil && useRing(tw)
            let done = (st.frac ?? 0) >= 1
            let lw = labelW(tw)
            labelAttr(st).draw(with: NSRect(x: rect.minX + s.pad, y: rect.minY + s.pad, width: lw, height: measure(caps("A\nA", s.label, ink3), 100)),
                               options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
            let bar = st.frac != nil && !ring
            let v = fittedValue(st, tw - 2 * s.pad)
            let base = rect.maxY - s.pad * 0.8 - (anyBar ? 12 : 0) + font(s.value, .bold, mono: true).descender
            let vf = v.attribute(.font, at: 0, effectiveRange: nil) as! NSFont
            v.draw(at: NSPoint(x: rect.minX + s.pad - 1, y: base - vf.ascender))
            let col = done ? mint : accent
            if bar, let f = st.frac {
                let track = NSRect(x: rect.minX + s.pad, y: rect.maxY - s.pad * 0.8 - 4, width: tw - 2 * s.pad, height: 4)
                NSColor(white: 1, alpha: 0.12).setFill(); NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
                var fr = track; fr.size.width = max(4, track.width * CGFloat(min(1, max(0, f))))
                col.setFill(); NSBezierPath(roundedRect: fr, xRadius: 2, yRadius: 2).fill()
            }
            if ring, let f = st.frac {
                let ctr = NSPoint(x: rect.maxX - s.pad - s.ring / 2, y: rect.minY + s.pad + s.ring / 2), rad = (s.ring - s.ringW) / 2
                let t = NSBezierPath(); t.appendArc(withCenter: ctr, radius: rad, startAngle: 0, endAngle: 360)
                t.lineWidth = s.ringW; NSColor(white: 1, alpha: 0.12).setStroke(); t.stroke()
                let a = NSBezierPath()  // flipped view: 270° is the top, increasing angles run clockwise on screen
                a.appendArc(withCenter: ctr, radius: rad, startAngle: 270, endAngle: 270 + 360 * CGFloat(min(1, max(0.001, f))), clockwise: false)
                a.lineWidth = s.ringW; a.lineCapStyle = .round; col.setStroke(); a.stroke()
                let pct = styled("\(Int((f * 100).rounded()))%", s.ring * 0.24, .semibold, ink2, align: .center, mono: true)
                let ph = pct.size().height
                pct.draw(with: NSRect(x: ctr.x - s.ring / 2, y: ctr.y - ph / 2, width: s.ring, height: ph), options: [.usesLineFragmentOrigin])
            }
        }
    }
}

// Card surface: deep graphite, an accent glow bleeding in from the top-left, hairline edge.
final class CardBG: Flip {
    let radius: CGFloat, glow: CGFloat, border: NSColor
    init(radius: CGFloat, glow: CGFloat, border: NSColor) { self.radius = radius; self.glow = glow; self.border = border; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) {
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        NSGradient(colors: [rgb(0.115, 0.115, 0.135, 0.93), rgb(0.065, 0.065, 0.08, 0.95)])!.draw(in: p, angle: 90)
        NSGraphicsContext.saveGraphicsState()
        p.addClip()
        let c = NSPoint(x: bounds.width * 0.08, y: -bounds.height * 0.1)
        NSGradient(starting: accent.withAlphaComponent(glow), ending: accent.withAlphaComponent(0))!
            .draw(fromCenter: c, radius: 0, toCenter: c, radius: max(bounds.width, bounds.height) * 0.85, options: [])
        NSColor(white: 1, alpha: 0.09).setFill(); NSRect(x: radius, y: 1, width: bounds.width - 2 * radius, height: 1).fill()
        NSGraphicsContext.restoreGraphicsState()
        border.setStroke(); p.lineWidth = 1; p.stroke()
    }
}

final class Pill: NSButton {
    var fill = NSColor.white, inkColor = NSColor.black
    override var isFlipped: Bool { true }
    override func draw(_ r: NSRect) {
        let p = NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12)
        (isHighlighted ? fill.blended(withFraction: 0.18, of: .black)! : fill).setFill(); p.fill()
        let t = styled(title, 15, .semibold, inkColor, kern: -0.1, align: .center)
        let th = measure(t, bounds.width)
        t.draw(with: NSRect(x: 0, y: (bounds.height - th) / 2, width: bounds.width, height: th), options: [.usesLineFragmentOrigin])
        let k = styled("return ↵", 11, .semibold, inkColor.withAlphaComponent(0.45), kern: 0.4, align: .right)
        let kh = measure(k, 100)
        k.draw(with: NSRect(x: bounds.width - 116, y: (bounds.height - kh) / 2, width: 100, height: kh), options: [.usesLineFragmentOrigin])
    }
}

func roundedMask(_ r: CGFloat) -> NSImage {
    let e = 2 * r + 1
    let img = NSImage(size: NSSize(width: e, height: e), flipped: false) { rect in
        NSColor.black.setFill(); NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill(); return true
    }
    img.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r); img.resizingMode = .stretch
    return img
}

class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: toast / alert / quiet card

class EdgeView: NSView {
    var color = NSColor.systemRed
    override func draw(_ r: NSRect) {
        let t: CGFloat = 120, w = bounds.width, h = bounds.height
        let g = NSGradient(colors: [color.withAlphaComponent(0.5), color.withAlphaComponent(0.12), color.withAlphaComponent(0)],
                           atLocations: [0, 0.35, 1], colorSpace: .sRGB)!
        g.draw(in: NSRect(x: 0, y: 0, width: w, height: t), angle: 90)
        g.draw(in: NSRect(x: 0, y: h - t, width: w, height: t), angle: 270)
        g.draw(in: NSRect(x: 0, y: 0, width: t, height: h), angle: 0)
        g.draw(in: NSRect(x: w - t, y: 0, width: t, height: h), angle: 180)
        color.withAlphaComponent(0.85).setStroke()
        let p = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5)); p.lineWidth = 3; p.stroke()
    }
}

enum Kind { case toast, alert, quiet }

class Card: NSObject {
    let kind: Kind
    var win: NSWindow!
    var edges: [NSWindow] = []
    var closing = false
    init(_ k: Kind) { kind = k }

    func show() {
        let q = kind == .quiet, al = kind == .alert
        let w: CGFloat = q ? 320 : al ? 548 : 400
        let pad: CGFloat = q ? 14 : al ? 30 : 20
        let radius: CGFloat = q ? 14 : al ? 24 : 18
        let icon: CGFloat = q ? 20 : al ? 32 : 26
        let tSize: CGFloat = q ? 14 : al ? 30 : 18
        let bSize: CGFloat = q ? 12 : al ? 15.5 : 13.5
        let iw = w - 2 * pad
        let tone = q ? accent.withAlphaComponent(0.85) : accent

        let bg = CardBG(radius: radius, glow: q ? 0.07 : sev == .red ? 0.26 : sev == .warn ? 0.18 : 0.14,
                        border: sev == .red && !q ? accent.withAlphaComponent(0.42) : NSColor(white: 1, alpha: 0.11))
        var y = pad

        // header: icon, eyebrow, strike meter or time
        let g = Glyph(symbol, tone); g.frame = NSRect(x: pad, y: y, width: icon, height: icon)
        let eb = Text(caps(eyebrowText, q ? 9 : al ? 11 : 10, sev == .calm ? ink3 : tone, kern: q ? 1 : 1.6))
        let ebh = eb.fit(300)
        eb.frame = NSRect(x: pad + icon + (q ? 8 : 11), y: y + (icon - ebh) / 2, width: iw - icon - 100, height: ebh)
        bg.addSubview(g); bg.addSubview(eb)
        if strikes > 0 && !q {
            let seg: CGFloat = al ? 20 : 16, sw = Segments.width(seg)
            let s = Segments(); s.frame = NSRect(x: w - pad - sw, y: y + icon / 2 - 2, width: sw, height: 4); bg.addSubview(s)
        } else {
            let tm = Text(styled(clock("HH:mm"), q ? 10 : 11.5, .medium, ink3, align: .right, mono: true))
            let th = tm.fit(80); tm.frame = NSRect(x: w - pad - 80, y: y + (icon - th) / 2, width: 80, height: th); bg.addSubview(tm)
        }
        y += icon + (q ? 10 : al ? 22 : 14)

        let t = Text(styled(title, tSize, al ? .bold : .semibold, ink1, kern: -tSize * (al ? 0.025 : 0.015), line: al ? 0.98 : 1))
        let th = t.fit(iw); t.frame = NSRect(x: pad, y: y, width: iw, height: th); bg.addSubview(t)
        y += th

        if !msg.isEmpty {
            y += q ? 4 : al ? 10 : 6
            let ba = styled(msg, bSize, .regular, q ? ink2 : NSColor(white: 1, alpha: 0.74), kern: 0, line: 1.18)
            var bh = measure(ba, iw)
            if q { bh = min(bh, measure(styled("A\nA\nA", bSize, .regular, ink2, line: 1.18), iw)) }  // quiet: 3 lines max
            let b = Text(ba); b.frame = NSRect(x: pad, y: y, width: iw, height: bh); bg.addSubview(b)
            y += bh
        }

        if !stats.isEmpty {
            y += q ? 10 : al ? 22 : 14
            let tl = Tiles(q ? tileQuiet : al ? tileRegular : tileCompact)
            let h = tl.fit(iw); tl.frame = NSRect(x: pad, y: y, width: iw, height: h); bg.addSubview(tl)
            y += h
        }

        if al {
            y += 24
            let b = Pill(title: strikes > 0 ? "On it" : "Let's go", target: self, action: #selector(close))
            b.isBordered = false; b.keyEquivalent = "\r"
            b.fill = sev == .red ? accent : sev == .warn ? accent : ink1
            b.inkColor = sev == .red ? .white : rgb(0.08, 0.06, 0.04)
            b.frame = NSRect(x: pad, y: y, width: iw, height: 46); bg.addSubview(b)
            y += 46
        }
        y += pad
        if kind == .toast { y += 8 }
        let h = y
        bg.frame = NSRect(x: 0, y: 0, width: w, height: h)

        // countdown hairline along the bottom (toast)
        let secs = Double(arg("secs", q ? "12" : al ? "600" : "90")) ?? 90
        var timer: Fill?
        if kind == .toast {
            let tr = Fill(NSColor(white: 1, alpha: 0.06), radius: 1); tr.frame = NSRect(x: pad, y: h - 12, width: iw, height: 2); bg.addSubview(tr)
            let f = Fill(tone.withAlphaComponent(0.7), radius: 1); f.frame = tr.frame; f.wantsLayer = true; bg.addSubview(f); timer = f
        }

        let fx = NSVisualEffectView(frame: bg.frame)
        fx.material = .hudWindow; fx.state = .active; fx.blendingMode = .behindWindow
        fx.appearance = NSAppearance(named: .vibrantDark); fx.maskImage = roundedMask(radius)
        fx.addSubview(bg)

        let sf = NSScreen.main!
        let frame = al ? NSRect(x: sf.frame.midX - w / 2, y: sf.frame.midY - h / 2 + 70, width: w, height: h)
                       : NSRect(x: sf.visibleFrame.maxX - w - 14, y: sf.visibleFrame.maxY - h - 14, width: w, height: h)
        if al {
            if strikes > 0 { showEdges() }
            win = KeyWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            win.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        } else {
            win = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            win.level = .statusBar
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            fx.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(close)))
        }
        win.isOpaque = false; win.backgroundColor = .clear; win.hasShadow = true
        win.appearance = NSAppearance(named: .darkAqua)
        win.contentView = fx

        // entrance: toast slides in from the right, alert rises and fades, quiet just fades
        win.alphaValue = 0
        win.setFrame(kind == .toast ? frame.offsetBy(dx: 36, dy: 0) : al ? frame.offsetBy(dx: 0, dy: -14) : frame, display: false)
        if al { win.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) } else { win.orderFrontRegardless() }
        NSAnimationContext.runAnimationGroup { c in
            c.duration = q ? 0.45 : 0.32
            c.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            win.animator().alphaValue = q ? 0.94 : 1
            win.animator().setFrame(frame, display: true)
        }
        if let f = timer {
            var end = f.frame; end.size.width = 0
            NSAnimationContext.runAnimationGroup { c in c.duration = secs; c.timingFunction = CAMediaTimingFunction(name: .linear); f.animator().frame = end }
        }
        if kind == .toast && strikes > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { self.wiggle() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + secs) { self.close() }
    }

    func showEdges() {
        for screen in NSScreen.screens {
            let e = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            e.level = .statusBar
            e.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            e.isOpaque = false; e.backgroundColor = .clear; e.ignoresMouseEvents = true
            let v = EdgeView(frame: NSRect(origin: .zero, size: screen.frame.size)); v.color = accent
            e.contentView = v
            e.alphaValue = 0
            e.orderFrontRegardless()
            edges.append(e)
        }
        pulse(6)
    }

    func pulse(_ n: Int) {
        guard n > 0 else { NSAnimationContext.runAnimationGroup { c in c.duration = 0.6; edges.forEach { $0.animator().alphaValue = 0.45 } }; return }
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.38; c.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            edges.forEach { $0.animator().alphaValue = n % 2 == 0 ? 0.2 : 1 }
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
let mirror: CGImage? = {
    let path = arg("image")
    guard !path.isEmpty, let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
    let px = (NSScreen.screens.map { max($0.frame.width, $0.frame.height) * $0.backingScaleFactor }.max() ?? 3000) * 1.12
    let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                              kCGImageSourceThumbnailMaxPixelSize: px, kCGImageSourceShouldCacheImmediately: true]
    return CGImageSourceCreateThumbnailAtIndex(src, 0, o as CFDictionary)
}()

// "beach-house-01.jpg" → "Beach House"
let mirrorCaption: String = {
    var n = URL(fileURLWithPath: arg("image")).deletingPathExtension().lastPathComponent
    if let r = n.range(of: #"-\d{1,2}$"#, options: .regularExpression) { n.removeSubrange(r) }
    return n.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
}()

final class ImageFill: NSView {
    let img: CGImage
    init(_ i: CGImage) { img = i; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let iw = CGFloat(img.width), ih = CGFloat(img.height), s = max(bounds.width / iw, bounds.height / ih)
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: (bounds.width - iw * s) / 2, y: (bounds.height - ih * s) / 2, width: iw * s, height: ih * s))
    }
}

// Film grade over the photo: heavy floor for the type, a left-side falloff, a soft vignette.
final class Shade: NSView {
    override func draw(_ r: NSRect) {
        let b = bounds
        NSGradient(colors: [NSColor(white: 0, alpha: 0.95), NSColor(white: 0, alpha: 0.78), NSColor(white: 0, alpha: 0.32),
                            NSColor(white: 0, alpha: 0.06), NSColor(white: 0, alpha: 0.28)],
                   atLocations: [0, 0.3, 0.56, 0.8, 1], colorSpace: .sRGB)!.draw(in: b, angle: 90)
        NSGradient(colors: [NSColor(white: 0, alpha: 0.55), NSColor(white: 0, alpha: 0)], atLocations: [0, 1], colorSpace: .sRGB)!
            .draw(in: NSRect(x: 0, y: 0, width: b.width * 0.72, height: b.height), angle: 0)
        let c = NSPoint(x: b.midX, y: b.midY)
        NSGradient(colors: [NSColor(white: 0, alpha: 0), NSColor(white: 0, alpha: 0.42)], atLocations: [0.55, 1], colorSpace: .sRGB)!
            .draw(fromCenter: c, radius: 0, toCenter: c, radius: hypot(b.width, b.height) / 2, options: [])
    }
}

// No photo: near-black with the red bleeding in from the top-left.
final class Backdrop: NSView {
    override func draw(_ r: NSRect) {
        let b = bounds
        rgb(0.035, 0.028, 0.032).setFill(); b.fill()
        let c1 = NSPoint(x: b.width * 0.12, y: b.height * 1.02)
        NSGradient(starting: accent.withAlphaComponent(0.34), ending: accent.withAlphaComponent(0))!
            .draw(fromCenter: c1, radius: 0, toCenter: c1, radius: b.width * 0.7, options: [])
        let c2 = NSPoint(x: b.width * 0.95, y: -b.height * 0.1)
        NSGradient(starting: accent.withAlphaComponent(0.12), ending: accent.withAlphaComponent(0))!
            .draw(fromCenter: c2, radius: 0, toCenter: c2, radius: b.width * 0.55, options: [])
        let c = NSPoint(x: b.midX, y: b.midY)
        NSGradient(colors: [NSColor(white: 0, alpha: 0), NSColor(white: 0, alpha: 0.5)], atLocations: [0.5, 1], colorSpace: .sRGB)!
            .draw(fromCenter: c, radius: 0, toCenter: c, radius: hypot(b.width, b.height) / 2, options: [])
    }
}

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
    var eyebrow = eyebrowText
    var onDone: ((String) -> Void)?
    var visible: Bool { !wins.isEmpty }

    func show(wait: Int, ttl: String, body: String, prompt: String) {
        remaining = wait
        let cinema = mirror != nil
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
            root.layer?.backgroundColor = NSColor.black.cgColor
            root.layer?.masksToBounds = true

            var lb: CGFloat = 0
            if let img = mirror {
                let iv = ImageFill(img); iv.frame = root.bounds; iv.wantsLayer = true
                iv.layerContentsRedrawPolicy = .onSetNeedsDisplay; iv.layerContentsPlacement = .scaleProportionallyToFill
                root.addSubview(iv)
                let sh = Shade(frame: root.bounds); root.addSubview(sh)
                // letterbox: the film frame, with slate-style captions
                lb = round(H * 0.065)
                let top = Fill(.black); top.frame = NSRect(x: 0, y: 0, width: W, height: lb)
                let bot = Fill(.black); bot.frame = NSRect(x: 0, y: H - lb, width: W, height: lb)
                [top, bot].forEach { root.addSubview($0) }
                let mx = max(56, round(W * 0.075)), cs: CGFloat = 11
                let ch = measure(caps("A", cs, ink3), 100)
                func slate(_ s: String, _ yy: CGFloat, right: Bool, _ c: NSColor = ink3) {
                    let t = Text(caps(s, cs, c, kern: 2.4, align: right ? .right : .left))
                    t.frame = NSRect(x: mx, y: yy + (lb - ch) / 2, width: W - 2 * mx, height: ch); root.addSubview(t)
                }
                slate("The mirror", 0, right: false)
                slate(mirrorCaption, 0, right: true)
                slate(clock("EEE d MMM  ·  HH:mm"), H - lb, right: false)
                slate("Earned, not scrolled.", H - lb, right: true, NSColor(white: 1, alpha: 0.6))
                if !snapping {  // slow push-in
                    let end = root.bounds.insetBy(dx: -W * 0.05, dy: -H * 0.05)
                    DispatchQueue.main.async {
                        NSAnimationContext.runAnimationGroup { c in c.duration = 60; c.timingFunction = CAMediaTimingFunction(name: .easeOut); iv.animator().frame = end }
                    }
                }
            } else {
                let bd = Backdrop(frame: root.bounds); root.addSubview(bd)
            }

            let x0: CGFloat = cinema ? max(56, round(W * 0.075)) : max(64, round((W - 1040) / 2))
            let cw: CGFloat = cinema ? min(1060, W * 0.66) : min(1040, W - 2 * x0)
            let titleSize = min(92, max(46, round(W * 0.05)))
            var items: [(NSView, CGFloat, CGFloat, CGFloat)] = []  // view, gap before, height, width

            // eyebrow row
            let row = Flip()
            var ex: CGFloat = 0
            if !cinema {
                let g = Glyph(symbol, accent); g.frame = NSRect(x: 0, y: 0, width: 34, height: 34); row.addSubview(g); ex = 48
            }
            let ebA = caps(cinema && strikes == 0 ? "The mirror" : eyebrow, 13, accent, kern: 2.6)
            let ebW = ceil(ebA.size().width) + 4, ebH = measure(ebA, 2000)
            let eb = Text(ebA); eb.frame = NSRect(x: ex, y: (34 - ebH) / 2, width: ebW, height: ebH); row.addSubview(eb)
            if strikes > 0 {
                let sw = Segments.width(26)
                let s = Segments(); s.frame = NSRect(x: ex + ebW + 16, y: 15, width: sw, height: 4); row.addSubview(s)
            }
            items.append((row, 0, 34, cw))

            let tA = styled(ttl, titleSize, .heavy, .white, kern: -titleSize * 0.032, line: 0.94, shadow: cinema)
            let tw = min(cw, titleSize * 13)
            items.append((Text(tA), 20, measure(tA, tw) + 4, tw))

            if !body.isEmpty {
                let bs = min(25, max(19, round(W * 0.0135)))
                let bA = styled(body, bs, .regular, NSColor(white: 1, alpha: 0.80), line: 1.25, shadow: cinema)
                let bw = min(cw, 820)
                items.append((Text(bA), 18, measure(bA, bw), bw))
            }

            if !stats.isEmpty {
                let tl = Tiles(tileLarge, glass: cinema)
                let tw = min(cw, 1000)
                items.append((tl, 40, tl.fit(tw), tw))
            }

            let aw = min(cw, 760), ah: CGFloat = 92
            let act = Flip()
            items.append((act, 44, ah, aw))

            let total = items.reduce(0) { $0 + $1.1 + $1.2 }
            var y = cinema ? max(lb + 48, H - lb - 60 - total) : max(48, round((H - total) / 2 - H * 0.02))
            for (v, gap, h, width) in items {
                y += gap
                v.frame = NSRect(x: x0, y: y, width: width, height: h)
                root.addSubview(v)
                y += h
            }

            if i == 0 {
                // locked phase: "Sit with it." + seconds + a draining bar
                lockNote = Text(styled("Sit with it.", 19, .medium, NSColor(white: 1, alpha: 0.7)))
                lockNote.frame = NSRect(x: 0, y: 0, width: aw / 2, height: 26)
                countdown = Text(styled("", 19, .semibold, .white, align: .right, mono: true))
                countdown.frame = NSRect(x: aw / 2, y: 0, width: aw / 2, height: 26)
                barTrack = Fill(NSColor(white: 1, alpha: 0.13), radius: 1.5); barTrack.frame = NSRect(x: 0, y: 40, width: aw, height: 3)
                bar = Fill(accent, radius: 1.5); bar.frame = barTrack.frame; bar.wantsLayer = true
                // open phase: the commitment line
                field = NSTextField(frame: NSRect(x: -2, y: 0, width: aw + 4, height: 44))
                field.font = font(28, .medium)
                field.textColor = .white
                field.isBordered = false; field.isBezeled = false; field.drawsBackground = false
                field.focusRingType = .none
                field.placeholderAttributedString = styled(prompt, 28, .medium, NSColor(white: 1, alpha: 0.32))
                field.delegate = self
                underline = Fill(accent.withAlphaComponent(0.9), radius: 1); underline.frame = NSRect(x: 0, y: 50, width: aw, height: 2)
                hint = Text(styled("Return to commit  ·  at least 3 words", 13, .medium, ink3))
                hint.frame = NSRect(x: 0, y: 64, width: aw, height: 20)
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
            NSAnimationContext.runAnimationGroup { c in c.duration = 0.5; w.animator().alphaValue = 1 }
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
            countdown.attr = styled("\(remaining)s", 19, .semibold, .white, align: .right, mono: true)
            remaining -= 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.tick() }
        } else {
            [lockNote, countdown, barTrack, bar].forEach { $0?.isHidden = true }
            [field, underline, hint].forEach { $0?.isHidden = false }
            wins.first?.makeFirstResponder(field)
            (field.currentEditor() as? NSTextView)?.insertionPointColor = accent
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
            hint.attr = styled("Real sentence. What exactly are you doing next?", 13, .semibold, accent)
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
    o.eyebrow = "Jailed  ·  \(jailed) until \(untilText)"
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
