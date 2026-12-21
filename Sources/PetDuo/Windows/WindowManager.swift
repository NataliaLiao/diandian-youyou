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
    private var photoPanel: FloatingPanel?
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

    // Use full display frames here so the menu bar also selects its own screen.
    static func displayIndex(at point: NSPoint, in frames: [NSRect]) -> Int? {
        frames.firstIndex { NSMouseInRect(point, $0, false) }
    }

    private func screenAtPointer() -> NSScreen? {
        let screens = NSScreen.screens
        guard let i = Self.displayIndex(at: NSEvent.mouseLocation, in: screens.map(\.frame)) else {
            return currentScreen()
        }
        return screens[i]
    }

    public func showNoteComposer() {
        let pointerScreen = screenAtPointer()
        if noteComposerPanel == nil {
            let panel = FloatingPanel(
                contentRect: NSRect(x: 0, y: 0, width: 404, height: 256),
                allowsKeyFocus: true
            )
            panel.level = .floating
            panel.isReleasedWhenClosed = false
            let attachment = AttachmentDraft(coordinator.photos)
            panel.pastePicture = { [weak attachment] in attachment?.paste() ?? false }
            let view = NoteComposerView(
                coordinator: coordinator,
                settings: settings,
                attachment: attachment,
                photos: coordinator.photos,
                onClose: { [weak self] in
                    self?.noteComposerPanel?.orderOut(nil)
                }
            )
            let host = NSHostingView(rootView: view)
            panel.contentView = host
            noteComposerPanel = panel
        }
        guard let panel = noteComposerPanel else { return }
        if let screen = pointerScreen {
            let vf = screen.visibleFrame
            let x = vf.midX - panel.frame.width / 2
            let y = vf.midY - panel.frame.height / 2 + 40
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func showPhoto(_ picture: NoteImage) {
        guard let screen = screenAtPointer() else { return }
        let vf = screen.visibleFrame
        let scale = min(1.0, vf.width*0.80/CGFloat(picture.width), (vf.height*0.85-72)/CGFloat(picture.height))
        let w = min(vf.width-32,max(330,CGFloat(picture.width)*scale+24))
        let h = min(vf.height-32,max(172,CGFloat(picture.height)*scale+72))
        let rect = NSRect(x:vf.midX-w/2,y:vf.midY-h/2,width:w,height:h)
        photoPanel?.orderOut(nil)
        let panel = FloatingPanel(contentRect:rect,allowsKeyFocus:true)
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.contentView = NSHostingView(rootView:PhotoViewer(image:picture) { [weak self,weak panel] in
            panel?.orderOut(nil)
            self?.photoPanel=nil
        }.frame(width:w,height:h))
        photoPanel=panel
        NSApplication.shared.activate(ignoringOtherApps:true)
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
        let banner = TopBannerView(coordinator: coordinator, settings: settings) { [weak self] height in
            self?.fitBanner(to: height)
        }
        let host = NSHostingView(rootView: banner)
        // The banner reports its own wrapped height. Keep the top edge fixed when it changes.
        host.sizingOptions = []
        topBannerPanel.contentView = host
    }

    private func wireCoordinatorCallbacks() {
        coordinator.onOpenPhoto = { [weak self] in self?.showPhoto($0) }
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
        // On startup the active screen can differ from the pet's saved display.
        let center = NSPoint(x:point.x + petPanelSize.width / 2, y:point.y + petPanelSize.height / 2)
        let savedScreen = petPanel == nil ? NSScreen.screens.first { $0.frame.contains(center) } : nil
        guard let screen = savedScreen ?? currentScreen() else { return point }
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

    private func fitBanner(to measuredHeight: CGFloat) {
        guard coordinator.hasActiveTopBanner, let panel = topBannerPanel,
              measuredHeight.isFinite, measuredHeight > 0 else { return }
        let frame = panel.frame
        let height = ceil(measuredHeight)
        guard frame.height != height else { return }
        panel.setFrame(NSRect(x: frame.minX, y: frame.maxY - height,
                              width: frame.width, height: height), display: true)
    }

    private func updateTopBannerVisibility() {
        guard coordinator.hasActiveTopBanner else {
            topBannerPanel.orderOut(nil)
            return
        }
        let anchor = topBannerPanel.isVisible ? topBannerPanel.screen : nil
        if let screen = anchor ?? NSScreen.main ?? currentScreen() {
            let vf = screen.visibleFrame
            let width = min(topBannerSize.width, vf.width)
            let height = topBannerPanel.frame.height
            topBannerPanel.setFrame(NSRect(x: vf.midX - width / 2, y: vf.maxY - height - 8,
                                           width: width, height: height), display: true)
        }
        topBannerPanel.orderFront(nil)
    }
}
