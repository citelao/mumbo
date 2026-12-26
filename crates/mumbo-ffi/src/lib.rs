use mumbo_sdk::{client::MumbleConnectionError, state};

uniffi::setup_scaffolding!();

#[uniffi::export]
fn hello(name: String) -> String {
    format!("Hello, {name}, from Rust")
}

// TODO: merge with actual types from SDK.
#[derive(uniffi::Record)]
pub struct User {
    pub session: u32,
    pub name: String,
    pub channel_id: u32,

    // Useful internal state
    #[uniffi(default=false)]
    pub mute: bool,

    #[uniffi(default=false)]
    pub deaf: bool,

    #[uniffi(default=false)]
    pub self_mute: bool,

    #[uniffi(default=false)]
    pub self_deaf: bool,

    // Additional fields
    #[uniffi(default=false)]
    pub is_me: bool,

    #[uniffi(default=false)]
    pub is_speaking: bool,

}

impl From<state::User> for User {
    fn from(user: state::User) -> Self {
        Self {
            session: user.session,
            name: user.name,
            channel_id: user.channel_id,
            mute: user.mute,
            deaf: user.deaf,
            self_mute: user.self_mute,
            self_deaf: user.self_deaf,
            is_me: user.is_me,
            is_speaking: user.is_speaking,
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
}

impl From<state::Channel> for Channel {
    fn from(channel: state::Channel) -> Self {
        Self {
            channel_id: channel.channel_id,
            parent: channel.parent,
            name: channel.name,
            description: channel.description,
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

/// Event listener for a session.
///
/// Implemented in Swift. Called from a background thread.
#[uniffi::export(with_foreign)]
pub trait SessionListener: Send + Sync {
    /// Users or channels changed; read them again.
    fn changed(&self);

    /// Session ended; reason may be provided.
    fn ended(&self, reason: Option<String>);
}