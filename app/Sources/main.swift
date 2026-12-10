// TouchBar Layers — адаптер отрисовки Touch Bar.
// The stock Touch Bar stays as it is. A TBL button in the Control Strip opens a panel and cycles
// its layers until the close box is tapped. The app never changes macOS Touch Bar settings.

import AppKit

// Обёртка элемента: короткое и долгое нажатие из конфигурации или замыкания.
final class TapView: NSView {
    let onTap: (() -> Void)?
    let onLong: (() -> Void)?

    convenience init(content: NSView, onTap: ActionConfig?, onLong: ActionConfig?) {
        self.init(content: content, run: onTap.map { a in { Actions.run(a) } }, runLong: onLong.map { a in { Actions.run(a) } })
    }

    init(content: NSView, run: (() -> Void)?, runLong: (() -> Void)?) {
        onTap = run
        onLong = runLong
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

    @objc func tap() { onTap?() }
    override func accessibilityPerformPress() -> Bool { onTap?(); return onTap != nil }
    @objc func long(_ g: NSPressGestureRecognizer) { if g.state == .began { onLong?() } }
}

final class App: NSObject, NSApplicationDelegate, NSTouchBarDelegate {
    static let trayId = "com.touchbarlayers.tray"
    static let nextId = NSTouchBarItem.Identifier("tbl.next")
    let placement = Int(ProcessInfo.processInfo.environment["TBL_PLACEMENT"] ?? "") ?? 0

    var config = Config(profiles: [])
    var active: String?   // nil = the stock Touch Bar, no layer open
    var bar: NSTouchBar?
    var visibilityObservation: NSKeyValueObservation?
    var trayItem: NSCustomTouchBarItem?
    var statusItem: NSStatusItem?
    lazy var cursorWizard = MainActor.assumeIsolated { CursorWizard { [weak self] in self?.updateStatusMenu() } }
    var items: [NSTouchBarItem.Identifier: NSTouchBarItem] = [:]
    var quotaViews: [QuotaView] = []
    var toolsViews: [ToolsView] = []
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

    func applicationDidFinishLaunching(_ n: Notification) {
        guard PrivateTB.available else { log("private Touch Bar API not available"); NSApp.terminate(nil); return }
        loadConfig()
        setupStatusItem()
        setupTray()

        NotificationCenter.default.addObserver(forName: .tblSwitchProfile, object: nil, queue: .main) { [weak self] n in
            guard let self, let id = n.object as? String else { return }
            self.select(id)
        }

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(reapply), name: NSWorkspace.didWakeNotification, object: nil)
        // После сна сразу просим свежие данные, чтобы старые не успели посереть.
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Actions.run(ActionConfig(action: "refreshQuota", app: nil, url: nil, profile: nil))
        }
        ws.addObserver(self, selector: #selector(reapply), name: NSWorkspace.screensDidWakeNotification, object: nil)
        ws.addObserver(self, selector: #selector(reapply), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)

        watchQuota()
        // Раз в 30 с пересчитываем «время до сброса» и устаревание (без перерисовки, если ничего не изменилось).
        tick = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refreshQuota(); self?.refreshMonitorData() }
        // Время, VPN, батарея — раз в 5 с.
        fastTick = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.refreshLocal() }
        if LocationTracker.enabledInSettings() { location = LocationTracker(); location?.start() }

        log("started")
    }

    // MARK: конфиг и состояние

    func loadConfig() {
        do {
            config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: Paths.config))
            config = Config(profiles: config.profiles.filter { $0.native != true })
        } catch {
            log("config load failed: \(error.localizedDescription); no layers")
            config = Config(profiles: [])
        }
    }

    func profile(_ id: String?) -> ProfileConfig? { config.profiles.first { $0.id == id } }

    // Reload only from normal, so the open layer never changes under its tiles.
    func select(_ id: String?) {
        if active == nil { loadConfig() }
        guard id == nil || profile(id) != nil else { return }
        active = id
        apply()
    }

    @objc func cycle() {
        if active == nil { loadConfig() }
        let ids = config.profiles.map(\.id)
        guard !ids.isEmpty else { return }
        let next = active.flatMap { ids.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        select(ids[next % ids.count])
    }

    // Sleep can drop the TBL button and the panel.
    @objc func reapply() {
        PrivateTB.setControlStripPresence(App.trayId, true)
        if active != nil { closePanel(); apply() }
    }

    // MARK: отрисовка

    func closePanel() {
        visibilityObservation?.invalidate()
        visibilityObservation = nil
        if let old = bar { PrivateTB.dismiss(old); bar = nil }
        items = [:]
        quotaViews = []; toolsViews = []; valueViews = []; clockViews = []; vpnViews = []; batteryViews = []; diskViews = []; weatherIcons = []
    }

    func apply() {
        updateStatusMenu()
        guard let p = profile(active) else {
            closePanel()
            // Our own dismiss leaves the TBL button hidden; the close box brings it back by itself.
            PrivateTB.setControlStripPresence(App.trayId, true)
            return
        }
        // Тип flexibleSpace — системная гибкая распорка: разводит блоки по краям и центру.
        // Значки приложений, которых нет на этом Маке, пропускаем (стандартная раскладка общая для всех).
        var ids: [NSTouchBarItem.Identifier] = (p.items ?? []).enumerated().compactMap { i, it in
            if it.type == "appIcon", let app = it.app, !FileManager.default.fileExists(atPath: app) { return nil }
            return it.type == "flexibleSpace" ? .flexibleSpace : NSTouchBarItem.Identifier("tbl.\(p.id).\(i)")
        }
        // macOS hides the Control Strip button while a panel is open, so the panel carries its own at the same spot.
        if !ids.contains(.flexibleSpace) { ids.append(.flexibleSpace) }
        ids.append(App.nextId)
        // An open panel only swaps its tiles: presenting again would slide the whole bar out and back in.
        if let bar { bar.defaultItemIdentifiers = ids; return }
        let b = NSTouchBar()
        b.delegate = self
        b.defaultItemIdentifiers = ids
        bar = b
        // The close box dismisses the panel without telling us; isVisible is the only signal. Screen sleep also ends in normal.
        var wasVisible = false
        visibilityObservation = b.observe(\.isVisible, options: [.new]) { [weak self] bar, _ in
            DispatchQueue.main.async {
                guard let self, self.bar === bar else { return }
                if bar.isVisible { wasVisible = true; return }
                guard wasVisible else { return }
                self.bar = nil
                self.select(nil)
            }
        }
        PrivateTB.present(b, placement: placement, trayId: App.trayId)
    }

    // One item per identifier for the life of the panel, so going round the layers does not pile up tile views.
    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier id: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        if items[id] == nil { items[id] = makeItem(id) }
        return items[id]
    }

    func makeItem(_ id: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        if id == App.nextId {
            let item = NSCustomTouchBarItem(identifier: id)
            item.view = cycleButton()
            item.visibilityPriority = .high
            return item
        }
        guard let p = profile(active), let idx = id.rawValue.split(separator: ".").last.flatMap({ Int($0) }),
              id.rawValue == "tbl.\(p.id).\(idx)", let items = p.items, idx < items.count else { return nil }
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
        case "tools":
            let tv = ToolsView()
            tv.update(QuotaLogic.load())
            toolsViews.append(tv)
            content = tv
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
        guard !quotaViews.isEmpty || !toolsViews.isEmpty else { return }
        let cache = QuotaLogic.load()
        quotaViews.forEach { $0.update(cache) }
        toolsViews.forEach { $0.update(cache) }
    }

    func refreshMonitorData() {
        guard !valueViews.isEmpty || !weatherIcons.isEmpty else { return }
        let d = MonitorData.load()
        valueViews.forEach { $0.update(d) }
        weatherIcons.forEach { $0.update(d) }
    }

    func refreshLocal() {
        clockViews.forEach { $0.update() }
        batteryViews.forEach { $0.update() }
        diskViews.forEach { $0.update() }
        if !vpnViews.isEmpty {
            let on = VPNState.isOn()
            vpnViews.forEach { $0.update(on: on) }
        }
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

    func cycleButton() -> NSButton {
        let button = NSButton(title: "TBL", target: self, action: #selector(cycle))
        button.setAccessibilityLabel(tr("Touch Bar layers"))
        button.widthAnchor.constraint(equalToConstant: 55).isActive = true // default 72 pushes the last app icon out
        return button
    }

    func setupTray() {
        let item = NSCustomTouchBarItem(identifier: NSTouchBarItem.Identifier(App.trayId))
        item.view = cycleButton()
        trayItem = item
        PrivateTB.addTrayItem(item)
        PrivateTB.setControlStripPresence(App.trayId, true)
    }

    func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusMenu()
    }

    func updateStatusMenu() {
        guard let si = statusItem else { return }
        si.button?.title = active.map { "TBL--\(tr(profile($0)?.name ?? $0))" } ?? "TBL"
        let m = NSMenu()
        let normal = NSMenuItem(title: tr("Normal"), action: #selector(pick(_:)), keyEquivalent: "")
        normal.target = self
        normal.state = active == nil ? .on : .off
        m.addItem(normal)
        for p in config.profiles {
            let it = NSMenuItem(title: tr(p.name), action: #selector(pick(_:)), keyEquivalent: "")
            it.representedObject = p.id
            it.target = self
            it.state = p.id == active ? .on : .off
            m.addItem(it)
        }
        m.addItem(.separator())
        let lang = NSMenuItem(title: tr("Language"), action: nil, keyEquivalent: "")
        lang.image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil) // findable in any language
        lang.submenu = NSMenu()
        for code in [nil] + Language.all {
            let it = NSMenuItem(title: code.map(Language.name) ?? tr("System default"), action: #selector(pickLanguage(_:)), keyEquivalent: "")
            it.representedObject = code
            it.target = self
            it.state = code == Language.picked ? .on : .off
            lang.submenu?.addItem(it)
        }
        m.addItem(lang)
        if Cursor.installed {
            let c = NSMenuItem(title: tr(Cursor.connected ? "Disconnect Cursor" : "Connect Cursor…"), action: #selector(toggleCursor), keyEquivalent: "")
            c.target = self
            m.addItem(c)
        }
        m.addItem(.separator())
        let q = NSMenuItem(title: tr("Quit"), action: #selector(quit), keyEquivalent: "q")
        q.target = self
        m.addItem(q)
        si.menu = m
    }

    @objc func pick(_ sender: NSMenuItem) {
        select(sender.representedObject as? String)
    }

    @objc func pickLanguage(_ sender: NSMenuItem) {
        Language.pick(sender.representedObject as? String)
        trayItem?.view.setAccessibilityLabel(tr("Touch Bar layers"))
        closePanel()
        apply()
    }

    @objc func toggleCursor() {
        if Cursor.connected { Cursor.disconnect() } else { MainActor.assumeIsolated { cursorWizard.show() } }
        updateStatusMenu()
    }

    @objc func quit() { NSApp.terminate(nil) }

    func applicationWillTerminate(_ n: Notification) {
        visibilityObservation?.invalidate()
        if let b = bar { PrivateTB.dismiss(b) }
        if let t = trayItem { PrivateTB.removeTrayItem(t) }
        PrivateTB.setControlStripPresence(App.trayId, false)
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
