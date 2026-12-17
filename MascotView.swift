import SwiftUI
import AppKit

// MARK: - Interactive Sidebar Mascot Companion

struct SidebarMascotCard: View {
    @Environment(\.controlActiveState) private var windowState
    @EnvironmentObject var app: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var companion = CompanionProfile.shared
    @State private var editing = false
    @Environment(\.colorScheme) var scheme

    @State private var hop = false
    @State private var celebrating = false
    @State private var showHeart = false
    @State private var petCount = 0
    @State private var customQuote: String? = nil
    @State private var clearQuoteTask: Task<Void, Never>?

    private var petQuotes: [String] {
        [
            "\(companion.name)在这里，陪你把今天搞定 ♪",
            "摸头收到！\(companion.name)陪你先挑最重要的一件开工吧~",
            "\(companion.name)能量注入 ✦ 效率 +100%！",
            "和\(companion.name)一起，喝口水休息一下吧~",
            "每勾掉一件，\(companion.name)都给你鼓掌哦 ♥"
        ]
    }

    private var celebrateQuotes: [String] {
        [
            "太棒了！又搞定一件 ♥ \(companion.name)给你鼓掌~",
            "干得漂亮 ✦ 离今天清零又近一步！",
            "耶！\(companion.name)放礼花庆祝 ♪ 继续保持~"
        ]
    }

    private var statusLine: String {
        if let q = customQuote { return q }
        if app.isSyncingFeishu {
            return "正在处理飞书请求 ♪"
        }
        if app.unseenReplyCount > 0 {
            return "收到 \(app.unseenReplyCount) 条新回执，点我直接看~"
        }
        let dupCnt = app.pendingDuplicatePairs.count
        if dupCnt > 0 {
            return "发现 \(dupCnt) 条重复待确认，点我一键合并~"
        }
        if app.urgentCount > 0 {
            return "有 \(app.urgentCount) 项临期事项，先稳稳拿下它！"
        }
        let pendingCnt = app.rows.filter { $0.plan.lane == 2 }.count
        if pendingCnt > 0 {
            return "待确认有 \(pendingCnt) 条动态，点我极速分拣"
        }
        if app.todayCompleted >= 3 {
            return "今天已结项 \(app.todayCompleted) 项啦，超厉害 ♥"
        }
        let nextCnt = app.rows.filter { $0.plan.lane == 0 }.count
        if nextCnt > 0 {
            return "下一步有 \(nextCnt) 项待推进，\(companion.name)陪着你~"
        }
        return "待办全清空！听会儿歌歇一歇吧 ♪"
    }

    private var bubbleAction: (label: String, run: () -> Void)? {
        guard customQuote == nil else { return nil }
        if app.unseenReplyCount > 0,
           let item = app.rows.first(where: { app.unseenReplyAlert(for: $0) != nil }) {
            return ("看回执", {
                app.section = .board
                app.select(item)
            })
        }
        if !app.pendingDuplicatePairs.isEmpty {
            return ("合并重复", { app.batchMergePendingDuplicates() })
        }
        if app.urgentCount > 0 {
            return ("看临期", {
                app.section = .board
                app.filter = .urgent
            })
        }
        if app.rows.contains(where: { $0.plan.lane == 2 && $0.phase.isEmpty }) {
            return ("极速分拣", { app.showTriageSheet = true })
        }
        return nil
    }

    private var moodBadge: (text: String, color: Color) {
        if celebrating { return ("撒花 ♥", Color(red: 0.94, green: 0.35, blue: 0.55)) }
        if app.isSyncingFeishu { return ("同步中", app.accentColor) }
        if app.unseenReplyCount > 0 { return ("有回执", .green) }
        if app.urgentCount > 0 { return ("紧盯中", Color(red: 0.90, green: 0.30, blue: 0.40)) }
        if app.todayCompleted >= 3 { return ("超开心", .green) }
        return ("值班中", Color(red: 0.92, green: 0.44, blue: 0.56))
    }

    var body: some View {
        let rose = Color(red: 0.94, green: 0.45, blue: 0.58)
        let mood = moodBadge

        HStack(spacing: 9) {
            ZStack {
                MascotSpriteView(size: 56, animated: windowState != .inactive)
                    .id(windowState != .inactive)
                    .scaleEffect(!reduceMotion && hop ? 1.16 : 1.0)
                    .offset(y: !reduceMotion && hop ? -6 : 0)
                    .shadow(color: rose.opacity(scheme == .dark ? 0.32 : 0.18), radius: 5, y: 2)

                if showHeart {
                    Text(celebrating ? "✦" : (petCount % 2 == 0 ? "♥" : "♪"))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(celebrating ? .orange : rose)
                        .offset(x: 20, y: -22)
                        .transition(.scale.combined(with: .opacity))
                }
                if celebrating {
                    Text("♥")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(rose)
                        .offset(x: -20, y: -20)
                        .transition(.scale.combined(with: .opacity))
                    Text("★")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(app.accentColor)
                        .offset(x: 2, y: -27)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: 58, height: 58)
            .contentShape(Rectangle())
            .onTapGesture { petMascot() }
            .help("点我摸摸\(companion.name)")

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Button { editing = true } label: {
                        HStack(spacing: 3) {
                            Text(companion.name)
                                .lineLimit(1)
                                .font(.system(size: 12.5, weight: .bold))
                            Image(systemName: "pencil")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(companion.name) · 自定义看板娘名字和形象")
                    .accessibilityLabel("编辑看板娘 · \(companion.name)")
                    .layoutPriority(1)
                    ViewThatFits(in: .horizontal) {
                        Text(mood.text)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(mood.color)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(mood.color.opacity(scheme == .dark ? 0.22 : 0.13), in: Capsule())
                            .fixedSize()
                        Circle().fill(mood.color).frame(width: 6, height: 6).help(mood.text)
                    }
                    Spacer(minLength: 0)
                    Button {
                        Floating.shared.showPetMode()
                    } label: {
                        Image(systemName: "pip.enter")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("切换\(companion.name)极简桌宠挂件")
                }

                Text(statusLine)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: statusLine)

                if let act = bubbleAction {
                    Button {
                        act.run()
                    } label: {
                        HStack(spacing: 3) {
                            Text(act.label)
                            Image(systemName: "arrow.right").font(.system(size: 8.5, weight: .bold))
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(rose)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(rose.opacity(scheme == .dark ? 0.20 : 0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            rose.opacity(scheme == .dark ? 0.16 : 0.10),
                            app.accentColor.opacity(scheme == .dark ? 0.12 : 0.07)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        }
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(rose.opacity(scheme == .dark ? 0.25 : 0.18), lineWidth: 1)
        )
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .transaction {
            if reduceMotion {
                $0.disablesAnimations = true
                $0.animation = nil
            }
        }
        .sheet(isPresented: $editing) { CompanionSettingsView() }
        .onChange(of: companion.name) { customQuote = nil }
        .onChange(of: app.celebrateCounter) {
            triggerCelebration()
        }
    }

    private func triggerCelebration() {
        customQuote = celebrateQuotes[app.celebrateCounter % celebrateQuotes.count]
        withAnimation(.spring(response: 0.22, dampingFraction: 0.42)) {
            celebrating = true
            hop = true
            showHeart = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.6)) {
                hop = false
            }
        }
        clearQuoteTask?.cancel()
        clearQuoteTask = Task {
            try? await Task.sleep(nanoseconds: 3_800_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.28)) {
                celebrating = false
                showHeart = false
                customQuote = nil
            }
        }
    }

    private func petMascot() {
        petCount += 1
        celebrating = false
        customQuote = petQuotes[(petCount - 1) % petQuotes.count]
        withAnimation(.spring(response: 0.22, dampingFraction: 0.48)) {
            hop = true
            showHeart = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.65)) {
                hop = false
            }
        }
        clearQuoteTask?.cancel()
        clearQuoteTask = Task {
            try? await Task.sleep(nanoseconds: 3_600_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                showHeart = false
                customQuote = nil
            }
        }
    }
}
