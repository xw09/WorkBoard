import SwiftUI
import AppKit

struct FeishuOutboxView: View {
    @EnvironmentObject var app: AppState
    let item: Item

    var body: some View {
        if let pending = item.pendingFeishu {
            VStack(alignment: .leading, spacing: 5) {
                Label("\(pending.badge) · \(pending.fieldNames)",
                      systemImage: pending.error.isEmpty ? "arrow.up.circle" : "exclamationmark.triangle")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(pending.error.isEmpty ? app.accentColor : Color.orange)
                if !pending.error.isEmpty {
                    Text(pending.error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        if pending.isConflict {
                            choice(.remote)
                            choice(.local)
                        } else {
                            choice(.retry)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    private func choice(_ decision: FeishuOutbox.Decision) -> some View {
        Button(decision.label) { app.resolveFeishu(item, decision: decision) }
    }
}

// MARK: - Right-Side Native macOS Task Inspector

struct InspectorView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.colorScheme) var scheme
    let item: Item

    @State private var title: String = ""
    @State private var status: String = "待办"
    @State private var hasDue: Bool = false
    @State private var due: Date = Date()
    @State private var pin: Bool = false
    @State private var note: String = ""
    @State private var newTag: String = ""
    @State private var history: [HistoryEntry] = []
    @State private var errorMessage: String = ""
    @State private var showDelegationBuilder: Bool = false
    @State private var delegateBody: String = ""

    private var meta: TaskMeta { app.meta(for: item.id) }
    private var laneTint: Color { LaneInfo.color(for: item.plan.lane, accent: app.accentColor) }

    var body: some View {
        VStack(spacing: 0) {
            // Inspector Header
            HStack(spacing: 8) {
                Text(item.key)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(laneTint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(laneTint.opacity(0.14), in: Capsule())

                Text(item.plan.reason)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                Button {
                    app.select(nil)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Color.primary.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .help("关闭检查器")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Title Editor
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("任务标题", text: $title, axis: .vertical)
                            .font(.system(size: 16, weight: .semibold))
                            .textFieldStyle(.plain)
                            .lineLimit(1...5)

                        // Source conversation context badge
                        if let originLabel = app.originSummary(for: item) {
                            Label(originLabel, systemImage: originLabel.contains("群聊") ? "person.2.fill" : "person.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        // Source & Feishu / Local Report Action
                        if let action = resolveSourceAction(item.source) {
                            switch action {
                            case .codex(let url):
                                Button { NSWorkspace.shared.open(url) } label: {
                                    Label("回到 Codex 原对话", systemImage: "arrow.up.right.square")
                                }
                                .controlSize(.small)
                                .buttonStyle(.borderedProminent)
                                .tint(.indigo)
                            case .feishu(let url):
                                HStack(spacing: 10) {
                                    Button { NSWorkspace.shared.open(url) } label: {
                                        Label(item.sourceIsFeishuTask ? "查看飞书任务 ↗" : "查看飞书来源 ↗", systemImage: "arrow.up.right.square")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(app.accentColor)
                                    }
                                    .buttonStyle(.plain)
                                    if extractFeishuChatID(item.source) != nil && item.phase.isEmpty {
                                        Button {
                                            app.muteSourceChat(for: item)
                                        } label: {
                                            Label("屏蔽此会话", systemImage: "bell.slash")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                        .help("忽略并降噪此会话的非 @我 消息")
                                    }
                                }
                            case .localPath(let url, let name):
                                Button { NSWorkspace.shared.open(url) } label: {
                                    Label("在 Finder 中打开 \(name) ↗", systemImage: "folder.fill")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(app.accentColor)
                                }
                                .buttonStyle(.plain)
                            }
                        } else if !item.source.isEmpty {
                            Label(item.source, systemImage: "tray")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        if app.feishuSyncEnabled || item.isFeishuTask { feishuTaskDetails }
                    }

                    if codexThreadURL(item.source) != nil {
                        Text("来自本机 Codex 对话。进度和结果可在原对话中查看。")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if title != item.title || status != item.state || !note.isEmpty ||
                        (hasDue ? fmt(due, "yyyy-MM-dd") : "") != item.due || pin != (item.priority == 1) {
                        Label("请先保存任务改动，Codex 会根据新内容分析。", systemImage: "sparkles")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        TaskCodexPanel(item: item).id(item.id)
                    }

                    // New Reply Alert Banner for Waiting Tasks
                    if let alert = app.unseenReplyAlert(for: item) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: "bubble.left.and.exclamationmark.bubble.right.fill")
                                    .foregroundStyle(.green)
                                Text("收到新回执 · \(alert.sender)")
                                    .font(.caption.bold())
                                    .foregroundStyle(.green)
                                Spacer()
                                Text(fmt(Date(timeIntervalSince1970: alert.at), "HH:mm"))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Text(alert.preview)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .lineLimit(3)
                            HStack {
                                Button("标为已阅") { app.dismissReplyAlert(for: item.id) }
                                    .font(.caption2)
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                Spacer()
                                if item.phase.isEmpty {
                                    Button("直接结项 ✓") {
                                        app.dismissReplyAlert(for: item.id)
                                        app.transition(item, to: "已完成", note: "收到回执后结项")
                                    }
                                    .font(.caption2.weight(.semibold))
                                    .buttonStyle(.borderedProminent)
                                    .tint(.green)
                                    .controlSize(.mini)
                                }
                            }
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.green.opacity(0.30)))
                    }

                    // Duplicate Merge Banner if this task overlaps an existing primary task
                    if item.phase.isEmpty,
                       let dup = app.duplicateSuggestion(for: item),
                       let targetItem = app.rows.first(where: { $0.id == dup.targetID }) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.triangle.merge")
                                    .foregroundStyle(.indigo)
                                Text("检测到与 \(dup.targetKey) 内容高度相关")
                                    .font(.caption.bold())
                                    .foregroundStyle(.indigo)
                                Spacer()
                            }
                            Text(dup.targetTitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            HStack {
                                Button("查看 \(dup.targetKey)") { app.select(targetItem) }
                                    .font(.caption2)
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                Spacer()
                                Button("合并到 \(dup.targetKey) 进度") {
                                    app.mergeTask(item, into: targetItem)
                                }
                                .font(.caption2.weight(.semibold))
                                .buttonStyle(.borderedProminent)
                                .tint(.indigo)
                                .controlSize(.mini)
                            }
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.indigo.opacity(0.09), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.indigo.opacity(0.25)))
                    }

                    if showDelegationBuilder {
                        inspectorCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Label("催办草稿 · 仅本机", systemImage: "text.bubble")
                                TextField("输入消息", text: $delegateBody, axis: .vertical)
                                    .lineLimit(2...6)
                                HStack {
                                    Button("收起") { showDelegationBuilder = false }
                                    Spacer()
                                    Button("复制草稿") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(delegateBody, forType: .string)
                                        app.showToast("草稿已复制")
                                    }.disabled(delegateBody.isEmpty)
                                }
                            }
                        }
                    }

                    // Status & Pin
                    inspectorCard {
                        VStack(spacing: 11) {
                            HStack {
                                Label("状态", systemImage: "flag.fill")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Picker("", selection: $status) {
                                    ForEach(Array(Set([item.state, "待办", "进行中", "等回执", "待确认", "已完成", "已忽略"])).sorted(), id: \.self) {
                                        Text($0).tag($0)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 120)
                                .disabled(!item.phase.isEmpty)
                            }

                            Divider()

                            HStack {
                                Label("置顶优先", systemImage: "pin.fill")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Toggle("", isOn: $pin)
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                            }
                        }
                    }

                    // Due Date + Quick Presets
                    inspectorCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("截止日期", systemImage: "calendar")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Toggle("", isOn: $hasDue)
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                            }

                            HStack(spacing: 6) {
                                duePresetBtn("今天", days: 0)
                                duePresetBtn("明天", days: 1)
                                duePresetBtn("3天后", days: 3)
                                if hasDue {
                                    Button("清除") { hasDue = false }
                                        .font(.caption)
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                }
                            }

                            if hasDue {
                                DatePicker("日期", selection: $due, displayedComponents: .date)
                                    .datePickerStyle(.compact)
                                    .labelsHidden()
                            }
                        }
                    }

                    // Local Tags
                    inspectorCard {
                        VStack(alignment: .leading, spacing: 9) {
                            Label("标签分类", systemImage: "tag.fill")
                                .font(.callout)
                                .foregroundStyle(.secondary)

                            FlowLayout(spacing: 6) {
                                ForEach(presetTags, id: \.0) { tag, color in
                                    let selected = meta.tags.contains(tag)
                                    Button {
                                        app.updateMeta(taskID: item.id) { m in
                                            if let idx = m.tags.firstIndex(of: tag) { m.tags.remove(at: idx) }
                                            else { m.tags.append(tag) }
                                        }
                                    } label: {
                                        Text(tag)
                                            .font(.system(size: 11.5, weight: .medium))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3.5)
                                            .foregroundStyle(selected ? .white : color)
                                            .background(selected ? color : color.opacity(0.12), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                                ForEach(meta.tags.filter { t in !presetTags.contains(where: { $0.0 == t }) }, id: \.self) { custom in
                                    let color = colorForTag(custom)
                                    Button {
                                        app.updateMeta(taskID: item.id) { $0.tags.removeAll { $0 == custom } }
                                    } label: {
                                        HStack(spacing: 3) {
                                            Text(custom)
                                            Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                                        }
                                        .font(.system(size: 11.5, weight: .medium))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3.5)
                                        .foregroundStyle(.white)
                                        .background(color, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            HStack(spacing: 6) {
                                TextField("自定义标签...", text: $newTag)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .onSubmit { addCustomTag() }
                                Button("添加") { addCustomTag() }
                                    .controlSize(.small)
                                    .disabled(newTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                    }

                    // Progress Note & Save
                    inspectorCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("添加本机进度记录", systemImage: "text.bubble.fill")
                                .font(.callout)
                                .foregroundStyle(.secondary)

                            TextField("输入最新进展（最多 200 字，⌘↩ 保存）", text: $note, axis: .vertical)
                                .textFieldStyle(.roundedBorder)
                                .lineLimit(2...4)

                            if !errorMessage.isEmpty {
                                Text(errorMessage)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }

                            HStack {
                                Spacer()

                                Button("保存修改") { saveChanges() }
                                    .buttonStyle(.borderedProminent)
                                    .tint(app.accentColor)
                                    .controlSize(.small)
                                    .keyboardShortcut(.return, modifiers: .command)
                            }
                        }
                    }

                    // History Timeline
                    if !history.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("进度时间线")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)

                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(history) { entry in
                                    HStack(alignment: .top, spacing: 8) {
                                        Circle()
                                            .fill(app.accentColor.opacity(0.65))
                                            .frame(width: 6, height: 6)
                                            .padding(.top, 5)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(fmt(Date(timeIntervalSince1970: entry.at), "MM/dd HH:mm"))
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(.tertiary)
                                            Text(entry.note)
                                                .font(.caption)
                                                .foregroundStyle(.primary)
                                                .textSelection(.enabled)
                                        }
                                    }
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(scheme == .dark ? 0.04 : 0.025), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        }
                    }
                }
                .padding(14)
            }
        }
        .frame(width: 336)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { syncFields(from: item) }
        .onChange(of: item.id) { syncFields(from: item) }
        // A timeline refresh must not discard a draft or unrelated changes.
        .onChange(of: item.version) {
            history = (try? DB().readHistory(taskID: item.id, limit: 16)) ?? []
        }
        .onChange(of: item.title) { title = item.title }
        .onChange(of: item.state) { status = item.state }
        .onChange(of: item.priority) { pin = item.priority == 1 }
        .onChange(of: item.due) { syncDue(from: item) }
        .onChange(of: app.nudgeTargetTaskID) {
            if app.nudgeTargetTaskID == item.id {
                applyNudgePreset(for: item)
            }
        }
    }

    private var feishuTaskDetails: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !item.sourceIsFeishuTask, let url = item.feishuTaskURL {
                Button { NSWorkspace.shared.open(url) } label: {
                    Label("查看飞书任务 ↗", systemImage: "checklist")
                        .foregroundStyle(app.accentColor)
                }
                .buttonStyle(.plain)
            }
            if app.feishuSyncEnabled { FeishuOutboxView(item: item) }
            if !app.feishuSyncEnabled {
                Text("双向同步已关闭。看板中的改动只保存在本机。")
            } else if item.isFeishuTask {
                Text("标题、截止日、完成和重开状态双向同步。更改日期会保留原有时分。")
                Text("共享任务的修改对协作者可见，完成状态按飞书规则生效。")
            } else if item.plan.lane == 2 {
                Text("接受为待办后才会同步到飞书任务。")
            } else if item.state != "已忽略" {
                Text("修改标题、截止日或标记完成、重开时，会同步到飞书任务。")
            }
            Text("忽略、置顶、备注和标签只在本机生效。")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func inspectorCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(scheme == .dark ? 0.65 : 0.9))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.09 : 0.07))
            )
    }

    private func duePresetBtn(_ label: String, days: Int) -> some View {
        Button(label) {
            if let d = boardCalendar().date(byAdding: .day, value: days, to: app.now) {
                due = d
                hasDue = true
            }
        }
        .font(.caption)
        .buttonStyle(.bordered)
        .controlSize(.mini)
    }

    private func syncDue(from t: Item) {
        if let d = boardDay(t.due) {
            due = d
            hasDue = true
        } else {
            hasDue = false
            due = Date()
        }
    }

    private func syncFields(from t: Item) {
        title = t.title
        status = t.state
        pin = t.priority == 1
        note = ""
        errorMessage = ""
        showDelegationBuilder = false
        delegateBody = ""
        syncDue(from: t)
        history = (try? DB().readHistory(taskID: t.id, limit: 16)) ?? []
        if app.nudgeTargetTaskID == t.id {
            applyNudgePreset(for: t)
        }
    }

    private func applyNudgePreset(for t: Item) {
        let ageText = app.waitingAge(for: t).map { "（\($0.label)）" } ?? ""
        showDelegationBuilder = true
        delegateBody = "哈喽，方便同步一下「\(ParsedTitle.parse(t.title).body)」目前的进展吗？辛苦啦~"
        app.nudgeTargetTaskID = nil
        if !ageText.isEmpty {
            app.showToast("已生成 \(t.key)\(ageText) 礼貌催办草稿")
        }
    }

    private func addCustomTag() {
        let cleaned = newTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        app.updateMeta(taskID: item.id) { m in
            if !m.tags.contains(cleaned) { m.tags.append(String(cleaned.prefix(16))) }
        }
        newTag = ""
    }

    private func saveChanges() {
        errorMessage = ""
        do {
            try DB().save(
                item,
                title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                state: status,
                due: hasDue ? fmt(due, "yyyy-MM-dd") : "",
                priority: pin ? 1 : 0,
                note: note.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            note = ""
            app.reload()
            history = (try? DB().readHistory(taskID: item.id, limit: 16)) ?? []
            app.showToast("已保存 \(item.key) 更新")
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - New Task Sheet (⌘N)

struct NewTaskSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss

    @State private var title: String = ""
    @State private var pin: Bool = false
    @State private var hasDue: Bool = false
    @State private var due: Date = Date()
    @State private var selectedTags: Set<String> = []
    @State private var note: String = ""
    @State private var error: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("新增工作任务", systemImage: "plus.circle.fill")
                    .font(.title3.bold())
                    .foregroundStyle(app.accentColor)
                Spacer()
                Text(app.feishuSyncEnabled ? "标题、截止日将同步到飞书任务" : "保存在本机")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("任务内容")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("例如：整理本周发布清单", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 14))
            }

            HStack(spacing: 14) {
                Toggle("置顶优先", isOn: $pin)
                    .toggleStyle(.checkbox)

                Spacer()

                Toggle("截止日期", isOn: $hasDue)
                    .toggleStyle(.checkbox)
                DatePicker("", selection: $due, displayedComponents: .date)
                    .labelsHidden()
                    .disabled(!hasDue)
            }

            HStack(spacing: 8) {
                Text("快捷日期:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("今天") { due = app.now; hasDue = true }.controlSize(.small)
                Button("明天") {
                    if let d = boardCalendar().date(byAdding: .day, value: 1, to: app.now) { due = d; hasDue = true }
                }.controlSize(.small)
                Button("3天后") {
                    if let d = boardCalendar().date(byAdding: .day, value: 3, to: app.now) { due = d; hasDue = true }
                }.controlSize(.small)

                Spacer()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("标签（可选）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                FlowLayout(spacing: 6) {
                    ForEach(presetTags, id: \.0) { tag, color in
                        let on = selectedTags.contains(tag)
                        Button {
                            if on { selectedTags.remove(tag) } else { selectedTags.insert(tag) }
                        } label: {
                            Text(tag)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .foregroundStyle(on ? .white : color)
                                .background(on ? color : color.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            TextField("补充进度或备注（可选，最多 200 字）", text: $note)
                .textFieldStyle(.roundedBorder)

            if !error.isEmpty {
                Text(error).font(.caption).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("创建任务") { create() }
                    .buttonStyle(.borderedProminent)
                    .tint(app.accentColor)
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 480)
    }

    private func create() {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let db = try DB()
            let newID = try db.saveAndReturnID(
                nil,
                title: cleaned,
                state: "待办",
                due: hasDue ? fmt(due, "yyyy-MM-dd") : "",
                priority: pin ? 1 : 0,
                note: note.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            if !selectedTags.isEmpty {
                try db.saveMeta(taskID: newID, meta: TaskMeta(tags: Array(selectedTags).sorted()))
            }
            app.reload()
            if let item = app.rows.first(where: { $0.id == newID }) {
                app.select(item)
            }
            app.showToast("已创建任务 T\(newID)")
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Simple Flow Layout for Tag Chips

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 300
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowH: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x + size.width > maxW && x > 0 {
                x = 0
                y += rowH + spacing
                rowH = 0
            }
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
        return CGSize(width: maxW, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowH: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX && x > bounds.minX {
                x = bounds.minX
                y += rowH + spacing
                rowH = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
    }
}
