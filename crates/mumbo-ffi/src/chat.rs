//! Chat messages, in a form Swift can draw.

use std::time::SystemTime;

use mumble_messages::received::{Piece, parse_message};
use mumbo_sdk::state::{ChatTextMessage, MumbleState, ServerTextMessage, TextMessage};

use crate::User;

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Message {
    pub time: SystemTime,
    pub sender: Sender,
    pub pieces: Vec<MessagePiece>,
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

/// Part of a message. Each goes on its own line.
#[derive(Clone, Debug, PartialEq, uniffi::Enum)]
pub enum MessagePiece {
    Text { text: String },
    /// An image, which we can't show yet.
    HiddenImage,
}

impl From<Piece> for MessagePiece {
    fn from(piece: Piece) -> Self {
        match piece {
            Piece::Text { text } => Self::Text { text },
            Piece::HiddenImage => Self::HiddenImage,
        }
    }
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
            let user = |session: &u32| match users.iter().find(|user| user.session == *session) {
                Some(user) => Sender::User { user: user.clone().into() },
                None => Sender::Unknown,
            };
            let (timestamp, sender, content) = match message {
                TextMessage::ChatTextMessage(ChatTextMessage { timestamp, actor, content, .. }) => {
                    (timestamp, actor.as_ref().map_or(Sender::Server, user), content)
                }
                TextMessage::ServerTextMessage(ServerTextMessage { timestamp, content }) => {
                    (timestamp, Sender::Server, content)
                }
            };
            let pieces: Vec<_> = parse_message(content).into_iter().map(MessagePiece::from).collect();
            // Servers without a welcome message can send an empty one. Hide it, or chat would
            // start with a row that says "Server" and nothing else.
            if !pieces.is_empty() {
                self.messages.push(Message { time: (*timestamp).into(), sender, pieces });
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
        state
            .apply(ServerToClientMessage::TextMessage(raw::TextMessage {
                actor,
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
        assert_eq!(messages[0].pieces, [MessagePiece::Text { text: "Welcome!".to_string() }]);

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
