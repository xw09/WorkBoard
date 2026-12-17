import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum CompanionStyle: String, CaseIterable, Codable {
    case sprout, ginger, moon

    var label: String {
        switch self {
        case .sprout: return "新芽"
        case .ginger: return "橘猫"
        case .moon: return "月兔"
        }
    }
}

enum CompanionError: LocalizedError {
    case invalidName, tooLarge, unreadable, saveFailed

    var errorDescription: String? {
        switch self {
        case .invalidName: return "名字需要 1 至 12 个字符。"
        case .tooLarge: return "请选择 16 MB 以内、不超过 4,000 万像素的图片。"
        case .unreadable: return "无法读取这张图片，请选择有效的 PNG、JPEG 或 HEIC。"
        case .saveFailed: return "无法保存设置，请检查本机数据目录的写入权限。"
        }
    }
}

struct CompanionPhoto {
    let png: Data
    let image: NSImage

    init(png: Data) throws {
        guard png.count <= 2 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(png as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...512).contains(width), (1...512).contains(height),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw CompanionError.unreadable }
        self.png = png
        self.image = NSImage(cgImage: cgImage, size: .zero)
    }

    static let acceptedTypes: [UTType] = [.png, .jpeg, .heic, .heif]

    // Never retain the original path, embedded metadata or full-resolution bitmap.
    static func thumbnail(at url: URL) throws -> Data {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let limit = 16 * 1024 * 1024
        guard url.isFileURL else { throw CompanionError.unreadable }
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular, let size = attrs[.size] as? Int else {
            throw CompanionError.unreadable
        }
        guard size <= limit else { throw CompanionError.tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: limit + 1), data.count == size,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              acceptedTypes.contains(where: { $0.identifier == type }),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, w > 0,
              let h = info[kCGImagePropertyPixelHeight] as? Int, h > 0
        else { throw CompanionError.unreadable }
        guard max(w, h) <= 16384, w <= 40_000_000 / h else { throw CompanionError.tooLarge }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 512,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: image.width, height: image.height,
                                     bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CompanionError.unreadable }
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let output = NSMutableData()
        guard let clean = canvas.makeImage(),
              let writer = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { throw CompanionError.unreadable }
        CGImageDestinationAddImage(writer, clean, nil)
        guard CGImageDestinationFinalize(writer) else { throw CompanionError.unreadable }
        return output as Data
    }
}

@MainActor
final class CompanionProfile: ObservableObject {
    static let shared = CompanionProfile(directory: DB.directory)
    nonisolated static let defaultName = "小芽"

    struct Selection {
        var name: String = CompanionProfile.defaultName
        var style: CompanionStyle = .sprout
        var photo: CompanionPhoto?
    }

    private struct Record: Codable {
        let name: String
        let style: CompanionStyle
        let png: Data?
    }

    private let url: URL
    @Published private(set) var selection = Selection()
    var name: String { selection.name }

    init(directory: URL) {
        url = directory.appendingPathComponent("companion.json")
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 3 * 1024 * 1024),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              let name = Self.validName(record.name) else { return }
        let photo = record.png.flatMap { try? CompanionPhoto(png: $0) }
        selection = Selection(name: name, style: record.style, photo: photo)
    }

    static func validName(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...12).contains(name.count), name.utf8.count <= 256,
              name.rangeOfCharacter(from: .newlines) == nil,
              !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
        else { return nil }
        return name
    }

    func save(_ draft: Selection) throws {
        guard let name = Self.validName(draft.name) else { throw CompanionError.invalidName }
        let record = Record(name: name, style: draft.style, png: draft.photo?.png)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(record).write(to: url, options: .atomic)
        } catch {
            throw CompanionError.saveFailed
        }
        selection = Selection(name: name, style: draft.style, photo: draft.photo)
    }
}
