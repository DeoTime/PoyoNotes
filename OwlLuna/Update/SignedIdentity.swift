import Foundation
import ObjectiveC
import os

/// The two names of an app that was signed with a profile made for another ID: the bundle ID it has, and the ID in its
/// signature. iPadOS checks who opens a file by the signature, but the file chooser introduces the app by its bundle
/// ID, so nothing that is chosen arrives. The notes server's signer signs that way when it is given a `BUNDLE_ID`.
struct SignedIdentity: Equatable, Sendable {
    let bundle: String
    /// The ID in the signature, without the team in front.
    let signed: String

    /// Nil when both are the same, as in LiveContainer, SideStore, Xcode and the App Store. There the chooser needs no help.
    static let current = SignedIdentity(app: Bundle.main.bundleURL, bundle: Bundle.main.bundleIdentifier)

    init?(app: URL, bundle: String?) {
        guard let bundle, let profile = SignedCopy.profile(try? Data(contentsOf: app.appending(path: "embedded.mobileprovision"))),
              let whole = (profile["Entitlements"] as? [String: Any])?["application-identifier"] as? String,
              let dot = whole.firstIndex(of: ".") else { return nil }
        let signed = String(whole[whole.index(after: dot)...])
        // A profile for any app has the bundle ID in the signature.
        guard !signed.isEmpty, !signed.contains("*"), signed != bundle else { return nil }
        self.init(bundle: bundle, signed: signed)
    }

    init(bundle: String, signed: String) {
        self.bundle = bundle
        self.signed = signed
    }
}

/// Has the system's file chooser introduce this app by the ID in its signature. The chooser's own settings, which are not
/// public, carry the name, so each part is changed only if it is there and looks as expected; one that isn't is left alone.
enum ChooserIdentity {
    private struct State: @unchecked Sendable {
        var identity: SignedIdentity?
        /// The signed ID as an object that is kept for good, as the chooser may hold on to it for as long as it likes.
        var signed: UnsafeMutableRawPointer?
        var changed: Set<String> = []
        var timesGiven = 0
    }

    private static let state = OSAllocatedUnfairLock(uncheckedState: State())
    private static let log = Logger(category: "chooser")

    /// How often the chooser was given the other name, for the tests.
    static var timesGiven: Int { state.withLockUnchecked { $0.timesGiven } }

    /// Called each time before a chooser is made, as the system loads the classes only when they are needed. Nil goes back to the bundle ID.
    @MainActor
    static func use(_ identity: SignedIdentity?) {
        state.withLockUnchecked { state in
            guard state.identity != identity else { return }
            state.identity = identity
            state.signed = identity.map { Unmanaged.passRetained($0.signed as NSString).toOpaque() }
        }
        guard identity != nil else { return }
        for name in ["DocumentManagerCore", "DocumentManager"] where NSClassFromString("DOCConfiguration") == nil {
            _ = dlopen("/System/Library/PrivateFrameworks/\(name).framework/\(name)", RTLD_LAZY)
        }
        for name in ["DOCConfiguration", "DOCEnumerationProperties", "FINode"] {
            guard let type: AnyClass = NSClassFromString(name) else { continue }
            change(type, "setHostIdentifier:")
            change(type, "hostIdentifier")
            change(type, "encodeWithCoder:")
            change(type, "setCurrentHostAppIdentifier:")
            change(type, "initWithHostIdentifier:maximumNumberOfItems:allowedContentTypes:excludedContentTypes:tags:")
            if let meta: AnyClass = object_getClass(type) { change(meta, "configurationForOpeningDocumentsOfApplicationWithBundleIdentifier:") }
        }
        let changed = state.withLockUnchecked { $0.changed }
        if changed.isEmpty { log.error("the file chooser has nothing to change") } else { log.info("changed \(changed.sorted().joined(separator: ", "), privacy: .public)") }
    }

    private typealias Object = UnsafeMutableRawPointer

    /// What to say for `name`: the signed ID for the bundle ID, and anything else as it is.
    private static func given(_ name: Object?) -> Object? {
        guard let name, let text = Unmanaged<AnyObject>.fromOpaque(name).takeUnretainedValue() as? String, let signed = other(for: text) else { return name }
        return Unmanaged.passUnretained(signed).toOpaque()
    }

    /// The signed ID, if `name` is the bundle ID.
    private static func other(for name: String) -> NSString? {
        state.withLockUnchecked { state in
            guard let signed = state.signed, state.identity?.bundle == name else { return nil }
            state.timesGiven += 1
            return Unmanaged<NSString>.fromOpaque(signed).takeUnretainedValue()
        }
    }

    /// Puts `given` around a method that the class has itself, once. Objects go through as bare pointers, so nobody's count of them changes.
    /// Not on the main actor: what it puts there can be called from anywhere.
    private static func change(_ type: AnyClass, _ name: String) {
        let selector = NSSelectorFromString(name), key = "\(class_isMetaClass(type) ? "+" : "-")\(NSStringFromClass(type)) \(name)"
        guard !state.withLockUnchecked({ $0.changed.contains(key) }), let method = ownMethod(selector, of: type),
              let signature = method_getTypeEncoding(method).map({ String(cString: $0) }) else { return }
        let before = method_getImplementation(method)
        let block: AnyObject
        switch signature.filter({ !$0.isNumber }) {
        case "v@:@" where name == "encodeWithCoder:":
            // On its way to the chooser, which is another process. The name may have been put in without the setter.
            guard let kept = class_getInstanceVariable(type, "_hostIdentifier"), let kind = ivar_getTypeEncoding(kept), kind.pointee == 0x40 else { return }
            typealias Call = @convention(c) (Object, Selector, Object?) -> Void
            let call = unsafeBitCast(before, to: Call.self)
            let after: @convention(block) (Object, Object?) -> Void = { settings, coder in
                let object = Unmanaged<AnyObject>.fromOpaque(settings).takeUnretainedValue()
                if let name = object_getIvar(object, kept) as? String, let signed = other(for: name) { object_setIvar(object, kept, signed) }
                call(settings, selector, coder)
            }
            block = unsafeBitCast(after, to: AnyObject.self)
        case "v@:@":
            typealias Call = @convention(c) (Object, Selector, Object?) -> Void
            let call = unsafeBitCast(before, to: Call.self)
            let after: @convention(block) (Object, Object?) -> Void = { call($0, selector, given($1)) }
            block = unsafeBitCast(after, to: AnyObject.self)
        case "@@:":
            typealias Call = @convention(c) (Object, Selector) -> Object?
            let call = unsafeBitCast(before, to: Call.self)
            let after: @convention(block) (Object) -> Object? = { given(call($0, selector)) }
            block = unsafeBitCast(after, to: AnyObject.self)
        case "@@:@":
            typealias Call = @convention(c) (Object, Selector, Object?) -> Object?
            let call = unsafeBitCast(before, to: Call.self)
            let after: @convention(block) (Object, Object?) -> Object? = { call($0, selector, given($1)) }
            block = unsafeBitCast(after, to: AnyObject.self)
        case "@@:@q@@@", "@@:@Q@@@":
            typealias Call = @convention(c) (Object, Selector, Object?, Int, Object?, Object?, Object?) -> Object?
            let call = unsafeBitCast(before, to: Call.self)
            let after: @convention(block) (Object, Object?, Int, Object?, Object?, Object?) -> Object? = { call($0, selector, given($1), $2, $3, $4, $5) }
            block = unsafeBitCast(after, to: AnyObject.self)
        default:
            log.error("\(key, privacy: .public) looks different: \(signature, privacy: .public)")
            return
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
        state.withLockUnchecked { _ = $0.changed.insert(key) }
    }

    /// The class's own method; one it inherits would be changed for every other class that has it too.
    private static func ownMethod(_ selector: Selector, of type: AnyClass) -> Method? {
        var count: UInt32 = 0
        guard let methods = class_copyMethodList(type, &count) else { return nil }
        defer { free(methods) }
        return (0..<Int(count)).lazy.map { methods[$0] }.first { method_getName($0) == selector }
    }
}
