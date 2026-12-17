import AppKit
import ImageIO
import UniformTypeIdentifiers

private func sampleImage(at url: URL, type: UTType) {
    let context = CGContext(data: nil, width: 1024, height: 768, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(red: 0.1, green: 0.6, blue: 0.8, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 1024, height: 768))
    let dst = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    let properties = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "original-artist"]]
    CGImageDestinationAddImage(dst, context.makeImage()!, properties as CFDictionary)
    precondition(CGImageDestinationFinalize(dst))
}

@MainActor
private func testCompanion() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let profile = CompanionProfile(directory: root)
    precondition(profile.name == CompanionProfile.defaultName && profile.selection.style == .sprout)
    try profile.save(.init(name: "  糖球 🐾 ", style: .ginger))
    let persisted = CompanionProfile(directory: root)
    precondition(persisted.name == "糖球 🐾" && persisted.selection.style == .ginger)
    for invalid in ["   ", "名字\n另起一行", String(repeating: "星", count: 13)] {
        do {
            try profile.save(.init(name: invalid))
            fatalError("Invalid name was accepted")
        } catch CompanionError.invalidName {}
    }
    precondition(profile.name == persisted.name)

    let original = root.appendingPathComponent("original")
    for type in [UTType.png, .jpeg] {
        sampleImage(at: original, type: type)
        let data = try CompanionPhoto.thumbnail(at: original)
        let photo = try CompanionPhoto(png: data)
        precondition(max(photo.image.size.width, photo.image.size.height) == 512)
        precondition(data.range(of: Data("original-artist".utf8)) == nil)
        try profile.save(.init(name: "头像测试", photo: photo))
        try fm.removeItem(at: original)
        let loaded = CompanionProfile(directory: root)
        precondition(loaded.name == "头像测试" && loaded.selection.photo?.png == data)
    }
    try Data("not an image".utf8).write(to: original)
    do {
        _ = try CompanionPhoto.thumbnail(at: original)
        fatalError("Invalid image was accepted")
    } catch CompanionError.unreadable {}
    let handle = try FileHandle(forWritingTo: original)
    try handle.truncate(atOffset: 16 * 1024 * 1024 + 1)
    try handle.close()
    do {
        _ = try CompanionPhoto.thumbnail(at: original)
        fatalError("Oversized file was accepted")
    } catch CompanionError.tooLarge {}
    try profile.save(.init())
    let reset = CompanionProfile(directory: root)
    precondition(reset.name == CompanionProfile.defaultName && reset.selection.photo == nil)
    try Data("broken".utf8).write(to: root.appendingPathComponent("companion.json"))
    precondition(CompanionProfile(directory: root).selection.style == .sprout)
}

try MainActor.assumeIsolated { try testCompanion() }
print("Companion name, local image import, downsampling, persistence and reset OK")
