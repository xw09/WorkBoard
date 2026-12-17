import SwiftUI
import AppKit

// MARK: - 7-Day Visual Schedule View

struct ScheduleView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.colorScheme) var scheme
    @State private var selectedDayKey: String = "ALL"
    @State private var showPinPopover: Bool = false
    @State private var pinTaskID: Int = 0
    @State private var pinDayOffset: Int = 0
    @State private var pinStartMin: Int = 600 // 10:00
    @State private var pinDuration: Int = 45

    private var allSlots: [Block] { app.combinedAgendaSlots }

    private var groupedDays: [(key: String, label: String, blocks: [Block])] {
        var order = [String]()
        var labels = [String: String]()
        var buckets = [String: [Block]]()
        for b in allSlots {
            if buckets[b.dayKey] == nil {
                order.append(b.dayKey)
                labels[b.dayKey] = b.dayLabel
            }
            buckets[b.dayKey, default: []].append(b)
        }
        return order.map { ($0, labels[$0] ?? $0, buckets[$0] ?? []) }
    }

    private var visibleGroups: [(key: String, label: String, blocks: [Block])] {
        if selectedDayKey == "ALL" { return groupedDays }
        return groupedDays.filter { $0.key == selectedDayKey }
    }

    var body: some View {
        let meetingCount = allSlots.filter(\.isMeeting).count
        let taskCount = allSlots.filter { !$0.isMeeting }.count
        let nextCandidates = app.rows.filter { $0.plan.lane == 0 }

        VStack(alignment: .leading, spacing: 14) {
            // Top Summary & Pin Slot Action
            HStack(spacing: 12) {
                HStack(spacing: 16) {
                    scheduleStat(icon: "video.fill", color: .orange, value: "\(meetingCount)", label: "场会议")
                    scheduleStat(icon: "bolt.circle.fill", color: app.accentColor, value: "\(taskCount)", label: "项任务块")
                    if !app.pinnedSlots.isEmpty {
                        scheduleStat(icon: "lock.fill", color: .indigo, value: "\(app.pinnedSlots.count)", label: "已锁定")
                    }
                }

                Spacer()

                if !nextCandidates.isEmpty {
                    Button {
                        if pinTaskID == 0 || !nextCandidates.contains(where: { $0.id == pinTaskID }) {
                            pinTaskID = nextCandidates.first?.id ?? 0
                        }
                        showPinPopover.toggle()
                    } label: {
                        Label("锁定任务到时段", systemImage: "pin.circle.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(app.accentColor)
                    .popover(isPresented: $showPinPopover, arrowEdge: .bottom) {
                        pinSlotPopover(candidates: nextCandidates)
                    }
                }

                HStack(spacing: 6) {
                    Circle().fill(app.agenda.live ? Color.green : Color.orange).frame(width: 7, height: 7)
                    Text(app.agenda.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.05), in: Capsule())
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))

            // Day Filter Pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    dayPill(key: "ALL", title: "全部 7 天", count: allSlots.count)
                    ForEach(groupedDays, id: \.key) { group in
                        let shortTitle = group.label.components(separatedBy: " · ").first ?? group.key
                        dayPill(key: group.key, title: shortTitle, count: group.blocks.count)
                    }
                }
            }

            // Timeline Content
            if visibleGroups.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "calendar.badge.checkmark")
                        .font(.system(size: 32))
                        .foregroundStyle(app.accentColor.opacity(0.7))
                    Text("未来 7 天暂无待排程的会议或任务块")
                        .font(.headline)
                    Text("在「工作看板」新增下一步任务或手动导入飞书日历后，这里会自动按工作日空闲时段排程。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(visibleGroups, id: \.key) { group in
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text(group.label)
                                        .font(.system(size: 14, weight: .semibold))
                                    Spacer()
                                    Text("\(group.blocks.count) 项")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                                .padding(.horizontal, 4)

                                ForEach(group.blocks) { block in
                                    ScheduleBlockRow(block: block)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 16)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 10)
    }

    private func scheduleStat(icon: String, color: Color, value: String, label: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(color).font(.callout)
            Text(value).font(.system(size: 15, weight: .bold, design: .rounded)).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func dayPill(key: String, title: String, count: Int) -> some View {
        let active = selectedDayKey == key
        return Button {
            withAnimation(.snappy(duration: 0.18)) { selectedDayKey = key }
        } label: {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 12.5, weight: active ? .semibold : .medium))
                Text("\(count)")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(active ? Color.white.opacity(0.22) : Color.primary.opacity(0.08), in: Capsule())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(active ? .white : .primary)
            .background(active ? app.accentColor : Color(nsColor: .controlBackgroundColor), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(active ? 0 : 0.08)))
        }
        .buttonStyle(.plain)
    }

    private func pinSlotPopover(candidates: [Item]) -> some View {
        let timePresets: [(String, Int)] = [
            ("09:30", 570), ("10:30", 630), ("11:15", 675),
            ("14:00", 840), ("15:00", 900), ("16:00", 960), ("17:00", 1020)
        ]
        return VStack(alignment: .leading, spacing: 12) {
            Label("手动锁定任务到固定时段", systemImage: "pin.circle.fill")
                .font(.headline)
                .foregroundStyle(app.accentColor)

            Picker("任务", selection: $pinTaskID) {
                ForEach(candidates) { item in
                    Text("\(item.key) · \(ParsedTitle.parse(item.title).body.prefix(22))").tag(item.id)
                }
            }
            .frame(width: 280)

            HStack(spacing: 10) {
                Picker("日期", selection: $pinDayOffset) {
                    Text("今天").tag(0)
                    Text("明天").tag(1)
                    Text("后天").tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 150)

                Picker("时长", selection: $pinDuration) {
                    Text("30m").tag(30)
                    Text("45m").tag(45)
                    Text("60m").tag(60)
                    Text("90m").tag(90)
                }
                .frame(width: 120)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("开始时间").font(.caption).foregroundStyle(.secondary)
                FlowLayout(spacing: 6) {
                    ForEach(timePresets, id: \.1) { label, mins in
                        let active = pinStartMin == mins
                        Button(label) { pinStartMin = mins }
                            .font(.caption.monospacedDigit())
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .foregroundStyle(active ? .white : .primary)
                            .background(active ? app.accentColor : Color.primary.opacity(0.07), in: Capsule())
                            .buttonStyle(.plain)
                    }
                }
            }

            HStack {
                Spacer()
                Button("取消") { showPinPopover = false }
                    .controlSize(.small)
                Button("锁定此时段") {
                    if let d = boardCalendar().date(byAdding: .day, value: pinDayOffset, to: app.now), pinTaskID > 0 {
                        app.pinTaskToSchedule(taskID: pinTaskID, dayKey: fmt(d, "yyyy-MM-dd"), startMin: pinStartMin, durationMin: pinDuration)
                        showPinPopover = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(app.accentColor)
                .controlSize(.small)
            }
        }
        .padding(16)
        .frame(width: 320)
    }
}

struct ScheduleBlockRow: View {
    @EnvironmentObject var app: AppState
    @Environment(\.colorScheme) var scheme
    let block: Block
    @State private var hovered = false

    var body: some View {
        let tint: Color = block.isMeeting ? .orange : app.accentColor
        let linkedTask = block.isMeeting ? nil : app.rows.first(where: { $0.id == block.taskID })
        let isSelected = linkedTask != nil && app.selectedTaskID == linkedTask?.id

        Button {
            if let t = linkedTask { app.select(t) }
        } label: {
            HStack(spacing: 14) {
                // Time Rail
                VStack(alignment: .trailing, spacing: 2) {
                    Text(fmt(block.date, "HH:mm"))
                        .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                    Text(fmt(block.finish, "HH:mm"))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .frame(width: 52, alignment: .trailing)

                // Color Bar
                Capsule()
                    .fill(tint)
                    .frame(width: 4, height: 40)

                // Content
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        if block.isOngoing {
                            Text("进行中")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(tint, in: Capsule())
                        }
                        if let t = linkedTask {
                            Text(t.key)
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(tint)
                            if app.isSlotPinned(taskID: t.id) {
                                Label("已锁定", systemImage: "lock.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.indigo)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Color.indigo.opacity(0.12), in: Capsule())
                            }
                        } else {
                            Label("日历日程", systemImage: "video.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.orange)
                        }
                    }
                    Text(block.title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                Spacer()

                if let t = linkedTask, app.isSlotPinned(taskID: t.id), hovered {
                    Button("解除锁定") {
                        app.unpinTaskFromSchedule(taskID: t.id)
                    }
                    .font(.caption2)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(scheme == .dark ? 0.78 : 1.0))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(
                        isSelected ? app.accentColor : (block.isOngoing ? tint.opacity(0.55) : Color.primary.opacity(hovered ? 0.16 : 0.08)),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeInOut(duration: 0.14)) { hovered = h } }
    }
}

// MARK: - High-Density Task List & Archive View

struct TaskListView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.colorScheme) var scheme
    let isArchive: Bool

    var body: some View {
        let lanesToShow = isArchive ? [3] : [0, 1, 2]
        VStack(spacing: 12) {
            // Controls Bar
            HStack(spacing: 12) {
                if isArchive {
                    let doneCnt = app.archivedItems.filter { $0.state == "已完成" }.count
                    let ignoredCnt = app.archivedItems.filter { $0.state == "已忽略" }.count
                    Label("已完成 \(doneCnt)", systemImage: "checkmark.circle.fill")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.green)
                    Label("已忽略 \(ignoredCnt)", systemImage: "minus.circle.fill")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                } else {
                    Text("共 \(lanesToShow.reduce(0) { $0 + app.items(inLane: $1).count }) 项活跃任务")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Picker("排序", selection: $app.sortMode) {
                    ForEach(SortMode.allCases) { m in
                        Text(m.label).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 260)
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(lanesToShow, id: \.self) { laneIdx in
                        let items = app.items(inLane: laneIdx)
                        if !items.isEmpty || isArchive {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 7) {
                                    Image(systemName: LaneInfo.symbols[laneIdx])
                                        .foregroundStyle(LaneInfo.color(for: laneIdx, accent: app.accentColor))
                                    Text(LaneInfo.names[laneIdx])
                                        .font(.system(size: 14, weight: .semibold))
                                    Text("\(items.count)")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                    Spacer()
                                }
                                .padding(.horizontal, 4)

                                if items.isEmpty {
                                    Text(app.search.isEmpty ? "暂无归档记录" : "没有匹配项")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .padding(24)
                                        .frame(maxWidth: .infinity)
                                        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                                } else {
                                    VStack(spacing: 0) {
                                        ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                            ListTaskRow(item: item, laneIndex: laneIdx, isArchive: isArchive)
                                            if idx < items.count - 1 {
                                                Divider().padding(.leading, 46)
                                            }
                                        }
                                    }
                                    .background(
                                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                                            .fill(Color(nsColor: .controlBackgroundColor).opacity(scheme == .dark ? 0.78 : 1.0))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.1 : 0.08))
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 18)
            }
        }
    }
}

struct ListTaskRow: View {
    @EnvironmentObject var app: AppState
    let item: Item
    let laneIndex: Int
    let isArchive: Bool
    @State private var hovered = false

    var body: some View {
        let tint = LaneInfo.color(for: laneIndex, accent: app.accentColor)
        let meta = app.meta(for: item.id)
        let isSelected = app.selectedTaskID == item.id

        HStack(spacing: 12) {
            // Quick Toggle Complete / Reopen
            Button {
                if isArchive {
                    app.transition(item, to: "待办", note: "从归档重开")
                } else {
                    app.transition(item, to: "已完成")
                }
            } label: {
                Image(systemName: isArchive ? "arrow.uturn.backward.circle.fill" : (item.state == "已完成" ? "checkmark.circle.fill" : "circle"))
                    .font(.system(size: 16))
                    .foregroundStyle(isArchive ? app.accentColor : (item.phase.isEmpty ? tint : Color.secondary.opacity(0.35)))
            }
            .buttonStyle(.plain)
            .disabled(!item.phase.isEmpty)
            .help(isArchive ? "重新打开为待办" : "标记已完成")

            Text(item.key)
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .foregroundStyle(tint)
                .frame(width: 38, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                let parsed = ParsedTitle.parse(item.title)
                HStack(spacing: 6) {
                    if item.priority == 1 {
                        Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.orange)
                    }
                    if let badge = parsed.kind.badge {
                        Text(badge)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(parsed.kind.color)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(parsed.kind.color.opacity(0.12), in: Capsule())
                    }
                    if let sender = parsed.sender {
                        Text(sender)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    Text(parsed.body)
                        .font(.system(size: 13.5, weight: .medium))
                        .strikethrough(item.state == "已忽略", color: .secondary)
                        .foregroundStyle(item.state == "已忽略" ? .secondary : .primary)
                        .lineLimit(1)
                }
                HStack(spacing: 8) {
                    if let pending = item.pendingFeishu {
                        Label(pending.badge, systemImage: pending.error.isEmpty ? "arrow.up.circle" : "exclamationmark.triangle")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(pending.error.isEmpty ? app.accentColor : Color.orange)
                            .help(pending.error.isEmpty ? "正在等待同步到飞书任务" : pending.error)
                    } else if item.isFeishuTask {
                        Label("飞书任务", systemImage: "checklist")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.indigo)
                            .help(app.feishuSyncEnabled ? "标题、截止日与完成状态双向同步" : "双向同步已关闭")
                    }
                    Text(item.plan.reason).font(.caption).foregroundStyle(.secondary)
                    ForEach(meta.tags.prefix(3), id: \.self) { tag in
                        Text("#\(tag)")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(colorForTag(tag))
                    }
                }
            }

            Spacer()

            if !item.phase.isEmpty {
                Text(item.phase)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.14), in: Capsule())
            }

            if !item.due.isEmpty {
                Text(item.due)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Text(item.state)
                .font(.caption.weight(.medium))
                .foregroundStyle(tint)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(tint.opacity(0.12), in: Capsule())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(isSelected ? app.accentColor.opacity(0.1) : (hovered ? Color.primary.opacity(0.03) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { app.select(item) }
        .onHover { hovered = $0 }
    }
}
