//! Turns the HTML of a received message into pieces an app can draw itself,
//! without a web view.
//!
//! Anyone on the server can send us any HTML, so nothing here loads anything or
//! trusts what a message says about itself. We only use html5ever's tokenizer,
//! not its tree: it accepts any input, and deep nesting can't overflow the stack.

use std::cell::RefCell;

use html5ever::tokenizer::states::RawKind;
use html5ever::tokenizer::{BufferQueue, Tag, TagKind, Token, TokenSink, TokenSinkResult, Tokenizer};

#[derive(Clone, Debug, PartialEq)]
pub enum Piece {
    Text { text: String },
    /// An image, which we can't show yet.
    HiddenImage,
}

pub fn parse_message(html: &str) -> Vec<Piece> {
    let input = BufferQueue::default();
    input.push_back(html.into());
    let tokenizer = Tokenizer::new(Sink::default(), Default::default());
    // It stops at each </script>, for browsers to run it.
    while !input.is_empty() {
        let _ = tokenizer.feed(&input);
    }
    tokenizer.end();
    tokenizer.sink.0.into_inner().pieces
}

#[derive(Default)]
struct Sink(RefCell<Reader>);

impl TokenSink for Sink {
    type Handle = ();

    fn process_token(&self, token: Token, _line: u64) -> TokenSinkResult<()> {
        let mut reader = self.0.borrow_mut();
        match token {
            Token::CharacterTokens(text) => reader.text(&text),
            Token::TagToken(tag) => return reader.tag(&tag),
            _ => {}
        }
        TokenSinkResult::Continue
    }
}

#[derive(Default)]
struct Reader {
    pieces: Vec<Piece>,
    /// The element we're in whose contents aren't text to read, like `<style>`.
    skipping: Option<String>,
    /// How many `<pre>`s we're in, where spaces and line breaks count.
    pre: usize,

    // What to put before the next text, if there is any.
    newlines: usize,
    space: bool,
}

impl Reader {
    fn tag(&mut self, tag: &Tag) -> TokenSinkResult<()> {
        let name = tag.name.as_ref();
        let is_start = tag.kind == TagKind::StartTag;

        if let Some(skipped) = &self.skipping {
            if !is_start && name == skipped {
                self.skipping = None;
            }
            return TokenSinkResult::Continue;
        }

        match name {
            "script" | "style" | "title" | "textarea" if is_start => {
                self.skipping = Some(name.to_string());
                return TokenSinkResult::RawData(match name {
                    "script" => RawKind::ScriptData,
                    "style" => RawKind::Rawtext,
                    _ => RawKind::Rcdata,
                });
            }
            "img" if is_start => {
                self.pieces.push(Piece::HiddenImage);
                self.newlines = 0; // images get a line of their own anyway
                self.space = false;
            }
            "br" => self.newlines += 1,
            "td" | "th" => self.space = true,
            "p" | "div" | "li" | "ul" | "ol" | "tr" | "table" | "blockquote" | "pre" | "hr" | "h1" | "h2" | "h3"
            | "h4" | "h5" | "h6" => {
                self.newlines = self.newlines.max(1);
                if name == "pre" {
                    self.pre = if is_start { self.pre + 1 } else { self.pre.saturating_sub(1) };
                }
            }
            _ => {}
        }
        TokenSinkResult::Continue
    }

    fn text(&mut self, text: &str) {
        if self.skipping.is_some() {
            return;
        }
        for c in text.chars() {
            match c {
                '\n' if self.pre > 0 => self.newlines += 1,
                // Browsers show any run of these as one space.
                ' ' | '\t' | '\n' | '\r' | '\x0C' if self.pre == 0 => self.space = true,
                _ => self.push(c),
            }
        }
    }

    fn push(&mut self, c: char) {
        let newlines = std::mem::take(&mut self.newlines);
        let space = std::mem::take(&mut self.space);
        // Nothing to separate at the start, or after an image.
        if let Some(Piece::Text { .. }) = self.pieces.last() {
            if newlines > 0 {
                self.append(&"\n".repeat(newlines));
            } else if space {
                self.append(" ");
            }
        }
        self.append(c.encode_utf8(&mut [0; 4]));
    }

    fn append(&mut self, new: &str) {
        match self.pieces.last_mut() {
            Some(Piece::Text { text }) => text.push_str(new),
            _ => self.pieces.push(Piece::Text { text: new.to_string() }),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn text(text: &str) -> Piece {
        Piece::Text { text: text.to_string() }
    }

    #[test]
    fn reads_text_as_a_browser_would_show_it() {
        for (html, shown) in [
            ("hello", "hello"),
            ("a &lt;b&gt; &amp; &quot;c&quot; &#x1F44B; 👋", "a <b> & \"c\" 👋 👋"),
            ("one<br />two<br><br>four", "one\ntwo\n\nfour"),
            ("  a \n\t b<b> c</b>  ", "a b c"),
            ("<p>one</p>\n<p>two</p><div>three</div>four", "one\ntwo\nthree\nfour"),
            ("<ul><li>one</li><li>two</li></ul>", "one\ntwo"),
            ("<pre>a  b\n  c</pre>d", "a  b\n  c\nd"),
            ("a&nbsp;&nbsp;b", "a\u{a0}\u{a0}b"),
            ("<b>bold</b> <madeup>text</madeup>", "bold text"),
            (r#"see <a href="https://example.com">this <b>page</b></a>."#, "see this page."),
        ] {
            assert_eq!(parse_message(html), [text(shown)], "{html}");
        }
        for nothing in ["", "  ", "<br />", "<p></p>", "<!-- hidden -->"] {
            assert_eq!(parse_message(nothing), [], "{nothing}");
        }
    }

    /// What the official client sends for formatted text.
    #[test]
    fn leaves_out_styles_and_scripts() {
        let html = r#"<!DOCTYPE HTML><html><head><title>t</title><style type="text/css">p { color: red; }</style></head>
            <body><p style="margin: 0">hi<script>alert("<b>no</b>")</script> there</p></body></html>"#;
        assert_eq!(parse_message(html), [text("hi there")]);
    }

    #[test]
    fn says_where_images_were() {
        for html in [r#"a<img src="data:image/png;base64,AAAA" />b"#, r#"a <img src="https://example.com/a.png"> b"#] {
            assert_eq!(parse_message(html), [text("a"), Piece::HiddenImage, text("b")], "{html}");
        }
        assert_eq!(parse_message("<img>"), [Piece::HiddenImage]);
    }

    #[test]
    fn survives_broken_html() {
        for (html, shown) in [
            ("a < b", "a < b"),
            ("</b></p>a</pre>  b", "a\nb"),
            ("<b><i>a</b>b", "ab"),
            ("a & b &madeup; &#xFFFFFFFF;", "a & b &madeup; \u{fffd}"),
            ("a<b", "a"),
            ("a<style>b", "a"),
            ("a<style>/* <!-- */</style>b", "ab"),
            ("a\0b", "ab"),
        ] {
            assert_eq!(parse_message(html), [text(shown)], "{html}");
        }

        let html = r#"<p>é👋&amp;<a href="https://example.com">x</a><pre> <!-- c --><script>s</script><img src="a" /></p>"#;
        for (cut, c) in html.char_indices() {
            parse_message(&html[..cut]);
            parse_message(&html[cut..]);
            parse_message(&format!("{}{}", &html[..cut], &html[cut + c.len_utf8()..]));
        }

        assert_eq!(parse_message(&format!("{}a", "<div><pre>".repeat(100_000))), [text("a")]);
    }
}
