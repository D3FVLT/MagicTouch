import Foundation

enum TouchState: Int32 {
    case notTracking = 0
    case startInRange = 1
    case hoverInRange = 2
    case makeTouch = 3
    case touching = 4
    case breakTouch = 5
    case lingerInRange = 6
    case outOfRange = 7
    
    var isDown: Bool { self == .makeTouch || self == .touching }
}

struct TouchInfo {
    let identifier: Int32
    let state: TouchState
    let x: Float
    let y: Float
    let size: Float
}

struct RecognizedTap {
    let x: Float
    let y: Float
    let duration: Double
    /// Host time (system uptime) at which the finger landed.
    let hostStartTime: Double
}

/// Turns the contact frames of a single device into taps.
///
/// Every frame lists all the contacts that currently exist, so the tracked set is
/// rebuilt from each frame. A contact whose lift-off was never delivered disappears
/// with the next frame instead of blocking taps forever.
struct TapRecognizer {
    fileprivate struct Contact {
        let startX: Float
        let startY: Float
        let startTime: Double
        let hostStartTime: Double
        /// False if this contact can no longer become a tap.
        var canTap: Bool
        /// Where the finger last settled, used to detect a resting finger.
        var anchorX: Float
        var anchorY: Float
        var anchorTime: Double
    }
    
    static let maxDuration: Double = 0.25
    static let maxMovement: Float = 0.05
    static let maxSize: Float = 1.0
    /// A finger that has not moved for this long is resting and does not block taps.
    static let restingDelay: Double = 0.25
    /// A touch that lands this soon after a tap is the sensor bouncing, not a second tap.
    static let bounceInterval: Double = 0.04
    
    private var contacts: [Int32: Contact] = [:]
    private var lastTapTime: Double = -.infinity
    
    mutating func process(frame: [TouchInfo], timestamp: Double, hostTime: Double) -> [RecognizedTap] {
        var lifted: [(touch: TouchInfo, contact: Contact)] = []
        var current: [Int32: Contact] = [:]
        
        for touch in frame {
            let known = contacts[touch.identifier]
            
            if touch.state.isDown {
                if var contact = known, touch.state == .touching {
                    contact.track(touch, timestamp: timestamp)
                    current[touch.identifier] = contact
                } else {
                    // A contact first seen mid-touch has no known start, so it is not a tap.
                    let bounced = timestamp - lastTapTime < Self.bounceInterval
                    current[touch.identifier] = Contact(
                        startX: touch.x,
                        startY: touch.y,
                        startTime: timestamp,
                        hostStartTime: hostTime,
                        canTap: touch.state == .makeTouch && !bounced,
                        anchorX: touch.x,
                        anchorY: touch.y,
                        anchorTime: timestamp
                    )
                }
            } else if let contact = known, touch.state == .breakTouch || touch.state == .outOfRange {
                lifted.append((touch, contact))
            }
        }
        
        // Fingers that are down together, unless all but one are resting, make a gesture.
        let moving = current.filter { !$0.value.isResting(at: timestamp) }.map { $0.key }
        let liftedMoving = lifted.filter { !$0.contact.isResting(at: timestamp) }
        if moving.count + liftedMoving.count > 1 {
            for id in moving { current[id]?.canTap = false }
            for i in lifted.indices { lifted[i].contact.canTap = false }
        }
        
        contacts = current
        
        var taps: [RecognizedTap] = []
        for (touch, contact) in lifted {
            let duration = timestamp - contact.startTime
            guard contact.canTap,
                  duration < Self.maxDuration,
                  touch.size < Self.maxSize else { continue }
            taps.append(RecognizedTap(
                x: contact.startX,
                y: contact.startY,
                duration: duration,
                hostStartTime: contact.hostStartTime
            ))
            lastTapTime = timestamp
        }
        return taps
    }
}

private extension TapRecognizer.Contact {
    mutating func track(_ touch: TouchInfo, timestamp: Double) {
        let limit = TapRecognizer.maxMovement
        if abs(touch.x - startX) >= limit || abs(touch.y - startY) >= limit {
            canTap = false
        }
        if abs(touch.x - anchorX) >= limit || abs(touch.y - anchorY) >= limit {
            anchorX = touch.x
            anchorY = touch.y
            anchorTime = timestamp
        }
    }
    
    func isResting(at timestamp: Double) -> Bool {
        timestamp - anchorTime >= TapRecognizer.restingDelay
    }
}
