mod chat;

use std::{collections::HashMap, io::Error, sync::{Arc, Mutex}, time::Duration};

use chat::{ChatLog, Message};
use mumble_messages::{MessageLimits, prepare_text_message};
use mumbo_core::{mic::MicInput, mixer::Mixer};
use mumbo_sdk::{client::{Connection, ConnectionOptions, MumbleClient, MumbleConnectionError}, state::{self, MumbleEvent}};
use tokio::sync::{oneshot, watch};

uniffi::setup_scaffolding!();

// TODO: merge with actual types from SDK.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct User {
    pub session: u32,
    pub name: String,
    pub channel_id: u32,

    // Useful internal state
    #[uniffi(default=false)]
    pub mute: bool,

    #[uniffi(default=false)]
    pub deaf: bool,

    /// Not allowed to speak in this channel.
    #[uniffi(default=false)]
    pub suppress: bool,

    #[uniffi(default=false)]
    pub self_mute: bool,

    #[uniffi(default=false)]
    pub self_deaf: bool,

    #[uniffi(default=false)]
    pub priority_speaker: bool,

    #[uniffi(default=false)]
    pub recording: bool,

    // Additional fields
    #[uniffi(default=false)]
    pub is_me: bool,

    #[uniffi(default=false)]
    pub is_speaking: bool,

}

impl From<state::User> for User {
    fn from(user: state::User) -> Self {
        // Name every field (no `..`), so this stops compiling when the SDK adds one.
        let state::User {
            session,
            name,
            channel_id,
            mute,
            deaf,
            suppress,
            self_mute,
            self_deaf,
            priority_speaker,
            recording,
            is_me,
            is_speaking,
        } = user;
        Self {
            session,
            name,
            channel_id,
            mute,
            deaf,
            suppress,
            self_mute,
            self_deaf,
            priority_speaker,
            recording,
            is_me,
            is_speaking,
        }
    }
}

// TODO: merge with actual types from SDK.
#[derive(uniffi::Record)]
pub struct Channel {
    pub channel_id: u32,
    pub parent: Option<u32>,
    pub name: String,
    pub description: String,

    #[uniffi(default=false)]
    pub is_enter_restricted: bool,

    #[uniffi(default=true)]
    pub can_enter: bool,
}

impl From<state::Channel> for Channel {
    fn from(channel: state::Channel) -> Self {
        // Name every field (no `..`), so this stops compiling when the SDK adds one.
        let state::Channel {
            channel_id,
            parent,
            name,
            description,
            is_enter_restricted,
            can_enter,
        } = channel;
        Self {
            channel_id,
            parent,
            name,
            description,
            is_enter_restricted,
            can_enter,
        }
    }
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum SessionError {
    /// The server refused us, e.g. a wrong password or a name in use.
    #[error("{reason}")]
    Rejected { reason: String },
    /// A generic failure, e.g. network error.
    #[error("{reason}")]
    Failed { reason: String },
    // TODO: better errors
}

impl From<MumbleConnectionError> for SessionError {
    fn from(error: MumbleConnectionError) -> Self {
        let reason = error.to_string();
        match error {
            MumbleConnectionError::IoError(e) if e.kind() == std::io::ErrorKind::PermissionDenied => {
                Self::Rejected { reason }
            }
            _ => Self::Failed { reason },
        }
    }
}

impl From<Error> for SessionError {
    fn from(error: Error) -> Self {
        let reason = error.to_string();
        match error.kind() {
            std::io::ErrorKind::PermissionDenied => Self::Rejected { reason },
            _ => Self::Failed { reason },
        }
    }
}

/// Covers everything until we've joined: finding the server, reaching it, and logging in.
const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);

/// The SDK would wait for as long as the system does, which can be minutes.
async fn connect_within(limit: Duration, options: ConnectionOptions) -> Result<Connection, SessionError> {
    let server = options.server.clone();
    match tokio::time::timeout(limit, mumbo_sdk::client::connect(options)).await {
        Ok(result) => Ok(result?),
        Err(_) => Err(SessionError::Failed {
            reason: format!("{server} didn't respond. Check the address and port, or try again later."),
        }),
    }
}

/// What a server says about itself, without joining it.
#[derive(uniffi::Record)]
pub struct ServerStats {
    pub users: u32,
    pub max_users: u32,
    pub round_trip_ms: u64,
}

/// Fails if the server doesn't answer within a few seconds.
#[uniffi::export(async_runtime = "tokio")]
pub async fn server_stats(server: String, port: Option<u16>) -> Result<ServerStats, SessionError> {
    let stats = mumbo_sdk::client::get_server_stats(server, port).await?;
    Ok(ServerStats {
        users: stats.user_count,
        max_users: stats.max_user_count,
        round_trip_ms: stats.round_trip_time,
    })
}

/// Event listener for a session.
///
/// Implemented in Swift. Called from a background thread.
#[uniffi::export(with_foreign)]
pub trait SessionListener: Send + Sync {
    /// Users or channels changed; read them again.
    fn changed(&self);

    /// Someone else joined the server. `changed` is called too.
    fn user_joined(&self);

    /// Someone else left the server. `changed` is called too.
    fn user_left(&self);

    /// There are new chat messages; read them. `changed` isn't called for
    /// these, as it's called too often to copy messages each time.
    fn messages_received(&self);

    /// Session ended; reason may be provided.
    fn ended(&self, reason: Option<String>);
}

/// Tells `listener` about anything but chat messages and a disconnection.
fn report(event: &MumbleEvent, listener: &dyn SessionListener) {
    match event {
        MumbleEvent::UserJoined { .. } => listener.user_joined(),
        // We only "leave" when kicked, and then we're disconnected too.
        MumbleEvent::UserLeft { user, .. } if !user.is_me => listener.user_left(),
        _ => {}
    }
    listener.changed();
}

#[derive(uniffi::Object)]
pub struct Session {
    client: MumbleClient,
    mixer: Mutex<Mixer>,
    mic: Mutex<MicInput>,
    chat: Arc<Mutex<ChatLog>>,
}

#[uniffi::export(async_runtime = "tokio")]
impl Session {
    #[uniffi::constructor]
    pub async fn connect(
        server: String,
        port: Option<u16>,
        password: Option<String>,
        username: String,
        listener: Arc<dyn SessionListener>,
    ) -> Result<Self, SessionError> {
        let Connection {client, audio, mut events, debug: _debug } = connect_within(CONNECT_TIMEOUT, ConnectionOptions {
            server,
            port,
            password,
            username: Some(username),
            client_release: Some(format!("mumbo-ios {}", env!("CARGO_PKG_VERSION")))
        }).await?;

        // Muted until the app knows it can use the microphone.
        client.set_self_mute(true)?;
        let mixer = Mutex::new(Mixer::new(
            audio,
            watch::channel(HashMap::new()).1, // no volume adjustments yet
            oneshot::channel().1,             // nothing to play after the call ends
        ));
        // tokio::spawn(async move { while audio.recv().await.is_some() {} });

        let state = client.state();
        let chat = Arc::new(Mutex::new(ChatLog::new(&state.lock().unwrap())));
        let log = chat.clone();
        tokio::spawn(async move {
            let mut reason = None;
            while let Some(event) = events.recv().await {
                match event {
                    MumbleEvent::ChatMessage => {
                        log.lock().unwrap().update(&state.lock().unwrap());
                        listener.messages_received();
                    }
                    MumbleEvent::Disconnected { reason: why } => reason = why,
                    event => report(&event, listener.as_ref()),
                }
            }
            listener.ended(reason);
        });

        Ok(Self {
            client,
            mixer,
            mic: Mutex::new(MicInput::new()?),
            chat,
        })
    }

    /// The next 10 ms of everyone talking (48 kHz, mono), or silence if nobody is.
    ///
    /// Returns a frame of MIX_FRAME_SAMPLES samples, i16s (-32768 to 32767).
    /// `None` once the connection has closed.
    pub fn next_audio(&self) -> Result<Option<Vec<i16>>, SessionError> {
        let mut mixer = self.mixer.lock().unwrap();
        let frame = mixer.next_frame()?;
        Ok(frame.map(|f| f.to_vec()))
    }

    /// Sends the next 10 ms from the microphone (48 kHz, mono, -1.0 to 1.0).
    ///
    /// Call this with silence too: it works out when we're talking, and sends
    /// nothing if we aren't, or if we're muted.
    pub fn send_audio(&self, samples: Vec<f32>) -> Result<(), SessionError> {
        let frame = samples.as_slice().try_into().map_err(Error::other)?;
        if let Some(packet) = self.mic.lock().unwrap().process(frame)? {
            self.client
                .send_audio(&packet.opus_data, packet.frame_counter, packet.is_terminator)?;
        }
        Ok(())
    }

    pub fn users(&self) -> Vec<User> {
        let state = self.client.state();
        let users = state.lock().unwrap().users();
        users.into_iter().map(User::from).collect()
    }

    pub fn channels(&self) -> Vec<Channel> {
        let state = self.client.state();
        let channels = state.lock().unwrap().channels();
        channels.into_iter().map(Channel::from).collect()
    }

    /// Every chat message after the first `count`, oldest first. Messages are
    /// only ever added, so pass how many you have to get the new ones.
    pub fn messages_after(&self, count: u32) -> Vec<Message> {
        self.chat.lock().unwrap().messages_after(count as usize)
    }

    /// Sends `html` to the channel we're in. It must be well-formed XML, e.g.
    /// `<br />`. Fails if it's too long for the server, or we've been
    /// disconnected.
    ///
    /// It's added to our messages once it's on its way. The server can still
    /// refuse it. TODO: say so, once the SDK tells us:
    /// https://github.com/citelao/mumbo-sdk/pull/29
    pub fn send_message(&self, html: String) -> Result<(), SessionError> {
        let limits = MessageLimits::from_state(&self.client.state().lock().unwrap());
        let message = prepare_text_message(&limits, &html).map_err(Error::other)?;
        self.client.send_channel_message(message, None)?;
        Ok(())
    }

    /// Shrinks a picture (PNG, JPEG, GIF or WebP) to fit the server's limit,
    /// then sends it to the channel we were in when you called this. Fails like
    /// `send_message`, or if the picture can't be read or made small enough.
    pub async fn send_image(&self, data: Vec<u8>) -> Result<(), SessionError> {
        let (limits, channel) = {
            let state = self.client.state();
            let state = state.lock().unwrap();
            let me = state.current_user().ok_or(MumbleConnectionError::Disconnected)?;
            (MessageLimits::from_state(&state), me.channel_id)
        };
        // Shrinking can take seconds, so it gets a thread of its own.
        let message = tokio::task::spawn_blocking(move || chat::prepare_photo(limits, &data))
            .await
            .map_err(Error::other)??;
        self.client.send_channel_message(message, Some(channel))?;
        Ok(())
    }

    /// Whether we asked to be muted, directly or by deafening. The server may
    /// not have confirmed it yet.
    pub fn is_self_muted(&self) -> bool {
        self.client.is_self_muted()
    }

    /// Unmuting also undeafens.
    pub fn set_self_mute(&self, mute: bool) -> Result<(), SessionError> {
        self.client.set_self_mute(mute)?;
        Ok(())
    }

    /// Whether we asked to be deafened. The server may not have confirmed it yet.
    pub fn is_self_deafened(&self) -> bool {
        self.client.is_self_deafened()
    }

    /// Deafening also mutes; undeafening returns to the mute from before.
    pub fn set_self_deaf(&self, deafened: bool) -> Result<(), SessionError> {
        self.client.set_self_deaf(deafened)?;
        Ok(())
    }

    pub fn disconnect(&self) {
        self.client.disconnect();
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        self.disconnect();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::chat::Sender;
    use mumbo_core::mic::{MIC_FRAME_SAMPLES, MIC_SAMPLE_RATE};
    use mumbo_sdk::{ServerToClientMessage, raw};

    /// Goes through the SDK, so this fails if it changes how it reports rejections.
    #[test]
    fn server_rejection_is_rejected_with_the_servers_reason() {
        let error = state::MumbleState::default()
            .apply(ServerToClientMessage::Reject(raw::Reject {
                r#type: Some(raw::reject::RejectType::WrongServerPw as i32),
                reason: Some("Invalid server password".to_string()),
            }))
            .expect_err("a rejection should be an error");

        let error = SessionError::from(MumbleConnectionError::from(error));

        assert!(
            matches!(&error, SessionError::Rejected { reason } if reason.contains("Invalid server password")),
            "{error:?}"
        );
    }

    #[tokio::test]
    async fn gives_up_on_a_server_that_never_answers() {
        // Accepts connections, but never says anything.
        let silent = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let connecting = connect_within(
            Duration::from_millis(50),
            ConnectionOptions {
                server: "127.0.0.1".to_string(),
                port: Some(silent.local_addr().unwrap().port()),
                ..Default::default()
            },
        );

        let error = tokio::time::timeout(Duration::from_secs(5), connecting)
            .await
            .expect("should give up by itself")
            .err()
            .expect("should fail");
        assert!(
            matches!(&error, SessionError::Failed { reason } if reason.contains("127.0.0.1 didn't respond")),
            "{error:?}"
        );
    }

    /// Held by each test that talks on the dev server: everyone is in the same
    /// channel, so tests running at once would hear each other.
    static DEV_SERVER: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

    struct IgnoreEvents;
    impl SessionListener for IgnoreEvents {
        fn changed(&self) {}
        fn user_joined(&self) {}
        fn user_left(&self) {}
        fn messages_received(&self) {}
        fn ended(&self, _reason: Option<String>) {}
    }

    #[derive(Default)]
    struct RecordCalls(Mutex<Vec<&'static str>>);
    impl SessionListener for RecordCalls {
        fn changed(&self) {
            self.0.lock().unwrap().push("changed");
        }
        fn user_joined(&self) {
            self.0.lock().unwrap().push("joined");
        }
        fn user_left(&self) {
            self.0.lock().unwrap().push("left");
        }
        fn messages_received(&self) {
            self.0.lock().unwrap().push("messages");
        }
        fn ended(&self, _reason: Option<String>) {}
    }

    #[test]
    fn reports_other_people_joining_and_leaving() {
        let calls = |event| {
            let listener = RecordCalls::default();
            report(&event, &listener);
            listener.0.into_inner().unwrap()
        };
        let user = |is_me| state::User { is_me, ..Default::default() };
        assert_eq!(calls(MumbleEvent::UserJoined { user: user(false) }), ["joined", "changed"]);
        assert_eq!(calls(MumbleEvent::UserLeft { user: user(false), removal: None }), ["left", "changed"]);
        assert_eq!(calls(MumbleEvent::UserLeft { user: user(true), removal: None }), ["changed"], "we were kicked");
        assert_eq!(calls(MumbleEvent::UsersChanged), ["changed"]);
    }

    /// Others should see that we can't speak yet. Deafened, the server wouldn't
    /// send us any voices.
    #[tokio::test]
    #[ignore = "needs the dev Mumble server (dev/mumble-server) on localhost:64738"]
    async fn joins_muted_but_not_deafened() {
        let name = format!("mumbo-ffi-muted-{}", std::process::id());
        let session = Session::connect(
            "localhost".to_string(),
            Some(64738),
            Some("test".to_string()),
            name.clone(),
            Arc::new(IgnoreEvents),
        )
        .await
        .expect("connecting");

        // The server has to confirm it.
        let me = tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                let me = session.users().into_iter().find(|user| user.name == name);
                if let Some(me) = me.filter(|me| me.self_mute) {
                    return me;
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .expect("should be muted");
        assert!(!me.self_deaf);
    }

    /// Speech-like, or it wouldn't be sent: a 140 Hz voice with harmonics,
    /// pulsing at a syllable-ish 4 Hz.
    fn voice(frame: usize) -> Vec<f32> {
        (0..MIC_FRAME_SAMPLES)
            .map(|i| {
                let t = (frame * MIC_FRAME_SAMPLES + i) as f32 / MIC_SAMPLE_RATE as f32;
                let envelope = 0.5 + 0.5 * (t * 4.0 * std::f32::consts::TAU).sin();
                let voice: f32 = (1..25)
                    .map(|k| (t * 140.0 * k as f32 * std::f32::consts::TAU).sin() / k as f32)
                    .sum();
                0.15 * envelope * voice
            })
            .collect()
    }

    /// `talker` says something for a second. Returns the loudest `listener` heard.
    async fn loudest_heard(talker: &Session, listener: &Session) -> i16 {
        let mut loudest = 0;
        let mut tick = tokio::time::interval(Duration::from_millis(10));
        for frame in 0..200 {
            tick.tick().await;
            if frame < 100 {
                talker.send_audio(voice(frame)).unwrap();
            }
            let heard = listener.next_audio().unwrap().expect("still connected");
            loudest = heard.iter().fold(loudest, |max, s| max.max(s.saturating_abs()));
        }
        loudest
    }

    #[tokio::test]
    #[ignore = "needs the dev Mumble server (dev/mumble-server) on localhost:64738"]
    async fn others_hear_us_unless_we_are_muted() {
        let _turn = DEV_SERVER.lock().await;
        let connect = |role: &str| {
            Session::connect(
                "localhost".to_string(),
                Some(64738),
                Some("test".to_string()),
                format!("mumbo-ffi-{role}-{}", std::process::id()),
                Arc::new(IgnoreEvents),
            )
        };
        let listener = connect("listener").await.expect("connecting the listener");
        let talker = connect("talker").await.expect("connecting the talker");

        assert_eq!(loudest_heard(&talker, &listener).await, 0, "heard while muted");

        talker.set_self_mute(false).unwrap();
        let loudest = loudest_heard(&talker, &listener).await;
        assert!(loudest > 2000, "peaked at {loudest}");
    }

    /// Two people on the same server, by role.
    async fn connect_to_chat(role: &str) -> (Session, String) {
        let name = format!("mumbo-ffi-chat-{role}-{}", std::process::id());
        let port = std::env::var("MUMBLE_PORT").map_or(64738, |port| port.parse().unwrap());
        let session = Session::connect(
            "127.0.0.1".to_string(),
            Some(port),
            Some("test".to_string()),
            name.clone(),
            Arc::new(IgnoreEvents),
        )
        .await
        .expect("connecting");
        (session, name)
    }

    /// Waits for a message from `sender`, after the first `count`.
    async fn next_message(session: &Session, count: usize, sender: &str) -> Message {
        tokio::time::timeout(Duration::from_secs(10), async {
            loop {
                let from_sender = |m: &Message| matches!(&m.sender, Sender::User { user } if user.name == sender);
                if let Some(message) = session.messages_after(count as u32).into_iter().find(from_sender) {
                    return message;
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .expect("a message should arrive")
    }

    #[tokio::test]
    #[ignore = "needs the dev Mumble server (dev/mumble-server) on localhost:64738, or MUMBLE_PORT"]
    async fn we_get_messages_from_others() {
        let _turn = DEV_SERVER.lock().await;
        let (us, _) = connect_to_chat("us").await;
        let (them, their_name) = connect_to_chat("them").await;

        them.client.send_channel_message("1 &lt; 2<br />ok".to_string(), None).unwrap();
        let message = next_message(&us, 0, &their_name).await;
        assert_eq!(message.audience, chat::Audience::Channel);
        let span = chat::TextSpan { text: "1 < 2\nok".to_string(), link: None };
        assert_eq!(message.blocks, [chat::MessageBlock::Text { spans: vec![span] }]);

        let count = us.messages_after(0).len();
        let our_session = us.users().iter().find(|user| user.is_me).unwrap().session;
        them.client.send_user_message("psst".to_string(), vec![our_session]).unwrap();
        let message = next_message(&us, count, &their_name).await;
        let chat::Audience::Direct { recipients } = message.audience else { panic!("should be private") };
        assert!(matches!(&recipients[..], [to] if to.is_me), "{recipients:?}");
    }

    #[tokio::test]
    #[ignore = "needs the dev Mumble server (dev/mumble-server) on localhost:64738, or MUMBLE_PORT"]
    async fn others_get_our_messages_and_images() {
        let _turn = DEV_SERVER.lock().await;
        let (us, our_name) = connect_to_chat("us").await;
        let (them, _) = connect_to_chat("them").await;

        let html = r#"1 &lt; 2 👋<br /><br /><a href="https://example.com/?a=1&amp;b=2">a link</a>"#;
        us.send_message(html.to_string()).unwrap();
        for (session, is_me) in [(&them, false), (&us, true)] {
            let message = next_message(session, 0, &our_name).await;
            assert!(matches!(&message.sender, Sender::User { user } if user.is_me == is_me), "{message:?}");
            assert_eq!(message.audience, chat::Audience::Channel);
            assert_eq!(
                message.blocks,
                [chat::MessageBlock::Text {
                    spans: vec![
                        chat::TextSpan { text: "1 < 2 👋\n\n".to_string(), link: None },
                        chat::TextSpan {
                            text: "a link".to_string(),
                            link: Some("https://example.com/?a=1&b=2".to_string()),
                        },
                    ]
                }]
            );
        }

        // Noise, so it has to shrink to fit.
        let mut seed = 1u32;
        let noise = image::RgbImage::from_fn(1200, 900, |_, _| {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            image::Rgb([(seed >> 8) as u8, (seed >> 16) as u8, (seed >> 24) as u8])
        });
        let mut png = Vec::new();
        noise.write_to(&mut std::io::Cursor::new(&mut png), image::ImageFormat::Png).unwrap();
        let count = them.messages_after(0).len();
        us.send_image(png.clone()).await.unwrap();
        let message = next_message(&them, count, &our_name).await;
        let [chat::MessageBlock::Image { file: Some(chat::ImageFile { data, .. }) }] = &message.blocks[..] else {
            panic!("should be one image: {:?}", message.blocks.len());
        };
        assert!(data.len() < 131072 && data.len() < png.len(), "{} bytes", data.len());

        let error = us.send_message("a".repeat(5001)).unwrap_err();
        assert_eq!(error.to_string(), "This message is too long to send");

        us.disconnect();
        tokio::time::timeout(Duration::from_secs(5), async {
            while us.send_message("anyone?".to_string()).is_ok() {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .expect("sending should fail once disconnected");
    }

    /// How late one client hears each of 5 phrases from another, in ms, or
    /// `None` if never. Covers everything except the phones' own audio: voice
    /// detection, Opus, the server, NetEq and mixing. `stall` holds back what the
    /// talker sends.
    async fn latencies(test: &str, stall: Option<mumbo_core::latency::Stall>) -> Vec<Option<f32>> {
        let _turn = DEV_SERVER.lock().await;
        let connect = |role: &str| {
            Session::connect(
                "localhost".to_string(),
                Some(64738),
                Some("test".to_string()),
                format!("mumbo-ffi-{test}-{role}-{}", std::process::id()),
                Arc::new(IgnoreEvents),
            )
        };
        let listener = connect("listener").await.expect("connecting the listener");
        let talker = connect("talker").await.expect("connecting the talker");
        talker.set_self_mute(false).unwrap();

        let latencies = tokio::task::block_in_place(|| {
            mumbo_core::latency::measure(
                5,
                stall,
                |frame| talker.send_audio(frame.to_vec()),
                || Ok(listener.next_audio()?.expect("still connected")),
            )
        })
        .unwrap();
        println!("{test}: {latencies:.0?} ms late");
        latencies
    }

    /// Generous, but far less than people would notice as lag.
    const MAX_LATENCY_MS: f32 = 250.0;

    fn is_prompt(latency: &Option<f32>) -> bool {
        latency.is_some_and(|ms| ms < MAX_LATENCY_MS)
    }

    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs the dev Mumble server (dev/mumble-server) on localhost:64738"]
    async fn others_hear_us_promptly_once_a_call_is_going() {
        let latencies = latencies("latency", None).await;
        assert!(latencies[1..].iter().all(is_prompt), "{latencies:.0?}");
    }

    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs the dev Mumble server (dev/mumble-server) on localhost:64738"]
    async fn others_hear_our_first_phrase_promptly() {
        let latencies = latencies("first", None).await;
        assert!(is_prompt(&latencies[0]), "{latencies:.0?}");
    }

    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs the dev Mumble server (dev/mumble-server) on localhost:64738"]
    async fn others_hear_us_promptly_again_after_a_stall() {
        let stall = mumbo_core::latency::Stall { at_ms: 2600, for_ms: 800 };
        let latencies = latencies("stall", Some(stall)).await;
        assert!(latencies[2..].iter().all(is_prompt), "{latencies:.0?}");
    }

    #[test]
    fn other_errors_are_failed() {
        let refused = std::io::Error::from(std::io::ErrorKind::ConnectionRefused);
        for error in [
            MumbleConnectionError::IoError(refused),
            MumbleConnectionError::UnexpectedServerClose,
        ] {
            let reason = error.to_string();
            let error = SessionError::from(error);
            assert!(
                matches!(&error, SessionError::Failed { reason: r } if *r == reason),
                "{error:?}"
            );
        }
    }
}
