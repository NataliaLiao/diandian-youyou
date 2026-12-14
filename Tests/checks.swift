import AppKit
import Foundation

@main
struct PetDuoChecks {
    @MainActor
    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let suite = "petduo.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = PairSettings(defaults: defaults)
        precondition(!settings.isPetHidden)
        precondition(settings.serverURL == PairSettings.defaultServerURL)
        precondition(StatusIcon.make()?.isTemplate == true)
        precondition(StatusIcon.make()?.size == NSSize(width: 24, height: 20))
        print("PASS default service and template menu icon")
        precondition(settings.roomCode.count == 32)
        precondition(settings.roomCode == PairSettings(defaults: defaults).roomCode)
        print("PASS generated room is persisted")
        settings.roomCode = "AABBCCDDEEFF00112233445566778899"
        settings.serverURL = "wss://example.invalid"
        settings.myPet = .westie
        settings.localDemoMode = false
        settings.isPetHidden = true
        let restored = PairSettings(defaults: defaults)
        precondition(restored.isPetHidden && restored.roomCode == "AABBCCDDEEFF00112233445566778899")
        precondition(restored.myPet == .westie && !restored.localDemoMode)
        precondition(restored.serverURL == "wss://example.invalid")
        precondition(PetId.siamese.defaultPetName == "悠悠" && PetId.westie.defaultPetName == "点点")
        print("PASS hidden preference preserves pairing and pet identities")
        let coordinator = PetCoordinator(settings: settings)
        let manager = WindowManager(coordinator: coordinator, settings: settings)
        defer {
            NSApp.windows.forEach { $0.orderOut(nil) }
            coordinator.stop()
        }
        let pet = NSApp.windows.first { $0.frame.size == NSSize(width: 340, height: 195) }!
        let door = NSApp.windows.first { $0.frame.size == NSSize(width: 68, height: 78) }!
        let banner = NSApp.windows.first { $0.frame.size == NSSize(width: 580, height: 150) }!
        coordinator.connectionStatus = .connected(partnerOnline: true)
        manager.showInitialWindows()
        precondition(!pet.isVisible && !door.isVisible)
        print("PASS launches hidden when saved hidden")
        manager.togglePetVisibility()
        precondition(pet.isVisible)
        coordinator.visitLocation = .visitingPartner
        coordinator.onTopBannerChanged?()
        coordinator.doorPhase = .doorOpeningForArrival
        coordinator.onShowDoorBesidePet?(.right)
        precondition(door.isVisible && banner.isVisible)
        manager.togglePetVisibility()
        precondition(!pet.isVisible && !door.isVisible && banner.isVisible)
        coordinator.onShowDoorBesidePet?(.right)
        precondition(!door.isVisible)
        if case .connected(partnerOnline: true) = coordinator.connectionStatus {} else {
            fatalError("Hiding changed connection state")
        }
        print("PASS hiding keeps connection/banner and suppresses incoming door")
        manager.togglePetVisibility()
        precondition(pet.isVisible && door.isVisible)
        coordinator.doorPhase = .hidden
        coordinator.onHideDoor?()
        manager.togglePetVisibility()
        manager.togglePetVisibility()
        precondition(pet.isVisible && !door.isVisible)
        print("PASS restore reflects current door state")
        print("6 native checks passed")
    }
}
