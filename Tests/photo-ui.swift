import AppKit
import Foundation
import SwiftUI

@main
struct PhotoUITest {
  @MainActor static func main() throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let suite = "petduo.tests.photo-ui." + UUID().uuidString
    let config = UserDefaults(suiteName: suite)!
    defer { config.removePersistentDomain(forName: suite) }
    let settings = PairSettings(defaults: config)
    settings.partnerName = "点点"
    settings.localDemoMode = true
    let coordinator = PetCoordinator(settings: settings)
    let photos = coordinator.photos
    defer { coordinator.stop() }
    let draft = AttachmentDraft(photos)
    let composer = NoteComposerView(
      coordinator: coordinator, settings: settings, attachment: draft, photos: photos, onClose: {})
    let panel = FloatingPanel(
      contentRect: .init(x: 20, y: 80, width: 404, height: 256), allowsKeyFocus: true)
    panel.alphaValue = 0
    panel.contentView = NSHostingView(rootView: composer)
    panel.orderFront(nil)
    func settle(_ duration: Double = 0.25) {
      RunLoop.current.run(until: Date().addingTimeInterval(duration))
    }
    func render(_ p: NSPanel, _ label: String) throws {
      settle()
      let v = p.contentView!
      v.layoutSubtreeIfNeeded()
      guard let bitmap = v.bitmapImageRepForCachingDisplay(in: v.bounds) else {
        fatalError("cannot render")
      }
      v.cacheDisplay(in: v.bounds, to: bitmap)
      if let folder = ProcessInfo.processInfo.environment["PETDUO_TEST_OUTPUT"] {
        let file = URL(fileURLWithPath: folder).appendingPathComponent(label + ".png")
        try bitmap.representation(using: .png, properties: [:])!.write(to: file)
      }
      print(label, v.bounds.size)
    }
    try render(panel, "text")
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let fixture = try Data(
      contentsOf: URL(fileURLWithPath: "Sources/PetDuo/Resources/Sprites/cat_idle_1.png"))
    board.setData(fixture, forType: .png)
    precondition(draft.paste(board))
    for _ in 0..<100 where draft.loading { settle(0.03) }
    precondition(draft.image != nil && draft.error == nil)
    print("PASS private test pasteboard, preview allowed")
    try render(panel, "picture")
    let photo = draft.image!
    coordinator.photos.send(photo, caption: "看我今天的小猫！", tag: "💕") {}
    let banner = FloatingPanel(
      contentRect: .init(x: 0, y: 0, width: 580, height: 150), allowsKeyFocus: false)
    banner.alphaValue = 0
    banner.contentView = NSHostingView(
      rootView: TopBannerView(coordinator: coordinator, settings: settings))
    banner.orderFront(nil)
    try render(banner, "received")
    precondition(coordinator.incomingNote?.picture == photo)
    coordinator.dismissIncomingNote()
    draft.clear()
    precondition(draft.image == nil && coordinator.incomingNote == nil)
    board.clearContents()
    board.setString("normal text", forType: .string)
    precondition(!draft.paste(board))
    let file = URL(fileURLWithPath: "Sources/PetDuo/Resources/Sprites/cat_idle_1.png").absoluteURL
    board.clearContents()
    board.writeObjects([file as NSURL])
    precondition(draft.paste(board))
    for _ in 0..<100 where draft.loading { settle(0.03) }
    precondition(draft.image?.bytes == photo.bytes)
    print("PASS Finder file URL, remove, no auto-send and demo receive")
    settings.localDemoMode = false
    settle()
    precondition(draft.image == nil)
    precondition(draft.paste(board))
    for _ in 0..<100 where draft.loading { settle(0.03) }
    precondition(draft.image?.bytes == photo.bytes)
    try render(panel, "offline")
    coordinator.connectionStatus = .connected(partnerOnline: true)
    try render(panel, "paired")
    photos.update(.connected(partnerOnline: true))
    photos.relayDelay = { 10.5 }
    photos.emit = { _ in fatalError("paused transfer sent a packet") }
    photos.send(photo, caption: "", tag: "📷") { fatalError("unexpected delivery") }
    try render(panel, "waiting")
    guard case .paused = photos.phase else { fatalError("missing countdown") }
    photos.cancel()
    precondition(photos.phase == .idle && draft.image == photo)
    print("PASS waiting can be stopped without losing the draft")
    let viewer = FloatingPanel(
      contentRect: .init(x: 0, y: 0, width: 330, height: 328), allowsKeyFocus: true)
    viewer.alphaValue = 0
    viewer.contentView = NSHostingView(
      rootView: PhotoViewer(image: photo, close: {}).frame(width: 330, height: 328))
    viewer.orderFront(nil)
    try render(viewer, "viewer")
    print("PASS offline, online and photo viewer")
    app.windows.forEach { $0.orderOut(nil) }
  }
}
