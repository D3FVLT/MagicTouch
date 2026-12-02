import Foundation
import IOKit

/// Runtime bindings to the private MultitouchSupport framework.
struct MultitouchAPI {
    static let shared = MultitouchAPI()
    
    /// The list owns its devices, so it has to outlive any use of them:
    /// store it, or wrap the use in `withExtendedLifetime`.
    struct DeviceList {
        let owner: CFArray
        let devices: [MTDeviceRef]
    }
    
    private typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    private typealias ContactCallback = @convention(c) (MTDeviceRef, MTContactCallbackFunction) -> Void
    private typealias Start = @convention(c) (MTDeviceRef, Int32) -> Void
    private typealias Stop = @convention(c) (MTDeviceRef) -> Void
    private typealias Flag = @convention(c) (MTDeviceRef) -> Bool
    private typealias Service = @convention(c) (MTDeviceRef) -> io_service_t
    private typealias Dimensions = @convention(c) (MTDeviceRef, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32
    
    private let createList: CreateList?
    private let registerCallback: ContactCallback?
    private let unregisterCallback: ContactCallback?
    private let startDevice: Start?
    private let stopDevice: Stop?
    private let builtIn: Flag?
    private let running: Flag?
    private let service: Service?
    private let surfaceDimensions: Dimensions?
    
    private init() {
        let handle = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)
        
        func load<T>(_ name: String, as type: T.Type) -> T? {
            guard let handle = handle, let symbol = dlsym(handle, name) else { return nil }
            return unsafeBitCast(symbol, to: type)
        }
        
        createList = load("MTDeviceCreateList", as: CreateList.self)
        registerCallback = load("MTRegisterContactFrameCallback", as: ContactCallback.self)
        unregisterCallback = load("MTUnregisterContactFrameCallback", as: ContactCallback.self)
        startDevice = load("MTDeviceStart", as: Start.self)
        stopDevice = load("MTDeviceStop", as: Stop.self)
        builtIn = load("MTDeviceIsBuiltIn", as: Flag.self)
        running = load("MTDeviceIsRunning", as: Flag.self)
        service = load("MTDeviceGetService", as: Service.self)
        surfaceDimensions = load("MTDeviceGetSensorSurfaceDimensions", as: Dimensions.self)
    }
    
    func deviceList() -> DeviceList? {
        // "Create" returns a +1 reference: without takeRetainedValue every call leaks the devices.
        guard let list = createList?()?.takeRetainedValue() else { return nil }
        let devices = (0..<CFArrayGetCount(list)).compactMap { index -> MTDeviceRef? in
            CFArrayGetValueAtIndex(list, index).map { unsafeBitCast($0, to: MTDeviceRef.self) }
        }
        return DeviceList(owner: list, devices: devices)
    }
    
    func start(_ device: MTDeviceRef, callback: MTContactCallbackFunction) {
        registerCallback?(device, callback)
        startDevice?(device, 0)
    }
    
    func stop(_ device: MTDeviceRef, callback: MTContactCallbackFunction) {
        unregisterCallback?(device, callback)
        stopDevice?(device)
    }
    
    func isRunning(_ device: MTDeviceRef) -> Bool {
        running?(device) ?? true
    }
    
    func isBuiltIn(_ device: MTDeviceRef) -> Bool {
        builtIn?(device) ?? false
    }
    
    /// Trackpads are far wider than any mouse: 130 mm and up against 57 x 113 mm.
    func isTrackpad(_ device: MTDeviceRef) -> Bool {
        var width: Int32 = 0
        var height: Int32 = 0
        guard let surfaceDimensions = surfaceDimensions,
              surfaceDimensions(device, &width, &height) == 0 else { return false }
        return width > 12_000
    }
    
    /// Unlike the device count, this changes whenever a device reconnects.
    func registryID(_ device: MTDeviceRef) -> UInt64? {
        guard let service = service?(device), service != 0 else { return nil }
        var id: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS ? id : nil
    }
}
