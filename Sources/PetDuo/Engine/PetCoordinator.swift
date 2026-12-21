import AppKit
import Combine
import Foundation

@MainActor
public final class PetCoordinator: ObservableObject {
    public let settings: PairSettings
    public let syncClient: SyncClient
    let photos: PhotoTransfer
    var onOpenPhoto: ((NoteImage) -> Void)?
    @Published private var waitingNotes: [PaperNote] = []
    @Published private(set) var readingNoteID: String?
    var pendingNoteCount: Int { waitingNotes.count }

    // Connection & sync status
    @Published public var connectionStatus: ConnectionStatus = .localDemo

    // Own pet state (always starts calm cozy idle)
    @Published public var myClip: PetClipKey = .idle
    @Published public var myMood: PetMood = .cozy
    @Published public var myBubble: String? = nil
    @Published public var myFacingLeft: Bool = false
    @Published public var myVisible: Bool = true
    @Published public var myScaleOverride: CGFloat = 1.0
    @Published public var myOpacityOverride: Double = 1.0

    // Visiting partner pet state (when hostingPartner)
    @Published public var guestClip: PetClipKey = .idle
    @Published public var guestMood: PetMood = .cozy
    @Published public var guestBubble: String? = nil
    @Published public var guestFacingLeft: Bool = true
    @Published public var guestVisible: Bool = false
    @Published public var guestTransitOffsetX: CGFloat = 0
    @Published public var guestScaleOverride: CGFloat = 1.0
    @Published public var guestOpacityOverride: Double = 1.0

    // Visit & on-demand nearby wooden door state
    @Published public var visitLocation: VisitLocation = .home
    @Published public var doorPhase: DoorPhase = .hidden
    @Published public var doorSide: DoorSide = .right
    @Published public var doorOpenProgress: CGFloat = 0.0
    @Published public var isCrossingBusy: Bool = false

    // Unified top-center frosted banner state
    @Published public var incomingNote: PaperNote? = nil
    @Published public var replyNotice: ReplyNotice? = nil

    // Floating prop (treat or tossed ball)
    @Published public var activeProp: FloatingProp? = nil

    // Dragging & hover UI
    @Published public var isDraggingPet: Bool = false
    @Published public var isHoveringPet: Bool = false

    // Window callbacks wired by WindowManager
    public var onShowDoorBesidePet: ((DoorSide) -> Void)?
    public var onHideDoor: (() -> Void)?
    public var onAnimatePetOffset: ((CGFloat, TimeInterval) -> Void)?
    public var onTopBannerChanged: (() -> Void)?
    public var onOpenNoteComposer: (() -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onShowPropAnimation: ((FloatingProp) -> Void)?

    // Per-pet cancellable action timers -> strictly return to idle/cozy
    private var myActionTask: Task<Void, Never>?
    private var guestActionTask: Task<Void, Never>?
    private var replyNoticeTask: Task<Void, Never>?
    private var visitSequenceTask: Task<Void, Never>?
    private var propTask: Task<Void, Never>?

    public init(settings: PairSettings) {
        self.settings = settings
        self.syncClient = SyncClient(settings: settings)
        self.photos = PhotoTransfer(settings: settings)
        wireSyncClient()
    }

    public func start() {
        syncClient.start()
    }

    public func stop() {
        myActionTask?.cancel()
        guestActionTask?.cancel()
        replyNoticeTask?.cancel()
        visitSequenceTask?.cancel()
        propTask?.cancel()
        syncClient.shutdown()
    }

    public func applySettingsAndReconnect() {
        syncClient.reconnectImmediately()
    }

    public var hasActiveTopBanner: Bool {
        incomingNote != nil || replyNotice != nil || visitLocation == .visitingPartner
    }

    // MARK: - Sync Wiring

    private func wireSyncClient() {
        photos.relayDelay = { [weak self] in self?.syncClient.photoDelay() ?? 0 }
        photos.emit = { [weak self] in self?.syncClient.sendLivePhotoFrame($0) ?? false }
        photos.present = { [weak self] note in
            guard let self else { return }
            self.presentIncomingNote(note)
            self.playMyAction(.happy, mood:.happy, bubble:"收到图片啦 📷", durationMs:2200)
        }
        syncClient.onStatusChange = { [weak self] status in
            self?.photos.update(status)
            self?.connectionStatus = status
        }

        syncClient.onReceive = { [weak self] env in
            self?.handleIncomingSync(env)
        }
    }

    private func handleIncomingSync(_ env: SyncEnvelope) {
        if photos.receive(env) { return }
        switch env.type {
        case "room_state":
            // Deliver every offline note in order. presentIncomingNote deduplicates
            // against a note that already arrived over the live socket.
            if let notes = env.payload?.pendingNotes {
                for note in notes { presentIncomingNote(note) }
            }
            if let visitor = env.payload?.visitorPet {
                if visitor == settings.myPet {
                    visitLocation = .visitingPartner
                    myVisible = false
                    guestVisible = false
                    notifyTopBanner()
                } else if visitor == settings.partnerPet {
                    visitLocation = .hostingPartner
                    myVisible = true
                    guestVisible = true
                    guestTransitOffsetX = 0
                    guestOpacityOverride = 1.0
                    guestScaleOverride = 1.0
                    notifyTopBanner()
                }
            } else {
                visitLocation = .home
                myVisible = true
                guestVisible = false
                notifyTopBanner()
            }

        case "poke":
            let who = env.senderName ?? settings.partnerName
            if visitLocation == .home || visitLocation == .hostingPartner {
                playMyAction(.poked, mood: .playful, bubble: "\(who)戳了戳你~", durationMs: 2400)
            }

        case "feed":
            let who = env.senderName ?? settings.partnerName
            let prop = FloatingProp(id: UUID().uuidString, emoji: settings.myPet.treatEmoji, kind: .treat)
            triggerProp(prop)
            playMyAction(.eat, mood: .happy, bubble: "\(who)喂了\(settings.myPet.treatName)!", durationMs: 2800)
            if visitLocation == .hostingPartner {
                playGuestAction(.eat, mood: .happy, bubble: "一起吃~", durationMs: 2800)
            }

        case "ball":
            let prop = FloatingProp(id: UUID().uuidString, emoji: "🧶", kind: .ball)
            triggerProp(prop)
            playMyAction(.play, mood: .playful, bubble: "接球！", durationMs: 2800)
            if visitLocation == .hostingPartner {
                playGuestAction(.play, mood: .playful, bubble: "我也追！", durationMs: 2800)
            }

        case "nuzzle":
            playMyAction(.happy, mood: .happy, bubble: "贴贴 ♡", durationMs: 2600)
            if visitLocation == .hostingPartner {
                playGuestAction(.happy, mood: .happy, bubble: "蹭蹭~", durationMs: 2600)
            }

        case "note_send":
            let note = PaperNote(
                id: env.payload?.noteId ?? UUID().uuidString,
                fromPet: env.pet ?? settings.partnerPet,
                fromName: env.senderName ?? settings.partnerName,
                text: env.payload?.text ?? "想你啦",
                tag: env.payload?.tag ?? "💕"
            )
            presentIncomingNote(note)
            if visitLocation != .visitingPartner {
                playMyAction(.happy, mood: .happy, bubble: "收到纸条啦 💌", durationMs: 2200)
            }

        case "note_react":
            let who = env.senderName ?? settings.partnerName
            let reaction = env.payload?.reaction ?? "收到啦 ✨"
            showReplyNotice(from: who, text: reaction)
            if visitLocation != .visitingPartner {
                playMyAction(.happy, mood: .happy, bubble: "嘿嘿 ♡", durationMs: 2000)
            }

        case "visit_start":
            // Partner's pet is coming over to my Mac!
            runPartnerArriveSequence(partnerName: env.senderName ?? settings.partnerName)

        case "visit_return":
            // Either partner called their pet home, or partner sent my pet back home
            if visitLocation == .hostingPartner {
                runGuestDepartSequence()
            } else if visitLocation == .visitingPartner {
                runMyReturnHomeSequence()
            }

        default:
            break
        }
    }

    // MARK: - Per-Pet Action Timers (Guaranteed Clean Return to Idle)

    public func playMyAction(_ clip: PetClipKey, mood: PetMood, bubble: String?, durationMs: Int) {
        myActionTask?.cancel()
        myClip = clip
        myMood = mood
        myBubble = bubble

        myActionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(durationMs) * 1_000_000)
            guard let self, !Task.isCancelled else { return }
            if !self.isDraggingPet && !self.isCrossingBusy {
                self.myClip = .idle
                self.myMood = .cozy
                self.myBubble = nil
            }
        }
    }

    public func playGuestAction(_ clip: PetClipKey, mood: PetMood, bubble: String?, durationMs: Int) {
        guestActionTask?.cancel()
        guestClip = clip
        guestMood = mood
        guestBubble = bubble

        guestActionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(durationMs) * 1_000_000)
            guard let self, !Task.isCancelled else { return }
            if !self.isCrossingBusy {
                self.guestClip = .idle
                self.guestMood = .cozy
                self.guestBubble = nil
            }
        }
    }

    // MARK: - User Interactions

    /// Click pet to pat
    public func patPet() {
        guard !isCrossingBusy, myVisible else { return }
        if visitLocation == .hostingPartner {
            playMyAction(.happy, mood: .happy, bubble: "呼噜呼噜~", durationMs: 2000)
            playGuestAction(.happy, mood: .happy, bubble: "也摸摸我~", durationMs: 2000)
        } else {
            let lines = ["呼噜呼噜~", "好舒服 ♡", "再摸一下嘛"]
            playMyAction(.happy, mood: .happy, bubble: lines.randomElement(), durationMs: 2000)
        }
    }

    public func beginDrag() {
        guard !isCrossingBusy else { return }
        myActionTask?.cancel()
        isDraggingPet = true
        myClip = .drag
        myMood = .playful
        myBubble = "诶？拎起来啦！"
    }

    public func endDrag() {
        guard isDraggingPet else { return }
        isDraggingPet = false
        playMyAction(.happy, mood: .happy, bubble: "落地啦~", durationMs: 900)
    }

    /// 戳一戳对方
    public func pokePartner() {
        if settings.localDemoMode {
            playMyAction(.poked, mood: .playful, bubble: "戳了戳\(settings.partnerName)~", durationMs: 2200)
            showReplyNotice(from: settings.partnerName, text: "感受到了你的戳一戳 👆")
            return
        }
        playMyAction(.happy, mood: .playful, bubble: "戳了一下\(settings.partnerName)~", durationMs: 1800)
        syncClient.send(SyncEnvelope(
            type: "poke",
            pet: settings.myPet,
            senderName: settings.myName
        ))
    }

    /// 贴贴（双宠同屏时）
    public func nuzzleDuo() {
        guard visitLocation == .hostingPartner else { return }
        playMyAction(.happy, mood: .happy, bubble: "贴贴 ♡", durationMs: 2600)
        playGuestAction(.happy, mood: .happy, bubble: "蹭蹭~", durationMs: 2600)
        syncClient.send(SyncEnvelope(
            type: "nuzzle",
            pet: settings.myPet,
            senderName: settings.myName
        ))
    }

    /// 投喂小零食
    public func feedTreat() {
        let emoji = visitLocation == .hostingPartner ? "🐟🦴" : settings.myPet.treatEmoji
        let prop = FloatingProp(id: UUID().uuidString, emoji: emoji, kind: .treat)
        triggerProp(prop)

        if visitLocation == .hostingPartner {
            playMyAction(.eat, mood: .happy, bubble: "开饭啦！", durationMs: 2800)
            playGuestAction(.eat, mood: .happy, bubble: "真香~", durationMs: 2800)
        } else {
            playMyAction(.eat, mood: .happy, bubble: "嚼嚼嚼 \(settings.myPet.treatName)~", durationMs: 2800)
        }

        syncClient.send(SyncEnvelope(
            type: "feed",
            pet: settings.myPet,
            senderName: settings.myName
        ))
    }

    /// 抛球互动
    public func tossBall() {
        let prop = FloatingProp(id: UUID().uuidString, emoji: "🧶", kind: .ball)
        triggerProp(prop)

        playMyAction(.play, mood: .playful, bubble: "接住毛线球！", durationMs: 2800)
        if visitLocation == .hostingPartner {
            playGuestAction(.play, mood: .playful, bubble: "我来抢球！", durationMs: 2800)
        }

        syncClient.send(SyncEnvelope(
            type: "ball",
            pet: settings.myPet,
            senderName: settings.myName
        ))
    }

    /// 传纸条
    public func sendPaperNote(text: String, tag: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let noteId = UUID().uuidString

        if visitLocation != .visitingPartner {
            playMyAction(.happy, mood: .happy, bubble: "小纸条送出啦 💌", durationMs: 2000)
        }

        if settings.localDemoMode {
            // In solo preview mode, preview how the partner sees the frosted top banner after 0.6s
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard let self else { return }
                let previewNote = PaperNote(
                    id: noteId,
                    fromPet: self.settings.partnerPet,
                    fromName: self.settings.partnerName,
                    text: trimmed,
                    tag: tag
                )
                self.presentIncomingNote(previewNote)
            }
            return
        }

        syncClient.send(SyncEnvelope(
            type: "note_send",
            pet: settings.myPet,
            senderName: settings.myName,
            payload: SyncPayload(text: trimmed, tag: tag, noteId: noteId)
        ))
    }

    /// 收到纸条后的三种轻量反应：抱抱回去 🫂 / 收到啦 ✨ / 回一张
    public func reactToIncomingNote(hugBack: Bool) {
        guard let note = incomingNote else { return }
        dismissIncomingNote()

        let reactionText = hugBack ? "抱抱回去 🫂" : "收到啦 ✨"
        syncClient.send(SyncEnvelope(
            type: "note_react",
            pet: settings.myPet,
            senderName: settings.myName,
            payload: SyncPayload(noteId: note.id, reaction: reactionText)
        ))

        if hugBack {
            if visitLocation == .home {
                startVisitToPartner(customBubble: "跑去抱抱你 🫂")
            } else if visitLocation == .hostingPartner {
                nuzzleDuo()
            } else {
                showReplyNotice(from: settings.myName, text: "已送出抱抱 🫂")
            }
        } else {
            if visitLocation != .visitingPartner {
                playMyAction(.happy, mood: .happy, bubble: "收到啦 ✨", durationMs: 1800)
            }
        }
    }

    public func replyToIncomingNote() {
        dismissIncomingNote()
        onOpenNoteComposer?()
    }

    func toggleNoteReading(_ id: String) {
        guard incomingNote?.id == id else { return }
        readingNoteID = readingNoteID == id ? nil : id
    }

    public func dismissIncomingNote() {
        readingNoteID = nil
        incomingNote = waitingNotes.isEmpty ? nil : waitingNotes.removeFirst()
        notifyTopBanner()
    }

    // MARK: - On-Demand Nearby Wooden Door Visit / Return Sequences

    public func toggleVisitAction() {
        guard !isCrossingBusy else { return }
        switch visitLocation {
        case .home:
            startVisitToPartner(customBubble: "去\(settings.partnerName)家串门~")
        case .visitingPartner:
            callMyPetHome()
        case .hostingPartner:
            sendGuestHome()
        }
    }

    /// 本地单机演示：模拟对方宠物穿门来我家串门
    public func simulatePartnerVisitInDemo() {
        guard !isCrossingBusy, visitLocation == .home else { return }
        runPartnerArriveSequence(partnerName: settings.partnerName)
    }

    public func startVisitToPartner(customBubble: String) {
        guard !isCrossingBusy, visitLocation == .home else { return }
        visitSequenceTask?.cancel()
        myActionTask?.cancel()
        isCrossingBusy = true
        doorSide = .right

        visitSequenceTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // 1. Spawn simple arched wooden door right beside pet (no glow, no sparkles)
            self.doorPhase = .walkingToDoor
            self.doorOpenProgress = 0
            self.onShowDoorBesidePet?(.right)
            self.myFacingLeft = false
            self.myClip = .walk
            self.myMood = .happy
            self.myBubble = customBubble

            // Open wooden leaf smoothly
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { return }
            self.doorOpenProgress = 1.0

            // 2. Walk right into the doorway
            self.onAnimatePetOffset?(86, 0.52)
            try? await Task.sleep(nanoseconds: 520_000_000)
            guard !Task.isCancelled else { return }

            // 3. Step inside & fade
            self.doorPhase = .enteringDoor
            self.myScaleOverride = 0.72
            self.myOpacityOverride = 0.0
            try? await Task.sleep(nanoseconds: 240_000_000)
            guard !Task.isCancelled else { return }

            // 4. Close & immediately remove wooden door
            self.doorOpenProgress = 0.0
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }

            self.doorPhase = .hidden
            self.onHideDoor?()
            self.myVisible = false
            self.myClip = .idle
            self.myMood = .cozy
            self.myBubble = nil
            self.myScaleOverride = 1.0
            self.myOpacityOverride = 1.0
            self.onAnimatePetOffset?(-86, 0.0) // restore home anchor silently while hidden
            self.visitLocation = .visitingPartner
            self.isCrossingBusy = false
            self.notifyTopBanner()

            self.syncClient.send(SyncEnvelope(
                type: "visit_start",
                pet: self.settings.myPet,
                senderName: self.settings.myName
            ))
        }
    }

    public func callMyPetHome() {
        guard !isCrossingBusy, visitLocation == .visitingPartner else { return }
        syncClient.send(SyncEnvelope(
            type: "visit_return",
            pet: settings.myPet,
            senderName: settings.myName
        ))
        runMyReturnHomeSequence()
    }

    public func sendGuestHome() {
        guard !isCrossingBusy, visitLocation == .hostingPartner else { return }
        syncClient.send(SyncEnvelope(
            type: "visit_return",
            pet: settings.myPet,
            senderName: settings.myName
        ))
        runGuestDepartSequence()
    }

    private func runMyReturnHomeSequence() {
        visitSequenceTask?.cancel()
        myActionTask?.cancel()
        isCrossingBusy = true
        doorSide = .right

        visitSequenceTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // 1. Spawn simple door beside home spot & open leaf
            self.doorPhase = .returningFromDoor
            self.doorOpenProgress = 0
            self.onShowDoorBesidePet?(.right)
            self.onAnimatePetOffset?(86, 0.0)
            self.myVisible = true
            self.myFacingLeft = true
            self.myClip = .walk
            self.myMood = .happy
            self.myBubble = "回来啦~"
            self.myScaleOverride = 0.72
            self.myOpacityOverride = 0.0

            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { return }
            self.doorOpenProgress = 1.0

            // 2. Step out of doorway
            self.myScaleOverride = 1.0
            self.myOpacityOverride = 1.0
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled else { return }

            // 3. Walk back to home spot
            self.onAnimatePetOffset?(-86, 0.52)
            try? await Task.sleep(nanoseconds: 520_000_000)
            guard !Task.isCancelled else { return }

            // 4. Close & hide door immediately
            self.doorOpenProgress = 0.0
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }

            self.doorPhase = .hidden
            self.onHideDoor?()
            self.visitLocation = .home
            self.myFacingLeft = false
            self.isCrossingBusy = false
            self.notifyTopBanner()
            self.playMyAction(.happy, mood: .happy, bubble: "还是家里暖和~", durationMs: 1400)
        }
    }

    private func runPartnerArriveSequence(partnerName: String) {
        visitSequenceTask?.cancel()
        guestActionTask?.cancel()
        isCrossingBusy = true
        doorSide = .right

        visitSequenceTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // 1. Spawn wooden door right beside my pet
            self.doorPhase = .doorOpeningForArrival
            self.doorOpenProgress = 0
            self.onShowDoorBesidePet?(.right)
            self.guestVisible = true
            self.guestFacingLeft = true
            self.guestClip = .walk
            self.guestMood = .happy
            self.guestBubble = "我来串门啦~"
            self.guestTransitOffsetX = 64
            self.guestScaleOverride = 0.72
            self.guestOpacityOverride = 0.0

            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { return }
            self.doorOpenProgress = 1.0

            // 2. Partner pet emerges out of door
            self.doorPhase = .exitingDoor
            self.guestScaleOverride = 1.0
            self.guestOpacityOverride = 1.0
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }

            // 3. Partner pet trots right next to my pet
            self.doorPhase = .walkingToHost
            self.guestTransitOffsetX = 0
            try? await Task.sleep(nanoseconds: 480_000_000)
            guard !Task.isCancelled else { return }

            // 4. Close & hide door immediately -> Two Cuties!
            self.doorOpenProgress = 0.0
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }

            self.doorPhase = .hidden
            self.onHideDoor?()
            self.visitLocation = .hostingPartner
            self.isCrossingBusy = false
            self.notifyTopBanner()

            self.playMyAction(.happy, mood: .happy, bubble: "\(self.settings.partnerPet.defaultPetName)来啦 ♡", durationMs: 2000)
            self.playGuestAction(.happy, mood: .happy, bubble: "贴贴~", durationMs: 2000)
        }
    }

    private func runGuestDepartSequence() {
        visitSequenceTask?.cancel()
        guestActionTask?.cancel()
        isCrossingBusy = true
        doorSide = .right

        visitSequenceTask = Task { @MainActor [weak self] in
            guard let self else { return }

            self.doorPhase = .guestWalkingToDoor
            self.doorOpenProgress = 0
            self.onShowDoorBesidePet?(.right)
            self.guestFacingLeft = false
            self.guestClip = .walk
            self.guestMood = .happy
            self.guestBubble = "先回家啦，下次再玩~"

            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { return }
            self.doorOpenProgress = 1.0

            // Trot into doorway
            self.guestTransitOffsetX = 64
            try? await Task.sleep(nanoseconds: 480_000_000)
            guard !Task.isCancelled else { return }

            self.doorPhase = .guestLeavingDoor
            self.guestScaleOverride = 0.72
            self.guestOpacityOverride = 0.0
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled else { return }

            self.doorOpenProgress = 0.0
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }

            self.doorPhase = .hidden
            self.onHideDoor?()
            self.guestVisible = false
            self.guestClip = .idle
            self.guestMood = .cozy
            self.guestBubble = nil
            self.guestTransitOffsetX = 0
            self.guestScaleOverride = 1.0
            self.guestOpacityOverride = 1.0
            self.visitLocation = .home
            self.isCrossingBusy = false
            self.notifyTopBanner()

            self.playMyAction(.happy, mood: .cozy, bubble: "拜拜~", durationMs: 1200)
        }
    }

    // MARK: - Helpers

    private func presentIncomingNote(_ note: PaperNote) {
        // The same note can arrive both as a live "note_send" and inside room_state.
        if incomingNote?.id == note.id { return }
        guard !waitingNotes.contains(where: { $0.id == note.id }) else { return }

        if incomingNote != nil {
            // A banner is already on screen (compact or expanded). Queue every later
            // arrival in order instead of replacing the unread note. The queue keeps
            // at most 10 waiting notes; the oldest one is dropped first.
            if waitingNotes.count >= 10 { waitingNotes.removeFirst() }
            waitingNotes.append(note)
            return
        }
        incomingNote = note
        notifyTopBanner()
    }

    private func showReplyNotice(from name: String, text: String) {
        replyNoticeTask?.cancel()
        replyNotice = ReplyNotice(fromName: name, text: text)
        notifyTopBanner()

        replyNoticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_200_000_000)
            guard let self, !Task.isCancelled else { return }
            self.replyNotice = nil
            self.notifyTopBanner()
        }
    }

    private func triggerProp(_ prop: FloatingProp) {
        propTask?.cancel()
        activeProp = prop
        onShowPropAnimation?(prop)
        propTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, !Task.isCancelled else { return }
            self.activeProp = nil
        }
    }

    private func notifyTopBanner() {
        onTopBannerChanged?()
    }
}
