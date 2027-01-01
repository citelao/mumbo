import AVFoundation
@preconcurrency import CallKit
@testable import Mumbo

/// Stands in for iOS: it takes the real `SystemCall`'s requests, then calls it back a moment later.
@MainActor
final class FakePhone {
    struct Call: Equatable {
        let id: UUID
        let name: String
        var isConnected = false
        /// What the call screen's mute button shows.
        var isMuted = false
        /// Otherwise, answering a phone call would have to end it.
        var canBeHeld = false
    }

    final class EndTap: CXEndCallAction {
        private(set) var isFulfilled = false
        override func fulfill() { isFulfilled = true }
    }

    final class MuteTap: CXSetMutedCallAction {
        private(set) var hasFailed = false
        override func fail() { hasFailed = true }
    }

    let systemCall: SystemCall
    private let provider: Provider
    private let controller: Controller

    /// The call that iOS is showing, if any.
    private(set) var call: Call?
    /// The last tap on End. iOS turns the audio off once we fulfill it.
    private(set) var endTap: EndTap?
    /// The last tap on the call screen's mute button.
    private(set) var muteTap: MuteTap?
    /// Every request the app made, oldest first.
    private(set) var requests: [CXAction] = []
    /// Refuses requests by throwing.
    var onRequest: (CXAction) throws -> Void = { _ in }
    /// Set to `false` to call `activateAudio` yourself.
    var activatesAudio = true

    init() {
        provider = Provider(configuration: CXProviderConfiguration())
        controller = Controller(queue: .main)
        systemCall = SystemCall(provider: provider, controller: controller)
        provider.phone = self
        controller.phone = self
    }

    // MARK: What people do

    func tapEnd() async {
        guard let id = call?.id else { return }
        call = nil
        let action = EndTap(call: id)
        endTap = action
        systemCall.provider(provider, perform: action)
        await deliverEvents()
    }

    func tapMute(_ muted: Bool) async {
        guard let id = call?.id else { return }
        call?.isMuted = muted
        let action = MuteTap(call: id, muted: muted)
        muteTap = action
        systemCall.provider(provider, perform: action)
        if action.hasFailed { call?.isMuted = !muted }
        await deliverEvents()
    }

    /// As at the start of a call, and again when a phone call that interrupted it ends.
    func activateAudio() async {
        systemCall.provider(provider, didActivate: .sharedInstance())
        await deliverEvents()
    }

    /// Someone phones, and we choose "Hold & Accept".
    func answerPhoneCall() async {
        guard let id = call?.id else { return }
        systemCall.provider(provider, perform: CXSetHeldCallAction(call: id, onHold: true))
        systemCall.provider(provider, didDeactivate: .sharedInstance())
        await deliverEvents()
    }

    /// iOS forgets about every call, e.g. because its call service crashed.
    func reset() async {
        call = nil
        systemCall.providerDidReset(provider)
        await deliverEvents()
    }

    /// iOS gets round to ending a call that has since been replaced.
    func finishEnding(_ id: UUID) async {
        systemCall.provider(provider, perform: CXEndCallAction(call: id))
        await deliverEvents()
    }

    // MARK: What the app asks for

    fileprivate func handle(_ transaction: CXTransaction, completion: @escaping (Error?) -> Void) {
        for action in transaction.actions {
            requests.append(action)
            do {
                try onRequest(action)
                try accept(action)
            } catch {
                return completion(error)
            }
        }
        completion(nil)
        for action in transaction.actions {
            Task { perform(action) }
        }
    }

    private func accept(_ action: CXAction) throws {
        if let action = action as? CXStartCallAction {
            guard call == nil else { throw CXErrorCodeRequestTransactionError(.maximumCallGroupsReached) }
            call = Call(id: action.callUUID, name: action.handle.value)
        } else if let action = action as? CXCallAction {
            guard call?.id == action.callUUID else { throw CXErrorCodeRequestTransactionError(.unknownCallUUID) }
            // We don't know if iOS really allows a new call before this one is done.
            if action is CXEndCallAction { call = nil }
        }
    }

    private func perform(_ action: CXAction) {
        switch action {
        case let action as CXStartCallAction:
            systemCall.provider(provider, perform: action)
            if call?.isConnected == true, activatesAudio {
                systemCall.provider(provider, didActivate: .sharedInstance())
            }
        case let action as CXSetMutedCallAction:
            call?.isMuted = action.isMuted
            systemCall.provider(provider, perform: action)
        case let action as CXSetHeldCallAction:
            systemCall.provider(provider, perform: action)
            if !action.isOnHold { systemCall.provider(provider, didActivate: .sharedInstance()) }
        case let action as CXEndCallAction:
            systemCall.provider(provider, perform: action)
        default: break
        }
    }

    fileprivate func connected(_ id: UUID) {
        if call?.id == id { call?.isConnected = true }
    }

    fileprivate func updated(_ id: UUID, _ update: CXCallUpdate) {
        if call?.id == id { call?.canBeHeld = update.supportsHolding }
    }

    fileprivate func ended(_ id: UUID) {
        if call?.id == id { call = nil }
    }

    // MARK: The parts of CallKit that `SystemCall` talks to, always on the main thread

    private final class Provider: CXProvider {
        nonisolated(unsafe) weak var phone: FakePhone?

        override func reportOutgoingCall(with id: UUID, connectedAt date: Date?) {
            MainActor.assumeIsolated { phone?.connected(id) }
        }

        override func reportCall(with id: UUID, updated update: CXCallUpdate) {
            MainActor.assumeIsolated { phone?.updated(id, update) }
        }

        override func reportCall(with id: UUID, endedAt date: Date?, reason: CXCallEndedReason) {
            MainActor.assumeIsolated { phone?.ended(id) }
        }
    }

    private final class Controller: CXCallController {
        nonisolated(unsafe) weak var phone: FakePhone?

        override func request(_ transaction: CXTransaction, completion: @escaping (Error?) -> Void) {
            DispatchQueue.main.async { [phone] in phone?.handle(transaction, completion: completion) }
        }
    }
}
