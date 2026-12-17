import AppKit
import Foundation
import Network

/// Both relays allow 40 messages per socket per 10 s. Count a sliding window,
/// including text and acknowledgements, with a small margin for network jitter.
struct RelayWindow {
    enum Traffic: Int {
        case photo = 36       // Keep four slots for notes and control messages.
        case ordinary = 38    // Keep two slots for a simultaneous incoming image.
        case control = 40
    }

    private static let interval: TimeInterval = 10.5
    private var sent: [TimeInterval] = []

    func delay(_ traffic: Traffic, at now: TimeInterval) -> TimeInterval {
        let i = sent.count - traffic.rawValue
        guard i >= 0 else { return 0 }
        return max(0, sent[i] + Self.interval - now)
    }

    mutating func reserve(_ traffic: Traffic, at now: TimeInterval) -> Bool {
        guard delay(traffic, at: now) == 0 else { return false }
        if sent.count == Traffic.control.rawValue { sent.removeFirst() }
        sent.append(now)
        return true
    }
}

@MainActor
public final class SyncClient {
    public var onStatusChange: ((ConnectionStatus) -> Void)?
    public var onReceive: ((SyncEnvelope) -> Void)?
    private let settings: PairSettings
    private let session: URLSession
    private var socket: URLSessionWebSocketTask?
    private var connectionTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private var wakeObserver: NSObjectProtocol?
    private var activeEndpoint: PairEndpoint?
    private var generation = UUID()
    private var stopped = true
    private var retry = 0
    private var pending: [SyncEnvelope] = []
    private var relayWindow = RelayWindow()
    private var drainTask: Task<Void, Never>?

    public init(settings: PairSettings) {
        self.settings = settings
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        self.session = URLSession(configuration: config)
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in
                guard let self, !self.stopped, self.socket == nil, self.connectionTask == nil else { return }
                self.start()
            }
        }
        monitor.start(queue: DispatchQueue(label: "petduo.network"))
        pathMonitor = monitor
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.stopped else { return }
                self.start()
            }
        }
    }
    public func start() { connect(transferCode: nil) }
    public func reconnectImmediately() { retry = 0; connect(transferCode: nil) }
    public func takeOver(using code: String) { retry = 0; connect(transferCode: code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()) }
    public func stop() { stopped = true; teardown(); onStatusChange?(settings.localDemoMode ? .localDemo : .disconnected) }
    public func shutdown() {
        stop(); pathMonitor?.cancel(); pathMonitor = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
    }
    private func endpoint() throws -> PairEndpoint { try PairEndpoint(server: settings.serverURL, room: settings.roomCode, pet: settings.myPet) }
    private func connect(transferCode: String?) {
        teardown()
        if settings.localDemoMode { stopped = true; onStatusChange?(.localDemo); return }
        let target: PairEndpoint
        do { target = try endpoint() } catch { stopped = true; onStatusChange?(.blocked(error.localizedDescription)); return }
        if activeEndpoint?.scope != target.scope { pending.removeAll() }
        activeEndpoint = target
        if settings.isDeviceRevoked(target) && transferCode == nil {
            stopped = true; onStatusChange?(.revoked); return
        }
        stopped = false
        let attempt = generation
        onStatusChange?(.connecting)
        connectionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                // Never reuse a revoked credential, even during an explicitly authorized takeover.
                let renew = transferCode != nil && self.settings.isDeviceRevoked(target)
                let token = try self.settings.deviceToken(for: target, renew: renew)
                // Persist the candidate before sending. If the successful bind response is lost,
                // reconnect with that same candidate rather than rotate again and consume a used code.
                if renew { self.settings.setDeviceRevoked(false, endpoint: target) }
                var body = ["pet": target.pet.rawValue, "deviceToken": token]
                if let transferCode { body["transferCode"] = transferCode }
                _ = try await self.post(target, action: "bind", body: body)
                guard attempt == self.generation, !Task.isCancelled, self.current(target) else { return }
                self.settings.setDeviceRevoked(false, endpoint: target)
                self.connectionTask = nil
                self.openSocket(target, token: token)
            } catch {
                guard attempt == self.generation, !Task.isCancelled else { return }
                self.connectionTask = nil
                self.failed(error, target: target)
            }
        }
    }
    private func current(_ target: PairEndpoint) -> Bool { (try? endpoint().scope) == target.scope }
    private struct APIError: LocalizedError {
        let code: String
        let status: Int
        var errorDescription: String? {
            switch code {
            case "takeover_required": return "此角色已绑定其他电脑，请使用换机码接管。"
            case "invalid_transfer": return "换机码无效或已过期，请重新生成。"
            case "not_bound": return "该角色尚未绑定设备。"
            case "rate_limited": return "操作过于频繁，请稍后重试。"
            case "upgrade_required": return "服务协议不兼容，请更新应用或服务。"
            default: return "同步服务请求失败（\(status)）。"
            }
        }
    }
    private func post(_ target: PairEndpoint, action: String, body: [String: String], token: String? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: target.url(action))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard http.statusCode == 200 else { throw APIError(code: json["error"] as? String ?? "unknown", status: http.statusCode) }
        return json
    }
    public func makeTransferCode(for pet: PetId) async throws -> String {
        let target = try endpoint()
        let token = try settings.deviceToken(for: target)
        let json = try await post(target, action: "transfer", body: ["pet": target.pet.rawValue, "targetPet": pet.rawValue], token: token)
        guard let code = json["code"] as? String else { throw URLError(.cannotParseResponse) }
        return code
    }
    func ensureBoundForPairing(_ target: PairEndpoint, token: String) async throws {
        _ = try await post(target, action:"bind", body:["pet":target.pet.rawValue,"deviceToken":token])
    }
    private func failed(_ error: Error, target: PairEndpoint) {
        if let api = error as? APIError {
            if api.code == "device_revoked" { revoke(target); return }
            if api.status < 500 { stopped = true; onStatusChange?(.blocked(api.localizedDescription)); return }
        }
        if error is CredentialError { stopped = true; onStatusChange?(.blocked(error.localizedDescription)); return }
        onStatusChange?(.disconnected)
        scheduleReconnect()
    }
    private func revoke(_ target: PairEndpoint) {
        settings.setDeviceRevoked(true, endpoint: target)
        stopped = true; pending.removeAll(); teardown(); onStatusChange?(.revoked)
    }
    private func openSocket(_ target: PairEndpoint, token: String) {
        var parts = URLComponents(url: target.url("socket"), resolvingAgainstBaseURL: false)!
        parts.scheme = target.base.scheme == "https" ? "wss" : "ws"
        parts.queryItems = [URLQueryItem(name: "pet", value: target.pet.rawValue), URLQueryItem(name: "name", value: settings.myName)]
        var request = URLRequest(url: parts.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let ws = session.webSocketTask(with: request)
        socket = ws; ws.resume()
        receiveTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await ws.receive()
                    guard let self, self.socket === ws, self.current(target) else { return }
                    let data: Data
                    switch message {
                    case .string(let text): data = Data(text.utf8)
                    case .data(let bytes): data = bytes
                    @unknown default: continue
                    }
                    self.receive(data, target: target)
                } catch {
                    guard let self, self.socket === ws, !Task.isCancelled else { return }
                    if ws.closeCode.rawValue == 4001 {
                        self.revoke(target)
                    } else if ws.closeCode.rawValue == 4002 {
                        self.stopped = true
                        self.pending.removeAll()
                        self.teardown()
                        self.onStatusChange?(.blocked("另一实例已连接，请关闭重复运行的应用。"))
                    } else { self.socketFailed(ws) }
                    return
                }
            }
        }
        heartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                guard !Task.isCancelled, let self, self.socket === ws else { return }
                ws.sendPing { [weak self] error in
                    guard error != nil else { return }
                    Task { @MainActor [weak self] in self?.socketFailed(ws) }
                }
            }
        }
    }
    private func receive(_ data: Data, target: PairEndpoint) {
        guard let env = try? JSONDecoder().decode(SyncEnvelope.self, from: data) else { return }
        if env.type == "device_revoked" { revoke(target); return }
        if env.type == "session_replaced" {
            stopped = true; pending.removeAll(); teardown(); onStatusChange?(.blocked("另一实例已连接，请关闭重复运行的应用。")); return
        }
        if env.type == "room_state" || env.type == "presence" {
            retry = 0
            onStatusChange?(.connected(partnerOnline: env.payload?.partnerOnline ?? false))
            if let name = env.payload?.partnerName, !name.isEmpty { settings.partnerName = name }
        }
        if env.type == "room_state" { drainPending() }
        onReceive?(env)
        if env.type == "note_send", let id = env.payload?.noteId { acknowledge(id) }
        if env.type == "room_state" { env.payload?.pendingNotes?.forEach { acknowledge($0.id) } }
    }
    private func acknowledge(_ id: String) { send(SyncEnvelope(type: "note_ack", payload: SyncPayload(noteId: id))) }
    func photoDelay() -> TimeInterval {
        relayWindow.delay(.photo, at: ProcessInfo.processInfo.systemUptime)
    }

    private func write(_ text: String, on ws: URLSessionWebSocketTask) {
        ws.send(.string(text)) { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor [weak self] in self?.socketFailed(ws) }
        }
    }

    /// Ephemeral frames cannot be retried on a new socket or after re-pairing.
    func sendLivePhotoFrame(_ envelope: SyncEnvelope) -> Bool {
        guard !settings.localDemoMode, !stopped,
              let target = activeEndpoint, current(target),
              let ws = socket, ws.state == .running,
              let data = try? JSONEncoder().encode(envelope), data.count < 4096,
              let text = String(data:data,encoding:.utf8) else { return false }
        guard relayWindow.reserve(.control, at: ProcessInfo.processInfo.systemUptime) else { return false }
        write(text, on: ws)
        return true
    }
    public func send(_ envelope: SyncEnvelope) {
        guard !settings.localDemoMode, !stopped else { return }
        guard let target = activeEndpoint, current(target) else { return }
        // A live socket can now be temporarily backlogged. Don't apply the
        // disconnected queue's limit to text notes or acknowledgements in flight.
        let liveNote = socket?.state == .running &&
            (envelope.type == "note_send" || envelope.type == "note_ack")
        guard liveNote || pending.count < 20 else { return }
        pending.append(envelope)
        drainPending()
    }

    private func drainPending() {
        guard drainTask == nil, !settings.localDemoMode, !stopped,
              let target = activeEndpoint, current(target),
              let ws = socket, ws.state == .running else { return }
        while let envelope = pending.first {
            let now = ProcessInfo.processInfo.systemUptime
            guard relayWindow.reserve(.ordinary, at: now) else {
                let delay = relayWindow.delay(.ordinary, at: now)
                drainTask = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                    catch { return }
                    guard let self, self.socket === ws, !Task.isCancelled else { return }
                    self.drainTask = nil
                    self.drainPending()
                }
                return
            }
            pending.removeFirst()
            guard let data = try? JSONEncoder().encode(envelope),
                  let text = String(data: data, encoding: .utf8) else { continue }
            write(text, on: ws)
        }
    }
    private func socketFailed(_ ws: URLSessionWebSocketTask) {
        guard socket === ws else { return }
        teardown(); guard !stopped else { return }
        onStatusChange?(.disconnected); scheduleReconnect()
    }
    private func scheduleReconnect() {
        reconnectTask?.cancel(); retry = min(retry + 1, 5)
        let delay = min(pow(2.0, Double(retry)), 20)
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self, !self.stopped else { return }
            self.start()
        }
    }
    private func teardown() {
        generation = UUID()
        drainTask?.cancel(); drainTask = nil
        relayWindow = RelayWindow()
        connectionTask?.cancel(); connectionTask = nil
        receiveTask?.cancel(); receiveTask = nil
        heartbeatTask?.cancel(); heartbeatTask = nil
        reconnectTask?.cancel(); reconnectTask = nil
        let old = socket; socket = nil; old?.cancel(with: .goingAway, reason: nil)
    }
}
