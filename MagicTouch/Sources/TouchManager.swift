import Foundation
import Cocoa
import QuartzCore

enum TouchPosition {
    case left
    case right
}

private var globalTouchCallback: ((MTDeviceRef?, [TouchInfo], Double) -> Void)?

private func mtContactCallback(device: MTDeviceRef?, touches: UnsafeMutablePointer<MTTouch>?, numTouches: Int32, timestamp: Double, frame: Int32) {
    var touchInfos: [TouchInfo] = []
    
    if let touches = touches {
        for i in 0..<Int(numTouches) {
            let touch = touches[i]
            touchInfos.append(TouchInfo(
                identifier: touch.identifier,
                state: TouchState(rawValue: touch.state) ?? .notTracking,
                x: touch.normalizedX,
                y: touch.normalizedY,
                size: touch.size
            ))
        }
    }
    
    globalTouchCallback?(device, touchInfos, timestamp)
}

class TouchManager {
    static let shared = TouchManager()
    
    private var deviceList: MultitouchAPI.DeviceList?
    private var devices: [MTDeviceRef] = []
    private var attachedIDs: Set<UInt64> = []
    private var recognizers: [MTDeviceRef: TapRecognizer] = [:]
    private var isRunning = false
    private var healthCheckTimer: DispatchSourceTimer?
    private let healthCheckInterval: TimeInterval = 5.0
    
    private let api = MultitouchAPI.shared
    private let settings = Settings.shared
    private let clickGenerator = ClickGenerator.shared
    
    private let touchQueue = DispatchQueue(label: "com.magictouch.touchmanager", qos: .userInteractive)
    
    private init() {
        globalTouchCallback = { [weak self] device, touches, timestamp in
            let hostTime = CACurrentMediaTime()
            self?.touchQueue.async {
                self?.handleFrame(device: device, touches: touches, timestamp: timestamp, hostTime: hostTime)
            }
        }
    }
    
    func start() {
        touchQueue.async { [weak self] in
            self?.startInternal()
        }
    }
    
    func stop() {
        touchQueue.async { [weak self] in
            self?.stopInternal()
        }
    }
    
    func restart() {
        touchQueue.async { [weak self] in
            self?.stopInternal()
            self?.startInternal()
        }
    }
    
    private func startInternal() {
        guard !isRunning else { return }
        
        attachAvailableDevices()
        isRunning = true
        startHealthCheckTimer()
        
        debugLog("TouchManager started, devices=\(devices.count)")
    }
    
    private func stopInternal() {
        guard isRunning else { return }
        
        stopHealthCheckTimer()
        detachAllDevices()
        isRunning = false
        
        debugLog("TouchManager stopped")
    }
    
    // MARK: - Devices
    
    private func wantsDevice(_ device: MTDeviceRef) -> Bool {
        if settings.includeBuiltInTrackpad { return true }
        // macOS has its own tap-to-click on trackpads: handling them too doubles every click.
        return !api.isBuiltIn(device) && !api.isTrackpad(device)
    }
    
    private func attachAvailableDevices() {
        guard let list = api.deviceList() else { return }
        
        deviceList = list
        devices = list.devices.filter(wantsDevice)
        attachedIDs = Set(devices.compactMap(api.registryID))
        
        for device in devices {
            recognizers[device] = TapRecognizer()
            api.start(device, callback: mtContactCallback)
        }
    }
    
    private func detachAllDevices() {
        for device in devices {
            api.stop(device, callback: mtContactCallback)
        }
        
        // The framework may still be delivering a frame on its own thread,
        // so let go of the devices a little later.
        if let list = deviceList {
            touchQueue.asyncAfter(deadline: .now() + 2) {
                withExtendedLifetime(list) {}
            }
        }
        
        deviceList = nil
        devices.removeAll()
        attachedIDs.removeAll()
        recognizers.removeAll()
    }
    
    private func startHealthCheckTimer() {
        stopHealthCheckTimer()
        let timer = DispatchSource.makeTimerSource(queue: touchQueue)
        timer.schedule(deadline: .now() + healthCheckInterval, repeating: healthCheckInterval)
        timer.setEventHandler { [weak self] in
            self?.healthCheck()
        }
        timer.resume()
        healthCheckTimer = timer
    }
    
    private func stopHealthCheckTimer() {
        healthCheckTimer?.cancel()
        healthCheckTimer = nil
    }
    
    private func healthCheck() {
        guard isRunning, let list = api.deviceList() else { return }
        
        // ARC may otherwise release the list, and its devices, right after the last mention of it.
        let (presentCount, presentIDs) = withExtendedLifetime(list) { () -> (Int, Set<UInt64>) in
            let present = list.devices.filter(wantsDevice)
            return (present.count, Set(present.compactMap(api.registryID)))
        }
        let stopped = devices.contains { !api.isRunning($0) }
        
        // Comparing IDs, not just counts, catches a mouse that dropped off and came back
        // between two checks: the count is the same, but the old device is dead.
        if stopped || presentCount != devices.count || presentIDs != attachedIDs {
            debugLog("Health check: stopped=\(stopped), present=\(presentIDs), attached=\(attachedIDs) — reattaching")
            detachAllDevices()
            attachAvailableDevices()
        }
    }
    
    // MARK: - Taps
    
    private func handleFrame(device: MTDeviceRef?, touches: [TouchInfo], timestamp: Double, hostTime: Double) {
        // Late frames from a detached device have no recognizer and are ignored.
        guard let device = device,
              let taps = recognizers[device]?.process(frame: touches, timestamp: timestamp, hostTime: hostTime) else {
            return
        }
        
        for tap in taps {
            handleTap(tap)
        }
    }
    
    private func handleTap(_ tap: RecognizedTap) {
        guard settings.isEnabled else { return }
        
        let position: TouchPosition = tap.x < settings.leftZoneThreshold ? .left : .right
        let action = position == .left ? settings.leftTapAction : settings.rightTapAction
        debugLog("Tap detected: \(position) at x=\(tap.x), duration=\(String(format: "%.3f", tap.duration))s")
        
        clickGenerator.perform(action, touchStartTime: tap.hostStartTime)
    }
}
