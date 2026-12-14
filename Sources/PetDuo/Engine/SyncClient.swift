import AppKit
import Foundation
import Network

@MainActor
public final class SyncClient {
    public var onStatusChange: ((ConnectionStatus) -> Void)?
    public var onReceive: ((SyncEnvelope) -> Void)?

    private let settings: PairSettings
    private var webSocketTask: URLSessionWebSocketTask?
    private let session: URLSession
    private var receiveTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "petduo.nwpath.monitor")
    private var wakeObserver: NSObjectProtocol?

    private var retryAttempt: Int = 0
    private var isManuallyStopped: Bool = false
    private var pendingOutgoing: [SyncEnvelope] = []
    private var currentPartnerOnline: Bool = false

    public init(settings: PairSettings) {
        self.settings = settings
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        self.session = URLSession(configuration: config)
        setupObservers()
    }

    private func setupObservers() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in
                guard let self, !self.isManuallyStopped, !self.settings.localDemoMode else { return }
                if self.webSocketTask == nil {
                    self.connectNow()
                }
            }
        }
        monitor.start(queue: monitorQueue)
        self.pathMonitor = monitor

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isManuallyStopped, !self.settings.localDemoMode else { return }
                self.reconnectImmediately()
            }
        }
    }

    public func start() {
        isManuallyStopped = false
        if settings.localDemoMode || normalizedWebSocketURL() == nil {
            teardownSocket()
            onStatusChange?(.localDemo)
            return
        }
        connectNow()
    }

    public func stop() {
        isManuallyStopped = true
        teardownSocket()
        onStatusChange?(settings.localDemoMode ? .localDemo : .disconnected)
    }

    public func shutdown() {
        stop()
        pathMonitor?.cancel()
        pathMonitor = nil
        if let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            wakeObserver = nil
        }
    }

    public func reconnectImmediately() {
        isManuallyStopped = false
        retryAttempt = 0
        teardownSocket()
        start()
    }

    public func send(_ envelope: SyncEnvelope) {
        guard !settings.localDemoMode else { return }
        guard let task = webSocketTask, task.state == .running else {
            if pendingOutgoing.count < 20 {
                pendingOutgoing.append(envelope)
            }
            return
        }
        sendOverSocket(envelope, task: task)
    }

    private func normalizedWebSocketURL() -> URL? {
        let raw = settings.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }

        var base = raw
        if base.hasPrefix("https://") {
            base = "wss://" + base.dropFirst("https://".count)
        } else if base.hasPrefix("http://") {
            base = "ws://" + base.dropFirst("http://".count)
        } else if !base.hasPrefix("wss://") && !base.hasPrefix("ws://") {
            base = "wss://" + base
        }

        while base.hasSuffix("/") {
            base.removeLast()
        }

        let cleanRoom = settings.roomCode
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
            .filter { $0.isLetter || $0.isNumber }
        guard !cleanRoom.isEmpty else { return nil }

        var components = URLComponents(string: "\(base)/room/\(cleanRoom)")
        components?.queryItems = [
            URLQueryItem(name: "pet", value: settings.myPet.rawValue),
            URLQueryItem(name: "name", value: settings.myName)
        ]
        return components?.url
    }

    private func connectNow() {
        teardownSocket()
        guard !isManuallyStopped, !settings.localDemoMode else {
            onStatusChange?(.localDemo)
            return
        }
        guard let url = normalizedWebSocketURL() else {
            onStatusChange?(.disconnected)
            return
        }

        onStatusChange?(.connecting)
        let task = session.webSocketTask(with: url)
        self.webSocketTask = task
        task.resume()

        // Send initial hello
        let hello = SyncEnvelope(
            type: "hello",
            pet: settings.myPet,
            senderName: settings.myName
        )
        sendOverSocket(hello, task: task)

        // Flush queued envelopes
        let queued = pendingOutgoing
        pendingOutgoing.removeAll()
        for item in queued {
            sendOverSocket(item, task: task)
        }

        startReceiveLoop(for: task)
        startHeartbeat(for: task)
    }

    private func sendOverSocket(_ envelope: SyncEnvelope, task: URLSessionWebSocketTask) {
        guard let data = try? JSONEncoder().encode(envelope),
              let text = String(data: data, encoding: .utf8) else {
            return
        }
        task.send(.string(text)) { [weak self] error in
            if error != nil {
                Task { @MainActor [weak self] in
                    self?.handleSocketFailure()
                }
            }
        }
    }

    private func startReceiveLoop(for task: URLSessionWebSocketTask) {
        receiveTask?.cancel()
        receiveTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    guard let self else { return }
                    self.retryAttempt = 0
                    switch message {
                    case .string(let text):
                        self.decodeAndDispatch(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) {
                            self.decodeAndDispatch(text)
                        }
                    @unknown default:
                        break
                    }
                } catch {
                    guard let self else { return }
                    if !Task.isCancelled {
                        self.handleSocketFailure()
                    }
                    return
                }
            }
        }
    }

    private func decodeAndDispatch(_ text: String) {
        guard let data = text.data(using: .utf8),
              let env = try? JSONDecoder().decode(SyncEnvelope.self, from: data) else {
            return
        }
        if env.type == "presence" || env.type == "room_state" {
            let partnerOnline = env.payload?.partnerOnline ?? false
            currentPartnerOnline = partnerOnline
            onStatusChange?(.connected(partnerOnline: partnerOnline))
            if let partnerName = env.payload?.partnerName, !partnerName.isEmpty {
                settings.partnerName = partnerName
            }
        }
        onReceive?(env)
    }

    private func startHeartbeat(for task: URLSessionWebSocketTask) {
        heartbeatTask?.cancel()
        heartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                guard let self, self.webSocketTask === task else { return }
                task.sendPing { [weak self] error in
                    if error != nil {
                        Task { @MainActor [weak self] in
                            self?.handleSocketFailure()
                        }
                    }
                }
            }
        }
    }

    private func handleSocketFailure() {
        teardownSocket()
        guard !isManuallyStopped else { return }
        if settings.localDemoMode {
            onStatusChange?(.localDemo)
            return
        }
        onStatusChange?(.disconnected)
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        reconnectTask?.cancel()
        retryAttempt = min(retryAttempt + 1, 5)
        let delaySeconds = min(pow(2.0, Double(retryAttempt)), 20.0)
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            guard let self, !Task.isCancelled, !self.isManuallyStopped else { return }
            self.connectNow()
        }
    }

    private func teardownSocket() {
        receiveTask?.cancel()
        receiveTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        currentPartnerOnline = false
    }
}
