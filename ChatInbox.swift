import SwiftUI

enum ChatInboxCommand: String {
    case enable, disable, scan
    case enableAuto = "enable-auto"
}

// Read the same per-board preferences that gate data collection in Python.
struct ChatInboxSettings: Equatable {
    let enabled: Bool
    let automatic: Bool
    let error: String?
    let stats: InboxStats?

    init(meta: [String: String]) {
        enabled = meta["chat_inbox_enabled"] == "1"
        automatic = meta["chat_inbox_auto"] == "1"
        error = meta["chat_inbox_error"].flatMap { $0.isEmpty ? nil : $0 }
        stats = meta["inbox_stats"].flatMap {
            try? JSONDecoder().decode(InboxStats.self, from: Data($0.utf8))
        }
    }

    var lastCheck: String? {
        stats?.until.flatMap(iso).map { fmt($0, "MM/dd HH:mm") }
    }
}

// All bridge calls run on a background queue. Never pipe CLI diagnostics into the UI.
enum FeishuBridge {
    static func invoke(script: URL, mode: String, home: String) throws -> (Int32, [String: Any]?) {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-I", "-B", script.path, mode]
        var env = ProcessInfo.processInfo.environment
        env["WORKBOARD_HOME"] = home
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        child.environment = env
        let output = Pipe()
        child.standardOutput = output
        child.standardInput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        return (child.terminationStatus, try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func chatError(_ command: ChatInboxCommand, home: String) -> String? {
        guard let script = Bundle.main.url(forResource: "chat_inbox", withExtension: "py") else {
            return "缺少聊天识别组件，请重新构建 WorkBoard。"
        }
        let fallback = "聊天识别失败，请检查 Python 3、飞书 CLI 和 Codex 的安装与登录状态。"
        do {
            let (status, reply) = try invoke(script: script, mode: command.rawValue, home: home)
            if let error = reply?["error"] as? String, !error.isEmpty { return error }
            guard status == 0, reply?["message"] is String else { return fallback }
            return nil
        } catch {
            return fallback
        }
    }
}

struct ChatInboxPanel: View {
    @EnvironmentObject var app: AppState
    @State private var confirm = false
    @State private var keyword = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("飞书聊天识别", systemImage: "bubble.left.and.bubble.right").font(.headline)
                Spacer()
                if app.scanningChats || app.changingChatSettings {
                    ProgressView().controlSize(.small)
                }
                if app.chatInbox.enabled {
                    Button(app.chatError == nil ? "立即检查" : "重试") { app.runChatInbox(.scan) }
                        .disabled(app.scanningChats)
                    Button("停止识别") { app.runChatInbox(.disable) }
                } else {
                    Button(app.scanningChats ? "正在停止…" : "启用识别…") { confirm = true }
                        .buttonStyle(.borderedProminent)
                        .tint(app.accentColor)
                        .disabled(app.scanningChats)
                }
            }
            .disabled(app.changingChatSettings)

            if let error = app.chatError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            }

            if app.chatInbox.enabled {
                activeControls
            } else {
                Text("登录自己的飞书 CLI 和 Codex，允许读取消息。开启后，工作请求自动进入「待确认」，后续回复会更新原任务时间线。")
                Text("仅在看板运行时检查，约每 3 分钟一次。聊天识别和飞书任务同步可分别开启。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if app.chatInbox.enabled || !app.manualMutedChats.isEmpty || !app.mutedKeywords.isEmpty || !app.autoMutedChats.isEmpty {
                muteControls
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .alert("允许 Codex 识别飞书聊天中的待办？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("先待确认") { app.runChatInbox(.enable) }
            Button("高置信度自动待办") { app.runChatInbox(.enableAuto) }
        } message: {
            Text("绑定当前飞书账号，从最近 2 小时开始读取可检索的群聊和私聊，包含话题及你发出的消息。看板打开时约每 3 分钟检查一次。\n\n先在本机筛选和脱敏，再将必要片段、同一会话的任务摘要交给已登录的 Codex 分析。脱敏可能遗漏信息，分析可能产生费用。\n\n建议先进入「待确认」。选择自动待办时，高置信度的「需要处理」会直接进本机待办。识别过程不发消息或写入飞书。若另开双向同步，手动接受或编辑同步字段会写入飞书。")
        }
    }

    private var activeControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("新任务", selection: Binding(
                get: { app.chatInbox.automatic },
                set: { app.runChatInbox($0 ? .enableAuto : .enable) }
            )) {
                Text("先待确认").tag(false)
                Text("高置信度自动待办").tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(app.scanningChats || app.changingChatSettings)
            Text(app.chatInbox.automatic
                ? "把高置信度的「需要处理」事项直接加入本机待办，其余先待确认。"
                : "新事项先进入「待确认」。按 ⌘T 快速分拣。")
            Text("跟进摘要会写入原任务时间线。完成和取消由你确认。识别过程不发消息、不写入飞书。")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label(app.scanningChats ? "正在检查聊天…" : "每 3 分钟检查", systemImage: "clock")
                    Spacer()
                    if let last = app.chatInbox.lastCheck { Text("消息截至 \(last)") }
                }
                if let s = app.chatInbox.stats {
                    Text("\(s.chats ?? 0) 个会话 · \(s.messages ?? 0) 条消息 · 分析 \(s.analyzed ?? 0) 条 · 新增 \(s.added ?? 0) 项 · 跟进 \(s.followed ?? 0) 次")
                }
            }
            .monospacedDigit()
            .padding(10)
            .background(app.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
        }
        .font(.caption)
    }

    private var muteControls: some View {
        DisclosureGroup("降噪设置") {
            VStack(alignment: .leading, spacing: 7) {
                Text("多次忽略同一会话的任务后，看板会自动为该会话降噪。屏蔽会话后仍检查 @ 你的消息，含屏蔽词的消息会直接跳过。")
                    .foregroundStyle(.secondary)
                ForEach(app.manualMutedChats) { rule in
                    HStack {
                        Text(rule.label).lineLimit(1)
                        Spacer()
                        Button("解除屏蔽") { app.unmuteChat(rule.value, isAuto: false) }
                    }
                }
                ForEach(app.autoMutedChats) { chat in
                    HStack {
                        Text("自动降噪 · \(chat.sampleTitle)").lineLimit(1)
                        Spacer()
                        Button("恢复") { app.unmuteChat(chat.chatID, isAuto: true) }
                    }
                }
                ForEach(app.mutedKeywords) { rule in
                    HStack {
                        Text("屏蔽词 · \(rule.value)").lineLimit(1)
                        Spacer()
                        Button("移除") { app.removeMuteKeyword(rule.value) }
                    }
                }
                HStack {
                    TextField("屏蔽关键词，最多 32 字", text: $keyword)
                    Button("添加屏蔽词") {
                        app.addMuteKeyword(keyword)
                        keyword = ""
                    }
                    .disabled(keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || keyword.count > 32)
                }
            }
            .padding(.top, 6)
        }
        .font(.caption)
        .controlSize(.small)
    }
}
