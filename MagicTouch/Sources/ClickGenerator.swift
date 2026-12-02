import Cocoa
import CoreGraphics

/// Decides whether a click continues a double/triple click, the way macOS does for a real mouse:
/// same button, within the system interval, with the cursor in the same place.
struct ClickCounter {
    static let maxCursorDistance: CGFloat = 8
    
    private var count: Int64 = 0
    private var lastButton: CGMouseButton?
    private var lastTime: Double = -.infinity
    private var lastLocation: CGPoint = .zero
    
    mutating func register(button: CGMouseButton, location: CGPoint, time: Double, interval: Double) -> Int64 {
        let distance = hypot(location.x - lastLocation.x, location.y - lastLocation.y)
        let continues = button == lastButton &&
                        time - lastTime < interval &&
                        distance < Self.maxCursorDistance
        
        count = continues && count < 3 ? count + 1 : 1
        lastButton = button
        lastTime = time
        lastLocation = location
        return count
    }
}

class ClickGenerator {
    static let shared = ClickGenerator()
    
    /// Marks our own events, so they can be told apart from physical clicks.
    private static let eventMarker: Int64 = 0x4D_54_43_4C
    /// Custom menus and Qt apps can miss a press and release that arrive in the same instant.
    private static let pressDuration: useconds_t = 12_000
    /// The button can be reported slightly before the touch that pressed it.
    private static let physicalClickTolerance: Double = 0.05
    
    private let clickQueue = DispatchQueue(label: "com.magictouch.clicks", qos: .userInteractive)
    private var counter = ClickCounter()
    private var eventMonitors: [Any] = []
    private var lastPhysicalClickTime: Double = -.infinity
    
    private init() {}
    
    /// Call on the main thread. Lets `perform` ignore a touch that pressed the mouse button,
    /// which would otherwise produce a second click on top of the physical one.
    func startMonitoringPhysicalClicks() {
        guard eventMonitors.isEmpty else { return }
        
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.notePhysicalClick(event)
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.notePhysicalClick(event)
            return event
        }
        eventMonitors = [global, local].compactMap { $0 }
    }
    
    private func notePhysicalClick(_ event: NSEvent) {
        guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Self.eventMarker else { return }
        lastPhysicalClickTime = event.timestamp
    }
    
    func perform(_ action: TapAction, touchStartTime: Double) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            guard self.lastPhysicalClickTime < touchStartTime - Self.physicalClickTolerance else {
                debugLog("Tap ignored: the mouse button was pressed during the touch")
                return
            }
            
            debugLog("Executing action: \(action.rawValue)")
            switch action {
            case .none:
                break
            case .leftClick:
                self.click(.left)
            case .rightClick:
                self.click(.right)
            case .middleClick:
                self.click(.center)
            case .doubleClick:
                self.click(.left)
                self.click(.left)
            }
        }
    }
    
    private func click(_ button: CGMouseButton) {
        // Global display coordinates, correct on any screen arrangement.
        guard let location = CGEvent(source: nil)?.location else { return }
        let clickState = counter.register(
            button: button,
            location: location,
            time: ProcessInfo.processInfo.systemUptime,
            interval: NSEvent.doubleClickInterval
        )
        
        let types: (down: CGEventType, up: CGEventType)
        switch button {
        case .left: types = (.leftMouseDown, .leftMouseUp)
        case .right: types = (.rightMouseDown, .rightMouseUp)
        default: types = (.otherMouseDown, .otherMouseUp)
        }
        
        guard let down = CGEvent(mouseEventSource: nil, mouseType: types.down, mouseCursorPosition: location, mouseButton: button),
              let up = CGEvent(mouseEventSource: nil, mouseType: types.up, mouseCursorPosition: location, mouseButton: button) else {
            return
        }
        
        for event in [down, up] {
            event.setIntegerValueField(.mouseEventClickState, value: clickState)
            event.setIntegerValueField(.eventSourceUserData, value: Self.eventMarker)
        }
        
        clickQueue.async {
            down.post(tap: .cghidEventTap)
            usleep(Self.pressDuration)
            up.post(tap: .cghidEventTap)
        }
    }
}
