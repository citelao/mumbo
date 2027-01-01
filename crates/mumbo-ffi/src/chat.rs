//! Chat messages, in a form Swift can draw.

use std::time::SystemTime;

use mumbo_sdk::state::{ChatTextMessage, MumbleState, ServerTextMessage, TextMessage};

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Message {
    pub time: SystemTime,
    /// `None` for messages from the server itself.
    pub sender: Option<Person>,
    /// HTML, exactly as it was sent.
    pub text: String,
}

/// Someone who sent a message.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Person {
    /// `None` if they'd left before we could ask who they were.
    pub name: Option<String>,
    pub is_me: bool,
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
        let me = state.current_user().map(|user| user.session);
        let users = state.users();
        let all = state.chat_messages();
        for message in &all[self.read..] {
            let person = |session: &u32| Person {
                name: users.iter().find(|user| user.session == *session).map(|user| user.name.clone()),
                is_me: Some(*session) == me,
            };
            let (timestamp, sender, content) = match message {
                TextMessage::ChatTextMessage(ChatTextMessage { timestamp, actor, content, .. }) => {
                    (timestamp, actor.as_ref().map(person), content)
                }
                TextMessage::ServerTextMessage(ServerTextMessage { timestamp, content }) => {
                    (timestamp, None, content)
                }
            };
            // Servers without a welcome message can send an empty one.
            if !content.is_empty() {
                self.messages.push(Message { time: (*timestamp).into(), sender, text: content.clone() });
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

    fn person(name: &str, is_me: bool) -> Person {
        Person { name: Some(name.to_string()), is_me }
    }

    #[test]
    fn starts_with_the_welcome_message_if_there_is_one() {
        let messages = ChatLog::new(&joined("Welcome!")).messages_after(0);
        assert_eq!(messages.len(), 1);
        assert_eq!(messages[0].sender, None);
        assert_eq!(messages[0].text, "Welcome!");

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

        let senders: Vec<_> = log.messages_after(0).into_iter().map(|m| m.sender).collect();
        let stranger = Person { name: None, is_me: false };
        assert_eq!(senders, [Some(person("Frend", false)), Some(person("Me", true)), Some(stranger), None]);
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
