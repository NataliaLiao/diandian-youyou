import AppKit
import CryptoKit
import Foundation

@MainActor
final class PairingClient: ObservableObject {
    @Published var code = ""
    @Published var issuedStatus = ""
    @Published var candidateName = ""
    @Published var joiningStatus = ""
    @Published var errorMessage = ""
    @Published var busy = false
    @Published var invitationMode = "join"
    private let settings: PairSettings
    private let sync: SyncClient
    private let session = URLSession(configuration: .ephemeral)
    private var issuer: (endpoint: PairEndpoint, token: String, id: String)?
    private var issuePoll: Task<Void, Never>?
    private var joinPoll: Task<Void, Never>?
    private var action: Task<Void, Never>?
    private var operation = UUID()

    init(settings: PairSettings, sync: SyncClient) { self.settings = settings; self.sync = sync }

    private func request(base: URL, action: String, body: [String: String], token: String) async throws -> [String: Any] {
        var request = URLRequest(url: base.appendingPathComponent("v3/pairing/\(action)"))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await session.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw PairingFailure(code: json["error"] as? String ?? "network")
        }
        return json
    }
    func issue(target: PetId, mode: String) {
        guard !busy else { return }
        issuePoll?.cancel(); errorMessage = ""; code = ""; candidateName = ""; issuedStatus = ""; busy = true
        let op = UUID(); operation = op
        action = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.operation == op { self.busy = false } }
            do {
                let endpoint = try PairEndpoint(server: self.settings.serverURL, room: self.settings.roomCode, pet: self.settings.myPet)
                let token = try self.settings.deviceToken(for: endpoint)
                if self.settings.isDeviceRevoked(endpoint) { throw PairingFailure(code: "device_revoked") }
                try await self.sync.ensureBoundForPairing(endpoint, token: token)
                let result = try await self.request(base: endpoint.base, action: "create", body: ["room": endpoint.room, "pet": endpoint.pet.rawValue, "targetPet": target.rawValue, "mode": mode], token: token)
                guard self.operation == op, !Task.isCancelled,
                      let id = result["id"] as? String, let code = result["code"] as? String else { return }
                self.issuer = (endpoint, token, id)
                self.code = code; self.issuedStatus = "waiting"; self.invitationMode = mode
                self.settings.localDemoMode = false
                self.sync.reconnectImmediately()
                self.pollIssuer()
            } catch { if self.operation == op, !Task.isCancelled { self.errorMessage = error.localizedDescription } }
        }
    }
    func approve() {
        guard let issuer, !busy else { return }
        busy = true; errorMessage = ""
        action = Task { @MainActor [weak self] in
            guard let self else { return }; defer { self.busy = false }
            do {
                _ = try await self.request(base: issuer.endpoint.base, action: "approve", body: ["id":issuer.id], token:issuer.token)
                self.issuedStatus = "approved"; self.code = ""; self.candidateName = ""; self.issuePoll?.cancel()
            } catch { self.errorMessage = error.localizedDescription }
        }
    }
    func cancelInvitation() {
        guard let issuer else { return }
        issuePoll?.cancel(); code = ""; candidateName = ""; issuedStatus = ""; self.issuer = nil
        Task { try? await request(base:issuer.endpoint.base, action:"cancel", body:["id":issuer.id], token:issuer.token) }
    }
    private func pollIssuer() {
        issuePoll?.cancel()
        issuePoll = Task { @MainActor [weak self] in
            guard let self, let issuer = self.issuer else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                do {
                    let response = try await self.request(base:issuer.endpoint.base,action:"status",body:["id":issuer.id],token:issuer.token)
                    guard !Task.isCancelled else { return }
                    self.issuedStatus = response["status"] as? String ?? "waiting"
                    self.candidateName = response["deviceName"] as? String ?? "新电脑"
                    if self.issuedStatus == "approved" { self.code = ""; return }
                } catch {
                    guard !Task.isCancelled else { return }
                    self.errorMessage = error.localizedDescription; self.code = ""; return
                }
            }
        }
    }
    func join(code: String) {
        guard !busy, code.range(of:"^[0-9]{4}$",options:.regularExpression) != nil else { return }
        guard settings.pendingPairingID.isEmpty else { errorMessage = "请先完成或取消当前配对。"; return }
        joinPoll?.cancel(); busy = true; errorMessage = ""; joiningStatus = "提交中"
        let op = UUID(); operation = op
        action = Task { @MainActor [weak self] in
            guard let self else { return }; defer { if self.operation == op { self.busy = false } }
            do {
                let endpoint = try PairEndpoint(server:self.settings.serverURL,room:self.settings.roomCode,pet:self.settings.myPet)
                // Candidate secret is durable before the short code is consumed, so a retry can resume.
                let secret = try self.settings.pairingCandidate(for: endpoint.base, newAttempt: self.settings.pendingPairingCode != code)
                self.settings.pendingPairingCode = code
                let result = try await self.request(base:endpoint.base,action:"claim",body:["code":code,"deviceName":Host.current().localizedName ?? "新电脑"],token:secret)
                guard !Task.isCancelled, self.operation == op, let id = result["id"] as? String else { return }
                self.settings.pendingPairingID = id
                self.settings.pendingPairingServer = endpoint.base.absoluteString
                self.pollJoin(base:endpoint.base, id:id, token:secret)
            } catch { if !Task.isCancelled { self.errorMessage = error.localizedDescription; self.joiningStatus = "" } }
        }
    }
    func resume() {
        guard !settings.pendingPairingID.isEmpty, let base = URL(string:settings.pendingPairingServer) else { return }
        do { pollJoin(base:base,id:settings.pendingPairingID,token:try settings.pairingCandidate(for:base)) }
        catch { errorMessage = error.localizedDescription }
    }
    func cancelJoin() {
        guard !busy else { return }
        if let base = URL(string:settings.pendingPairingServer), !settings.pendingPairingID.isEmpty,
           let token = try? settings.pairingCandidate(for:base) {
            let id = settings.pendingPairingID
            busy = true
            Task { @MainActor in
                defer { busy = false }
                do {
                    let result = try await request(base:base,action:"cancel",body:["id":id],token:token)
                    if result["status"] as? String == "approved" {
                        // Approval won the race; finish adopting the already-bound credential.
                        pollJoin(base:base,id:id,token:token)
                    } else {
                        joinPoll?.cancel(); joiningStatus = ""; settings.clearPendingPairing()
                    }
                } catch { errorMessage = error.localizedDescription }
            }
        }
    }
    private func pollJoin(base: URL, id: String, token: String) {
        joiningStatus = "等待生成码的电脑确认"
        joinPoll?.cancel()
        joinPoll = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    let response = try await self.request(base:base,action:"result",body:["id":id],token:token)
                    guard !Task.isCancelled else { return }
                    if response["status"] as? String == "approved" {
                        guard let room = response["room"] as? String, let petRaw = response["pet"] as? String, let pet = PetId(rawValue:petRaw) else { throw PairingFailure(code:"network") }
                        let endpoint = try PairEndpoint(server:base.absoluteString,room:room,pet:pet)
                        // Credentials first, settings last. Never expose a half-configured new pairing.
                        try self.settings.adoptPairing(token:token,endpoint:endpoint)
                        self.sync.stop()
                        self.settings.roomCode = room; self.settings.myPet = pet
                        self.settings.serverURL = base.absoluteString.replacingOccurrences(of:"https://",with:"wss://").replacingOccurrences(of:"http://",with:"ws://")
                        self.settings.localDemoMode = false
                        self.settings.clearPendingPairing()
                        self.joiningStatus = "配对完成"
                        self.sync.reconnectImmediately()
                        return
                    }
                    if response["status"] as? String == "failed" { throw PairingFailure(code:"expired_code") }
                } catch {
                    guard !Task.isCancelled else { return }
                    if let failure = error as? PairingFailure {
                        self.errorMessage = failure.localizedDescription
                        self.joiningStatus = ""; self.settings.clearPendingPairing(); return
                    }
                    self.joiningStatus = "网络暂时中断，正在重试"
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }
}

private struct PairingFailure: LocalizedError {
    let code: String
    var errorDescription: String? {
        switch code {
        case "invalid_code", "expired_code": return "配对码无效、已过期或已使用，请重新生成。"
        case "rate_limited": return "尝试过于频繁，请 10 分钟后再试。"
        case "already_paired": return "对方已配对；换电脑请生成换机码。"
        case "device_revoked", "unauthorized": return "此电脑已解绑，请让另一台已配对电脑生成换机码。"
        case "not_bound": return "这个角色还没有绑定电脑。"
        case "stale_invitation": return "设备状态已变化，请重新生成配对码。"
        case "no_request": return "还没有待确认的新设备。"
        default: return "暂时无法完成配对，请稍后重试。"
        }
    }
}
