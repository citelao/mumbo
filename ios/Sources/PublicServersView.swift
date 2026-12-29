import SwiftUI

// A mockup: the servers and their numbers are made up. The regions and the checking are real.

enum PublicRegion: String, CaseIterable {
    case northAmerica = "North America"
    case europe = "Europe"
    case asia = "Asia"
    case southAmerica = "South America"
    case oceania = "Oceania"
    case africa = "Africa"

    init?(countryCode: String) {
        let country = Locale.Region(countryCode)
        // These are the UN's codes; it counts the Americas as one continent.
        switch country.continent?.identifier {
        case "019": self = country.containingRegion?.identifier == "005" ? .southAmerica : .northAmerica
        case "150": self = .europe
        case "142": self = .asia
        case "009": self = .oceania
        case "002": self = .africa
        default: return nil
        }
    }

    /// A guess from your phone's settings, so we don't have to ask where you are.
    static var yours: PublicRegion? {
        Locale.current.region.flatMap { PublicRegion(countryCode: $0.identifier) }
    }
}

struct PublicServer: Identifiable {
    var name: String
    var countryCode: String
    var host: String
    var port: UInt16?

    var id: String { "\(host):\(port ?? 0)" }
    var region: PublicRegion? { PublicRegion(countryCode: countryCode) }
    var country: String { Locale.current.localizedString(forRegionCode: countryCode) ?? countryCode }
    /// Without a username, since you haven't picked one.
    var known: KnownServer { KnownServer(host: host, port: port, username: "") }
}

extension [PublicServer] {
    /// Not by how busy they are: we'd have to check them all, and they'd jump around.
    var sortedByName: [PublicServer] {
        sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// Runs only a few at once. The rest wait their turn, or stop waiting if they're cancelled.
@MainActor func limited(to count: Int, _ fetch: @escaping FetchStats) -> FetchStats {
    var running = 0
    return { server in
        while running >= count { try await Task.sleep(for: .milliseconds(50)) }
        try Task.checkCancellation()
        running += 1
        defer { running -= 1 }
        return try await fetch(server)
    }
}

/// Pick a region, or search them all. This doesn't contact any servers.
struct PublicServersView: View {
    var model: ServerModel
    var servers: [PublicServer]
    var yourRegion = PublicRegion.yours
    @State var search = ""
    /// Shared by the regions, so the limit is too.
    @State var statuses = ServerStatuses(fetchStats: limited(to: 4, PublicServer.mockStats))

    private var matches: [PublicServer] {
        servers.filter { $0.name.localizedCaseInsensitiveContains(search) }.sortedByName
    }

    var body: some View {
        List {
            if search.isEmpty {
                regions
            } else {
                ForEach(matches) { server in
                    PublicServerLink(model: model, server: server, detail: Text(server.country))
                }
            }
        }
        .navigationTitle("Public servers")
        .searchable(text: $search, prompt: "Search all regions")
        .overlay {
            if !search.isEmpty && matches.isEmpty { ContentUnavailableView.search(text: search) }
        }
    }

    @ViewBuilder private var regions: some View {
        if let yourRegion, !servers(in: yourRegion).isEmpty {
            Section("Your region") { link(to: yourRegion) }
        }
        Section {
            ForEach(PublicRegion.allCases.filter { $0 != yourRegion && !servers(in: $0).isEmpty }, id: \.self, content: link)
        } header: {
            if yourRegion != nil { Text("Other regions") }
        } footer: {
            Text(PublicServer.disclaimer)
        }
    }

    private func link(to region: PublicRegion) -> some View {
        NavigationLink {
            PublicRegionView(model: model, region: region, servers: servers(in: region), statuses: statuses)
        } label: {
            LabeledContent(region.rawValue) {
                Text("^[\(servers(in: region).count) server](inflect: true)") // "1 server", "2 servers"
            }
        }
    }

    private func servers(in region: PublicRegion) -> [PublicServer] {
        servers.filter { $0.region == region }
    }
}

struct PublicRegionView: View {
    var model: ServerModel
    var region: PublicRegion
    var servers: [PublicServer]
    var statuses: ServerStatuses

    /// Off until you turn it on, for every region.
    @AppStorage("canCheckPublicServers") private var canCheck = false

    private var countries: [(name: String, servers: [PublicServer])] {
        Dictionary(grouping: servers, by: \.country)
            .map { (name: $0.key, servers: $0.value.sortedByName) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        List {
            Section {
                Toggle("Show who’s online", isOn: $canCheck)
            } footer: {
                Text("Contacts the servers you’re looking at, which shares your IP address with them.")
            }
            ForEach(countries, id: \.name) { country in
                Section {
                    ForEach(country.servers, content: row)
                } header: {
                    if countries.count > 1 { Text(country.name) }
                }
            }
            Section {} footer: {
                Text(PublicServer.disclaimer)
            }
        }
        .navigationTitle(region.rawValue)
    }

    private func row(for server: PublicServer) -> some View {
        let status = statuses[server.known]
        return PublicServerLink(
            model: model,
            server: server,
            detail: canCheck ? Text(status.summary).accessibilityLabel(status.spokenSummary) : nil)
        // Cancelled when the row scrolls away, or you turn it off.
        .task(id: canCheck) {
            guard canCheck, statuses[server.known] == .checking else { return }
            await statuses.update([server.known])
        }
    }
}

/// Opens the form with the server's address filled in.
private struct PublicServerLink: View {
    var model: ServerModel
    var server: PublicServer
    var detail: Text?

    var body: some View {
        NavigationLink {
            AddServerView(model: model, login: ServerLogin(server: server.host, port: server.port, username: ""))
                .onAppear { model.dismissFailure() } // it's about another attempt
        } label: {
            VStack(alignment: .leading) {
                Text(server.name).bold()
                detail
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

extension PublicServer {
    static let disclaimer = "mumbo doesn’t run or check these servers."
}

#Preview("Main menu, no servers") {
    MainMenu(model: .mock(recentServers: []), publicServers: PublicServer.mocks)
}

#Preview("Main menu, recent servers") {
    MainMenu(model: .mock(recentServers: KnownServer.mocks), statuses: .mock, publicServers: PublicServer.mocks)
}

#Preview("Regions") {
    NavigationStack {
        PublicServersView(model: .mock(recentServers: []), servers: PublicServer.mocks)
    }
}

#Preview("Search") {
    NavigationStack {
        PublicServersView(model: .mock(recentServers: []), servers: PublicServer.mocks, search: "game")
    }
}

#Preview("Region, showing who’s online") {
    NavigationStack { PublicRegionView.mock(.europe) }
        .defaultAppStorage(.mock(canCheckPublicServers: true))
}

#Preview("Region") {
    NavigationStack { PublicRegionView.mock(.europe) }
        .defaultAppStorage(.mock(canCheckPublicServers: false))
}
