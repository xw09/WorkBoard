import SwiftUI
import AppKit

struct CompanionSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft = CompanionProfile.shared.selection
    @State private var lastPhoto = CompanionProfile.shared.selection.photo
    @State private var message: String?
    @State private var loading = false
    @State private var importTask: Task<Void, Never>?

    private var name: String? { CompanionProfile.validName(draft.name) }
    private var nameLength: Int { draft.name.trimmingCharacters(in: .whitespacesAndNewlines).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("我的看板娘").font(.title2.bold())
                Spacer()
                Button("恢复默认") {
                    draft = .init()
                    message = nil
                }
                .buttonStyle(.link)
                .disabled(loading)
            }

            HStack(spacing: 18) {
                CompanionArt(style: draft.style, photo: draft.photo, size: 82)
                    .shadow(color: Color.primary.opacity(0.10), radius: 5, y: 3)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(name ?? "输入名字")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("今天想先做哪一件事？")
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .background(
                LinearGradient(colors: [.mint.opacity(0.19), .indigo.opacity(0.10), .pink.opacity(0.12)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("名字").font(.headline)
                    Spacer()
                    Text("\(nameLength) / 12").monospacedDigit().font(.caption)
                        .foregroundStyle(name == nil ? Color.red : Color.secondary)
                }
                TextField("给看板娘取个名字", text: $draft.name)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
            }

            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("形象").font(.headline)
                    Spacer()
                    if loading {
                        ProgressView().controlSize(.small)
                    } else if lastPhoto != nil {
                        Button("更换图片", action: importImage).buttonStyle(.link)
                    }
                }
                HStack(spacing: 10) {
                    ForEach(CompanionStyle.allCases, id: \.self) { style in
                        choice(style.label, selected: draft.photo == nil && draft.style == style) {
                            CompanionArt(style: style, size: 48)
                        } action: {
                            draft.style = style
                            draft.photo = nil
                            message = nil
                        }
                    }
                    choice(lastPhoto == nil ? "导入图片" : "我的图片", selected: draft.photo != nil) {
                        if let photo = lastPhoto {
                            CompanionArt(style: .sprout, photo: photo, size: 48)
                        } else {
                            Image(systemName: "photo.badge.plus")
                                .font(.system(size: 22, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 48, height: 48)
                        }
                    } action: {
                        if let photo = lastPhoto {
                            draft.photo = photo
                            message = nil
                        } else {
                            importImage()
                        }
                    }
                }
                .disabled(loading)
                Text("PNG、JPEG 或 HEIC，最多 16 MB。只在本机保存缩略图。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let error = message ?? (name == nil ? CompanionError.invalidName.errorDescription : nil) {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Text("保存后同步到侧栏、桌宠和菜单栏").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do {
                        try CompanionProfile.shared.save(draft)
                        dismiss()
                    } catch {
                        message = error.localizedDescription
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(loading || name == nil)
            }
        }
        .frame(width: 402)
        .padding(24)
        .onDisappear { importTask?.cancel() }
    }

    private func choice<Content: View>(_ label: String, selected: Bool, @ViewBuilder content: () -> Content,
                                       action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button(action: action) {
            VStack(spacing: 5) {
                content()
                Text(label).font(.caption.weight(.medium))
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(selected ? Color.accentColor.opacity(0.09) : Color.primary.opacity(0.04), in: shape)
            .overlay(shape.strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.5))
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor).padding(5)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func importImage() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = CompanionPhoto.acceptedTypes
        picker.allowsMultipleSelection = false
        picker.canChooseDirectories = false
        picker.prompt = "预览"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        message = nil
        loading = true
        importTask = Task {
            defer { loading = false }
            do {
                let png = try await Task.detached(priority: .userInitiated) {
                    try CompanionPhoto.thumbnail(at: url)
                }.value
                guard !Task.isCancelled else { return }
                let photo = try CompanionPhoto(png: png)
                lastPhoto = photo
                draft.photo = photo
            } catch {
                message = (error as? CompanionError ?? .unreadable).localizedDescription
            }
        }
    }
}
