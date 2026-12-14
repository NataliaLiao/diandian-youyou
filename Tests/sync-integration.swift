import Foundation

final class MemoryVault: CredentialVault {
    var items: [String: String] = [:]
    func read(_ account: String) throws -> String? { items[account] }
    func write(_ secret: String, account: String) throws { items[account] = secret }
}

@main
struct SyncIntegration {
    @MainActor
    static func main() async throws {
        let address = CommandLine.arguments[1]
        let room = PairSettings.generateRoomCode()
        var suites: [String] = []
        func settings(_ vault: MemoryVault, pet: PetId) -> (PairSettings, UserDefaults) {
            let suite = "petduo.integration.\(UUID().uuidString)"
            suites.append(suite)
            let defaults = UserDefaults(suiteName: suite)!
            let settings = PairSettings(defaults: defaults, credentialVault: vault)
            settings.roomCode = room; settings.serverURL = address; settings.myPet = pet; settings.localDemoMode = false
            return (settings, defaults)
        }
        defer { suites.forEach { UserDefaults.standard.removePersistentDomain(forName: $0) } }
        let oldVault = MemoryVault()
        let (oldSettings, oldDefaults) = settings(oldVault, pet: .siamese)
        let (peerSettings, _) = settings(MemoryVault(), pet: .westie)
        let (newSettings, _) = settings(MemoryVault(), pet: .siamese)
        let old = SyncClient(settings: oldSettings), peer = SyncClient(settings: peerSettings), fresh = SyncClient(settings: newSettings)
        var oldState: ConnectionStatus = .disconnected, peerState: ConnectionStatus = .disconnected, newState: ConnectionStatus = .disconnected
        old.onStatusChange = { oldState = $0 }; peer.onStatusChange = { peerState = $0 }; fresh.onStatusChange = { newState = $0 }
        defer { old.shutdown(); peer.shutdown(); fresh.shutdown() }
        func wait(_ name: String, _ condition: () -> Bool) async throws {
            for _ in 0..<150 { if condition() { print("PASS \(name)"); return }; try await Task.sleep(nanoseconds: 100_000_000) }
            fatalError("Timed out: \(name); old=\(oldState.menuLabel) peer=\(peerState.menuLabel) new=\(newState.menuLabel)")
        }
        old.start(); peer.start()
        try await wait("two real Swift clients connect") { oldState == .connected(partnerOnline: true) && peerState == .connected(partnerOnline: true) }
        fresh.start()
        try await wait("new device cannot connect without authorization") { if case .blocked = newState { return true }; return false }
        let code = try await peer.makeTransferCode(for: .siamese)
        fresh.takeOver(using: code)
        try await wait("takeover revokes old client and connects new client") { oldState == .revoked && newState == .connected(partnerOnline: true) }
        old.reconnectImmediately()
        try await wait("manual reconnect cannot undo revocation") { oldState == .revoked }
        let restored = PairSettings(defaults: oldDefaults, credentialVault: oldVault)
        let target = try PairEndpoint(server: address, room: room, pet: .siamese)
        precondition(restored.isDeviceRevoked(target))
        // Even tampering with the local revoked flag cannot bypass server-side revocation.
        restored.setDeviceRevoked(false, endpoint: target)
        let restarted = SyncClient(settings: restored)
        var restartState: ConnectionStatus = .disconnected
        restarted.onStatusChange = { restartState = $0 }
        restarted.start()
        try await wait("server rejects old credential after simulated app restart") { restartState == .revoked }
        restarted.shutdown()
        var received = false
        peer.onReceive = { if $0.type == "poke" { received = true } }
        fresh.send(SyncEnvelope(type: "poke", pet: .siamese))
        try await wait("new device can still communicate with partner") { received }
        let recovery = try await peer.makeTransferCode(for: .siamese)
        old.takeOver(using: recovery)
        try await wait("revoked device needs new authorization and a fresh credential to return") {
            oldState == .connected(partnerOnline: true) && newState == .revoked
        }
        let renewed = try oldSettings.deviceToken(for: target)
        let saved = try PairSettings(defaults: oldDefaults, credentialVault: oldVault).deviceToken(for: target)
        precondition(renewed == saved)
        precondition(!oldSettings.isDeviceRevoked(target))
        print("7 real Swift/Worker integration checks passed")
    }
}
