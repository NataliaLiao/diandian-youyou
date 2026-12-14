import AppKit
import Combine
import QuartzCore
import SwiftUI

@MainActor
public final class WindowManager {
    private let coordinator: PetCoordinator
    private let settings: PairSettings

    private var petPanel: FloatingPanel!
    private var doorPanel: FloatingPanel!
    private var topBannerPanel: FloatingPanel!
    private var noteComposerPanel: FloatingPanel?
    private var settingsWindow: NSWindow?

    private var dragInitialOrigin: NSPoint?
    private var visibilitySubscription: AnyCancellable?

    private let petPanelSize = NSSize(width: 340, height: 195)
    private let doorPanelSize = NSSize(width: 68, height: 78)
    private let topBannerSize = NSSize(width: 580, height: 150)

    public init(coordinator: PetCoordinator, settings: PairSettings) {
        self.coordinator = coordinator
        self.settings = settings
        setupPanels()
        wireCoordinatorCallbacks()
        visibilitySubscription = settings.$isPetHidden
            .dropFirst()
            .sink { [weak self] hidden in
                self?.applyPetVisibility(hidden: hidden)
            }
    }

    public func showInitialWindows() {
        applyPetVisibility(hidden: settings.isPetHidden)
        updateTopBannerVisibility()
    }

    public func togglePetVisibility() {
        settings.isPetHidden.toggle()
    }

    private func applyPetVisibility(hidden: Bool) {
        coordinator.isHoveringPet = false
        if hidden {
            petPanel.orderOut(nil)
            doorPanel.orderOut(nil)
        } else {
            petPanel.orderFront(nil)
            if coordinator.doorPhase != .hidden {
                positionDoorBesidePet(side: coordinator.doorSide)
            }
        }
    }

    public func resetPetPosition() {
        let origin = defaultPetOrigin()
        petPanel.setFrameOrigin(origin)
        settings.savePetOrigin(origin)
    }

    public func showNoteComposer() {
        if noteComposerPanel == nil {
            let panel = FloatingPanel(
                contentRect: NSRect(x: 0, y: 0, width: 360, height: 220),
                allowsKeyFocus: true
            )
            panel.level = .floating
            panel.isReleasedWhenClosed = false
            let view = NoteComposerView(
                coordinator: coordinator,
                settings: settings,
                onClose: { [weak self] in
                    self?.noteComposerPanel?.orderOut(nil)
                }
            )
            let host = NSHostingView(rootView: view)
            panel.contentView = host
            noteComposerPanel = panel
        }
        guard let panel = noteComposerPanel else { return }
        if let screen = currentScreen() {
            let vf = screen.visibleFrame
            let x = vf.midX - panel.frame.width / 2
            let y = vf.midY - panel.frame.height / 2 + 40
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    public func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 470, height: 540),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            window.title = "点点与悠悠 · 配对与设置"
            window.isReleasedWhenClosed = false
            window.center()
            window.contentView = NSHostingView(
                rootView: PairingSettingsView(coordinator: coordinator, settings: settings)
            )
            settingsWindow = window
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Setup

    private func setupPanels() {
        let origin = clampedPetOrigin(settings.savedPetOrigin ?? defaultPetOrigin())
        petPanel = FloatingPanel(
            contentRect: NSRect(origin: origin, size: petPanelSize),
            allowsKeyFocus: false
        )
        let stageView = PetStageView(
            coordinator: coordinator,
            settings: settings,
            onDragDelta: { [weak self] delta, ended in
                self?.handlePetDrag(delta: delta, ended: ended)
            }
        )
        petPanel.contentView = NSHostingView(rootView: stageView)

        doorPanel = FloatingPanel(
            contentRect: NSRect(origin: .zero, size: doorPanelSize),
            allowsKeyFocus: false
        )
        doorPanel.ignoresMouseEvents = true
        doorPanel.contentView = NSHostingView(rootView: SimplePetDoorView(coordinator: coordinator))

        topBannerPanel = FloatingPanel(
            contentRect: NSRect(origin: .zero, size: topBannerSize),
            allowsKeyFocus: false
        )
        topBannerPanel.contentView = NSHostingView(
            rootView: TopBannerView(coordinator: coordinator, settings: settings)
        )
    }

    private func wireCoordinatorCallbacks() {
        coordinator.onShowDoorBesidePet = { [weak self] side in
            self?.showDoorBesidePet(side: side)
        }
        coordinator.onHideDoor = { [weak self] in
            self?.doorPanel.orderOut(nil)
        }
        coordinator.onAnimatePetOffset = { [weak self] dx, duration in
            self?.animatePetHorizontalOffset(dx: dx, duration: duration)
        }
        coordinator.onTopBannerChanged = { [weak self] in
            self?.updateTopBannerVisibility()
        }
        coordinator.onOpenNoteComposer = { [weak self] in
            self?.showNoteComposer()
        }
        coordinator.onOpenSettings = { [weak self] in
            self?.showSettings()
        }
    }

    // MARK: - Positioning & Animations

    private func currentScreen() -> NSScreen? {
        petPanel?.screen ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func defaultPetOrigin() -> NSPoint {
        guard let screen = currentScreen() else {
            return NSPoint(x: 900, y: 80)
        }
        let vf = screen.visibleFrame
        return NSPoint(
            x: vf.maxX - petPanelSize.width - 28,
            y: vf.minY + 4
        )
    }

    private func clampedPetOrigin(_ point: NSPoint) -> NSPoint {
        guard let screen = currentScreen() else { return point }
        let vf = screen.visibleFrame
        let minX = vf.minX - 60
        let maxX = vf.maxX - petPanelSize.width + 60
        let minY = vf.minY - 24
        let maxY = vf.maxY - petPanelSize.height + 10
        return NSPoint(
            x: min(max(point.x, minX), maxX),
            y: min(max(point.y, minY), maxY)
        )
    }

    private func handlePetDrag(delta: CGSize, ended: Bool) {
        if ended {
            var finalOrigin = petPanel.frame.origin
            // Gently snap down to Dock top edge if released near bottom
            if let vf = currentScreen()?.visibleFrame,
               abs(finalOrigin.y - vf.minY) < 36 {
                finalOrigin.y = vf.minY + 4
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.16
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    petPanel.animator().setFrameOrigin(finalOrigin)
                }
            }
            settings.savePetOrigin(finalOrigin)
            dragInitialOrigin = nil
            return
        }

        if dragInitialOrigin == nil {
            dragInitialOrigin = petPanel.frame.origin
        }
        guard let start = dragInitialOrigin else { return }
        let target = clampedPetOrigin(NSPoint(x: start.x + delta.width, y: start.y + delta.height))
        petPanel.setFrameOrigin(target)
    }

    private func showDoorBesidePet(side: DoorSide) {
        guard !settings.isPetHidden else { return }
        positionDoorBesidePet(side: side)
    }

    private func positionDoorBesidePet(side: DoorSide) {
        let petFrame = petPanel.frame
        let vf = currentScreen()?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let preferredX: CGFloat = (side == .right)
            ? (petFrame.midX + 66)
            : (petFrame.midX - 66 - doorPanelSize.width)
        let clampedX = min(max(preferredX, vf.minX + 12), vf.maxX - doorPanelSize.width - 12)
        let doorY = petFrame.minY + 38

        doorPanel.setFrameOrigin(NSPoint(x: clampedX, y: doorY))
        doorPanel.order(.below, relativeTo: petPanel.windowNumber)
    }

    private func animatePetHorizontalOffset(dx: CGFloat, duration: TimeInterval) {
        let current = petPanel.frame.origin
        let next = NSPoint(x: current.x + dx, y: current.y)
        if duration <= 0.01 {
            petPanel.setFrameOrigin(next)
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            petPanel.animator().setFrameOrigin(next)
        }
    }

    private func updateTopBannerVisibility() {
        guard coordinator.hasActiveTopBanner else {
            topBannerPanel.orderOut(nil)
            return
        }
        if let screen = NSScreen.main ?? currentScreen() {
            let vf = screen.visibleFrame
            let x = vf.midX - topBannerSize.width / 2
            let y = vf.maxY - topBannerSize.height - 8
            topBannerPanel.setFrameOrigin(NSPoint(x: x, y: y))
        }
        topBannerPanel.orderFront(nil)
    }
}
