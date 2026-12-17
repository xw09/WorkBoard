import Foundation

struct Input: Decodable {
    let title: String
    let start: Double
    let end: Double
}

struct Output: Encodable {
    let title: String
    let start: Double
    let end: Double
    let taskID: Int
}

let usage = """
用法：DayPlanner [--database /绝对路径/tasks.sqlite]
通过标准输入读取会议 JSON 数组，start 和 end 使用 Unix 时间戳（秒）。
示例：echo '[]' | ./DayPlanner
默认只读 WORKBOARD_HOME/tasks.sqlite 或当前用户的标准任务库。
标准任务库不存在时仅安排输入会议，不创建文件。
输出中的 taskID 为 0 时表示会议。
"""

func schedule() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    if args == ["--help"] || args == ["-h"] {
        print(usage)
        return
    }
    guard args.isEmpty || (args.count == 2 && args[0] == "--database" && args[1].hasPrefix("/")) else {
        throw Failure(usage)
    }
    let path = args.isEmpty ? DB.path : args[1]
    let data = FileHandle.standardInput.readDataToEndOfFile()
    guard let input = try? JSONDecoder().decode([Input].self, from: data) else {
        throw Failure("请通过标准输入提供会议 JSON 数组，没有会议时输入 []")
    }
    let now = Date()
    let meetings = input.map {
        Meeting(title: $0.title, start: Date(timeIntervalSince1970: $0.start), end: Date(timeIntervalSince1970: $0.end))
    }
    var items: [Item] = []
    if !args.isEmpty || FileManager.default.fileExists(atPath: path) {
        items = try DB(path, readOnly: true).read(now)
    }
    let slots = Timeline.make(items: items, meetings: meetings, now: now)
    let result = slots.map {
        Output(title: $0.title, start: $0.start.timeIntervalSince1970, end: $0.end.timeIntervalSince1970,
               taskID: $0.taskID ?? 0)
    }
    FileHandle.standardOutput.write(try JSONEncoder().encode(result))
    FileHandle.standardOutput.write(Data([0x0a]))
}

do {
    try schedule()
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
