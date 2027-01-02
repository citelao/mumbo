//! Compares how we read messages with how the official desktop client does, which
//! uses Qt. Qt's side was recorded by contrib/qt-message-reader.
//!
//! Neither is always right. Where we mean to differ, messages.toml says how and why.

use mumble_messages::received::{Block, parse_message};
use serde::{Deserialize, Deserializer, Serialize};
use url::Url;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Messages {
    message: Vec<Message>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Message {
    name: String,
    html: String,
    /// `None` if we should read it just like Qt.
    difference: Option<Difference>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Difference {
    why: String,
    ours: Vec<Line>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Recording {
    qt_version: String,
    messages: Vec<Recorded>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Recorded {
    name: String,
    html: String,
    #[serde(deserialize_with = "with_tidy_links")]
    lines: Vec<Line>,
}

/// Qt keeps links as they were sent, but we tidy them, e.g. to end in `/`. That
/// isn't a difference worth listing.
fn with_tidy_links<'de, D: Deserializer<'de>>(deserializer: D) -> Result<Vec<Line>, D::Error> {
    let mut lines = Vec::<Line>::deserialize(deserializer)?;
    for piece in lines.iter_mut().flatten() {
        if let Piece::Text { link: Some(link), .. } | Piece::Image { link: Some(link), .. } = piece
            && let Ok(url) = Url::parse(link)
        {
            *link = url.into();
        }
    }
    Ok(lines)
}

type Line = Vec<Piece>;

#[derive(Debug, Deserialize, PartialEq, Serialize)]
#[serde(untagged, deny_unknown_fields)]
enum Piece {
    Text {
        text: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        link: Option<String>,
    },
    Image {
        image: Image,
        #[serde(skip_serializing_if = "Option::is_none")]
        link: Option<String>,
    },
    /// The bullet or number of a list item. We don't have these yet.
    Item { item: String, indent: u32 },
    /// A divider. We don't have these yet.
    Rule { rule: bool },
}

#[derive(Debug, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
enum Image {
    Shown,
    /// Something else is in its place.
    Hidden,
}

fn our_lines(html: &str) -> Vec<Line> {
    let mut lines: Vec<Line> = Vec::new();
    for block in parse_message(html) {
        lines.push(Vec::new()); // blocks go below each other
        match block {
            Block::Image { file } => {
                let image = if file.is_some() { Image::Shown } else { Image::Hidden };
                lines.last_mut().unwrap().push(Piece::Image { image, link: None });
            }
            Block::Text { spans } => {
                for span in spans {
                    for (i, text) in span.text.split('\n').enumerate() {
                        if i > 0 {
                            lines.push(Vec::new());
                        }
                        if !text.is_empty() {
                            let piece = Piece::Text { text: text.to_string(), link: span.link.clone() };
                            lines.last_mut().unwrap().push(piece);
                        }
                    }
                }
            }
        }
    }
    if lines.is_empty() {
        lines.push(Vec::new()); // Qt's documents always have a line
    }
    lines
}

#[test]
fn differs_from_qt_only_where_we_mean_to() {
    let messages: Messages = toml::from_str(include_str!("qt/messages.toml")).unwrap();
    let recording: Recording = serde_json::from_str(include_str!("qt/recorded.json")).unwrap();

    let sent: Vec<_> = messages.message.iter().map(|m| (&m.name, &m.html)).collect();
    let recorded: Vec<_> = recording.messages.iter().map(|m| (&m.name, &m.html)).collect();
    assert!(sent == recorded, "messages.toml changed: run contrib/qt-message-reader/read_messages.py");

    let mut problems = String::new();
    for (Message { name, html, difference }, Recorded { lines: qt, .. }) in
        messages.message.iter().zip(&recording.messages)
    {
        let ours = our_lines(html);
        let problem = match difference {
            None if ours != *qt => "differs from Qt, but messages.toml doesn't say why",
            Some(_) if ours == *qt => "is the same as Qt now, so remove its difference from messages.toml",
            Some(difference) if ours != difference.ours => "differs from Qt in another way than messages.toml says",
            Some(difference) if difference.why.is_empty() => "needs a reason in messages.toml",
            _ => continue,
        };
        let json = |lines| serde_json::to_string(lines).unwrap();
        problems += &format!("\n{name}: {problem}\n  html: {html:?}\n  Qt:   {}\n  ours: {}\n", json(qt), json(&ours));
    }
    assert!(problems.is_empty(), "compared with Qt {}:\n{problems}", recording.qt_version);
}
