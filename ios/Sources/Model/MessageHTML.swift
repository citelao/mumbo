import Foundation

extension String {
    /// This text as the HTML that Mumble messages are made of, with its web and email addresses as links.
    /// It's well-formed XML too, which servers need.
    var messageHTML: String {
        // Other clients only make an address tappable if it's sent as a link.
        let detector = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        var html = ""
        var end = startIndex // of what we've turned into HTML
        for match in detector.matches(in: self, range: NSRange(startIndex..., in: self)) {
            guard let range = Range(match.range, in: self), let url = match.url,
                // It also finds other apps' links, which we wouldn't open ourselves.
                ["http", "https", "mailto"].contains(url.scheme?.lowercased())
            else { continue }
            html += self[end..<range.lowerBound].escapedForHTML
            html += "<a href=\"\(url.absoluteString[...].escapedForHTML)\">\(self[range].escapedForHTML)</a>"
            end = range.upperBound
        }
        return html + self[end...].escapedForHTML
    }
}

private extension Substring {
    var escapedForHTML: String {
        split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { line in
                line.unicodeScalars.map { scalar in
                    switch scalar {
                    case "&": "&amp;"
                    case "<": "&lt;"
                    case ">": "&gt;"
                    case "\"": "&quot;"
                    // XML doesn't allow these, even escaped.
                    case "\0"..<"\t", "\u{b}"..<" ", "\u{fffe}", "\u{ffff}": ""
                    default: String(scalar)
                    }
                }.joined()
            }
            .joined(separator: "<br />")
    }
}
