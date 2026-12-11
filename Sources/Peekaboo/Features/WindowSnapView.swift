import SwiftUI
import AppKit

/// Sidebar page: window layouts, their shortcuts and the drag-to-edge switch.
struct WindowSnapView: View {
    private let groups: [(String, [SnapAction])] = [
        (L("半屏", "Halves"), [.leftHalf, .rightHalf, .topHalf, .bottomHalf]),
        (L("四分之一", "Quarters"), [.topLeft, .topRight, .bottomLeft, .bottomRight]),
        (L("三分之一", "Thirds"), [.leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds]),
        (L("其他", "More"), [.maximize, .center, .restore, .previousDisplay, .nextDisplay]),
    ]

    var body: some View {
        let s = WindowSnapper.shared
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageHeader(title: L("分屏", "Window layout"),
                           subtitle: L("快捷键或拖到屏幕边缘", "Shortcuts or drag to a screen edge")) {
                    Button { s.resetHotkeys() } label: { Label(L("恢复默认快捷键", "Restore default shortcuts"), systemImage: "arrow.counterclockwise") }
                        .controlSize(.large)
                }

                if !s.trusted && !Demo.active {
                    HStack(spacing: 12) {
                        Image(systemName: "accessibility").font(.system(size: 20)).foregroundStyle(Palette.warn)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("需要「辅助功能」权限", "Accessibility permission needed")).font(.headline)
                            Text(L("用于移动和缩放窗口，无需重启",
                                   "To move and resize windows; no restart needed"))
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button(L("去授权", "Grant")) { PermissionKind.accessibility.request() }.buttonStyle(.borderedProminent)
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.warn.opacity(0.1)))
                }

                Card(L("使用方式", "How it works"), symbol: "slider.horizontal.3") {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("快捷键", "Keyboard shortcuts"))
                            Text(L("默认 ⌃⌥ + 方向键或字母，⌫ 清除",
                                   "⌃⌥ + arrow or letter; ⌫ to clear"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 16)
                        Toggle("", isOn: Binding(get: { s.hotkeysEnabled }, set: { s.hotkeysEnabled = $0 })).labelsHidden()
                    }
                    Divider()
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("拖到屏幕边缘自动分屏", "Snap when dragged to a screen edge"))
                            Text(L("边缘半屏 · 角落 1/4 · 顶部铺满 · 底部 1/3",
                                   "Edge half · corner quarter · top max · bottom thirds"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 16)
                        Toggle("", isOn: Binding(get: { s.dragEnabled }, set: { s.dragEnabled = $0 })).labelsHidden()
                    }
                    Divider()
                    HStack(alignment: .center) {
                        Text(L("在菜单栏弹窗显示布局按钮", "Show layouts in the menu bar popover"))
                        Spacer(minLength: 16)
                        Toggle("", isOn: Binding(get: { s.showInPopover }, set: { s.showInPopover = $0 })).labelsHidden()
                    }
                }
                .toggleStyle(.switch)

                ForEach(groups, id: \.0) { g in
                    Card(g.0, symbol: "rectangle.split.2x2") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 12)], spacing: 12) {
                            ForEach(g.1) { a in tile(a) }
                        }
                    }
                }
            }
            .padding(24)
        }
    }

    private func tile(_ a: SnapAction) -> some View {
        let s = WindowSnapper.shared
        return VStack(spacing: 8) {
            Button { s.perform(a, fromPage: true) } label: {
                VStack(spacing: 6) {
                    LayoutGlyph(action: a).frame(width: 92, height: 58)
                    Text(a.title).font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("应用到刚才的窗口", "Apply to the last window"))
            HotkeyRecorder(spec: Binding(get: { s.hotkey(a) }, set: { s.setHotkey(a, $0) }))
                .scaleEffect(0.9)
            if s.failed.contains(a) {
                Text(L("被其他应用占用", "Used by another app")).font(.caption2).foregroundStyle(Palette.danger)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.035)))
        .opacity(s.hotkeysEnabled || a.unit != nil ? 1 : 0.6)
    }
}

/// A tiny screen with the target region filled in.
struct LayoutGlyph: View {
    let action: SnapAction
    var compact = false

    var body: some View {
        GeometryReader { g in
            let r = CGRect(origin: .zero, size: g.size)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: compact ? 4 : 6, style: .continuous).fill(Color.primary.opacity(0.06))
                RoundedRectangle(cornerRadius: compact ? 4 : 6, style: .continuous).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
                if let u = action.unit {
                    let inner = r.insetBy(dx: compact ? 2.5 : 4, dy: compact ? 2.5 : 4)
                    RoundedRectangle(cornerRadius: compact ? 1.5 : 3, style: .continuous)
                        .fill(Palette.theme.gradient)
                        .frame(width: max(inner.width * u.width - 2, 2), height: max(inner.height * u.height - 2, 2))
                        .offset(x: inner.minX + inner.width * u.minX + 1, y: inner.minY + inner.height * u.minY + 1)
                } else if action == .center {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Palette.theme.gradient)
                        .frame(width: r.width * 0.5, height: r.height * 0.56)
                        .offset(x: r.width * 0.25, y: r.height * 0.22)
                } else if let sym = action.symbol {
                    Image(systemName: sym)
                        .font(.system(size: compact ? 12 : 22, weight: .medium))
                        .foregroundStyle(Palette.theme)
                        .frame(width: r.width, height: r.height)
                }
            }
        }
    }
}

/// Layout buttons in the menu bar popover: click one to place the window you were using.
struct PopoverSnapStrip: View {
    @Local private var hovered: SnapAction?
    private let order: [SnapAction] = [
        .leftHalf, .rightHalf, .topHalf, .bottomHalf, .maximize, .center,
        .topLeft, .topRight, .bottomLeft, .bottomRight, .leftTwoThirds, .rightTwoThirds,
        .leftThird, .centerThird, .rightThird, .restore, .previousDisplay, .nextDisplay,
    ]

    var body: some View {
        let s = WindowSnapper.shared
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                Text(L("分屏", "Window layout")).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                Spacer()
                Group {
                    if Demo.active {
                        Text(L("应用到 Safari", "Applies to Safari"))
                    } else if !s.trusted {
                        Text(L("点任意布局去授权", "Click a layout to grant access")).foregroundStyle(Palette.warn)
                    } else if let h = hovered {
                        Text(h.title + (s.hotkey(h).map { "  " + $0.title } ?? ""))
                    } else if let app = s.targetAppName {
                        Text(L("应用到 \(app)", "Applies to \(app)"))
                    }
                }
                .font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
                ForEach(order) { a in
                    Button {
                        StatusItemController.shared.closePopover()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { s.perform(a, fromPage: true) }
                    } label: {
                        LayoutGlyph(action: a, compact: true)
                            .frame(height: 24)
                            .padding(3)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(hovered == a ? Palette.theme.opacity(0.15) : Color.clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovered = $0 ? a : (hovered == a ? nil : hovered) }
                    .help(a.title)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
    }
}
