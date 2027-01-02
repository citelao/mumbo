//! Turns the HTML of a received message into blocks an app can draw itself,
//! without a web view.
//!
//! Anyone on the server can send us any HTML. We only read it: nothing here runs
//! scripts, applies styles or loads anything.

use ego_tree::iter::Edge;
use html5ever::local_name;
use scraper::{Html, Node, node::Element};
use url::Url;

/// Part of a message. Blocks go below each other.
#[derive(Clone, Debug, PartialEq)]
pub enum Block {
    /// One or more lines of text.
    Text { spans: Vec<Span> },
    /// An image, which we can't show yet.
    Image,
}

/// Some text that's all the same link, or not a link.
#[derive(Clone, Debug, PartialEq)]
pub struct Span {
    pub text: String,
    /// Always http, https or mailto.
    pub link: Option<String>,
}

pub fn parse_message(html: &str) -> Vec<Block> {
    let html = Html::parse_document(html);
    let mut reader = Reader::default();
    // Visits each element twice, before and after its contents. It isn't
    // recursive, so deeply nested messages can't overflow the stack.
    for edge in html.tree.root().traverse() {
        match edge {
            Edge::Open(node) => match node.value() {
                Node::Text(text) => reader.text(text),
                Node::Element(element) => reader.open(element),
                _ => {}
            },
            Edge::Close(node) => {
                if let Node::Element(element) = node.value() {
                    reader.close(element);
                }
            }
        }
    }
    reader.blocks
}

/// Whether an element has one of these HTML tags. `local_name!` only knows real HTML
/// names, so a typo won't compile.
macro_rules! has_tag {
    ($element:expr, $($name:tt)|+) => {
        matches!($element.name.local, $(local_name!($name))|+)
    };
}

// How browsers show each element, from the HTML standard's default stylesheet:
// https://html.spec.whatwg.org/multipage/rendering.html. We treat anything else
// as part of the line it's in, so we'd still show its text.

/// `display: none`.
fn is_hidden(element: &Element) -> bool {
    has_tag!(
        element,
        "area" | "base" | "basefont" | "datalist" | "head" | "link" | "meta" | "noembed" | "noframes" | "param" | "rp"
            | "script" | "style" | "template" | "title"
            // Only if scripts can run, but the parser assumes they can.
            | "noscript"
    )
}

/// `display: block`, or another value that starts a new line.
fn is_block(element: &Element) -> bool {
    is_preformatted(element) || has_tag!(
        element,
        // The page and flow content
        "html" | "body" | "address" | "blockquote" | "center" | "dialog" | "div" | "figure" | "figcaption" | "footer"
            | "form" | "header" | "hr" | "legend" | "main" | "p" | "search"
            // Sections and headings
            | "article" | "aside" | "h1" | "h2" | "h3" | "h4" | "h5" | "h6" | "hgroup" | "nav" | "section"
            // Lists
            | "dir" | "dd" | "dl" | "dt" | "menu" | "ol" | "ul" | "li"
            // Tables
            | "table" | "caption" | "colgroup" | "col" | "thead" | "tbody" | "tfoot" | "tr"
            // Form controls and details
            | "fieldset" | "details" | "summary" | "optgroup" | "option"
    )
}

/// `white-space: pre`, where spaces and line breaks count.
fn is_preformatted(element: &Element) -> bool {
    has_tag!(element, "listing" | "plaintext" | "pre" | "xmp")
}

#[derive(Default)]
struct Reader {
    blocks: Vec<Block>,
    /// Where the link we're in goes.
    link: Option<String>,
    /// How many hidden elements we're in.
    hidden: usize,
    /// How many preformatted elements we're in.
    pre: usize,

    // What to put before the next text, if there is any.
    newlines: usize,
    space: bool,
}

impl Reader {
    fn open(&mut self, element: &Element) {
        if is_block(element) {
            self.newlines = self.newlines.max(1);
        }
        match element.name.local {
            _ if is_hidden(element) => self.hidden += 1,
            _ if is_preformatted(element) => self.pre += 1,
            local_name!("a") => self.link = element.attr("href").and_then(allowed_link),
            local_name!("br") => self.newlines += 1,
            local_name!("td") | local_name!("th") => self.space = true,
            local_name!("img") => {
                self.blocks.push(Block::Image);
                self.newlines = 0; // images get a line of their own anyway
                self.space = false;
            }
            _ => {}
        }
    }

    fn close(&mut self, element: &Element) {
        if is_block(element) {
            self.newlines = self.newlines.max(1);
        }
        match element.name.local {
            _ if is_hidden(element) => self.hidden -= 1,
            _ if is_preformatted(element) => self.pre -= 1,
            local_name!("a") => self.link = None, // links can't be inside each other
            _ => {}
        }
    }

    fn text(&mut self, text: &str) {
        if self.hidden > 0 {
            return;
        }
        if self.pre > 0 {
            for (i, line) in text.split('\n').enumerate() {
                self.newlines += usize::from(i > 0);
                self.append(line);
            }
            return;
        }
        // Browsers show any run of whitespace as one space. That's only ASCII's, so `&nbsp;` is kept.
        self.space |= text.starts_with(|c: char| c.is_ascii_whitespace());
        for word in text.split_ascii_whitespace() {
            self.append(word);
            self.space = true; // before the next word
        }
        self.space = text.ends_with(|c: char| c.is_ascii_whitespace());
    }

    fn append(&mut self, new: &str) {
        if new.is_empty() {
            return;
        }
        let newlines = std::mem::take(&mut self.newlines);
        let space = std::mem::take(&mut self.space);
        // Nothing to separate at the start, or after an image.
        if let Some(Block::Text { spans }) = self.blocks.last() {
            // The gap before or after a link isn't part of it.
            let in_link = spans.last().is_some_and(|last| last.link == self.link);
            let link = if in_link { self.link.clone() } else { None };
            if newlines > 0 {
                self.push(&"\n".repeat(newlines), link);
            } else if space {
                self.push(" ", link);
            }
        }
        self.push(new, self.link.clone());
    }

    fn push(&mut self, text: &str, link: Option<String>) {
        if !matches!(self.blocks.last(), Some(Block::Text { .. })) {
            self.blocks.push(Block::Text { spans: Vec::new() });
        }
        let Some(Block::Text { spans }) = self.blocks.last_mut() else { unreachable!() };
        match spans.last_mut() {
            Some(last) if last.link == link => last.text.push_str(text),
            _ => spans.push(Span { text: text.to_string(), link }),
        }
    }
}

/// Only links to websites and email, like on desktop (`openChatLink`). Anyone can
/// send us a link, and its text can say it goes somewhere else. Tapping one with
/// another scheme could act in another app, e.g. run a shortcut or start a call.
fn allowed_link(href: &str) -> Option<String> {
    let url = Url::parse(href).ok()?;
    // Not `href`, which other code might read differently from how we just did.
    matches!(url.scheme(), "http" | "https" | "mailto").then(|| url.into())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn text(text: &str) -> Block {
        Block::Text { spans: vec![plain(text)] }
    }

    fn plain(text: &str) -> Span {
        Span { text: text.to_string(), link: None }
    }

    fn link(text: &str, url: &str) -> Span {
        Span { text: text.to_string(), link: Some(url.to_string()) }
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
            ("<section>one</section><dl><dt>two</dt><dd>three</dd></dl>", "one\ntwo\nthree"),
            ("<table><caption>one</caption><tr><td>two</td><td>three</td></tr></table>", "one\ntwo three"),
            ("<xmp>a  <b></xmp>c", "a  <b>\nc"),
            ("<textarea>one</textarea><datalist>two</datalist>", "one"),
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
            [Block::Text {
                spans: vec![
                    plain("see "),
                    link("this page", "https://example.com/?a=1&b=2"),
                    plain(" or "),
                    link("ask", "mailto:a@example.com"),
                ]
            }]
        );
    }

    #[test]
    fn reads_links_like_a_browser() {
        for href in ["https://example.com/a", " HTTPS://Example.com/a ", "ht\ntps://example.com/a", "https:example.com/a"] {
            let html = format!(r#"<a href="{href}">x</a>"#);
            let spans = vec![link("x", "https://example.com/a")];
            assert_eq!(parse_message(&html), [Block::Text { spans }], "{href:?}");
        }
    }

    #[test]
    fn other_links_are_just_text() {
        for href in [
            "javascript:alert(1)", " JavaScript:alert(1)", "java\nscript:alert(1)", "&#106;avascript:alert(1)",
            "file:///etc/passwd", "tel:123", "mumble://example.com", "//example.com", "/path", "",
            "data:text/html,https://example.com", "https://", "https://exa mple.com", "https://example.com:port",
        ] {
            assert_eq!(parse_message(&format!(r#"<a href="{href}">x</a>"#)), [text("x")], "{href}");
        }
        assert_eq!(parse_message("<a>x</a>"), [text("x")]);
    }

    #[test]
    fn says_where_images_were() {
        for html in [r#"a<img src="data:image/png;base64,AAAA" />b"#, r#"a <img src="https://example.com/a.png"> b"#] {
            assert_eq!(parse_message(html), [text("a"), Block::Image, text("b")], "{html}");
        }
        assert_eq!(parse_message("<img>"), [Block::Image]);
    }

    #[test]
    fn survives_broken_html() {
        for (html, shown) in [
            ("a < b", "a < b"),
            ("</b></p>a</pre>  b", "a b"),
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

        assert_eq!(parse_message(&format!("{}a", "<b>".repeat(100_000))), [text("a")]);
    }
}
