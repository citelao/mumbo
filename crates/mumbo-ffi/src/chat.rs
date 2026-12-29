//! Chat messages, in a form Swift can draw.

use std::{collections::HashMap, time::SystemTime};

use mumble_messages::received::{Piece, parse_message};
use mumbo_sdk::state::{ChatTextMessage, MumbleState, ServerTextMessage, TextMessage, User};

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Message {
    pub time: SystemTime,
    /// `None` for messages from the server itself.
    pub sender: Option<Person>,
    /// Who a private message was sent to. Empty if it was sent to a channel.
    pub recipients: Vec<Person>,
    pub pieces: Vec<MessagePiece>,
}

/// Someone who sent or got a message. They may have left since.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Person {
    /// `None` if they'd left before we could ask who they were.
    pub name: Option<String>,
    pub is_me: bool,
}

/// Part of a message. Text and links follow on from each other; images go on
/// their own lines.
#[derive(Clone, Debug, PartialEq, uniffi::Enum)]
pub enum MessagePiece {
    Text {
        text: String,
        /// Always http, https or mailto.
        link: Option<String>,
    },
    /// A PNG, JPEG, GIF or WebP file from someone else, which may be broken.
    Image { data: Vec<u8>, width: u32, height: u32 },
    /// An image we won't show: from the internet, too big, or not one we know.
    HiddenImage,
}

impl From<Piece> for MessagePiece {
    fn from(piece: Piece) -> Self {
        match piece {
            Piece::Text { text, link } => Self::Text { text, link },
            Piece::Image { data, width, height } => Self::Image { data, width, height },
            Piece::HiddenImage => Self::HiddenImage,
        }
    }
}

/// The messages so far. The SDK only keeps who sent them as a session number,
/// which means nothing once they leave, so this keeps their names.
pub(crate) struct ChatLog {
    messages: Vec<Message>,
    /// How many of the SDK's messages we've read.
    read: usize,
    /// Everyone we've seen, by session. Some leave right after sending, before
    /// we read their message, so this is never cleared.
    names: HashMap<u32, String>,
}

impl ChatLog {
    pub fn new(state: &MumbleState) -> Self {
        let names = state.users().into_iter().map(|user| (user.session, user.name)).collect();
        let mut log = Self { messages: Vec::new(), read: 0, names };
        log.update(state);
        log
    }

    pub fn remember(&mut self, user: &User) {
        self.names.insert(user.session, user.name.clone());
    }

    /// Reads any new messages.
    pub fn update(&mut self, state: &MumbleState) {
        let me = state.current_user().map(|user| user.session);
        let all = state.chat_messages();
        for message in &all[self.read..] {
            let person = |session: &u32| Person {
                name: self.names.get(session).cloned(),
                is_me: Some(*session) == me,
            };
            let (timestamp, sender, recipients, content) = match message {
                TextMessage::ChatTextMessage(ChatTextMessage { timestamp, actor, session, content }) => {
                    (timestamp, actor.as_ref().map(person), session.iter().map(person).collect(), content)
                }
                TextMessage::ServerTextMessage(ServerTextMessage { timestamp, content }) => {
                    (timestamp, None, Vec::new(), content)
                }
            };
            let pieces: Vec<_> = parse_message(content).into_iter().map(MessagePiece::from).collect();
            // Servers without a welcome message can send an empty one.
            if !pieces.is_empty() {
                self.messages.push(Message { time: (*timestamp).into(), sender, recipients, pieces });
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
    use mumbo_sdk::{ServerToClientMessage, raw, state::MumbleEvent};

    fn joins(state: &mut MumbleState, session: u32, name: &str) -> Option<MumbleEvent> {
        state
            .apply(ServerToClientMessage::UserState(raw::UserState {
                session: Some(session),
                name: Some(name.to_string()),
                ..Default::default()
            }))
            .unwrap()
    }

    fn leaves(state: &mut MumbleState, session: u32) {
        state
            .apply(ServerToClientMessage::UserRemove(raw::UserRemove { session, ..Default::default() }))
            .unwrap();
    }

    fn says(state: &mut MumbleState, actor: Option<u32>, to: Vec<u32>, message: &str) {
        state
            .apply(ServerToClientMessage::TextMessage(raw::TextMessage {
                actor,
                session: to,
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

    fn person(name: &str, is_me: bool) -> Person {
        Person { name: Some(name.to_string()), is_me }
    }

    #[test]
    fn starts_with_the_welcome_message_if_there_is_one() {
        let messages = ChatLog::new(&joined("<b>Welcome!</b>")).messages_after(0);
        assert_eq!(messages.len(), 1);
        assert_eq!(messages[0].sender, None);
        assert_eq!(messages[0].pieces, [MessagePiece::Text { text: "Welcome!".to_string(), link: None }]);

        assert_eq!(ChatLog::new(&joined("")).messages_after(0), []);
    }

    #[test]
    fn says_who_messages_are_from_and_to() {
        let mut state = joined("");
        let mut log = ChatLog::new(&state);
        says(&mut state, Some(2), vec![], "to everyone");
        says(&mut state, Some(2), vec![1], "to me");
        says(&mut state, Some(1), vec![2, 9], "from me");
        says(&mut state, None, vec![1], "from the server");
        log.update(&state);

        let people: Vec<_> = log.messages_after(0).into_iter().map(|m| (m.sender, m.recipients)).collect();
        let (me, frend) = (person("Me", true), person("Frend", false));
        let stranger = Person { name: None, is_me: false };
        assert_eq!(
            people,
            [
                (Some(frend.clone()), vec![]),
                (Some(frend.clone()), vec![me.clone()]),
                (Some(me.clone()), vec![frend, stranger]),
                (None, vec![me]),
            ]
        );
    }

    /// Like a bot that connects, says something and goes. The SDK reads all of
    /// that at once, so they're gone before we handle any of its events.
    #[test]
    fn keeps_names_after_people_leave() {
        let mut state = joined("");
        let mut log = ChatLog::new(&state);
        let Some(MumbleEvent::UserJoined { user }) = joins(&mut state, 3, "Bot") else {
            panic!("should have joined");
        };
        says(&mut state, Some(3), vec![], "hi");
        says(&mut state, Some(2), vec![], "bye");
        leaves(&mut state, 3);
        leaves(&mut state, 2);

        log.remember(&user);
        log.update(&state);
        let senders: Vec<_> = log.messages_after(0).into_iter().map(|m| m.sender).collect();
        assert_eq!(senders, [Some(person("Bot", false)), Some(person("Frend", false))]);
    }

    #[test]
    fn reads_only_new_messages() {
        let mut state = joined("Welcome!");
        let mut log = ChatLog::new(&state);
        says(&mut state, Some(2), vec![], "one");
        log.update(&state);
        log.update(&state);
        assert_eq!(log.messages_after(0).len(), 2);
        assert_eq!(log.messages_after(1), log.messages_after(0)[1..]);
        assert_eq!(log.messages_after(2), []);
        assert_eq!(log.messages_after(9), []);
    }
}
