import AppKit
import Foundation
import ImageIO

final class TestVault: CredentialVault {
  var values: [String: String] = [:]
  func read(_ account: String) throws -> String? { values[account] }
  func write(_ value: String, account: String) throws { values[account] = value }
}

@main
struct PhotoTests {
  static func checkRelayWindow() {
    var window = RelayWindow()
    for i in 0..<36 {
      precondition(window.reserve(.photo, at: Double(i) * 0.01))
    }
    precondition(!window.reserve(.photo, at: 0.4))
    for _ in 0..<2 { precondition(window.reserve(.ordinary, at: 0.4)) }
    precondition(!window.reserve(.ordinary, at: 0.5))
    for _ in 0..<2 { precondition(window.reserve(.control, at: 0.5)) }
    precondition(!window.reserve(.control, at: 10.49))
    precondition(window.reserve(.control, at: 10.5))
    // The limit slides with each send. A fresh burst cannot start at the first expiry.
    precondition(!window.reserve(.photo, at: 10.51))
    precondition(window.reserve(.photo, at: 10.56))
    precondition(window.delay(.photo, at: 25) == 0)
    print("PASS sliding quota, note and receipt headroom, rolling expiry")
  }

  static func sample(_ size: Int) -> Data {
    // Generated test pattern only. Do not read the user's photos or clipboard.
    let ctx = CGContext(
      data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    for i in 0..<size / 4 {
      for j in 0..<size / 4 {
        let r = CGFloat((i * 97 + j * 53) % 256) / 255
        let g = CGFloat((i + 3 * j) % 256) / 255
        let b = CGFloat((i * 55 + j * 31) % 256) / 255
        ctx.setFillColor(red: r, green: g, blue: b, alpha: 1)
        ctx.fill(CGRect(x: i * 4, y: j * 4, width: 4, height: 4))
      }
    }
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(
      dest, ctx.makeImage()!,
      [
        kCGImagePropertyGPSDictionary: [
          kCGImagePropertyGPSLatitude: 32.0, kCGImagePropertyGPSLatitudeRef: "N",
        ]
      ] as CFDictionary)
    precondition(CGImageDestinationFinalize(dest))
    return data as Data
  }

  @MainActor static func main() async throws {
    checkRelayWindow()
    let address = CommandLine.arguments[1]
    precondition(address.hasPrefix("http://127.0.0.1:"))
    let room = PairSettings.generateRoomCode()
    var suites = [String]()
    defer { for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) } }
    func client(_ pet: PetId) -> PetCoordinator {
      let suite = "petduo.image.integration." + UUID().uuidString
      suites.append(suite)
      let s = PairSettings(defaults: UserDefaults(suiteName: suite)!, credentialVault: TestVault())
      s.serverURL = address
      s.roomCode = room
      s.myPet = pet
      s.localDemoMode = false
      return PetCoordinator(settings: s)
    }
    let a = client(.siamese)
    let b = client(.westie)
    defer {
      a.stop()
      b.stop()
    }
    let online = ConnectionStatus.connected(partnerOnline: true)
    func wait(_ name: String, _ condition: () -> Bool) async throws {
      for _ in 0..<520 {
        if condition() {
          print("PASS", name)
          fflush(stdout)
          return
        }
        try await Task.sleep(nanoseconds: 50_000_000)
      }
      print(
        "FAIL", name, a.connectionStatus.menuLabel, b.connectionStatus.menuLabel, a.photos.phase,
        b.photos.phase)
      exit(1)
    }
    let picture = try NoteImage.prepare(sample(1024))
    let small = try NoteImage.prepare(sample(48))
    let src = CGImageSourceCreateWithData(picture.bytes as CFData, nil)!
    let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil)! as NSDictionary
    precondition(props[kCGImagePropertyGPSDictionary] == nil)
    precondition(picture.bytes.count <= NoteImage.byteLimit && picture.width <= NoteImage.maxEdge)
    precondition((try? NoteImage(received: Data([1, 2, 3]))) == nil)
    precondition((try? NoteImage(received: Data(count: NoteImage.byteLimit + 1))) == nil)
    precondition((try? NoteImage.prepare(Data("not a photo".utf8))) == nil)
    print(
      "PASS valid JPEG, GPS removed, invalid data and size bounds", picture.bytes.count,
      picture.width)
    var delivered = 0
    a.photos.send(small, caption: "no", tag: "💕") { delivered += 1 }
    precondition(!a.photos.phase.busy && delivered == 0)
    a.start()
    b.start()
    try await wait("two clients online") {
      a.connectionStatus == online && b.connectionStatus == online
    }
    a.sendPaperNote(text: "ordinary", tag: "✨")
    try await wait("ordinary note delivered") {
      b.incomingNote?.text == "ordinary" && b.incomingNote?.picture == nil
    }
    // Keep the text open. Delivery can be confirmed before the photo is visible.
    let openNoteID = b.incomingNote?.id
    var frames = 0
    let actual = a.photos.emit!
    a.photos.emit = { env in
      let bytes = try! JSONEncoder().encode(env)
      precondition(!String(decoding: bytes, as: UTF8.self).contains("private caption"))
      precondition(
        env.type == "note_react" && bytes.count < 4096
          && (env.payload?.text?.utf16.count ?? 0) <= 1000)
      frames += 1
      return actual(env)
    }
    let start = ProcessInfo.processInfo.systemUptime
    a.photos.send(picture, caption: "private caption 🐾", tag: "🍵") { delivered += 1 }
    try await wait("photo receipt while a text note is still open") {
      delivered == 1 && b.pendingNoteCount == 1
    }
    let seconds = ProcessInfo.processInfo.systemUptime - start
    precondition(b.incomingNote?.id == openNoteID && b.incomingNote?.text == "ordinary")
    b.dismissIncomingNote()
    precondition(b.pendingNoteCount == 0 && b.incomingNote?.picture == picture)
    precondition(
      b.incomingNote?.text == "private caption 🐾" && b.incomingNote?.tag == "🍵" && frames >= 3)
    print("PASS queued photo and caption appear after dismissing the text")
    print("Sent frames", frames, "in", seconds, "s")
    // A cold 30+ frame send previously took over 12 seconds on localhost.
    precondition(seconds < 5, "unexpected fixed delay during first photo")
    let sent = frames
    a.photos.send(small, caption: "cancel before offer", tag: "📷") { delivered += 1 }
    try await wait("immediate repeat respects receiver cooldown") {
      if case .paused = a.photos.phase { return true }
      return false
    }
    a.photos.cancel()
    precondition(frames == sent && a.photos.phase == .idle)
    b.photos.send(small, caption: "", tag: "💕") { delivered += 1 }
    try await wait("photo without caption, reverse direction") {
      delivered == 2 && a.incomingNote?.picture == small && a.incomingNote?.text == ""
    }
    a.dismissIncomingNote()
    a.sendPaperNote(text: "after photo", tag: "✨")
    try await Task.sleep(nanoseconds: 400_000_000)
    precondition(b.incomingNote?.picture == picture)
    b.dismissIncomingNote()
    try await wait("text queued behind an open photo") { b.incomingNote?.text == "after photo" }
    b.dismissIncomingNote()
    a.photos.send(picture, caption: "again", tag: "📷") { delivered += 1 }
    try await wait("busy socket pauses instead of being disconnected") {
      if case .paused = a.photos.phase { return a.syncClient.photoDelay() > 0 }
      return false
    }
    // Exercise both the two reserved note slots and the deferred send on this socket.
    let receive = b.syncClient.onReceive!
    var duringWait: [String] = []
    b.syncClient.onReceive = { env in
      receive(env)
      if env.type == "note_send", let text = env.payload?.text {
        duringWait.append(text)
        b.dismissIncomingNote()
      }
    }
    let notes = ["one", "two", "three"]
    for text in notes { a.sendPaperNote(text: text, tag: "✨") }
    try await wait("ordinary notes survive photo backpressure in order") { duringWait == notes }
    b.syncClient.onReceive = receive
    try await wait("second large photo resumes with authenticated receipt") {
      delivered == 3 && b.incomingNote?.picture == picture && b.incomingNote?.text == "again"
    }
    precondition(a.connectionStatus == online && b.connectionStatus == online)
    b.dismissIncomingNote()
    let beforeCancel = frames
    a.photos.send(picture, caption: "cancel", tag: "💕") { delivered += 1 }
    try await wait("transfer initiated") {
      frames > beforeCancel + 1 && a.photos.phase.busy
    }
    a.photos.cancel()
    try await Task.sleep(nanoseconds: 900_000_000)
    precondition(delivered == 3 && b.incomingNote == nil)
    var oldFrames = 0
    b.syncClient.onReceive = { env in
      if env.type == "note_react" {
        precondition(env.payload?.tag == "petduo.photo1.offer" && env.payload?.text?.count == 44)
        oldFrames += 1
      }
    }
    a.photos.send(picture, caption: "private caption", tag: "📷") { delivered += 1 }
    try await wait("legacy client gets only the invitation, no photo") {
      !a.photos.phase.busy && oldFrames == 1
    }
    precondition(delivered == 3)
    b.stop()
    try await wait("recipient offline") { a.connectionStatus == .connected(partnerOnline: false) }
    let before = frames
    a.photos.send(small, caption: "offline", tag: "📷") { delivered += 1 }
    precondition(frames == before && delivered == 3 && !a.photos.phase.busy)
    print("PASS offline attempt emitted no frames")
    a.sendPaperNote(text: "offline text", tag: "✨")
    try await Task.sleep(nanoseconds: 300_000_000)
    var pending: [PaperNote] = []
    b.syncClient.onReceive = {
      if $0.type == "room_state" { pending = $0.payload?.pendingNotes ?? [] }
    }
    b.start()
    try await wait("offline mailbox contains only text") {
      pending.count == 1 && pending.first?.text == "offline text"
    }
    a.settings.localDemoMode = true
    a.photos.send(small, caption: "demo", tag: "🍵") { delivered += 1 }
    precondition(a.incomingNote?.picture == small && frames == before && delivered == 4)
    print("PASS offline demo without network")
  }
}
