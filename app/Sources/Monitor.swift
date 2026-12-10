// Виджеты профиля Monitor.
// Курсы и погоду пишет Node-сборщик в ~/Library/Caches/touchbar-layers/monitor.json.
// Время, VPN и батарею приложение считает само: это локальные данные, без сети.

import AppKit
import IOKit.ps

struct MonitorField: Decodable {
    let value: Double?
    let fetchedAt: String?
    let error: String?
}

enum MonitorData {
    static let file = Paths.quotaDir.appendingPathComponent("monitor.json")
    static let staleAfter: TimeInterval = 60 * 60

    static func load() -> [String: MonitorField] {
        guard let d = try? Data(contentsOf: file),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        var out: [String: MonitorField] = [:]
        for (k, v) in o {
            guard let v = v as? [String: Any] else { continue }
            out[k] = MonitorField(value: v["value"] as? Double, fetchedAt: v["fetchedAt"] as? String, error: v["error"] as? String)
        }
        return out
    }

    static func format(_ v: Double, _ fmt: String) -> String {
        switch fmt {
        case "btc", "usd":  // цена в долларах: $48.5K, $312, $2.41, $0.1234
            if v >= 1000 { return String(format: "$%.1fK", locale: .autoupdatingCurrent, v / 1000) }
            if v >= 100 { return String(format: "$%.0f", locale: .autoupdatingCurrent, v) }
            return v >= 1 ? String(format: "$%.2f", locale: .autoupdatingCurrent, v) : String(format: "$%.4f", locale: .autoupdatingCurrent, v)
        case "temp":  // the source is always Celsius
            let unit = UnitTemperature(forLocale: .autoupdatingCurrent, usage: .weather)
            let r = Int(Measurement(value: v, unit: UnitTemperature.celsius).converted(to: unit).value.rounded())
            return "\(r == 0 ? 0 : r)\(unit.symbol)"
        default: return v >= 100 ? String(format: "%.1f", locale: .autoupdatingCurrent, v) : String(format: "%.2f", locale: .autoupdatingCurrent, v)
        }
    }
}

// «USD/RUB 83.54»: подпись мелко, значение крупно.
final class ValueView: NSStackView {
    let label = NSTextField(labelWithString: "")
    let value = NSTextField(labelWithString: "")
    let source: String
    let fmt: String

    init(label text: String, source: String, format: String) {
        self.source = source
        self.fmt = format
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 5
        alignment = .centerY
        label.stringValue = text
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = NSColor(white: 1, alpha: 0.55)
        value.font = .monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
        if !text.isEmpty { addArrangedSubview(label) }
        addArrangedSubview(value)
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(_ data: [String: MonitorField], now: Date = Date()) {
        guard let f = data[source], let v = f.value else {
            set(tr("N/A"), .systemGray); return
        }
        let age = QuotaLogic.date(f.fetchedAt).map { now.timeIntervalSince($0) } ?? .infinity
        let stale = age > MonitorData.staleAfter
        set((stale ? "~" : "") + MonitorData.format(v, fmt), stale ? .systemGray : .white)
    }

    private func set(_ s: String, _ c: NSColor) {
        if value.stringValue != s { value.stringValue = s }
        if value.textColor != c { value.textColor = c }
    }
}

final class ClockView: NSTextField {
    private let f: DateFormatter = { let f = DateFormatter(); f.locale = .autoupdatingCurrent; f.timeStyle = .short; return f }()
    convenience init() {
        self.init(labelWithString: "")
        font = .monospacedDigitSystemFont(ofSize: 22, weight: .semibold)
        textColor = .white
    }
    func update(now: Date = Date()) {
        let s = f.string(from: now)
        if stringValue != s { stringValue = s }
    }
}

// VPN: включён, если трафик в интернет идёт через туннель (utun/ipsec/ppp) или
// какое-либо VPN-подключение macOS в состоянии Connected.
enum VPNState {
    static func isOn() -> Bool {
        if let r = run("/sbin/route", ["-n", "get", "1.1.1.1"]),
           let line = r.split(separator: "\n").first(where: { $0.contains("interface:") }) {
            let iface = line.split(separator: ":").last?.trimmingCharacters(in: .whitespaces) ?? ""
            if ["utun", "ipsec", "ppp", "tun", "tap", "wg"].contains(where: { iface.hasPrefix($0) }) { return true }
        }
        if let r = run("/usr/sbin/scutil", ["--nc", "list"]), r.contains("(Connected)") { return true }
        return false
    }

    static func run(_ cmd: String, _ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cmd)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: d, encoding: .utf8)
    }
}

final class VPNView: NSTextField {
    convenience init() {
        self.init(labelWithString: "VPN")
        font = .systemFont(ofSize: 14, weight: .bold)
    }
    func update(on: Bool) {
        let c = on ? NSColor.systemGreen : NSColor(white: 1, alpha: 0.18)
        if textColor != c { textColor = c }
    }
}

// Батарея: видна только при работе от батареи.
enum Battery {
    static func status() -> (onBattery: Bool, percent: Int?) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return (false, nil) }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            let state = d[kIOPSPowerSourceStateKey] as? String
            let cur = d[kIOPSCurrentCapacityKey] as? Int
            let max = d[kIOPSMaxCapacityKey] as? Int
            let pct = (cur != nil && max != nil && max! > 0) ? Int((Double(cur!) / Double(max!) * 100).rounded()) : nil
            return (state == kIOPSBatteryPowerValue, pct)
        }
        return (false, nil)
    }
}

final class BatteryView: NSTextField {
    convenience init() {
        self.init(labelWithString: "")
        font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
    }
    func update() {
        let s = Battery.status()
        let hide = !s.onBattery || s.percent == nil
        if isHidden != hide { isHidden = hide }
        guard let p = s.percent, !hide else { return }
        let text = "▮ \(p)%"
        if stringValue != text { stringValue = text }
        let c: NSColor = p < 10 ? .systemRed : p < 20 ? .systemOrange : .white
        if textColor != c { textColor = c }
    }
}

// Значок погоды по коду WMO (open-meteo). Монохромный, чтобы не отвлекал.
final class WeatherIconView: NSImageView {
    convenience init() {
        self.init(frame: .zero)
        imageScaling = .scaleProportionallyUpOrDown
        contentTintColor = NSColor(white: 1, alpha: 0.75)
        widthAnchor.constraint(equalToConstant: 22).isActive = true
        heightAnchor.constraint(equalToConstant: 22).isActive = true
    }

    static func symbol(code: Int?, day: Bool) -> String? {
        guard let c = code else { return nil }
        switch c {
        case 0: return day ? "sun.max" : "moon.stars"
        case 1, 2: return day ? "cloud.sun" : "cloud.moon"
        case 3: return "cloud"
        case 45, 48: return "cloud.fog"
        case 51...57: return "cloud.drizzle"
        case 61...67, 80...82: return "cloud.rain"
        case 71...77, 85, 86: return "cloud.snow"
        case 95...99: return "cloud.bolt.rain"
        default: return "cloud"
        }
    }

    private var current: String?
    func update(_ data: [String: MonitorField]) {
        let name = WeatherIconView.symbol(code: data["weatherCode"]?.value.map { Int($0) }, day: (data["isDay"]?.value ?? 1) != 0)
        guard name != current else { return }
        current = name
        let cfg = NSImage.SymbolConfiguration(pointSize: 16, weight: .regular)
        image = name.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) }
        image?.isTemplate = true
    }
}

// Свободное место на загрузочном диске. Берём «доступно для важного», как показывает Finder.
enum Disk {
    static func freeBytes() -> Int64? {
        let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage
    }
    static func format(_ b: Int64) -> String {
        let gb = Double(b) / 1_000_000_000   // как в Finder: десятичные ГБ
        return Measurement(value: gb.rounded(), unit: UnitInformationStorage.gigabytes)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided).locale(Language.locale))
    }
}

final class DiskView: NSStackView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var lastCheck = Date.distantPast

    convenience init() {
        self.init(frame: .zero)
        orientation = .horizontal
        spacing = 4
        icon.image = NSImage(systemSymbolName: "internaldrive", accessibilityDescription: nil)
        icon.contentTintColor = NSColor(white: 1, alpha: 0.75)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 18).isActive = true
        label.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        addArrangedSubview(icon)
        addArrangedSubview(label)
    }

    func update() {
        guard Date().timeIntervalSince(lastCheck) >= 30 else { return } // диск спрашиваем не чаще раза в 30 с
        lastCheck = Date()
        guard let b = Disk.freeBytes() else { return }
        let text = Disk.format(b)
        if label.stringValue != text { label.stringValue = text }
        let c: NSColor = b <= 3_000_000_000 ? .systemRed : .white  // красный только при 3 ГБ и меньше
        if label.textColor != c { label.textColor = c }
    }
}
