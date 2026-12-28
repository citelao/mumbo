import Observation
import AVFoundation

/// Opens a session. Tests swap in a fake one.
typealias OpenSession = (ServerLogin, any SessionListener) async throws -> any SessionProtocol

/// One connection to a server, and what's on it.
@MainActor @Observable
final class ServerConnection {
    let serverName: String
    private(set) var users: [User] = []
    private(set) var channels: [Channel] = []

    /// Why the connection ended, once it has.
    private(set) var endReason: String?

    /// `nil` only while opening.
    private var session: (any SessionProtocol)?
    private var voicePlayer: VoicePlayer?
    
    private init(serverName: String) {
        self.serverName = serverName
    }

    static func open(_ login: ServerLogin, with openSession: OpenSession) async throws -> ServerConnection {
        let connection = ServerConnection(serverName: login.server)
        connection.session = try await openSession(login, Listener(connection))
        // The server can drop us before we get here.
        if let reason = connection.endReason { throw SessionError.Failed(reason: reason) }
        connection.refresh()
        
        connection.voicePlayer = VoicePlayer(nextAudio: {
            return try connection.nextAudioFloat()
        })
        try connection.voicePlayer?.start()

        return connection
    }
    
    private func nextAudioFloat() throws -> [Float]? {
        let samples = try session?.nextAudio()
        guard samples != nil else { return nil }

        // samples is an array of i16, but we need -1.0 to 1.0 floats for AVAudioPCMBuffer
        let floatSamples = samples!.map { Float($0) / 32768.0 }
        
        return floatSamples
    }

    func disconnect() {
        session?.disconnect()
    }

    fileprivate func refresh() {
        guard let session else { return }
        // TODO: better sorting
        users = session.users().sorted { $0.session < $1.session }
        channels = session.channels().sorted { $0.channelId < $1.channelId }
    }

    fileprivate func ended(reason: String?) {
        endReason = reason ?? "The server closed the connection."
    }
}

func openRealSession(_ login: ServerLogin, listener: any SessionListener) async throws -> any SessionProtocol {
    try await Session.connect(
        server: login.server, port: login.port, password: login.password,
        username: login.username, listener: listener)
}

/// Rust calls this from its own threads, so hop to the main one.
private final class Listener: SessionListener {
    // Weak, or Rust would keep the connection alive after we let go of it.
    private weak let connection: ServerConnection?

    init(_ connection: ServerConnection) {
        self.connection = connection
    }

    func changed() {
        Task { @MainActor [connection] in connection?.refresh() }
    }

    func ended(reason: String?) {
        Task { @MainActor [connection] in connection?.ended(reason: reason) }
    }
}

final class VoicePlayer {
    // Audio session
    private static let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    
    private let queue = DispatchQueue(label: "VoicePlayer")
    private var isStopped = false
    
    private let nextAudio: () throws -> [Float]?
    
    init(nextAudio: @escaping () throws -> [Float]?) {
        self.nextAudio = nextAudio
    }
    
    func start() throws {
        // Set up the audio.
        // TODO: more options?
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker])
        try session.setActive(true)

        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: Self.format)
        try engine.start()
        player.play()
        
        // Enqueue 40ms of audio
        // TODO: can we reduce this latency?
        queue.async {
            for _ in 0..<4 {
                self.queueNext()
            }
        }
    }
    
    /// Stop playback. Cannot be restarted.
    func stop() {
        queue.sync {
            isStopped = true
        }
        player.stop()
        engine.stop()
    }
    
    private func queueNext() {
        guard !isStopped else { return }
        
        do {
            let samples = try self.nextAudio()
            if (samples == nil) {
                return
            }

            let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(samples!.count))!
            buffer.frameLength = buffer.frameCapacity
            buffer.floatChannelData![0].update(from: samples!, count: samples!.count)
            
            // TODO: does this dry up if we have errors?
            player.scheduleBuffer(buffer) {
                // On completion: schedule queueNext
                self.queue.async { self.queueNext() }
            }
        } catch {
            print("Error fetching next audio: \(error)")
            return
        }
    }
}
