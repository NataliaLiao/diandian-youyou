import AppKit
import SwiftUI

public struct SpritePlayerView: View {
    public let pet: PetId
    public let clipKey: PetClipKey
    public let baseSize: CGFloat
    public let facingLeft: Bool

    @State private var frameIndex: Int = 0

    public init(pet: PetId, clipKey: PetClipKey, baseSize: CGFloat, facingLeft: Bool) {
        self.pet = pet
        self.clipKey = clipKey
        self.baseSize = baseSize
        self.facingLeft = facingLeft
    }

    public var body: some View {
        let loaded = SpriteBank.shared.clip(for: pet, key: clipKey)
        let image: NSImage? = {
            guard let loaded, !loaded.frames.isEmpty else { return nil }
            let safeIdx = min(frameIndex, loaded.frames.count - 1)
            return loaded.frames[safeIdx]
        }()

        let visualScale = loaded?.scale ?? 1.0
        let anchor = UnitPoint(x: loaded?.anchorX ?? 0.5, y: loaded?.anchorY ?? 0.9)

        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: baseSize, height: baseSize)
                    .scaleEffect(x: (facingLeft ? -1 : 1) * visualScale, y: visualScale, anchor: anchor)
            } else {
                Text(pet.emoji)
                    .font(.system(size: baseSize * 0.55))
            }
        }
        .frame(width: baseSize, height: baseSize)
        .task(id: "\(pet.rawValue)-\(clipKey.rawValue)") {
            frameIndex = 0
            guard let loaded = SpriteBank.shared.clip(for: pet, key: clipKey),
                  loaded.frames.count > 1 else {
                return
            }
            var idx = 0
            while !Task.isCancelled {
                let durMs = idx < loaded.durationsMs.count ? loaded.durationsMs[idx] : 180
                try? await Task.sleep(nanoseconds: UInt64(max(durMs, 40)) * 1_000_000)
                if Task.isCancelled { break }
                if idx + 1 < loaded.frames.count {
                    idx += 1
                    frameIndex = idx
                } else if loaded.loop {
                    idx = 0
                    frameIndex = 0
                } else {
                    break
                }
            }
        }
    }
}

public struct PetStageView: View {
    @ObservedObject public var coordinator: PetCoordinator
    @ObservedObject public var settings: PairSettings
    public let onDragDelta: (CGSize, Bool) -> Void

    @State private var dragStartMouse: NSPoint? = nil
    @State private var propPhase: CGFloat = 0

    public init(
        coordinator: PetCoordinator,
        settings: PairSettings,
        onDragDelta: @escaping (CGSize, Bool) -> Void
    ) {
        self.coordinator = coordinator
        self.settings = settings
        self.onDragDelta = onDragDelta
    }

    private var petBaseSize: CGFloat {
        CGFloat(92.0 * settings.petScale)
    }

    private var showActionBar: Bool {
        coordinator.isHoveringPet && !coordinator.isDraggingPet && !coordinator.isCrossingBusy && coordinator.myVisible
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear

            VStack(spacing: 4) {
                // Speech bubbles row
                HStack(spacing: 12) {
                    if coordinator.myVisible, let bubble = coordinator.myBubble {
                        SpeechBubbleView(text: bubble)
                            .transition(.opacity.combined(with: .scale(scale: 0.92)))
                    }
                    if coordinator.guestVisible, let bubble = coordinator.guestBubble {
                        SpeechBubbleView(text: bubble)
                            .transition(.opacity.combined(with: .scale(scale: 0.92)))
                    }
                }
                .frame(minHeight: 24)
                .animation(.easeOut(duration: 0.18), value: coordinator.myBubble)
                .animation(.easeOut(duration: 0.18), value: coordinator.guestBubble)

                // Pet(s) stage
                ZStack(alignment: .bottom) {
                    // Floating tossed treat / ball prop
                    if let prop = coordinator.activeProp {
                        Text(prop.emoji)
                            .font(.system(size: 22))
                            .offset(
                                x: prop.kind == .ball ? (propPhase * 28 - 14) : 0,
                                y: -22 - sin(propPhase * .pi) * 34
                            )
                            .opacity(propPhase > 0.95 ? 0 : 1)
                            .onAppear {
                                propPhase = 0
                                withAnimation(.easeInOut(duration: 0.85)) {
                                    propPhase = 1.0
                                }
                            }
                            .id(prop.id)
                    }

                    HStack(alignment: .bottom, spacing: -14) {
                        if coordinator.myVisible {
                            ZStack(alignment: .bottom) {
                                Ellipse()
                                    .fill(Color.black.opacity(0.14))
                                    .frame(width: petBaseSize * 0.56, height: 8)
                                    .offset(y: -4)

                                SpritePlayerView(
                                    pet: settings.myPet,
                                    clipKey: coordinator.myClip,
                                    baseSize: petBaseSize,
                                    facingLeft: coordinator.myFacingLeft
                                )
                            }
                            .scaleEffect(coordinator.myScaleOverride)
                            .opacity(coordinator.myOpacityOverride)
                            .animation(.easeInOut(duration: 0.22), value: coordinator.myScaleOverride)
                            .animation(.easeInOut(duration: 0.22), value: coordinator.myOpacityOverride)
                        }

                        if coordinator.guestVisible {
                            ZStack(alignment: .bottom) {
                                Ellipse()
                                    .fill(Color.black.opacity(0.14))
                                    .frame(width: petBaseSize * 0.56, height: 8)
                                    .offset(y: -4)

                                SpritePlayerView(
                                    pet: settings.partnerPet,
                                    clipKey: coordinator.guestClip,
                                    baseSize: petBaseSize,
                                    facingLeft: coordinator.guestFacingLeft
                                )
                            }
                            .offset(x: coordinator.guestTransitOffsetX)
                            .scaleEffect(coordinator.guestScaleOverride)
                            .opacity(coordinator.guestOpacityOverride)
                            .animation(.easeInOut(duration: 0.45), value: coordinator.guestTransitOffsetX)
                            .animation(.easeInOut(duration: 0.22), value: coordinator.guestScaleOverride)
                            .animation(.easeInOut(duration: 0.22), value: coordinator.guestOpacityOverride)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        coordinator.patPet()
                    }
                    .gesture(
                        DragGesture(minimumDistance: 6)
                            .onChanged { _ in
                                let current = NSEvent.mouseLocation
                                if let start = dragStartMouse {
                                    onDragDelta(
                                        CGSize(width: current.x - start.x, height: current.y - start.y),
                                        false
                                    )
                                } else {
                                    dragStartMouse = current
                                    coordinator.beginDrag()
                                }
                            }
                            .onEnded { _ in
                                if dragStartMouse != nil {
                                    dragStartMouse = nil
                                    coordinator.endDrag()
                                    onDragDelta(.zero, true)
                                }
                            }
                    )
                }

                // Hover frosted action bar (appears quietly only on hover)
                Group {
                    if showActionBar {
                        HoverActionPill(coordinator: coordinator)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    } else {
                        Color.clear.frame(height: 30)
                    }
                }
                .animation(.easeOut(duration: 0.16), value: showActionBar)
            }
            .padding(.bottom, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onHover { hovering in
            coordinator.isHoveringPet = hovering
        }
    }
}

private struct SpeechBubbleView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundColor(.primary)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                ZStack {
                    VisualEffectView(material: .popover, blendingMode: .behindWindow, cornerRadius: 12)
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.white.opacity(0.45), lineWidth: 0.8)
                }
            )
            .shadow(color: Color.black.opacity(0.10), radius: 5, y: 2)
    }
}

private struct HoverActionPill: View {
    @ObservedObject var coordinator: PetCoordinator

    var body: some View {
        HStack(spacing: 4) {
            if coordinator.visitLocation == .hostingPartner {
                ActionChip(icon: "💕", label: "贴贴") { coordinator.nuzzleDuo() }
                ActionChip(icon: "🐟", label: "投喂") { coordinator.feedTreat() }
                ActionChip(icon: "🧶", label: "抛球") { coordinator.tossBall() }
                ActionChip(icon: "🚪", label: "送回家") { coordinator.sendGuestHome() }
            } else {
                ActionChip(icon: "👆", label: "戳一戳") { coordinator.pokePartner() }
                ActionChip(icon: "💌", label: "传纸条") { coordinator.onOpenNoteComposer?() }
                ActionChip(icon: "🚪", label: "去串门") { coordinator.toggleVisitAction() }
                ActionChip(icon: coordinator.settings.myPet.treatEmoji, label: "投喂") { coordinator.feedTreat() }
                ActionChip(icon: "🧶", label: "抛球") { coordinator.tossBall() }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            ZStack {
                VisualEffectView(material: .hudWindow, blendingMode: .behindWindow, cornerRadius: 15)
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(Color.white.opacity(0.32), lineWidth: 0.8)
            }
        )
        .shadow(color: Color.black.opacity(0.14), radius: 8, y: 3)
    }
}

private struct ActionChip: View {
    let icon: String
    let label: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(icon)
                    .font(.system(size: 11))
                Text(label)
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundColor(.primary)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(isHovered ? Color.primary.opacity(0.12) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
