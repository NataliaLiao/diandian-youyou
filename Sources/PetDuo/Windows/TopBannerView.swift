import SwiftUI

private struct BannerHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Content shared by the paper note, lightweight reply and call-home controls.
public struct TopBannerView: View {
    @ObservedObject public var coordinator: PetCoordinator
    @ObservedObject public var settings: PairSettings
    let onHeightChange: (CGFloat) -> Void

    public init(coordinator: PetCoordinator, settings: PairSettings,
                onHeightChange: @escaping (CGFloat) -> Void = { _ in }) {
        self.coordinator = coordinator
        self.settings = settings
        self.onHeightChange = onHeightChange
    }

    public var body: some View {
        VStack(spacing: 8) {
            if let note = coordinator.incomingNote {
                IncomingNoteBanner(
                    note: note,
                    expanded: coordinator.readingNoteID == note.id,
                    waiting: coordinator.pendingNoteCount,
                    onToggle: { coordinator.toggleNoteReading(note.id) },
                    openPhoto: { coordinator.onOpenPhoto?($0) },
                    onHugBack: { coordinator.reactToIncomingNote(hugBack: true) },
                    onGotIt: { coordinator.reactToIncomingNote(hugBack: false) },
                    onReply: { coordinator.replyToIncomingNote() },
                    onDismiss: { coordinator.dismissIncomingNote() }
                )
                .id(note.id)
            }

            if let reply = coordinator.replyNotice {
                ReplyNoticeBanner(notice: reply)
            }

            if coordinator.visitLocation == .visitingPartner {
                CallHomeBanner(
                    petName: settings.myPet.defaultPetName,
                    partnerName: settings.partnerName,
                    onCallHome: { coordinator.callMyPetHome() }
                )
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { proxy in
            Color.clear.preference(key: BannerHeight.self, value: proxy.size.height)
        })
        .onPreferenceChange(BannerHeight.self, perform: onHeightChange)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

private struct IncomingNoteBanner: View {
    let note: PaperNote
    let expanded: Bool
    let waiting: Int
    let onToggle: () -> Void
    let openPhoto: (NoteImage) -> Void
    let onHugBack: () -> Void
    let onGotIt: () -> Void
    let onReply: () -> Void
    let onDismiss: () -> Void
    @State private var fullHeight: CGFloat = 0
    @State private var previewHeight: CGFloat = 0
    @State private var readingHeight: CGFloat = 0

    private var message: String {
        note.picture != nil && note.text.isEmpty ? "发来了一张图片" : note.text
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if !expanded && !message.contains(where: { $0.isNewline }) {
                compact
            }
            stacked
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            ZStack {
                VisualEffectView(material: .hudWindow, blendingMode: .behindWindow, cornerRadius: 18)
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(0.35), lineWidth: 0.9)
            }
        )
        .shadow(color: Color.black.opacity(0.16), radius: 12, y: 4)
        .frame(maxWidth: 540)
    }

    private var compact: some View {
        HStack(spacing: 10) {
            icon
            VStack(alignment: .leading, spacing: 1) {
                heading
                Text(verbatim: message)
                    .font(.system(size: 12.5, weight: .medium))
            }
            .fixedSize()
            Spacer(minLength: 4)
            actions
            dismiss
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                icon
                heading
                Spacer(minLength: 0)
                dismiss
            }
            if expanded {
                // Size the viewport to whole lines even for mixed fonts and emoji.
                bodyText.lineLimit(11)
                    .hidden()
                    .accessibilityHidden(true)
                    .background(heightReader($readingHeight))
                    .overlay(alignment: .topLeading) {
                        ScrollView(.vertical) {
                            bodyText
                        }
                        .accessibilityLabel("纸条全文")
                    }
            } else {
                // Both measurements use the actual text, font and available width,
                // including line breaks, mixed scripts and composed emoji.
                bodyText.lineLimit(3)
                    .background(heightReader($previewHeight))
                    .background(alignment: .topLeading) {
                        bodyText.lineLimit(nil)
                            .background(heightReader($fullHeight))
                            .hidden()
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
            }
            HStack(spacing: 6) {
                if expanded || fullHeight > previewHeight + 1 {
                    Button(action: onToggle) {
                        HStack(spacing: 4) {
                            Text(expanded ? "收起" : "展开全文")
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .font(.system(size: 12, weight: .medium))
                        .frame(minHeight: 24)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityIdentifier("note.expand")
                }
                if expanded && readingHeight > 0 && fullHeight > readingHeight + 1 {
                    Text("上下滚动阅读")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                actions
            }
        }
    }

    private var bodyText: some View {
        Text(verbatim: message)
            .font(.system(size: 13.5))
            .lineSpacing(3)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func heightReader(_ height: Binding<CGFloat>) -> some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { height.wrappedValue = proxy.size.height }
                .onChange(of: proxy.size.height) { height.wrappedValue = $0 }
        }
    }

    private var heading: some View {
        HStack(spacing: 6) {
            Text("\(note.fromName) 传来的纸条")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(.secondary)
                .lineLimit(1)
            if waiting > 0 {
                Text("还有 \(waiting) 张")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .fixedSize()
            }
        }
    }

    @ViewBuilder private var icon: some View {
        if let photo = note.picture {
            Button { openPhoto(photo) } label: {
                Label("查看图片", systemImage: "photo.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.pink)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(Capsule().fill(Color.pink.opacity(0.10)))
            }
            .buttonStyle(.plain)
            .fixedSize()
        } else {
            Text(verbatim: String(note.tag.prefix(1))).font(.system(size: 16)).fixedSize()
        }
    }

    private var actions: some View {
        HStack(spacing: 6) {
            BannerButton(title: "抱抱回去 🫂", highlighted: true, action: onHugBack)
            BannerButton(title: "收到啦 ✨", highlighted: false, action: onGotIt)
            BannerButton(title: "回一张", highlighted: false, action: onReply)
        }
        .fixedSize()
    }

    private var dismiss: some View {
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("关闭纸条")
    }
}

private struct ReplyNoticeBanner: View {
    let notice: ReplyNotice

    var body: some View {
        HStack(spacing: 8) {
            Text("✨")
                .font(.system(size: 13))
            Text("\(notice.fromName)：\(notice.text)")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(
            ZStack {
                VisualEffectView(material: .hudWindow, blendingMode: .behindWindow, cornerRadius: 16)
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.white.opacity(0.32), lineWidth: 0.8)
            }
        )
        .shadow(color: Color.black.opacity(0.14), radius: 10, y: 3)
    }
}

private struct CallHomeBanner: View {
    let petName: String
    let partnerName: String
    let onCallHome: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: onCallHome) {
            HStack(spacing: 8) {
                Text("🚪")
                    .font(.system(size: 13))
                Text("\(petName)正在\(partnerName)家串门 · 点此叫回家")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.primary)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 8)
            .background(
                ZStack {
                    VisualEffectView(material: .hudWindow, blendingMode: .behindWindow, cornerRadius: 18)
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(hovered ? Color.primary.opacity(0.08) : Color.clear)
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.white.opacity(0.35), lineWidth: 0.9)
                }
            )
            .shadow(color: Color.black.opacity(0.14), radius: 10, y: 3)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private struct BannerButton: View {
    let title: String
    let highlighted: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(highlighted ? .white : .primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(
                            highlighted
                                ? Color(red: 0.91, green: 0.43, blue: 0.48)
                                : Color.primary.opacity(0.10)
                        )
                )
        }
        .buttonStyle(.plain)
    }
}
