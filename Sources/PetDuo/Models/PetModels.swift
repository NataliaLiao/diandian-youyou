import Foundation

public enum PetId: String, Codable, CaseIterable, Identifiable {
    case siamese
    case westie

    public var id: String { rawValue }

    public var defaultPetName: String {
        switch self {
        case .siamese: return "悠悠"
        case .westie: return "点点"
        }
    }

    public var breedLabel: String {
        switch self {
        case .siamese: return "暹罗猫"
        case .westie: return "西高地白梗"
        }
    }

    public var emoji: String {
        switch self {
        case .siamese: return "🐱"
        case .westie: return "🐶"
        }
    }

    public var treatEmoji: String {
        switch self {
        case .siamese: return "🐟"
        case .westie: return "🦴"
        }
    }

    public var treatName: String {
        switch self {
        case .siamese: return "冻干小鱼"
        case .westie: return "小肉干"
        }
    }

    public var partner: PetId {
        self == .siamese ? .westie : .siamese
    }
}

public enum PetClipKey: String, Codable, CaseIterable {
    case idle
    case walk
    case happy
    case poked
    case eat
    case play
    case drag
    case sleep
}

public enum PetMood: String, Codable {
    case cozy
    case happy
    case playful
    case sleepy
}

public enum VisitLocation: Equatable {
    case home
    case visitingPartner   // My pet is currently at partner's Mac
    case hostingPartner    // Partner's pet is currently at my Mac (Two Cuties!)
}

public enum DoorPhase: Equatable {
    case hidden
    case walkingToDoor
    case enteringDoor
    case doorOpeningForArrival
    case exitingDoor
    case walkingToHost
    case guestWalkingToDoor
    case guestLeavingDoor
    case returningFromDoor
}

public enum DoorSide: Equatable {
    case left
    case right
}

public struct PaperNote: Codable, Identifiable, Equatable {
    // Photos are delivered separately and must never enter the text mailbox.
    enum CodingKeys: String, CodingKey { case id, fromPet, fromName, text, tag, timestamp }
    var picture: NoteImage? = nil
    public let id: String
    public let fromPet: PetId
    public let fromName: String
    public let text: String
    public let tag: String
    public let timestamp: TimeInterval

    public init(
        id: String = UUID().uuidString,
        fromPet: PetId,
        fromName: String,
        text: String,
        tag: String = "💕",
        timestamp: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.id = id
        self.fromPet = fromPet
        self.fromName = fromName
        self.text = text
        self.tag = tag
        self.timestamp = timestamp
    }
}

public struct ReplyNotice: Equatable {
    public let id: String
    public let fromName: String
    public let text: String

    public init(id: String = UUID().uuidString, fromName: String, text: String) {
        self.id = id
        self.fromName = fromName
        self.text = text
    }
}

public struct FloatingProp: Equatable {
    public let id: String
    public let emoji: String
    public let kind: PropKind

    public enum PropKind: Equatable {
        case treat
        case ball
    }
}

public enum ConnectionStatus: Equatable {
    case localDemo
    case disconnected
    case revoked
    case blocked(String)
    case connecting
    case connected(partnerOnline: Bool)

    public var menuLabel: String {
        switch self {
        case .localDemo:
            return "本地单机体验中"
        case .disconnected:
            return "未连接同步服务"
        case .revoked:
            return "已在新设备接管 · 此设备已解绑"
        case .blocked(let message):
            return message
        case .connecting:
            return "正在连接房间…"
        case .connected(let partnerOnline):
            return partnerOnline ? "对方在线 · 已同步" : "已连线 · 对方暂离"
        }
    }

    public var dotColorHex: String {
        switch self {
        case .localDemo: return "#F59E0B"
        case .disconnected: return "#94A3B8"
        case .revoked, .blocked: return "#EF4444"
        case .connecting: return "#F59E0B"
        case .connected(let online): return online ? "#22C55E" : "#64748B"
        }
    }
}

/// Wire protocol shared between macOS app, Cloudflare Durable Object, and local Node relay.
public struct SyncEnvelope: Codable {
    public let type: String
    public let pet: PetId?
    public let senderName: String?
    public let payload: SyncPayload?
    public let timestamp: TimeInterval?

    public init(
        type: String,
        pet: PetId? = nil,
        senderName: String? = nil,
        payload: SyncPayload? = nil,
        timestamp: TimeInterval? = Date().timeIntervalSince1970
    ) {
        self.type = type
        self.pet = pet
        self.senderName = senderName
        self.payload = payload
        self.timestamp = timestamp
    }
}

public struct SyncPayload: Codable {
    public let text: String?
    public let tag: String?
    public let noteId: String?
    public let reaction: String?
    public let partnerOnline: Bool?
    public let partnerName: String?
    public let visitorPet: PetId?
    public let hostPet: PetId?
    public let pendingNotes: [PaperNote]?

    public init(
        text: String? = nil,
        tag: String? = nil,
        noteId: String? = nil,
        reaction: String? = nil,
        partnerOnline: Bool? = nil,
        partnerName: String? = nil,
        visitorPet: PetId? = nil,
        hostPet: PetId? = nil,
        pendingNotes: [PaperNote]? = nil
    ) {
        self.text = text
        self.tag = tag
        self.noteId = noteId
        self.reaction = reaction
        self.partnerOnline = partnerOnline
        self.partnerName = partnerName
        self.visitorPet = visitorPet
        self.hostPet = hostPet
        self.pendingNotes = pendingNotes
    }
}
