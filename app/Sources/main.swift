// TouchBar Layers — адаптер отрисовки Touch Bar.
// Рисует выбранный профиль поверх системного Touch Bar. Профиль Native убирает
// нашу панель, и Touch Bar возвращается системе и активному приложению.
//
// Профиль меняется извне: tbl-switch.sh пишет state.json и шлёт Darwin-уведомление
// com.touchbarlayers.profile-changed. Fn обрабатывает сама macOS (быстрые действия).

import AppKit
import notify

// Обёртка элемента: короткое и долгое нажатие из конфигурации.
final class TapView: NSView {
    let onTap: ActionConfig?
    let onLong: ActionConfig?

    init(content: NSView, onTap: ActionConfig?, onLong: ActionConfig?) {
        self.onTap = onTap
        self.onLong = onLong
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 30),
        ])
        if onTap != nil {
            let g = NSClickGestureRecognizer(target: self, action: #selector(tap))
            g.allowedTouchTypes = .direct
            addGestureRecognizer(g)
        }
        if onLong != nil {
            let g = NSPressGestureRecognizer(target: self, action: #selector(long(_:)))
            g.allowedTouchTypes = .direct
            g.minimumPressDuration = 0.6
            addGestureRecognizer(g)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc func tap() { Actions.run(onTap) }
    @objc func long(_ g: NSPressGestureRecognizer) { if g.state == .began { Actions.run(onLong) } }
}

// Number of sessions working right now, written by the collector (ai-quota.mjs) every 15 s.
enum Activity {
    static let file = Paths.quotaDir.appendingPathComponent("activity.json")
    static func load() -> [String: Int] {
        guard let d = try? Data(contentsOf: file),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        // Ignore counts the collector has not refreshed for a while (it may have stopped).
        if let at = o["updatedAt"] as? String, let t = QuotaLogic.date(at), Date().timeIntervalSince(t) > 10 * 60,
           (o["claude"] as? Int ?? 0) + (o["codex"] as? Int ?? 0) > 0 { return [:] }
        return ["claude": o["claude"] as? Int ?? 0, "codex": o["codex"] as? Int ?? 0]
    }
    // Titles of the live sessions per provider (already sorted by the collector).
    static func names() -> [String: [String]] {
        guard let d = try? Data(contentsOf: file),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let n = o["names"] as? [String: [String]] else { return [:] }
        return n
    }
    static let apps = ["claude": "/Applications/Claude.app", "codex": "/Applications/ChatGPT.app"]
    // Per-session progress summaries written by the collector (lib/progress.mjs).
    static func sessions(_ provider: String) -> [[String: Any]] {
        guard let d = try? Data(contentsOf: file),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let s = o["sessions"] as? [String: [[String: Any]]] else { return [] }
        return s[provider] ?? []
    }
    // Only live sessions are shown: nothing at all when none are working.
    static func text(_ n: Int?) -> String { (n ?? 0) > 0 ? "● \(n!) live" : "" }
    static func color(_ n: Int?) -> NSColor { (n ?? 0) > 0 ? .systemBlue : .systemGray }
}

// Expanded view: "● 2 live" next to a provider, empty when none are live.
// A button: tapping it opens the list of live session names for this provider.
final class SessionsView: NSButton {
    let provider: String
    var onTap: ((String) -> Void)?
    init(provider: String) {
        self.provider = provider
        super.init(frame: .zero)
        bezelStyle = .rounded
        target = self
        action = #selector(tapped)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc func tapped() { onTap?(provider) }
    func update(_ a: [String: Int]) {
        let n = a[provider]
        let s = Activity.text(n)
        isHidden = s.isEmpty
        attributedTitle = NSAttributedString(string: s, attributes: [
            .foregroundColor: Activity.color(n),
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
        ])
    }
}

// A session name in the list; tapping it opens that session's progress.
final class SessionButton: NSButton {
    let sid: String
    let onTap: (String) -> Void
    init(id: String, onTap: @escaping (String) -> Void) {
        sid = id
        self.onTap = onTap
        super.init(frame: .zero)
        isBordered = false
        target = self
        action = #selector(tapped)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc func tapped() { onTap(sid) }
}

// Control Strip button: two stacked lines (Claude over Codex) when collapsed, an ✕ when expanded.
// A plain NSButton only draws one line, so the second line was clipped.
final class TrayView: NSButton {
    let top = NSTextField(labelWithString: "")
    let bottom = NSTextField(labelWithString: "")
    let icon = NSImageView()
    var onTap: (() -> Void)?

    init() {
        super.init(frame: .zero)
        // A real NSButton: the Control Strip delivers taps to buttons, not to gesture recognizers.
        title = ""
        bezelStyle = .rounded
        target = self
        action = #selector(tap)
        for l in [top, bottom] {
            l.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
            l.alignment = .center
            l.lineBreakMode = .byClipping
        }
        let stack = NSStackView(views: [top, bottom])
        stack.orientation = .vertical
        stack.spacing = -1
        icon.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Collapse")
        icon.contentTintColor = .white
        for v in [stack, icon] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            NSLayoutConstraint.activate([v.centerXAnchor.constraint(equalTo: centerXAnchor), v.centerYAnchor.constraint(equalTo: centerYAnchor)])
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 64),
            heightAnchor.constraint(equalToConstant: 30),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    // The labels must not swallow touches meant for the button.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    @objc func tap() { onTap?() }

    func show(expanded: Bool, top t: NSAttributedString, bottom b: NSAttributedString) {
        icon.isHidden = !expanded
        top.isHidden = expanded; bottom.isHidden = expanded
        top.attributedStringValue = t
        bottom.attributedStringValue = b
    }
}

final class App: NSObject, NSApplicationDelegate, NSTouchBarDelegate {
    static let trayId = "com.touchbarlayers.tray"
    let notifyName = "com.touchbarlayers.profile-changed"
    let placement = Int(ProcessInfo.processInfo.environment["TBL_PLACEMENT"] ?? "") ?? 1

    var config = Config(defaultProfile: "a", profiles: [])
    var active = "a"
    var bar: NSTouchBar?
    var trayItem: NSCustomTouchBarItem?
    var statusItem: NSStatusItem?
    var notifyToken: Int32 = 0
    var quotaViews: [QuotaView] = []
    var sessionViews: [SessionsView] = []
    var valueViews: [ValueView] = []
    var clockViews: [ClockView] = []
    var vpnViews: [VPNView] = []
    var batteryViews: [BatteryView] = []
    var diskViews: [DiskView] = []
    var weatherIcons: [WeatherIconView] = []
    var fastTick: Timer?
    var location: LocationTracker?
    var quotaWatch: DispatchSourceFileSystemObject?
    var tick: Timer?
    // Starts collapsed: the standard Touch Bar stays usable until the Control Strip button is tapped.
    var expanded = false
    // When set, the expanded bar lists the live sessions of this provider instead of the limits.
    var sessionsFor: String?
    var sessionsLabel: NSTextField?
    // When set, the bar shows what this session (by id) is doing right now.
    var detailId: String?
    var lastDetail: [String: Any]?
    var listKey = ""

    func applicationDidFinishLaunching(_ n: Notification) {
        guard PrivateTB.available else { log("private Touch Bar API not available"); NSApp.terminate(nil); return }
        loadConfig()
        active = readState() ?? config.defaultProfile
        setupStatusItem()
        setupTray()

        notify_register_dispatch(notifyName, &notifyToken, DispatchQueue.main) { [weak self] _ in self?.reloadState() }
        // Open the live sessions list from a script: notifyutil -p com.touchbarlayers.show-sessions.claude (or .codex)
        for prov in ["claude", "codex"] {
            var t: Int32 = 0
            notify_register_dispatch("com.touchbarlayers.show-sessions.\(prov)", &t, DispatchQueue.main) { [weak self] _ in
                self?.expanded = true
                self?.showSessions(prov)
            }
            var t2: Int32 = 0
            notify_register_dispatch("com.touchbarlayers.show-session-detail.\(prov)", &t2, DispatchQueue.main) { [weak self] _ in
                guard let self, let first = Activity.sessions(prov).first?["id"] as? String else { return }
                self.expanded = true
                self.sessionsFor = prov
                self.showDetail(first)
            }
        }
        NotificationCenter.default.addObserver(forName: .tblSwitchProfile, object: nil, queue: .main) { [weak self] n in
            guard let self, let id = n.object as? String else { return }
            self.select(id)
        }

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(reapply), name: NSWorkspace.didWakeNotification, object: nil)
        // После сна сразу просим свежие данные, чтобы старые не успели посереть.
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Actions.run(ActionConfig(action: "refreshQuota", app: nil, url: nil, profile: nil))
            // The Claude check does not run while the Mac sleeps: run it as soon as the network is back.
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { self?.kickClaudeCheck(force: true) }
        }
        ws.addObserver(self, selector: #selector(reapply), name: NSWorkspace.screensDidWakeNotification, object: nil)
        ws.addObserver(self, selector: #selector(reapply), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)

        watchQuota()
        // Раз в 30 с пересчитываем «время до сброса» и устаревание (без перерисовки, если ничего не изменилось).
        tick = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refreshQuota(); self?.refreshMonitorData() }
        // Время, VPN, батарея — раз в 5 с.
        fastTick = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.refreshLocal() }
        restoreStandardFnKeys()
        if LocationTracker.enabledInSettings() { location = LocationTracker(); location?.start() }

        apply()
        log("started, profile=\(active)")
    }

    // MARK: конфиг и состояние

    func loadConfig() {
        do {
            config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: Paths.config))
        } catch {
            log("config load failed: \(error.localizedDescription); using built-in")
            config = Config(defaultProfile: "a", profiles: [
                ProfileConfig(id: "native", name: "Native", native: true, systemMode: "appWithControlStrip", items: nil),
            ])
        }
    }

    func profile(_ id: String) -> ProfileConfig? { config.profiles.first { $0.id == id } }

    func readState() -> String? {
        guard let d = try? Data(contentsOf: Paths.state),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let p = o["activeProfile"] as? String, profile(p) != nil else { return nil }
        return p
    }

    func writeState() {
        try? FileManager.default.createDirectory(at: Paths.support, withIntermediateDirectories: true)
        let o: [String: Any] = ["activeProfile": active, "restoreLastProfileOnStartup": true]
        if let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted]) {
            try? d.write(to: Paths.state, options: .atomic)
        }
    }

    func reloadState() {
        loadConfig()
        active = readState() ?? active
        expanded = profile(active)?.native != true
        sessionsFor = nil
        detailId = nil
        log("switch request -> \(active)")
        apply()
    }

    func select(_ id: String) {
        guard let p = profile(id) else { return }
        active = id
        expanded = p.native != true
        writeState()
        apply()
    }

    @objc func reapply() {
        log("reapply (\(active))")
        registerTray()
        apply()
    }

    // MARK: отрисовка

    func apply() {
        if let old = bar { PrivateTB.dismiss(old); bar = nil }
        quotaViews = []; sessionViews = []; sessionsLabel = nil; valueViews = []; clockViews = []; vpnViews = []; batteryViews = []; diskViews = []; weatherIcons = []
        updateStatusMenu()
        let p = profile(active)
        setSystemMode(p?.native == true ? (p?.systemMode ?? "appWithControlStrip") : "appWithControlStrip")
        // The Control Strip button stays visible so the panel can always be expanded again.
        PrivateTB.setControlStripPresence(App.trayId, true)
        updateTrayButton()
        // Collapsed: leave the standard Touch Bar (app area, suggestions, emoji, Control Strip) alone.
        guard let p, p.native != true, expanded else { return }
        let b = NSTouchBar()
        b.delegate = self
        // Тип flexibleSpace — системная гибкая распорка: разводит блоки по краям и центру.
        // Значки приложений, которых нет на этом Маке, пропускаем (стандартная раскладка общая для всех).
        let items: [NSTouchBarItem.Identifier] = (p.items ?? []).enumerated().compactMap { i, it in
            if it.type == "appIcon", let app = it.app, !FileManager.default.fileExists(atPath: app) { return nil }
            return it.type == "flexibleSpace" ? .flexibleSpace : NSTouchBarItem.Identifier("tbl.\(p.id).\(i)")
        }
        b.defaultItemIdentifiers = sessionsFor != nil ? [App.backId, App.sessIconId, App.sessListId] : [App.collapseId] + items
        bar = b
        PrivateTB.present(b, placement: placement, trayId: App.trayId)
    }

    // MARK: collapse / expand

    static let collapseId = NSTouchBarItem.Identifier("tbl.ctl.collapse")
    static let backId = NSTouchBarItem.Identifier("tbl.ctl.back")
    static let sessIconId = NSTouchBarItem.Identifier("tbl.ctl.sessicon")
    static let sessListId = NSTouchBarItem.Identifier("tbl.ctl.sesslist")

    func showSessions(_ provider: String) {
        log("sessions list for \(provider)")
        sessionsFor = provider
        detailId = nil
        apply()
    }

    @objc func backToLimits() {
        sessionsFor = nil
        detailId = nil
        apply()
    }

    // ‹ goes one level up: session detail → session list → limits.
    @objc func backTapped() {
        if detailId != nil { detailId = nil; lastDetail = nil; apply() } else { backToLimits() }
    }

    var detailTimer: Timer?
    func showDetail(_ id: String) {
        log("session detail \(id)")
        detailId = id
        lastDetail = nil
        apply()
        // Tick the running timer every second while the detail is open.
        detailTimer?.invalidate()
        detailTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            guard let self, self.detailId != nil, let l = self.sessionsLabel else { t.invalidate(); return }
            let s = self.detailText()
            if l.attributedStringValue != s { l.attributedStringValue = s }
        }
    }

    // MARK: session detail

    static func ago(_ iso: Any?) -> String? {
        guard let s = iso as? String, let d = QuotaLogic.date(s) else { return nil }
        let m = Int(Date().timeIntervalSince(d) / 60)
        if m < 1 { return "just now" }
        if m < 60 { return "\(m)m" }
        return "\(m / 60)h \(m % 60)m"
    }

    // Running time like the Claude app shows it: "42s", "17m 22s", "1h 05m".
    static func elapsed(_ iso: Any?) -> String? {
        guard let s = iso as? String, let d = QuotaLogic.date(s) else { return nil }
        let t = max(0, Int(Date().timeIntervalSince(d)))
        if t < 60 { return "\(t)s" }
        if t < 3600 { return "\(t / 60)m \(String(format: "%02d", t % 60))s" }
        return "\(t / 3600)h \(String(format: "%02d", (t % 3600) / 60))m"
    }

    // One readable line: Title | ● Working · 12m | Step 2 of 4: … | Now: … | “latest note”
    func detailText() -> NSAttributedString {
        let live = sessionsFor.map { Activity.sessions($0) }?.first { ($0["id"] as? String) == detailId }
        if let live { lastDetail = live }
        let s = live ?? lastDetail ?? [:]
        let f = NSFont.systemFont(ofSize: 14, weight: .regular)
        let bold = NSFont.systemFont(ofSize: 14, weight: .semibold)
        let t = NSMutableAttributedString()
        func add(_ str: String, _ color: NSColor, _ font: NSFont = f) {
            if t.length > 0 { t.append(NSAttributedString(string: "  |  ", attributes: [.foregroundColor: NSColor.systemGray, .font: f])) }
            t.append(NSAttributedString(string: str, attributes: [.foregroundColor: color, .font: font]))
        }
        add(s["name"] as? String ?? "Session", .white, bold)
        let state = live == nil ? "ended" : (s["state"] as? String ?? "working")
        let since = App.ago(s["since"])
        switch state {
        case "waiting": add("⏸ Waiting for you" + (since.map { " · \($0)" } ?? ""), .systemOrange, bold)
        case "done": add("✓ Done", .systemGreen, bold)
        case "ended": add("Not live anymore", .systemGray, bold)
        default: add("● Working" + (since.map { " · \($0)" } ?? ""), .systemBlue, bold)
        }
        if let now = s["now"] as? String, state != "ended" {
            let run = App.elapsed(s["nowSince"]).map { "  \($0)" } ?? ""
            add("\(now)\(run)", NSColor(calibratedRed: 0.6, green: 0.85, blue: 1, alpha: 1), bold)
        }
        if let step = s["step"] as? String { add(step, .white) }
        if let note = s["note"] as? String, !note.isEmpty { add("“\(note)”", .lightGray) }
        if let task = s["task"] as? String, !task.isEmpty { add("Task: \(task)", .systemGray) }
        return t
    }

    // Wraps content in a 30 pt high, horizontally scrollable view.
    func scroller(_ content: NSView) -> NSScrollView {
        let doc = NSView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 4),
            content.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -4),
            content.centerYAnchor.constraint(equalTo: doc.centerYAnchor),
            doc.heightAnchor.constraint(equalToConstant: 30),
        ])
        let scroll = NSScrollView()
        scroll.documentView = doc
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.drawsBackground = false
        scroll.verticalScrollElasticity = .none
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.widthAnchor.constraint(equalToConstant: 900).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 30).isActive = true
        doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor).isActive = true
        doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor).isActive = true
        return scroll
    }

    // Session names as tappable buttons separated by |.
    func sessionList() -> NSView {
        let list = sessionsFor.map { Activity.sessions($0) } ?? []
        listKey = list.map { "\($0["id"] ?? "")\($0["name"] ?? "")" }.joined(separator: ",")
        let font = NSFont.systemFont(ofSize: 14, weight: .medium)
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 6
        if list.isEmpty {
            stack.addArrangedSubview(NSTextField(labelWithAttributedString: NSAttributedString(string: "No live sessions", attributes: [.foregroundColor: NSColor.systemGray, .font: font])))
        }
        for (i, sess) in list.enumerated() {
            if i > 0 {
                stack.addArrangedSubview(NSTextField(labelWithAttributedString: NSAttributedString(string: "|", attributes: [.foregroundColor: NSColor.systemGray, .font: font])))
            }
            let b = SessionButton(id: sess["id"] as? String ?? "") { [weak self] id in self?.showDetail(id) }
            b.attributedTitle = NSAttributedString(string: sess["name"] as? String ?? "Session", attributes: [.foregroundColor: NSColor.white, .font: font])
            stack.addArrangedSubview(b)
        }
        return stack
    }

    var layerCycle: [ProfileConfig] { config.profiles.filter { $0.native != true } }

    @objc func trayTapped() {
        log("Control Strip button tapped (expanded=\(expanded))")
        if expanded { collapse(); return }
        // Always open the AI limits panel.
        if let first = layerCycle.first?.id, active != first {
            active = first
            writeState()
        }
        expanded = true
        sessionsFor = nil
        detailId = nil
        apply()
    }

    // Runs the Claude limit check now when its data is old or a limit window has already reset.
    var lastKick = Date.distantPast
    func kickClaudeCheck(force: Bool = false) {
        let p = QuotaLogic.load()?.providers?["claude"]
        let fetched = QuotaLogic.date(p?.fetchedAt)
        let old = fetched.map { Date().timeIntervalSince($0) > 15 * 60 } ?? true
        let resetPassed = (p?.windows ?? []).contains { w in QuotaLogic.date(w.resetsAt).map { $0 < Date() } ?? false }
        guard force || old || resetPassed, Date().timeIntervalSince(lastKick) > 5 * 60 else { return }
        lastKick = Date()
        log("running Claude check now (old=\(old) resetPassed=\(resetPassed) force=\(force))")
        let pr = Process()
        pr.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        pr.arguments = ["kickstart", "gui/\(getuid())/com.touchbarlayers.claude-probe"]
        try? pr.run()
    }

    @objc func collapse() {
        expanded = false
        sessionsFor = nil
        detailId = nil
        apply()
    }

    func updateTrayButton() {
        guard let tv = trayItem?.view as? TrayView else { return }
        // The 5h window's remaining percent per provider, colored by what is left (gray with ~ when stale),
        // then the number of sessions working right now in blue (hidden when none).
        let cache = QuotaLogic.load()
        let act = Activity.load()
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        // The slot is narrow: a small app icon stands in for the name (Claude app / ChatGPT app for Codex).
        func iconText(_ app: String, _ fallback: String) -> NSAttributedString {
            guard FileManager.default.fileExists(atPath: app) else {
                return NSAttributedString(string: fallback, attributes: [.foregroundColor: NSColor.white, .font: font])
            }
            let img = NSWorkspace.shared.icon(forFile: app)
            img.size = NSSize(width: 11, height: 11)
            let att = NSTextAttachment()
            att.image = img
            att.bounds = NSRect(x: 0, y: -2, width: 11, height: 11)
            return NSAttributedString(attachment: att)
        }
        func line(_ key: String, _ app: String, _ fallback: String) -> NSAttributedString {
            let p = cache?.providers?[key]
            let w = p?.windows?.first
            let stale = QuotaLogic.isStale(p)
            let v = w.map { "\(stale ? "~" : "")\(Int($0.remainingPercent.rounded()))%" } ?? "–"
            let t = NSMutableAttributedString(attributedString: iconText(app, fallback))
            t.append(NSAttributedString(string: " \(v)", attributes: [
                .foregroundColor: stale ? NSColor.systemGray : QuotaLogic.color(remaining: w?.remainingPercent),
                .font: font,
            ]))
            if let n = act[key], n > 0 {
                t.append(NSAttributedString(string: " ●\(n)", attributes: [.foregroundColor: NSColor.systemBlue, .font: font]))
            }
            return t
        }
        tv.show(expanded: expanded, top: line("claude", "/Applications/Claude.app", "Cl"), bottom: line("codex", "/Applications/ChatGPT.app", "Cx"))
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier id: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        if id == App.backId {
            let item = NSCustomTouchBarItem(identifier: id)
            let b = NSButton(image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")!, target: self, action: #selector(backTapped))
            b.bezelColor = .darkGray
            item.view = b
            return item
        }
        if id == App.sessIconId {
            let item = NSCustomTouchBarItem(identifier: id)
            let iv = NSImageView()
            if let app = sessionsFor.flatMap({ Activity.apps[$0] }) { iv.image = NSWorkspace.shared.icon(forFile: app) }
            iv.imageScaling = .scaleProportionallyUpOrDown
            iv.widthAnchor.constraint(equalToConstant: 26).isActive = true
            iv.heightAnchor.constraint(equalToConstant: 26).isActive = true
            item.view = iv
            return item
        }
        if id == App.sessListId {
            let content: NSView
            if detailId != nil {
                let label = NSTextField(labelWithAttributedString: detailText())
                label.lineBreakMode = .byClipping
                sessionsLabel = label
                content = label
            } else {
                content = sessionList()
            }
            let item = NSCustomTouchBarItem(identifier: id)
            item.view = scroller(content)
            return item
        }
        if id == App.collapseId {
            let item = NSCustomTouchBarItem(identifier: id)
            let b = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Collapse")!, target: self, action: #selector(collapse))
            b.bezelColor = .darkGray
            item.view = b
            return item
        }
        guard let p = profile(active), let idx = id.rawValue.split(separator: ".").last.flatMap({ Int($0) }),
              let items = p.items, idx < items.count else { return nil }
        let cfg = items[idx]
        let content: NSView
        switch cfg.type ?? "text" {
        case "appIcon":
            // С заданной шириной: значок во всю высоту Touch Bar (30 pt) по центру ячейки, ячейки шире — значки дальше друг от друга.
            let side: CGFloat = cfg.width != nil ? 30 : 26
            let iv = NSImageView()
            if let path = cfg.app { iv.image = NSWorkspace.shared.icon(forFile: URL(fileURLWithPath: path).resolvingSymlinksInPath().path) } // без значка ярлыка
            iv.imageScaling = .scaleProportionallyUpOrDown
            iv.translatesAutoresizingMaskIntoConstraints = false
            iv.widthAnchor.constraint(equalToConstant: side).isActive = true
            iv.heightAnchor.constraint(equalToConstant: side).isActive = true
            if cfg.width != nil {
                let box = NSView()
                box.addSubview(iv)
                iv.centerXAnchor.constraint(equalTo: box.centerXAnchor).isActive = true
                iv.centerYAnchor.constraint(equalTo: box.centerYAnchor).isActive = true
                box.heightAnchor.constraint(equalToConstant: 30).isActive = true
                content = box
            } else {
                content = iv
            }
        case "quota":
            let qv = QuotaView(provider: cfg.provider ?? "")
            qv.update(QuotaLogic.load())
            quotaViews.append(qv)
            content = qv
        case "sessions":
            let sv = SessionsView(provider: cfg.provider ?? "")
            sv.onTap = { [weak self] p in self?.showSessions(p) }
            sv.update(Activity.load())
            sessionViews.append(sv)
            content = sv
        case "value":
            let v = ValueView(label: cfg.label ?? "", source: cfg.source ?? "", format: cfg.format ?? "rate")
            v.update(MonitorData.load())
            valueViews.append(v)
            content = v
        case "weatherIcon":
            let w = WeatherIconView(); w.update(MonitorData.load()); weatherIcons.append(w); content = w
        case "clock":
            let c = ClockView(); c.update(); clockViews.append(c); content = c
        case "vpn":
            let v = VPNView(); v.update(on: VPNState.isOn()); vpnViews.append(v); content = v
        case "disk":
            let dv = DiskView(); dv.update(); diskViews.append(dv); content = dv
        case "battery":
            let b = BatteryView(); b.update(); batteryViews.append(b); content = b
        default:
            let label = NSTextField(labelWithString: cfg.text ?? "")
            label.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
            label.textColor = color(cfg.color)
            content = label
        }
        if let w = cfg.width { content.widthAnchor.constraint(equalToConstant: w).isActive = true }
        let item = NSCustomTouchBarItem(identifier: id)
        item.view = TapView(content: content, onTap: cfg.onTap, onLong: cfg.onLongPress)
        return item
    }

    // MARK: данные лимитов

    func refreshQuota() {
        kickClaudeCheck()
        updateTrayButton()
        if !sessionViews.isEmpty { let a = Activity.load(); sessionViews.forEach { $0.update(a) } }
        if let prov = sessionsFor, expanded {
            if detailId != nil, let l = sessionsLabel {
                let t = detailText()
                if l.attributedStringValue != t { l.attributedStringValue = t }
            } else if detailId == nil {
                let key = Activity.sessions(prov).map { "\($0["id"] ?? "")\($0["name"] ?? "")" }.joined(separator: ",")
                if key != listKey { apply() }
            }
        }
        guard !quotaViews.isEmpty else { return }
        let cache = QuotaLogic.load()
        quotaViews.forEach { $0.update(cache) }
    }

    func refreshMonitorData() {
        guard !valueViews.isEmpty || !weatherIcons.isEmpty else { return }
        let d = MonitorData.load()
        valueViews.forEach { $0.update(d) }
        weatherIcons.forEach { $0.update(d) }
    }

    func refreshLocal() {
        if detailId != nil, let l = sessionsLabel {
            let t = detailText()
            if l.attributedStringValue != t { l.attributedStringValue = t }
        }
        clockViews.forEach { $0.update() }
        batteryViews.forEach { $0.update() }
        diskViews.forEach { $0.update() }
        if !vpnViews.isEmpty {
            let on = VPNState.isOn()
            vpnViews.forEach { $0.update(on: on) }
        }
    }

    // MARK: штатные режимы Touch Bar (профиль System = развёрнутая Control Strip)

    static let tbDomain = "com.apple.touchbar.agent" as CFString

    func setSystemMode(_ mode: String) {
        let cur = CFPreferencesCopyAppValue("PresentationModeGlobal" as CFString, App.tbDomain) as? String
        guard cur != mode else { return }
        CFPreferencesSetAppValue("PresentationModeGlobal" as CFString, mode as CFString, App.tbDomain)
        CFPreferencesAppSynchronize(App.tbDomain)
        restartControlStrip()
        log("system Touch Bar mode \(cur ?? "nil") -> \(mode)")
    }

    // Fn keeps Apple's default (F1–F12). Undo the layer-menu override earlier versions set.
    func restoreStandardFnKeys() {
        let fn = CFPreferencesCopyAppValue("PresentationModeFnModes" as CFString, App.tbDomain) as? [String: String]
        guard let fn, fn.values.allSatisfy({ $0 == "workflows" }) else { return }
        CFPreferencesSetAppValue("PresentationModeFnModes" as CFString, nil, App.tbDomain)
        CFPreferencesAppSynchronize(App.tbDomain)
        restartControlStrip()
        log("Fn restored to standard function keys")
    }

    // Меню профилей по Fn должно открываться и в режиме System.
    func ensureFnSelectorInAllModes() {
        var fn = (CFPreferencesCopyAppValue("PresentationModeFnModes" as CFString, App.tbDomain) as? [String: String]) ?? [:]
        var changed = false
        for m in ["app", "fullControlStrip"] where fn[m] != "workflows" { fn[m] = "workflows"; changed = true }
        guard changed else { return }
        CFPreferencesSetAppValue("PresentationModeFnModes" as CFString, fn as CFDictionary, App.tbDomain)
        CFPreferencesAppSynchronize(App.tbDomain)
        restartControlStrip()
        log("Fn modes set to workflows for app and fullControlStrip")
    }

    func restartControlStrip() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p.arguments = ["ControlStrip"]
        try? p.run()
        p.waitUntilExit()
        // Restarting ControlStrip drops every third-party tray item: add the ✨ button back once it is up again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.registerTray() }
    }

    // Сборщик пишет кэш атомарно (rename), поэтому следим за папкой, а не за файлом.
    func watchQuota() {
        try? FileManager.default.createDirectory(at: Paths.quotaDir, withIntermediateDirectories: true)
        let fd = open(Paths.quotaDir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
        src.setEventHandler { [weak self] in self?.refreshQuota(); self?.refreshMonitorData() }
        src.setCancelHandler { close(fd) }
        src.resume()
        quotaWatch = src
    }

    // MARK: значок в Control Strip и меню в строке меню

    func setupTray() {
        let item = NSCustomTouchBarItem(identifier: NSTouchBarItem.Identifier(App.trayId))
        let tv = TrayView()
        tv.onTap = { [weak self] in self?.trayTapped() }
        item.view = tv
        trayItem = item
        registerTray()
    }

    func registerTray() {
        guard let item = trayItem else { return }
        PrivateTB.removeTrayItem(item)
        PrivateTB.addTrayItem(item)
        PrivateTB.setControlStripPresence(App.trayId, true)
        updateTrayButton()
        log("Control Strip button registered")
    }

    func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusMenu()
    }

    func updateStatusMenu() {
        guard let si = statusItem else { return }
        si.button?.title = "TB·\(profile(active)?.name ?? active)"
        let m = NSMenu()
        for p in config.profiles {
            let it = NSMenuItem(title: p.name, action: #selector(pick(_:)), keyEquivalent: "")
            it.representedObject = p.id
            it.target = self
            it.state = p.id == active ? .on : .off
            m.addItem(it)
        }
        m.addItem(.separator())
        let q = NSMenuItem(title: Locale.current.language.languageCode?.identifier == "ru" ? "Выйти (вернуть штатный Touch Bar)" : "Quit (restore the standard Touch Bar)", action: #selector(quit), keyEquivalent: "q")
        q.target = self
        m.addItem(q)
        si.menu = m
    }

    @objc func pick(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { select(id) }
    }

    @objc func quit() {
        setSystemMode("appWithControlStrip")
        if let b = bar { PrivateTB.dismiss(b) }
        if let t = trayItem { PrivateTB.removeTrayItem(t) }
        PrivateTB.setControlStripPresence(App.trayId, false)
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ n: Notification) {
        if let b = bar { PrivateTB.dismiss(b) }
        PrivateTB.setControlStripPresence(App.trayId, false)
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
