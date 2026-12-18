import SwiftUI
import AppKit

// MARK: - ⌘K Spotlight-Style Command Palette

struct CommandPaletteSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    @State private var query: String = ""
    @State private var selectedIdx: Int = 0
    @FocusState private var searchFocused: Bool

    private struct Entry: Identifiable {
        let id: String
        let icon: String
        let tint: Color
        let title: String
        let subtitle: String
        let badge: String
        let action: () -> Void
    }

    private var entries: [Entry] {
        var list: [Entry] = []
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)

        // Matching Tasks (including archived & history notes & collaborators!)
        let matchedTasks = app.rows.filter { item in
            if q.isEmpty { return item.plan.lane != 3 }
            let m = app.meta(for: item.id)
            let hist = app.historyIndex[item.id] ?? ""
            let collab = app.collaboratorName(for: item) ?? ""
            let hay = "\(item.key) \(item.title) \(item.state) \(collab) \(m.tags.joined(separator: " ")) \(hist)"
            return hay.localizedCaseInsensitiveContains(q)
        }.prefix(10)

        for item in matchedTasks {
            let parsed = ParsedTitle.parse(item.title)
            let tint = LaneInfo.color(for: item.plan.lane, accent: app.accentColor)
            let collab = app.collaboratorName(for: item).map { " · @\($0)" } ?? ""
            let histMatch: String = {
                guard !q.isEmpty, let hist = app.historyIndex[item.id],
                      !item.title.localizedCaseInsensitiveContains(q),
                      hist.localizedCaseInsensitiveContains(q) else { return "" }
                return " · 命中历史进度"
            }()
            list.append(Entry(
                id: "task-\(item.id)",
                icon: LaneInfo.symbols[item.plan.lane],
                tint: tint,
                title: parsed.body,
                subtitle: "\(item.key) · \(item.state)\(collab) · \(item.plan.reason)\(histMatch)",
                badge: item.key
            ) {
                app.section = item.plan.lane == 3 ? .archive : .board
                app.select(item)
                dismiss()
            })
        }

        // Source group quick filters
        for g in app.topSourceChats.prefix(5) {
            if !q.isEmpty && (g.name.localizedCaseInsensitiveContains(q) || q.contains("群")) {
                list.append(Entry(
                    id: "chat-\(g.id)",
                    icon: "person.2.circle.fill",
                    tint: .teal,
                    title: "筛选来自「\(g.name)」的任务",
                    subtitle: "共 \(g.count) 项活跃任务",
                    badge: "来源群"
                ) {
                    app.filter = .chat(g.id, g.name)
                    app.section = .board
                    dismiss()
                })
            }
        }

        // Collaborator quick filters when searching or browsing
        for c in app.topCollaborators.prefix(5) {
            if !q.isEmpty && (c.name.localizedCaseInsensitiveContains(q) || q.hasPrefix("@")) {
                list.append(Entry(
                    id: "person-\(c.name)",
                    icon: "person.circle.fill",
                    tint: .blue,
                    title: "筛选与「\(c.name)」相关的任务",
                    subtitle: "共 \(c.count) 项活跃任务",
                    badge: "@\(c.name)"
                ) {
                    app.filter = .person(c.name)
                    app.section = .board
                    dismiss()
                })
            }
        }

        // Quick Actions
        let actions: [(String, String, Color, String, () -> Void)] = [
            ("待确认 · 极速键盘分拣模式", "bolt.horizontal.circle.fill", .orange, "⌘T", { dismiss(); app.showTriageSheet = true }),
            ("打开全局随手记（任意 App 可用）", "square.and.pencil", app.accentColor, "⌥Space", { dismiss(); GlobalQuickEntry.shared.show() }),
            ("新增工作任务", "plus.circle.fill", app.accentColor, "⌘N", { dismiss(); app.showNewTaskSheet = true }),
            (app.feishuSyncEnabled ? "立即同步飞书任务" : "导入飞书任务或日历", "arrow.triangle.2.circlepath", .green, "⌘⇧R", {
                dismiss()
                if app.feishuSyncEnabled { app.runFeishu(.sync) }
                else { app.showFilterSheet = true }
            }),
            (app.chatInbox.enabled ? "立即检查飞书聊天" : "设置飞书聊天识别", "bubble.left.and.bubble.right", .teal, "聊天待办", {
                dismiss()
                if app.chatInbox.enabled { app.runChatInbox(.scan) }
                else { app.showFilterSheet = true }
            }),
            ("看板设置与通知", "line.3.horizontal.decrease.circle.fill", .orange, "⌘,", { dismiss(); app.showFilterSheet = true }),
            ("生成今日简报 / 本周复盘（Markdown）", "doc.text.fill", .indigo, "⌘⇧D", { dismiss(); app.showDigestSheet = true }),
            ("切换桌宠悬浮模式", "sparkles", Color(red: 0.94, green: 0.45, blue: 0.58), "桌宠", { dismiss(); Floating.shared.showPetMode() }),
            ("切换桌面悬浮窗", "macwindow.on.rectangle", .teal, "⌘⇧F", { dismiss(); Floating.shared.toggle() }),
            ("立即刷新任务与日程", "arrow.clockwise", .blue, "⌘R", { app.reload(); app.showToast("已刷新"); dismiss() }),
            ("切换至工作看板", "rectangle.3.group.fill", app.accentColor, "⌘1", { app.section = .board; dismiss() }),
            ("切换至日程排程", "calendar.day.timeline.left", .orange, "⌘2", { app.section = .schedule; dismiss() }),
            ("切换至任务清单", "checklist", .blue, "⌘3", { app.section = .list; dismiss() }),
            ("切换至已归档", "archivebox.fill", .secondary, "⌘4", { app.section = .archive; dismiss() }),
            ("外观：跟随 macOS 系统", "circle.lefthalf.filled", .secondary, "外观", { app.appearanceMode = .system; dismiss() }),
            ("外观：浅色模式", "sun.max.fill", .orange, "外观", { app.appearanceMode = .light; dismiss() }),
            ("外观：深色模式", "moon.stars.fill", .indigo, "外观", { app.appearanceMode = .dark; dismiss() }),
            ("自定义看板娘", "pawprint.fill", app.accentColor, "⌘⇧,", { dismiss(); app.showCompanionSettings = true })
        ]

        for (title, icon, tint, badge, fn) in actions {
            if q.isEmpty || title.localizedCaseInsensitiveContains(q) || badge.localizedCaseInsensitiveContains(q) {
                list.append(Entry(id: "act-\(title)", icon: icon, tint: tint, title: title, subtitle: "快捷命令", badge: badge, action: fn))
            }
        }
        return list
    }

    var body: some View {
        let items = entries
        VStack(spacing: 0) {
            // Search Input
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(app.accentColor)
                TextField("搜索任务编号、标题、发送人，或输入命令...", text: $query)
                    .font(.system(size: 15))
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit {
                        if items.indices.contains(selectedIdx) { items[selectedIdx].action() }
                    }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain)
                }
                Text("ESC")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider()

            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.tertiary)
                    Text("没有匹配的任务或命令").font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { idx, entry in
                                let active = idx == selectedIdx
                                Button { entry.action() } label: {
                                    HStack(spacing: 11) {
                                        Image(systemName: entry.icon)
                                            .font(.system(size: 14))
                                            .foregroundStyle(entry.tint)
                                            .frame(width: 22)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.title)
                                                .font(.system(size: 13.5, weight: .medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text(entry.subtitle)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }

                                        Spacer()

                                        Text(entry.badge)
                                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(active ? app.accentColor : .secondary)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(
                                                (active ? app.accentColor.opacity(0.16) : Color.primary.opacity(0.06)),
                                                in: RoundedRectangle(cornerRadius: 5)
                                            )
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(active ? app.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(entry.id)
                                .onHover { h in if h { selectedIdx = idx } }
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 340)
                    .onChange(of: selectedIdx) {
                        if items.indices.contains(selectedIdx) {
                            proxy.scrollTo(items[selectedIdx].id, anchor: .center)
                        }
                    }
                }
            }

            Divider()
            HStack {
                Text("↑↓ 选择 · ↩ 执行 · Esc 关闭")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Text("共 \(items.count) 项结果")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
        }
        .frame(width: 540)
        .onAppear {
            searchFocused = true
            selectedIdx = 0
        }
        .onChange(of: query) { selectedIdx = 0 }
        .onKeyPress(.upArrow) {
            if selectedIdx > 0 { selectedIdx -= 1 }
            return .handled
        }
        .onKeyPress(.downArrow) {
            if selectedIdx < max(0, entries.count - 1) { selectedIdx += 1 }
            return .handled
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
    }
}

// MARK: - Daily Digest / Standup Report Sheet

struct DailyDigestSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    @State private var mode: Int = 0 // 0: 今日简报, 1: 本周复盘
    @State private var includeConfirm = true
    @State private var includeArchive = true
    @State private var copied = false

    private var markdown: String {
        if mode == 1 { return app.generateWeeklyReviewMarkdown() }
        return app.generateDailyDigestMarkdown(includeConfirm: includeConfirm, includeArchive: includeArchive)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(mode == 0 ? "今日工作简报" : "本周工作复盘", systemImage: mode == 0 ? "doc.text.magnifyingglass" : "chart.bar.doc.horizontal.fill")
                    .font(.title3.bold())
                    .foregroundStyle(app.accentColor)
                Spacer()
                Picker("", selection: $mode) {
                    Text("今日简报").tag(0)
                    Text("本周复盘").tag(1)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 170)
                .onChange(of: mode) { copied = false }
            }

            if mode == 0 {
                HStack(spacing: 12) {
                    Toggle("含待确认", isOn: $includeConfirm).toggleStyle(.checkbox).controlSize(.small)
                    Toggle("含已完成", isOn: $includeArchive).toggleStyle(.checkbox).controlSize(.small)
                    Spacer()
                }
            } else {
                let weekDone = app.rows.filter { $0.state == "已完成" && app.weeklyCompletedMap[$0.id] != nil }.count
                HStack(spacing: 14) {
                    Label("本周结项 \(weekDone) 项", systemImage: "checkmark.seal.fill").font(.caption.weight(.semibold)).foregroundStyle(.green)
                    Label("活跃协作人 \(app.topCollaborators.count) 位", systemImage: "person.2.fill").font(.caption.weight(.semibold)).foregroundStyle(.blue)
                    Spacer()
                }
            }

            ScrollView {
                Text(markdown)
                    .font(.system(size: 12.5, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .frame(height: 320)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))

            HStack {
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)

                Spacer()

                Button {
                    copyMarkdown()
                } label: {
                    Label(copied ? "已复制到剪贴板" : "复制 Markdown", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
                .tint(app.accentColor)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 580)
    }

    private func copyMarkdown() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
        copied = true
        app.showToast("已复制今日工作简报（Markdown）")
    }
}

// MARK: - Preferences and opt-in imports

struct InboxFeedbackSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var confirmEnable = false
    @State private var confirmDisable = false

    private var taskSyncPanel: some View {
        let tasks = app.feishuTaskSync
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label("飞书任务 · 本机在办 \(app.feishuTaskCount) 项", systemImage: "checklist")
                    .font(.callout.weight(.semibold))
                Spacer()
                Text(tasks.lastSuccess.map { "上次成功 \(fmt($0, "MM/dd HH:mm:ss"))" } ?? "暂无成功记录")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if let error = app.feishuFailure ?? tasks.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            if let stats = tasks.stats {
                Text("上次读取 \(stats.total) 项 · \(stats.changes)")
                    .monospacedDigit()
                if stats.unresolved > 0 {
                    Text("\(stats.unresolved) 项待核对，请检查待同步列表与飞书任务状态。")
                        .foregroundStyle(.orange)
                }
            }
            Text("手动新建、加入待办或接受候选后，标题、截止日、完成和重开状态会与飞书双向同步。忽略、置顶、备注和标签只在本机生效，忽略不会删除飞书任务。")
                .foregroundStyle(.secondary)
            if !app.pendingFeishuTasks.isEmpty {
                Divider()
                Text("待写入飞书 \(app.pendingFeishuTasks.count) · 异常 \(app.feishuErrorCount) · 含归档任务")
                    .fontWeight(.semibold)
                ForEach(app.pendingFeishuTasks) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        Button {
                            app.search = ""
                            app.confirmSubFilter = .all
                            app.filter = .all
                            app.section = item.plan.lane == 3 ? .archive : .board
                            app.select(item)
                            dismiss()
                        } label: {
                            Text("\(item.key) · \(item.title)").lineLimit(1)
                        }
                        .buttonStyle(.link)
                        .help("查看任务详情")
                        FeishuOutboxView(item: item)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
                }
            }
        }
        .font(.caption)
        .padding(12)
        .background(app.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
    }

    private var feishuControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            ChatInboxPanel()
            Divider()
            HStack {
                Label("飞书任务", systemImage: "checklist").font(.headline)
                Spacer()
                if app.isSyncingFeishu { ProgressView().controlSize(.small) }
                if app.feishuSyncEnabled {
                    Button("立即同步") { app.runFeishu(.sync) }
                    Button("关闭双向同步") { confirmDisable = true }
                } else {
                    Button("启用双向同步") { confirmEnable = true }
                        .buttonStyle(.borderedProminent)
                        .tint(app.accentColor)
                }
            }
            .disabled(app.isSyncingFeishu)
            if app.feishuSyncEnabled {
                Text("仅在应用运行时同步，每分钟检查一次。保存修改后通常在几秒内尝试写入。共享任务的修改对协作者可见，完成状态按飞书规则生效。")
                taskSyncPanel
            } else {
                Text("默认只保存在本机。连接飞书需先安装 lark-cli 并登录自己的账号。双向同步会绑定当前账号，读取由你负责的任务，并将新建或接受的待办写入飞书。")
                Text("修改旧任务的标题、截止日、完成或重开状态也会同步。忽略、置顶、备注和标签只在本机生效。")
            }
            Divider()
            Label("手动导入", systemImage: "square.and.arrow.down").font(.headline)
            HStack {
                Button("只读导入未完成任务") { app.runFeishu(.tasks) }
                    .disabled(app.feishuSyncEnabled)
                Button("导入 7 天日历") { app.runFeishu(.calendar) }
            }
            .disabled(app.isSyncingFeishu)
            Text(app.feishuSyncEnabled
                ? "双向同步已接管任务。日历仍需手动导入，每次会替换上次快照。"
                : "只读导入不会修改飞书。新任务进入「待确认」，已有任务保持不变。日历每次替换上次快照。")
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("看板设置", systemImage: "slider.horizontal.3").font(.title2.bold())
            Toggle("会议和固定任务提前 5 分钟提醒，同时通知新待确认任务与跟进", isOn: $app.notificationsEnabled)
                .help("系统通知可能显示任务标题和跟进摘要。新待确认任务仅提醒需要处理、需要回复两类。")
                .onChange(of: app.notificationsEnabled) {
                    if app.notificationsEnabled { SystemNotificationManager.shared.start() }
                }
            Toggle("完成任务时播放提示音", isOn: $app.celebrationSoundEnabled)
            Toggle("显示看板背景文字", isOn: $app.showBackgroundSlogan)
            Divider()
            ScrollView {
                feishuControls.padding(.trailing, 6)
            }
            .frame(height: app.importMessage.isEmpty ? 318 : 276)
            if !app.importMessage.isEmpty {
                Text(app.importMessage).font(.callout).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text(app.syncText).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .toggleStyle(.checkbox)
        .padding(24)
        .frame(width: 546)
        .alert("启用飞书任务双向同步？", isPresented: $confirmEnable) {
            Button("取消", role: .cancel) {}
            Button("确认启用") { app.runFeishu(.enable) }
        } message: {
            Text("将绑定当前 lark-cli 账号并读取你负责的任务。新建任务、加入待办、接受候选或修改旧任务时，会向飞书写入标题、截止日和完成状态，重开也会同步。共享任务的修改对协作者可见，完成状态按飞书规则生效。备注、标签和置顶仅留在本机。")
        }
        .alert("关闭飞书任务双向同步？", isPresented: $confirmDisable) {
            Button("取消", role: .cancel) {}
            Button("确认关闭") { app.runFeishu(.disable) }
        } message: {
            Text("停止自动同步并取消尚未发出的修改。任务保留在本机，已同步的飞书任务也会保留。")
        }
    }
}
