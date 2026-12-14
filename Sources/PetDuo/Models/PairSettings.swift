import CoreGraphics
import Foundation
import ServiceManagement

@MainActor
public final class PairSettings: ObservableObject {
    public static let defaultServerURL = "wss://diandian-youyou-sync.reminder-assistant.workers.dev"
    private enum Keys {
        static let myPet = "petduo.myPet"
        static let myName = "petduo.myName"
        static let partnerName = "petduo.partnerName"
        static let roomCode = "petduo.roomCode"
        static let serverURL = "petduo.serverURL"
        static let localDemoMode = "petduo.localDemoMode"
        static let petScale = "petduo.petScale"
        static let savedOriginX = "petduo.savedOriginX"
        static let savedOriginY = "petduo.savedOriginY"
        static let hasSavedOrigin = "petduo.hasSavedOrigin"
        static let isPetHidden = "petduo.isPetHidden"
    }

    private let defaults: UserDefaults
    private let credentialVault: CredentialVault

    var pendingPairingID: String {
        get { defaults.string(forKey: "petduo.pendingPairingID") ?? "" }
        set { defaults.set(newValue, forKey: "petduo.pendingPairingID") }
    }
    var pendingPairingCode: String {
        get { defaults.string(forKey: "petduo.pendingPairingCode") ?? "" }
        set { defaults.set(newValue, forKey: "petduo.pendingPairingCode") }
    }
    var pendingPairingServer: String {
        get { defaults.string(forKey: "petduo.pendingPairingServer") ?? "" }
        set { defaults.set(newValue, forKey: "petduo.pendingPairingServer") }
    }
    func clearPendingPairing() { pendingPairingID = ""; pendingPairingCode = ""; pendingPairingServer = "" }
    func pairingCandidate(for base: URL, newAttempt: Bool = false) throws -> String {
        let key = "short-pairing:" + base.absoluteString
        if !newAttempt, let saved = try credentialVault.read(key) { return saved }
        let token = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of:"-",with:"").lowercased()
        try credentialVault.write(token, account:key)
        return token
    }
    func adoptPairing(token: String, endpoint: PairEndpoint) throws {
        try credentialVault.write(token, account:endpoint.scope)
        setDeviceRevoked(false, endpoint:endpoint)
    }

    func deviceToken(for endpoint: PairEndpoint, renew: Bool = false) throws -> String {
        if !renew, let saved = try credentialVault.read(endpoint.scope) { return saved }
        let token = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
        try credentialVault.write(token, account: endpoint.scope)
        return token
    }

    func isDeviceRevoked(_ endpoint: PairEndpoint) -> Bool {
        defaults.bool(forKey: "petduo.revoked.\(endpoint.scope)")
    }

    func setDeviceRevoked(_ revoked: Bool, endpoint: PairEndpoint) {
        defaults.set(revoked, forKey: "petduo.revoked.\(endpoint.scope)")
    }

    @Published public var isPetHidden: Bool {
        didSet { defaults.set(isPetHidden, forKey: Keys.isPetHidden) }
    }

    @Published public var myPet: PetId {
        didSet { defaults.set(myPet.rawValue, forKey: Keys.myPet) }
    }

    @Published public var myName: String {
        didSet { defaults.set(myName, forKey: Keys.myName) }
    }

    @Published public var partnerName: String {
        didSet { defaults.set(partnerName, forKey: Keys.partnerName) }
    }

    @Published public var roomCode: String {
        didSet { defaults.set(roomCode, forKey: Keys.roomCode) }
    }

    /// Example: wss://pet-duo-sync.yourname.workers.dev
    @Published public var serverURL: String {
        didSet { defaults.set(serverURL, forKey: Keys.serverURL) }
    }

    /// True by default when no server URL is configured so user can immediately play on 1 Mac.
    @Published public var localDemoMode: Bool {
        didSet { defaults.set(localDemoMode, forKey: Keys.localDemoMode) }
    }

    /// 0.85 ~ 1.35 visual scale multiplier
    @Published public var petScale: Double {
        didSet { defaults.set(petScale, forKey: Keys.petScale) }
    }

    public var partnerPet: PetId {
        myPet.partner
    }

    public convenience init(defaults: UserDefaults = .standard) {
        self.init(defaults: defaults, credentialVault: KeychainCredentialVault())
    }

    init(defaults: UserDefaults, credentialVault: CredentialVault) {
        self.defaults = defaults
        self.credentialVault = credentialVault
        self.isPetHidden = defaults.bool(forKey: Keys.isPetHidden)
        let savedPet = defaults.string(forKey: Keys.myPet).flatMap(PetId.init(rawValue:)) ?? .siamese
        self.myPet = savedPet
        self.myName = defaults.string(forKey: Keys.myName) ?? (savedPet == .siamese ? "小满" : "阿屿")
        self.partnerName = defaults.string(forKey: Keys.partnerName) ?? (savedPet == .siamese ? "阿屿" : "小满")
        let savedRoom = defaults.string(forKey: Keys.roomCode) ?? ""
        self.roomCode = savedRoom.range(of:"^[a-fA-F0-9]{32}$",options:.regularExpression) != nil ? savedRoom : Self.generateRoomCode()
        let savedURL = defaults.string(forKey: Keys.serverURL) ?? ""
        self.serverURL = savedURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Self.defaultServerURL : savedURL
        if defaults.object(forKey: Keys.localDemoMode) != nil {
            self.localDemoMode = defaults.bool(forKey: Keys.localDemoMode)
        } else {
            self.localDemoMode = savedURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let savedScale = defaults.double(forKey: Keys.petScale)
        self.petScale = savedScale > 0.5 ? savedScale : 1.0
        defaults.set(self.roomCode, forKey: Keys.roomCode)
    }

    public static func generateRoomCode() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").uppercased()
    }

    public func regenerateRoomCode() {
        roomCode = Self.generateRoomCode()
    }

    public var savedPetOrigin: CGPoint? {
        guard defaults.bool(forKey: Keys.hasSavedOrigin) else { return nil }
        return CGPoint(
            x: defaults.double(forKey: Keys.savedOriginX),
            y: defaults.double(forKey: Keys.savedOriginY)
        )
    }

    public func savePetOrigin(_ origin: CGPoint) {
        defaults.set(true, forKey: Keys.hasSavedOrigin)
        defaults.set(origin.x, forKey: Keys.savedOriginX)
        defaults.set(origin.y, forKey: Keys.savedOriginY)
    }

    public var isLaunchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    @discardableResult
    public func setLaunchAtLogin(_ enabled: Bool) -> Bool {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            objectWillChange.send()
            return true
        } catch {
            return false
        }
    }
}
