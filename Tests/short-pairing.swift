import AppKit
import Foundation

final class PairTestVault: CredentialVault {
    var values: [String:String] = [:]
    func read(_ account: String) throws -> String? { values[account] }
    func write(_ secret: String, account: String) throws { values[account] = secret }
}

@main
struct ShortPairingChecks {
    @MainActor
    static func main() async throws {
        let address = CommandLine.arguments[1]
        var suites: [String] = []
        func make() -> (PairSettings, SyncClient, PairingClient, UserDefaults, PairTestVault) {
            let suite = "petduo.short-tests.\(UUID().uuidString)"; suites.append(suite)
            let defaults = UserDefaults(suiteName:suite)!
            let vault = PairTestVault()
            let settings = PairSettings(defaults:defaults,credentialVault:vault)
            settings.serverURL = address
            let sync = SyncClient(settings:settings)
            return (settings,sync,PairingClient(settings:settings,sync:sync),defaults,vault)
        }
        defer { suites.forEach { UserDefaults.standard.removePersistentDomain(forName:$0) } }
        let (a,sa,pa,_,_) = make()
        let (b,sb,pb,db,vb) = make()
        let (c,sc,pc,_,_) = make()
        defer { sa.shutdown();sb.shutdown();sc.shutdown() }
        var as_: ConnectionStatus = .disconnected, bs: ConnectionStatus = .disconnected, cs: ConnectionStatus = .disconnected
        sa.onStatusChange = { as_ = $0 }; sb.onStatusChange = { bs = $0 }; sc.onStatusChange = { cs = $0 }
        func wait(_ name: String, _ test: () -> Bool) async throws {
            for _ in 0..<300 {
                if test() { print("PASS \(name)");return }
                try await Task.sleep(nanoseconds:100_000_000)
            }
            fatalError("\(name): \(pa.errorMessage) / \(pb.errorMessage) / \(pc.errorMessage); \(as_.menuLabel) / \(bs.menuLabel) / \(cs.menuLabel)")
        }
        pa.issue(target:.westie,mode:"join")
        try await wait("host receives a four-digit code") { pa.code.count == 4 }
        let untouchedRoom = b.roomCode
        pb.join(code:pa.code)
        try await wait("issuer sees pending request") { pa.issuedStatus == "pending" }
        precondition(b.roomCode == untouchedRoom)
        pa.approve()
        try await wait("only four digits pair the other computer and choose the opposite role") {
            as_ == .connected(partnerOnline:true) && bs == .connected(partnerOnline:true)
        }
        precondition(a.roomCode == b.roomCode && b.myPet == .westie)
        precondition(db.string(forKey:"petduo.roomCode") == a.roomCode)
        sb.shutdown()
        let restored = PairSettings(defaults:db,credentialVault:vb)
        let restarted = SyncClient(settings:restored)
        var restartState: ConnectionStatus = .disconnected
        restarted.onStatusChange = { restartState = $0 }
        restarted.start()
        try await wait("restart reconnects without another code") { restartState == .connected(partnerOnline:true) }
        // Use original issuer to authorize recovery while the other old computer is offline.
        pa.issue(target:.westie,mode:"transfer")
        try await wait("partner generates a short replacement code") { pa.code.count == 4 && pa.invitationMode == "transfer" }
        pc.join(code:pa.code)
        try await wait("replacement still awaits trusted approval") { pa.issuedStatus == "pending" }
        pa.approve()
        try await wait("new computer inherits role; old credential is revoked") { cs == .connected(partnerOnline:true) && restartState == .revoked }
        precondition(c.myPet == .westie && c.roomCode == a.roomCode)
        restarted.reconnectImmediately()
        try await wait("old computer cannot automatically reclaim role") { restartState == .revoked }
        restarted.shutdown()
        print("8 short-pairing native checks passed")
    }
}
