import SwiftUI
import AppKit
import Carbon
import UserNotifications

// MARK: - macOS Native Notification Manager

@MainActor
final class SystemNotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SystemNotificationManager()

    private var bootstrapped = false
    private var baselineTaskIDs = Set<Int>()
    private var sentKeys = Set<String>()
    private var authorized = false

    func start() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, _ in
            Task { @MainActor in
                self?.authorized = granted
            }
        }
    }

    func evaluate(app: AppState) {
        if !bootstrapped {
            bootstrapped = true
            baselineTaskIDs = Set(app.rows.map(\.id))
            return
        }
        guard app.notificationsEnabled else { return }
        let nowTS = app.now.timeIntervalSince1970

        // 1. Pre-meeting & manually-locked slot 5-minute reminder (never notify rolling auto-scheduled task blocks)
        for block in app.combinedAgendaSlots {
            let isFixedEvent = block.isMeeting || app.isSlotPinned(taskID: block.taskID)
            guard isFixedEvent else { continue }
            let delta = block.start - nowTS
            if delta > 0 && delta <= 300 {
                let key = block.isMeeting
                    ? "mtg-\(block.dayKey)-\(Int(block.start))-\(block.title)"
                    : "pin-\(block.taskID)-\(block.dayKey)-\(Int(block.start))"
                if sentKeys.insert(key).inserted {
                    let mins = max(1, Int(ceil(delta / 60)))
                    post(
                        id: key,
                        title: block.isMeeting ? "⏰ \(mins) 分钟后开会" : "⏰ \(mins) 分钟后进入已锁定任务",
                        body: "\(block.span) · \(block.title)",
                        taskID: block.taskID > 0 ? block.taskID : nil
                    )
                }
            }
        }

        // 2. New peer reply on waiting tasks
        for item in app.rows where item.plan.lane == 1 {
            if let alert = app.unseenReplyAlert(for: item) {
                let key = "reply-\(item.id)-\(Int(alert.at))"
                if sentKeys.insert(key).inserted {
                    post(
                        id: key,
                        title: "💬 \(alert.sender) 回复了 \(item.key)",
                        body: alert.preview,
                        taskID: item.id
                    )
                }
            }
        }

        // 3. New high-intent pending tasks (需要处理 / 需要回复) arriving after launch
        for item in app.rows where item.plan.lane == 2 && !baselineTaskIDs.contains(item.id) {
            baselineTaskIDs.insert(item.id)
            let parsed = ParsedTitle.parse(item.title)
            if parsed.kind == .action || parsed.kind == .reply {
                let key = "new-\(item.id)"
                if sentKeys.insert(key).inserted {
                    let tag = parsed.kind.badge ?? "新消息"
                    let who = parsed.sender.map { " · \($0)" } ?? ""
                    post(
                        id: key,
                        title: "📌 \(tag)\(who)（\(item.key)）",
                        body: parsed.body,
                        taskID: item.id
                    )
                }
            }
        }
    }

    private func post(id: String, title: String, body: String, taskID: Int?) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if let tid = taskID {
            content.userInfo = ["taskID": tid]
        }
        let req = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let taskID = response.notification.request.content.userInfo["taskID"] as? Int
        Task { @MainActor in
            Floating.shared.expand(selecting: taskID)
        }
        completionHandler()
    }
}

// MARK: - Global ⌥Space Quick Entry Panel (Works from Any macOS App)

private final class KeyableQuickPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private var gHotKeyRef: EventHotKeyRef?
private var gHotKeyHandlerRef: EventHandlerRef?

@MainActor
final class GlobalQuickEntry {
    static let shared = GlobalQuickEntry()
    private var panel: KeyableQuickPanel?

    func registerHotKey() {
        guard gHotKeyRef == nil else { return }
        var eventSpec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, _, _ -> OSStatus in
            Task { @MainActor in
                GlobalQuickEntry.shared.toggle()
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &eventSpec, nil, &gHotKeyHandlerRef)
        let hotKeyID = EventHotKeyID(signature: OSType(0x57425145), id: 1) // "WBQE"
        RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey), hotKeyID, GetApplicationEventTarget(), 0, &gHotKeyRef)
    }

    func toggle() {
        if panel?.isVisible == true {
            hide()
        } else {
            show()
        }
    }

    func show() {
        if panel == nil {
            let p = KeyableQuickPanel(
                contentRect: NSRect(x: 0, y: 0, width: 520, height: 158),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.isMovableByWindowBackground = true
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            panel = p
        }
        guard let p = panel else { return }
        p.appearance = AppState.shared.appearanceMode.nsAppearance
        p.contentView = NSHostingView(
            rootView: QuickEntryView(onClose: { [weak self] in self?.hide() })
                .environmentObject(AppState.shared)
                .environment(\.locale, zhLocale)
        )
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let f = screen.visibleFrame
            let w: CGFloat = 520, h: CGFloat = 158
            p.setFrame(NSRect(x: f.midX - w / 2, y: f.maxY - h - 140, width: w, height: h), display: true)
        }
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
    }

    func hide() {
        panel?.orderOut(nil)
    }
}

struct QuickEntryView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.colorScheme) var scheme
    let onClose: () -> Void

    @State private var text: String = ""
    @State private var pin: Bool = false
    @State private var selectedTag: String = ""
    @FocusState private var focused: Bool

    private var parsed: (title: String, due: String) {
        app.parseNaturalQuickTask(text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                MascotSpriteView(size: 32)
                TextField("随手记一条任务…（支持「今天 / 明天 / 12月18日」自动识别截止日）", text: $text)
                    .font(.system(size: 15, weight: .medium))
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { submit() }
                Button { onClose() } label: {
                    Text("ESC")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
            }

            Divider()

            HStack(spacing: 8) {
                Toggle("置顶", isOn: $pin)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)

                if !parsed.due.isEmpty {
                    Label("自动识别截止 \(parsed.due)", systemImage: "calendar.badge.clock")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(app.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(app.accentColor.opacity(0.12), in: Capsule())
                }

                Spacer()

                ForEach(["评测", "交付", "紧急"], id: \.self) { tag in
                    let on = selectedTag == tag
                    let tc = colorForTag(tag)
                    Button(tag) {
                        selectedTag = on ? "" : tag
                    }
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .foregroundStyle(on ? .white : tc)
                    .background(on ? tc : tc.opacity(0.12), in: Capsule())
                    .buttonStyle(.plain)
                }

                Button("保存 ↩") { submit() }
                    .buttonStyle(.borderedProminent)
                    .tint(app.accentColor)
                    .controlSize(.small)
                    .disabled(parsed.title.isEmpty)
            }

            HStack {
                Text(app.feishuSyncEnabled ? "⌥Space 全局随手记 · 保存后将同步到飞书任务" : "全局随手记 · 任意应用按 ⌥Space 随时呼出")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(width: 520, height: 158)
        .background {
            VisualEffectView(material: .hudWindow, blendingMode: .behindWindow)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.16 : 0.12), lineWidth: 1)
        )
        .preferredColorScheme(app.appearanceMode.colorScheme)
        .onAppear { focused = true }
        .onExitCommand { onClose() }
    }

    private func submit() {
        let p = parsed
        guard !p.title.isEmpty else { return }
        do {
            let db = try DB()
            let newID = try db.saveAndReturnID(
                nil,
                title: p.title,
                state: "待办",
                due: p.due,
                priority: pin ? 1 : 0,
                note: "⌥Space 随手记"
            )
            if !selectedTag.isEmpty {
                try db.saveMeta(taskID: newID, meta: TaskMeta(tags: [selectedTag], checklist: [], customMinutes: 0))
            }
            app.reload()
            app.showToast("已记录新任务 T\(newID)")
            onClose()
        } catch {
            app.showToast(error.localizedDescription, isError: true)
        }
    }
}
