import SwiftUI
import AppKit

// MARK: - Sidebar Navigation

struct SidebarView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        VStack(spacing: 0) {
            SidebarMascotCard()

            List {
                Section {
                    ForEach(AppSection.allCases.filter { $0 != .codexRunning || app.codexActivity?.isEmpty == false }) { sec in
                        sidebarNavRow(
                            title: sec.title,
                            icon: sec.symbol,
                            count: count(for: sec),
                            isSelected: app.section == sec && app.filter == .all
                        ) {
                            withAnimation(.snappy(duration: 0.18)) {
                                app.section = sec
                                if sec != .board && sec != .list { app.filter = .all }
                            }
                        }
                    }
                } header: {
                    Text("工作区")
                }

                Section {
                    filterRow(.all, title: "全部活跃", icon: "tray.2.fill", count: app.activeItems.count, tint: app.accentColor)
                    filterRow(.pinned, title: "置顶优先", icon: "pin.fill", count: app.pinnedCount, tint: .orange)
                    filterRow(.urgent, title: "临期 / 逾期", icon: "flame.fill", count: app.urgentCount, tint: .red)
                    if app.feishuSyncEnabled || app.feishuTaskCount > 0 {
                        filterRow(.feishuTasks, title: "飞书任务", icon: "checklist", count: app.feishuTaskCount, tint: .indigo)
                    }
                    if app.chatInbox.enabled || app.chatTaskCount > 0 || app.filter == .chatInbox {
                        filterRow(.chatInbox, title: "聊天待办", icon: "bubble.left.and.bubble.right", count: app.chatTaskCount, tint: .teal)
                    }
                    if app.delegatedCount > 0 { filterRow(.delegated, title: "飞书跟进中", icon: "paperplane.fill", count: app.delegatedCount, tint: .blue) }
                } header: {
                    Text("智能筛选")
                }

                if !app.topSourceChats.isEmpty {
                    Section {
                        ForEach(app.topSourceChats, id: \.id) { grp in
                            filterRow(.chat(grp.id, grp.name), title: grp.name, icon: "person.2.fill", count: grp.count, tint: .teal)
                        }
                    } header: {
                        Text("来源群聊")
                    }
                }

                if !app.topCollaborators.isEmpty {
                    Section {
                        ForEach(app.topCollaborators, id: \.name) { collab in
                            filterRow(.person(collab.name), title: collab.name, icon: "person.fill", count: collab.count, tint: .indigo)
                        }
                    } header: {
                        Text("协作人")
                    }
                }

                if !app.allTags.isEmpty {
                    Section {
                        ForEach(app.allTags, id: \.self) { tag in
                            let cnt = app.activeItems.filter { app.meta(for: $0.id).tags.contains(tag) }.count
                            filterRow(.tag(tag), title: tag, icon: "tag.fill", count: cnt, tint: colorForTag(tag))
                        }
                    } header: {
                        Text("标签")
                    }
                }
            }
            .listStyle(.sidebar)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            sidebarFooter
        }
        .navigationSplitViewColumnWidth(min: 205, ideal: 228, max: 265)
    }

    private func count(for sec: AppSection) -> Int {
        switch sec {
        case .board, .list: return app.activeItems.count
        case .schedule: return app.combinedAgendaSlots.count
        case .archive: return app.archivedItems.count
        case .codexRunning: return app.codexActivity?.count ?? 0
        }
    }

    private func sidebarNavRow(title: String, icon: String, count: Int, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? app.accentColor : .secondary)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? app.accentColor : .secondary)
                }
            }
            .padding(.vertical, 3)
            .padding(.horizontal, 6)
            .background(isSelected ? app.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func filterRow(_ filter: SmartFilter, title: String, icon: String, count: Int, tint: Color) -> some View {
        let isSelected = app.filter == filter && (app.section == .board || app.section == .list)
        return Button {
            withAnimation(.snappy(duration: 0.18)) {
                app.filter = filter
                if filter == .feishuTasks || filter == .chatInbox {
                    app.search = ""
                    app.confirmSubFilter = .all
                }
                if app.section != .board && app.section != .list {
                    app.section = .board
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundStyle(tint)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                if count > 0 || filter == .feishuTasks || filter == .chatInbox {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 3)
            .padding(.horizontal, 6)
            .background(isSelected ? tint.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()

            // Appearance & Accent Controls
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 3) {
                    ForEach(AppearanceMode.allCases) { mode in
                        let active = app.appearanceMode == mode
                        Button {
                            app.appearanceMode = mode
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: mode.symbol).font(.system(size: 10))
                                Text(mode.label).font(.system(size: 10.5, weight: active ? .semibold : .regular))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(active ? Color(nsColor: .controlBackgroundColor) : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .foregroundStyle(active ? .primary : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                HStack(spacing: 8) {
                    Text("主题色")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    ForEach(AccentTheme.allCases) { theme in
                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) { app.accentTheme = theme }
                        } label: {
                            Circle()
                                .fill(theme.color)
                                .frame(width: 14, height: 14)
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.primary.opacity(app.accentTheme == theme ? 0.85 : 0), lineWidth: 1.8)
                                        .padding(-2)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(theme.label)
                    }
                }
            }

            Divider()

            // Local status and preferences
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(app.syncWarn ? Color.orange : Color.green)
                        .frame(width: 7, height: 7)
                    Text(app.isSyncingFeishu ? "正在处理飞书请求…" : app.syncText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        if app.feishuSyncEnabled { app.runFeishu(.sync) }
                        else { app.showFilterSheet = true }
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11))
                            .foregroundStyle(app.isSyncingFeishu ? app.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(app.isSyncingFeishu)
                    .help(app.feishuSyncEnabled ? "立即同步飞书任务 (⌘⇧R)" : "导入飞书任务或日历 (⌘⇧R)")
                }

                if !app.pendingFeishuTasks.isEmpty {
                    Button { app.showFilterSheet = true } label: {
                        let issues = app.feishuErrorCount
                        Label("待同步 \(app.pendingFeishuTasks.count)" + (issues > 0 ? " · 异常 \(issues)" : ""),
                              systemImage: issues > 0 ? "exclamationmark.triangle.fill" : "arrow.up.circle")
                            .foregroundStyle(issues > 0 ? Color.orange : app.accentColor)
                            .font(.caption2.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .help("查看待写入飞书的任务和冲突，含已归档任务")
                }

                if app.chatInbox.enabled || app.chatError != nil {
                    Button { app.showFilterSheet = true } label: {
                        let warning = app.chatError != nil
                        let time = app.chatInbox.lastCheck ?? "等待首次检查"
                        Label(app.scanningChats ? "正在检查飞书聊天…" : (warning ? "聊天识别异常 · 查看" : "聊天识别 \(time)"),
                              systemImage: warning ? "exclamationmark.triangle.fill" : "bubble.left.and.bubble.right")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(warning ? Color.orange : .secondary)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help(app.chatError ?? "查看聊天识别记录与设置")
                }

                HStack(spacing: 6) {
                    Button {
                        app.showFilterSheet = true
                    } label: {
                        Label("设置", systemImage: "line.3.horizontal.decrease.circle")
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("打开看板设置、飞书聊天识别、同步与导入")

                    Button {
                        app.showDigestSheet = true
                    } label: {
                        Label("简报", systemImage: "doc.text")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        app.showCompanionSettings = true
                    } label: {
                        Image(systemName: "pawprint.fill")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(app.accentColor)
                    .help("自定义看板娘")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }
}

// MARK: - Live Codex work

private struct CodexActivityView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        let query = app.search.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = app.codexActivity ?? []
        let matches = all.filter { activity in
            let key = activity.taskID.map { "T\($0)" } ?? ""
            return query.isEmpty || activity.title.localizedCaseInsensitiveContains(query)
                || key.localizedCaseInsensitiveContains(query)
        }
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text("执行结束后自动收起。需要自己跟进的工作，可以加入待办。")
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    app.section = .board
                } label: {
                    Label("返回工作看板", systemImage: "arrow.left")
                }
            }
            if app.codexActivity == nil {
                empty("暂时读不到 Codex 活动，稍后会自动重试", icon: "arrow.triangle.2.circlepath")
            } else if all.isEmpty {
                empty("Codex 当前没有正在执行的工作", icon: "checkmark.circle")
            } else if matches.isEmpty {
                empty("没有匹配的活动", icon: "magnifyingglass")
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(matches) { activity in
                            row(activity)
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: 940, maxHeight: .infinity, alignment: .topLeading)
    }

    private func empty(_ title: String, icon: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 32)).foregroundStyle(app.accentColor)
            Text(title).font(.headline).foregroundStyle(.secondary)
            if !app.search.isEmpty {
                Button("清除搜索") { app.search = "" }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ activity: CodexActivity) -> some View {
        HStack(spacing: 16) {
            Circle().fill(.green).frame(width: 7, height: 7)
                .overlay(Circle().stroke(Color.green.opacity(0.16), lineWidth: 5))
            Text(activity.title)
                .font(.system(size: 14, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let url = codexThreadURL("codex://threads/" + activity.thread) {
                Button {
                    if !NSWorkspace.shared.open(url) { app.showToast("无法打开原对话", isError: true) }
                } label: {
                    Label("回到原对话", systemImage: "arrow.up.right")
                }
                .buttonStyle(.link)
                .fixedSize()
            }
            if let taskID = activity.taskID {
                Button("查看 T\(taskID)") {
                    guard let item = app.rows.first(where: { $0.id == taskID }) else {
                        app.showToast("暂时找不到关联任务", isError: true)
                        return
                    }
                    app.select(item)
                }
                .buttonStyle(.bordered)
                .fixedSize()
            } else {
                Button {
                    app.keepCodexActivity(activity)
                } label: {
                    Label("加入待办", systemImage: "plus")
                }
                .help(app.feishuSyncEnabled ? "加入待办并同步到飞书任务" : "加入本机待办")
                .buttonStyle(.borderedProminent)
                .tint(app.accentColor)
                .fixedSize()
            }
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }
}

// MARK: - Main Board Root View

struct Board: View {
    @EnvironmentObject var app: AppState
    @Environment(\.colorScheme) var scheme
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    private var canvasBackground: Color {
        scheme == .dark
            ? Color(nsColor: .windowBackgroundColor)
            : Color(red: 0.985, green: 0.988, blue: 0.992)
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
        } detail: {
            ZStack(alignment: .bottom) {
                HStack(spacing: 0) {
                    mainWorkspace
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if app.inspectorVisible, let selected = app.selectedItem {
                        Divider()
                        InspectorView(item: selected)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }

                // Floating Undo / Feedback Toast
                if let toast = app.toast {
                    ToastPill(toast: toast)
                        .padding(.bottom, 18)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .background(
                ZStack {
                    canvasBackground
                    if app.showBackgroundSlogan && app.section != .codexRunning {
                        BackgroundSloganWatermark()
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if app.selectedTaskID != nil || app.inspectorVisible {
                        app.select(nil)
                    }
                }
            )
            .navigationTitle(app.section.title)
            .navigationSubtitle(fmt(app.now, "M月d日 EEEE"))
            .searchable(text: $app.search, placement: .toolbar,
                        prompt: app.section == .codexRunning ? "搜索活动标题或关联编号" : "搜索编号、标题或标签")
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        app.showCommandPalette = true
                    } label: {
                        Image(systemName: "command")
                    }
                    .help("快速命令与跳转面板 (⌘K)")

                    if app.section == .board {
                        Button {
                            withAnimation(.snappy(duration: 0.22)) { app.showBanner.toggle() }
                        } label: {
                            Image(systemName: app.showBanner ? "calendar.badge.checkmark" : "calendar")
                        }
                        .help(app.showBanner ? "收起未来 7 天排程栏" : "展开未来 7 天排程栏")
                    }

                    Button {
                        Floating.shared.toggle()
                    } label: {
                        Label("悬浮窗", systemImage: "macwindow.on.rectangle")
                    }
                    .help("显示或隐藏桌面悬浮窗 (⌘⇧F)")

                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            if app.inspectorVisible {
                                app.inspectorVisible = false
                            } else {
                                if app.selectedTaskID == nil {
                                    app.selectedTaskID = app.rows.first?.id
                                }
                                app.inspectorVisible = app.selectedTaskID != nil
                            }
                        }
                    } label: {
                        Image(systemName: "sidebar.right")
                    }
                    .help("切换右侧详情检查器 (⌘⇧I)")
                    .disabled(app.section == .codexRunning)

                    Button {
                        app.showNewTaskSheet = true
                    } label: {
                        Label("新增任务", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(app.accentColor)
                    .help("新增工作任务 (⌘N)")
                }
            }
        }
        .frame(minWidth: 960, minHeight: 620)
        .preferredColorScheme(app.appearanceMode.colorScheme)
        .onAppear {
            app.applyAppearance()
            app.reload()
            if app.notificationsEnabled { SystemNotificationManager.shared.start() }
            GlobalQuickEntry.shared.registerHotKey()
        }
        .sheet(isPresented: $app.showNewTaskSheet) {
            NewTaskSheet()
                .environmentObject(app)
                .preferredColorScheme(app.appearanceMode.colorScheme)
        }
        .sheet(isPresented: $app.showCommandPalette) {
            CommandPaletteSheet()
                .environmentObject(app)
                .preferredColorScheme(app.appearanceMode.colorScheme)
        }
        .sheet(isPresented: $app.showDigestSheet) {
            DailyDigestSheet()
                .environmentObject(app)
                .preferredColorScheme(app.appearanceMode.colorScheme)
        }
        .sheet(isPresented: $app.showCompanionSettings) {
            CompanionSettingsView()
        }
        .sheet(isPresented: $app.showFilterSheet) {
            InboxFeedbackSheet()
                .environmentObject(app)
                .preferredColorScheme(app.appearanceMode.colorScheme)
        }
        .sheet(isPresented: $app.showTriageSheet) {
            TriageSheet()
                .environmentObject(app)
                .preferredColorScheme(app.appearanceMode.colorScheme)
        }
    }

    @ViewBuilder
    private var mainWorkspace: some View {
        switch app.section {
        case .board:
            KanbanView()
        case .schedule:
            ScheduleView()
        case .list:
            TaskListView(isArchive: false)
        case .archive:
            TaskListView(isArchive: true)
        case .codexRunning:
            CodexActivityView()
        }
    }
}

// MARK: - Centered Editorial Background Slogan Poster

struct BackgroundSloganWatermark: View {
    @EnvironmentObject var app: AppState
    @Environment(\.colorScheme) var scheme

    private let lines = [
        "今日事，今日先做",
        "明日事，明日另说",
        "无理事，一拖再拖"
    ]

    var body: some View {
        let rose = Color(red: 0.90, green: 0.34, blue: 0.49)
        let inkOpacity = scheme == .dark ? 0.24 : 0.28
        let roseOpacity = scheme == .dark ? 0.48 : 0.50
        let accentOpacity = scheme == .dark ? 0.46 : 0.48

        ZStack {
            // Soft ambient watercolor aura behind center slogan
            RadialGradient(
                colors: [
                    rose.opacity(scheme == .dark ? 0.11 : 0.085),
                    app.accentColor.opacity(scheme == .dark ? 0.09 : 0.07),
                    Color.clear
                ],
                center: UnitPoint(x: 0.50, y: 0.56),
                startRadius: 20,
                endRadius: 360
            )

            VStack(spacing: 20) {
                HStack(spacing: 10) {
                    Rectangle()
                        .fill(app.accentColor.opacity(accentOpacity * 0.7))
                        .frame(width: 34, height: 1)
                    Text("WORK · LIFE")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .tracking(4.5)
                        .foregroundStyle(app.accentColor.opacity(accentOpacity))
                    Rectangle()
                        .fill(app.accentColor.opacity(accentOpacity * 0.7))
                        .frame(width: 34, height: 1)
                }

                VStack(spacing: 14) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                        let isPunchline = idx == lines.count - 1
                        Text(line)
                            .font(.system(size: isPunchline ? 36 : 32, weight: isPunchline ? .bold : .semibold, design: .serif))
                            .tracking(6.0)
                            .foregroundStyle(
                                isPunchline
                                    ? rose.opacity(roseOpacity)
                                    : Color.primary.opacity(inkOpacity)
                            )
                    }
                }
            }
            .multilineTextAlignment(.center)
            .offset(y: 52)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Floating Undo Toast Pill

struct ToastPill: View {
    @EnvironmentObject var app: AppState
    let toast: ToastBanner

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(toast.isError ? .orange : app.accentColor)
            Text(toast.message)
                .font(.system(size: 12.5, weight: .medium))
            if toast.undoTaskID != nil {
                Button("撤销") { app.performUndo() }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(app.accentColor)
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
    }
}

// MARK: - App Entry Point

@main
struct WorkBoard: App {
    @StateObject private var app = AppState.shared

    var body: some Scene {
        Window("工作任务看板", id: "board") {
            Board()
                .environmentObject(app)
                .environment(\.locale, zhLocale)
        }
        .defaultSize(width: 1240, height: 800)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新增任务") { app.showNewTaskSheet = true }
                    .keyboardShortcut("n", modifiers: .command)
            }
            CommandMenu("看板") {
                Button("快速命令面板") { app.showCommandPalette = true }.keyboardShortcut("k", modifiers: .command)
                Button("待确认 · 极速分拣模式") { app.showTriageSheet = true }.keyboardShortcut("t", modifiers: .command)
                Button("全局随手记（⌥Space）") { GlobalQuickEntry.shared.show() }
                Button("生成今日简报 / 本周复盘") { app.showDigestSheet = true }.keyboardShortcut("d", modifiers: [.command, .shift])
                Divider()
                Button("工作看板") { app.section = .board }.keyboardShortcut("1", modifiers: .command)
                Button("日程排程") { app.section = .schedule }.keyboardShortcut("2", modifiers: .command)
                Button("任务清单") { app.section = .list }.keyboardShortcut("3", modifiers: .command)
                Button("已归档") { app.section = .archive }.keyboardShortcut("4", modifiers: .command)
                if app.codexActivity?.isEmpty == false {
                    Button("Codex 进行中") { app.section = .codexRunning }.keyboardShortcut("5", modifiers: .command)
                }
                Divider()
                Button("立即刷新本机数据") { app.reload() }.keyboardShortcut("r", modifiers: .command)
                Button(app.feishuSyncEnabled ? "立即同步飞书任务" : "导入飞书任务或日历…") {
                    if app.feishuSyncEnabled { app.runFeishu(.sync) }
                    else { app.showFilterSheet = true }
                }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(app.isSyncingFeishu)
                if app.chatInbox.enabled {
                    Button("立即检查飞书聊天") { app.runChatInbox(.scan) }
                        .disabled(app.scanningChats || app.changingChatSettings)
                }
                Button("看板设置…") { app.showFilterSheet = true }.keyboardShortcut(",", modifiers: .command)
                Button("切换右侧详情检查器") {
                    withAnimation { app.inspectorVisible.toggle() }
                }.keyboardShortcut("i", modifiers: [.command, .shift])
                    .disabled(app.section == .codexRunning)
                Button("切换悬浮窗") { Floating.shared.toggle() }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                Button("自定义看板娘…") { app.showCompanionSettings = true }
                    .keyboardShortcut(",", modifiers: [.command, .shift])
                Button("切换极简桌宠") { Floating.shared.showPetMode() }
                Button("缩小为悬浮窗") { Floating.shared.shrink() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
            }
        }

        MenuBarExtra {
            MenuBarPopoverView()
                .environmentObject(app)
                .environment(\.locale, zhLocale)
        } label: {
            let nextCount = app.rows.filter { $0.plan.lane == 0 }.count
            Label(nextCount > 0 ? "\(nextCount)" : "", systemImage: "checklist")
        }
        .menuBarExtraStyle(.window)
    }
}
