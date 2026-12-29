import CallKit
import AVFoundation
import os

@MainActor
protocol SystemCallDelegate: AnyObject {
    func callStarted() throws
    func callAudioStarted(session: AVAudioSession)
    func callAudioStopped()
    func callHeld(_ held: Bool)
    func callMuted(_ muted: Bool) throws

    /// iOS keeps the audio on until this returns.
    func callEnded() async
}

@MainActor
final class SystemCall: NSObject, @MainActor CXProviderDelegate {
    private static let logger = Logger(category: "SystemCall")

    private let provider: CXProvider
    private let controller: CXCallController
    private var id: UUID?
    private var isMuted = false // what we last told iOS, or it told us
    private var pendingMutesFromApp: Set<UUID> = [] // iOS hasn't repeated these back yet

    weak var delegate: SystemCallDelegate?

    /// Tests pass fakes, to stand in for iOS.
    init(provider: CXProvider? = nil, controller: CXCallController? = nil) {
        self.provider = provider ?? CXProvider(configuration: Self.configuration)
        self.controller = controller ?? CXCallController()
        super.init()
        self.provider.setDelegate(self, queue: nil)
    }

    private static var configuration: CXProviderConfiguration {
        let configuration = CXProviderConfiguration()
        configuration.maximumCallGroups = 1
        configuration.maximumCallsPerCallGroup = 1
        configuration.supportedHandleTypes = [.generic]
        configuration.includesCallsInRecents = false
        return configuration
    }

    // Request the system to start a call
    func start(serverName: String) async throws {
        let id = UUID()
        self.id = id
        do {
            let handle = CXHandle(type: .generic, value: serverName)
            let action = CXStartCallAction(call: id, handle: handle)
            let transaction = CXTransaction(action: action)
            try await controller.request(transaction)
            isMuted = false // calls start unmuted

            // Let a phone call put us on hold, so that answering it doesn't have to end this call.
            let update = CXCallUpdate()
            update.supportsHolding = true
            provider.reportCall(with: id, updated: update)
        } catch {
            self.id = nil
            throw error
        }
    }

    // Show whether we're muted on the system's call screen
    func setMuted(_ muted: Bool) {
        guard let id = id, muted != isMuted else { return }
        isMuted = muted
        let action = CXSetMutedCallAction(call: id, muted: muted)
        pendingMutesFromApp.insert(action.uuid)
        Task {
            let transaction = CXTransaction(action: action)
            do {
                try await controller.request(transaction)
            } catch {
                pendingMutesFromApp.remove(action.uuid)
                Self.logger.error("Call mute request failed: \(error, privacy: .public)")
            }
        }
    }

    // Request the system to take us off hold
    func resume() {
        guard let id = id else { return }
        Task {
            let action = CXSetHeldCallAction(call: id, onHold: false)
            do {
                try await controller.request(CXTransaction(action: action))
            } catch {
                Self.logger.error("Call resume request failed: \(error, privacy: .public)")
            }
        }
    }

    // Request the system to end a call
    func end() async {
        guard let id = id else { return }
        let action = CXEndCallAction(call: id)
        let transaction = CXTransaction(action: action)
        do {
            try await controller.request(transaction)
        } catch {
            Self.logger.error("Call end request failed: \(error, privacy: .public)")
            provider.reportCall(with: id, endedAt: nil, reason: .failed)
        }
    }

    // Start call!
    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        do {
            try delegate?.callStarted()
            action.fulfill()
            provider.reportOutgoingCall(with: action.callUUID, connectedAt: nil)
        } catch {
            action.fail()
            Self.logger.error("Call start failed: \(error, privacy: .public)")
            id = nil
            Task { await delegate?.callEnded() }
        }
    }

    // Audio began
    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        delegate?.callAudioStarted(session: audioSession)
    }

    // Audio ended, or another call took it
    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        delegate?.callAudioStopped()
    }

    // Hold & resume
    func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        delegate?.callHeld(action.isOnHold)
        action.fulfill()
    }

    // End call!
    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        guard action.callUUID == id else {
            action.fulfill()
            return
        }

        id = nil // first, so the delegate doesn't ask to end it again
        Task {
            await delegate?.callEnded()
            action.fulfill() // last, since iOS then turns the audio off
        }
    }

    // Mute & unmute
    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        // iOS also repeats the app's own requests back to us. Skip those: they're already applied,
        // and obeying an old unmute would let your voice out.
        let isFromCallUI = pendingMutesFromApp.remove(action.uuid) == nil
        guard isFromCallUI else {
            action.fulfill()
            return
        }

        isMuted = action.isMuted // first, so the delegate doesn't ask for it again
        do {
            try delegate?.callMuted(action.isMuted)
            action.fulfill()
        } catch {
            Self.logger.error("Call mute failed: \(error, privacy: .public)")
            isMuted = !action.isMuted // failing it puts the call screen's button back
            action.fail()
        }
    }

    // iOS forgot about every call
    func providerDidReset(_ provider: CXProvider) {
        guard id != nil else { return }
        id = nil
        Task { await delegate?.callEnded() }
    }
}