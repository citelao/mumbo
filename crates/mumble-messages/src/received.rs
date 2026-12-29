//! Turns the HTML of a received message into pieces an app can draw itself,
//! without a web view.
//!
//! Anyone on the server can send us any HTML, so nothing here loads anything or
//! trusts what a message says about itself. We only use html5ever's tokenizer,
//! not its tree: it accepts any input, and deep nesting can't overflow the stack.

use std::cell::RefCell;
use std::io::Cursor;

use data_url::DataUrl;
use html5ever::tokenizer::states::RawKind;
use html5ever::tokenizer::{BufferQueue, Tag, TagKind, Token, TokenSink, TokenSinkResult, Tokenizer};
use image::{ImageFormat, ImageReader};

/// Bigger images are hidden. Servers allow 128 KiB by default, but can allow
/// any size.
const MAX_IMAGE_BYTES: usize = 16 * 1024 * 1024;
/// A small file can decode to a huge picture, which would use up our memory.
const MAX_IMAGE_PIXELS: u64 = 25_000_000;

#[derive(Clone, Debug, PartialEq)]
pub enum Piece {
    Text {
        text: String,
        /// Always http, https or mailto.
        link: Option<String>,
    },
    /// A PNG, JPEG, GIF or WebP file. Only its header has been checked, so
    /// decoding the rest can still fail.
    Image { data: Vec<u8>, width: u32, height: u32 },
    /// An image we won't show: from the internet, too big, or not one we know.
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
    link: Option<String>,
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
            "a" => self.link = if is_start { attribute(tag, "href").and_then(allowed_link) } else { None },
            "img" if is_start => {
                let image = attribute(tag, "src").and_then(read_image).unwrap_or(Piece::HiddenImage);
                self.pieces.push(image);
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
        if let Some(Piece::Text { link, .. }) = self.pieces.last() {
            // The gap before or after a link isn't part of it.
            let link = if *link == self.link { link.clone() } else { None };
            if newlines > 0 {
                self.append(&"\n".repeat(newlines), link);
            } else if space {
                self.append(" ", link);
            }
        }
        self.append(c.encode_utf8(&mut [0; 4]), self.link.clone());
    }

    fn append(&mut self, new: &str, new_link: Option<String>) {
        match self.pieces.last_mut() {
            Some(Piece::Text { text, link }) if *link == new_link => text.push_str(new),
            _ => self.pieces.push(Piece::Text { text: new.to_string(), link: new_link }),
        }
    }
}

fn attribute<'a>(tag: &'a Tag, name: &str) -> Option<&'a str> {
    tag.attrs.iter().find(|a| a.name.local.as_ref() == name).map(|a| a.value.as_ref())
}

/// The same links as on desktop (`openChatLink`). Others could run something,
/// or open another app.
fn allowed_link(href: &str) -> Option<String> {
    let href = href.trim();
    let lowercase = href.to_ascii_lowercase();
    ["http://", "https://", "mailto:"]
        .iter()
        .any(|scheme| lowercase.starts_with(scheme))
        .then(|| href.to_string())
}

/// `None` if we shouldn't show it. Only reads images inside the message itself,
/// so senders can't make us load anything, which would tell them our address.
fn read_image(src: &str) -> Option<Piece> {
    // base64 is 4/3 the size. Its symbols can each be written as 3 characters (`%2B`).
    if src.len() > MAX_IMAGE_BYTES * 4 {
        return None;
    }
    let (data, _fragment) = DataUrl::process(src).ok()?.decode_to_vec().ok()?;
    if data.len() > MAX_IMAGE_BYTES {
        return None;
    }

    // Goes by the data itself, not the type the message claims.
    let reader = ImageReader::new(Cursor::new(&data)).with_guessed_format().ok()?;
    let (ImageFormat::Png | ImageFormat::Jpeg | ImageFormat::Gif | ImageFormat::WebP) = reader.format()? else {
        return None;
    };
    let (width, height) = reader.into_dimensions().ok()?;
    if width == 0 || height == 0 || u64::from(width) * u64::from(height) > MAX_IMAGE_PIXELS {
        return None;
    }
    Some(Piece::Image { data, width, height })
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::{Engine, engine::general_purpose::STANDARD};
    use image::DynamicImage;

    fn text(text: &str) -> Piece {
        Piece::Text { text: text.to_string(), link: None }
    }

    fn link(text: &str, url: &str) -> Piece {
        Piece::Text { text: text.to_string(), link: Some(url.to_string()) }
    }

    fn encoded(format: ImageFormat) -> Vec<u8> {
        let mut data = Vec::new();
        DynamicImage::new_rgb8(4, 3).write_to(&mut Cursor::new(&mut data), format).unwrap();
        data
    }

    fn img(mime: &str, data: &[u8]) -> String {
        format!(r#"<img src="data:{mime};base64,{}" />"#, STANDARD.encode(data))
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
    fn keeps_links_to_websites_and_email() {
        assert_eq!(
            parse_message(r#"see <a href="https://example.com/?a=1&amp;b=2">this <b>page</b></a> or <a href="MAILTO:a@example.com">ask</a>"#),
            [
                text("see "),
                link("this page", "https://example.com/?a=1&b=2"),
                text(" or "),
                link("ask", "MAILTO:a@example.com"),
            ]
        );
    }

    #[test]
    fn other_links_are_just_text() {
        for href in [
            "javascript:alert(1)", " JavaScript:alert(1)", "java\nscript:alert(1)", "&#106;avascript:alert(1)",
            "file:///etc/passwd", "tel:123", "mumble://example.com", "//example.com", "/path", "",
            "data:text/html,https://example.com",
        ] {
            assert_eq!(parse_message(&format!(r#"<a href="{href}">x</a>"#)), [text("x")], "{href}");
        }
        assert_eq!(parse_message("<a>x</a>"), [text("x")]);
    }

    #[test]
    fn reads_images_inside_the_message() {
        for format in [ImageFormat::Png, ImageFormat::Jpeg, ImageFormat::Gif, ImageFormat::WebP] {
            let data = encoded(format);
            let html = format!("a {} b", img(format.to_mime_type(), &data));
            assert_eq!(
                parse_message(&html),
                [text("a"), Piece::Image { data, width: 4, height: 3 }, text("b")],
                "{format:?}"
            );
        }
    }

    /// The official client escapes base64's `+`, `/` and `=`.
    #[test]
    fn reads_images_from_the_official_client() {
        let data = encoded(ImageFormat::Png);
        let base64 = STANDARD.encode(&data).replace('+', "%2B").replace('/', "%2F").replace('=', "%3D");
        assert!(base64.contains('%'));
        assert_eq!(
            parse_message(&format!(r#"<img src="data:image/PNG;base64,{base64}"/>"#)),
            [Piece::Image { data, width: 4, height: 3 }]
        );
    }

    #[test]
    fn hides_images_from_anywhere_else() {
        for src in [
            "https://example.com/a.png", "http://example.com/a.png", "//example.com/a.png", "a.png",
            "file:///a.png", "", "data:", "data:image/png;base64,!!!", "data:image/png;base64,",
        ] {
            assert_eq!(parse_message(&format!(r#"<img src="{src}">"#)), [Piece::HiddenImage], "{src}");
        }
        assert_eq!(parse_message("<img>"), [Piece::HiddenImage]);
    }

    #[test]
    fn hides_other_types_whatever_they_claim_to_be() {
        let svg = br#"<svg xmlns="http://www.w3.org/2000/svg"><image href="https://example.com/a.png"/></svg>"#;
        assert_eq!(parse_message(&img("image/svg+xml", svg)), [Piece::HiddenImage]);
        assert_eq!(parse_message(&img("image/png", svg)), [Piece::HiddenImage]);
        assert_eq!(parse_message(&img("image/png", &encoded(ImageFormat::Bmp))), [Piece::HiddenImage]);
    }

    #[test]
    fn hides_images_too_big_to_show() {
        // A PNG's width and height are the 4 bytes at 16 and 20, then a checksum
        // of the header at 29.
        let mut bomb = encoded(ImageFormat::Png);
        bomb[16..20].copy_from_slice(&50_000u32.to_be_bytes());
        bomb[20..24].copy_from_slice(&50_000u32.to_be_bytes());
        let checksum = crc32(&bomb[12..29]);
        bomb[29..33].copy_from_slice(&checksum.to_be_bytes());
        let dimensions = ImageReader::with_format(Cursor::new(&bomb), ImageFormat::Png).into_dimensions();
        assert_eq!(dimensions.unwrap(), (50_000, 50_000), "should only be hidden for its size");
        assert_eq!(parse_message(&img("image/png", &bomb)), [Piece::HiddenImage]);

        let mut long = encoded(ImageFormat::Png);
        long.resize(MAX_IMAGE_BYTES + 1, 0);
        assert_eq!(parse_message(&img("image/png", &long)), [Piece::HiddenImage]);
        long.truncate(MAX_IMAGE_BYTES);
        assert!(matches!(parse_message(&img("image/png", &long))[..], [Piece::Image { .. }]));
    }

    fn crc32(data: &[u8]) -> u32 {
        !data.iter().fold(!0, |crc, byte| {
            (0..8).fold(crc ^ u32::from(*byte), |crc, _| (crc >> 1) ^ (0xEDB8_8320 & (crc & 1).wrapping_neg()))
        })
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

        let html = format!(
            r#"<p>é👋&amp;<a href="https://example.com">x</a><pre> <!-- c --><script>s</script>{}</p>"#,
            img("image/png", &encoded(ImageFormat::Png))
        );
        for (cut, c) in html.char_indices() {
            parse_message(&html[..cut]);
            parse_message(&html[cut..]);
            parse_message(&format!("{}{}", &html[..cut], &html[cut + c.len_utf8()..]));
        }

        assert_eq!(parse_message(&format!("{}a", "<div><pre>".repeat(100_000))), [text("a")]);
    }
}
