import AppKit
import SwiftUI

@main
struct BannerTests {
    @MainActor static func main() throws {
        // Simulate an external display on the left and another above the main display.
        let frames = [
            NSRect(x: 0, y: 0, width: 1440, height: 900),
            NSRect(x: -1920, y: 0, width: 1920, height: 1080),
            NSRect(x: 0, y: 900, width: 1280, height: 800)
        ]
        for (x, y, expected) in [(720, 450, 0), (-15, 1079, 1), (12, 1699, 2), (0, 460, 0)] {
            precondition(WindowManager.displayIndex(at: NSPoint(x: x, y: y), in: frames) == expected)
        }
        precondition(WindowManager.displayIndex(at: NSPoint(x: 1400, y: 1500), in: frames) == nil)
        precondition(WindowManager.displayIndex(at: .zero, in: []) == nil)
        print("PASS pointer display selection, menu bar, negative coordinates, gaps and missing screens")
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let suite = "petduo.tests.reading." + UUID().uuidString
        let config = UserDefaults(suiteName: suite)!
        defer { config.removePersistentDomain(forName: suite) }
        let settings = PairSettings(defaults: config)
        settings.partnerName = "点点"
        settings.localDemoMode = true
        settings.isPetHidden = true
        let coordinator = PetCoordinator(settings: settings)
        let manager = WindowManager(coordinator: coordinator, settings: settings)
        defer { coordinator.stop(); NSApp.windows.forEach { $0.orderOut(nil) } }
        let banner = NSApp.windows.first { $0.frame.width == 580 }!
        banner.alphaValue = 0
        manager.showInitialWindows()
        let content = banner.contentView!
        func settle(_ delay: Double = 0.18) {
            RunLoop.current.run(until: Date().addingTimeInterval(delay))
            content.layoutSubtreeIfNeeded()
        }
        func snap(_ kind: String) throws {
            settle()
            if let folder = ProcessInfo.processInfo.environment["PETDUO_TEST_OUTPUT"] {
                let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
                content.cacheDisplay(in: content.bounds, to: bitmap)
                let file = URL(fileURLWithPath: folder).appendingPathComponent(kind + ".png")
                try bitmap.representation(using: .png, properties: [:])!.write(to: file)
            }
            print("Panel",kind,banner.frame,"active",banner.isVisible)
            fflush(stdout)
        }
        func receive(_ text: String) {
            coordinator.syncClient.onReceive?(SyncEnvelope(type:"note_send",pet:settings.partnerPet,
                senderName:"点点",payload:SyncPayload(text:text, tag:"🐾", noteId:UUID().uuidString)))
        }
        let sample = "傍晚的云被太阳晒成了橘子色，路边那家小店也开门了。下班一起去吃碗面吧，吃完沿着河边慢慢走回去。"
        let long = (1...24).map { "\($0) " + sample }.joined(separator:"\n").prefix(998) + "终点"
        precondition(long.utf16.count == 1000)
        settle()
        receive("你改改")
        try snap("short")
        let small = banner.frame
        coordinator.dismissIncomingNote()
        receive(sample)
        try snap("medium")
        let medium = banner.frame
        coordinator.dismissIncomingNote()
        receive("午饭想吃什么？\n🐾 小猫说今天吃鱼。")
        try snap("breaks")
        coordinator.dismissIncomingNote()
        receive("""
        刚才下楼买咖啡，在窗台上看见一只和悠悠长得一模一样的小猫。我跟它打了个招呼，它就把爪子贴在玻璃上了 🐾
        店员说它每天下午四点准时来等人，比我下班还准时。
        明天要不要一起去看看它？我请你喝咖啡。
        """)
        try snap("preview")
        coordinator.toggleNoteReading(coordinator.incomingNote!.id)
        try snap("preview-open")
        coordinator.dismissIncomingNote()
        receive(String(long))
        try snap("collapsed")
        let folded = banner.frame
        let id = coordinator.incomingNote!.id
        func clickToggle() {
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with:type, location: NSPoint(x:48,y:27), modifierFlags: [],
                    timestamp:ProcessInfo.processInfo.systemUptime, windowNumber:banner.windowNumber,
                    context:nil,eventNumber:1,clickCount:1,pressure:1)!
            }
            let down = event(.leftMouseDown)
            let up = event(.leftMouseUp)
            // Dispatch both halves to this test window. Requeuing only mouse-up can
            // change its coordinates on a locked or multi-display desktop.
            banner.sendEvent(down)
            banner.sendEvent(up)
            settle(0.1)
        }
        clickToggle()
        precondition(coordinator.readingNoteID == id, "The expand button did not open the note")
        print("PASS expand button")
        try snap("expanded")
        let full = banner.frame
        func scrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let nested = scrollView(in: child) { return nested }
            }
            return nil
        }
        guard let scroll = scrollView(in: content) else { fatalError("Missing long-note scroll view") }
        let beforeScroll = scroll.documentVisibleRect
        if let event = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,
                               wheel1:-1600,wheel2:0,wheel3:0) {
            let point = banner.convertPoint(toScreen:NSPoint(x:200,y:120))
            event.location = CGPoint(x:point.x,y:NSScreen.screens[0].frame.maxY-point.y)
            if let wheel = NSEvent(cgEvent:event) {
                // Send only to this test's view, never post a global wheel event.
                scroll.scrollWheel(with:wheel)
            }
        }
        settle(0.3)
        try snap("scrolled")
        precondition(scroll.documentVisibleRect != beforeScroll, "Long note did not scroll")
        receive("别着急，慢慢看。")
        try snap("queued")
        precondition(coordinator.incomingNote?.id == id && coordinator.pendingNoteCount == 1)
        coordinator.replyNotice = ReplyNotice(fromName:"点点",text:"收到啦 ✨")
        coordinator.visitLocation = .visitingPartner
        coordinator.onTopBannerChanged?()
        try snap("stack")
        let stacked = banner.frame
        coordinator.replyNotice = nil
        coordinator.visitLocation = .home
        settle()
        clickToggle()
        precondition(coordinator.readingNoteID == nil, "The collapse button did not close the note")
        print("PASS collapse button")
        try snap("folded")
        coordinator.dismissIncomingNote()
        try snap("next")
        precondition(coordinator.incomingNote?.text == "别着急，慢慢看。" && coordinator.readingNoteID == nil)
        coordinator.dismissIncomingNote()
        // Rapid compact notes must wait in order instead of overwriting each other.
        receive("第一条")
        receive("第二条")
        receive("第三条")
        precondition(coordinator.incomingNote?.text == "第一条", "first compact note stays on screen")
        precondition(coordinator.pendingNoteCount == 2, "later compact notes queue in arrival order")
        coordinator.dismissIncomingNote()
        precondition(coordinator.incomingNote?.text == "第二条", "dismiss reveals the next queued note")
        coordinator.dismissIncomingNote()
        precondition(coordinator.incomingNote?.text == "第三条")
        coordinator.dismissIncomingNote()
        precondition(coordinator.incomingNote == nil && coordinator.pendingNoteCount == 0)
        print("PASS compact note queue keeps every arrival in order")
        let data = try Data(contentsOf:URL(fileURLWithPath:"Sources/PetDuo/Resources/Sprites/cat_idle_1.png"))
        let photo = try NoteImage.prepare(data)
        coordinator.photos.send(photo,caption:String(long.prefix(168)),tag:"🐾") {}
        try snap("caption")
        coordinator.toggleNoteReading(coordinator.incomingNote!.id)
        try snap("caption-open")
        coordinator.dismissIncomingNote()
        receive(String(repeating:"0123456789",count:100))
        try snap("continuous")
        coordinator.toggleNoteReading(coordinator.incomingNote!.id)
        try snap("continuous-open")
        coordinator.dismissIncomingNote()
        settle()
        precondition(!banner.isVisible)
        print("Sizes",small,medium,folded,full,stacked)
        for rect in [medium,folded,full,stacked] { precondition(abs(rect.maxY-small.maxY) < 1.1) }
        precondition((40...85).contains(small.height) && medium.height > small.height)
        precondition(folded.height <= 168 && full.height > folded.height && full.height <= 340)
        precondition(stacked.height > full.height && stacked.height <= 432)
        print("PASS compact / multi-line / scroll / queue / photo / fixed top edge")
    }
}
