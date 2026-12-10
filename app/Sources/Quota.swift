// Индикатор лимитов: читает кэш Node-сборщика (~/Library/Caches/touchbar-layers/quota.json).
// Правила те же, что в lib/quota-core.mjs: цвет по остатку, ~ и серый для устаревших,
// N/A если данных нет. Никогда не показываем 100% вместо отсутствия данных.

import AppKit

struct QuotaWindow: Decodable {
    let id: String
    let label: String
    let minutes: Double?
    let remainingPercent: Double
    let resetsAt: String?
}

struct QuotaProvider: Decodable {
    let windows: [QuotaWindow]?
    let fetchedAt: String?
    let error: String?
}

struct QuotaCache: Decodable {
    let providers: [String: QuotaProvider]?
}

enum QuotaLogic {
    // Устаревшими считаем только данные старше 30 минут. Разовая ошибка опроса не красит плитку в серый:
    // показываем последнее известное значение, пока оно не слишком старое (просьба владельца, 2026-12-09).
    static let staleAfter: TimeInterval = 30 * 60

    static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    static let isoPlain = ISO8601DateFormatter()
    static func date(_ s: String?) -> Date? { s.flatMap { iso.date(from: $0) ?? isoPlain.date(from: $0) } }

    static func load() -> QuotaCache? {
        guard let d = try? Data(contentsOf: Paths.quota) else { return nil }
        return try? JSONDecoder().decode(QuotaCache.self, from: d)
    }

    static func isStale(_ p: QuotaProvider?, now: Date = Date()) -> Bool {
        guard let p, let w = p.windows, !w.isEmpty, let f = date(p.fetchedAt) else { return true }
        return now.timeIntervalSince(f) > staleAfter
    }

    // Пороги из ТЗ: >60 зелёный, 30–60 жёлтый, 10–30 оранжевый, <10 красный.
    static func color(remaining r: Double?) -> NSColor {
        guard let r else { return .systemGray }
        if r > 60 { return .systemGreen }
        if r >= 30 { return .systemYellow }
        if r >= 10 { return .systemOrange }
        return .systemRed
    }

    static func duration(_ t: TimeInterval?) -> String {
        guard let t else { return "—" }
        var minutes = max(0, Int((t / 60).rounded(.up)))
        if minutes >= 1440 { minutes -= minutes % 60 } // days and hours only
        return Duration.seconds(minutes * 60).formatted(.units(allowed: [.days, .hours, .minutes], width: .narrow).locale(Language.locale))
    }

    // "5h", or "Opus 7d" when the limit covers one model: the length is always the last word.
    static func label(_ w: QuotaWindow) -> String {
        guard let m = w.minutes else { return w.label }
        return (w.label.split(separator: " ").dropLast().map(String.init) + [duration(m * 60)]).joined(separator: " ")
    }
}

// Полоска остатка.
final class BarView: NSView {
    var fraction: CGFloat = 0 { didSet { if oldValue != fraction { needsDisplay = true } } }
    var fill: NSColor = .systemGreen { didSet { if oldValue != fill { needsDisplay = true } } }

    override var intrinsicContentSize: NSSize { NSSize(width: 44, height: 6) }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0, dy: (bounds.height - 6) / 2)
        NSColor(white: 1, alpha: 0.16).setFill()
        NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
        var f = r
        f.size.width = max(0, min(1, fraction)) * r.width
        if f.width > 0 {
            fill.setFill()
            NSBezierPath(roundedRect: f, xRadius: 3, yRadius: 3).fill()
        }
    }
}

// Одно окно лимита: «7d  23%  ▬▬▬  1d 15h».
final class WindowView: NSStackView {
    let label = NSTextField(labelWithString: "")
    let percent = NSTextField(labelWithString: "")
    let bar = BarView()
    let reset = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 5
        alignment = .centerY
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = NSColor(white: 1, alpha: 0.55)
        percent.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
        reset.font = .monospacedDigitSystemFont(ofSize: 14, weight: .regular)
        reset.textColor = NSColor(white: 1, alpha: 0.6)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.widthAnchor.constraint(equalToConstant: 44).isActive = true
        bar.heightAnchor.constraint(equalToConstant: 20).isActive = true
        [label, percent, bar, reset].forEach { addArrangedSubview($0) }
    }
    required init?(coder: NSCoder) { fatalError() }

    func setIfChanged(_ f: NSTextField, _ s: String) { if f.stringValue != s { f.stringValue = s } }

    func update(_ w: QuotaWindow, stale: Bool, now: Date) {
        let resetAt = QuotaLogic.date(w.resetsAt)
        let expired = resetAt.map { $0 <= now } ?? false
        let dim = stale || expired
        let c = dim ? NSColor.systemGray : QuotaLogic.color(remaining: w.remainingPercent)
        setIfChanged(label, QuotaLogic.label(w))
        setIfChanged(percent, "\(dim ? "~" : "")\(Int(w.remainingPercent.rounded()))%")
        if percent.textColor != c { percent.textColor = c }
        bar.fraction = CGFloat(w.remainingPercent / 100)
        bar.fill = c
        setIfChanged(reset, expired ? "—" : QuotaLogic.duration(resetAt.map { $0.timeIntervalSince(now) }))
    }
}

// Все окна одного провайдера. Обновляется на месте, без пересоздания: без мерцания.
final class QuotaView: NSStackView {
    let provider: String
    private var rows: [WindowView] = []
    private let na = NSTextField(labelWithString: tr("N/A"))

    init(provider: String) {
        self.provider = provider
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 14
        alignment = .centerY
        na.font = .systemFont(ofSize: 15, weight: .semibold)
        na.textColor = .systemGray
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(_ cache: QuotaCache?, now: Date = Date()) {
        let p = cache?.providers?[provider]
        let wins = p?.windows ?? []
        if wins.isEmpty {
            if rows.count > 0 || na.superview == nil {
                rows.forEach { $0.removeFromSuperview() }
                rows = []
                addArrangedSubview(na)
            }
            return
        }
        if na.superview != nil { na.removeFromSuperview() }
        while rows.count < wins.count { let r = WindowView(); rows.append(r); addArrangedSubview(r) }
        while rows.count > wins.count { rows.removeLast().removeFromSuperview() }
        let stale = QuotaLogic.isStale(p, now: now)
        for (r, w) in zip(rows, wins) { r.update(w, stale: stale, now: now) }
    }
}

// A tool whose usage the AI layer can show. Adding a tool is one line here.
struct Tool {
    let id: String      // provider key in quota.json
    let name: String    // a brand, not translated
    let apps: [String]  // candidate app paths, first installed one wins

    static let all = [
        Tool(id: "claude", name: "Claude", apps: ["/Applications/Claude.app"]),
        Tool(id: "codex", name: "Codex", apps: ["/Applications/Codex.app", "/Applications/ChatGPT.app"]),
        Tool(id: "cursor", name: "Cursor", apps: ["/Applications/Cursor.app"]),
    ]
}

// The AI layer: the tools that are available, one with its usage, or only icons with one usage opened.
// Updated in place; the stack is rebuilt only when what it shows changes.
final class ToolsView: NSStackView {
    private final class Entry {
        let tool: Tool
        var app: String?
        let image = NSImageView()
        let quota: QuotaView
        var icon: TapView?
        var usage: TapView?
        init(_ tool: Tool) { self.tool = tool; quota = QuotaView(provider: tool.id) }
        func open() { if let app { Actions.run(ActionConfig(action: "launchApp", app: app, url: nil, profile: nil)) } }
    }

    private let entries = Tool.all.map(Entry.init)
    private let none = QuotaView(provider: "")
    private var selected: String?
    private var single = false
    private var cache: QuotaCache?

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 6
        alignment = .centerY
        for e in entries {
            e.image.imageScaling = .scaleProportionallyUpOrDown
            e.image.translatesAutoresizingMaskIntoConstraints = false
            e.image.widthAnchor.constraint(equalToConstant: 36).isActive = true
            e.image.heightAnchor.constraint(equalToConstant: 30).isActive = true
            let refresh = ActionConfig(action: "refreshQuota", app: nil, url: nil, profile: nil)
            e.icon = TapView(content: e.image, run: { [weak self, weak e] in
                guard let self, let e else { return }
                if self.single {
                    e.open()
                } else {
                    self.selected = self.selected == e.tool.id ? nil : e.tool.id
                    self.update(self.cache)
                }
            }, runLong: nil)
            e.usage = TapView(content: e.quota, run: { [weak e] in e?.open() }, runLong: { Actions.run(refresh) })
            e.icon?.setAccessibilityElement(true)
            e.icon?.setAccessibilityRole(.button)
            e.icon?.setAccessibilityLabel(e.tool.name)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(_ cache: QuotaCache?, now: Date = Date()) {
        self.cache = cache
        for e in entries {
            let path = e.tool.apps.first { FileManager.default.fileExists(atPath: $0) }
            if e.image.image == nil || path != e.app {
                e.image.image = path.map { NSWorkspace.shared.icon(forFile: URL(fileURLWithPath: $0).resolvingSymlinksInPath().path) }
                    ?? NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
            }
            e.app = path
        }
        let live = entries.filter { e in
            let p = cache?.providers?[e.tool.id]
            return !(p?.windows ?? []).isEmpty && p?.error?.hasSuffix("_not_found") != true
        }
        let shown = live.isEmpty ? entries.filter { $0.app != nil && ($0.tool.id != "cursor" || Cursor.connected) } : live
        if shown.count < 2 || !shown.contains(where: { $0.tool.id == selected }) { selected = nil }
        single = shown.count == 1
        var views: [NSView] = []
        for e in shown {
            e.quota.update(live.isEmpty ? nil : cache, now: now)
            e.icon?.setAccessibilityExpanded(shown.count == 1 || e.tool.id == selected)
            views += [e.icon, shown.count == 1 || e.tool.id == selected ? e.usage : nil].compactMap { $0 }
        }
        if shown.isEmpty { none.update(nil); views = [none] }
        guard views != arrangedSubviews else { return }
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        views.forEach { addArrangedSubview($0) }
    }
}
