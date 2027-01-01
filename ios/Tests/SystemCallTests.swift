import AVFoundation
import CallKit
import Testing
@testable import Mumbo

/// The app and the system's call screen, which should always agree. iOS is faked; the rest is real.
@MainActor
struct SystemCallTests {
    let server = FakeServer()
    let phone = FakePhone()
    let model: ServerModel

    init() {
        server.session.fakeUsers = [user(1, isMe: true), user(2)]
        model = ServerModel(
            recentServers: .empty(), openSession: server.open, makePlayer: server.makePlayer,
            systemCall: phone.systemCall, askForMicrophone: server.askForMicrophone)
    }

    /// Whether we've left completely: the server, the call and the sound.
    private var hasLeft: Bool {
        server.session.isDisconnected && phone.call == nil && !server.isPlaying
    }

    // MARK: The sound when we leave

    enum WayToLeave: CaseIterable { case disconnecting, tappingEnd, beingDropped }

    private func leave(by leaving: WayToLeave) async {
        switch leaving {
        case .disconnecting: model.disconnect()
        case .tappingEnd: await phone.tapEnd()
        case .beingDropped: server.listeners[0].ended(reason: "Kicked")
        }
        await deliverEvents()
    }

    /// iOS turns the audio off when the call ends, but nobody should hear us in the meantime.
    @Test(arguments: WayToLeave.allCases)
    func leavingPlaysASoundBeforeEndingTheCall(leaving: WayToLeave) async {
        let sound = AsyncStream.makeStream(of: Void.self)
        server.finishPlaying = { for await _ in sound.stream {} }
        await model.join(login)

        await leave(by: leaving)
        #expect(server.session.isDisconnected)
        #expect(server.players.map(\.sounds) == [[.join, .leave]])
        #expect(server.isPlaying)
        if leaving == .tappingEnd {
            #expect(phone.endTap?.isFulfilled == false)
        } else {
            #expect(phone.call != nil)
        }

        sound.continuation.finish()
        await deliverEvents()
        #expect(hasLeft)
        #expect(phone.endTap?.isFulfilled != false)
        #expect(server.players.map(\.sounds) == [[.join, .leave]]) // not again
    }

    /// iOS only allows us one call.
    @Test(arguments: WayToLeave.allCases)
    func rejoiningWaitsForTheLastCallToEnd(leaving: WayToLeave) async {
        let sound = AsyncStream.makeStream(of: Void.self)
        server.finishPlaying = { for await _ in sound.stream {} }
        await model.join(login)
        await leave(by: leaving)
        if leaving == .beingDropped { model.wasDropped = false } // dismiss the alert

        server.session = FakeSession()
        let joining = Task { await model.join(login) }
        await deliverEvents()
        #expect(server.logins.count == 1)

        sound.continuation.finish()
        await joining.value
        #expect(server.logins.count == 2)
        #expect(server.players.map(\.isPlaying) == [false, true])
        #expect(phone.call?.isConnected == true)
    }

    // MARK: Phone calls

    @Test func aPhoneCallPausesThisOneUntilWeResume() async {
        await model.join(login)
        #expect(phone.call?.canBeHeld == true)

        await phone.answerPhoneCall()
        #expect(model.connection?.isOnHold == true)
        #expect(!server.isPlaying)
        #expect(!server.session.isDisconnected)

        model.connection?.resume()
        await deliverEvents()
        #expect(model.connection?.isOnHold == false)
        #expect(server.players.map(\.isPlaying) == [false, true])
        #expect(server.players.map(\.sounds) == [[.join], []])
        #expect(server.session.skips == 2) // or we'd hear what we missed
    }

    /// iOS gave the audio to the phone call, so playing would fail and make us leave.
    @Test func headphonesComingDuringAPhoneCallPlaysNothing() async {
        await model.join(login)
        await phone.answerPhoneCall()
        server.players[0].onOutputChange()
        await deliverEvents()
        #expect(server.players.count == 1)
        #expect(model.connection?.isOnHold == true)
    }

    @Test func canLeaveDuringAPhoneCall() async {
        await model.join(login)
        await phone.answerPhoneCall()
        model.disconnect()
        await deliverEvents()
        #expect(hasLeft)
    }

    // MARK: Without a microphone

    @Test func unmutingWithoutAMicrophoneExplainsAndStaysMuted() async {
        server.canSpeak = false
        await model.join(login)
        #expect(model.connection?.needsMicrophone == false)

        model.connection?.toggleMute()
        await deliverEvents()
        #expect(model.connection?.needsMicrophone == true)
        #expect(server.session.mutes.isEmpty)
        expectMuted(true)
    }

    @Test func unmutingFromTheCallScreenWithoutAMicrophoneExplainsToo() async {
        server.canSpeak = false
        await model.join(login)
        await phone.tapMute(false)
        #expect(model.connection?.needsMicrophone == true)
        #expect(server.session.mutes.isEmpty)
        #expect(model.connection?.isSelfMuted == true)
        #expect(phone.muteTap?.hasFailed == true) // so iOS puts its button back
    }

    @Test func canStillDeafenWithoutAMicrophone() async {
        server.canSpeak = false
        await model.join(login)
        model.connection?.toggleDeafen()
        model.connection?.toggleDeafen()
        #expect(model.connection?.isSelfDeafened == false)
        #expect(model.connection?.needsMicrophone == false)
        expectMuted(true)
    }

    // MARK: Starting

    @Test func joiningStartsACall() async {
        await model.join(login)
        #expect(phone.call?.name == "example.com")
        #expect(phone.call?.isConnected == true)
    }

    @Test func waitsForIOSToTurnTheAudioOn() async {
        phone.activatesAudio = false
        await model.join(login)
        #expect(!server.isPlaying)

        await phone.activateAudio()
        #expect(server.players.map(\.isPlaying) == [true])
    }

    @Test func failingToConnectDoesNotStartACall() async {
        server.duringConnect = { _ in throw SessionError.Rejected(reason: "Wrong password") }
        await model.join(login)
        #expect(phone.requests.isEmpty)
    }

    /// As it does if `voip` is missing from the background modes.
    @Test func beingRefusedACallFailsTheConnection() async {
        phone.onRequest = { _ in throw CXErrorCodeRequestTransactionError(.unentitled) }
        await model.join(login)
        #expect(model.state.failureMessage != nil)
        #expect(hasLeft)

        phone.onRequest = { _ in }
        await model.join(login)
        #expect(model.connection != nil)
        #expect(phone.call?.isConnected == true)
    }

    /// Can't tell whether the call screen can turn it off; only a real iPhone can.
    @Test func startsOnTheSpeaker() async {
        await model.join(login)
        let audio = AVAudioSession.sharedInstance()
        #expect(audio.category == .playAndRecord)
        #expect(audio.mode == .voiceChat)
        #expect(audio.categoryOptions.contains(.defaultToSpeaker))
    }

    @Test func beingDroppedWhileTheCallStartsLeavesNothingRunning() async {
        phone.onRequest = { [server] action in
            if action is CXStartCallAction { server.listeners[0].ended(reason: "Kicked") }
        }
        await model.join(login)
        #expect(model.shownReason == "Kicked")
        #expect(hasLeft)
    }

    // MARK: Ending

    @Test func disconnectingEndsTheCall() async {
        await model.join(login)
        model.disconnect()
        #expect(model.connection == nil) // without waiting for iOS
        #expect(server.session.isDisconnected)

        await deliverEvents()
        #expect(hasLeft)
    }

    @Test func endingFromTheCallScreenLeavesTheServer() async {
        await model.join(login)
        await phone.tapEnd()
        #expect(hasLeft)
    }

    @Test func endingFromTheCallScreenReturnsToTheMenu() async {
        await model.join(login)
        await phone.tapEnd()
        server.listeners[0].ended(reason: nil) // as Rust does once we disconnect
        await deliverEvents()

        #expect(model.connection == nil)
        #expect(!model.wasDropped) // we chose to
    }

    /// The call is already ending, so asking again would only fail.
    @Test func endingFromTheCallScreenDoesNotAskToEndItAgain() async {
        await model.join(login)
        await phone.tapEnd()
        let asksToEnd = phone.requests.filter { $0 is CXEndCallAction }
        #expect(asksToEnd.isEmpty)
    }

    @Test func beingDroppedEndsTheCall() async {
        await model.join(login)
        server.listeners[0].ended(reason: "Kicked")
        await deliverEvents()
        #expect(hasLeft)
        #expect(model.wasDropped)
    }

    @Test func iOSForgettingTheCallLeavesTheServer() async {
        await model.join(login)
        await phone.reset()
        #expect(hasLeft)
    }

    /// Or iOS would show a call that we've left.
    @Test func leavesEvenIfIOSRefusesToEndTheCall() async {
        await model.join(login)
        phone.onRequest = { _ in throw CXErrorCodeRequestTransactionError(.unknown) }
        model.disconnect()
        await deliverEvents()
        #expect(hasLeft)
    }

    enum Leaving: CaseIterable { case disconnecting, tappingEnd, beingDropped, justConnectingElsewhere }

    @Test(arguments: Leaving.allCases)
    func canJoinAgain(after leaving: Leaving) async {
        await model.join(login)
        let old = (session: server.session, call: phone.call)

        switch leaving {
        case .disconnecting: model.disconnect()
        case .tappingEnd: await phone.tapEnd()
        case .beingDropped:
            server.listeners[0].ended(reason: "Kicked")
            await deliverEvents()
        case .justConnectingElsewhere: break
        }
        server.session = FakeSession()
        await model.join(login)

        #expect(old.session.isDisconnected)
        #expect(!server.session.isDisconnected)
        #expect(phone.call?.isConnected == true)
        #expect(phone.call?.id != old.call?.id)
        #expect(server.players.map(\.isPlaying) == [false, true])
    }

    @Test func anOldCallEndingLateDoesNotEndTheNewOne() async throws {
        await model.join(login)
        let old = try #require(phone.call?.id)
        model.disconnect()
        server.session = FakeSession()
        await model.join(login)

        await phone.finishEnding(old)
        #expect(!server.session.isDisconnected)
        #expect(server.players.last?.isPlaying == true)

        // The new call can still be ended.
        model.disconnect()
        await deliverEvents()
        #expect(phone.call == nil)
    }

    // MARK: Audio coming and going

    @Test func playsAgainAfterAPhoneCall() async {
        await model.join(login)
        await phone.activateAudio()
        #expect(server.players.map(\.isPlaying) == [false, true]) // not both at once
    }

    @Test func playsAgainWhenHeadphonesComeOrGo() async {
        await model.join(login)
        server.players[0].onOutputChange()
        await deliverEvents()
        #expect(server.players.map(\.isPlaying) == [false, true])

        server.players.last?.onOutputChange()
        await deliverEvents()
        #expect(server.players.map(\.isPlaying) == [false, false, true])
        #expect(!server.session.isDisconnected)
        #expect(phone.requests.count == 1) // still the same call
    }

    @Test func failingToPlayAgainLeavesTheServerAndSaysWhy() async {
        await model.join(login)
        server.startPlaying = { throw SessionError.Failed(reason: "No speaker") }
        server.players[0].onOutputChange()
        await deliverEvents()
        #expect(model.shownReason == "Couldn't play voices: No speaker")
        #expect(hasLeft)
    }

    @Test func headphonesGoingAsWeDisconnectPlaysNothing() async {
        await model.join(login)
        server.players[0].onOutputChange()
        model.disconnect() // before we've handled that
        await deliverEvents()
        #expect(server.players.count == 1)
        #expect(hasLeft)
    }

    @Test func audioTurningOnAfterBeingDroppedPlaysNothing() async {
        phone.activatesAudio = false
        await model.join(login)
        server.listeners[0].ended(reason: "Kicked")
        await deliverEvents()

        await phone.activateAudio()
        #expect(!server.isPlaying)
    }

    // MARK: Mute

    /// Checks that our button, our row, the call screen and Rust all say the same.
    private func expectMuted(_ muted: Bool, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(server.session.isSelfMuted() == muted, "Rust", sourceLocation: sourceLocation)
        #expect(model.connection?.isSelfMuted == muted, "our button", sourceLocation: sourceLocation)
        #expect(model.connection?.users.first?.selfMute == muted, "our row", sourceLocation: sourceLocation)
        #expect(phone.call?.isMuted == muted, "the call screen", sourceLocation: sourceLocation)
    }

    @Test func joinsUnmuted() async {
        await model.join(login)
        expectMuted(false)
    }

    @Test func joinsMutedWithoutAMicrophone() async {
        server.canSpeak = false
        await model.join(login)
        expectMuted(true)
    }

    @Test func mutingInTheAppShowsOnTheCallScreen() async {
        await model.join(login)
        model.connection?.toggleMute()
        await deliverEvents()
        expectMuted(true)

        model.connection?.toggleMute()
        await deliverEvents()
        expectMuted(false)
    }

    @Test func mutingOnTheCallScreenShowsInTheApp() async {
        await model.join(login)
        await phone.tapMute(true)
        expectMuted(true)

        await phone.tapMute(false)
        expectMuted(false)
    }

    /// The app's button used to do the opposite of the call screen's after mixing them.
    @Test func mixingBothMuteButtonsStaysInSync() async {
        await model.join(login)
        await phone.tapMute(true)
        model.connection?.toggleMute()
        await deliverEvents()
        expectMuted(false)

        await phone.tapMute(true)
        expectMuted(true)
    }

    @Test(arguments: 2...5)
    func everyTapCountsWhenSpammingMute(taps: Int) async {
        await model.join(login)
        for _ in 0..<taps { model.connection?.toggleMute() }
        await deliverEvents()
        expectMuted(!taps.isMultiple(of: 2))
        #expect(phone.requests.count <= 1 + taps) // the start, then no back and forth
    }

    /// iOS repeats our requests back to us, by which time we may have muted again.
    @Test func onlyARealTapUnmutesUs() async {
        await model.join(login)
        model.connection?.toggleMute()
        await deliverEvents()

        model.connection?.toggleMute()
        model.connection?.toggleMute()
        await deliverEvents()
        #expect(server.session.mutes == [false, true, false, true]) // unmuted by joining
        expectMuted(true)

        await phone.tapMute(false)
        #expect(server.session.mutes == [false, true, false, true, false])
        expectMuted(false)
    }

    @Test func canMuteEvenIfIOSRefuses() async {
        await model.join(login)
        phone.onRequest = { _ in throw CXErrorCodeRequestTransactionError(.unknown) }
        model.connection?.toggleMute()
        await deliverEvents()
        #expect(server.session.isSelfMuted())
        #expect(model.connection?.isSelfMuted == true)
    }

    @Test func deafeningShowsAsMutedOnTheCallScreen() async {
        await model.join(login)
        model.connection?.toggleDeafen()
        await deliverEvents()
        expectMuted(true)

        model.connection?.toggleDeafen()
        await deliverEvents()
        expectMuted(false)
    }

    /// Unmuting undeafens, so obeying an old unmute would too.
    @Test(arguments: 2...5)
    func everyTapCountsWhenSpammingDeafen(taps: Int) async {
        await model.join(login)
        for _ in 0..<taps { model.connection?.toggleDeafen() }
        await deliverEvents()

        let isDeafened = !taps.isMultiple(of: 2)
        #expect(server.session.isSelfDeafened() == isDeafened)
        #expect(model.connection?.isSelfDeafened == isDeafened)
        expectMuted(isDeafened)
    }

    @Test func undeafeningKeepsTheMuteFromBefore() async {
        await model.join(login)
        await phone.tapMute(true)
        model.connection?.toggleDeafen()
        await deliverEvents()
        model.connection?.toggleDeafen()
        await deliverEvents()

        #expect(model.connection?.isSelfDeafened == false)
        expectMuted(true)
    }

    @Test func unmutingOnTheCallScreenAlsoUndeafens() async {
        await model.join(login)
        model.connection?.toggleDeafen()
        await deliverEvents()
        await phone.tapMute(false)

        #expect(model.connection?.isSelfDeafened == false)
        expectMuted(false)
    }

    /// Unmuting on the call screen couldn't undo it.
    @Test func theServerMutingUsDoesNotMuteTheCallScreen() async {
        await model.join(login)
        server.session.fakeUsers[0].mute = true
        server.listeners[0].changed()
        await deliverEvents()

        #expect(model.connection?.users.first?.isMuted == true)
        #expect(model.connection?.isSelfMuted == false)
        #expect(phone.call?.isMuted == false)
    }
}

/// On its own, for what the app can't easily cause.
@MainActor
struct SystemCallFailureTests {
    let phone = FakePhone()

    /// iOS has already accepted the call by then, so `start` can't throw.
    @Test func failingToPrepareTheAudioEndsTheCall() async throws {
        let delegate = FakeDelegate()
        delegate.startError = SessionError.Failed(reason: "Bad audio")
        phone.systemCall.delegate = delegate
        try await phone.systemCall.start(serverName: "example.com")
        await deliverEvents()

        #expect(delegate.ends == 1)
        #expect(phone.call?.isConnected != true)
    }

    @Test func thereIsNothingToEndBeforeACall() async {
        await phone.systemCall.end()
        await deliverEvents()
        #expect(phone.requests.isEmpty)
    }
}

@MainActor
private final class FakeDelegate: SystemCallDelegate {
    var startError: (any Error)?
    private(set) var ends = 0

    func callStarted() throws { if let startError { throw startError } }
    func callAudioStarted(session: AVAudioSession) {}
    func callAudioStopped() {}
    func callHeld(_ held: Bool) {}
    func callMuted(_ muted: Bool) throws {}
    func callEnded() { ends += 1 }
}
