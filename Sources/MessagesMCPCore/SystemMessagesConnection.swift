import AppKit
import CoreServices
import Foundation

public struct SystemMessagesConnection: MessagesConnection {
    public static let bundleIdentifier = "com.apple.MobileSMS"

    public init() {}

    public func availability() -> ScriptingAvailability {
        guard
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleIdentifier) != nil
        else { return .notInstalled }
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleIdentifier).isEmpty
        else { return .notRunning }
        switch Self.automationPermission() {
        case OSStatus(errAEEventNotPermitted): return .automationDenied
        case OSStatus(errAEEventWouldRequireUserConsent): return .consentNotGranted
        case OSStatus(procNotFound): return .notRunning
        default: return .ready
        }
    }

    static func automationPermission() -> OSStatus {
        var target = AEAddressDesc()
        let identifier = Data(bundleIdentifier.utf8)
        let created = identifier.withUnsafeBytes { bytes in
            AECreateDesc(DescType(typeApplicationBundleID), bytes.baseAddress, bytes.count, &target)
        }
        guard created == noErr else { return OSStatus(created) }
        defer { AEDisposeDesc(&target) }
        return AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, false)
    }

    public func send(_ event: ScriptEvent, timeout: Duration) async throws -> EventValue {
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(with: Result { try Self.deliver(event, timeoutSeconds: seconds) })
            }
        }
    }

    static func deliver(_ event: ScriptEvent, timeoutSeconds: Double) throws -> EventValue {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleIdentifier)
        let message = Descriptors.event(for: event, target: target)
        let reply: NSAppleEventDescriptor
        do {
            reply = try message.sendEvent(options: .defaultOptions, timeout: timeoutSeconds)
        } catch {
            throw EventFailure(number: (error as NSError).code, message: nil)
        }
        if let number = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value, number != 0 {
            let text = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorString))?.stringValue
            throw EventFailure(number: Int(number), message: text)
        }
        guard let result = reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else { return .missing }
        return Descriptors.value(of: result)
    }
}
