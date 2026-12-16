import SwiftUI

@MainActor
struct NoteComposerView: View {
  @ObservedObject var coordinator: PetCoordinator
  @ObservedObject var settings: PairSettings
  @ObservedObject var attachment: AttachmentDraft
  @ObservedObject var photos: PhotoTransfer
  let onClose: () -> Void
  @State private var noteText = ""
  @State private var selectedTag = "💕"
  private let tags = ["💕", "🍵", "🌙", "🐾", "✨"]
  private let quickPresets = ["想你啦~", "喝口水休息一下 🍵", "忙完记得找我贴贴", "给你送来一个抱抱 🫂"]
  private var caption: String { noteText.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var busy: Bool { photos.phase.busy }
  private var online: Bool {
    settings.localDemoMode || coordinator.connectionStatus == .connected(partnerOnline: true)
  }
  private var canSend: Bool {
    guard !busy, !attachment.loading else { return false }
    return attachment.image == nil ? !caption.isEmpty : online && caption.utf16.count <= 200
  }
  private var hint: String {
    if let message = attachment.error ?? photos.phase.detail { return message }
    if attachment.loading { return "正在本机处理图片…" }
    if settings.localDemoMode { return "本地演示，只有自己能看到。" }
    if attachment.image != nil {
      if caption.utf16.count > 200 { return "附言最多 200 字，请缩短后再发。" }
      return online ? "双方需安装图片版。旧版只会看到升级提示。" : "对方不在线，稍后再发图片。"
    }
    return "文字可离线接收，图片需双方在线。"
  }
  private var warning: Bool {
    if case .failed = photos.phase { return true }
    return attachment.error != nil
      || (attachment.image != nil && (!online || caption.utf16.count > 200))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 11) {
      HStack(spacing: 8) {
        Image(systemName: "envelope.open.fill").foregroundColor(.pink)
        Text("给 \(settings.partnerName) 的小纸条").font(.system(size: 14, weight: .semibold)).lineLimit(
          1)
        Spacer()
        Button(action: close) { Image(systemName: "xmark").frame(width: 22, height: 22) }
          .buttonStyle(.plain).foregroundColor(.secondary).accessibilityLabel("关闭纸条")
      }
      HStack(spacing: 4) {
        ForEach(tags, id: \.self) { tag in
          Button {
            selectedTag = tag
          } label: {
            Text(tag).font(.system(size: 15)).frame(width: 28, height: 28)
              .background(Circle().fill(selectedTag == tag ? Color.pink.opacity(0.18) : .clear))
          }.buttonStyle(.plain)
        }
        Spacer()
        Button(action: attachment.choose) {
          Label(attachment.image == nil ? "图片" : "换图", systemImage: "photo")
        }.help("选一张静态图片").disabled(attachment.loading)
        Button {
          attachment.paste(explicit: true)
        } label: {
          Label("粘贴", systemImage: "doc.on.clipboard")
        }.help("粘贴截图或图片 ⌘V").disabled(attachment.loading)
      }
      .disabled(busy)
      TextField(attachment.image == nil ? "写一句悄悄话…" : "给图片配句话（选填）", text: $noteText)
        .textFieldStyle(.roundedBorder)
        .disabled(busy)
        .onSubmit { if attachment.image == nil { submit() } }
      Group {
        if let picture = attachment.image {
          HStack(spacing: 12) {
            Button {
              coordinator.onOpenPhoto?(picture)
            } label: {
              Image(nsImage: picture.image).resizable().scaledToFit()
                .frame(width: 82, height: 62).background(Color.primary.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 7))
            }.buttonStyle(.plain).help("点开查看实际发送的图片")
            VStack(alignment: .leading, spacing: 4) {
              Text("图片纸条").font(.callout.weight(.medium))
              Text(
                "\(picture.width) × \(picture.height)  ·  \(max(1,(picture.bytes.count+1023)/1024)) KB"
              )
              .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
              if case .sending(let n, let total) = photos.phase {
                ProgressView(value: Double(n), total: Double(total)).frame(width: 120)
              } else {
                Text("点击缩略图预览").font(.caption).foregroundStyle(.secondary)
              }
            }
            Spacer()
            Button("移除") {
              photos.cancel()
              attachment.clear()
            }.disabled(busy)
          }
        } else if attachment.loading {
          HStack {
            ProgressView().controlSize(.small)
            Text("正在准备图片…").foregroundStyle(.secondary)
          }
        } else {
          VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) { ForEach(quickPresets.prefix(2), id: \.self) { preset($0) } }
            HStack(spacing: 7) { ForEach(quickPresets.suffix(2), id: \.self) { preset($0) } }
          }
        }
      }.frame(maxWidth: .infinity, minHeight: 64, maxHeight: 64, alignment: .leading)
      HStack(spacing: 6) {
        Text(hint).font(.system(size: 11)).foregroundColor(warning ? .orange : .secondary)
          .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        Button(busy ? "停止" : "取消") {
          if busy { photos.cancel() } else { close() }
        }.keyboardShortcut(.cancelAction)
        Button(attachment.image == nil ? "飞过去 💌" : (busy ? "发送中…" : "发送图片"), action: submit)
          .buttonStyle(.borderedProminent).tint(Color(red: 0.87, green: 0.28, blue: 0.39))
          .disabled(!canSend)
      }.frame(height: 34)
    }
    .padding(16).frame(width: 404, height: 256)
    .background(
      ZStack {
        VisualEffectView(material: .popover, blendingMode: .behindWindow, cornerRadius: 18)
        RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(
          Color.white.opacity(0.32), lineWidth: 1)
      }
    )
    .onChange(of: settings.roomCode) { _ in reset() }
    .onChange(of: settings.myPet) { _ in reset() }
    .onChange(of: settings.serverURL) { _ in reset() }
    .onChange(of: settings.localDemoMode) { _ in reset() }
  }

  private func preset(_ text: String) -> some View {
    Button {
      noteText = text
    } label: {
      Text(text).font(.system(size: 11.5)).padding(.horizontal, 10).padding(.vertical, 5)
        .background(Capsule().fill(Color.primary.opacity(0.08)))
    }.buttonStyle(.plain)
  }
  private func reset() {
    photos.cancel()
    attachment.clear()
    noteText = ""
  }
  private func close() {
    photos.cancel()
    attachment.clear()
    onClose()
  }
  private func submit() {
    guard canSend else { return }
    if let picture = attachment.image {
      photos.send(picture, caption: caption, tag: selectedTag) {
        coordinator.playMyAction(
          .happy, mood: .happy, bubble: settings.localDemoMode ? "图片预览 📷" : "图片送达啦 📷",
          durationMs: 2200)
        noteText = ""
        attachment.clear()
        onClose()
      }
    } else {
      coordinator.sendPaperNote(text: caption, tag: selectedTag)
      noteText = ""
      close()
    }
  }
}
