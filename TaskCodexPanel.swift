import SwiftUI
import AppKit

private enum CodexBridge {
    static func request(_ input: Data) -> [String:String] {
        let failed = ["error": "无法打开分析组件，请检查 Python 3 和应用安装。本地看板仍可使用。"]
        guard let script = Bundle.main.url(forResource: "task_codex", withExtension: "py") else { return failed }
        let child = Process(), pipe = Pipe(), out = Pipe()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-I", "-B", script.path]
        var environment = ProcessInfo.processInfo.environment
        environment["WORKBOARD_HOME"] = DB.directory.path
        child.environment = environment
        child.standardInput = pipe
        child.standardOutput = out
        child.standardError = FileHandle.nullDevice
        do {
            try child.run()
            try pipe.fileHandleForWriting.write(contentsOf: input)
            try pipe.fileHandleForWriting.close()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            child.waitUntilExit()
            return try JSONDecoder().decode([String:String].self, from: data)
        } catch { return failed }
    }
}

private struct CodexPreview: Identifiable {
    let id = UUID()
    let op: String
    let text: String
    let preview: String
    let approval: String
}

struct TaskCodexPanel: View {
    let item: Item
    @EnvironmentObject var app: AppState
    @State private var info = [String:String]()
    @State private var busy = ""
    @State private var edit = false
    @State private var draft = ""
    @State private var feedback = ""
    @State private var error = ""
    @State private var ticket = UUID()
    @State private var preview: CodexPreview?
    private var status: String { info["status"] ?? "" }
    private var action: String { info["action"] ?? "" }
    private var locked: Bool { !item.phase.isEmpty || item.plan.lane == 3 }

    private func send(_ op: String, _ text: String = "", approval: String = "") {
        guard busy.isEmpty, op == "peek" || !locked else { return }
        let mark = UUID()
        ticket = mark
        error = ""
        if op == "peek" || op == "reject" {
            busy = "正在读取本地建议…"
        } else if approval.isEmpty {
            busy = "正在准备发送预览…"
        } else {
            busy = op == "accept" || op == "edit" ? "正在起草…" : "正在分析…"
        }
        let payload: [String:Any] = [
            "op":op, "text":text, "id":item.id, "version":item.version,
            "revision":info["revision"] ?? "", "approval":approval
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { busy = ""; return }
        DispatchQueue.global(qos: .userInitiated).async {
            let response = CodexBridge.request(data)
            DispatchQueue.main.async {
                guard ticket == mark else { return }
                busy = ""
                if let message = response["error"] {
                    error = message
                } else if let content = response["preview"], let token = response["approval"] {
                    preview = CodexPreview(op: op, text: text, preview: content, approval: token)
                } else {
                    info = response
                    edit = false
                    feedback = ""
                    draft = response["action"] ?? ""
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Codex 分析", systemImage: "sparkles").font(.headline).foregroundStyle(app.accentColor)
                Spacer()
                if info["analysis"] == nil && busy.isEmpty && !locked {
                    Button("开始分析") { send("load") }
                        .buttonStyle(.borderedProminent)
                        .tint(app.accentColor)
                }
            }
            if !busy.isEmpty {
                HStack { ProgressView().controlSize(.small); Text(busy).font(.caption) }
            }
            if !error.isEmpty {
                Text(error).foregroundStyle(.orange)
                Button("刷新本地建议") { reload() }
            }
            if let analysis = info["analysis"] {
                Text(verbatim: analysis).textSelection(.enabled)
                Divider()
                Text(status == "done" ? "已生成草稿" : status == "rejected" ? "已拒绝，保留原建议" : "下一步建议")
                    .font(.subheadline.bold())
                if let previous = info["previous"], !previous.isEmpty {
                    DisclosureGroup("对照上一版") { Text(verbatim: previous).textSelection(.enabled) }
                }
                Text(verbatim: action).textSelection(.enabled)
                if status == "done" {
                    DisclosureGroup("查看草稿") { Text(verbatim: info["result"] ?? "").textSelection(.enabled) }
                }
                if !locked && busy.isEmpty { controls }
                if let file = info["file"], !file.isEmpty {
                    Button(status == "done" ? "在访达显示草稿" : "查看上次草稿") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file)])
                    }
                }
            } else if busy.isEmpty && error.isEmpty {
                Text(locked ? "已归档或委托中的任务暂停分析。" : "可选功能。需安装并登录 Codex CLI。每次发送前可预览并取消。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .lineSpacing(3)
        .controlSize(.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(app.accentColor.opacity(0.065), in: RoundedRectangle(cornerRadius: 12))
        .onAppear { reload() }
        .onChange(of: item.version) { reload() }
        .sheet(item: $preview) { request in
            VStack(alignment: .leading, spacing: 14) {
                Label("发送给 Codex 前确认", systemImage: "lock.shield").font(.title3.bold())
                Text("下方任务信息将通过已登录的 Codex CLI 发送给模型，可能产生用量。常见标识符已遮盖，请核对是否仍有隐私信息。")
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    Text(verbatim: request.preview)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(height: 185)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                Text("只分析或起草文本。不会向他人发消息或更改任务状态。").foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("取消") { preview = nil }.keyboardShortcut(.cancelAction)
                    Button("确认发送") {
                        preview = nil
                        send(request.op, request.text, approval: request.approval)
                    }.buttonStyle(.borderedProminent)
                }
            }.padding(20).frame(width: 440)
        }
    }

    private func reload() {
        ticket = UUID()
        preview = nil
        info = [:]; edit = false; feedback = ""; draft = ""; error = ""; busy = ""
        let file = DB.directory.appendingPathComponent("Drafts/T\(item.id).json")
        if FileManager.default.fileExists(atPath: file.path) { send("peek") }
    }

    @ViewBuilder private var controls: some View {
        if status == "done" {
            Button("重新分析") { send("load") }
        } else if edit {
            Text("编辑草拟要求").font(.caption.bold())
            TextEditor(text: $draft).font(.body).frame(minHeight: 92).padding(4).background(.background, in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Button("按修改生成草稿") { send("edit", draft) }.buttonStyle(.borderedProminent)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (status == "rejected" && draft == action))
                Button("取消") { edit = false }
            }
        } else {
            if status == "rejected" {
                TextField("希望保留或改动什么？", text: $feedback, axis: .vertical).lineLimit(2...6).textFieldStyle(.roundedBorder)
            }
            HStack {
                if status == "ready" {
                    Button("采纳并生成草稿") { send("accept") }.buttonStyle(.borderedProminent)
                } else {
                    Button("基于原建议重拟") { send("revise", feedback) }.buttonStyle(.borderedProminent)
                }
                Button("修改") { draft = action; edit = true }
                if status == "ready" { Button("拒绝") { send("reject") } }
            }
        }
    }
}
