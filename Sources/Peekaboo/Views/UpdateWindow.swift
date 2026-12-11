import SwiftUI
import AppKit

/// One page for the whole update: what's new → download → verify → install → back on the new
/// version. The layout keeps the same size in every step so nothing jumps; only the ring,
/// the status line and the buttons change.
struct UpdateView: View {
    private let u = Updater.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Phase: Equatable { case checking, upToDate, offer, downloading, verifying, installing, done, failed }

    private var phase: Phase {
        if let v = u.updatedTo, v == u.current, u.state == .idle { return .done }
        switch u.state {
        case .idle, .checking: return .checking
        case .upToDate: return .upToDate
        case .available, .ready: return .offer
        case .downloading: return .downloading
        case .verifying: return .verifying
        case .installing: return .installing
        case .failed: return .failed
        }
    }

    private var target: String {
        switch u.state {
        case .available(let v), .ready(let v): return v
        default: return u.pendingVersion ?? u.updatedTo ?? u.current
        }
    }

    private var progress: Double {
        switch phase {
        case .downloading: if case .downloading(let p) = u.state { return p }; return 0
        case .verifying, .installing, .done, .upToDate: return 1
        default: return 0
        }
    }

    private var tint: Color { phase == .failed ? Palette.danger : (phase == .done || phase == .upToDate ? Palette.disk : Palette.theme) }

    var body: some View {
        VStack(spacing: 0) {
            hero.padding(.top, 34)

            VStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .contentTransition(.opacity)
                Text(status)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(phase == .failed ? AnyShapeStyle(Palette.danger) : AnyShapeStyle(.secondary))
                    .contentTransition(.numericText())
                    .lineLimit(1)
            }
            .padding(.top, 18)

            ZStack {
                steps.opacity(showsSteps ? 1 : 0)
                Text(versionPill)
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                    .opacity(showsSteps || phase == .checking ? 0 : 1)
            }
            .frame(height: 30)
            .padding(.top, 16)

            notesCard.padding(.top, 18)

            actions.padding(.top, 20).padding(.bottom, 22)
        }
        .padding(.horizontal, 28)
        .frame(width: 420)
        .background(backdrop)
        .tint(Palette.theme)
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: phase)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: progress)
    }

    // MARK: Pieces

    private var hero: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.07), lineWidth: 5)
            // Spinning arc while there's no number to show; a filling ring otherwise.
            TimelineView(.animation(paused: !indeterminate || reduceMotion)) { t in
                let turn = indeterminate && !reduceMotion ? t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.1) / 1.1 * 360 : 0
                Circle()
                    .trim(from: 0, to: indeterminate ? 0.28 : max(progress, 0.0001))
                    .stroke(AngularGradient(colors: [tint.opacity(0.35), tint], center: .center), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90 + turn))
            }
            .opacity(indeterminate || progress > 0 ? 1 : 0)
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 84, height: 84)
                .shadow(color: tint.opacity(0.35), radius: 14, y: 6)
                .scaleEffect(phase == .installing && !reduceMotion ? 0.94 : 1)
            badge.offset(x: 36, y: 36)
        }
        .frame(width: 118, height: 118)
    }

    @ViewBuilder private var badge: some View {
        switch phase {
        case .done, .upToDate:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 28, weight: .semibold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Palette.disk)
                .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(2))
                .symbolEffect(.bounce, value: phase)
                .transition(.scale.combined(with: .opacity))
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 28, weight: .semibold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Palette.danger)
                .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(2))
                .transition(.scale.combined(with: .opacity))
        default:
            EmptyView()
        }
    }

    private var indeterminate: Bool { phase == .checking || phase == .verifying || phase == .installing }

    private var showsSteps: Bool { [.downloading, .verifying, .installing].contains(phase) }

    private var steps: some View {
        let names = [L("下载", "Download"), L("校验", "Verify"), L("安装", "Install"), L("重启", "Relaunch")]
        let at: Int = switch phase { case .downloading: 0; case .verifying: 1; case .installing: 2; default: -1 }
        return HStack(spacing: 6) {
            ForEach(names.indices, id: \.self) { i in
                if i > 0 {
                    Capsule().fill(i <= at ? tint : Color.primary.opacity(0.1)).frame(height: 2)
                }
                VStack(spacing: 5) {
                    Circle()
                        .fill(i < at ? tint : (i == at ? tint : Color.primary.opacity(0.12)))
                        .frame(width: 8, height: 8)
                        .overlay(Circle().stroke(tint.opacity(i == at ? 0.3 : 0), lineWidth: 5))
                    Text(names[i])
                        .font(.caption2.weight(i == at ? .semibold : .regular))
                        .foregroundStyle(i <= at ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                        .fixedSize()
                }
            }
        }
        .padding(.horizontal, 8)
    }

    private var notesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("更新内容", "What's new"))
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
            }
            if let h = u.notes.headline {
                Text(h).font(.headline)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(u.notes.items.enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Circle().fill(Palette.theme.opacity(0.8)).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                            Text(line).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if u.notes.items.isEmpty && u.notes.headline == nil {
                        Text(phase == .upToDate ? L("没有新内容", "Nothing new") : "—").font(.callout).foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
        }
        .padding(14)
        .frame(height: 158, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
        .opacity(phase == .checking ? 0.4 : 1)
    }

    private var versionPill: String {
        switch phase {
        case .done, .upToDate: return u.current
        default: return "\(u.current) → \(target)"
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 10) {
            switch phase {
            case .offer:
                Button(L("稍后", "Later")) { UpdateWindow.close() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(PillButton(prominent: false))
                Button(L("立即更新", "Update now")) { u.install() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(PillButton(prominent: true))
            case .downloading, .verifying:
                Button(L("后台继续", "Continue in background")) { UpdateWindow.close() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(PillButton(prominent: false))
            case .installing, .checking:
                Button(L("请稍候", "One moment")) {}
                    .buttonStyle(PillButton(prominent: false))
                    .disabled(true)
            case .failed:
                Button(L("关闭", "Close")) { UpdateWindow.close() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(PillButton(prominent: false))
                Button(L("重试", "Retry")) { u.retry() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(PillButton(prominent: true))
            case .done, .upToDate:
                Button(L("好", "Done")) { UpdateWindow.close() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(PillButton(prominent: true))
            }
        }
        .frame(height: 36)
    }

    private var backdrop: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            RadialGradient(colors: [tint.opacity(0.18), .clear], center: .init(x: 0.5, y: 0.08), startRadius: 0, endRadius: 260)
        }
        .ignoresSafeArea()
    }

    // MARK: Copy

    private var title: String {
        switch phase {
        case .checking: return L("正在检查", "Checking")
        case .upToDate: return L("已是最新", "Up to date")
        case .offer, .downloading, .verifying: return "Peekaboo \(target)"
        case .installing: return L("马上回来", "Back in a moment")
        case .done: return L("已更新到 \(u.current)", "Updated to \(u.current)")
        case .failed: return L("更新没完成", "Update stopped")
        }
    }

    private var status: String {
        switch u.state {
        case .downloading:
            let total = u.expected > 0 ? " / \(Fmt.bytes(u.expected))" : ""
            return "\(Fmt.bytes(u.received))\(total)"
        case .verifying: return L("校验文件", "Verifying")
        case .installing: return L("设置和权限都会保留", "Settings and permissions stay")
        case .failed(let msg): return msg
        case .ready: return L("已下载好", "Downloaded")
        case .available: return u.size > 0 ? Fmt.bytes(u.size) : " "
        case .upToDate: return "Peekaboo \(u.current)"
        default: return phase == .done ? L("一切都在原处", "Everything is where you left it") : " "
        }
    }
}

/// Wide rounded buttons for the update page.
private struct PillButton: ButtonStyle {
    let prominent: Bool
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration c: Configuration) -> some View {
        c.label
            .font(.system(size: 13, weight: .semibold))
            .frame(maxWidth: .infinity, minHeight: 34)
            // The mono theme fills with the text colour, so flip the label to the background colour.
            .foregroundStyle(prominent ? AnyShapeStyle(AppSettings.shared.themeColor == .mono ? Color(nsColor: .windowBackgroundColor) : .white) : AnyShapeStyle(.primary))
            .background(
                Capsule().fill(prominent ? AnyShapeStyle(Palette.theme.gradient) : AnyShapeStyle(Color.primary.opacity(0.07)))
            )
            .opacity(enabled ? (c.isPressed ? 0.8 : 1) : 0.55)
            .scaleEffect(c.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: c.isPressed)
            .contentShape(Capsule())
    }
}

@MainActor
enum UpdateWindow {
    private(set) static var window: NSWindow?

    static func show() {
        if window == nil {
            let host = NSHostingController(rootView: UpdateView().environment(AppState.shared))
            host.sizingOptions = [.preferredContentSize]
            let w = NSWindow(contentViewController: host)
            w.title = L("Peekaboo 更新", "Peekaboo Update")
            w.styleMask = [.titled, .closable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.standardWindowButton(.miniaturizeButton)?.isHidden = true
            w.standardWindowButton(.zoomButton)?.isHidden = true
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    static func close() {
        window?.close()
        // The "updated" page is shown once.
        if Updater.shared.updatedTo != nil, Updater.shared.state == .idle || Updater.shared.state == .upToDate {
            UserDefaults.standard.removeObject(forKey: "update.updatedAt")
        }
        if WindowManager.shared.window?.isVisible != true { NSApp.setActivationPolicy(.accessory) }
    }

    /// `--update-preview <dir>`: renders every step to PNG, no network.
    static func renderPreviews(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let md = """
        **新功能：静默更新 What's new: Quiet updates**
        - 新版本在后台下好，离开电脑时自动换上 · Updates download in the background and install while you're away
        - 全新更新页面：下载、校验、安装一页看完 · A new update page that follows every step
        - 界面文案精简 · Tighter copy across the app

        **下载 Download**
        - macOS 14+：`Peekaboo.dmg`
        """
        let u = Updater.shared
        let cur = u.current
        let cases: [(String, () -> Void)] = [
            ("1-offer", { u.preview(.available(version: "9.9.0"), notes: md, expected: 31_400_000) }),
            ("2-downloading", { u.preview(.downloading(0.62), notes: md, received: 19_500_000, expected: 31_400_000) }),
            ("3-verifying", { u.preview(.verifying, notes: md, expected: 31_400_000) }),
            ("4-installing", { u.preview(.installing, notes: md, expected: 31_400_000) }),
            ("5-done", { u.preview(.idle, notes: md, updatedTo: cur) }),
            ("6-failed", { u.preview(.failed(L("文件校验不通过", "Checksum mismatch")), notes: md, expected: 31_400_000) }),
            ("7-uptodate", { u.preview(.upToDate, notes: "") }),
        ]
        for (name, setup) in cases {
            setup()
            for dark in [false, true] {
                let host = NSHostingView(rootView: UpdateView().environment(AppState.shared))
                host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                host.frame = NSRect(origin: .zero, size: host.fittingSize)
                let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                w.appearance = host.appearance
                w.contentView = host
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.15))
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name)\(dark ? "-dark" : "").png"))
            }
        }
    }
}
