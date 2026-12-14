import SwiftUI

/// Unified macOS top-center frosted-glass banner slot shared by:
/// 1) Received paper notes (抱抱回去 🫂 / 收到啦 ✨ / 回一张)
/// 2) Lightweight reply reminders
/// 3) Away call-home capsule (xx正在xx家串门 · 点此叫回家)
public struct TopBannerView: View {
    @ObservedObject public var coordinator: PetCoordinator
    @ObservedObject public var settings: PairSettings

    public init(coordinator: PetCoordinator, settings: PairSettings) {
        self.coordinator = coordinator
        self.settings = settings
    }

    public var body: some View {
        VStack(spacing: 8) {
            if let note = coordinator.incomingNote {
                IncomingNoteBanner(
                    note: note,
                    onHugBack: { coordinator.reactToIncomingNote(hugBack: true) },
                    onGotIt: { coordinator.reactToIncomingNote(hugBack: false) },
                    onReply: { coordinator.replyToIncomingNote() },
                    onDismiss: { coordinator.dismissIncomingNote() }
                )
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
        .background(Color.clear)
    }
}

private struct IncomingNoteBanner: View {
    let note: PaperNote
    let onHugBack: () -> Void
    let onGotIt: () -> Void
    let onReply: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(note.tag)
                .font(.system(size: 16))

            VStack(alignment: .leading, spacing: 1) {
                Text("\(note.fromName) 传来的纸条")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.secondary)
                Text(note.text)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.primary)
                    .lineLimit(2)
            }

            Spacer(minLength: 6)

            HStack(spacing: 6) {
                BannerButton(title: "抱抱回去 🫂", highlighted: true, action: onHugBack)
                BannerButton(title: "收到啦 ✨", highlighted: false, action: onGotIt)
                BannerButton(title: "回一张", highlighted: false, action: onReply)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
            }
        }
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
