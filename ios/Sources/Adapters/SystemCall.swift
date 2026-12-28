import CallKit
import AVFoundation
import os

@MainActor
protocol SystemCallDelegate: AnyObject {
    func callStarted() throws
    func callAudioStarted(session: AVAudioSession) throws
    func callMuted(_ muted: Bool) throws
    func callEnded()
}

@MainActor
final class SystemCall: NSObject, @MainActor CXProviderDelegate {
    private static let logger = Logger(subsystem: "com.citelao.mumbo.native", category: "SystemCall")

    private let provider: CXProvider
    private let controller = CXCallController()
    private var id: UUID?

    weak var delegate: SystemCallDelegate?

    override init() {
        let configuration = CXProviderConfiguration()
        configuration.maximumCallGroups = 1
        configuration.maximumCallsPerCallGroup = 1
        configuration.supportedHandleTypes = [.generic]
        configuration.includesCallsInRecents = false

        provider = CXProvider(configuration: configuration)
        super.init()
        provider.setDelegate(self, queue: nil)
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
        } catch {
            self.id = nil
            throw error
        }
    }

    func requestMute(_ muted: Bool) async throws {
        guard let id = id else { return }
        let action = CXSetMutedCallAction(call: id, muted: muted)
        let transaction = CXTransaction(action: action)
        try await controller.request(transaction)
    }

    // Request the system to end a call
    func end() {
        guard let id = id else { return }
        Task {
            let action = CXEndCallAction(call: id)
            let transaction = CXTransaction(action: action)
            do {
                try await controller.request(transaction)
            } catch {
                Self.logger.error("Call end request failed: \(error, privacy: .public)")
                provider.reportCall(with: id, endedAt: nil, reason: .failed)
            }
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
        }
    }

    // Audio began
    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        do {
            try delegate?.callAudioStarted(session: audioSession)
        } catch {
            Self.logger.error("Call audio start failed: \(error, privacy: .public)")
            // TODO: more error handling?
        }
    }

    // End call!
    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        if (action.callUUID == id) {
            delegate?.callEnded()
            id = nil
        }
        action.fulfill()
    }

    // Mute & unmute
    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        do {
            try delegate?.callMuted(action.isMuted)
            action.fulfill()
        } catch {
            Self.logger.error("Call mute failed: \(error, privacy: .public)")
            action.fail()
        }
    }

    func providerDidReset(_ provider: CXProvider) {
        
    }
}