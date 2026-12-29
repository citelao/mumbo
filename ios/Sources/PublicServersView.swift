import SwiftUI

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

struct PublicServer: Codable, Identifiable {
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

/// Pick a region, or search them all. This doesn't contact any of the servers.
struct PublicServersView: View {
    var model: ServerModel
    var list: PublicServerList
    var yourRegion = PublicRegion.yours
    @State var search = ""
    /// Shared by the regions, so the limit is too.
    @State var statuses = ServerStatuses(fetchStats: limited(to: 4) { server in
        try await serverStats(server: server.host, port: server.port)
    })

    var body: some View {
        Group {
            if list.servers != nil {
                loaded
            } else if let failure = list.failure {
                ContentUnavailableView {
                    Label("Couldn’t load the servers", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Try again", action: refresh)
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Public servers")
        .toolbar {
            if list.isLoading {
                ProgressView()
            } else {
                Button("Refresh", systemImage: "arrow.clockwise", action: refresh)
            }
        }
        .task { await list.loadIfNeeded() }
    }

    private func refresh() {
        statuses.clear()
        Task { await list.refresh() }
    }

    private var loaded: some View {
        let matches = (list.servers ?? []).filter { $0.name.localizedCaseInsensitiveContains(search) }
        return List {
            if let failure = list.failure {
                Text("Couldn’t refresh: \(failure)")
                    .foregroundStyle(.red)
            }
            if search.isEmpty {
                regions
            } else {
                ForEach(matches) { server in
                    PublicServerLink(model: model, server: server, detail: Text(server.country))
                }
            }
        }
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
        list.serversByRegion[region] ?? []
    }
}

enum PublicSort: String, CaseIterable {
    case name = "Name"
    case users = "User count"
    case ping = "Ping"
}

struct PublicRegionView: View {
    var model: ServerModel
    var region: PublicRegion
    var statuses: ServerStatuses
    private let countries: [(name: String, servers: [PublicServer])]

    /// Off until you turn it on, for every region.
    @AppStorage("canCheckPublicServers") private var canCheck = false
    @AppStorage("hidesEmptyPublicServers") private var hidesEmpty = false
    /// Goes up each time you pull to refresh, so the rows on screen check again.
    @State private var refreshes = 0
    /// Not saved, or opening a region could contact every server in it.
    @State private var sort: PublicSort
    /// The whole region, once we've checked it all for `sort`. `nil` groups them by country.
    @State private var sorted: [PublicServer]?
    @State private var isCheckingAll = false

    /// Pass the servers in the order to show them.
    init(model: ServerModel, region: PublicRegion, servers: [PublicServer], statuses: ServerStatuses, sort: PublicSort = .name) {
        _sort = State(initialValue: sort)
        self.model = model
        self.region = region
        self.statuses = statuses
        // Only once, since there can be hundreds.
        countries = Dictionary(grouping: servers, by: \.country)
            .map { (name: $0.key, servers: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Only hides servers that told us they're empty, not ones we haven't heard from.
    func countries(hidingEmpty: Bool) -> [(name: String, servers: [PublicServer])] {
        let countries = sorted.map { [(name: "", servers: $0)] } ?? countries
        guard hidingEmpty else { return countries }
        return countries
            .map { country in
                (name: country.name, servers: country.servers.filter { server in
                    if case .online(let stats) = statuses[server.known] { stats.users > 0 } else { true }
                })
            }
            .filter { !$0.servers.isEmpty }
    }

    /// Those that didn't reply go last.
    func sorted(by sort: PublicSort) -> [PublicServer] {
        let servers = countries.flatMap(\.servers).sortedByName
        let online = servers.compactMap { server in
            if case .online(let stats) = statuses[server.known] { (server: server, stats: stats) } else { nil }
        }
        let silent = servers.filter { if case .online = statuses[$0.known] { false } else { true } }
        return online.sorted {
            sort == .ping
                ? $0.stats.pingMs < $1.stats.pingMs
                : ($0.stats.users, $1.stats.pingMs) > ($1.stats.users, $0.stats.pingMs) // then the quickest
        }.map(\.server) + silent
    }

    /// Checks every server before moving any, so they don't jump around as replies come in.
    private func sortAll() async {
        guard canCheck, sort != .name else {
            sort = .name // or turning counts back on would contact them all
            sorted = nil
            isCheckingAll = false
            return
        }
        let unchecked = countries.flatMap(\.servers).map(\.known).filter { statuses[$0] == .checking }
        isCheckingAll = !unchecked.isEmpty
        await statuses.update(unchecked)
        if Task.isCancelled { return }
        withAnimation {
            sorted = sorted(by: sort)
            isCheckingAll = false
        }
    }

    var body: some View {
        let shown = countries(hidingEmpty: canCheck && hidesEmpty)
        List {
            Section {
                Toggle("Fetch user counts", isOn: $canCheck.animation())
                if canCheck {
                    Toggle("Hide empty servers", isOn: $hidesEmpty.animation())
                }
                if isCheckingAll {
                    CheckProgress(servers: countries.flatMap(\.servers), statuses: statuses)
                }
            } footer: {
                Text("Fetching user counts shares your IP address with each server.")
            }
            if shown.isEmpty {
                Text("Nobody’s on these servers right now.")
                    .foregroundStyle(.secondary)
            }
            ForEach(shown, id: \.name) { country in
                Section {
                    ForEach(country.servers) { server in
                        PublicServerRow(
                            model: model, server: server, statuses: statuses, canCheck: canCheck,
                            checksItself: sort == .name, showsCountry: sorted != nil, refreshes: refreshes)
                    }
                } header: {
                    if countries.count > 1 && sorted == nil { Text(country.name) }
                }
            }
            Section {} footer: {
                Text(PublicServer.disclaimer)
            }
        }
        .navigationTitle(region.rawValue)
        .refreshable {
            guard canCheck else { return }
            statuses.clear() // the rest check again when you scroll to them
            refreshes += 1
        }
        .task(id: [sort.rawValue, "\(canCheck)", "\(refreshes)"]) { await sortAll() }
        .toolbar {
            Menu("Sort", systemImage: "arrow.up.arrow.down") {
                Picker("Sort by", selection: $sort) {
                    ForEach(PublicSort.allCases, id: \.self) { sort in
                        Text(sort.rawValue).selectionDisabled(sort != .name && !canCheck)
                    }
                }
                if !canCheck { Text("To sort by user count or ping, turn on “Fetch user counts”.") }
            }
        }
    }
}

/// Its own view, so a reply redraws this rather than the whole list.
private struct CheckProgress: View {
    var servers: [PublicServer]
    var statuses: ServerStatuses

    var body: some View {
        let checked = servers.filter { statuses[$0.known] != .checking }.count
        ProgressView(value: Double(checked), total: Double(servers.count)) {
            Text("Checked \(checked) of \(servers.count)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

/// Its own view, so a reply redraws the rows on screen rather than the whole list.
private struct PublicServerRow: View {
    var model: ServerModel
    var server: PublicServer
    var statuses: ServerStatuses
    var canCheck: Bool
    /// Not when the whole region is being checked anyway, or we'd contact it twice.
    var checksItself: Bool
    var showsCountry: Bool
    var refreshes: Int

    var body: some View {
        let status = statuses[server.known]
        let country = showsCountry ? "\(server.country) · " : ""
        PublicServerLink(
            model: model,
            server: server,
            detail: canCheck ? Text(country + status.summary).accessibilityLabel(country + status.spokenSummary) : nil)
        // Cancelled when the row scrolls away, or you turn it off.
        .task(id: [canCheck && checksItself ? 1 : 0, refreshes]) {
            guard canCheck, checksItself, statuses[server.known] == .checking else { return }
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
                    .lineLimit(2) // some are very long
                detail
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

extension PublicServer {
    static let disclaimer = "mumbo does not run these servers or maintain this list."
}

#Preview("Main menu, no servers") {
    MainMenu(model: .mock(recentServers: []), publicServers: .mock)
}

#Preview("Main menu, recent servers") {
    MainMenu(model: .mock(recentServers: KnownServer.mocks), statuses: .mock, publicServers: .mock)
}

#Preview("Regions") {
    NavigationStack {
        PublicServersView(model: .mock(recentServers: []), list: .mock, statuses: .publicMock)
    }
}

#Preview("Regions, couldn’t load") {
    NavigationStack {
        PublicServersView(model: .mock(recentServers: []), list: .failingMock)
    }
}

#Preview("Search") {
    NavigationStack {
        PublicServersView(model: .mock(recentServers: []), list: .mock, search: "game", statuses: .publicMock)
    }
}

#Preview("Region, with user counts") {
    NavigationStack { PublicRegionView.mock(.europe) }
        .defaultAppStorage(.mock(canCheckPublicServers: true))
}

#Preview("Region, by user count") {
    NavigationStack { PublicRegionView.mock(.europe, sort: .users) }
        .defaultAppStorage(.mock(canCheckPublicServers: true))
}

#Preview("Region, hiding empty servers") {
    NavigationStack { PublicRegionView.mock(.europe) }
        .defaultAppStorage(.mock(canCheckPublicServers: true, hidesEmptyPublicServers: true))
}

#Preview("Region") {
    NavigationStack { PublicRegionView.mock(.europe) }
        .defaultAppStorage(.mock(canCheckPublicServers: false))
}
