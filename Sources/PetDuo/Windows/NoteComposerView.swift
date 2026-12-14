import SwiftUI

public struct NoteComposerView: View {
    @ObservedObject public var coordinator: PetCoordinator
    @ObservedObject public var settings: PairSettings
    public let onClose: () -> Void

    @State private var noteText: String = ""
    @State private var selectedTag: String = "💕"

    private let tags = ["💕", "🍵", "🌙", "🐾", "✨"]
    private let quickPresets = [
        "想你啦~",
        "喝口水休息一下 🍵",
        "忙完记得找我贴贴",
        "给你送来一个抱抱 🫂"
    ]

    public init(
        coordinator: PetCoordinator,
        settings: PairSettings,
        onClose: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.settings = settings
        self.onClose = onClose
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("给 \(settings.partnerName) 传一张小纸条")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 6) {
                ForEach(tags, id: \.self) { tag in
                    Button(action: { selectedTag = tag }) {
                        Text(tag)
                            .font(.system(size: 14))
                            .frame(width: 28, height: 28)
                            .background(
                                Circle()
                                    .fill(selectedTag == tag ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.06))
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }

            TextField("写一句悄悄话，直接飞到对方屏幕顶部…", text: $noteText)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    submitNote()
                }

            // Quick emotional chips
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(quickPresets.prefix(2), id: \.self) { preset in
                        presetChip(preset)
                    }
                }
                HStack(spacing: 6) {
                    ForEach(quickPresets.suffix(2), id: \.self) { preset in
                        presetChip(preset)
                    }
                }
            }

            HStack {
                Text(settings.localDemoMode ? "当前为单机体验模式，发送后会演示对方收到横幅的效果" : "对方离线时将暂存，开机后自动送达")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("取消", action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button("飞过去 💌") {
                    submitNote()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 360)
        .background(
            ZStack {
                VisualEffectView(material: .popover, blendingMode: .behindWindow, cornerRadius: 18)
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(0.32), lineWidth: 0.9)
            }
        )
    }

    private func presetChip(_ text: String) -> some View {
        Button(action: { noteText = text }) {
            Text(text)
                .font(.system(size: 11))
                .foregroundColor(.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                )
        }
        .buttonStyle(.plain)
    }

    private func submitNote() {
        let trimmed = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        coordinator.sendPaperNote(text: trimmed, tag: selectedTag)
        noteText = ""
        onClose()
    }
}
