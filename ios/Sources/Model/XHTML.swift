import Foundation

/// Turns what someone typed into XHTML, which Mumble messages are sent as. Websites become links, as
/// other clients don't make them tappable otherwise.
func xhtml(fromPlainText text: String) -> String {
    let detector = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    var xhtml = ""
    var rest = text[...]
    for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
        // It also finds email addresses and links to other apps.
        guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased()),
            let range = Range(match.range, in: text)
        else { continue }
        // What was typed may not be a full address, e.g. "example.com".
        xhtml += escape(rest[..<range.lowerBound])
            + "<a href=\"\(escape(url.absoluteString))\">\(escape(text[range]))</a>"
        rest = rest[range.upperBound...]
    }
    xhtml += escape(rest)
    return xhtml.replacing(#/\R/#, with: "<br />")
}

/// By hand, as iOS has nothing built in for this.
private func escape(_ text: some StringProtocol) -> String {
    // `&` goes first, or it would change the others.
    [("&", "&amp;"), ("<", "&lt;"), (">", "&gt;"), ("\"", "&quot;")].reduce(String(text)) { text, escape in
        // Literal, or it would miss a character with an accent on it, like "<́".
        text.replacingOccurrences(of: escape.0, with: escape.1, options: .literal)
    }
}
