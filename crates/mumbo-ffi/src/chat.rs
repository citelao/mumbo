//! Chat messages, in a form Swift can draw.

use std::{io::Error, time::SystemTime};

use base64::{Engine, engine::general_purpose::STANDARD};
use mumble_messages::{MessageLimits, prepare_image_message, received::{self, Block, Span, parse_message}};
use mumbo_sdk::state::{ChatTextMessage, MumbleState, ServerTextMessage, TextMessage};

use crate::User;

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Message {
    pub time: SystemTime,
    pub sender: Sender,
    pub audience: Audience,
    /// What to draw, from top to bottom.
    pub blocks: Vec<MessageBlock>,
}

#[derive(Clone, Debug, PartialEq, uniffi::Enum)]
pub enum Sender {
    /// The server itself, e.g. its welcome message.
    Server,
    /// As they were when we read the message; they may have moved or left since.
    User { user: User },
    /// They left before we could read the message, so we don't know who they were.
    Unknown,
}

/// Who got a message. The server only sends us ones that are for us.
#[derive(Clone, Debug, PartialEq, uniffi::Enum)]
pub enum Audience {
    /// Everyone in a channel, usually the one we're in.
    Channel,
    /// Only these people, so it's private.
    Direct { recipients: Vec<User> },
}

#[derive(Clone, Debug, PartialEq, uniffi::Enum)]
pub enum MessageBlock {
    /// One or more lines of text.
    Text { spans: Vec<TextSpan> },
    /// `None` if we won't show it: it's from the internet, too big, or not a type
    /// we know.
    Image { file: Option<ImageFile> },
}

/// Some text that's all the same link, or not a link.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct TextSpan {
    pub text: String,
    #[uniffi(default = None)]
    pub link: Option<String>,
}

/// A PNG, JPEG, GIF or WebP file from someone else, which may be broken.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ImageFile {
    pub data: Vec<u8>,
    pub width: u32,
    pub height: u32,
}

impl From<Block> for MessageBlock {
    fn from(block: Block) -> Self {
        match block {
            Block::Text { spans } => Self::Text { spans: spans.into_iter().map(TextSpan::from).collect() },
            Block::Image { file } => Self::Image {
                file: file.map(|received::ImageFile { data, width, height }| ImageFile { data, width, height }),
            },
        }
    }
}

impl From<Span> for TextSpan {
    fn from(Span { text, link }: Span) -> Self {
        Self { text, link }
    }
}

/// The message that sends a photo, shrunk to fit.
pub(crate) fn prepare_photo(mut limits: MessageLimits, data: &[u8]) -> Result<String, Error> {
    // With no limit, images are sent exactly as they are. Photos can say where
    // they were taken, so use a huge limit instead: that saves a new copy,
    // without it.
    if limits.image_message_length == 0 {
        limits.image_message_length = usize::MAX;
    }
    prepare_image_message(&limits, &format!("data:;base64,{}", STANDARD.encode(data))).map_err(Error::other)
}

/// The messages so far.
pub(crate) struct ChatLog {
    messages: Vec<Message>,
    /// How many of the SDK's messages we've read.
    read: usize,
}

impl ChatLog {
    pub fn new(state: &MumbleState) -> Self {
        let mut log = Self { messages: Vec::new(), read: 0 };
        log.update(state);
        log
    }

    /// Reads any new messages.
    pub fn update(&mut self, state: &MumbleState) {
        let users = state.users();
        let all = state.chat_messages();
        for message in &all[self.read..] {
            let user = |session: &u32| users.iter().find(|user| user.session == *session).cloned().map(User::from);
            let (timestamp, sender, audience, content) = match message {
                TextMessage::ChatTextMessage(ChatTextMessage { timestamp, actor, session, content }) => {
                    let sender = match actor {
                        Some(actor) => user(actor).map_or(Sender::Unknown, |user| Sender::User { user }),
                        None => Sender::Server,
                    };
                    let audience = if session.is_empty() {
                        Audience::Channel
                    } else {
                        // The server lists everyone it was sent to, even people who'd already left
                        // and never got it. We don't know them, so this leaves them out.
                        Audience::Direct { recipients: session.iter().filter_map(user).collect() }
                    };
                    (timestamp, sender, audience, content)
                }
                TextMessage::ServerTextMessage(ServerTextMessage { timestamp, content }) => {
                    (timestamp, Sender::Server, Audience::Channel, content)
                }
            };
            let blocks: Vec<_> = parse_message(content).into_iter().map(MessageBlock::from).collect();
            // Servers without a welcome message can send an empty one. Hide it, or chat would
            // start with a row that says "Server" and nothing else.
            if !blocks.is_empty() {
                self.messages.push(Message { time: (*timestamp).into(), sender, audience, blocks });
            }
        }
        self.read = all.len();
    }

    pub fn messages_after(&self, count: usize) -> Vec<Message> {
        self.messages.iter().skip(count).cloned().collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use mumbo_sdk::{ServerToClientMessage, raw};

    fn text(text: &str) -> MessageBlock {
        MessageBlock::Text { spans: vec![TextSpan { text: text.to_string(), link: None }] }
    }

    const LIMITS: MessageLimits =
        MessageLimits { allow_html: true, message_length: 5000, image_message_length: 131072 };

    /// A JPEG with a comment, which stands in for a photo's location: both are
    /// lost when it's saved again.
    fn photo() -> Vec<u8> {
        let mut jpeg = Vec::new();
        image::DynamicImage::new_rgb8(40, 30)
            .write_to(&mut std::io::Cursor::new(&mut jpeg), image::ImageFormat::Jpeg)
            .unwrap();
        let comment = b"\xFF\xFE\x00\x0Eour location";
        jpeg.splice(2..2, comment.iter().copied());
        jpeg
    }

    #[test]
    fn photos_never_say_where_they_were_taken() {
        let contains_location = |data: &[u8]| data.windows(12).any(|w| w == b"our location");
        assert!(contains_location(&photo()));
        for image_message_length in [0, 131072] {
            let message = prepare_photo(MessageLimits { image_message_length, ..LIMITS }, &photo()).unwrap();
            let [Block::Image { file: Some(received::ImageFile { data, width: 40, height: 30 }) }] = &parse_message(&message)[..] else {
                panic!("should be an image: {message}");
            };
            assert!(!contains_location(data), "limit {image_message_length}");
        }
    }

    #[test]
    fn says_why_a_photo_cannot_be_sent() {
        let reason = |limits, data: &[u8]| prepare_photo(limits, data).unwrap_err().to_string();
        assert_eq!(
            reason(MessageLimits { image_message_length: 100, ..LIMITS }, &photo()),
            "This image is too large to send"
        );
        assert_eq!(
            reason(MessageLimits { allow_html: false, ..LIMITS }, &photo()),
            "This server doesn't allow images"
        );
        assert_eq!(reason(LIMITS, b"not an image"), "Unrecognized image format");
    }

    fn joins(state: &mut MumbleState, session: u32, name: &str) {
        state
            .apply(ServerToClientMessage::UserState(raw::UserState {
                session: Some(session),
                name: Some(name.to_string()),
                ..Default::default()
            }))
            .unwrap();
    }

    fn says(state: &mut MumbleState, actor: Option<u32>, message: &str) {
        says_to(state, actor, vec![], message);
    }

    fn says_to(state: &mut MumbleState, actor: Option<u32>, session: Vec<u32>, message: &str) {
        state
            .apply(ServerToClientMessage::TextMessage(raw::TextMessage {
                actor,
                session,
                message: message.to_string(),
                ..Default::default()
            }))
            .unwrap();
    }

    /// We're session 1; Frend is 2.
    fn joined(welcome: &str) -> MumbleState {
        let mut state = MumbleState::default();
        state
            .apply(ServerToClientMessage::ChannelState(raw::ChannelState {
                channel_id: Some(0),
                name: Some("Root".to_string()),
                ..Default::default()
            }))
            .unwrap();
        joins(&mut state, 1, "Me");
        joins(&mut state, 2, "Frend");
        state
            .apply(ServerToClientMessage::ServerSync(raw::ServerSync {
                session: Some(1),
                welcome_text: Some(welcome.to_string()),
                ..Default::default()
            }))
            .unwrap();
        state
    }

    #[test]
    fn starts_with_the_welcome_message_if_there_is_one() {
        let messages = ChatLog::new(&joined("<b>Welcome!</b>")).messages_after(0);
        assert_eq!(messages.len(), 1);
        assert_eq!(messages[0].sender, Sender::Server);
        assert_eq!(messages[0].blocks, [text("Welcome!")]);

        assert_eq!(ChatLog::new(&joined("")).messages_after(0), []);
    }

    #[test]
    fn says_who_messages_are_from() {
        let mut state = joined("");
        let mut log = ChatLog::new(&state);
        for actor in [Some(2), Some(1), Some(9), None] {
            says(&mut state, actor, "hi");
        }
        log.update(&state);

        let senders: Vec<_> = log
            .messages_after(0)
            .into_iter()
            .map(|message| match message.sender {
                Sender::User { user } => (user.name, user.is_me),
                other => (format!("{other:?}"), false),
            })
            .collect();
        let expected = [("Frend", false), ("Me", true), ("Unknown", false), ("Server", false)];
        assert_eq!(senders, expected.map(|(name, is_me)| (name.to_string(), is_me)));
    }

    #[test]
    fn says_who_private_messages_are_to() {
        let mut state = joined("");
        let mut log = ChatLog::new(&state);
        says(&mut state, Some(2), "to everyone");
        says_to(&mut state, Some(2), vec![1, 9], "to me and someone who left");
        log.update(&state);

        let messages = log.messages_after(0);
        assert_eq!(messages[0].audience, Audience::Channel);
        let Audience::Direct { recipients } = &messages[1].audience else { panic!("should be private") };
        assert!(matches!(&recipients[..], [to] if to.is_me), "{recipients:?}");
    }

    #[test]
    fn remembers_senders_after_they_leave() {
        let mut state = joined("");
        let mut log = ChatLog::new(&state);
        says(&mut state, Some(2), "bye");
        log.update(&state);
        state
            .apply(ServerToClientMessage::UserRemove(raw::UserRemove { session: 2, ..Default::default() }))
            .unwrap();
        says(&mut state, Some(1), "oh");
        log.update(&state);
        assert!(matches!(&log.messages_after(0)[0].sender, Sender::User { user } if user.name == "Frend"));
    }

    #[test]
    fn reads_only_new_messages() {
        let mut state = joined("Welcome!");
        let mut log = ChatLog::new(&state);
        says(&mut state, Some(2), "one");
        log.update(&state);
        log.update(&state);
        assert_eq!(log.messages_after(0).len(), 2);
        assert_eq!(log.messages_after(1), log.messages_after(0)[1..]);
        assert_eq!(log.messages_after(2), []);
        assert_eq!(log.messages_after(9), []);
    }
}
