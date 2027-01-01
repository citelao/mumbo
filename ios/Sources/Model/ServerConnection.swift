import Observation
import AVFoundation
import os

/// Opens a session. Tests swap in a fake one.
typealias OpenSession = (ServerLogin, any SessionListener) async throws -> any SessionProtocol

/// Makes the player for a session's voices. Tests swap in a fake one.
typealias MakePlayer = (
    any SessionProtocol, _ onError: @escaping (any Error) -> Void, _ onOutputChange: @escaping () -> Void
) -> any Player

protocol Player {
    func start() throws
    func stop()
    func play(_ sound: Sound)

    /// Plays one last sound, then stops.
    @MainActor func finish(playing sound: Sound) async
}

/// Short sounds to play over the voices.
enum Sound: String, CaseIterable {
    case join = "sound_join"
    case leave = "sound_leave"

    var url: URL { Bundle.main.url(forResource: rawValue, withExtension: "mp3")! }

    func buffer() throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return buffer
    }
}

/// One connection to a server, and what's on it.
@MainActor @Observable
final class ServerConnection {
    private static let logger = Logger(category: "ServerConnection")

    let serverName: String
    private(set) var users: [User] = []
    private(set) var channels: [Channel] = []
    private(set) var messages: [Message] = []
    private var readMessageCount = 0

    /// Our own messages don't count.
    var hasUnreadMessages: Bool {
        messages.dropFirst(readMessageCount).contains { $0.sender.user?.isMe != true }
    }

    /// What we asked for; the server may not have confirmed it yet.
    private(set) var isSelfMuted: Bool = false
    private(set) var isSelfDeafened: Bool = false

    /// Why the connection ended, once it has.
    private(set) var endReason: String?

    /// Whether the call ended normally, as when we tap End on the system's call screen.
    private(set) var hasHungUp = false

    /// `nil` only while opening.
    private var session: (any SessionProtocol)?
    private let makePlayer: MakePlayer
    private var voicePlayer: (any Player)?
    private var hasHadCallAudio = false

    /// These are set once we've started leaving.
    private var leaveSound: Task<Void, Never>?
    private var leaving: Task<Void, Never>?

    private var systemCall: SystemCall?

    private init(serverName: String,
        systemCall: SystemCall?,
        makePlayer: @escaping MakePlayer) {
        self.serverName = serverName
        self.systemCall = systemCall
        self.makePlayer = makePlayer
    }

    static func open(
        _ login: ServerLogin, with openSession: OpenSession, makePlayer: @escaping MakePlayer, systemCall: SystemCall,
        canSpeak: Bool
    ) async throws -> ServerConnection {
        let connection = ServerConnection(serverName: login.server, systemCall: systemCall, makePlayer: makePlayer)
        do {
            let session = try await openSession(login, Listener(connection))
            connection.session = session
            // The server can drop us before we get here.
            if let reason = connection.endReason { throw SessionError.Failed(reason: reason) }
            // We joined muted (before testing mic), but if we have mic access, unmute.
            if canSpeak { try session.setSelfMute(mute: false) }
            connection.refresh()
            connection.readNewMessages() // the server may have a welcome message
            connection.markMessagesRead() // which is the same every time we join, so it isn't news

            // This will start a call, and our delegate will handle creating the audio player.
            systemCall.delegate = connection
            try await systemCall.start(serverName: login.server)
            // Or while the call was starting.
            if let reason = connection.endReason { throw SessionError.Failed(reason: reason) }
            connection.refresh() // we may join muted, which the call should show
        } catch {
            await connection.disconnect().value // or we'd stay on the server
            throw error
        }
        return connection
    }

    func toggleMute() {
        do {
            try session?.setSelfMute(mute: !isSelfMuted)
        } catch {
            Self.logger.error("Couldn't change mute: \(error, privacy: .public)")
        }
        refresh() // rather than wait for the server to confirm
    }

    func toggleDeafen() {
        do {
            try session?.setSelfDeaf(deafened: !isSelfDeafened)
        } catch {
            Self.logger.error("Couldn't change deafen: \(error, privacy: .public)")
        }
        refresh()
    }

    /// Sends to the channel we're in. The message joins `messages` once it's on its way.
    func sendMessage(_ text: String) throws {
        try openSession.sendMessage(html: xhtml(fromPlainText: text))
    }

    /// Can take a few seconds, to shrink it.
    func sendImage(_ data: Data) async throws {
        try await openSession.sendImage(data: data)
    }

    func markMessagesRead() {
        readMessageCount = messages.count
    }

    private var openSession: any SessionProtocol {
        get throws {
            guard let session else { throw SessionError.Failed(reason: "Not connected yet") }
            return session
        }
    }

    /// Leaves the server right away, then plays a sound and ends the call. Wait for the result before
    /// starting another call.
    @discardableResult
    func disconnect() -> Task<Void, Never> {
        if let leaving { return leaving }

        session?.disconnect()
        let leaveSound = Task { [voicePlayer] () -> Void in
            await voicePlayer?.finish(playing: .leave)
        }
        let leaving = Task { [systemCall] in
            await leaveSound.value
            await systemCall?.end()
        }
        self.leaveSound = leaveSound
        self.leaving = leaving
        return leaving
    }

    private func startPlayer() {
        guard let mumbleSession = self.session, leaving == nil else { return }

        voicePlayer?.stop() // we start again after a phone call, or when headphones come or go
        let player = makePlayer(
            mumbleSession,
            { [weak self] error in
                Task { @MainActor in self?.ended(reason: "Couldn't play voices: \(error.displayMessage)") }
            },
            { [weak self] in
                Task { @MainActor in
                    Self.logger.info("The sound output changed, so starting again")
                    self?.startPlayer()
                }
            })
        self.voicePlayer = player
        do {
            try player.start()
        } catch {
            ended(reason: "Couldn't play voices: \(error.displayMessage)")
        }
    }

    fileprivate func play(_ sound: Sound) {
        guard leaving == nil else { return }
        voicePlayer?.play(sound)
    }

    fileprivate func refresh() {
        guard let session else { return }
        isSelfMuted = session.isSelfMuted()
        isSelfDeafened = session.isSelfDeafened()
        systemCall?.setMuted(isSelfMuted)

        // TODO: better sorting
        var users = session.users().sorted { $0.session < $1.session }

        // TODO: centralize these optimistic updates for all UI in mumbo-core.
        if let me = users.firstIndex(where: \.isMe) {
            users[me].selfMute = isSelfMuted
            users[me].selfDeaf = isSelfDeafened
        }
        self.users = users
        channels = session.channels().sorted { $0.channelId < $1.channelId }
    }

    fileprivate func readNewMessages() {
        guard let session else { return }
        messages += session.messagesAfter(count: UInt32(messages.count))
    }

    fileprivate func ended(reason: String?) {
        // Keep the first reason: disconnecting ourselves ends up here too.
        endReason = endReason ?? reason ?? "The server closed the connection."
        disconnect()
    }
}

extension ServerConnection : SystemCallDelegate {
    func callStarted() throws {
        // Before the call starts, we configure the audio session for voice chat.
        // TODO: more options?
        let session = AVAudioSession.sharedInstance()
        // TODO: `.defaultToSpeaker` seems to leave the call screen's speaker button stuck on, but
        // it's the only way we've found to reliably start on the speaker.
        // `.voiceChat` should already allow Bluetooth, but AirPods only worked once we asked for it.
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP, .defaultToSpeaker])
    }

    func callAudioStarted(session: AVAudioSession) {
        startPlayer()

        // The audio also starts again after a phone call, but we only joined once.
        if !hasHadCallAudio {
            hasHadCallAudio = true
            play(.join)
        }
    }

    func callMuted(_ muted: Bool) throws {
        guard muted != isSelfMuted else { return } // don't double-call
        try session?.setSelfMute(mute: muted)
        refresh()
    }

    func callEnded(reason: String?) async {
        // iOS doesn't say why it ends a call, so we can't tell a hang-up from a failure. But without any
        // audio we never really joined, so say that much, whoever ended it.
        let reason = reason ?? (hasHadCallAudio ? nil : "Call failed to start. Try joining again.")
        if leaving == nil, let reason {
            ended(reason: reason)
        } else if endReason == nil {
            hasHungUp = true // otherwise we were dropped, and should say why
        }
        disconnect()
        await leaveSound?.value
    }
}

func openRealSession(_ login: ServerLogin, listener: any SessionListener) async throws -> any SessionProtocol {
    try await Session.connect(
        server: login.server, port: login.port, password: login.password,
        username: login.username, listener: listener)
}

func makeRealPlayer(
    _ session: any SessionProtocol, onError: @escaping (any Error) -> Void, onOutputChange: @escaping () -> Void
) -> any Player {
    // Without permission, using the microphone would stop us playing too.
    let microphone = AVAudioApplication.shared.recordPermission == .granted ? makeMicrophone(session) : nil
    return VoicePlayer(
        nextAudio: { try session.nextAudio() }, microphone: microphone, onError: onError,
        onOutputChange: onOutputChange)
}

private func makeMicrophone(_ session: any SessionProtocol) -> Microphone {
    let logger = Logger(category: "Microphone")
    var hasFailed = false // only used on the microphone's queue
    return Microphone { samples in
        guard !hasFailed else { return }
        do {
            try session.sendAudio(samples: samples)
        } catch {
            // Usually because we've been disconnected, which the listener hears about too.
            logger.error("Stopped sending our voice: \(error, privacy: .public)")
            hasFailed = true
        }
    }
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

    func userJoined() {
        Task { @MainActor [connection] in connection?.play(.join) }
    }

    func userLeft() {
        Task { @MainActor [connection] in connection?.play(.leave) }
    }

    func messagesReceived() {
        Task { @MainActor [connection] in connection?.readNewMessages() }
    }

    func ended(reason: String?) {
        Task { @MainActor [connection] in connection?.ended(reason: reason) }
    }
}

/// Plays whatever `nextAudio` returns, asking for more as each piece finishes. Runs the microphone too,
/// if given one.
final class VoicePlayer: Player {
    private static let logger = Logger(category: "VoicePlayer")

    // Audio session
    private static let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    static let soundFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    let engine = AVAudioEngine() // tests use these
    let player = AVAudioPlayerNode()
    private let soundPlayer = AVAudioPlayerNode()

    let queue = DispatchQueue(label: "VoicePlayer") // tests wait for it
    private var isStopped = false // only used on `queue`
    private(set) var isPlayingSound = false // only used on `queue`

    private let nextAudio: () throws -> [Int16]?
    private let microphone: Microphone?
    private let onError: (any Error) -> Void
    private let onOutputChange: () -> Void

    // Observer for AVAudioEngineConfigurationChange.
    private var observer: (any NSObjectProtocol)?

    /// These are called on background threads.
    ///
    /// `nextAudio` should return `nil` when there's no more.
    /// `onError` is called at most once, and nothing plays after it.
    /// `onOutputChange` means playback has stopped, e.g. because headphones were unplugged. The
    /// caller should start a new player.
    init(
        nextAudio: @escaping () throws -> [Int16]?, microphone: Microphone? = nil,
        onError: @escaping (any Error) -> Void, onOutputChange: @escaping () -> Void
    ) {
        self.nextAudio = nextAudio
        self.microphone = microphone
        self.onError = onError
        self.onOutputChange = onOutputChange
    }

    func start() throws {
        // The AVAudioSession is set up on call start.
        try microphone?.attach(to: engine)
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: Self.format)
        engine.attach(soundPlayer)
        engine.connect(soundPlayer, to: engine.mainMixerNode, format: Self.soundFormat)
        try engine.start()
        player.play()
        soundPlayer.play() // silent until we give it a sound

        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [onOutputChange] _ in
            onOutputChange()
        }

        // Enqueue 40ms of audio
        // TODO: can we reduce this latency?
        queue.sync {
            for _ in 0..<4 {
                self.queueNext()
            }
        }
    }

    /// Stop playback. Cannot be restarted.
    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil

        queue.sync {
            isStopped = true
        }
        player.stop()
        soundPlayer.stop()
        engine.stop()
    }

    /// Skips the sound if another is playing, so lots of people joining at once don't pile up.
    func play(_ sound: Sound) {
        queue.async { [self] in
            guard !isStopped, !isPlayingSound else { return }
            do {
                let buffer = try sound.buffer()
                isPlayingSound = true
                // Done through `queue`, since soundPlayer.stop() waits for this callback too.
                soundPlayer.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self, queue] _ in
                    queue.async { self?.isPlayingSound = false }
                }
            } catch {
                Self.logger.error("Couldn't play \(sound.rawValue, privacy: .public): \(error, privacy: .public)")
            }
        }
    }

    @MainActor func finish(playing sound: Sound) async {
        queue.sync { isStopped = true } // no more voices
        if engine.isRunning {
            do {
                let buffer = try sound.buffer()
                queue.sync { soundPlayer.scheduleBuffer(buffer, at: nil, options: .interrupts) }

                // Wait for a fixed time rather than for the sound to finish, as it never would if iOS
                // turned the audio off. Bluetooth can take a while to play what we give it.
                let length = Double(buffer.frameLength) / buffer.format.sampleRate
                try await Task.sleep(for: .seconds(length + AVAudioSession.sharedInstance().outputLatency + 0.05))
            } catch {
                Self.logger.error("Couldn't play \(sound.rawValue, privacy: .public): \(error, privacy: .public)")
            }
        }
        stop()
    }

    private func queueNext() {
        guard !isStopped else { return }

        do {
            guard let samples = try nextAudio() else { return }

            // On completion: schedule queueNext. Done through a queue, since player.stop() waits for these callbacks to complete.
            //
            // Weak, or playing would keep us alive after everyone else lets go.
            player.scheduleBuffer(Self.buffer(samples)) { [weak self, queue] in
                queue.async { self?.queueNext() }
            }
        } catch {
            Self.logger.error("Stopped playing voices: \(error, privacy: .public)")
            isStopped = true
            onError(error)
        }
    }

    static func buffer(_ samples: [Int16]) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = buffer.frameCapacity
        // AVAudioEngine wants floats from -1.0 to 1.0.
        buffer.floatChannelData![0].update(from: samples.map { Float($0) / 32768.0 }, count: samples.count)
        return buffer
    }
}
