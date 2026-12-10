// Cursor is opt-in: its usage comes from Cursor's own command-line tool, which needs a sign-in of its own.
// The marker file tells the collector (ai-quota.mjs) that the user has connected it.

import SwiftUI

enum Cursor {
    private static let marker = Paths.support.appendingPathComponent("cursor-connected")
    private static let tool = Paths.home.appendingPathComponent(".local/bin/cursor-agent")

    static var connected: Bool { FileManager.default.fileExists(atPath: marker.path) }
    static var installed: Bool {
        FileManager.default.fileExists(atPath: "/Applications/Cursor.app") || FileManager.default.isExecutableFile(atPath: tool.path)
    }

    static func disconnect() {
        try? FileManager.default.removeItem(at: marker)
        refresh()
    }

    static func refresh() { Actions.run(ActionConfig(action: "refreshQuota", app: nil, url: nil, profile: nil)) }
}

// The "Connect Cursor" window: explains, runs scripts/cursor-connect.sh and shows which step it is at.
@MainActor
@Observable
final class CursorWizard: NSObject, NSWindowDelegate {
    enum Phase: Equatable { case ready, running, failed, done }

    // In the order of the script, which prints the name of each step as it starts.
    static let steps = [
        (id: "install", title: "Install Cursor’s command-line tool"),
        (id: "login", title: "Sign in to Cursor in your browser"),
        (id: "usage", title: "Read your usage"),
    ]

    private(set) var phase = Phase.ready
    private(set) var step = 0
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var window: NSWindow?
    @ObservationIgnored private let changed: () -> Void

    init(changed: @escaping () -> Void) { self.changed = changed }

    func show() {
        if window == nil {
            phase = .ready
            step = 0
            let w = NSWindow(contentViewController: NSHostingController(rootView: CursorWizardView(wizard: self)))
            w.title = tr("Connect Cursor…").replacingOccurrences(of: "…", with: "")
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            window = w
        }
        NSApp.activate() // a menu bar app is never in front by itself
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        process?.terminate()
        process = nil
        window = nil
    }

    func start() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [Paths.support.appendingPathComponent("runtime/scripts/cursor-connect.sh").path]
        let out = Pipe()
        p.standardOutput = out
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            let name = String(decoding: d, as: UTF8.self).split(separator: "\n").last.map(String.init)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.process === p, let i = Self.steps.firstIndex(where: { $0.id == name }) else { return }
                self.step = i
            }
        }
        p.terminationHandler = { [weak self] p in
            DispatchQueue.main.async { [weak self] in self?.finished(p) }
        }
        step = 0
        do { try p.run() } catch { log("cursor connect failed: \(error.localizedDescription)"); phase = .failed; return }
        process = p
        phase = .running
    }

    private func finished(_ p: Process) {
        guard process === p else { return } // the window was closed meanwhile
        process = nil
        log("cursor connect: exit \(p.terminationStatus)")
        phase = p.terminationStatus == 0 ? .done : .failed
        if phase == .done { Cursor.refresh() }
        changed()
        show() // back in front of the browser
    }
}

struct CursorWizardView: View {
    let wizard: CursorWizard

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(tr("Cursor consent"))
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(CursorWizard.steps.enumerated()), id: \.offset) { i, step in
                    HStack(spacing: 10) {
                        mark(i).frame(width: 20, height: 20)
                        Text(tr(step.title)).fontWeight(wizard.phase == .running && i == wizard.step ? .semibold : .regular)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Group {
                switch wizard.phase {
                case .ready, .running: Text(tr("Cursor files note")).foregroundStyle(.secondary)
                case .failed: Text(tr("Could not connect Cursor. Please try again.")).foregroundStyle(.red)
                case .done: Text(tr("Cursor is connected. Open the AI layer to see your usage."))
                }
            }
            .font(.callout)
            HStack {
                Spacer()
                if wizard.phase == .done {
                    Button(tr("Done")) { wizard.close() }.keyboardShortcut(.defaultAction)
                } else {
                    Button(tr("Cancel")) { wizard.close() }.keyboardShortcut(.cancelAction)
                    Button(tr(wizard.phase == .failed ? "Try Again" : "Continue")) { wizard.start() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(wizard.phase == .running)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: 460)
        .environment(\.layoutDirection, Language.locale.language.characterDirection == .rightToLeft ? .rightToLeft : .leftToRight)
    }

    @ViewBuilder private func mark(_ i: Int) -> some View {
        if wizard.phase == .done || (wizard.phase != .ready && i < wizard.step) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        } else if wizard.phase == .failed && i == wizard.step {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        } else if wizard.phase == .running && i == wizard.step {
            ProgressView().controlSize(.small)
        } else {
            Image(systemName: "\(i + 1).circle").foregroundStyle(.secondary)
        }
    }
}
