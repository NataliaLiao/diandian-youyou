import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AttachmentDraft: ObservableObject {
  @Published private(set) var image: NoteImage?
  @Published private(set) var loading = false
  @Published private(set) var error: String?
  private var ticket = UUID()
  private var dialog: NSOpenPanel?
  private let photos: PhotoTransfer
  init(_ photos: PhotoTransfer) { self.photos = photos }

  func clear() {
    ticket = UUID()
    dialog?.cancel(nil)
    dialog = nil
    image = nil
    error = nil
    loading = false
  }

  private func prepare(_ read: @escaping @Sendable () throws -> NoteImage) {
    guard !photos.phase.busy else { return }
    let id = UUID()
    ticket = id
    photos.cancel()
    loading = true
    image = nil
    error = nil
    Task { [weak self] in
      let result = await Task.detached(priority: .userInitiated) { Result { try read() } }.value
      guard let self, self.ticket == id else { return }
      self.loading = false
      switch result {
      case .success(let value): self.image = value
      case .failure(let why):
        self.error = (why as? NoteImage.Failure)?.errorDescription ?? "无法打开图片，请换一张试试。"
      }
    }
  }

  func choose() {
    guard !photos.phase.busy, !loading, dialog == nil else { return }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.allowsMultipleSelection = false
    panel.allowedContentTypes = [.jpeg, .png, .heic, .heif, .webP, .tiff, .gif, .bmp]
    panel.prompt = "添加图片"
    panel.level = .modalPanel
    dialog = panel
    panel.begin { [weak self] response in
      guard let self, self.dialog === panel else { return }
      self.dialog = nil
      guard response == .OK, let file = panel.url else { return }
      self.prepare { try NoteImage.prepare(file: file) }
    }
  }

  /// Called only by an explicit Paste command in the composer.
  @discardableResult
  func paste(_ board: NSPasteboard = .general, explicit: Bool = false) -> Bool {
    guard !photos.phase.busy, !loading, dialog == nil else { return false }
    let types: [NSPasteboard.PasteboardType] = [
      .png, .init("public.jpeg"), .init("public.heic"), .tiff,
    ]
    if let kind = board.availableType(from: types), let data = board.data(forType: kind) {
      prepare { try NoteImage.prepare(data) }
      return true
    }
    let options: [NSPasteboard.ReadingOptionKey: Any] = [
      .urlReadingFileURLsOnly: true,
      .urlReadingContentsConformToTypes: [UTType.image.identifier],
    ]
    if let file = (board.readObjects(forClasses: [NSURL.self], options: options) as? [URL])?.first {
      prepare { try NoteImage.prepare(file: file) }
      return true
    }
    if explicit {
      error = "剪贴板里没有图片，请先复制一张图片或截图。"
    }
    return false
  }
}

struct PhotoViewer: View {
  let image: NoteImage
  let close: () -> Void
  @State private var copied = false

  var body: some View {
    VStack(spacing: 0) {
      Image(nsImage: image.image).resizable().interpolation(.high).scaledToFit()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(12)
        .background(Color.black.opacity(0.90))
        .accessibilityLabel("纸条图片")
      HStack(spacing: 12) {
        Text("\(image.width) × \(image.height)").font(.caption.monospacedDigit()).foregroundStyle(
          .secondary)
        Spacer()
        Button {
          let pasteboard = NSPasteboard.general
          pasteboard.clearContents()
          copied = pasteboard.writeObjects([image.image])
        } label: {
          Label(copied ? "已复制" : "复制图片", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .keyboardShortcut("c", modifiers: .command)
        Button("关闭", action: close).keyboardShortcut(.cancelAction)
      }
      .padding(.horizontal, 16).frame(height: 48)
    }
    .background(.regularMaterial)
    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
  }
}
