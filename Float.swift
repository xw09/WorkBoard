import AppKit
import SwiftUI

// MARK: - macOS Floating Panel Controller

enum FloatingMode: String {
    case full
    case compact
    case pet
}

@MainActor
final class Floating: NSObject, NSWindowDelegate, ObservableObject {
    static let shared = Floating()
    var panel: NSPanel?
    @Published var mode: FloatingMode = .full
    weak var main: NSWindow?
    @Published var isVisible = false

    private var currentSize: CGSize {
        switch mode {
        case .full: return CGSize(width: 348, height: 276)
        case .compact: return CGSize(width: 348, height: 58)
        case .pet: return CGSize(width: 266, height: 84)
        }
    }

    func refreshAppearance() {
        panel?.appearance = AppState.shared.appearanceMode.nsAppearance
    }

    func anchor() {
        guard let p = panel, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let frame = screen.visibleFrame
        let sz = currentSize
        p.setFrame(NSRect(x: frame.maxX - sz.width - 14, y: frame.maxY - sz.height - 14, width: sz.width, height: sz.height), display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func setMode(_ newMode: FloatingMode) {
        mode = newMode
        guard let p = panel else { return }
        let old = p.frame
        let sz = currentSize
        let newX = old.maxX - sz.width
        let newY = old.maxY - sz.height
        p.setFrame(NSRect(x: newX, y: newY, width: sz.width, height: sz.height), display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func showPetMode() {
        mode = .pet
        show()
        setMode(.pet)
    }

    func show() {
        if panel == nil {
            main = main ?? NSApp.windows.first { $0.title == "工作任务看板" } ?? NSApp.mainWindow
            let sz = currentSize
            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: sz.width, height: sz.height),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.isMovableByWindowBackground = true
            p.appearance = AppState.shared.appearanceMode.nsAppearance
            p.contentView = NSHostingView(
                rootView: FloatingMiniView()
                    .environmentObject(AppState.shared)
                    .environmentObject(Floating.shared)
                    .environment(\.locale, zhLocale)
            )
            panel = p
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(reposition),
                name: NSApplication.didChangeScreenParametersNotification,
                object: nil
            )
            anchor()
        }
        panel?.appearance = AppState.shared.appearanceMode.nsAppearance
        panel?.orderFrontRegardless()
        isVisible = true
    }

    func hide() {
        panel?.orderOut(nil)
        isVisible = false
    }

    func toggle() {
        if panel?.isVisible == true { hide() } else { show() }
    }

    @objc func reposition() { anchor() }

    func expand(selecting taskID: Int? = nil) {
        hide()
        NSApp.activate(ignoringOtherApps: true)
        let w = main ?? NSApp.windows.first { $0.title == "工作任务看板" }
        w?.deminiaturize(nil)
        w?.makeKeyAndOrderFront(nil)
        if let id = taskID, let item = AppState.shared.rows.first(where: { $0.id == id }) {
            AppState.shared.select(item)
        }
    }

    func shrink() {
        main = NSApp.keyWindow ?? main ?? NSApp.windows.first { $0.title == "工作任务看板" }
        show()
        main?.miniaturize(nil)
    }
}

// MARK: - Frosted Glass Floating Widget View

struct FloatingMiniView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var floating: Floating
    @Environment(\.colorScheme) var scheme
    @ObservedObject private var companion = CompanionProfile.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var petHover = false

    private var compact: Bool { floating.mode == .compact }

    var body: some View {
        if floating.mode == .pet {
            petModeView
        } else {
            standardFloatingView
        }
    }

    private var petModeView: some View {
        let rose = Color(red: 0.94, green: 0.45, blue: 0.58)
        let topTask = app.nextStepFocus.first
        return HStack(spacing: 10) {
            Button {
                Floating.shared.expand(selecting: topTask?.id)
            } label: {
                MascotSpriteView(size: 56, animated: true)
                    .shadow(color: rose.opacity(0.28), radius: 6, y: 2)
            }
            .buttonStyle(.plain)
            .help("点击\(companion.name)展开主看板")

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(companion.name)
                        .lineLimit(1)
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(rose)
                    if app.unseenReplyCount > 0 {
                        Text("\(app.unseenReplyCount) 新回执")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.green, in: Capsule())
                    } else if let top = topTask {
                        Text(top.key)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(app.accentColor)
                    }
                    Spacer(minLength: 2)
                    if petHover {
                        miniIconBtn("rectangle.expand.vertical", help: "展开完整悬浮窗") {
                            floating.setMode(.full)
                        }
                        miniIconBtn("xmark", help: "隐藏\(companion.name)") {
                            floating.hide()
                        }
                    }
                }

                Button {
                    Floating.shared.expand(selecting: topTask?.id)
                } label: {
                    Text(petHeadline)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 266, height: 84)
        .background {
            VisualEffectView(material: .hudWindow, blendingMode: .behindWindow)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(rose.opacity(scheme == .dark ? 0.32 : 0.24), lineWidth: 1.2)
        )
        .onHover { h in withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) { petHover = h } }
        .preferredColorScheme(app.appearanceMode.colorScheme)
    }

    private var petHeadline: String {
        if let replyItem = app.rows.first(where: { app.unseenReplyAlert(for: $0) != nil }),
           let alert = app.unseenReplyAlert(for: replyItem) {
            return "\(alert.sender) 回复：\(alert.preview)"
        }
        if let nextBlock = app.combinedAgendaSlots.first, nextBlock.start - app.now.timeIntervalSince1970 < 3600 {
            return "\(fmt(nextBlock.date, "HH:mm")) \(nextBlock.title)"
        }
        if let top = app.nextStepFocus.first {
            return ParsedTitle.parse(top.title).body
        }
        return "待办清爽，\(companion.name)陪你听会儿歌 ♪"
    }

    private var standardFloatingView: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Top Bar
            HStack(spacing: 8) {
                MascotSpriteView(size: 26, animated: true)
                if compact {
                    Text(compactTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                } else {
                    Text("接下来")
                        .font(.system(size: 14, weight: .semibold))
                    Text(fmt(app.now, "HH:mm"))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                miniIconBtn("sparkles", help: "切换\(companion.name)极简桌宠挂件") {
                    floating.setMode(.pet)
                }
                miniIconBtn(compact ? "chevron.down" : "chevron.up", help: compact ? "展开悬浮窗" : "折叠为迷你条") {
                    floating.setMode(compact ? .full : .compact)
                }
                miniIconBtn("arrow.up.left.and.arrow.down.right", help: "展开完整看板") {
                    Floating.shared.expand()
                }
                miniIconBtn("xmark", help: "隐藏悬浮窗") {
                    Floating.shared.hide()
                }
            }

            if !compact {
                if !app.combinedAgendaSlots.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(app.combinedAgendaSlots.prefix(3)) { block in
                            FloatingSlotRow(block: block)
                        }
                    }
                } else if !app.nextStepFocus.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(app.nextStepFocus) { item in
                            Button {
                                Floating.shared.expand(selecting: item.id)
                            } label: {
                                HStack(spacing: 8) {
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(app.accentColor)
                                        .frame(width: 3, height: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .lineLimit(1)
                                        Text("\(item.key) · \(item.plan.reason)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(Color.primary.opacity(scheme == .dark ? 0.06 : 0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else {
                    Text("当前暂无待办或后续排程")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                Spacer(minLength: 0)

                Divider()

                HStack(spacing: 8) {
                    Circle()
                        .fill(app.agenda.live ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    Text(app.agenda.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("下一步 \(app.items(inLane: 0).count)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(app.accentColor)
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text("待确认 \(app.items(inLane: 2).count)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 348, height: compact ? 58 : 276)
        .background {
            VisualEffectView(material: .hudWindow, blendingMode: .behindWindow)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.16 : 0.12), lineWidth: 1)
        )
        .preferredColorScheme(app.appearanceMode.colorScheme)
    }

    private var compactTitle: String {
        if let first = app.agenda.slots.first {
            return fmt(first.date, "HH:mm") + "  " + first.title
        }
        if let top = app.nextStepFocus.first {
            return top.key + "  " + top.title
        }
        return "暂无待办安排"
    }

    private func miniIconBtn(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .background(Color.primary.opacity(0.07), in: Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct FloatingSlotRow: View {
    @EnvironmentObject var app: AppState
    @Environment(\.colorScheme) var scheme
    let block: Block

    var body: some View {
        let tint: Color = block.isMeeting ? .orange : app.accentColor
        Button {
            Floating.shared.expand(selecting: block.isMeeting ? nil : block.taskID)
        } label: {
            HStack(spacing: 9) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(block.when)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(block.isOngoing ? tint : .secondary)
                    Text(block.span)
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.primary)
                }
                .frame(width: 74, alignment: .leading)

                Capsule()
                    .fill(tint)
                    .frame(width: 3, height: 28)

                Text(block.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: block.isMeeting ? "video.fill" : "circle.dashed")
                    .font(.system(size: 11))
                    .foregroundStyle(tint)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(scheme == .dark ? 0.06 : 0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(block.title)
    }
}

// MARK: - Native macOS Menu Bar Companion

struct MenuBarPopoverView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var companion = CompanionProfile.shared
    @State private var quickTitle: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 7) {
                MascotSpriteView(size: 24)
                Text("\(companion.name) · 工作任务看板")
                    .lineLimit(1)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(app.accentColor)
                Spacer()
                Text(fmt(app.now, "M月d日 E"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Quick Add Input
            HStack(spacing: 6) {
                TextField(app.feishuSyncEnabled ? "回车新增并同步到飞书任务" : "快速添加待办任务，回车保存...", text: $quickTitle)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .onSubmit { quickAdd() }
                Button { quickAdd() } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderedProminent)
                .tint(app.accentColor)
                .controlSize(.small)
                .disabled(quickTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Divider()

            // Top Next Steps
            Text("下一步建议")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if app.nextStepFocus.isEmpty {
                Text("暂无待执行的下一步任务")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 6) {
                    ForEach(app.nextStepFocus) { item in
                        HStack(spacing: 8) {
                            Button {
                                app.transition(item, to: "已完成")
                            } label: {
                                Image(systemName: "circle")
                                    .foregroundStyle(item.phase.isEmpty ? app.accentColor : Color.secondary.opacity(0.4))
                            }
                            .buttonStyle(.plain)
                            .disabled(!item.phase.isEmpty)
                            .help("标记完成")

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineLimit(1)
                                Text("\(item.key) · \(item.plan.reason)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { Floating.shared.expand(selecting: item.id) }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }

            Divider()

            // Footer Controls
            HStack {
                Button {
                    Floating.shared.expand()
                } label: {
                    Label("打开主看板", systemImage: "macwindow")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    Floating.shared.toggle()
                } label: {
                    Label("悬浮窗", systemImage: "macwindow.on.rectangle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button("退出") { NSApp.terminate(nil) }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 320)
        .preferredColorScheme(app.appearanceMode.colorScheme)
    }

    private func quickAdd() {
        let trimmed = quickTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if (try? DB().save(nil, title: trimmed, state: "待办", due: "", priority: 0, note: "菜单栏快捷新增")) != nil {
            quickTitle = ""
            app.reload()
        }
    }
}
