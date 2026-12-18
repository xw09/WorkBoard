import SwiftUI
import AppKit

// MARK: - Keyboard-First Pending Inbox Triage Mode (⌘T)

struct TriageSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    @Environment(\.colorScheme) var scheme
    @ObservedObject private var companion = CompanionProfile.shared
    @State private var skippedIDs: Set<Int> = []
    @State private var processedCount: Int = 0

    private var queue: [Item] {
        app.rows.filter { $0.plan.lane == 2 && $0.phase.isEmpty && !skippedIDs.contains($0.id) }
    }

    private var current: Item? { queue.first }

    var body: some View {
        VStack(spacing: 16) {
            // Header
            HStack(spacing: 10) {
                MascotSpriteView(size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("待确认 · 极速分拣")
                        .font(.title3.bold())
                    Text(queue.isEmpty ? "收件箱已清空" : "剩余 \(queue.count) 项待分拣 · 本轮已处理 \(processedCount) 项")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !skippedIDs.isEmpty {
                    Button("重看已跳过 (\(skippedIDs.count))") {
                        skippedIDs.removeAll()
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }
                Button("完成 (Esc)") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            if let item = current {
                let parsed = ParsedTitle.parse(item.title)
                let dup = app.duplicateSuggestion(for: item)
                let dupTarget = dup.flatMap { d in app.rows.first(where: { $0.id == d.targetID }) }
                let sourceAct = resolveSourceAction(item.source)

                VStack(alignment: .leading, spacing: 14) {
                    // Metadata row
                    HStack(spacing: 8) {
                        Text(item.key)
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.orange.opacity(0.14), in: Capsule())

                        if let badge = parsed.kind.badge {
                            Text(badge)
                                .font(.caption.bold())
                                .foregroundStyle(parsed.kind.color)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(parsed.kind.color.opacity(0.14), in: Capsule())
                        }

                        if let origin = app.originSummary(for: item) {
                            Text(origin)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        if !item.sourceIsFeishuTask, let url = item.feishuTaskURL {
                            Button("查看飞书任务") { NSWorkspace.shared.open(url) }
                                .controlSize(.small)
                        }
                        if case .codex(let url) = sourceAct {
                            Button { NSWorkspace.shared.open(url) } label: {
                                Label("回到 Codex (O)", systemImage: "arrow.up.right.square")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        } else if case .feishu(let url) = sourceAct {
                            Button { NSWorkspace.shared.open(url) } label: {
                                Label(item.sourceIsFeishuTask ? "查看飞书任务 (O)" : "看飞书原文 (O)", systemImage: "arrow.up.right.square")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    // Main Title
                    Text(parsed.body)
                        .font(.system(size: 18, weight: .semibold))
                        .lineSpacing(5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)

                    // Duplicate Suggestion Callout
                    if let d = dup, let target = dupTarget {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.triangle.merge")
                                .foregroundStyle(.indigo)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("疑似与 \(d.targetKey) 重复")
                                    .font(.caption.bold())
                                    .foregroundStyle(.indigo)
                                Text(d.targetTitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button("按 M 合并到 \(d.targetKey)") {
                                app.mergeTask(item, into: target)
                                processedCount += 1
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.indigo)
                            .controlSize(.small)
                        }
                        .padding(11)
                        .background(Color.indigo.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, minHeight: 175, alignment: .topLeading)
                .background(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(scheme == .dark ? Color(nsColor: .controlBackgroundColor) : Color.white)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09))
                )

                // Keycap Action Bar
                HStack(spacing: 8) {
                    triageBtn(key: "A", title: "下一步", color: app.accentColor) {
                        app.transition(item, to: "待办", note: "极速分拣接受")
                        processedCount += 1
                    }
                    triageBtn(key: "W", title: "等回复", color: .blue) {
                        app.transition(item, to: "等回执", note: "极速分拣转等回复")
                        processedCount += 1
                    }
                    if let target = dupTarget {
                        triageBtn(key: "M", title: "合并 \(target.key)", color: .indigo) {
                            app.mergeTask(item, into: target)
                            processedCount += 1
                        }
                    }
                    triageBtn(key: "X", title: "忽略", color: .secondary) {
                        app.transition(item, to: "已忽略")
                        processedCount += 1
                    }
                    if extractFeishuChatID(item.source) != nil {
                        triageBtn(key: "S", title: "屏蔽此会话", color: .red) {
                            app.muteSourceChat(for: item)
                            processedCount += 1
                        }
                    }
                    Spacer()
                    triageBtn(key: "→", title: "跳过", color: .gray) {
                        skippedIDs.insert(item.id)
                    }
                }
            } else {
                VStack(spacing: 12) {
                    MascotSpriteView(size: 72, animated: true)
                    Text("太棒了，待确认收件箱已全部清完！")
                        .font(.headline)
                    Text("本轮共处理 \(processedCount) 项，\(companion.name)为你鼓掌 ♥")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .padding(22)
        .frame(width: 600)
        .focusable()
        .onKeyPress(characters: CharacterSet(charactersIn: "aAwWmMxXsSoO")) { press in
            guard let item = current else { return .ignored }
            switch press.characters.lowercased() {
            case "a":
                app.transition(item, to: "待办", note: "极速分拣接受")
                processedCount += 1
                return .handled
            case "w":
                app.transition(item, to: "等回执", note: "极速分拣转等回复")
                processedCount += 1
                return .handled
            case "m":
                if let dup = app.duplicateSuggestion(for: item),
                   let target = app.rows.first(where: { $0.id == dup.targetID }) {
                    app.mergeTask(item, into: target)
                    processedCount += 1
                }
                return .handled
            case "x":
                app.transition(item, to: "已忽略")
                processedCount += 1
                return .handled
            case "s":
                if extractFeishuChatID(item.source) != nil {
                    app.muteSourceChat(for: item)
                    processedCount += 1
                }
                return .handled
            case "o":
                if let url = codexThreadURL(item.source) {
                    NSWorkspace.shared.open(url)
                } else if case .feishu(let url) = resolveSourceAction(item.source) {
                    NSWorkspace.shared.open(url)
                }
                return .handled
            default:
                return .ignored
            }
        }
        .onKeyPress(.rightArrow) {
            if let item = current { skippedIDs.insert(item.id) }
            return .handled
        }
        .onKeyPress(.space) {
            if let item = current { skippedIDs.insert(item.id) }
            return .handled
        }
    }

    private func triageBtn(key: String, title: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(key)
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(color.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(color.opacity(0.22)))
        }
        .buttonStyle(.plain)
    }
}
