import Foundation
import Observation
import os

/// Mumble's list of public servers. Downloaded only when you ask to see it, then kept for a day, like Mumble's own app.
@MainActor @Observable
final class PublicServerList {
    struct Saved: Codable {
        var date: Date
        var servers: [PublicServer]
    }

    private static let logger = Logger(category: "PublicServerList")
    private static let maxAge: TimeInterval = 24 * 60 * 60

    /// By name. `nil` until we have some, even if they're old.
    private(set) var servers: [PublicServer]?
    private(set) var serversByRegion: [PublicRegion: [PublicServer]] = [:]
    private(set) var isLoading = false
    /// Why the last download didn't work.
    private(set) var failure: String?

    private var saved: Saved? {
        didSet {
            // Sorted here, only when they change, since there are hundreds.
            servers = saved?.servers.sortedByName
            serversByRegion = [:]
            for server in servers ?? [] {
                if let region = server.region { serversByRegion[region, default: []].append(server) }
            }
        }
    }
    private let file: URL
    private let download: () async throws -> [PublicServer]

    init(
        file: URL = .cachesDirectory.appending(path: "publicServers.json"),
        download: @escaping () async throws -> [PublicServer] = PublicServer.download
    ) {
        self.file = file
        self.download = download
    }

    func loadIfNeeded() async {
        if saved == nil { saved = readFile() }
        if let saved, abs(saved.date.timeIntervalSinceNow) < Self.maxAge { return }
        await refresh()
    }

    /// Keeps the servers we have if it doesn't work.
    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        failure = nil
        do {
            let saved = Saved(date: .now, servers: try await download())
            self.saved = saved
            writeFile(saved)
        } catch {
            // If you've only left the screen, there's nothing to report.
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    /// `nil` if there isn't one, or we can't read it (which is logged). We can always download it again.
    private func readFile() -> Saved? {
        do {
            return try JSONDecoder().decode(Saved.self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            Self.logger.error("Couldn't read the saved list: \(error, privacy: .public)")
            return nil
        }
    }

    private func writeFile(_ saved: Saved) {
        do {
            try JSONEncoder().encode(saved).write(to: file, options: .atomic)
        } catch {
            Self.logger.error("Couldn't save the list: \(error, privacy: .public)")
        }
    }
}

extension PublicServer {
    /// Must be asked for with gzip, or it answers with a 501. `URLSession` does that for us.
    private static let listURL = URL(string: "https://publist.mumble.info/v1/list")!

    static func download() async throws -> [PublicServer] {
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: listURL, timeoutInterval: 15))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try parse(data)
    }

    /// Reads `<servers><server name="…" country_code="DE" ip="example.com" port="64738" …/></servers>`.
    static func parse(_ xml: Data) throws -> [PublicServer] {
        let reader = ListReader()
        let parser = XMLParser(data: xml)
        parser.delegate = reader
        guard parser.parse(), reader.foundList else { throw parser.parserError ?? URLError(.cannotParseResponse) }
        return reader.servers
    }

    /// `nil` if something we need is missing or wrong. People fill these in themselves.
    init?(attributes: [String: String]) {
        guard let name = attributes["name"]?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
              let host = attributes["ip"], !host.isEmpty,
              let port = attributes["port"].flatMap(UInt16.init), port != 0,
              let countryCode = attributes["country_code"], !countryCode.isEmpty
        else { return nil }
        self.init(name: name, countryCode: countryCode, host: host, port: port)
    }
}

private final class ListReader: NSObject, XMLParserDelegate {
    var foundList = false
    var servers: [PublicServer] = []
    private var ids: Set<PublicServer.ID> = []

    func parser(
        _ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String]
    ) {
        switch element {
        case "servers": foundList = true
        case "server":
            // Leave out a bad one or a repeat, rather than lose the whole list.
            guard let server = PublicServer(attributes: attributes), ids.insert(server.id).inserted else { return }
            servers.append(server)
        default: break
        }
    }
}
