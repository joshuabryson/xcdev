import Foundation

/// CoreSimulator and AccessibilityPlatformTranslation, loaded with `dlopen`, and the clone's `SimDevice`. Only the
/// agent process loads them, never xcd at its start. Every method the driver sends is checked when loading, so a
/// macOS or Xcode that renamed one gives a named failure instead of an Objective-C exception.
final class SimDriverRuntime: @unchecked Sendable {
    static let accessibilityTranslation = "/System/Library/PrivateFrameworks/"
        + "AccessibilityPlatformTranslation.framework/AccessibilityPlatformTranslation"
    /// `-[SimDevice state]` of a booted device; its `stateString` is "Booted".
    static let bootedState: UInt64 = 3

    // SAFETY: every stored property is set once in `init`; CoreSimulator's objects take messages from any thread.
    let udid: String
    let device: AnyObject
    let symbols: PrivateSymbols
    let messages: ObjCMessages
    private let deviceType: AnyObject

    private init(udid: String, device: AnyObject, deviceType: AnyObject, symbols: PrivateSymbols) {
        self.udid = udid
        self.device = device
        self.deviceType = deviceType
        self.symbols = symbols
        messages = ObjCMessages(msgSend: symbols.objcMsgSend)
    }

    /// Throws a `SimDriverError` naming the step that failed.
    static func load(udid: String, developerDir: String) throws -> SimDriverRuntime {
        let symbols = try asDriverStep { try PrivateSymbols.load() }
        guard dlopen(accessibilityTranslation, RTLD_NOW) != nil else {
            throw SimDriverError(step: "load AccessibilityPlatformTranslation",
                                 detail: dlerror().map { String(cString: $0) } ?? "dlopen failed")
        }
        let device = try asDriverStep {
            try SimDeviceLookup.device(udid: udid, developerDir: developerDir, msgSend: symbols.objcMsgSend)
        }
        try requireMethods([
            "state", "deviceType", "lookup:error:", "sendAccessibilityRequestAsync:completionQueue:completionHandler:",
        ], of: type(of: device), named: "SimDevice", in: "CoreSimulator")
        guard let deviceType = ObjCMessages(msgSend: symbols.objcMsgSend).object(device, "deviceType") else {
            throw SimDriverError(step: "SimDevice", detail: "\(udid) has no device type")
        }
        try requireMethods(["mainScreenScale", "mainScreenSize"],
                           of: type(of: deviceType), named: "SimDeviceType", in: "CoreSimulator")
        return SimDriverRuntime(udid: udid, device: device, deviceType: deviceType, symbols: symbols)
    }

    /// `-[SimDevice lookup:error:]`: the mach port of a service inside the clone.
    func servicePort(_ name: String) throws -> mach_port_t {
        try Self.asDriverStep { try SimDeviceLookup.servicePort(device, feature: name, msgSend: symbols.objcMsgSend) }
    }

    var isBooted: Bool { messages.uint64(device, "state") == Self.bootedState }

    var screenScale: Double { Double(messages.float(deviceType, "mainScreenScale")) }

    /// The main screen's size in portrait points: the device type's size in pixels over its scale.
    var screenSize: (width: Double, height: Double) {
        let pixels = messages.size(deviceType, "mainScreenSize")
        return (Double(pixels.width) / screenScale, Double(pixels.height) / screenScale)
    }

    /// `-[SimDevice sendAccessibilityRequestAsync:completionQueue:completionHandler:]`: `done` gets the
    /// `AXPTranslatorResponse` on `queue`, as a value it may send on (see `ObjCMessages.Done`).
    func sendAccessibility(_ request: AnyObject, queue: DispatchQueue, done: @escaping (sending AnyObject?) -> Void) {
        messages.sendAsync(device, "sendAccessibilityRequestAsync:completionQueue:completionHandler:",
                           request, queue: queue, done: done)
    }

    /// The class called `name`, once it is known to answer each of `methods` and `classMethods`.
    static func requireClass(_ name: String, methods: [String], classMethods: [String] = [],
                             in framework: String) throws -> AnyClass {
        guard let cls = NSClassFromString(name), let metaclass = object_getClass(cls) else {
            throw SimDriverError(step: name, detail: "the class is not in \(framework); this needs an xcd change")
        }
        try requireMethods(methods, of: cls, named: name, in: framework)
        try requireMethods(classMethods, of: metaclass, named: name, in: framework)
        return cls
    }

    /// Throws when instances of `cls` lack one of `selectors`; given a metaclass, it checks class methods.
    static func requireMethods(_ selectors: [String], of cls: AnyClass, named name: String,
                               in framework: String) throws {
        for selector in selectors where !class_respondsToSelector(cls, NSSelectorFromString(selector)) {
            throw SimDriverError(step: name, detail: "\(selector) is not in \(framework); this needs an xcd change")
        }
    }

    /// Runs a step the direct posture route shares, reporting its failure as the sim driver's.
    private static func asDriverStep<Value>(_ body: () throws -> Value) throws -> Value {
        do {
            return try body()
        } catch let error as VendorEventError {
            throw SimDriverError(step: error.step, detail: error.detail)
        }
    }
}

/// `objc_msgSend`, cast once to each shape the sim driver sends, so every call is typed. C function pointers are
/// Sendable, so this is too, and so is what holds it.
struct ObjCMessages: Sendable {
    typealias Get = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
    typealias GetWith = @convention(c) (AnyObject, Selector, AnyObject?) -> Unmanaged<AnyObject>?
    typealias SetObject = @convention(c) (AnyObject, Selector, AnyObject) -> Void
    typealias SetUInt64 = @convention(c) (AnyObject, Selector, UInt64) -> Void
    typealias GetUInt64 = @convention(c) (AnyObject, Selector) -> UInt64
    typealias GetInt32 = @convention(c) (AnyObject, Selector) -> Int32
    typealias GetFloat = @convention(c) (AnyObject, Selector) -> Float
    typealias GetSize = @convention(c) (AnyObject, Selector) -> CGSize
    /// The response is `sending`: CoreSimulator hands it to the block and does nothing more with it, so the answer
    /// read from it can move to the thread waiting for it. The compiler takes this from the cast; it cannot check it.
    typealias Done = @convention(block) (sending AnyObject?) -> Void
    /// The block is `@escaping`: CoreSimulator keeps it until the answer comes, and Swift traps a non-escaping one
    /// that is kept.
    typealias SendAsync = @convention(c) (AnyObject, Selector, AnyObject, DispatchQueue, @escaping Done) -> Void

    private let get: Get
    private let getWith: GetWith
    private let setObject: SetObject
    private let setUInt64: SetUInt64
    private let getUInt64: GetUInt64
    private let getInt32: GetInt32
    private let getFloat: GetFloat
    private let getSize: GetSize
    private let sendWithBlock: SendAsync

    init(msgSend: UnsafeMutableRawPointer) {
        get = unsafeBitCast(msgSend, to: Get.self)
        getWith = unsafeBitCast(msgSend, to: GetWith.self)
        setObject = unsafeBitCast(msgSend, to: SetObject.self)
        setUInt64 = unsafeBitCast(msgSend, to: SetUInt64.self)
        getUInt64 = unsafeBitCast(msgSend, to: GetUInt64.self)
        getInt32 = unsafeBitCast(msgSend, to: GetInt32.self)
        getFloat = unsafeBitCast(msgSend, to: GetFloat.self)
        getSize = unsafeBitCast(msgSend, to: GetSize.self)
        sendWithBlock = unsafeBitCast(msgSend, to: SendAsync.self)
    }

    /// A getter's object, which the receiver still owns.
    func object(_ receiver: AnyObject, _ selector: String) -> AnyObject? {
        get(receiver, NSSelectorFromString(selector))?.takeUnretainedValue()
    }

    /// A factory method's object, as from `+requestWithTranslation:`, which the caller does not own.
    func object(_ receiver: AnyObject, _ selector: String, _ argument: AnyObject?) -> AnyObject? {
        getWith(receiver, NSSelectorFromString(selector), argument)?.takeUnretainedValue()
    }

    /// `+new`, whose object the caller owns.
    func new(_ cls: AnyClass) -> AnyObject? {
        get(cls as AnyObject, NSSelectorFromString("new"))?.takeRetainedValue()
    }

    func set(_ receiver: AnyObject, _ selector: String, _ value: AnyObject) {
        setObject(receiver, NSSelectorFromString(selector), value)
    }

    func set(_ receiver: AnyObject, _ selector: String, _ value: UInt64) {
        setUInt64(receiver, NSSelectorFromString(selector), value)
    }

    func uint64(_ receiver: AnyObject, _ selector: String) -> UInt64 {
        getUInt64(receiver, NSSelectorFromString(selector))
    }

    func int32(_ receiver: AnyObject, _ selector: String) -> Int32 {
        getInt32(receiver, NSSelectorFromString(selector))
    }

    func float(_ receiver: AnyObject, _ selector: String) -> Float {
        getFloat(receiver, NSSelectorFromString(selector))
    }

    func size(_ receiver: AnyObject, _ selector: String) -> CGSize {
        getSize(receiver, NSSelectorFromString(selector))
    }

    func sendAsync(_ receiver: AnyObject, _ selector: String, _ argument: AnyObject, queue: DispatchQueue,
                   done: @escaping (sending AnyObject?) -> Void) {
        sendWithBlock(receiver, NSSelectorFromString(selector), argument, queue, done)
    }
}
