import Foundation

/// Turns what someone typed into XHTML, which Mumble messages are sent as. Web addresses become links,
/// as other clients don't make them tappable otherwise.
func xhtml(fromPlainText text: String) -> String {
    let detector = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    let links = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        .compactMap { Range($0.range, in: text) }
        // It also finds "example.com" and email addresses, but we only link what's already a full address.
        .filter { text[$0].hasPrefix("https://") || text[$0].hasPrefix("http://") }

    var xhtml = ""
    var rest = text[...]
    for link in links {
        let url = escape(text[link])
        xhtml += escape(rest[..<link.lowerBound]) + "<a href=\"\(url)\">\(url)</a>"
        rest = rest[link.upperBound...]
    }
    xhtml += escape(rest)
    return xhtml.replacing(#/\R/#, with: "<br />")
}

/// By hand, as iOS has nothing built in for this.
private func escape(_ text: Substring) -> String {
    // `&` goes first, or it would change the others.
    [("&", "&amp;"), ("<", "&lt;"), (">", "&gt;"), ("\"", "&quot;")].reduce(String(text)) { text, escape in
        // Literal, or it would miss a character with an accent on it, like "<́".
        text.replacingOccurrences(of: escape.0, with: escape.1, options: .literal)
    }
}
