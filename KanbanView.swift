import SwiftUI
import AppKit

private enum BoardZone: Hashable {
    case lane(Int), viewport(Int), card(Int)
}

// Geometry is an input for the next pointer event. Measuring a resting board
// must not publish state back to the same view that just laid it out.
private final class CardFrameCache {
    var latest: [BoardZone: CGRect] = [:]
}

private struct BoardFrames: PreferenceKey {
    static let defaultValue: [BoardZone: CGRect] = [:]
    static func reduce(value: inout [BoardZone: CGRect], nextValue: () -> [BoardZone: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private extension View {
    func measureZone(_ key: BoardZone) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: BoardFrames.self,
                                       value: [key: proxy.frame(in: .named("kanban-board")).integral])
            }
        }
    }
}

private struct CardDrag {
    let id: Int
    let lane: Int
    var point: CGPoint
}

private struct CardTarget {
    let lane: Int
    let anchor: Int?
    let below: Bool
}

// MARK: - Kanban Workspace

struct KanbanView: View {
    @EnvironmentObject var app: AppState
    @State private var frameCache = CardFrameCache()
    @State private var scrollingFrames: [BoardZone: CGRect]?
    private var frames: [BoardZone: CGRect] { scrollingFrames ?? frameCache.latest }
    @GestureState private var drag: CardDrag?

    private func start(at point: CGPoint) -> CardDrag? {
        for lane in 0..<3 where frames[.viewport(lane)]?.contains(point) == true {
            if let item = app.boardCards(in: lane).first(where: { frames[.card($0.id)]?.contains(point) == true }) {
                return CardDrag(id: item.id, lane: lane, point: point)
            }
        }
        return nil
    }

    private func target(for moving: CardDrag?, at point: CGPoint) -> CardTarget? {
        guard let moving, let lane = (0..<3).first(where: { frames[.lane($0)]?.contains(point) == true }) else {
            return nil
        }
        guard lane == moving.lane else { return CardTarget(lane: lane, anchor: nil, below: false) }
        var last: Int?
        for item in app.boardCards(in: lane) {
            guard let frame = frames[.card(item.id)] else { continue }
            if point.y < frame.midY { return CardTarget(lane: lane, anchor: item.id, below: false) }
            last = item.id
        }
        return CardTarget(lane: lane, anchor: last, below: true)
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named("kanban-board"))
            .updating($drag) { value, state, _ in
                if state == nil { state = start(at: value.startLocation) }
                state?.point = value.location
            }
            .onEnded { value in
                guard let source = drag ?? start(at: value.startLocation),
                      let dest = target(for: source, at: value.location),
                      let item = app.rows.first(where: { $0.id == source.id }),
                      item.plan.lane == source.lane else { return }
                if dest.lane != source.lane {
                    app.transition(item, to: LaneInfo.defaultDropState[dest.lane])
                } else {
                    let ids = app.boardCards(in: dest.lane).map(\.id)
                    guard let anchor = dest.anchor, let index = ids.firstIndex(of: anchor) else { return }
                    app.moveCard(item.id, in: dest.lane, to: index + (dest.below ? 1 : 0), visible: ids)
                }
            }
    }

    @ViewBuilder private var dragPreview: some View {
        if let drag, let item = app.rows.first(where: { $0.id == drag.id }) {
            let dest = target(for: drag, at: drag.point)
            let lane = dest?.lane ?? drag.lane
            let tint = LaneInfo.color(for: lane, accent: app.accentColor)
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.and.down")
                Text(item.key).fontWeight(.semibold)
                Text(lane == drag.lane ? ParsedTitle.parse(item.title).body : "移到「\(LaneInfo.names[lane])」")
                    .lineLimit(1)
            }
            .font(.callout)
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(tint, in: Capsule())
            .shadow(color: .black.opacity(0.16), radius: 5, y: 3)
            .frame(maxWidth: 235)
            .position(x: drag.point.x, y: drag.point.y - 26)
            .allowsHitTesting(false)
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            if app.showBanner {
                IntelligenceHeader()
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            if app.filter != .all || !app.search.isEmpty {
                ActiveFilterBar()
            }

            HStack(alignment: .top, spacing: 14) {
                ForEach(0..<3, id: \.self) { laneIdx in
                    KanbanColumn(
                        laneIndex: laneIdx,
                        items: app.boardCards(in: laneIdx),
                        drag: drag,
                        target: target(for: drag, at: drag?.point ?? .zero),
                        frames: drag == nil ? [:] : frames
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .coordinateSpace(name: "kanban-board")
            .onPreferenceChange(BoardFrames.self) { next in
                frameCache.latest = next
                // Only edge scrolling with a stationary pointer needs a new preview.
                if drag != nil, scrollingFrames != next { scrollingFrames = next }
            }
            .onChange(of: drag?.id) {
                if drag == nil, scrollingFrames != nil { scrollingFrames = nil }
            }
            .simultaneousGesture(moveGesture)
            .overlay { dragPreview }
        }
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .padding(.bottom, 14)
    }
}

// MARK: - Adaptive 7-Day Agenda Header + KPI Ring

struct IntelligenceHeader: View {
    @EnvironmentObject var app: AppState
    @Environment(\.colorScheme) var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Label("未来 7 天排程", systemImage: "calendar")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(app.accentColor)

                HStack(spacing: 5) {
                    Circle()
                        .fill(app.agenda.live ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    Text(app.agenda.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                // Compact Workload KPI Pills
                HStack(spacing: 12) {
                    metricChip(
                        icon: "checkmark.seal.fill",
                        value: "\(app.todayCompleted)",
                        label: "今日结项",
                        color: .green
                    )

                    Divider().frame(height: 16)

                    HStack(spacing: 6) {
                        ZStack {
                            Circle()
                                .stroke(Color.primary.opacity(0.1), lineWidth: 2.5)
                            Circle()
                                .trim(from: 0, to: app.completionRate)
                                .stroke(app.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        .frame(width: 17, height: 17)
                        Text("\(Int(round(app.completionRate * 100)))%")
                            .font(.system(.caption, design: .rounded).weight(.semibold))
                            .monospacedDigit()
                    }
                    .help("总任务完成率")
                }
            }

            agendaPreviewStrip
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(scheme == .dark ? Color(nsColor: .controlBackgroundColor).opacity(0.85) : Color.white.opacity(0.92))
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                app.accentColor.opacity(scheme == .dark ? 0.20 : 0.085),
                                Color.indigo.opacity(scheme == .dark ? 0.08 : 0.03),
                                Color.clear
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            app.accentColor.opacity(scheme == .dark ? 0.35 : 0.24),
                            Color.primary.opacity(scheme == .dark ? 0.10 : 0.07)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        )
        .shadow(color: Color.black.opacity(scheme == .dark ? 0.22 : 0.04), radius: 8, y: 2)
    }

    private func metricChip(icon: String, value: String, label: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(color)
            Text(value)
                .font(.system(.caption, design: .rounded).weight(.bold))
                .monospacedDigit()
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var agendaPreviewStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                if app.combinedAgendaSlots.isEmpty {
                    Text("未来 7 天暂无可显示的排程块")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 10)
                } else {
                    ForEach(app.combinedAgendaSlots.prefix(12)) { block in
                        AgendaMiniCard(block: block)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }
}

struct AgendaMiniCard: View {
    @EnvironmentObject var app: AppState
    @Environment(\.colorScheme) var scheme
    let block: Block

    var body: some View {
        let tint: Color = block.isMeeting ? .orange : app.accentColor
        Button {
            if !block.isMeeting, let item = app.rows.first(where: { $0.id == block.taskID }) {
                app.select(item)
            } else {
                app.section = .schedule
            }
        } label: {
            HStack(spacing: 9) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(tint)
                    .frame(width: 3, height: 34)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(block.when)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(block.isOngoing ? tint : .secondary)
                        Text(block.span)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Image(systemName: block.isMeeting ? "video.fill" : "checklist")
                            .font(.system(size: 10))
                            .foregroundStyle(tint)
                    }
                    Text(block.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .frame(width: 248, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(scheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.9))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(block.isOngoing ? tint.opacity(0.6) : Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .help("\(block.when) \(block.span) · \(block.title)")
    }
}

// MARK: - Active Filter Chip Bar

struct ActiveFilterBar: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                .foregroundStyle(app.accentColor)
                .font(.caption)
            if app.filter != .all {
                Text("筛选：\(app.filter.label)")
                    .font(.caption.weight(.medium))
            }
            if !app.search.isEmpty {
                Text("关键词：「\(app.search)」")
                    .font(.caption.weight(.medium))
            }
            Spacer()
            Button("清除筛选") {
                withAnimation(.snappy(duration: 0.2)) {
                    app.filter = .all
                    app.search = ""
                }
            }
            .font(.caption)
            .buttonStyle(.link)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(app.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

// MARK: - Kanban Column

private struct KanbanColumn: View {
    @EnvironmentObject var app: AppState
    @Environment(\.colorScheme) var scheme
    let laneIndex: Int
    let items: [Item]
    let drag: CardDrag?
    let target: CardTarget?
    let frames: [BoardZone: CGRect]

    private var isTargeted: Bool { target?.lane == laneIndex }

    // Move one row at a time if the pointer rests against a scrolling edge.
    private var edgeCard: Int? {
        guard isTargeted, let drag, drag.lane == laneIndex,
              let view = frames[.viewport(laneIndex)] else { return nil }
        let visible = items.indices.filter { frames[.card(items[$0].id)]?.intersects(view) == true }
        if drag.point.y < view.minY + 18, let top = visible.first, top > 0 {
            return items[top - 1].id
        }
        if drag.point.y > view.maxY - 18, let bottom = visible.last, bottom + 1 < items.count {
            return items[bottom + 1].id
        }
        return nil
    }

    private func card(_ item: Item, tint: Color) -> some View {
        TaskCard(item: item, laneIndex: laneIndex)
            .opacity(drag?.id == item.id ? 0.45 : 1)
            .measureZone(.card(item.id))
            .overlay(alignment: target?.below == true ? .bottom : .top) {
                if let spot = target, spot.lane == laneIndex, spot.anchor == item.id {
                    Capsule()
                        .fill(tint)
                        .frame(height: 3)
                        .offset(y: spot.below ? 4 : -4)
                        .allowsHitTesting(false)
                }
            }
    }

    private var allConfirmInLane: [Item] {
        app.rows.filter { $0.plan.lane == 2 && app.matchesFilter($0) }
    }

    var body: some View {
        let tint = LaneInfo.color(for: laneIndex, accent: app.accentColor)
        VStack(alignment: .leading, spacing: 10) {
            // Column Header
            HStack(spacing: 8) {
                Image(systemName: LaneInfo.symbols[laneIndex])
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
                Text(LaneInfo.names[laneIndex])
                    .font(.system(size: 14.5, weight: .semibold))
                Text("\(items.count)")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(tint.opacity(scheme == .dark ? 0.22 : 0.13), in: Capsule())

                if app.laneOrders[laneIndex] != nil {
                    Button { app.setLaneOrder(nil, lane: laneIndex) } label: {
                        Image(systemName: "arrow.uturn.backward.circle")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(tint)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("恢复本栏建议顺序")
                    .help("本栏已手动排序，点击恢复建议顺序")
                }

                Spacer()

                if laneIndex == 0 {
                    Button {
                        app.newTaskDefaultLane = 0
                        app.showNewTaskSheet = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(tint)
                            .frame(width: 24, height: 24)
                            .background(tint.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("新增待办任务 (⌘N)")
                } else if laneIndex == 2 && !allConfirmInLane.isEmpty {
                    let dupPairs = app.pendingDuplicatePairs
                    HStack(spacing: 5) {
                        Button {
                            app.showTriageSheet = true
                        } label: {
                            Label("分拣", systemImage: "bolt.horizontal.circle.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize()
                                .foregroundStyle(tint)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(tint.opacity(scheme == .dark ? 0.24 : 0.13), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .help("打开键盘极速分拣模式 (⌘T)")

                        if !dupPairs.isEmpty {
                            Button {
                                app.batchMergePendingDuplicates()
                            } label: {
                                Label("合并 \(dupPairs.count)", systemImage: "arrow.triangle.merge")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .lineLimit(1)
                                    .fixedSize()
                                    .foregroundStyle(.indigo)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.indigo.opacity(scheme == .dark ? 0.24 : 0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                            .help("一键将 \(dupPairs.count) 条与已有任务重复的待确认项并入对应主任务进度")
                        }
                        Menu {
                            if !dupPairs.isEmpty {
                                Button("一键合并重复项（\(dupPairs.count) 项 → 对应主任务）") {
                                    app.batchMergePendingDuplicates()
                                }
                                Divider()
                            }
                            let readOnly = allConfirmInLane.filter { ParsedTitle.parse($0.title).kind == .read }
                            if !readOnly.isEmpty {
                                Button("一键忽略全部「需查阅」（\(readOnly.count) 项）") {
                                    app.batchTransition(readOnly, to: "已忽略", note: "批量忽略需查阅消息")
                                }
                            }
                            if !items.isEmpty {
                                Button("一键接受当前列表（\(items.count) 项 → 下一步）") {
                                    app.batchTransition(items, to: "待办", note: "批量确认接受")
                                }
                                Divider()
                                Button("一键忽略当前列表（\(items.count) 项）") {
                                    app.batchTransition(items, to: "已忽略", note: "批量忽略")
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("批量分拣待确认收件箱")
                    }
                } else {
                    Text(LaneInfo.subtitles[laneIndex])
                        .font(.caption2)
                        .lineLimit(1)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 4)

            // Confirm Inbox Sub-Filter Pills (only in 待确认 column when there are action/reply/read items)
            if laneIndex == 2 && !allConfirmInLane.isEmpty {
                let actionCnt = allConfirmInLane.filter { ParsedTitle.parse($0.title).kind == .action }.count
                let replyCnt = allConfirmInLane.filter { ParsedTitle.parse($0.title).kind == .reply }.count
                let readCnt = allConfirmInLane.filter { ParsedTitle.parse($0.title).kind == .read }.count
                if actionCnt > 0 || replyCnt > 0 || readCnt > 0 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            confirmPill(.all, count: allConfirmInLane.count, color: tint)
                            if actionCnt > 0 { confirmPill(.action, count: actionCnt, color: InboxKind.action.color) }
                            if replyCnt > 0 { confirmPill(.reply, count: replyCnt, color: InboxKind.reply.color) }
                            if readCnt > 0 { confirmPill(.read, count: readCnt, color: InboxKind.read.color) }
                        }
                        .padding(.horizontal, 4)
                    }
                }
            }

            // Cards List
            ScrollViewReader { proxy in
                ScrollView {
                    // Use actual card heights, avoiding repeated lazy size estimation
                    // when a label wraps or the inspector changes the column width.
                    VStack(spacing: 9) {
                        ForEach(items) { item in
                            card(item, tint: tint)
                        }
                        if items.isEmpty {
                            VStack(spacing: 6) {
                                Image(systemName: isTargeted ? "arrow.down.circle.fill" : "tray")
                                    .font(.system(size: 20))
                                    .foregroundStyle(isTargeted ? tint : .secondary.opacity(0.45))
                                Text(isTargeted ? "松开以移入「\(LaneInfo.names[laneIndex])」" : (app.search.isEmpty ? "暂无任务" : "没有匹配项"))
                                    .font(.caption)
                                    .foregroundStyle(isTargeted ? tint : .secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.top, 5)
                    .padding(.bottom, 8)
                }
                .measureZone(.viewport(laneIndex))
                .task(id: edgeCard) {
                    guard let id = edgeCard else { return }
                    do { try await Task.sleep(for: .milliseconds(260)) } catch { return }
                    proxy.scrollTo(id)
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    isTargeted
                        ? tint.opacity(scheme == .dark ? 0.16 : 0.09)
                        : (scheme == .dark
                            ? Color.white.opacity(app.showBackgroundSlogan ? 0.022 : 0.036)
                            : Color(red: 0.945, green: 0.958, blue: 0.972).opacity(app.showBackgroundSlogan ? 0.26 : 0.56))
                )
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .onTapGesture {
                    if app.selectedTaskID != nil || app.inspectorVisible {
                        app.select(nil)
                    }
                }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    isTargeted ? tint.opacity(0.65) : Color.primary.opacity(scheme == .dark ? 0.08 : 0.055),
                    style: isTargeted ? StrokeStyle(lineWidth: 1.5, dash: [5, 3]) : StrokeStyle(lineWidth: 1)
                )
                .allowsHitTesting(false)
        )
        .measureZone(.lane(laneIndex))
    }

    private func confirmPill(_ sub: ConfirmSubFilter, count: Int, color: Color) -> some View {
        let active = app.confirmSubFilter == sub
        return Button {
            withAnimation(.snappy(duration: 0.18)) { app.confirmSubFilter = sub }
        } label: {
            HStack(spacing: 3) {
                Text(sub.rawValue)
                Text("\(count)").monospacedDigit().opacity(0.85)
            }
            .font(.system(size: 10.5, weight: active ? .semibold : .medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(active ? .white : color)
            .background(active ? color : color.opacity(scheme == .dark ? 0.18 : 0.11), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Task Card

struct TaskCard: View {
    @EnvironmentObject var app: AppState
    @Environment(\.colorScheme) var scheme
    let item: Item
    let laneIndex: Int
    @State private var hovered = false

    private var tint: Color { LaneInfo.color(for: laneIndex, accent: app.accentColor) }
    private var meta: TaskMeta { app.meta(for: item.id) }
    private var parsed: ParsedTitle { ParsedTitle.parse(item.title) }
    private var sourceAction: SourceAction? { resolveSourceAction(item.source) }
    private var isSelected: Bool { app.selectedTaskID == item.id }
    private var isUrgent: Bool {
        if let d = dueDateDaysOffset(item.due, now: app.now), d <= 0 { return true }
        return item.plan.reason.contains("逾期") || item.plan.reason.contains("今天")
    }

    var body: some View {
        Button { app.select(item) } label: {
            VStack(alignment: .leading, spacing: 8) {
                // Top Meta Row
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(hovered ? tint : Color.secondary.opacity(0.48))
                        .help("上下拖动调整顺序，拖到其他栏更改状态")
                        .accessibilityHidden(true)
                    Text(item.key)
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(tint.opacity(scheme == .dark ? 0.22 : 0.11), in: RoundedRectangle(cornerRadius: 5, style: .continuous))

                    if let badge = parsed.kind.badge {
                        Text(badge)
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(parsed.kind.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(parsed.kind.color.opacity(scheme == .dark ? 0.22 : 0.12), in: Capsule())
                    }

                    if let sender = parsed.sender {
                        Text(sender)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if item.priority == 1 {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                    }

                    Spacer(minLength: 4)

                    if hovered {
                        quickActions
                            .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    } else {
                        HStack(spacing: 5) {
                            if parsed.kind == .normal {
                                Text(item.state)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(tint)
                            }
                        }
                    }
                }

                // Clean Title
                Text(parsed.body)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineSpacing(3.5)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                // Duplicate / Related Merge Suggestion Pill (for 待确认 cards)
                if laneIndex == 2, item.phase.isEmpty,
                   let dup = app.duplicateSuggestion(for: item),
                   let targetItem = app.rows.first(where: { $0.id == dup.targetID }) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.merge")
                            .font(.system(size: 10, weight: .semibold))
                        Text("疑似与 \(dup.targetKey) 重复")
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Button("合并") {
                            app.mergeTask(item, into: targetItem)
                        }
                        .font(.system(size: 10.5, weight: .bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.indigo, in: Capsule())
                        .foregroundStyle(.white)
                        .buttonStyle(.plain)
                    }
                    .foregroundStyle(.indigo)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.indigo.opacity(scheme == .dark ? 0.2 : 0.085), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .help("并入 \(dup.targetKey)：\(dup.targetTitle)")
                }

                if !meta.tags.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(meta.tags.prefix(3), id: \.self) { tag in
                            let tc = colorForTag(tag)
                            Text(tag)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(tc)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(tc.opacity(scheme == .dark ? 0.22 : 0.11), in: Capsule())
                        }
                    }
                }

                if let pending = item.pendingFeishu {
                    Label(pending.badge, systemImage: pending.error.isEmpty ? "arrow.up.circle" : "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(pending.error.isEmpty ? app.accentColor : Color.orange)
                        .help(pending.error.isEmpty ? "正在等待同步到飞书任务" : pending.error)
                }

                // Footer Row
                HStack(spacing: 6) {
                    if let alert = app.unseenReplyAlert(for: item) {
                        Label("有新回执", systemImage: "bubble.left.and.exclamationmark.bubble.right.fill")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.green, in: Capsule())
                            .help("\(alert.sender)：\(alert.preview)")
                    } else if let age = app.waitingAge(for: item) {
                        Label(age.label, systemImage: "hourglass")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(age.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(age.color.opacity(0.12), in: Capsule())
                    } else {
                        Text(item.plan.reason)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(isUrgent ? Color.red : tint.opacity(0.9))
                    }

                    if let del = app.delegations[item.id] {
                        Label("\(del.phase) · \(app.displayName(for: del.peer))", systemImage: "paperplane.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    }

                    Spacer(minLength: 4)

                    if let action = sourceAction {
                        sourceChip(action)
                    }

                    if !item.sourceIsFeishuTask, let url = item.feishuTaskURL {
                        Button { NSWorkspace.shared.open(url) } label: {
                            Image(systemName: "checklist").foregroundStyle(.indigo)
                        }
                        .buttonStyle(.plain)
                        .help("在飞书中打开任务详情")
                        .accessibilityLabel("打开飞书任务")
                    }

                    if !item.due.isEmpty {
                        dueBadge(item.due)
                    } else if sourceAction == nil {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.quaternary)
                    }
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(
                        scheme == .dark
                            ? Color(nsColor: .controlBackgroundColor).opacity(hovered ? 0.88 : (app.showBackgroundSlogan ? 0.56 : 0.78))
                            : Color.white.opacity(hovered ? 0.90 : (app.showBackgroundSlogan ? 0.62 : 0.96))
                    )
            }
            .overlay(alignment: .leading) {
                if item.priority == 1 || isUrgent || parsed.kind == .reply || parsed.kind == .action {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(isUrgent ? Color.red : (item.priority == 1 ? Color.orange : parsed.kind.color))
                        .frame(width: 3)
                        .padding(.vertical, 9)
                        .padding(.leading, 2)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? app.accentColor
                            : (hovered ? tint.opacity(0.45) : Color.primary.opacity(scheme == .dark ? 0.11 : 0.075)),
                        lineWidth: isSelected ? 1.75 : 1
                    )
            )
            .shadow(
                color: Color.black.opacity(scheme == .dark ? (hovered ? 0.36 : 0.18) : (hovered ? 0.085 : 0.032)),
                radius: hovered ? 8 : 3,
                y: hovered ? 3 : 1
            )
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeInOut(duration: 0.13)) { hovered = h } }
        .contextMenu { taskContextMenu }
    }

    @ViewBuilder
    private func sourceChip(_ action: SourceAction) -> some View {
        switch action {
        case .codex(let url):
            Button { NSWorkspace.shared.open(url) } label: {
                Label("Codex", systemImage: "arrow.up.right.square")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.indigo)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.indigo.opacity(0.10), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("回到 Codex 原对话")
        case .feishu(let url):
            Button { NSWorkspace.shared.open(url) } label: {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.up.right.square")
                    Text(item.sourceIsFeishuTask ? "飞书任务" : "飞书")
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.055), in: Capsule())
            }
            .buttonStyle(.plain)
            .help(item.sourceIsFeishuTask ? "在飞书中打开任务详情" : "在飞书中打开原消息")
        case .localPath(let url, _):
            Button { NSWorkspace.shared.open(url) } label: {
                HStack(spacing: 3) {
                    Image(systemName: "folder")
                    Text("审查报告")
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.055), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("在 Finder 中打开本地审查目录")
        }
    }

    @ViewBuilder
    private var quickActions: some View {
        HStack(spacing: 4) {
            if laneIndex == 2 {
                cardMiniBtn(icon: "checkmark.circle.fill", color: app.accentColor, help: "接受任务（移入下一步）") {
                    app.transition(item, to: "待办", note: "确认接受")
                }
                cardMiniBtn(icon: "xmark.circle.fill", color: .secondary, help: "忽略任务") {
                    app.transition(item, to: "已忽略")
                }
            } else {
                if laneIndex == 1 && item.state != "进行中" {
                    cardMiniBtn(icon: "bell.badge.fill", color: .orange, help: "生成礼貌催办草稿") {
                        app.startNudge(for: item)
                    }
                }
                cardMiniBtn(icon: "sparkles", color: app.accentColor, help: codexThreadURL(item.source) == nil ? "查看 Codex 分析" : "查看任务详情") {
                    app.select(item)
                }
                cardMiniBtn(icon: item.priority == 1 ? "pin.slash.fill" : "pin.fill", color: .orange, help: item.priority == 1 ? "取消置顶" : "置顶优先") {
                    app.togglePin(item)
                }
                if item.phase.isEmpty {
                    cardMiniBtn(icon: "checkmark.circle.fill", color: .green, help: "标记已完成") {
                        app.transition(item, to: "已完成")
                    }
                }
            }
        }
    }

    private func cardMiniBtn(icon: String, color: Color, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11.5))
                .foregroundStyle(color)
                .frame(width: 22, height: 22)
                .background(color.opacity(0.14), in: Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func dueBadge(_ due: String) -> some View {
        let offset = dueDateDaysOffset(due, now: app.now)
        let color: Color = {
            guard let d = offset else { return .secondary }
            if d < 0 { return .red }
            if d <= 1 { return .orange }
            return .secondary
        }()
        return HStack(spacing: 3) {
            Image(systemName: "calendar")
                .font(.system(size: 9.5))
            Text(due.count >= 10 ? String(due.dropFirst(5)) : due)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(color.opacity(0.12), in: Capsule())
    }

    @ViewBuilder
    private var taskContextMenu: some View {
        Button { app.select(item) } label: { Label("查看 / 编辑详情", systemImage: "sidebar.right") }
        if laneIndex == 1 && item.state != "进行中" {
            Button { app.startNudge(for: item) } label: { Label("生成催办草稿", systemImage: "bell.badge") }
        }
        let ids = app.boardCards(in: laneIndex).map(\.id)
        if let index = ids.firstIndex(of: item.id) {
            Menu("栏内排序") {
                Button("移到最前") { app.moveCard(item.id, in: laneIndex, to: 0, visible: ids) }
                    .disabled(index == 0)
                Button("上移一位") { app.moveCard(item.id, in: laneIndex, to: index - 1, visible: ids) }
                    .disabled(index == 0)
                Button("下移一位") { app.moveCard(item.id, in: laneIndex, to: index + 2, visible: ids) }
                    .disabled(index == ids.count - 1)
                Button("移到最后") { app.moveCard(item.id, in: laneIndex, to: ids.count, visible: ids) }
                    .disabled(index == ids.count - 1)
                Divider()
                Button("恢复本栏建议顺序") { app.setLaneOrder(nil, lane: laneIndex) }
                    .disabled(app.laneOrders[laneIndex] == nil)
            }
        }
        Button { app.togglePin(item) } label: {
            Label(item.priority == 1 ? "取消置顶" : "置顶优先", systemImage: item.priority == 1 ? "pin.slash" : "pin")
        }
        Divider()
        if item.phase.isEmpty {
            Menu("切换状态") {
                ForEach(["待办", "进行中", "等回执", "待确认", "已完成", "已忽略"], id: \.self) { st in
                    Button(st) { app.transition(item, to: st) }
                }
            }
            let mergeTargets = app.activeItems.filter { $0.id != item.id }.prefix(12)
            if !mergeTargets.isEmpty {
                Menu("合并到已有任务") {
                    if let dup = app.duplicateSuggestion(for: item),
                       let best = app.rows.first(where: { $0.id == dup.targetID }) {
                        Button("推荐：\(best.key) \(ParsedTitle.parse(best.title).body.prefix(20))") {
                            app.mergeTask(item, into: best)
                        }
                        Divider()
                    }
                    ForEach(Array(mergeTargets)) { target in
                        Button("\(target.key) · \(ParsedTitle.parse(target.title).body.prefix(22))") {
                            app.mergeTask(item, into: target)
                        }
                    }
                }
            }
        }
        Menu("快速设置截止日期") {
            Button("今天") { app.setDue(item, due: fmt(app.now, "yyyy-MM-dd")) }
            Button("明天") {
                if let d = boardCalendar().date(byAdding: .day, value: 1, to: app.now) {
                    app.setDue(item, due: fmt(d, "yyyy-MM-dd"))
                }
            }
            Button("3 天后") {
                if let d = boardCalendar().date(byAdding: .day, value: 3, to: app.now) {
                    app.setDue(item, due: fmt(d, "yyyy-MM-dd"))
                }
            }
            if !item.due.isEmpty {
                Divider()
                Button("清除截止日期") { app.setDue(item, due: "") }
            }
        }
        Divider()
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("\(item.key) \(item.title)", forType: .string)
            app.showToast("已复制「\(item.key)」标题")
        } label: { Label("复制编号与标题", systemImage: "doc.on.doc") }
        if !item.sourceIsFeishuTask, let url = item.feishuTaskURL {
            Button { NSWorkspace.shared.open(url) } label: { Label("打开飞书任务", systemImage: "checklist") }
        }
        if let action = sourceAction {
            switch action {
            case .codex(let url):
                Button { NSWorkspace.shared.open(url) } label: { Label("回到 Codex 原对话", systemImage: "arrow.up.right.square") }
            case .feishu(let url):
                Button { NSWorkspace.shared.open(url) } label: { Label(item.sourceIsFeishuTask ? "打开飞书任务" : "打开飞书来源", systemImage: "arrow.up.right.square") }
                if extractFeishuChatID(item.source) != nil && item.phase.isEmpty {
                    Button(role: .destructive) {
                        app.muteSourceChat(for: item)
                    } label: {
                        Label("忽略并屏蔽此会话（仅保留 @我）", systemImage: "bell.slash")
                    }
                }
            case .localPath(let url, _):
                Button { NSWorkspace.shared.open(url) } label: { Label("打开本地审查目录", systemImage: "folder") }
            }
        }
    }
}
