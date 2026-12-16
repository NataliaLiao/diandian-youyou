import Combine
import CryptoKit
import Foundation

/// Only active while both ends are online. The v1.2.2 relay forwards live
/// reactions to the paired peer without putting them in the offline note mailbox.
/// The service authenticates the peers. Each image gets fresh, in-memory keys.
@MainActor
final class PhotoTransfer: ObservableObject {
  enum Phase: Equatable {
    case idle, waiting
    case sending(Int, Int)
    case verifying
    case failed(String)
    var busy: Bool {
      switch self {
      case .idle, .failed: return false
      default: return true
      }
    }
    var detail: String? {
      switch self {
      case .idle: return nil
      case .waiting: return "正在确认对方能否收图…"
      case .sending(let n, let total): return "正在传图 \(n * 100 / total)%"
      case .verifying: return "等待对方确认接收…"
      case .failed(let reason): return reason
      }
    }
  }

  private typealias PrivateKey = Curve25519.KeyAgreement.PrivateKey
  private struct Header: Codable {
    let caption, tag, receipt: String
  }
  private struct Sending {
    let id = UUID().uuidString
    let key = PrivateKey()
    let receipt = UUID().uuidString
    let picture: NoteImage
    let caption, tag: String
    let delivered: () -> Void
  }
  private struct Receiving {
    let id: String
    let key: SymmetricKey
    let name: String
    var total = 0
    var count = 0
    var ciphertext = Data()
  }
  private static let prefix = "petduo.photo1."
  // 735 bytes become 980 ASCII characters, below the relay's 1000 character limit.
  private static let partSize = 735
  private static let maxParts = 39
  private var sending: Sending?
  private var receiving: Receiving?
  private var nextSend: Task<Void, Never>?
  private var receiveExpiry: Task<Void, Never>?
  private var status: ConnectionStatus = .disconnected
  private var lastOffer: TimeInterval = -100
  private var lastPart: TimeInterval = -100
  private let settings: PairSettings
  var emit: ((SyncEnvelope) -> Bool)?
  var present: ((PaperNote) -> Void)?
  @Published private(set) var phase: Phase = .idle

  init(settings: PairSettings) { self.settings = settings }

  func update(_ next: ConnectionStatus) {
    status = next
    if next != .connected(partnerOnline: true) {
      clearIncoming()
      if sending != nil { fail("连接已中断，图片未确认送达。请重新发送。") }
    }
  }

  func send(_ picture: NoteImage, caption: String, tag: String, delivered: @escaping () -> Void) {
    guard sending == nil else { return }
    guard caption.utf16.count <= 200, tag.utf8.count <= 32 else {
      phase = .failed("图片附言最多 200 字，请缩短后再发。")
      return
    }
    if settings.localDemoMode {
      var note = PaperNote(
        fromPet: settings.partnerPet, fromName: settings.partnerName, text: caption, tag: tag)
      note.picture = picture
      phase = .idle
      present?(note)
      delivered()
      return
    }
    guard status == .connected(partnerOnline: true) else {
      phase = .failed("请等双方都在线后再发图。")
      return
    }
    let job = Sending(picture: picture, caption: caption, tag: tag, delivered: delivered)
    sending = job
    phase = .waiting
    timeout(seconds: 9, id: job.id, reason: "对方未响应，请确认双方都装了图片版并在线。")
    if !frame("offer", id: job.id, data: job.key.publicKey.rawRepresentation.base64EncodedString())
    {
      fail("暂时无法连接，请稍后重试。")
    }
  }

  func cancel() {
    let id = sending?.id
    nextSend?.cancel()
    nextSend = nil
    sending = nil
    phase = .idle
    if let id { _ = frame("cancel", id: id) }
  }

  private func fail(_ message: String) {
    nextSend?.cancel()
    nextSend = nil
    sending = nil
    phase = .failed(message)
  }
  private func clearIncoming() {
    receiveExpiry?.cancel()
    receiveExpiry = nil
    receiving = nil
  }
  private func timeout(seconds: UInt64, id: String, reason: String) {
    nextSend?.cancel()
    nextSend = Task { [weak self] in
      do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
      if self?.sending?.id == id { self?.fail(reason) }
    }
  }
  private func frame(_ verb: String, id: String, data: String = "") -> Bool {
    guard status == .connected(partnerOnline: true), !settings.localDemoMode else { return false }
    let message = verb == "offer" ? "📷 想给你发图，请安装图片版桌宠" : "📷 图片纸条"
    let payload = SyncPayload(text: data, tag: Self.prefix + verb, noteId: id, reaction: message)
    return emit?(SyncEnvelope(type: "note_react", payload: payload)) == true
  }
  private func derive(_ secret: PrivateKey, peer: String, id: String) throws -> SymmetricKey {
    guard peer.utf8.count == 44, let bytes = Data(base64Encoded: peer), bytes.count == 32 else {
      throw Failure.invalid
    }
    let peerKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: bytes)
    let shared = try secret.sharedSecretFromKeyAgreement(with: peerKey)
    return shared.hkdfDerivedSymmetricKey(
      using: SHA256.self, salt: Data(id.utf8),
      sharedInfo: Data(Self.prefix.utf8), outputByteCount: 32)
  }
  private enum Failure: Error { case invalid }

  /// Return false for all ordinary text reactions, including those from older clients.
  func receive(_ env: SyncEnvelope) -> Bool {
    guard env.type == "note_react", let p = env.payload, let tag = p.tag,
      tag.hasPrefix(Self.prefix)
    else { return false }
    guard !settings.localDemoMode, status == .connected(partnerOnline: true),
      env.pet == settings.partnerPet, let id = p.noteId, id.utf8.count == 36,
      UUID(uuidString: id) != nil,
      tag.utf8.count <= 80, let data = p.text, data.utf8.count <= 1000
    else { return true }
    let verb = String(tag.dropFirst(Self.prefix.count))
    switch verb {
    case "offer":
      let now = ProcessInfo.processInfo.systemUptime
      guard now - lastOffer >= 1.5 else { break }
      lastOffer = now
      if receiving != nil {
        _ = frame("busy", id: id)
        break
      }
      let key = PrivateKey()
      guard let derived = try? derive(key, peer: data, id: id) else { break }
      receiving = Receiving(id: id, key: derived, name: env.senderName ?? settings.partnerName)
      receiveExpiry = Task { [weak self] in
        do { try await Task.sleep(nanoseconds: 40_000_000_000) } catch { return }
        if self?.receiving?.id == id { self?.clearIncoming() }
      }
      if !frame("ready", id: id, data: key.publicKey.rawRepresentation.base64EncodedString()) {
        clearIncoming()
      }
    case "ready":
      guard let job = sending, job.id == id, phase == .waiting else { break }
      do { try transmit(job, peer: data) } catch { fail("图片处理失败，请重试。") }
    case "done":
      guard let job = sending, job.id == id, phase == .verifying, data == job.receipt else { break }
      nextSend?.cancel()
      sending = nil
      phase = .idle
      job.delivered()
    case "busy", "bad":
      if sending?.id == id { fail("对方暂时没能收图，请稍后重试。") }
    case "cancel":
      if receiving?.id == id { clearIncoming() }
    default:
      if verb.hasPrefix("part."), receiving?.id == id {
        do { try acceptPart(verb, id: id, data: data) } catch {
          clearIncoming()
          _ = frame("bad", id: id)
        }
      }
    }
    return true
  }

  private func transmit(_ job: Sending, peer: String) throws {
    let key = try derive(job.key, peer: peer, id: job.id)
    var body = try JSONEncoder().encode(
      Header(caption: job.caption, tag: job.tag, receipt: job.receipt))
    body.append(0)
    body.append(job.picture.bytes)
    let sealed = try AES.GCM.seal(body, using: key, authenticating: Data(job.id.utf8))
    guard let packed = sealed.combined else { throw Failure.invalid }
    let size = Self.partSize
    let total = (packed.count + size - 1) / size
    guard total <= Self.maxParts else { throw Failure.invalid }
    let id = job.id
    nextSend?.cancel()
    phase = .sending(0, total)
    nextSend = Task { [weak self] in
      for index in 0..<total {
        // Leave room under the existing 40 events/10s quota for regular interactions.
        let pause = (self?.lastPart ?? -100) + 0.40 - ProcessInfo.processInfo.systemUptime
        if pause > 0 {
          do { try await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000)) } catch { return }
        }
        guard let self, !Task.isCancelled, self.sending?.id == id else { return }
        let range = (index * size)..<min(packed.count, (index + 1) * size)
        self.lastPart = ProcessInfo.processInfo.systemUptime
        if index + 1 == total {
          self.phase = .verifying
        } else {
          self.phase = .sending(index + 1, total)
        }
        if !self.frame(
          "part.\(index).\(total)", id: id, data: packed.subdata(in: range).base64EncodedString())
        {
          self.fail("图片未确认送达，请稍后重试。")
          return
        }
      }
      if self?.sending?.id == id {
        self?.timeout(seconds: 12, id: id, reason: "未收到送达确认，请向对方确认后再试。")
      }
    }
  }

  private func acceptPart(_ verb: String, id: String, data: String) throws {
    let parts = verb.split(separator: ".", omittingEmptySubsequences: false)
    guard var job = receiving, parts.count == 3, let i = Int(parts[1]), let n = Int(parts[2]),
      (1...Self.maxParts).contains(n), i == job.count, i < n, i == 0 || n == job.total,
      let chunk = Data(base64Encoded: data), !chunk.isEmpty, chunk.count <= Self.partSize,
      i == n - 1 || chunk.count == Self.partSize
    else { throw Failure.invalid }
    job.total = n
    job.count += 1
    job.ciphertext.append(chunk)
    receiving = job
    if job.count < n { return }
    let box = try AES.GCM.SealedBox(combined: job.ciphertext)
    let bytes = try AES.GCM.open(box, using: job.key, authenticating: Data(id.utf8))
    guard let sep = bytes.firstIndex(of: 0), sep < 2500 else { throw Failure.invalid }
    let header = try JSONDecoder().decode(Header.self, from: bytes.prefix(upTo: sep))
    guard header.caption.utf16.count <= 200, header.tag.utf8.count <= 32,
      UUID(uuidString: header.receipt) != nil, let present
    else { throw Failure.invalid }
    let photo = try NoteImage(received: Data(bytes.dropFirst(sep + 1)))
    clearIncoming()
    var note = PaperNote(
      id: id, fromPet: settings.partnerPet, fromName: job.name, text: header.caption,
      tag: header.tag)
    note.picture = photo
    present(note)
    _ = frame("done", id: id, data: header.receipt)
  }
}
