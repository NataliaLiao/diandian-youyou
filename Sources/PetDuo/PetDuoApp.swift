import AppKit
import Combine
import Foundation

@main
@MainActor
public final class PetDuoApp {
    private static var delegate: AppDelegate?

    public static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let appDelegate = AppDelegate()
        self.delegate = appDelegate
        app.delegate = appDelegate
        app.run()
    }
}

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var settings: PairSettings!
    private var coordinator: PetCoordinator!
    private var windowManager: WindowManager!
    private var statusItem: NSStatusItem!
    private var statusLabelItem: NSMenuItem?
    private var visitMenuItem: NSMenuItem?
    private var visibilityMenuItem: NSMenuItem?
    private var cancellables = Set<AnyCancellable>()

    public func applicationDidFinishLaunching(_ notification: Notification) {
        _ = SpriteBank.shared
        settings = PairSettings()
        coordinator = PetCoordinator(settings: settings)
        windowManager = WindowManager(coordinator: coordinator, settings: settings)

        setupMenuBar()
        observeStateForMenu()

        windowManager.showInitialWindows()
        coordinator.start()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        coordinator?.stop()
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.title = "🐾"
            button.toolTip = "点点与悠悠 · 1v1 桌面双宠"
        }

        let menu = NSMenu()

        let statusItemRow = NSMenuItem(title: coordinator.connectionStatus.menuLabel, action: nil, keyEquivalent: "")
        statusItemRow.isEnabled = false
        menu.addItem(statusItemRow)
        self.statusLabelItem = statusItemRow

        menu.addItem(.separator())

        let visibilityItem = NSMenuItem(
            title: settings.isPetHidden ? "显示桌宠" : "收起桌宠",
            action: #selector(handleTogglePetVisibility),
            keyEquivalent: ""
        )
        visibilityItem.target = self
        menu.addItem(visibilityItem)
        visibilityMenuItem = visibilityItem

        let pokeItem = NSMenuItem(title: "👆 戳一戳对方", action: #selector(handlePoke), keyEquivalent: "")
        pokeItem.target = self
        menu.addItem(pokeItem)

        let noteItem = NSMenuItem(title: "💌 传一张小纸条", action: #selector(handleOpenNote), keyEquivalent: "n")
        noteItem.target = self
        menu.addItem(noteItem)

        let visitItem = NSMenuItem(title: "🚪 去对方家串门", action: #selector(handleToggleVisit), keyEquivalent: "")
        visitItem.target = self
        menu.addItem(visitItem)
        self.visitMenuItem = visitItem

        let feedItem = NSMenuItem(title: "🐟 投喂小零食", action: #selector(handleFeed), keyEquivalent: "")
        feedItem.target = self
        menu.addItem(feedItem)

        let ballItem = NSMenuItem(title: "🧶 抛个毛线球", action: #selector(handleBall), keyEquivalent: "")
        ballItem.target = self
        menu.addItem(ballItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "⚙️ 配对与设置…", action: #selector(handleOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let resetPosItem = NSMenuItem(title: "重置桌宠到右下角", action: #selector(handleResetPosition), keyEquivalent: "")
        resetPosItem.target = self
        menu.addItem(resetPosItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 点点与悠悠", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func observeStateForMenu() {
        settings.$isPetHidden
            .sink { [weak self] hidden in
                self?.visibilityMenuItem?.title = hidden ? "显示桌宠" : "收起桌宠"
            }
            .store(in: &cancellables)

        coordinator.$connectionStatus
            .receive(on: RunLoop.main)
            .sink { [weak self] status in
                self?.statusLabelItem?.title = status.menuLabel
                if let button = self?.statusItem.button {
                    switch status {
                    case .connected(let online):
                        button.title = online ? "🐾•" : "🐾"
                    case .localDemo:
                        button.title = "🐾"
                    case .connecting:
                        button.title = "🐾…"
                    case .disconnected, .revoked, .blocked:
                        button.title = "🐾"
                    }
                }
            }
            .store(in: &cancellables)

        coordinator.$visitLocation
            .receive(on: RunLoop.main)
            .sink { [weak self] location in
                switch location {
                case .home:
                    self?.visitMenuItem?.title = "🚪 去对方家串门"
                case .visitingPartner:
                    self?.visitMenuItem?.title = "🚪 叫回家"
                case .hostingPartner:
                    self?.visitMenuItem?.title = "🚪 送对方回家"
                }
            }
            .store(in: &cancellables)
    }

    @objc private func handlePoke() { coordinator.pokePartner() }
    @objc private func handleTogglePetVisibility() { windowManager.togglePetVisibility() }
    @objc private func handleOpenNote() { windowManager.showNoteComposer() }
    @objc private func handleToggleVisit() { coordinator.toggleVisitAction() }
    @objc private func handleFeed() { coordinator.feedTreat() }
    @objc private func handleBall() { coordinator.tossBall() }
    @objc private func handleOpenSettings() { windowManager.showSettings() }
    @objc private func handleResetPosition() { windowManager.resetPetPosition() }
    @objc private func handleQuit() { NSApplication.shared.terminate(nil) }
}
