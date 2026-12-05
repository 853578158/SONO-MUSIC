import Foundation
import Combine
import CryptoKit

struct AlbumCoverPreferences: Equatable, Sendable {
    static let qualityKey = "albumCoverHighQuality"
    static let sourceKey = "albumCoverArchive"
    static let changed = Notification.Name("SonoAlbumCoverPreferencesChanged")
    var high: Bool
    var archive: Bool

    static var current: Self {
        let defaults = PerformanceEnvironment.defaults
        return Self(high: defaults.bool(forKey: qualityKey), archive: defaults.bool(forKey: sourceKey))
    }

    static func isPlaceholder(_ url: URL?) -> Bool {
        url?.host?.hasSuffix(".music.126.net") == true &&
            url?.path == "/C6Vro2l0BH59Wka9gOaC6w==/109951171180358170.jpg"
    }

    static func lacksArtwork(_ item: BrowseItem) -> Bool {
        item.coverURL?.scheme == nil || isPlaceholder(item.coverURL) || item.song?.searchCoverFallback == true
    }

    func upgradedURL(_ url: URL?) -> URL? {
        guard high, let url, !Self.isPlaceholder(url) else { return nil }
        if url.host == "y.gtimg.cn",
           let range = url.absoluteString.range(of: "/music/photo_new/T002R300x300M000[A-Za-z0-9]+\\.jpg$", options: .regularExpression) {
            return URL(string: "https://y.gtimg.cn" + url.absoluteString[range].replacingOccurrences(of: "R300x300", with: "R1200x1200"))
        }
        if let host = url.host, host.hasSuffix(".music.126.net"),
           var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems = (components.queryItems ?? []).filter { $0.name != "param" } + [.init(name: "sonoOriginal", value: "1")]
            return components.url
        }
        return nil
    }
}

struct AlbumCoverMatch: Hashable, Sendable, Codable {
    var title: String
    var artist: String
    let count: Int?
    let year: String?
    let missingArtwork: Bool
    let seconds: Int?
    var song: String?

    var sourceID: Int64?
    var upgradeLookup: String?

    fileprivate static func performer(_ name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["dj", "unknown", "unknown artist", "未知", "未知歌手", "群星", "various artists"].contains(name.lowercased()) ? "" : name
    }

    init?(_ item: BrowseItem) {
        missingArtwork = AlbumCoverPreferences.lacksArtwork(item)
        if let entity = item.entity, entity.kind == .album {
            title = entity.title
            artist = entity.subtitle
            count = entity.trackCount
            year = entity.published > 0 ? String(Calendar(identifier: .gregorian).component(.year, from: Date(timeIntervalSince1970: entity.published / 1000))) : nil
            seconds = nil
            song = nil
        } else if let track = item.song, track.online != nil {
            title = track.album
            seconds = track.duration > 0 ? Int(track.duration.rounded()) : nil
            let credited = (track.online?.artists ?? []).map(\.name).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: " / ")
            let sourceArtist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let performer = sourceArtist.isEmpty ? credited : sourceArtist
            artist = Self.performer(performer)
            song = track.title
            if missingArtwork, track.online?.platform == .netease { sourceID = Int64(track.online!.songID) }
            count = nil
            year = nil
        } else { return nil }
        guard (!artist.isEmpty || sourceID != nil || song?.contains(" - ") == true),
              !title.isEmpty || (missingArtwork && song?.isEmpty == false) else { return nil }
    }
}

actor AlbumCoverArchive {
    static let shared = AlbumCoverArchive()
    private struct Release: Decodable {
        struct Credit: Decodable { let name: String }
        let id: UUID
        let title: String
        let date: String?
        let artistCredit: [Credit]
        let trackCount: Int?
        enum CodingKeys: String, CodingKey {
            case id, title, date
            case artistCredit = "artist-credit", trackCount = "track-count"
        }
    }
    private struct Search: Decodable { let count: Int; let releases: [Release] }
    private struct Tracks: Decodable {
        struct Medium: Decodable {
            struct Track: Decodable { let title: String }
            let tracks: [Track]
        }
        let media: [Medium]
    }

    private enum CoverID: Codable {
        case source(URL)
        case catalog(URL)
        case release(UUID)
        case group(UUID)

        func image(high: Bool) -> URL? {
            switch self {
            case .source(let url): url
            case .catalog(let url): URL(string: url.absoluteString.replacingOccurrences(of: "/100x100bb.", with: high ? "/1200x1200bb." : "/500x500bb."))
            case .release(let id): URL(string: "https://coverartarchive.org/release/\(id.uuidString.lowercased())/front-\(high ? 1200 : 500)")
            case .group(let id): URL(string: "https://coverartarchive.org/release-group/\(id.uuidString.lowercased())/front-\(high ? 1200 : 500)")
            }
        }
    }

    private struct Recordings: Decodable {
        struct Recording: Decodable {
            struct Edition: Decodable {
                struct Group: Decodable { let id: UUID }
                let title: String
                let group: Group?
                enum CodingKeys: String, CodingKey { case title, group = "release-group" }
            }
            let title: String
            let credits: [Release.Credit]
            let releases: [Edition]?
            enum CodingKeys: String, CodingKey { case title, releases, credits = "artist-credit" }
        }
        let count: Int
        let recordings: [Recording]
    }

    private func missingSongCover(_ match: AlbumCoverMatch) async throws -> CoverID? {
        guard match.missingArtwork, let song = match.song, !song.isEmpty else { return nil }
        var query = "recording:" + Self.quoted(song) + " AND artist:" + Self.quoted(match.artist)
        let knownAlbum = !match.title.isEmpty && match.title != "未知专辑"
        if knownAlbum { query += " AND release:" + Self.quoted(match.title) }
        let result: Recordings = try await fetch("recording", query: [.init(name: "query", value: query), .init(name: "limit", value: "25")])
        guard result.count <= result.recordings.count else { return nil }
        var groups = Set<UUID>()
        for recording in result.recordings where Self.normalized(recording.title) == Self.normalized(song) &&
            Self.sameArtists(recording.credits.map(\.name).joined(separator: " / "), match.artist) {
            for edition in recording.releases ?? [] where !knownAlbum || Self.normalized(edition.title) == Self.normalized(match.title) {
                guard let group = edition.group else { return nil }
                groups.insert(group.id)
            }
        }
        return groups.count == 1 ? groups.first.map(CoverID.group) : nil
    }

    private struct Waiter {
        let center: Bool
        let continuation: CheckedContinuation<CoverID?, Never>
    }
    private var waiters: [AlbumCoverMatch: [UUID: Waiter]] = [:]
    private var queue: [AlbumCoverMatch] = []
    private var active: AlbumCoverMatch?
    private var worker: Task<Void, Never>?
    private struct Entry: Codable {
        let key: String
        let cover: CoverID
        let saved: Date
    }
    private let indexURL: URL
    private var entries: [Entry]
    private static let maxEntries = 512

    init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent((Bundle.main.bundleIdentifier ?? "app.sono.native.preview") + "/AlbumCoverMatches")
        let root = PerformanceEnvironment.cacheDirectory(default: base, subdirectory: "AlbumCoverMatches")
        indexURL = root.appendingPathComponent("matches-v2.json")
        let data = try? Data(contentsOf: indexURL)
        let saved = data.flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        entries = Array(saved.suffix(Self.maxEntries)).filter { Date().timeIntervalSince($0.saved) < 30 * 86400 }
    }

    private func key(for match: AlbumCoverMatch) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return SHA256.hash(data: (try? encoder.encode(match)) ?? Data()).map { String(format: "%02x", $0) }.joined()
    }

    private func remember(_ cover: CoverID, for match: AlbumCoverMatch) {
        let key = key(for: match)
        entries.removeAll { $0.key == key }
        if entries.count >= Self.maxEntries { entries.removeFirst() }
        entries.append(Entry(key: key, cover: cover, saved: Date()))
        do {
            try FileManager.default.createDirectory(at: indexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: indexURL, options: .atomic)
        } catch { /* The in-memory index remains available if disk caching is unavailable. */ }
    }

    private var misses: Set<AlbumCoverMatch> = []
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()
    private var nextRequest = ContinuousClock.now

    func image(for match: AlbumCoverMatch, high: Bool, center: Bool) async -> URL? {
        guard !Task.isCancelled else { return nil }
        let key = key(for: match)
        let id: CoverID?
        if let cached = entries.last(where: { $0.key == key && Date().timeIntervalSince($0.saved) < 30 * 86400 }) { id = cached.cover }
        else if misses.contains(match) { return nil }
        else {
            let token = UUID()
            id = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    waiters[match, default: [:]][token] = Waiter(center: center, continuation: continuation)
                    if active != match && !queue.contains(match) { queue.append(match) }
                    startNext()
                }
            } onCancel: { Task { await self.cancel(match, token: token) } }
        }
        guard !Task.isCancelled, let id else { return nil }
        return id.image(high: high)
    }

    private func cancel(_ match: AlbumCoverMatch, token: UUID) {
        waiters[match]?.removeValue(forKey: token)?.continuation.resume(returning: nil)
        if waiters[match]?.isEmpty == true {
            waiters[match] = nil
            queue.removeAll { $0 == match }
            if active == match { worker?.cancel() }
        }
    }

    private func startNext() {
        guard active == nil, !queue.isEmpty else { return }
        let index = queue.firstIndex { waiters[$0]?.values.contains(where: { $0.center }) == true } ?? 0
        let match = queue.remove(at: index)
        active = match
        worker = Task {
            let cover = await lookup(match)
            if !Task.isCancelled {
                if let cover { remember(cover, for: match) }
                for waiter in waiters.removeValue(forKey: match)?.values ?? [:].values {
                    waiter.continuation.resume(returning: cover)
                }
            } else if waiters[match] != nil { queue.append(match) }
            active = nil
            worker = nil
            startNext()
        }
    }

    private struct CatalogResponse: Decodable {
        struct Song: Decodable {
            let trackName: String
            let artistName: String
            let collectionName: String
            let artworkUrl100: URL?
            let trackTimeMillis: Int?
        }
        let results: [Song]
    }

    /// Only discard annotations that describe a release or performance. Parentheses
    /// in a song's actual title remain part of its identity.
    private struct SongName {
        let base: String
        let full: String
        let version: String

        init(_ raw: String) {
            full = normalized(raw)
            var title = raw.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
            var qualifiers: [String] = []
            while let range = title.range(of: #"(?i)(?:\s*[（(\[]([^()（）\[\]]+)[）)\]]|\s+[-–—]\s+([^()]+))$"#, options: .regularExpression) {
                let suffix = String(title[range]).trimmingCharacters(in: CharacterSet(charactersIn: " ()（）[]-–—"))
                guard suffix.range(of: #"(?i)(?:\b(?:live|remix|edit|version|instrumental|acoustic|karaoke|remaster(?:ed)?|bonus track|feat|with)\b|dj|版$|现场|現場|伴奏|主题曲|主題曲)"#, options: .regularExpression) != nil else { break }
                qualifiers.insert(normalized(suffix), at: 0)
                title = String(title[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            base = title
            version = qualifiers.joined(separator: " ")
        }
    }

    private static func primaryArtist(_ credit: String) -> String {
        credit.components(separatedBy: CharacterSet(charactersIn: "/&、")).first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? credit
    }

    private static func sameArtists(_ lhs: String, _ rhs: String) -> Bool {
        func credits(_ text: String) -> [String] {
            let folded = (text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text)
                .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            return folded.components(separatedBy: CharacterSet(charactersIn: "/&、")).map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }.sorted()
        }
        return credits(lhs) == credits(rhs)
    }

    private var nextCatalogRequest = ContinuousClock.now

    private func catalogCover(_ match: AlbumCoverMatch, song: String) async throws -> URL? {
        try await Task.sleep(until: nextCatalogRequest, clock: .continuous)
        try Task.checkCancellation()
        nextCatalogRequest = .now.advanced(by: .seconds(3.1))
        let requested = SongName(song)
        let searchArtist = match.upgradeLookup == nil ? match.artist : Self.primaryArtist(match.artist)
        let searchTerm = searchArtist + " " + song
        let traditionalTerm = searchTerm.applyingTransform(StringTransform("Traditional-Simplified"), reverse: true) ?? searchTerm
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [.init(name: "term", value: match.upgradeLookup == nil ? match.artist + " " + requested.base : traditionalTerm),
                                 .init(name: "country", value: "tw"), .init(name: "entity", value: "song"),
                                 .init(name: "limit", value: "25"), .init(name: "lang", value: "zh_tw")]
        let (data, response) = try await session.data(for: URLRequest(url: components.url!, timeoutInterval: 10))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let records = try JSONDecoder().decode(CatalogResponse.self, from: data).results
        let album = Self.normalized(match.title), artist = Self.normalized(match.artist)
        let base = requested.base
        guard !base.isEmpty else { return nil }
        let albumKey = album.replacingOccurrences(of: artist, with: "")
        var best: (score: Int, url: URL)?
        for record in records {
            let candidate = SongName(record.trackName)
            guard Self.sameArtists(record.artistName, match.artist) ||
                    (match.upgradeLookup != nil && Self.sameArtists(record.artistName, Self.primaryArtist(match.artist))),
                  candidate.full == requested.full || Self.normalized(candidate.base) == base,
                  let url = record.artworkUrl100, url.scheme == "https", url.host?.hasSuffix(".mzstatic.com") == true else { continue }
            let edition = Self.normalized(record.collectionName).replacingOccurrences(of: artist, with: "")
            let albumMatches = !albumKey.isEmpty && !edition.isEmpty &&
                (edition == albumKey || edition.hasPrefix(albumKey) || albumKey.hasPrefix(edition))
            let guests = match.artist.components(separatedBy: CharacterSet(charactersIn: "/&、")).dropFirst()
                .map(Self.normalized).filter { !$0.isEmpty }
            let featureCredit = !guests.isEmpty && requested.version.isEmpty &&
                candidate.version == "feat" + guests.joined()
            let sameVersion = candidate.full == requested.full || candidate.version == requested.version || featureCredit
            if match.upgradeLookup != nil && (!sameVersion || edition != albumKey || edition.isEmpty) { continue }
            let distance = match.seconds.flatMap { seconds in record.trackTimeMillis.map { abs($0 / 1000 - seconds) } }
            let score = (sameVersion ? 1000 : 0) + (albumMatches ? 200 : 0) + (distance.map { 90 - min(90, $0) } ?? 0)
            // Catalogue relevance decides ties among verified performances of the same song.
            if best == nil || score > best!.score { best = (score, url) }
        }
        return best?.url
    }

    private func lookup(_ original: AlbumCoverMatch) async -> CoverID? {
        var match = original
        if match.upgradeLookup == "catalog" {
            guard let song = match.song, let image = try? await catalogCover(match, song: song) else { return nil }
            return .catalog(image)
        }
        if let id = match.sourceID, id > 0 {
            var endpoint = URLComponents(string: "https://music.163.com/api/song/detail")!
            endpoint.queryItems = [.init(name: "ids", value: "[\(id)]")]
            if let (data, response) = try? await session.data(for: URLRequest(url: endpoint.url!, timeoutInterval: 6)),
               (response as? HTTPURLResponse)?.statusCode == 200,
               let row = (try? OnlineJSON(data: data))?["songs"].array.first(where: { $0["id"].string == String(id) }) {
                let artist = AlbumCoverMatch.performer(row["artists"].array.map { $0["name"].string }.filter { !$0.isEmpty }.joined(separator: " / "))
                if !artist.isEmpty, match.artist.isEmpty || Self.sameArtists(match.artist, artist) {
                    match.artist = artist
                    if !row["name"].string.isEmpty { match.song = row["name"].string }
                    if !row["album"]["name"].string.isEmpty { match.title = row["album"]["name"].string }
                    if var image = URLComponents(string: row["album"]["picUrl"].string), image.host?.hasSuffix(".music.126.net") == true {
                        image.scheme = "https"
                        if let url = image.url, !AlbumCoverPreferences.isPlaceholder(url) { return .source(url) }
                    }
                }
            }
        }
        guard !Task.isCancelled else { return nil }
        if match.artist.isEmpty {
            let parts = (match.song ?? "").components(separatedBy: " - ").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
            // Files use either order. A catalogue record must confirm both fields.
            var covers: [URL] = []
            for (credit, title) in [(parts[0], parts[1]), (parts[1], parts[0])] {
                let name = credit.replacingOccurrences(of: #"(?i)\s*[（(]cover\s+[^)）]+[)）]$"#, with: "", options: .regularExpression)
                match.artist = AlbumCoverMatch.performer(name)
                if !match.artist.isEmpty, let cover = try? await catalogCover(match, song: title) { covers.append(cover) }
            }
            return covers.count == 1 ? .catalog(covers[0]) : nil
        }
        if match.missingArtwork, let song = match.song,
           let url = try? await catalogCover(match, song: song) { return .catalog(url) }
        guard !Task.isCancelled else { return nil }
        do {
            if match.missingArtwork, match.song != nil, let cover = try await missingSongCover(match) {
                return cover
            }
            let title = Self.quoted(match.title)
            let credit = match.upgradeLookup == nil ? match.artist : Self.primaryArtist(match.artist)
            let artist = Self.quoted(credit)
            let result: Search = try await fetch("release", query: [.init(name: "query", value: "release:\(title) AND artist:\(artist)"), .init(name: "limit", value: "25")])
            let candidates = result.releases.filter { release in
                Self.normalized(release.title) == Self.normalized(match.title) &&
                (Self.sameArtists(release.artistCredit.map(\.name).joined(separator: " / "), match.artist) ||
                 (match.upgradeLookup != nil && match.song != nil &&
                  Self.sameArtists(release.artistCredit.map(\.name).joined(separator: " / "), credit))) &&
                (match.count == nil || match.count == release.trackCount) &&
                (match.year.map { year in release.date?.hasPrefix(year) == true } ?? true)
            }
            if misses.count >= Self.maxEntries { misses.removeAll() }
            guard result.count <= 25, candidates.count == 1, let id = candidates.first?.id else {
                misses.insert(match)
                return nil
            }
            if let song = match.song {
                let detail: Tracks = try await fetch("release/\(id.uuidString.lowercased())", query: [.init(name: "inc", value: "recordings")])
                guard detail.media.contains(where: { $0.tracks.contains { Self.normalized($0.title) == Self.normalized(song) } }) else {
                    misses.insert(match)
                    return nil
                }
            }
            return .release(id)
        } catch { return nil }
    }

    private func fetch<T: Decodable>(_ path: String, query: [URLQueryItem]) async throws -> T {
        return try await fetch(path, query: query, retryBusy: true)
    }

    private func fetch<T: Decodable>(_ path: String, query: [URLQueryItem], retryBusy: Bool) async throws -> T {
        let slot = max(nextRequest, .now)
        try await Task.sleep(until: slot, clock: .continuous)
        try Task.checkCancellation()
        nextRequest = ContinuousClock.now.advanced(by: .seconds(1))
        guard AlbumCoverPreferences.current.archive else { throw CancellationError() }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "musicbrainz.org"
        components.path = "/ws/2/" + path
        components.queryItems = query + [.init(name: "fmt", value: "json")]
        var request = URLRequest(url: components.url!, timeoutInterval: 5)
        request.setValue("SONO-MUSIC/1.0 (https://github.com/853578158/SONO-MUSIC)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, [429, 503].contains(http.statusCode) {
            let seconds = Int(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 8
            nextRequest = .now.advanced(by: .seconds(max(1, min(seconds, 300))))
            if retryBusy { return try await fetch(path, query: query, retryBusy: false) }
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func normalized(_ text: String) -> String {
        var value = (text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text)
            .lowercased().replacingOccurrences(of: "涙", with: "泪")
        for (index, month) in ["十二", "十一", "十", "九", "八", "七", "六", "五", "四", "三", "二", "一"].enumerated() {
            value = value.replacingOccurrences(of: month + "月", with: String(12 - index) + "月")
        }
        return String(value.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    private static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

extension AlbumCoverPreferences {
    func alternatives(for item: BrowseItem, center: Bool) async -> [URL] {
        guard item.online != nil || item.entity?.kind == .album else { return [] }
        var urls: [URL] = []
        if archive, let match = AlbumCoverMatch(item),
           let url = await AlbumCoverArchive.shared.image(for: match, high: high, center: center) {
            urls.append(url)
        }
        if let url = upgradedURL(item.coverURL) { urls.append(url) }
        return urls
    }
}

@MainActor
final class SelectedSongCovers {
    static let shared = SelectedSongCovers()
    let changed = PassthroughSubject<String, Never>()
    private struct Entry: Codable {
        let id: String
        let high: Bool
        let archive: Bool
        let url: URL
    }
    private let key = "selectedSongCoverURLs"
    private var entries: [Entry]

    private init() {
        let data = PerformanceEnvironment.defaults.data(forKey: key)
        entries = data.flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    func url(for id: String, preferences: AlbumCoverPreferences) -> URL? {
        entries.last { $0.id == id && $0.high == preferences.high && $0.archive == preferences.archive }?.url
    }

    func remember(_ url: URL, for id: String, preferences: AlbumCoverPreferences) {
        guard self.url(for: id, preferences: preferences) != url else { return }
        entries.removeAll { $0.id == id && $0.high == preferences.high && $0.archive == preferences.archive }
        entries.append(Entry(id: id, high: preferences.high, archive: preferences.archive, url: url))
        if entries.count > 512 { entries.removeFirst() }
        if let data = try? JSONEncoder().encode(entries) { PerformanceEnvironment.defaults.set(data, forKey: key) }
        changed.send(id)
    }
}

@MainActor
final class AlbumCoverRequest<Image> {
    let item: BrowseItem
    let pixels: Int
    let center: Bool
    private(set) var finished = false
    private var task: Task<Void, Never>?
    private var token: UUID?
    private var cancelled = false
    private let cancelLoad: (UUID?) -> Void
    private let load: (URL, @escaping (Image?) -> Void) -> UUID?
    private let receive: (Image, URL) -> Void
    private let quality: ((Image) -> Int)?
    private let baseline: () -> Int
    private var selectionChanges: AnyCancellable?
    private var appliedURL: URL?
    private var best = 0
    private var catalog: AlbumCoverMatch?

    init(item: BrowseItem, pixels: Int, center: Bool = true, preferences: AlbumCoverPreferences,
         load: @escaping (URL, @escaping (Image?) -> Void) -> UUID?,
         cancel: @escaping (UUID?) -> Void, quality: ((Image) -> Int)? = nil,
         baseline: @escaping () -> Int = { 0 }, receive: @escaping (Image) -> Void) {
        self.item = item
        self.center = center
        self.pixels = pixels
        self.load = load
        cancelLoad = cancel
        self.receive = { image, url in
            receive(image)
            if let song = item.song { SelectedSongCovers.shared.remember(url, for: song.id, preferences: preferences) }
        }
        self.quality = quality
        self.baseline = baseline
        if let song = item.song {
            let selections = SelectedSongCovers.shared
            selectionChanges = selections.changed.filter { $0 == song.id }.sink { [weak self] _ in
                guard let self, !self.cancelled, let url = selections.url(for: song.id, preferences: preferences),
                      self.appliedURL != url else { return }
                self.task?.cancel()
                self.cancelLoad(self.token)
                self.catalog = nil
                self.showSelection(url, receive: receive)
            }
            if let url = selections.url(for: song.id, preferences: preferences),
               quality == nil || !preferences.archive || preferences.upgradedURL(item.coverURL) != url {
                showSelection(url, receive: receive)
                return
            }
        }
        task = Task { [weak self] in
            var urls: [URL]
            if quality != nil, pixels > 320, preferences.high, preferences.archive,
               var match = AlbumCoverMatch(item), !match.missingArtwork {
                urls = []
                match.upgradeLookup = "release"
                if let url = await AlbumCoverArchive.shared.image(for: match, high: true, center: center) {
                    urls.append(url)
                }
                match.upgradeLookup = "catalog"
                self?.catalog = match
            } else {
                urls = await preferences.alternatives(for: item, center: center)
            }
            if quality != nil, let url = preferences.upgradedURL(item.coverURL), !urls.contains(url) {
                urls.insert(url, at: 0)
            }
            guard !Task.isCancelled else { return }
            self?.loadNext(urls[...])
        }
    }

    private func showSelection(_ url: URL, receive: @escaping (Image) -> Void) {
        appliedURL = url
        finished = false
        token = load(url) { [weak self] image in
            guard let self, !self.cancelled, self.appliedURL == url else { return }
            self.finished = true
            if let image { receive(image) }
        }
    }

    private func loadNext(_ urls: ArraySlice<URL>) {
        guard !cancelled else { return }
        guard let url = urls.first else {
            guard let match = catalog else { finished = true; return }
            catalog = nil
            let center = center
            task = Task { [weak self] in
                let url = await AlbumCoverArchive.shared.image(for: match, high: true, center: center)
                guard !Task.isCancelled else { return }
                self?.loadNext([url].compactMap { $0 }[...])
            }
            return
        }
        var completedSynchronously = false
        let request = load(url) { [weak self] image in
            completedSynchronously = true
            guard let self, !self.cancelled else { return }
            self.token = nil
            if let image {
                guard let quality = self.quality else {
                    self.finished = true
                    self.appliedURL = url
                    self.receive(image, url)
                    return
                }
                let score = quality(image)
                if score > max(self.best, self.baseline()) {
                    self.best = score
                    self.appliedURL = url
                    self.receive(image, url)
                }
                if score >= self.pixels, url.host?.hasSuffix(".music.126.net") != true, url.host != "y.gtimg.cn" {
                    self.finished = true
                    return
                }
            }
            self.loadNext(urls.dropFirst())
        }
        if !completedSynchronously { token = request }
    }

    func cancel() {
        cancelled = true
        selectionChanges = nil
        task?.cancel()
        cancelLoad(token)
    }
}
