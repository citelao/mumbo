//! Turns plain text into the HTML that Mumble sends.

/// `text` as well-formed XHTML, with its web addresses as links.
///
/// For text boxes without formatting; desktop's editor makes its own HTML
/// (`getMessageHtml`).
pub fn text_to_html(text: &str) -> String {
    let lines: Vec<String> = text.lines().map(line_to_html).collect();
    lines.join("<br />")
}

fn line_to_html(line: &str) -> String {
    line.split_inclusive(char::is_whitespace)
        .map(|word| {
            let word = escape(word);
            // Other clients only make a link clickable if it's sent as one.
            match split_link(&word) {
                Some((url, rest)) => format!(r#"<a href="{url}">{url}</a>{rest}"#),
                None => word,
            }
        })
        .collect()
}

/// The web address that `word` (already escaped) starts with, and what's after
/// it: the space, and punctuation that ends the sentence rather than the address.
fn split_link(word: &str) -> Option<(&str, &str)> {
    let after_scheme = word.strip_prefix("https://").or_else(|| word.strip_prefix("http://"))?;
    if !after_scheme.starts_with(char::is_alphanumeric) {
        return None;
    }
    let url = word.trim_end().trim_end_matches(['.', ',', '!', '?', ':']);
    Some(word.split_at(url.len()))
}

fn escape(text: &str) -> String {
    let mut escaped = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '&' => escaped.push_str("&amp;"),
            '<' => escaped.push_str("&lt;"),
            '>' => escaped.push_str("&gt;"),
            '"' => escaped.push_str("&quot;"),
            '\'' => escaped.push_str("&#39;"),
            // Not allowed in XML, even escaped.
            c if (c.is_ascii_control() && c != '\t') || matches!(c, '\u{fffe}' | '\u{ffff}') => {}
            c => escaped.push(c),
        }
    }
    escaped
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::received::{Block, Span, parse_message};

    #[test]
    fn escapes_what_html_would_misread() {
        for (typed, sent) in [
            ("hello 👋🏽 é", "hello 👋🏽 é"),
            ("1 < 2 && 3 > 2", "1 &lt; 2 &amp;&amp; 3 &gt; 2"),
            (r#"<img src="x"> it's"#, "&lt;img src=&quot;x&quot;&gt; it&#39;s"),
            ("&lt;", "&amp;lt;"),
            ("one\ntwo\r\n\nfour", "one<br />two<br /><br />four"),
            ("a\0\u{b}\u{1b}\u{ffff}b\tc", "ab\tc"),
        ] {
            assert_eq!(text_to_html(typed), sent, "{typed}");
        }
    }

    #[test]
    fn links_web_addresses() {
        let link = |url: &str| format!(r#"<a href="{url}">{url}</a>"#);
        for (typed, sent) in [
            ("https://example.com", link("https://example.com")),
            ("see http://a.example/?b=1&c=2, ok?", format!("see {}, ok?", link("http://a.example/?b=1&amp;c=2"))),
            ("https://a.example.\nhttps://b.example", format!("{}.<br />{}", link("https://a.example"), link("https://b.example"))),
            (r#"https://a.example"onclick="x"#, link("https://a.example&quot;onclick=&quot;x")),
            ("https:// javascript:x example.com", "https:// javascript:x example.com".to_string()),
        ] {
            assert_eq!(text_to_html(typed), sent, "{typed}");
        }
    }

    #[test]
    fn others_see_what_was_typed() {
        let typed = "<b>&amp; \"it's\" 👋</b>\n\n</p> 1 < 2";
        let blocks = parse_message(&text_to_html(typed));
        assert_eq!(blocks, [Block::Text { spans: vec![Span { text: typed.to_string(), link: None }] }]);
    }
}
