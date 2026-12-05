import AppKit
import SwiftUI
import CryptoKit
import Foundation

private struct OnlineReply: Sendable {
    var body: String
    var delay: Double = 0
    var error: URLError.Code?
    var headers: [String: String] = [:]
}
private final class OnlineMockState: @unchecked Sendable {
    let lock = NSLock()
    var replies: [OnlineReply] = []
    var artistReplies: [OnlineReply] = []
    var suggestionReplies: [String: [OnlineReply]] = [:]
    var paths: [String] = []
    var requests: [URLRequest] = []
    var styleKeyEnabled = false
    func reset(_ values: [OnlineReply]) { lock.withLock { replies = values; artistReplies = []; suggestionReplies = [:]; paths = []; requests = []; styleKeyEnabled = false } }
    func next(_ request: URLRequest) -> OnlineReply {
        lock.withLock {
            paths.append(request.url!.path); requests.append(request)
            if styleKeyEnabled && request.url!.path == "/api/gorilla/anti/crawler/security/key/get" {
                var components = URLComponents(); components.percentEncodedQuery = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                let fields = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { _, new in new })
                do {
                    let timestamp = fields["timestamp"] ?? "", nonce = fields["nonce"] ?? ""
                    let key = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
                    let encrypted = try NeteaseCrypto.aes(NeteaseCrypto.json(["publicKey": key, "sk": "fixture", "version": "1"]), key: NeteaseCrypto.staticKey)
                    let body = try NeteaseCrypto.json(["code": 200, "data": ["timestamp": timestamp, "signature": NeteaseCrypto.signature(timestamp, nonce: nonce), "encryptedData": encrypted.base64EncodedString()]])
                    return OnlineReply(body: String(decoding: body, as: UTF8.self))
                } catch { return OnlineReply(body: "{\"code\":500}") }
            }
            if var values = suggestionReplies[request.url!.path], !values.isEmpty {
                let reply = values.removeFirst(); suggestionReplies[request.url!.path] = values
                return reply
            }
            if request.url!.path == "/eapi/cloudsearch/pc", let parameters = try? qrEAPIParameters(request), parameters["type"].string == "100" {
                return artistReplies.isEmpty ? OnlineReply(body: "{\"code\":200,\"result\":{\"artists\":[],\"artistCount\":0}}") : artistReplies.removeFirst()
            }
            return replies.isEmpty ? OnlineReply(body: "{\"code\":500}") : replies.removeFirst()
        }
    }
}
private final class OnlineMockProtocol: URLProtocol, @unchecked Sendable {
    static let state = OnlineMockState()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var captured = request
        if captured.httpBody == nil, let stream = captured.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            captured.httpBody = data
        }
        let reply = Self.state.next(captured)
        DispatchQueue.global().asyncAfter(deadline: .now() + reply.delay) { [self] in
            if let error = reply.error { client?.urlProtocol(self, didFailWithError: URLError(error)); return }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: reply.headers)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(reply.body.utf8)); client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() { }
}
private func mockClient(_ replies: [OnlineReply]) -> NeteaseClient {
    OnlineMockProtocol.state.reset(replies)
    let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [OnlineMockProtocol.self]
    return NeteaseClient(configuration: configuration)
}
private func songJSON(_ id: Int) -> String { "{\"id\":\(id),\"name\":\"Song \(id)\",\"ar\":[{\"id\":20,\"name\":\"Artist\"}],\"al\":{\"id\":30,\"name\":\"Album\",\"picUrl\":\"https://p1.music.126.net/test.jpg\"},\"dt\":10000}" }

@MainActor
func onlineAudioQualityTests() async throws {
    let details = #"{"code":200,"data":{"songId":1329840961,"hr":null,"je":{"sr":96000}}}"#
    let membership = #"{"code":200,"data":{"redplus":{"expireTime":4102444800000}}}"#
    let fallback = #"{"code":200,"data":[{"code":200,"url":"https://example.com/lossless.flac","level":"lossless"}]}"#
    let preview = #"{"code":200,"data":[{"code":200,"url":"https://example.com/sky.flac","level":"sky","freeTrialInfo":{"start":0,"end":30}}]}"#
    let higher = #"{"code":200,"data":[{"code":200,"url":"https://example.com/effect.flac","level":"jyeffect"}]}"#
    let client = mockClient([.init(body: details), .init(body: membership), .init(body: fallback),
                             .init(body: preview), .init(body: higher)])
    OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.styleKeyEnabled = true }
    let model = OnlineSession(client: client, cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    model.validationAccount(.init(id: UUID().uuidString, name: "Quality test"),
                            playlists: [], verifiedCookie: "MUSIC_U=fixture")
    let track = OnlineTrackInfo(songID: "1329840961", albumID: "", artistID: "", isNeteaseCloud: false)
    let unavailable = await model.unavailableAudioQualities(for: track)
    try check(unavailable == ["hires"])
    try check(model.preferredQuality(.netease).title == "默认最高")
    let source = try await model.resolveSource(track)
    try check(source.qualityID == "jyeffect" && !source.isPreview)
    let qq = try OnlineJSON(data: Data(#"{"mid":"abc","name":"Track","file":{"size_flac":0,"size_320mp3":100}}"#.utf8))
    try check(QQCatalogSong(qq)?.track.online?.qqMissingQualityIDs == ["F000"])
    let cloudDetail = #"{"code":200,"songs":[{"id":2090386468,"t":0}],"privileges":[{"id":2090386468,"st":-200}]}"#
    let cloudEntry = #"{"code":200,"data":[{"songId":2090386468}]}"#
    let cloudClient = mockClient([.init(body: cloudDetail), .init(body: cloudEntry), .init(body: fallback)])
    OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.styleKeyEnabled = true }
    let cloudModel = OnlineSession(client: cloudClient, cache: OnlineCache(root: try temporaryDirectory()))
    defer { cloudModel.shutdown() }
    cloudModel.validationAccount(.init(id: UUID().uuidString, name: "Cloud test"),
                                 playlists: [], verifiedCookie: "MUSIC_U=fixture")
    let restoredTrack = OnlineTrackInfo(songID: "2090386468", albumID: "", artistID: "")
    let cloudSource = try await cloudModel.resolveSource(restoredTrack)
    try check(cloudSource.isNeteaseCloud)
    let paths = OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.paths }
    try check(paths.filter { $0.contains("player/url") }.count == 1)
    try check(!paths.contains { $0.contains("vip/info") })
    for type in [1, 2] {
        let cloud = try OnlineJSON(data: Data("{\"id\":42,\"t\":\(type)}".utf8))
        try check(OnlineSong(cloud).track.online?.isNeteaseCloud == true)
    }
    print("PASS audio quality availability, default ranking and full-track preference")
}

@MainActor
func chorusMetadataTests() async throws {
    let body = #"{"code":200,"chorus":[{"id":186016,"startTime":84498,"endTime":142301},{"id":999,"startTime":1000,"endTime":2000},{"id":186016,"startTime":5000,"endTime":4000},{"id":186016,"startTime":-1,"endTime":2000}]}"#
    let client = mockClient([OnlineReply(body: body)])
    let ranges = try await client.chorus("186016")
    try check(ranges == [ChorusRange(start: 84.498, end: 142.301)])
    let request = OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.requests[0] }
    try check(request.url?.path == "/eapi/song/chorus")
    try check(try qrEAPIParameters(request)["ids"].string == "[186016]")
    try check(abs(ranges[0].startFraction(duration: 100)! - 0.84498) < 0.000001)
    try check(ranges[0].startFraction(duration: 0) == nil)
    try check(ranges[0].startFraction(duration: 60) == nil)
    try check(ChorusRange.jumpTarget(in: ranges, seconds: 85, tolerance: 2, duration: 200) == 84.498)
    try check(ChorusRange.jumpTarget(in: ranges, seconds: 90, tolerance: 2, duration: 200) == nil)
    try check(ChorusRange.jumpTarget(in: ranges, seconds: 85, tolerance: 2, duration: 60) == nil)
    let nearby = ranges + [ChorusRange(start: 86, end: 100)]
    try check(ChorusRange.jumpTarget(in: nearby, seconds: 85.8, tolerance: 2, duration: 200) == 86)
    let empty = try OnlineJSON(data: Data(#"{"code":200,"chorus":[]}"#.utf8))
    try check(ChorusRange.parse(empty, songID: "186016").isEmpty)

    let state = ChorusState()
    state.load(songID: "old") { _ in
        // Simulate a transport that finishes even after the user switches songs.
        try? await Task.sleep(for: .milliseconds(60))
        return [ChorusRange(start: 1, end: 2)]
    }
    await Task.yield()
    state.load(songID: "new") { _ in [ChorusRange(start: 3, end: 4)] }
    try await waitUntil { state.ranges == [ChorusRange(start: 3, end: 4)] }
    try await Task.sleep(for: .milliseconds(80))
    try check(state.ranges == [ChorusRange(start: 3, end: 4)])
    state.load(songID: nil) { _ in throw OnlineError.unavailable }
    try check(state.ranges.isEmpty)
    print("PASS chorus API payload, milliseconds, start markers, nearest-node jump targets and song-switch isolation")
}
private func searchJSON(_ ids: [Int], total: Int) -> String { "{\"code\":200,\"result\":{\"songCount\":\(total),\"songs\":[" + ids.map(songJSON).joined(separator: ",") + "]}}" }

@MainActor
func searchSuggestionsStayVisibleWhileEditing() async throws {
    let client = mockClient([])
    OnlineMockProtocol.state.lock.withLock {
        OnlineMockProtocol.state.suggestionReplies = [
            "/weapi/search/suggest/keyword": [
                .init(body: "{\"code\":200,\"result\":{\"allMatch\":[{\"keyword\":\"old\"}]}}"),
                .init(body: "{\"code\":200,\"result\":{\"allMatch\":[{\"keyword\":\"new\"}]}}", delay: 0.15),
                .init(body: "{\"code\":200,\"result\":{\"allMatch\":[{\"keyword\":\"clicked\"}]}}", delay: 0.15)
            ],
            "/weapi/search/suggest/web": [
                .init(body: "{\"code\":200,\"result\":{\"artists\":[{\"id\":1,\"name\":\"Old artist\",\"picUrl\":\"https://example.test/1.jpg\"}]}}"),
                .init(body: "{\"code\":200,\"result\":{\"artists\":[{\"id\":2,\"name\":\"New artist\",\"picUrl\":\"https://example.test/2.jpg\"}]}}", delay: 0.4),
                .init(body: "{\"code\":200,\"result\":{\"artists\":[{\"id\":2,\"name\":\"New artist\",\"picUrl\":\"https://example.test/2.jpg\"}]}}", delay: 0.4)
            ]
        ]
    }
    let model = OnlineSession(client: client, cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    model.suggest("林俊")
    try await waitUntil { model.suggestions.count == 2 }
    let previous = model.suggestions
    model.suggest("林俊杰")
    try check(model.suggestions == previous)
    try await waitUntil { model.suggestions.first?.name == "new" }
    try check(model.suggestions.contains { $0.id == "artist/1" })
    try await waitUntil { model.suggestions.contains { $0.id == "artist/2" } }
    // Caret clicks re-request the same text; they must not be deduplicated.
    model.suggest("林俊杰")
    try check(model.suggestions.count == 2)
    try await waitUntil { model.suggestions.first?.name == "clicked" }
    model.suggest("林")
    try check(!model.suggestions.isEmpty)
    model.suggest("")
    try check(model.suggestions.isEmpty)
    print("PASS suggestions stay visible during insertion, deletion and same-text caret requests; clearing input dismisses them")
}



@MainActor
func capsuleLocalFavoriteRoundTrip() async throws {
    let detail = "{\"code\":200,\"playlist\":{\"name\":\"我喜欢的音乐\",\"trackIds\":[{\"id\":1}],\"tracks\":[" + songJSON(1) + "]}}"
    let model = OnlineSession(client: mockClient([.init(body: detail)]), cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    var sourceChanges: [String] = []
    model.onPageChange = { sourceChanges.append(model.browser.sourceKey) }
    model.open(.playlist("favorite"), title: "我喜欢的音乐")
    try await waitUntil { !model.loading }
    try check(model.browser.sourceKey == "playlist/favorite")
    model.showLocal()
    try check(model.browser.sourceKey == "local" && model.page?.kind == .playlist("favorite"))
    model.open(.playlist("favorite"), title: "我喜欢的音乐")
    try check(model.browser.sourceKey == "playlist/favorite")
    try check(sourceChanges.suffix(2) == ["local", "playlist/favorite"])
    print("PASS local to favorite restores cached page and selected source")
}

@MainActor
func onlineFullPlaylistPublicationAndCancellation() async throws {
    let ids = (1...180).map { "{\"id\":\($0)}" }.joined(separator: ",")
    let detail = "{\"code\":200,\"playlist\":{\"name\":\"Fixture\",\"trackIds\":[\(ids)],\"tracks\":[" + (1...36).map(songJSON).joined(separator: ",") + "]}}"
    let remainder = { (range: ClosedRange<Int>) in "{\"code\":200,\"songs\":[" + range.map(songJSON).joined(separator: ",") + "]}" }
    let client = mockClient([.init(body: detail), .init(body: remainder(37...150)), .init(body: remainder(151...180), delay: 0.15)])
    let model = OnlineSession(client: client, cache: OnlineCache(root: try temporaryDirectory()))
    var publications: [Int] = []
    model.onPageChange = { publications.append(model.page?.tracks.count ?? 0) }
    model.open(.playlist("P"), title: "Fixture")
    try await waitUntil { !model.loading }
    try check(publications.contains(36) && publications.contains(150) && publications.last == 180)
    try check(model.page?.tracks.map(\.id) == (1...180).map { "netease/\($0)" })
    try check(model.page?.more == false && model.browser.backStack.isEmpty)
    let count = OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.requests.count }
    model.open(.playlist("P"), title: "Fixture")
    try check(OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.requests.count } == count)
    model.shutdown()

    // A disk preview must not be withdrawn while the verified playlist is
    // refreshed in prefixes. Removed IDs disappear and retained metadata still
    // receives fresh values before the page becomes reusable.
    let cache = OnlineCache(root: try temporaryDirectory())
    let oldTracks = try Array(1...180).map {
        OnlineSong(try OnlineJSON(data: Data(songJSON($0).replacingOccurrences(of: "Song", with: "Old").utf8))).track
    } + [OnlineSong(try OnlineJSON(data: Data(songJSON(999).utf8))).track]
    let preview = OnlinePage(kind: .playlist("P"), title: "Fixture", tracks: oldTracks, total: 181, ids: Array(1...180).map(String.init) + ["999"], isCached: true)
    try cache.save(OnlineCache.Document(pages: [preview]), owner: "guest")
    let refreshing = OnlineSession(client: mockClient([.init(body: detail), .init(body: remainder(37...150)), .init(body: remainder(151...180), delay: 0.1)]), cache: cache)
    var refreshCounts: [Int] = []
    refreshing.onPageChange = { refreshCounts.append(refreshing.page?.tracks.count ?? 0) }
    refreshing.open(.playlist("P"), title: "Fixture")
    try await waitUntil { !refreshing.loading }
    try check(refreshCounts.count >= 3 && refreshCounts.allSatisfy { $0 >= 180 })
    try check(refreshing.page?.tracks.map(\.id) == (1...180).map { "netease/\($0)" })
    try check(refreshing.page?.tracks.last?.title == "Song 180" && refreshing.page?.isCached == false)
    refreshing.shutdown()

    let delayed = mockClient([.init(body: detail), .init(body: remainder(37...150), delay: 0.25), .init(body: searchJSON([999], total: 1))])
    let other = OnlineSession(client: delayed, cache: OnlineCache(root: try temporaryDirectory()))
    defer { other.shutdown() }
    other.open(.playlist("P"), title: "Fixture")
    try await waitUntil { other.page?.tracks.count == 36 && OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.requests.count == 2 } }
    other.search("replacement")
    try await waitUntil { !other.loading }
    try await Task.sleep(for: .milliseconds(300))
    try check(other.page?.kind == .search("replacement") && other.page?.tracks.first?.id == "netease/999")
}

@MainActor
func onlineSceneReturnKeepsPresentedCenter() async throws {
    func detail(_ ids: [Int]) -> String {
        "{\"code\":200,\"playlist\":{\"name\":\"Fixture\",\"trackIds\":[" + ids.map { "{\"id\":\($0)}" }.joined(separator: ",") + "],\"tracks\":[" + ids.map(songJSON).joined(separator: ",") + "]}}"
    }
    let client = mockClient([.init(body: detail(Array(1...48))), .init(body: detail(Array(101...105)))])
    let model = OnlineSession(client: client, cache: OnlineCache(root: try temporaryDirectory()))
    let browser = model.browser, oldLayout = model.browser.layout
    browser.setLayout(.carousel)
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1024, height: 720), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let scene = BrowseCanvas(frame: CGRect(x: 0, y: 0, width: 1024, height: 720))
    window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { model.shutdown(); scene.dispose(); window.close(); browser.setLayout(oldLayout) }
    model.onPageChange = { scene.configure(tracks: model.page?.tracks ?? [], browser: browser, reduceMotion: true, play: { _ in }) }
    model.open(.playlist("A"), title: "A"); try await waitUntil { !model.loading }
    browser.location.anchor = "netease/35"; browser.location.expanded = "netease/35"
    scene.configure(tracks: model.page!.tracks, browser: browser, reduceMotion: true, play: { _ in })
    model.open(.playlist("B"), title: "B"); try await waitUntil { !model.loading }
    model.open(.playlist("A"), title: "A")
    try check(browser.location.anchor == "netease/35" && browser.location.expanded == "netease/35")
    try check(browser.backStack.isEmpty)
}

@MainActor
func playbackLocatePreservesPlaylistOrder() async throws {
    let detail = #"{"code":200,"playlist":{"name":"Fixture","trackIds":[{"id":1},{"id":2}],"tracks":["# + [1, 2].map(songJSON).joined(separator: ",") + "]}}"
    let model = OnlineSession(client: mockClient([.init(body: detail)]), cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    let kind = OnlinePageKind.playlist("fixture")
    model.open(kind, title: "Fixture")
    try await waitUntil { !model.loading }
    let tracks = model.page!.tracks
    model.openPlaybackSnapshot(Array(tracks.reversed()), title: "Fixture", kind: kind, focus: tracks[1].id)
    try check(model.browser.location.anchor == tracks[1].id)
    try check(model.quickListEntries().map(\.id) == tracks.map(\.id))
    model.openPlaybackSnapshot([tracks[1]], title: "Unavailable", kind: .playlist("other"), focus: tracks[1].id)
    try check(model.page?.kind == .playback)
    model.open(kind, title: "Fixture")
    try check(model.quickListEntries().map(\.id) == tracks.map(\.id))
}

@MainActor
func onlineSearchPaginationAndNavigation() async throws {
    let client = mockClient([.init(body: searchJSON([1, 2], total: 3)), .init(body: searchJSON([2, 3], total: 3)), .init(body: "{\"code\":200,\"songs\":[\(songJSON(4))]}")])
    let model = OnlineSession(client: client, cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    model.search("query")
    try await waitUntil { !model.loading }
    try check(model.page?.tracks.map(\.id) == ["netease/1", "netease/2"])
    let snapshot = model.page!.tracks.map { QueueEntry(track: $0) }
    model.loadPage(); try await waitUntil { !model.loading }
    try check(model.page?.tracks.map(\.id) == ["netease/1", "netease/2", "netease/3"])
    try check(snapshot.count == 2 && model.page?.more == false)
    model.open(.album("30"), title: "Album"); try await waitUntil { !model.loading }
    try check(model.page?.tracks.first?.id == "netease/4")
    model.back(); try check(model.page?.tracks.count == 3 && model.page?.kind == .search("query"))
    let browser = MusicBrowser()
    browser.location.camera = .zero; browser.location.positioned = true; browser.location.query = "local draft"
    browser.switchSource("search/query"); browser.location.query = "online draft"; browser.location.anchor = "netease/2"
    browser.switchSource("local"); try check(browser.location.query == "local draft" && browser.location.camera == .zero)
    browser.switchSource("search/query"); try check(browser.location.query == "online draft" && browser.location.anchor == "netease/2")
}

@MainActor
func onlineLateResponsesAndFailureRecovery() async throws {
    let client = mockClient([.init(body: searchJSON([1], total: 1), delay: 0.25), .init(body: searchJSON([2], total: 1)), .init(body: "", error: .timedOut), .init(body: searchJSON([], total: 0))])
    let model = OnlineSession(client: client, cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    model.search("old")
    try await waitUntil { OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.paths.count == 1 } }
    model.search("new"); try await waitUntil { !model.loading }
    try check(model.page?.tracks.first?.id == "netease/2")
    try await Task.sleep(for: .milliseconds(300))
    try check(model.page?.kind == .search("new") && model.page?.tracks.first?.id == "netease/2")
    model.search("timeout"); try await waitUntil { !model.loading }
    try check(model.notice != nil && model.page?.tracks.first?.id == "netease/2")
    model.loadPage(); try await waitUntil { !model.loading }
    try check(model.notice == nil && model.page?.tracks.isEmpty == true && model.page?.more == false)
}

@MainActor
func onlineLogoutRejectsLatePages() async throws {
    let client = mockClient([.init(body: searchJSON([9], total: 1), delay: 0.2)])
    let model = OnlineSession(client: client, credentials: OnlineCredentialStore(service: "app.sono.validation." + UUID().uuidString), cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    var resets = 0; model.onAccountReset = { resets += 1 }
    model.search("old account")
    try await waitUntil { OnlineMockProtocol.state.lock.withLock { !OnlineMockProtocol.state.paths.isEmpty } }
    model.logout()
    try check(resets == 1 && model.page == nil && model.account == nil && !model.loading)
    try await Task.sleep(for: .milliseconds(250))
    try check(model.page == nil && model.suggestions.isEmpty && model.playlists.isEmpty)
}

@MainActor
func onlineResolutionCancellationAndFailurePreserveCurrent() async throws {
    let root = try temporaryDirectory(); let url = root.appendingPathComponent("audio.wav")
    try writeWave(url, seconds: 4)
    let audio = PlaybackController(); audio.volume = 0
    defer { audio.shutdown() }
    let local = LocalTrack(id: "local", folderID: UUID(), url: url, title: "Local", artist: "Test", album: "Test", duration: 4, coverURL: nil, playable: true)
    audio.play(local, access: access(root)); try await waitUntil { audio.current?.id == "local" }
    let remote = OnlineSong(try OnlineJSON(data: Data(songJSON(1).utf8))).track
    var commits = 0; audio.onCommit = { _ in commits += 1 }
    audio.play(remote, resolve: { try? await Task.sleep(for: .milliseconds(200)); return url })
    try check(audio.isLoading && audio.current?.id == "local")
    audio.cancelCandidate(); try await Task.sleep(for: .milliseconds(250))
    try check(!audio.isLoading && audio.current?.id == "local" && commits == 0)
    audio.play(remote, resolve: { throw OnlineError.unavailable })
    try await waitUntil { !audio.isLoading }
    try check(audio.current?.id == "local" && audio.notice != nil && commits == 0)
    audio.play(remote, resolve: { url }); try await waitUntil { audio.current?.id == remote.id }
    try check(commits == 1 && audio.current?.url.scheme == "sono-netease")
}

@MainActor
func onlinePersistenceSurvivesLocalScan() throws {
    let root = try temporaryDirectory()
    let track = OnlineSong(try OnlineJSON(data: Data(songJSON(7).utf8))).track
    let entries = [QueueEntry(track: track), QueueEntry(track: track)]
    let store = FolderStore(url: root.appendingPathComponent("folders.json"))
    try SessionStore(url: root.appendingPathComponent("session-v1.json")).save(SessionDocument(queue: entries, active: entries[0].id, queueTitle: "Online fixture"))
    let session = PlayerSession(store: store); defer { session.shutdown() }; session.restore()
    try check(session.queue.count == 2 && session.queue[0].id != session.queue[1].id)
    try check(session.queueTitle == "Online fixture")
    try check(session.queue[0].track.online?.songID == "7" && !session.audio.isPlaying && session.audio.current == nil)
    session.applyScanResult(ScanResult())
    try check(session.queue.count == 2 && session.queue[0].track.url.scheme == "sono-netease")
    let saved = try String(contentsOf: root.appendingPathComponent("session-v1.json"), encoding: .utf8)
    try check(!saved.contains("MUSIC_U") && !saved.contains("player/url") && !saved.contains("http://"))
    let legacy = LocalTrack(id: "old", folderID: UUID(), url: URL(fileURLWithPath: "/old.wav"), title: "old", artist: "old", album: "old", duration: 1, coverURL: nil, playable: true)
    try check(try JSONDecoder().decode(LocalTrack.self, from: JSONEncoder().encode(legacy)).online == nil)
}

func onlineCryptoVectorsAndErrorStatuses() async throws {
    // NIST SP 800-38A AES-128 ECB first block. PKCS7 adds a second block.
    let plain = Data(hex: "6bc1bee22e409f96e93d7e117393172a")
    let encrypted = try NeteaseCrypto.aes(plain, key: Data(hex: "2b7e151628aed2a6abf7158809cf4f3c"))
    try check(encrypted.prefix(16).hex == "3ad77bb40d7a3660a89ecaf32466ef97")
    try check(NeteaseCrypto.form(["s": "晴天 + &"]) == "s=%E6%99%B4%E5%A4%A9+%2B+%26")
    let client = mockClient([.init(body: "{\"code\":301}"), .init(body: "invalid json")])
    do { _ = try await client.request("/api/test"); throw CheckFailure.failed("expired login accepted") } catch OnlineError.loginRequired { }
    do { _ = try await client.request("/api/test"); throw CheckFailure.failed("corrupt response accepted") } catch OnlineError.protocolFailure { }
}

@MainActor
func onlineCacheOwnerIsolationAndRevalidation() async throws {
    let cache = OnlineCache(root: try temporaryDirectory())
    let track = OnlineSong(try OnlineJSON(data: Data(songJSON(1).utf8))).track
    let page = OnlinePage(kind: .album("30"), title: "Cached", tracks: [track], total: 1, isCached: true)
    try cache.save(OnlineCache.Document(pages: [page]), owner: "account-A")
    try check(cache.load(owner: "account-B").pages.isEmpty && cache.load(owner: "guest").pages.isEmpty)
    try cache.save(OnlineCache.Document(pages: [page]), owner: "guest")
    let client = mockClient([.init(body: "{\"code\":200,\"songs\":[\(songJSON(2))]}", delay: 0.1)])
    let model = OnlineSession(client: client, cache: cache); defer { model.shutdown() }
    model.open(.album("30"), title: "Album")
    // Disk previews are hydrated asynchronously; no file/JSON work on AppKit's thread.
    try await waitUntil { model.page?.isCached == true }
    try check(model.page?.tracks.first?.id == "netease/1")
    try await waitUntil { !model.loading }
    try check(model.page?.isCached == false && model.page?.tracks.map(\.id) == ["netease/2"])
    try check(cache.load(owner: "account-A").pages.first?.tracks.first?.id == "netease/1")

    // Older album pages without the collection metadata need to be refreshed.
    let now = Date()
    var old = OnlinePage(kind: .album("old"), title: "Old", tracks: [track], total: 1,
                         cachedAt: now.addingTimeInterval(-3600))
    try check(!old.canReuseCompletePage(at: now))
    old.collectionSubtitle = "Artist"
    // Complete live pages stay reusable. Disk previews must still be fresh.
    try check(old.canReuseCompletePage(at: now))
    old.more = true; try check(!old.canReuseCompletePage(at: now))
    old.more = false; old.isCached = true; try check(!old.canReuseCompletePage(at: now))
    old.cachedAt = now; try check(old.canReuseCompletePage(at: now))
}

@MainActor
func onlineCredentialRestorePreservesPausedQueue() async throws {
    let root = try temporaryDirectory()
    let client = mockClient([.init(body: "{\"code\":200,\"profile\":{\"userId\":42,\"nickname\":\"Fixture\"}}"), .init(body: "{\"code\":200,\"playlist\":[],\"more\":false}")])
    let credentials = OnlineCredentialStore(service: "app.sono.validation." + UUID().uuidString)
    try credentials.save("MUSIC_U=synthetic-fixture-only")
    defer { try? credentials.save("") }
    let model = OnlineSession(client: client, credentials: credentials, cache: OnlineCache(root: root))
    defer { model.shutdown() }
    var invalidated = false; var changed = false
    model.onAccountReset = { invalidated = true }; model.onAuthenticationChange = { changed = true }
    model.restore()
    try check(model.accountLoading && model.restoringAccount)
    try await waitUntil { model.account != nil && !model.playlistsLoading }
    try check(model.account?.id == "42" && changed && !invalidated && !model.restoringAccount)
    try check(try credentials.load() == "MUSIC_U=synthetic-fixture-only")
    model.logout(); try check(invalidated && model.account == nil)
    try check(try credentials.load().isEmpty)
}


func qrCookiesAndStableDeviceIdentity() throws {
    let defaults = UserDefaults(suiteName: "app.sono.validation.device." + UUID().uuidString)!
    let first = NeteaseClient.installationDeviceID(defaults: defaults)
    try check(UUID(uuidString: first) != nil && first == NeteaseClient.installationDeviceID(defaults: defaults))
    let response = HTTPURLResponse(url: URL(string: "https://interfacepc.music.163.com/eapi/login/qrcode/client/login")!, statusCode: 200, httpVersion: nil,
                                  headerFields: ["Set-Cookie": "MUSIC_U=synthetic%2Bauth%3D%3D; Domain=.music.163.com; Path=/; HttpOnly; Secure, __csrf=csrf-fixture; Domain=.music.163.com; Path=/, NMTID=context; Expires=Wed, 01 Jan 2042 00:00:00 GMT; Domain=.music.163.com; Path=/"])!
    let parsed = NeteaseClient.responseCookies(response, existing: [:])
    try check(parsed["MUSIC_U"] == "synthetic+auth==" && parsed["__csrf"] == "csrf-fixture" && parsed["NMTID"] == "context")
    try check(NeteaseClient.cookies(NeteaseClient.cookieHeader(parsed)) == parsed)
    try check(NeteaseClient.cookies("MUSIC_U=test; Path=/; HttpOnly; Domain=.music.163.com; Max-Age=10") == ["MUSIC_U": "test"])
    let expired = HTTPURLResponse(url: response.url!, statusCode: 200, httpVersion: nil, headerFields: ["Set-Cookie": "MUSIC_U=; Domain=.music.163.com; Path=/; Max-Age=0"])!
    try check(NeteaseClient.responseCookies(expired, existing: parsed)["MUSIC_U"] == nil)
    let foreign = HTTPURLResponse(url: URL(string: "https://example.org/")!, statusCode: 200, httpVersion: nil, headerFields: ["Set-Cookie": "MUSIC_U=foreign"])!
    try check(NeteaseClient.responseCookies(foreign, existing: [:]).isEmpty)
}

private func qrEAPIParameters(_ request: URLRequest) throws -> OnlineJSON {
    guard let body = request.httpBody else { throw CheckFailure.failed("mock request has no captured body") }
    let text = String(decoding: body, as: UTF8.self)
    let encoded = String(text.dropFirst("params=".count)).removingPercentEncoding!
    let plaintext = String(decoding: try NeteaseCrypto.aes(Data(hex: encoded), key: NeteaseCrypto.eapiKey, decrypt: true), as: UTF8.self)
    let parts = plaintext.components(separatedBy: "-36cd479b6b5-")
    try check(parts.count == 3)
    return try OnlineJSON(data: Data(parts[1].utf8))
}

@MainActor
func qrLoginContextAndVerifiedPersistence() async throws {
    let client = mockClient([
        .init(body: "{\"code\":200,\"unikey\":\"synthetic-key\"}", headers: ["Set-Cookie": "NMTID=challenge; Domain=.music.163.com; Path=/"]),
        .init(body: "{\"code\":801}", headers: ["Set-Cookie": "NMTID=updated; Domain=.music.163.com; Path=/"]),
        .init(body: "{\"code\":802}"),
        .init(body: "{\"code\":803}", headers: ["Set-Cookie": "MUSIC_U=synthetic-auth; Domain=.music.163.com; Path=/; HttpOnly, __csrf=synthetic-csrf; Domain=.music.163.com; Path=/"]),
        .init(body: "{\"code\":200,\"profile\":{\"userId\":42,\"nickname\":\"QR fixture\"}}"),
        .init(body: "{\"code\":200,\"playlist\":[],\"more\":false}")
    ])
    let credentials = OnlineCredentialStore(service: "app.sono.validation." + UUID().uuidString)
    defer { try? credentials.save("") }
    let model = OnlineSession(client: client, credentials: credentials, cache: OnlineCache(root: try temporaryDirectory()), loginPollInterval: .milliseconds(10))
    defer { model.shutdown() }
    model.beginLogin()
    try await waitUntil { model.account != nil && !model.playlistsLoading }
    try check(model.account?.id == "42" && model.qrState == .succeeded && model.qrImage == nil)
    try check(NeteaseClient.cookies(try credentials.load())["MUSIC_U"] == "synthetic-auth")
    let requests = OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.requests }
    try check(requests.count == 6)
    let key = try qrEAPIParameters(requests[0]), checkRequest = try qrEAPIParameters(requests[1])
    try check(key["type"].string == "3" && checkRequest["key"].string == "synthetic-key")
    try check(key["header"]["os"].string == "osx" && key["header"]["channel"].string == "netease")
    try check(key["header"]["deviceId"].string == checkRequest["header"]["deviceId"].string)
    try check(checkRequest["header"]["NMTID"].string == "challenge")
    try check(try qrEAPIParameters(requests[2])["header"]["NMTID"].string == "updated")
    try check(requests[0].value(forHTTPHeaderField: "User-Agent")?.contains("Macintosh") == true)
    try check(requests[0].value(forHTTPHeaderField: "X-Real-IP") == nil)
    try check(requests[4].url!.path == "/weapi/nuser/account/get")
    try check(NeteaseClient.cookies(requests[4].value(forHTTPHeaderField: "Cookie") ?? "")["__csrf"] == "synthetic-csrf")
}

func qqLoginGatewayRedirect() throws {
    let reference = "192.0.2.10:29001"
    let address = Data(reference.utf8)
    let properties = Data([0x1f, 0, 1, 65, 0x1c, 0, UInt8(address.count)]) + address
    let reply = QQLoginMQTT.Packet(header: 0x20,
        body: Data([0, 0x9d, UInt8(properties.count)]) + properties)
    try check(try QQLoginMQTT.serverReference(reply) == reference)
    try check(QQLoginSocket.redirectEndpoint(reference)?.absoluteString
        == "wss://mu.y.qq.com/ws/handshake/" + reference)
    try check(QQLoginSocket.redirectEndpoint("example.com:29001") == nil)
    try check(QQLoginSocket.redirectEndpoint("192.0.2.10:29001?x=1") == nil)
}

@MainActor
func qrExpiredRejectedAndMissingCredentials() async throws {
    let challenge = OnlineReply(body: #"{"code":200,"unikey":"synthetic-key"}"#)
    let expired = OnlineReply(body: #"{"code":800}"#)
    let rejected = OnlineReply(body: #"{"code":405,"message":"设备环境异常"}"#)
    let missingCredentials = OnlineReply(body: #"{"code":803}"#)
    let badResponse = OnlineReply(body: "", error: .badServerResponse)
    let offline = OnlineReply(body: "", error: .notConnectedToInternet)
    let timedOut = OnlineReply(body: "", error: .timedOut)
    let cases: [([OnlineReply], OnlineSession.QRState)] = [
        ([challenge, expired, challenge, expired], .failed("二维码已过期", "需要新二维码才能继续登录")),
        ([challenge, expired, badResponse], .failed("二维码生成失败", "暂时无法获取网易云音乐二维码")),
        ([challenge, rejected], .failed("登录未完成", "平台未能完成登录，请重新扫码")),
        ([challenge, missingCredentials], .failed("账号验证失败", "暂时无法验证网易云音乐账号")),
        ([offline], .failed("二维码生成失败", "网络未连接，请检查网络")),
        ([challenge, timedOut], .failed("连接已中断", "连接超时，请再试一次"))
    ]
    for (replies, expected) in cases {
        let client = mockClient(replies)
        let credentials = OnlineCredentialStore(service: "app.sono.validation." + UUID().uuidString)
        defer { try? credentials.save("") }
        let model = OnlineSession(client: client, credentials: credentials, cache: OnlineCache(root: try temporaryDirectory()), loginPollInterval: .milliseconds(10))
        model.beginLogin(); try await waitUntil { !model.accountLoading }
        try check(model.account == nil && model.qrImage == nil && model.qrState == expected)
        try check(try credentials.load().isEmpty)
        try await Task.sleep(for: .milliseconds(40))
        try check(OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.paths.count } == replies.count)
        model.shutdown()
    }
}

@MainActor
func qrCancelledVerificationCannotSaveCredential() async throws {
    let client = mockClient([
        .init(body: "{\"code\":200,\"unikey\":\"synthetic-key\"}"),
        .init(body: "{\"code\":803}", headers: ["Set-Cookie": "MUSIC_U=synthetic-new; Domain=.music.163.com; Path=/"]),
        .init(body: "{\"code\":200,\"profile\":{\"userId\":99,\"nickname\":\"Late\"}}", delay: 0.15)
    ])
    let credentials = OnlineCredentialStore(service: "app.sono.validation." + UUID().uuidString)
    try credentials.save("MUSIC_U=synthetic-existing")
    defer { try? credentials.save("") }
    let model = OnlineSession(client: client, credentials: credentials, cache: OnlineCache(root: try temporaryDirectory()), loginPollInterval: .milliseconds(10))
    defer { model.shutdown() }
    model.beginLogin()
    try await waitUntil { OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.paths.count } == 3 }
    model.cancelLogin()
    try await Task.sleep(for: .milliseconds(200))
    try check(model.account == nil && !model.accountLoading && model.qrImage == nil)
    try check(try credentials.load() == "MUSIC_U=synthetic-existing")
}

@MainActor
func restoredCredentialSurvivesNetworkFailure() async throws {
    let client = mockClient([.init(body: "", error: .timedOut)])
    let credentials = OnlineCredentialStore(service: "app.sono.validation." + UUID().uuidString)
    try credentials.save("MUSIC_U=synthetic-existing")
    defer { try? credentials.save("") }
    let model = OnlineSession(client: client, credentials: credentials, cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    model.restore(); try check(model.restoringAccount); try await waitUntil { !model.accountLoading }
    try check(!model.restoringAccount)
    try check(model.account == nil && model.notice != nil && (try credentials.load()) == "MUSIC_U=synthetic-existing")
}

@MainActor
func boundCredentialCacheRestoration() async throws {
    let credentials = OnlineCredentialStore(service: "app.sono.validation.bound." + UUID().uuidString)
    defer { try? credentials.save("") }
    let account = OnlineAccount(id: "42", name: "Fixture")
    try credentials.saveSession("MUSIC_U=synthetic-bound", account: account)
    try check(try credentials.loadSaved().session?.account == account)
    try check(try credentials.load() == "MUSIC_U=synthetic-bound")
    let cache = OnlineCache(root: try temporaryDirectory())
    let song = OnlineSong(try OnlineJSON(data: Data(songJSON(1).utf8))).track
    let page = OnlinePage(kind: .playlist("P"), title: "Fixture", tracks: [song], total: 1, ids: ["1"], isCached: true)
    let playlist = OnlinePlaylist(try OnlineJSON(data: Data(#"{"id":"P","name":"Fixture","trackCount":1}"#.utf8)))
    try cache.save(OnlineCache.Document(playlists: [playlist], pages: [page]), owner: account.id)
    let model = OnlineSession(client: mockClient([
        .init(body: "", delay: 0.2, error: .timedOut)
    ]), credentials: credentials, cache: cache)
    defer { model.shutdown() }
    model.restore()
    try await waitUntil { model.page != nil }
    try check(model.restoringAccount && model.account == account && model.page?.isCached == true)
    try await waitUntil { !model.accountLoading }
    try check(model.authentication == .offlineCache && model.page != nil && model.notice != nil)
    try check(try credentials.loadSaved().session?.account == account)
    model.logout()
    try check(model.authentication == .signedOut && model.page == nil && (try credentials.load()).isEmpty)
}

@MainActor
func boundCredentialValidationRaces() async throws {
    let account = OnlineAccount(id: "42", name: "Fixture")
    let cache = OnlineCache(root: try temporaryDirectory())
    let song = OnlineSong(try OnlineJSON(data: Data(songJSON(1).utf8))).track
    let page = OnlinePage(kind: .playlist("P"), title: "Fixture", tracks: [song], total: 1, ids: ["1"], isCached: true)
    let playlist = OnlinePlaylist(try OnlineJSON(data: Data(#"{"id":"P","name":"Fixture","trackCount":1}"#.utf8)))
    try cache.save(OnlineCache.Document(playlists: [playlist], pages: [page]), owner: account.id)
    let credentials = OnlineCredentialStore(service: "app.sono.validation.races." + UUID().uuidString)
    defer { try? credentials.save("") }
    let profile = #"{"code":200,"profile":{"userId":42,"nickname":"Verified"}}"#
    let emptyPlaylists = #"{"code":200,"playlist":[],"more":false}"#
    let detail = #"{"code":200,"playlist":{"name":"Fixture","trackIds":[{"id":1}],"tracks":["# + songJSON(1) + "]}}"
    try cache.save(OnlineCache.Document(playlists: [playlist], pages: [page]), owner: account.id)
    try credentials.saveSession("MUSIC_U=synthetic-bound", account: account)
    let same = OnlineSession(client: mockClient([.init(body: profile, delay: 0.15), .init(body: emptyPlaylists), .init(body: detail)]), credentials: credentials, cache: cache)
    var published: [Bool] = []
    same.onPageChange = { published.append(same.page != nil) }
    same.restore()
    try await waitUntil { same.page != nil }
    let visit = same.browser.visit
    let pending = Task { try await same.resolve(song.online!) }
    try await Task.sleep(for: .milliseconds(30))
    try check(OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.paths.allSatisfy { $0.hasSuffix("/nuser/account/get") } })
    pending.cancel()
    try await waitUntil { same.authentication == .verified && !same.loading && !same.playlistsLoading }
    do { _ = try await pending.value; throw CheckFailure.failed("Cancelled restore playback must not resolve") }
    catch is CancellationError { }
    try check(same.browser.visit == visit && published.allSatisfy { $0 })
    try check(try credentials.loadSaved().session?.account.name == "Verified")
    same.shutdown()

    // Only the playlist index survived. Opening a second uncached playlist
    // during profile validation must resume that exact request on verification.
    let second = OnlinePlaylist(try OnlineJSON(data: Data(#"{"id":"Q","name":"Second","trackCount":1}"#.utf8)))
    try cache.save(OnlineCache.Document(playlists: [playlist, second], pages: []), owner: account.id)
    let indexOnly = OnlineSession(client: mockClient([
        .init(body: profile, delay: 0.25), .init(body: emptyPlaylists), .init(body: detail)
    ]), credentials: credentials, cache: cache)
    indexOnly.restore()
    try await waitUntil { indexOnly.restoringAccount && indexOnly.playlists.count == 2 }
    indexOnly.open(.playlist("Q"), title: "Second")
    try check(indexOnly.waitingForOnlineContent)
    try await waitUntil { indexOnly.page?.kind == .playlist("Q") && !indexOnly.loading }
    try check(indexOnly.page?.tracks.count == 1 && !indexOnly.waitingForOnlineContent)
    indexOnly.shutdown()

    try cache.save(OnlineCache.Document(playlists: [playlist], pages: [page]), owner: account.id)
    try credentials.saveSession("MUSIC_U=synthetic-bound", account: account)
    let mismatch = OnlineSession(client: mockClient([.init(body: profile.replacingOccurrences(of: "42", with: "99"), delay: 0.15), .init(body: emptyPlaylists)]), credentials: credentials, cache: cache)
    var withdrawnBeforeReplacement = false
    mismatch.onPageChange = {
        if mismatch.page == nil { withdrawnBeforeReplacement = (try? credentials.loadSaved().session?.account.id) == "42" }
    }
    mismatch.restore()
    try await waitUntil { mismatch.page != nil }
    try await waitUntil { mismatch.authentication == .verified }
    try check(mismatch.account?.id == "99" && mismatch.page == nil && withdrawnBeforeReplacement)
    mismatch.shutdown()

    try cache.save(OnlineCache.Document(playlists: [playlist], pages: [page]), owner: account.id)
    try credentials.saveSession("MUSIC_U=synthetic-bound", account: account)
    let rejected = OnlineSession(client: mockClient([.init(body: #"{"code":301}"#, delay: 0.15)]), credentials: credentials, cache: cache)
    rejected.restore()
    try await waitUntil { rejected.page != nil }
    try await waitUntil { !rejected.accountLoading }
    try check(rejected.account == nil && rejected.page == nil && (try credentials.load()).isEmpty)
    rejected.shutdown()

    try cache.save(OnlineCache.Document(playlists: [playlist], pages: [page]), owner: account.id)
    try credentials.saveSession("MUSIC_U=synthetic-bound", account: account)
    let cancelled = OnlineSession(client: mockClient([.init(body: profile, delay: 0.25)]), credentials: credentials, cache: cache)
    cancelled.restore()
    try await waitUntil { cancelled.page != nil }
    cancelled.logout()
    try await Task.sleep(for: .milliseconds(350))
    try check(cancelled.account == nil && cancelled.page == nil && (try credentials.load()).isEmpty)
    cancelled.shutdown()
}

@MainActor
func boundCredentialWriteFailureInvalidatesSnapshot() async throws {
    let credentials = OnlineCredentialStore(service: "app.sono.validation.write-failure." + UUID().uuidString)
    defer { try? credentials.save("") }
    let account = OnlineAccount(id: "42", name: "Old binding")
    try credentials.saveSession("MUSIC_U=synthetic-bound", account: account)
    var failing = credentials
    failing.validationWriteFailure = -25308
    let model = OnlineSession(client: mockClient([
        .init(body: #"{"code":200,"profile":{"userId":42,"nickname":"Verified"}}"#),
        .init(body: #"{"code":200,"playlist":[],"more":false}"#)
    ]), credentials: failing, cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    model.restore()
    try await waitUntil { model.authentication == .verified && !model.playlistsLoading }
    try check(model.account?.name == "Verified" && model.notice?.contains("未能保存到钥匙串") == true)
    try check(try credentials.loadSaved().session == nil)
    try check(try credentials.load() == "MUSIC_U=synthetic-bound")
    try credentials.saveSession("MUSIC_U=synthetic-bound", account: account)
    try check(try credentials.loadSaved().session?.account == account)
}

@MainActor
func freshBoundCacheReusesSongDetails() async throws {
    let credentials = OnlineCredentialStore(service: "app.sono.validation.fresh-bound." + UUID().uuidString)
    defer { try? credentials.save("") }
    let account = OnlineAccount(id: "42", name: "Fixture")
    try credentials.saveSession("MUSIC_U=synthetic-bound", account: account)
    let cache = OnlineCache(root: try temporaryDirectory())
    let song = OnlineSong(try OnlineJSON(data: Data(songJSON(1).utf8))).track
    let page = OnlinePage(kind: .playlist("P"), title: "Fixture", tracks: [song], total: 1, ids: ["1"], isCached: true, cachedAt: Date())
    let playlist = OnlinePlaylist(try OnlineJSON(data: Data(#"{"id":"P","name":"Fixture","trackCount":1}"#.utf8)))
    try cache.save(OnlineCache.Document(playlists: [playlist], pages: [page]), owner: account.id)
    let model = OnlineSession(client: mockClient([
        .init(body: #"{"code":200,"profile":{"userId":42,"nickname":"Fixture"}}"#, delay: 0.1),
        .init(body: #"{"code":200,"playlist":[],"more":false}"#)
    ]), credentials: credentials, cache: cache)
    defer { model.shutdown() }
    model.restore()
    try await waitUntil { model.authentication == .verified && !model.playlistsLoading }
    try check(model.page?.tracks.count == 1)
    try check(OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.paths.count == 2 })
}

@MainActor
func mismatchedOwnerKeepsLatestPublicPage() async throws {
    for (bound, local) in [(true, false), (false, false), (true, true)] {
        let credentials = OnlineCredentialStore(service: "app.sono.validation.public-mismatch." + UUID().uuidString)
        defer { try? credentials.save("") }
        if bound { try credentials.saveSession("MUSIC_U=synthetic-bound", account: OnlineAccount(id: "42", name: "Old owner")) }
        else { try credentials.save("MUSIC_U=synthetic-bound") }
        let cache = OnlineCache(root: try temporaryDirectory())
        let song = OnlineSong(try OnlineJSON(data: Data(songJSON(1).utf8))).track
        let playlist = OnlinePlaylist(try OnlineJSON(data: Data(#"{"id":"P","name":"Fixture","trackCount":1}"#.utf8)))
        try cache.save(OnlineCache.Document(playlists: [playlist], pages: [OnlinePage(kind: .playlist("P"), title: "Fixture", tracks: [song], total: 1, isCached: true)]), owner: "42")
        let client = mockClient([.init(body: #"{"code":200,"profile":{"userId":99,"nickname":"New owner"}}"#, delay: 0.25)])
        OnlineMockProtocol.state.lock.withLock {
            OnlineMockProtocol.state.suggestionReplies = [
                "/eapi/cloudsearch/pc": [.init(body: searchJSON([2], total: 1)), .init(body: searchJSON([3], total: 1))],
                "/weapi/user/playlist": [.init(body: #"{"code":200,"playlist":[],"more":false}"#)]
            ]
        }
        let model = OnlineSession(client: client, credentials: credentials, cache: cache)
        defer { model.shutdown() }
        var previousOwnerPublished = false
        model.onPageChange = {
            if model.account?.id == "99", model.page?.tracks.contains(where: { $0.id == "netease/2" }) == true {
                previousOwnerPublished = true
            }
        }
        model.restore()
        try await waitUntil { OnlineMockProtocol.state.lock.withLock { !OnlineMockProtocol.state.paths.isEmpty } }
        if bound { try await waitUntil { model.page != nil } }
        model.search("public")
        try await waitUntil { model.page?.kind == .search("public") && !model.loading }
        if local { model.showLocal() }
        try await waitUntil { model.authentication == .verified && !model.playlistsLoading && !model.loading }
        try check(model.account?.id == "99" && !previousOwnerPublished)
        if local { try check(model.browser.sourceKey == "local" && model.page == nil) }
        else {
            try check(model.page?.kind == .search("public"))
            let trackIDs = model.page?.tracks.map(\.id) ?? []
            let source = model.browser.sourceKey
            guard trackIDs == ["netease/3"], source == "search/public" else {
                throw CheckFailure.failed("Public search after account restore (bound: \(bound)): tracks \(trackIDs), source \(source)")
            }
        }
    }
}

@MainActor
func classicWallCacheRecovery() async throws {
    let defaults = UserDefaults.standard, oldPattern = defaults.object(forKey: "wallPattern")
    defaults.set("immersive", forKey: "wallPattern")
    defer { if let oldPattern { defaults.set(oldPattern, forKey: "wallPattern") } else { defaults.removeObject(forKey: "wallPattern") } }
    let tracks = try (1...57).map { OnlineSong(try OnlineJSON(data: Data(songJSON($0).utf8))).track }
    let saved = Array(tracks.indices.reversed())
    for version in [5, 2] {
        let cache = OnlineCache(root: try temporaryDirectory())
        let preview = OnlinePage(kind: .playlist("P"), title: "Fixture", tracks: tracks, total: tracks.count, ids: (1...57).map(String.init), isCached: true, wallAssignment: saved, wallAssignmentVersion: version)
        try cache.save(OnlineCache.Document(pages: [preview]), owner: "guest")
        let detail = "{\"code\":200,\"playlist\":{\"name\":\"Fixture\",\"trackIds\":[" + (1...57).map { "{\"id\":\($0)}" }.joined(separator: ",") + "],\"tracks\":[" + (1...57).map(songJSON).joined(separator: ",") + "]}}"
        let model = OnlineSession(client: mockClient([.init(body: detail, delay: 0.2)]), cache: cache)
        defer { model.shutdown() }
        model.open(.playlist("P"), title: "Fixture", focus: tracks[20].id)
        try await waitUntil { model.page?.isCached == true }
        let assignment = model.browser.data(for: tracks).assignment
        try check(Set(assignment) == Set(tracks.indices))
        try check(version == 2 ? assignment == saved : assignment != saved)
        try check(model.page?.wallAssignmentVersion == 2)
        let size = CGSize(width: 1440, height: 900)
        model.browser.prepare(tracks: tracks, viewport: size)
        try check(model.browser.location.anchor == tracks[20].id)
        let geometry = model.browser.geometry(tracks: tracks, viewport: size, expanded: 20)
        try check(abs(geometry.metrics.side - 429.2670807453416) < 0.00001)
        try await waitUntil { !model.loading }
        try check(Set(model.browser.data(for: tracks).assignment) == Set(tracks.indices))
        try check(model.page?.tracks.map(\.id) == tracks.map(\.id))
    }
}

@MainActor
func quickListColdPlaylistDestination() async throws {
    let ids = (1...10_000).map { "{\"id\":\($0)}" }.joined(separator: ",")
    let detail = "{\"code\":200,\"playlist\":{\"name\":\"Long\",\"trackIds\":[\(ids)],\"tracks\":[" + (1...36).map(songJSON).joined(separator: ",") + "]}}"
    let prefix = "{\"code\":200,\"songs\":[" + (37...150).map(songJSON).joined(separator: ",") + "]}"
    let destination = "{\"code\":200,\"songs\":[" + songJSON(8000) + "]}"
    let model = OnlineSession(client: mockClient([.init(body: detail), .init(body: prefix, delay: 2), .init(body: destination)]), cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    model.open(.playlist("long"), title: "Long")
    try await waitUntil { model.page?.tracks.count == 36 && OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.requests.count == 2 } }
    let entries = model.quickListEntries()
    try check(entries.count == 10_000 && entries[7999].id == "netease/8000" && entries[7999].track == nil)
    let tracks = try await model.resolveQuickDetails(["netease/8000"])
    try check(tracks.count == 1 && tracks[0].title == "Song 8000")
    try check(model.loading && model.page?.tracks.count == 36)
    model.revealQuickTrack(tracks[0])
    try check(model.page?.tracks.last?.id == "netease/8000")
    try check(model.quickListEntries()[7999].track?.title == "Song 8000")
}

@MainActor
func playlistPlaybackOrderTests() throws {
    func playlist(_ json: String) throws -> OnlinePlaylist {
        try OnlinePlaylist(OnlineJSON(data: Data(json.utf8)))
    }
    let owned = try playlist(#"{"id":"10","name":"Owned"}"#)
    let liked = try playlist(#"{"id":"20","specialType":5}"#)
    let saved = try playlist(#"{"id":"30","subscribed":true}"#)
    let untouched = try playlist(#"{"id":"40"}"#)
    let listings = [owned, liked, saved, untouched]
    let owner = OnlineAccount(id: UUID().uuidString, name: "Fixture")
    let other = OnlineAccount(id: UUID().uuidString, name: "Other")
    defer { PerformanceEnvironment.defaults.removeObject(forKey: "playlist-playback." + owner.id) }
    let cache = OnlineCache(root: try temporaryDirectory())
    let model = OnlineSession(client: mockClient([]), cache: cache)
    model.validationAccount(owner, playlists: listings)
    try check(model.playlistsByPlayback.map(\.id) == ["20", "10", "30", "40"])
    model.recordPlaylistPlayback(source: .playlist(untouched.id))
    model.recordPlaylistPlayback(source: .playlist(owned.id))
    model.recordPlaylistPlayback(source: .playlist(saved.id))
    model.recordPlaylistPlayback(source: .search("same song"))
    model.recordPlaylistPlayback(source: .playlist(liked.id))
    try check(model.playlistsByPlayback.map(\.id) == ["20", "30", "10", "40"])
    try check(model.playlistsByPlayback.filter { $0.subscribed != true }.map(\.id) == ["20", "10", "40"])
    let reopened = OnlineSession(client: mockClient([]), cache: cache)
    reopened.validationAccount(other, playlists: listings)
    try check(reopened.playlistsByPlayback.map(\.id) == ["20", "10", "30", "40"])
    reopened.validationAccount(owner, playlists: listings)
    try check(reopened.playlistsByPlayback.map(\.id) == ["20", "30", "10", "40"])
}

@MainActor
func onlineSongActions() async throws {
    let owned = try OnlinePlaylist(OnlineJSON(data: Data(#"{"id":"10","name":"Owned","creator":{"userId":1},"coverImgUrl":"https://p1.music.126.net/old-playlist.jpg"}"#.utf8)))
    let favorite = try OnlinePlaylist(OnlineJSON(data: Data(#"{"id":"20","name":"Liked","userId":1,"specialType":5}"#.utf8)))
    let other = try OnlinePlaylist(OnlineJSON(data: Data(#"{"id":"30","userId":2,"subscribed":true}"#.utf8)))
    let unknown = try OnlinePlaylist(OnlineJSON(data: Data(#"{"id":"40"}"#.utf8)))
    let account = OnlineAccount(id: "1", name: "Test")
    func playlist(_ ids: [Int]) -> String {
        let trackIDs = ids.map { "{\"id\":\($0)}" }.joined(separator: ",")
        return "{\"code\":200,\"playlist\":{\"coverImgUrl\":\"http://p1.music.126.net/playlist-\(ids.count).jpg\",\"trackIds\":[\(trackIDs)],\"tracks\":[" + ids.map(songJSON).joined(separator: ",") + "]}}"
    }
    let cache = OnlineCache(root: try temporaryDirectory())
    let model = OnlineSession(client: mockClient([
        .init(body: #"{"code":200,"ids":[2]}"#),
        .init(body: #"{"code":200}"#), .init(body: playlist([2, 3])),
        .init(body: #"{"code":200}"#), .init(body: playlist([2])),
        .init(body: #"{"code":500}"#), .init(body: #"{"code":200,"ids":[2]}"#),
        .init(body: playlist([2])), .init(body: #"{"code":200}"#), .init(body: playlist([2, 3])),
        .init(body: playlist([2, 3])),
        .init(body: #"{"code":200}"#, delay: 0.1)
    ]), cache: cache)
    defer { model.shutdown() }
    model.validationAccount(account, playlists: [owned, favorite, other, unknown], verifiedCookie: "MUSIC_U=fixture")
    try check(model.editablePlaylists.map(\.id) == ["10"])
    try check(model.favoriteIDs == nil)
    model.loadFavorites()
    try await waitUntil { !model.favoritesLoading }
    try check(model.favoriteIDs == ["2"])
    let menuTrack = try OnlineSong(OnlineJSON(data: Data(songJSON(3).utf8))).track
    let consoleTrack = try OnlineSong(OnlineJSON(data: Data(songJSON(3).utf8))).track
    var sameIDOnQQ = consoleTrack
    sameIDOnQQ.online?.storedPlatform = .qq
    try check(model.favoriteState(for: menuTrack) == .known(false, updating: false))
    try check(model.favoriteState(for: sameIDOnQQ) == .unavailable)
    let liked = await model.setFavorite(menuTrack, liked: true, owner: account.id)
    try check(liked == "已收藏" && model.favoriteIDs == ["2", "3"])
    try check(model.favoriteState(for: consoleTrack).isFavorite == true)
    let duplicateLike = await model.setFavorite(consoleTrack, liked: true, owner: account.id)
    try check(duplicateLike == nil)
    let unliked = await model.setFavorite(consoleTrack, liked: false, owner: account.id)
    try check(unliked == "已取消收藏" && model.favoriteIDs == ["2"])
    try check(model.favoriteState(for: menuTrack).isFavorite == false)
    let failed = await model.toggleFavorite("3")
    try check(failed?.hasPrefix("收藏未能保存") == true && model.favoriteIDs == ["2"])
    let added = await model.addSong("3", to: "10")
    try check(added == "已添加到歌单" && model.editablePlaylists.first?.count == 2 && model.browser.sourceKey == "local")
    let updatedCover = URL(string: "https://p1.music.126.net/playlist-2.jpg")
    try check(model.editablePlaylists.first?.cover == updatedCover)
    try check(cache.load(owner: "1").playlists.first { $0.id == "10" }?.cover == updatedCover)
    try check(cache.load(owner: "1").pages.first { $0.kind == .playlist("10") }?.ids == ["2", "3"])
    let duplicate = await model.addSong("3", to: "10")
    try check(duplicate == "已在歌单中")
    let paths = OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.paths }
    try check(paths.filter { $0.hasSuffix("/playlist/manipulate/tracks") }.count == 1)
    try check(paths.contains("/weapi/radio/like"))

    let pending = Task { await model.toggleFavorite("3") }
    try await waitUntil { model.songOperations.contains("favorites") }
    model.validationResetAccount()
    let late = await pending.value
    try check(late == nil && model.favoriteIDs == nil && model.songOperations.isEmpty)
    print("PASS account song actions, refresh, duplicate, failure and stale reply")
}

@MainActor
func onlineExternalPlaylistSearch() async throws {
    func detail(_ ids: [Int]) -> String {
        let slots = ids.map { "{\"id\":\($0)}" }.joined(separator: ",")
        return "{\"code\":200,\"playlist\":{\"trackIds\":[\(slots)],\"tracks\":[" + ids.map(songJSON).joined(separator: ",") + "]}}"
    }
    let client = mockClient([
        .init(body: detail([1])),
        .init(body: detail([1, 2])),
        .init(body: detail([1, 3])),
        .init(body: #"{"code":500}"#)
    ])
    let model = OnlineSession(client: client, cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    model.open(.playlist("P"), title: "Fixture")
    try await waitUntil { !model.loading }
    model.filterCurrentSource("Song 2")
    try await waitUntil { !model.filtering && model.browser.searching }
    try check(model.page?.ids == ["1", "2"])
    try check(model.browser.filtered(model.page!.tracks).map(\.id) == ["netease/2"])
    // Same-size external replacement and the same query must also be revalidated.
    model.filterCurrentSource("Song 2")
    try await waitUntil { !model.filtering && model.page?.ids == ["1", "3"] }
    try check(model.page?.ids == ["1", "3"])
    try check(model.browser.filtered(model.page!.tracks).isEmpty)
    model.filterCurrentSource("Song 3")
    try await waitUntil { !model.filtering && model.filterError != nil }
    try check(model.filterError != nil)
    try check(model.browser.location.submittedQuery == "Song 2")

    let metadataClient = mockClient([.init(body: detail([1])), .init(body: detail([1, 2]))])
    let metadata = OnlineSession(client: metadataClient, cache: OnlineCache(root: try temporaryDirectory()))
    defer { metadata.shutdown() }
    metadata.open(.playlist("P"), title: "Fixture")
    try await waitUntil { !metadata.loading }
    let playlist = OnlinePlaylist(try OnlineJSON(data: Data(#"{"id":"P","name":"Fixture","trackCount":2}"#.utf8)))
    metadata.validationAccount(OnlineAccount(id: "owner", name: "Owner"), playlists: [playlist])
    metadata.open(.playlist("P"), title: "Fixture")
    try await waitUntil { !metadata.loading }
    try check(metadata.page?.ids == ["1", "2"])
    print("PASS external playlist additions, same-size replacement, search failure and metadata invalidation")
}

@MainActor
func onlineSearchAdditionPublishesPlaylist() async throws {
    let owned = OnlinePlaylist(try OnlineJSON(data: Data(#"{"id":"10","name":"Owned","userId":1,"trackCount":1,"coverImgUrl":"https://p1.music.126.net/old.jpg"}"#.utf8)))
    func detail(_ ids: [Int], cover: String) -> String {
        let slots = ids.map { "{\"id\":\($0)}" }.joined(separator: ",")
        return "{\"code\":200,\"playlist\":{\"coverImgUrl\":\"https://p1.music.126.net/\(cover).jpg\",\"trackIds\":[\(slots)],\"tracks\":[" + ids.map(songJSON).joined(separator: ",") + "]}}"
    }
    let model = OnlineSession(client: mockClient([
        .init(body: detail([1], cover: "old")),
        .init(body: searchJSON([3], total: 1)),
        .init(body: detail([1], cover: "old")),
        .init(body: #"{"code":200}"#),
        .init(body: detail([3, 1], cover: "new")),
        .init(body: detail([3, 1], cover: "new")),
        .init(body: #"{"code":200}"#),
        .init(body: detail([3, 1], cover: "new"))
    ]), cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    model.validationAccount(OnlineAccount(id: "1", name: "Test"), playlists: [owned], verifiedCookie: "MUSIC_U=fixture")
    model.open(.playlist("10"), title: "Owned")
    try await waitUntil { !model.loading }
    model.search("Song 3")
    try await waitUntil { !model.loading }
    let result = await model.addSong("3", to: "10")
    try check(result == "已添加到歌单")
    try check(model.browser.sourceKey == "search/Song 3")
    try check(model.playlists.first?.cover?.lastPathComponent == "new.jpg")
    model.open(.playlist("10"), title: "Owned")
    try await waitUntil { !model.loading }
    try check(model.page?.ids == ["3", "1"] && model.page?.tracks.map(\.id) == ["netease/3", "netease/1"])
    try check(model.browser.sourceOrderedIDs == ["netease/3", "netease/1"])
    let stale = await model.addSong("4", to: "10")
    try check(stale?.contains("但歌单暂未更新") == true)
    try check(model.page?.cachedAt == nil)
    print("PASS search addition publishes updated target, server order and cover; stale acknowledgement stays invalid")
}

@MainActor
func liveCategorizedSearchCheck() async throws {
    let client = NeteaseClient()
    for category in SearchCategory.allCases {
        let json = try await client.request(category == .combined ? "/api/search/get" : "/api/cloudsearch/pc", ["s": "林俊杰", "type": category.serviceType, "limit": "10", "offset": "0"], weapi: category == .combined)
        let batch = try SearchResultDecoder.decode(json["result"], category: category)
        if case .object(let fields) = json["result"] { print("LIVE \(category.rawValue): keys=\(fields.keys.sorted()) count=\(batch.items.count) order=\(json["result"]["order"].array.map(\.string))") }
        try check(!batch.items.isEmpty)
    }
    let albums = try await client.request("/api/artist/albums/3684", ["limit": "10", "offset": "0", "total": "true"], weapi: true)
    print("LIVE artistAlbums count=\(albums["hotAlbums"].array.count) more=\(albums["more"].bool)")
    try check(!albums["hotAlbums"].array.isEmpty)
}
@MainActor
func categorizedSearchStateAndRendering() async throws {
    let blackContext = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    blackContext.setFillColor(CGColor(gray: 1.0 / 255, alpha: 1))
    blackContext.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    try check(ArtworkBitmap(blackContext.makeImage()!).isBlankBlack)
    blackContext.setFillColor(CGColor(gray: 0.08, alpha: 1))
    blackContext.fill(CGRect(x: 20, y: 20, width: 24, height: 24))
    try check(!ArtworkBitmap(blackContext.makeImage()!).isBlankBlack)
    let albumCaption = BrowseEntity(try OnlineJSON(data: Data(#"{"id":1,"name":"Album","artist":{"name":"林俊杰"},"size":12}"#.utf8)), kind: .album)
    try check(albumCaption.displaySubtitle == "林俊杰 · 12首")
    let playlistCaption = BrowseEntity(try OnlineJSON(data: Data(#"{"id":2,"name":"List","creator":{"nickname":"云音乐艺人精选"},"trackCount":60}"#.utf8)), kind: .playlist)
    try check(playlistCaption.displaySubtitle == "云音乐艺人精选 · 60首")
    var legacy = playlistCaption
    legacy.subtitle = "歌单 · 云音乐艺人精选"
    try check(legacy.displaySubtitle == playlistCaption.displaySubtitle)
    let missing = BrowseEntity(try OnlineJSON(data: Data(#"{"id":3,"artist":{"name":"林俊杰"}}"#.utf8)), kind: .album)
    try check(missing.displaySubtitle == "林俊杰")
    try await unifiedArtistSearchCategory()
    try await searchHandoffReadinessAndCancellation()
    let combined = "{\"code\":200,\"result\":{\"order\":[\"artist\",\"song\",\"album\",\"playList\"],\"artist\":{\"artists\":[{\"id\":20,\"name\":\"Artist\"}]},\"song\":{\"songs\":[" + songJSON(1) + "]},\"album\":{\"albums\":[{\"id\":30,\"name\":\"Album\"}]},\"playList\":{\"playLists\":[{\"id\":40,\"name\":\"List\"}]}}}"
    let decoded = try SearchResultDecoder.decode(OnlineJSON(data: Data(combined.utf8))["result"], category: .combined)
    try check(decoded.items.map(\.id) == ["netease/1", "entity/album/30", "entity/playlist/40"])
    try check(decoded.items.compactMap(\.song).count == 1)
    let albums = "{\"code\":200,\"result\":{\"albumCount\":1,\"albums\":[{\"id\":31,\"name\":\"Other\"}]}}"
    let model = OnlineSession(searchCoverPreparation: { _, _, _ in }, client: mockClient([.init(body: combined), .init(body: albums, delay: 0.15)]), cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    model.search("query", category: .combined)
    try await waitUntil { !model.loading }
    try check(model.page?.kind == .classifiedSearch("query", .combined))
    try check(model.page?.tracks.count == 1 && model.quickListEntries().count == 3)
    model.browser.location.anchor = "entity/album/30"
    let history = model.backStack.count
    model.selectSearchCategory(.albums)
    try check(model.loading && model.page?.kind == .classifiedSearch("query", .combined))
    try check(model.page?.browseItems.count == 3 && model.page?.kind.searchCategory == .combined)
    try await waitUntil { !model.loading }
    try check(model.backStack.count == history && model.page?.browseItems.count == 1)
    model.selectSearchCategory(.combined)
    try await waitUntil { !model.loading }
    try check(model.browser.location.anchor == "entity/album/30" && model.backStack.count == history)
    model.openPlaybackSnapshot(model.page!.tracks, title: "Search", kind: model.page!.kind, focus: "netease/1")
    try check(model.page?.browseItems.count == 3)
    let scene = BrowseCanvas(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    scene.configureItems(tracks: decoded.items, browser: model.browser, reduceMotion: true, orderedIDs: decoded.items.map(\.id), play: { _ in })
    try check(scene.validationSnapshot().layout == .carousel)
    scene.dispose()
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [OnlineMockProtocol.self]
    let artworkSession = URLSession(configuration: configuration)
    defer { artworkSession.invalidateAndCancel() }
    let playlistScene = BrowseCanvas(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), artworkStore: BrowseArtworkStore(session: artworkSession))
    defer { playlistScene.dispose() }
    let playlistItems = try [#"{"id":81,"name":"Missing cover"}"#, #"{"id":82,"name":"Pending cover","coverImgUrl":"https://cover.test/pending.jpg"}"#].map {
        BrowseItem.entity(BrowseEntity(try OnlineJSON(data: Data($0.utf8)), kind: .playlist))
    }
    let playlistBrowser = MusicBrowser()
    playlistBrowser.switchSource("search/playlist-fallback", intent: .root)
    playlistScene.configureItems(tracks: playlistItems, browser: playlistBrowser, reduceMotion: true, play: { _ in })
    let placeholders = playlistScene.validationSnapshot()
    try check(playlistItems.allSatisfy { placeholders.images[$0.id] != nil })
}

@MainActor
func searchHandoffReadinessAndCancellation() async throws {
    var gates: [String: AsyncStream<Void>.Continuation] = [:]
    let client = mockClient([.init(body: searchJSON([1], total: 1), delay: 0.15),
        .init(body: searchJSON([2], total: 1)), .init(body: searchJSON([], total: 0))])
    let model = OnlineSession(searchCoverPreparation: { item, _, _ in
        let (events, continuation) = AsyncStream<Void>.makeStream()
        gates[item.id] = continuation
        for await _ in events { break }
        try Task.checkCancellation()
    }, client: client, cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown(); for gate in gates.values { gate.finish() } }
    model.search("first", category: .songs)
    try await waitUntil { OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.paths.count >= 1 } }
    try check(gates.isEmpty && model.loading)
    try await waitUntil { gates["netease/1"] != nil }
    try check(model.page?.tracks.isEmpty == true && model.loading)
    gates["netease/1"]?.yield(())
    try await waitUntil { !model.loading }
    try check(model.page?.tracks.first?.id == "netease/1")
    model.search("second", category: .songs)
    try await waitUntil { gates["netease/2"] != nil }
    try check(model.page?.kind == .classifiedSearch("first", .songs) && model.loading)
    model.search("empty", category: .songs)
    try await waitUntil { !model.loading }
    gates["netease/2"]?.yield(())
    await Task.yield()
    try check(model.page?.kind == .classifiedSearch("empty", .songs) && model.page?.tracks.isEmpty == true)
    print("PASS parallel search requests, center readiness handoff, preserved old results and cancelled cover preparation")
}

@MainActor
func categorizedSearchCancellationAndArtistAlbums() async throws {
    let songs = searchJSON([1, 2], total: 3)
    let last = searchJSON([2, 3], total: 3)
    let empty = "{\"code\":200,\"result\":{\"albumCount\":0,\"albums\":[]}}"
    let model = OnlineSession(searchCoverPreparation: { _, _, _ in }, client: mockClient([.init(body: songs), .init(body: last), .init(body: empty, delay: 0.15), .init(body: "", error: .timedOut), .init(body: empty)]), cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    model.search("paging", category: .songs); try await waitUntil { !model.loading }
    model.browser.location.anchor = "netease/2"
    model.loadMoreIfNeeded(visibleIndex: 1); try await waitUntil { !model.loading }
    try check(model.page?.tracks.map(\.id) == ["netease/1", "netease/2", "netease/3"] && model.page?.more == false)
    try check(model.browser.location.anchor == "netease/2")
    model.selectSearchCategory(.albums)
    try await Task.sleep(for: .milliseconds(30))
    model.search("new", category: .albums); try await waitUntil { !model.loading }
    try check(model.notice != nil && model.page?.kind == .classifiedSearch("paging", .songs))
    model.retryCurrentPage(); try await waitUntil { !model.loading }
    try await Task.sleep(for: .milliseconds(180))
    try check(model.page?.kind == .classifiedSearch("new", .albums) && model.page?.browseItems.isEmpty == true)
    let releases = "{\"code\":200,\"artist\":{\"id\":20,\"name\":\"Artist\",\"albumSize\":2},\"hotAlbums\":[{\"id\":1,\"name\":\"Old\",\"publishTime\":1},{\"id\":2,\"name\":\"New\",\"publishTime\":2}],\"more\":false}"
    let artist = OnlineSession(searchCoverPreparation: { _, _, _ in }, client: mockClient([.init(body: releases)]), cache: OnlineCache(root: try temporaryDirectory()))
    defer { artist.shutdown() }
    artist.open(.artistAlbums("20"), title: "Artist")
    try await waitUntil { !artist.loading }
    try check(artist.page?.browseItems.map(\.id) == ["entity/album/2", "entity/album/1"])
    try check(artist.page?.tracks.isEmpty == true && artist.browser.layout == .carousel)
    let encoded = try JSONEncoder().encode(artist.page!)
    let restored = try JSONDecoder().decode(OnlinePage.self, from: encoded)
    try check(restored.browseItems == artist.page?.browseItems)
    let legacy = OnlinePage(kind: .search("legacy"), title: "Legacy")
    try check(try JSONDecoder().decode(OnlinePage.self, from: JSONEncoder().encode(legacy)).kind == .search("legacy"))
}

@MainActor
func entityPaginationUsesItemCount() async throws {
    let values = (1...10).map { "{\"id\":\($0),\"name\":\"Album \($0)\"}" }.joined(separator: ",")
    let first = "{\"code\":200,\"result\":{\"albumCount\":11,\"albums\":[" + values + "]}}"
    let last = "{\"code\":200,\"result\":{\"albumCount\":11,\"albums\":[{\"id\":11,\"name\":\"Last\"}]}}"
    let model = OnlineSession(searchCoverPreparation: { _, _, _ in }, client: mockClient([.init(body: first), .init(body: searchJSON([1], total: 1)), .init(body: last)]), cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    model.search("albums", category: .albums); try await waitUntil { !model.loading }
    model.loadMoreIfNeeded(visibleIndex: 0)
    try check(!model.loading && model.page?.browseItems.count == 10)
    model.selectSearchCategory(.songs); try await waitUntil { !model.loading }
    model.selectSearchCategory(.albums)
    try check(!model.loading && model.page?.browseItems.count == 10)
    model.loadMoreIfNeeded(visibleIndex: 5); try await waitUntil { !model.loading }
    try check(model.page?.browseItems.count == 11 && model.page?.more == false)
}

@MainActor
func categoryCounterRemainsVisible() async throws {
    let browser = MusicBrowser()
    browser.setLayout(.carousel)
    browser.switchSource(OnlinePageKind.classifiedSearch("same query", .songs).key)
    let scene = BrowseCanvas(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    defer { scene.dispose() }
    let songs = (1...36).map { BrowseItem.song(OnlineSong(try! OnlineJSON(data: Data(songJSON($0).utf8))).track) }
    func configure(_ items: [BrowseItem], reduced: Bool) {
        scene.configureItems(tracks: items, browser: browser, reduceMotion: reduced, orderedIDs: items.map(\.id), play: { _ in })
    }
    configure(songs, reduced: true)
    let original = scene.validationCounterState
    try check(original.visible && original.text == "1/36")
    browser.switchSource(OnlinePageKind.classifiedSearch("same query", .albums).key)
    configure([], reduced: false)
    let pending = scene.validationCounterState
    try check(pending.visible && !pending.animated && pending.text == original.text)
    let albums = (1...60).map { index in
        BrowseItem.entity(BrowseEntity(try! OnlineJSON(data: Data("{\"id\":\(index),\"name\":\"Album\"}".utf8)), kind: .album))
    }
    configure(albums, reduced: false)
    let changed = scene.validationCounterState
    try check(changed.visible && !changed.animated && changed.text == "1/60" && changed.center == original.center)
    for source in [OnlinePageKind.playlist("42").key, OnlinePageKind.dailyRecommendations.key,
                   OnlinePageKind.classifiedSearch("another query", .songs).key, "local"] {
        browser.switchSource(source)
        configure([], reduced: false)
        let loading = scene.validationCounterState
        try check(loading.visible && !loading.animated)
        configure(songs, reduced: false)
        let ready = scene.validationCounterState
        try check(ready.visible && !ready.animated && ready.text == "1/36" && ready.center == original.center)
    }
}

@MainActor
func dailyRecommendationCounterSwitchesWithoutEntrance() throws {
    let browser = MusicBrowser()
    browser.switchSource(OnlinePageKind.dailyRecommendations.key)
    let scene = BrowseCanvas(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    defer { scene.dispose() }
    let songs = (1...36).map { BrowseItem.song(OnlineSong(try! OnlineJSON(data: Data(songJSON($0).utf8))).track) }
    func configure(_ items: [BrowseItem], reduced: Bool = false) {
        scene.configureItems(tracks: items, browser: browser, reduceMotion: reduced, orderedIDs: items.map(\.id), play: { _ in })
    }
    configure(songs, reduced: true)
    try check(scene.validationCounterState.text == "1/36")
    browser.switchSource(OnlinePageKind.dailyStyleRecommendations.key)
    configure([])
    let pending = scene.validationCounterState
    try check(pending.visible && !pending.animated && pending.text == "1/36")
    configure(Array(songs.prefix(30)))
    let style = scene.validationCounterState
    try check(style.visible && !style.animated && style.text == "1/30" && style.center == pending.center)
    browser.switchSource(OnlinePageKind.dailyRecommendations.key)
    configure(songs)
    let standard = scene.validationCounterState
    try check(standard.visible && !standard.animated && standard.text == "1/36" && standard.center == style.center)
}



@MainActor
func quickListSearchCompletesPages() async throws {
    let model = OnlineSession(searchCoverPreparation: { _, _, _ in }, client: mockClient([
        .init(body: searchJSON([1, 2], total: 3)),
        .init(body: searchJSON([3], total: 3))
    ]), cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    model.search("whole list", category: .songs)
    try await waitUntil { !model.loading }
    model.browser.enterQuickList()
    model.browser.quickListQuery = "Song 3"
    await model.completeQuickListSearch()
    try check(model.page?.tracks.map(\.id) == ["netease/1", "netease/2", "netease/3"])
    try check(model.page?.more == false && model.browser.quickListOpen)
    try check(model.quickSearchError == nil && !model.quickSearchLoading)
    print("PASS quick-list search includes unloaded pages and preserves list presentation")
}

@MainActor
func quickListSearchWaitsForPlaylistAndReportsFailure() async throws {
    do {
        let ids = (1...180).map { "{\"id\":\($0)}" }.joined(separator: ",")
        let detail = "{\"code\":200,\"playlist\":{\"name\":\"Fixture\",\"trackIds\":[\(ids)],\"tracks\":[" + (1...36).map(songJSON).joined(separator: ",") + "]}}"
        let remainder = { (range: ClosedRange<Int>) in "{\"code\":200,\"songs\":[" + range.map(songJSON).joined(separator: ",") + "]}" }
        let model = OnlineSession(client: mockClient([.init(body: detail), .init(body: remainder(37...150), delay: 0.15), .init(body: remainder(151...180), delay: 0.15)]), cache: OnlineCache(root: try temporaryDirectory()))
        defer { model.shutdown() }
        model.open(.playlist("complete-search"), title: "Fixture")
        try await waitUntil { model.page?.tracks.count == 36 }
        model.browser.setLayout(.carousel)
        model.browser.enterQuickList()
        model.browser.quickListQuery = "Song 180"
        await model.completeQuickListSearch()
        try check(model.quickListEntries().contains { $0.track?.title == "Song 180" })
        try check(model.page?.more == false && model.browser.quickListOpen && model.quickSearchError == nil)
    }
    do {
        let model = OnlineSession(searchCoverPreparation: { _, _, _ in }, client: mockClient([.init(body: searchJSON([1], total: 2)), .init(body: "", error: .timedOut)]), cache: OnlineCache(root: try temporaryDirectory()))
        defer { model.shutdown() }
        model.search("failed search", category: .songs)
        try await waitUntil { !model.loading }
        model.browser.enterQuickList()
        model.browser.quickListQuery = "missing"
        await model.completeQuickListSearch()
        try check(model.quickSearchError != nil && !model.quickSearchLoading && model.browser.quickListOpen)
    }
    print("PASS complete sparse playlist search and explicit incomplete-search error")
}

@MainActor
func recommendationTests() async throws {
    let modeClient = mockClient([.init(body: "{\"code\":200,\"data\":[\(songJSON(1))]}"), .init(body: "{\"code\":200,\"data\":[]}"), .init(body: "{\"code\":432}")])
    let songs = try await modeClient.personalFM(selection: .init(mode: .scene, scene: "FOCUS"), cookie: "MUSIC_U=fixture")
    try check(songs.map(\.id) == ["1"])
    let request = OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.requests[0] }
    try check(request.url?.path == "/eapi/v1/radio/get")
    let payload = try qrEAPIParameters(request)
    try check(payload["mode"].string == "SCENE_RCMD" && payload["subMode"].string == "FOCUS")
    try check(payload["limit"].int == 3)
    let empty = try await modeClient.personalFM(selection: .init(), cookie: "")
    try check(empty.isEmpty)
    if case .limitReached = try await modeClient.dislikeRecommendation("1", cookie: "") {} else { throw CheckFailure.failed("432 must be a daily limit") }
    let yesterday = Date(timeIntervalSince1970: 1_700_000_000)
    let today = OnlinePage(kind: .dailyRecommendations, title: "日推", cachedAt: yesterday)
    try check(!today.canReuseCompletePage(at: yesterday.addingTimeInterval(301)))
    let browser = MusicBrowser(); browser.setLayout(.wall); browser.switchSource("daily-recommendations")
    try check(browser.carouselOnly && browser.layout == .carousel)
    browser.switchSource("local"); try check(browser.layout == .wall)
    print("PASS recommendation request routing, typed mode payload, empty FM, daily limit, expiry and layout preference")
}

@MainActor
func recommendationRequestFailures() async throws {
    let client = mockClient([
        .init(body: "{\"code\":200,\"data\":{\"dailySongs\":[\(songJSON(2))]}}"),
        .init(body: "{\"code\":200,\"data\":\(songJSON(4))}"),
        .init(body: "{\"code\":200}"),
        .init(body: "{\"code\":200,\"data\":{}}"),
        .init(body: "{\"code\":500,\"message\":\"rejected\"}")
    ])
    let daily = try await client.dailyRecommendations(afresh: true, cookie: ""); try check(daily.map(\.id) == ["2"])
    if case .replacement(let song) = try await client.dislikeRecommendation("2", cookie: "") { try check(song.id == "4") }
    else { throw CheckFailure.failed("daily replacement missing") }
    try await client.trashFM("3", playedSeconds: 8, cookie: "")
    do { _ = try await client.personalFM(selection: .init(), cookie: ""); throw CheckFailure.failed("malformed FM accepted") }
    catch OnlineError.protocolFailure(_) {}
    do { _ = try await client.dailyRecommendations(cookie: ""); throw CheckFailure.failed("service error swallowed") }
    catch OnlineError.service(500, _) {}
    let paths = OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.paths }
    try check(paths == ["/weapi/v3/discovery/recommend/songs", "/weapi/v2/discovery/recommend/dislike", "/weapi/radio/trash/add", "/weapi/v1/radio/get", "/weapi/v3/discovery/recommend/songs"])
    print("PASS daily parsing, distinct feedback paths, malformed FM and service rejection")
}

@MainActor
func recommendationPageIsolation() async throws {
    let client = mockClient([])
    let model = OnlineSession(client: client, cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    model.validationAccount(.init(id: UUID().uuidString, name: "Fixture"), playlists: [], verifiedCookie: "MUSIC_U=synthetic-recommendations")
    OnlineMockProtocol.state.reset([])
    OnlineMockProtocol.state.lock.withLock {
        OnlineMockProtocol.state.suggestionReplies = [
            "/weapi/v3/discovery/recommend/songs": [.init(body: "{\"code\":200,\"data\":{\"dailySongs\":[\(songJSON(1)),\(songJSON(2))]}}"), .init(body: "{\"code\":200,\"data\":{\"dailySongs\":[\(songJSON(3))]}}")],
            "/weapi/v2/discovery/recommend/dislike": [.init(body: "{\"code\":200,\"data\":\(songJSON(4))}")]
        ]
    }
    model.openRecommendations()
    try await waitUntil { !model.loading }
    try check(model.page?.tracks.map(\.online?.songID) == ["1", "2"])
    let root = try temporaryDirectory(), entries = model.page!.tracks.map { QueueEntry(track: $0) }
    try SessionStore(url: root.appendingPathComponent("session-v1.json")).save(SessionDocument(queue: entries, active: entries[0].id, queueTitle: "旧日推", queueSourceKind: .dailyRecommendations))
    let player = PlayerSession(store: FolderStore(url: root.appendingPathComponent("folders.json")), online: model)
    player.restore(); defer { player.shutdown() }
    let originalQueue = player.queue.map(\.track.id)
    let replacement = await model.dislikeRecommendation(model.page!.tracks[0])
    try check(replacement != nil && model.page?.tracks.first?.online?.songID == "4")
    try check(player.queue.map(\.track.id) == originalQueue)
    model.refreshRecommendations(); try await waitUntil { !model.dailyRefreshing }
    try check(model.page?.tracks.first?.online?.songID == "3" && player.queue.map(\.track.id) == originalQueue)
    model.openPlaybackSnapshot(player.playbackSourceTracks, title: player.queueTitle, kind: .dailyRecommendations, focus: entries[0].track.id)
    try check(model.page?.kind == .playback)
    model.openRecommendations(); try check(model.page?.tracks.first?.online?.songID == "3")
    print("PASS replacement/refresh preserve queue and playback locate preserves latest daily page")
}

@MainActor
func recommendationConsoleFeedback() async throws {
    let client = mockClient([])
    let model = OnlineSession(client: client, cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    model.validationAccount(.init(id: UUID().uuidString, name: "Fixture"), playlists: [], verifiedCookie: "MUSIC_U=synthetic-console-feedback")
    OnlineMockProtocol.state.reset([])
    OnlineMockProtocol.state.lock.withLock {
        OnlineMockProtocol.state.suggestionReplies = [
            "/weapi/v3/discovery/recommend/songs": [.init(body: "{\"code\":200,\"data\":{\"dailySongs\":[\(songJSON(1)),\(songJSON(2))]}}")],
            "/weapi/v2/discovery/recommend/dislike": [.init(body: "{\"code\":200,\"data\":\(songJSON(4))}")]
        ]
    }
    model.openRecommendations(); try await waitUntil { !model.loading }
    let track = model.page!.tracks[0]
    model.openPlaybackSnapshot(model.page!.tracks, title: "正在播放", kind: .dailyRecommendations, focus: track.id)
    let displayed = model.page!.tracks.map(\.id)
    let unavailable = await model.dislikeRecommendation(track)
    try check(unavailable == nil)
    let saved = await model.dislikeRecommendation(track, playbackSource: .dailyRecommendations)
    try check(saved == "反馈已保存")
    try check(model.page?.kind == .playback && model.page?.tracks.map(\.id) == displayed)
    let paths = OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.paths }
    try check(paths.filter { $0 == "/weapi/v2/discovery/recommend/dislike" }.count == 1)
    print("PASS console daily feedback uses playback source without replacing the visible browser page")
}

@MainActor
func personalFMRecentPersistence() throws {
    let url = try temporaryDirectory().appendingPathComponent("fm-recent-v1.json")
    let now = Date()
    let data = try JSONEncoder().encode(["netease/1": ["expired": now.addingTimeInterval(-604_801)]])
    try data.write(to: url)
    let store = FMRecentPlayback()
    try store.load(url)
    try check(store.recent(account: "netease/1").isEmpty)
    for id in 0..<1_400 {
        store.record(String(id), account: "netease/1", url: url, persistent: true)
    }
    store.flush()
    let start = ContinuousClock.now
    let restored = FMRecentPlayback()
    try restored.load(url)
    let lookupStart = ContinuousClock.now
    let recent = restored.recent(account: "netease/1")
    try check(recent.count == 1_400 && recent["0"] != nil)
    try check(restored.recent(account: "qq/1").isEmpty && restored.recent(account: "netease/2").isEmpty)
    print("PASS FM history: \(try Data(contentsOf: url).count) bytes; load \(start.duration(to: lookupStart)); lookup \(lookupStart.duration(to: .now))")
    restored.record("pending", account: "netease/1", url: url, persistent: true)
    restored.setPersistence(false, url: url)
    restored.flush()
    try check(!FileManager.default.fileExists(atPath: url.path))
    try check(restored.recent(account: "netease/1")["pending"] != nil)
}

@MainActor
func personalFMRequestOwnership() async throws {
    let controller = PersonalFMController()
    let track = OnlineSong(try OnlineJSON(data: Data(songJSON(1).utf8))).track
    var calls = 0
    let fetch: @MainActor (PersonalFMSelection) async throws -> [LocalTrack] = { _ in calls += 1; try await Task.sleep(for: .milliseconds(30)); return [track] }
    for _ in 0..<3 {
        let first = Task { try await controller.load(.init(), fetch: fetch) }
        let second = Task { try await controller.load(.init(), fetch: fetch) }
        let a = try await first.value, b = try await second.value; try check(a.count == 1 && b.count == 1)
    }
    try check(calls == 3 && !controller.loading)
    let old = Task { try await controller.load(.init(), fetch: fetch) }
    try await Task.sleep(for: .milliseconds(5))
    let latest = Task { try await controller.load(.init(mode: .explore), fetch: fetch) }
    do { _ = try await old.value; throw CheckFailure.failed("superseded FM request returned") } catch is CancellationError {}
    let latestBatch = try await latest.value; try check(latestBatch.count == 1)
    try check(controller.selection == PersonalFMSelection()) // Selection is not applied before playback commits.
    controller.commit(.init(mode: .explore)); try check(controller.selection.mode == .explore)
    try check(!PersonalFMSelection(mode: .scene).valid && PersonalFMSelection(mode: .scene, scene: "FOCUS").valid)
    print("PASS three FM batches coalesce concurrent requests, superseded request cancels and mode waits for commit")
}

@MainActor
func personalFMQueueProtection() throws {
    let root = try temporaryDirectory()
    let tracks = try [1, 2, 3].map { OnlineSong(try OnlineJSON(data: Data(songJSON($0).utf8))).track }
    let entries = tracks.map { QueueEntry(track: $0) }
    try SessionStore(url: root.appendingPathComponent("session-v1.json")).save(SessionDocument(queue: entries, active: entries[0].id, mode: .shuffle, sourceOrder: entries, queueSourceKind: .personalFM, personalFMSelection: .init(mode: .familiar)))
    let model = PlayerSession(store: FolderStore(url: root.appendingPathComponent("folders.json")))
    defer { model.shutdown() }
    model.restore()
    try check(model.isPersonalFM && !model.queueEditingAllowed && !model.audio.isPlaying && !model.fm.loading)
    let original = model.queue.map(\.id)
    model.toggleQueue(); try check(!model.queueOpen)
    model.removeEntry(entries[1].id); model.moveEntry(entries[2].id, before: entries[1].id)
    model.clearQueue(); model.appendTrack(tracks[0]); model.setMode(.repeatOne); model.undoClear()
    try check(model.queue.map(\.id) == original && model.mode == .shuffle && model.fm.selection.mode == .familiar)
    print("PASS FM restore stays paused and data layer blocks remove/reorder/clear/append/mode edits")
}

@MainActor
func personalFMPlaybackIntegration() async throws {
    let root = try temporaryDirectory(), short = root.appendingPathComponent("short.wav"), long = root.appendingPathComponent("long.wav")
    try writeWave(short, seconds: 0.25); try writeWave(long, seconds: 2)
    let client = mockClient([])
    OnlineMockProtocol.state.lock.withLock {
        OnlineMockProtocol.state.suggestionReplies = [
            "/weapi/v1/radio/get": (0..<3).map { batch in .init(body: "{\"code\":200,\"data\":[" + (1...3).map { songJSON(batch * 3 + $0) }.joined(separator: ",") + "]}") } + [.init(body: "{\"code\":200,\"data\":[]}")],
            "/eapi/v1/radio/get": [.init(body: "{\"code\":200,\"data\":[\(songJSON(11))]}"), .init(body: "{\"code\":200,\"data\":[\(songJSON(12)),\(songJSON(13)),\(songJSON(14))]}"), .init(body: "{\"code\":200,\"data\":[]}")],
            "/weapi/radio/trash/add": [.init(body: "{\"code\":500,\"message\":\"feedback failed\"}", delay: 0.2)]
        ]
    }
    let cache = OnlineCache(root: try temporaryDirectory())
    let online = OnlineSession(client: client, cache: cache)
    online.validationAccount(.init(id: "1", name: "Fixture"), playlists: [], verifiedCookie: "MUSIC_U=fixture")
    let background = try [1, 14, 99].map { OnlineSong(try OnlineJSON(data: Data(songJSON($0).utf8))).track }
    online.openPlaybackSnapshot(background, title: "进入 FM 前的页面", kind: .playback, focus: background[0].id)
    let browser = online.browser
    browser.location.searchGlobal = false; browser.location.query = "原搜索条件"
    browser.location.camera = CGPoint(x: 23, y: 47)
    browser.quickListOpen = true; browser.quickListQuery = "原列表筛选"; browser.quickListCenter = background[0].id
    let saved = browser.location, visit = browser.visit, trail = browser.backStack.map(\.source)
    @MainActor func checkOriginalPage() throws {
        try check(online.page?.kind == .playback && online.page?.tracks == background)
        try check(browser.sourceKey == saved.source && browser.visit == visit && browser.backStack.map(\.source) == trail)
        try check(browser.location.anchor == saved.anchor && browser.location.expanded == saved.expanded && browser.location.camera == saved.camera)
        try check(browser.location.query == saved.query && browser.location.searchGlobal == saved.searchGlobal)
        try check(browser.quickListOpen && browser.quickListQuery == "原列表筛选" && browser.quickListCenter == background[0].id)
    }
    let session = PlayerSession(store: FolderStore(url: root.appendingPathComponent("state/folders.json")), online: online, onlineAudioSource: { info in
        if info.songID == "11" { throw OnlineError.unavailable }
        return (Int(info.songID)! < 10 ? short : long, Date().addingTimeInterval(600))
    })
    defer { session.shutdown() }
    var browserFollowCalls = 0
    session.onlineShowing = true
    session.onBrowseFollow = { track, locate in
        browserFollowCalls += 1
        return browser.follow(track, allTracks: session.browseTracks, locate: locate)
    }
    session.audio.volume = 0; session.startPersonalFM()
    try await waitUntil { session.audio.current != nil }
    try checkOriginalPage()
    try await waitUntil(seconds: 15) { session.listeningRecords.count >= 7 }
    try checkOriginalPage()
    try check(browserFollowCalls == 0)
    session.setPlayback(false)
    let calls = OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.paths.filter { $0 == "/weapi/v1/radio/get" }.count }
    try check(calls >= 3 && session.isPersonalFM && session.lyricsOpen)
    try check(!session.fmRepeatOne)
    let previousID = session.audio.current?.id
    session.startPersonalFM(selection: .init(mode: .explore))
    try await waitUntil { !session.fmStarting }
    try check(session.audio.current?.id == previousID && session.fm.selection.mode == .default && session.queueSourceKind == .personalFM)
    try checkOriginalPage()
    session.startPersonalFM(selection: .init(mode: .familiar))
    try await waitUntil { session.audio.current?.online?.songID == "12" }
    try check(session.fm.selection.mode == .familiar)
    session.toggleFMRepeat()
    try await waitUntil { session.audio.elapsed > 1.3 }
    try await waitUntil { !session.audio.isLoading && (session.audio.elapsed < 0.4 || session.audio.current?.online?.songID != "12") }
    try check(session.audio.current?.online?.songID == "12" && session.fmRepeatOne)
    try checkOriginalPage()
    session.dislikePersonalFM()
    try await waitUntil { session.audio.current?.online?.songID == "13" }
    session.toggleFMRepeat()
    try check(!session.fmRepeatOne)
    try await waitUntil { session.notice?.contains("反馈未保存") == true }
    try check(!session.queue.contains { $0.track.online?.songID == "12" })
    session.closeLyrics()
    try checkOriginalPage()
    session.setPlayback(false)
    let pausedTrack = session.audio.current?.id, pausedQueue = session.queue.map(\.id), pausedTime = session.audio.elapsed
    session.locatePlaying()
    try check(session.lyricsOpen && !session.audio.isPlaying && session.audio.current?.id == pausedTrack && session.audio.elapsed == pausedTime)
    session.queueOpen = true; session.toggleLyrics()
    try check(session.lyricsOpen && !session.queueOpen)
    session.toggleLyrics(); try check(session.lyricsOpen)
    session.closeLyrics(); try check(!session.lyricsOpen)
    var catalogOpened = false
    session.locatePlaying { catalogOpened = true }
    try check(catalogOpened && !session.lyricsOpen && browser.afterFocus == nil)
    session.startPersonalFM()
    try await waitUntil { session.audio.isPlaying }
    try check(session.lyricsOpen && session.audio.isPlaying && session.queue.map(\.id) == pausedQueue)
    session.setPlayback(false)
    let replay = session.queue.first { $0.track.online?.songID == "14" }!
    session.playQueue(replay)
    try await waitUntil { session.audio.current?.id == replay.track.id }
    session.setPlayback(false)
    try checkOriginalPage()
    try check(browserFollowCalls == 0 && cache.load(owner: "1").pages.isEmpty)
    online.openPlaybackSnapshot(session.playbackSourceTracks, title: "私人FM", kind: .personalFM)
    online.open(.personalFM, title: "私人FM")
    try checkOriginalPage()
    session.playBrowser(background[2], tracks: background)
    try await waitUntil { session.audio.current?.id == background[2].id }
    try check(!session.isPersonalFM && session.queueEditingAllowed && browserFollowCalls > 0)
    let originalQueue = session.queue.map(\.id)
    session.playBrowser(background[2], tracks: background)
    try check(!session.audio.isPlaying && !session.audio.isLoading)
    session.playBrowser(background[2], tracks: background)
    try await waitUntil { session.audio.isPlaying }
    try check(session.queue.map(\.id) == originalQueue && session.audio.current?.id == background[2].id)
    session.setPlayback(false)
    try await Task.sleep(for: .milliseconds(100))
    try check(session.audio.current?.online?.songID == "99")
    session.online.validationResetAccount()
    try check(!session.isPersonalFM && session.queueEditingAllowed && session.queue.isEmpty)
    print("PASS FM playback/lyrics/queue preserve the original filtered page; title/catalog routing and ordinary playback work without FM browse snapshots")
}

@MainActor
func personalFMEntryAndLegacyCache() async throws {
    let root = try temporaryDirectory(), audio = root.appendingPathComponent("entry.wav")
    try writeWave(audio, seconds: 6)
    let tracks = try [91, 92].map { OnlineSong(try OnlineJSON(data: Data(songJSON($0).utf8))).track }
    let cache = OnlineCache(root: root.appendingPathComponent("cache"))
    try cache.save(.init(pages: [OnlinePage(kind: .personalFM, title: "旧 FM", tracks: tracks), OnlinePage(kind: .playback, title: "普通页面", tracks: tracks)]), owner: "1")
    let io = OnlineCacheIO(cache)
    let loaded = await io.load(owner: "1")
    try check(loaded.pages.map(\.kind) == [.playback])
    try await io.savePlaylists([], owner: "1")
    let cacheFile = try FileManager.default.contentsOfDirectory(at: cache.root, includingPropertiesForKeys: nil).first!
    let saved = try JSONDecoder().decode(OnlineCache.Document.self, from: Data(contentsOf: cacheFile))
    try check(saved.pages.map(\.kind) == [.playback])

    let client = mockClient([])
    OnlineMockProtocol.state.lock.withLock {
        OnlineMockProtocol.state.suggestionReplies = [
            "/weapi/v1/radio/get": [.init(body: #"{"code":500}"#, delay: 0.1), .init(body: #"{"code":200,"data":[\#(songJSON(1)),\#(songJSON(2)),\#(songJSON(3))]}"#)],
            "/weapi/v3/discovery/recommend/songs": [.init(body: #"{"code":200,"data":{"dailySongs":[\#(songJSON(91))]}}"#, delay: 0.4)]
        ]
    }
    let online = OnlineSession(client: client, cache: cache)
    online.validationAccount(.init(id: "1", name: "Fixture"), playlists: [], verifiedCookie: "MUSIC_U=fixture")
    online.openPlaybackSnapshot(tracks, title: "普通页面", kind: .playback)
    let entries = tracks.map { QueueEntry(track: $0) }
    try SessionStore(url: root.appendingPathComponent("session-v1.json")).save(SessionDocument(queue: entries, active: entries[0].id, sourceOrder: entries, queueTitle: "原队列", queueSourceKind: .playback))
    let session = PlayerSession(store: FolderStore(url: root.appendingPathComponent("folders.json")), online: online, onlineAudioSource: { _ in
        try await Task.sleep(for: .milliseconds(100))
        return (audio, Date().addingTimeInterval(600))
    })
    defer { session.shutdown() }
    session.restore(); session.audio.volume = 0
    let visit = online.browser.visit, queue = session.queue.map(\.id)
    session.startPersonalFM()
    try check(!session.lyricsOpen)
    try await waitUntil { !session.fmStarting }
    try check(session.notice?.contains("无法开启私人FM") == true && !session.lyricsOpen)
    try check(session.queue.map(\.id) == queue && session.queueSourceKind == .playback && online.browser.visit == visit)

    online.openRecommendations(style: false)
    try check(online.loading && online.pendingSourceKey == "daily-recommendations")
    session.startPersonalFM()
    try await waitUntil { session.targetedTrack != nil }
    session.locatePlaying()
    try check(session.fmStarting && !session.lyricsOpen)
    try await waitUntil { session.isPersonalFM && session.lyricsOpen }
    try await waitUntil { !online.loading }
    try check(online.page?.kind == .dailyRecommendations && online.browser.sourceKey == "daily-recommendations")
    session.closeLyrics()
    try check(!session.lyricsOpen && session.audio.isPlaying && online.page?.kind == .dailyRecommendations)
    try check(!cache.load(owner: "1").pages.contains { $0.kind == .personalFM })
    print("PASS FM entry failure preserves the page/queue; old browse cache retires on normal writes and pending ordinary pages finish behind lyrics")
}

@MainActor
func personalFMInterleavingAndCancellation() async throws {
    let root = try temporaryDirectory(), audio = root.appendingPathComponent("long.wav")
    try writeWave(audio, seconds: 3)
    let client = mockClient([])
    OnlineMockProtocol.state.lock.withLock {
        OnlineMockProtocol.state.suggestionReplies = ["/weapi/v1/radio/get": [
            .init(body: "{\"code\":200,\"data\":[\(songJSON(1)),\(songJSON(2))]}"),
            .init(body: "{\"code\":200,\"data\":[\(songJSON(3)),\(songJSON(4)),\(songJSON(5))]}", delay: 0.15)
        ]]
    }
    let online = OnlineSession(client: client, cache: OnlineCache(root: try temporaryDirectory()))
    online.validationAccount(.init(id: "1", name: "Fixture"), playlists: [], verifiedCookie: "MUSIC_U=fixture")
    let session = PlayerSession(store: FolderStore(url: root.appendingPathComponent("state/folders.json")), online: online, onlineAudioSource: { info in
        if info.songID == "2" { try await Task.sleep(for: .milliseconds(400)) }
        return (audio, Date().addingTimeInterval(600))
    })
    session.audio.volume = 0; session.startPersonalFM()
    try await waitUntil { session.audio.current?.online?.songID == "1" }
    session.step(1)
    try await waitUntil { session.audio.current?.online?.songID == "2" }
    try check(session.queue.map(\.track.online?.songID) == ["1", "2", "3", "4", "5"])
    session.shutdown()

    OnlineMockProtocol.state.reset([])
    OnlineMockProtocol.state.lock.withLock {
        OnlineMockProtocol.state.suggestionReplies = [
            "/weapi/v1/radio/get": [.init(body: "{\"code\":200,\"data\":[\(songJSON(10))]}"),
                .init(body: "{\"code\":200,\"data\":[\(songJSON(11)),\(songJSON(12))]}", delay: 0.5),
                .init(body: "{\"code\":200,\"data\":[\(songJSON(11)),\(songJSON(12))]}", delay: 0.5)],
            "/eapi/v1/radio/get": [.init(body: "{\"code\":200,\"data\":[\(songJSON(13))]}"),
                .init(body: "{\"code\":200,\"data\":[\(songJSON(20)),\(songJSON(21))]}"),
                .init(body: "{\"code\":200,\"data\":[]}")]
        ]
    }
    let nextOnline = OnlineSession(client: client, cache: OnlineCache(root: try temporaryDirectory()))
    nextOnline.validationAccount(.init(id: "1", name: "Fixture"), playlists: [], verifiedCookie: "MUSIC_U=fixture")
    let next = PlayerSession(store: FolderStore(url: root.appendingPathComponent("next/folders.json")), online: nextOnline, onlineAudioSource: { info in
        if info.songID == "13" { try await Task.sleep(for: .milliseconds(500)) }
        return (audio, Date().addingTimeInterval(600))
    })
    defer { next.shutdown() }
    next.audio.volume = 0; next.startPersonalFM()
    try await waitUntil { next.audio.current?.online?.songID == "10" && next.fm.loading }
    next.step(1); next.setPlayback(false)
    try await Task.sleep(for: .milliseconds(650))
    try check(next.audio.current?.online?.songID == "10" && !next.audio.isPlaying && next.queue.count == 1)
    next.startPersonalFM(selection: .init(mode: .explore))
    try await waitUntil { next.audio.isLoading }
    next.audio.seek(0.1)
    try await Task.sleep(for: .milliseconds(600))
    try check(!next.fmStarting && !next.audio.isLoading && next.fm.selection.mode == .default && next.audio.current?.online?.songID == "10")
    next.step(1)
    next.startPersonalFM(selection: .init(mode: .familiar))
    try await waitUntil { next.audio.current?.online?.songID == "20" }
    try await Task.sleep(for: .milliseconds(650))
    try check(next.audio.current?.online?.songID == "20" && next.fm.selection.mode == .familiar)
    print("PASS FM refill survives pending candidate commit; pause/seek cancel pending starts; old refill waiter cannot advance a new mode")
}

@MainActor
func dailyStyleRecommendationTests() async throws {
    let before = ISO8601DateFormatter().date(from: "2026-11-12T05:59:59+08:00")!
    let after = before.addingTimeInterval(1)
    try check(RecommendationDate.refreshDay(before) == "2026-11-11")
    try check(RecommendationDate.refreshDay(after) == "2026-11-12")
    try check(RecommendationDate.nextRefresh(before) == after)
    var selection = DailyStyleSelection(categoryID: "1", tagIDs: [])
    for id in 1...5 { try check(selection.toggle(String(id), in: "1")) }
    try check(!selection.toggle("6", in: "1") && selection.tagIDs.count == 5)
    try check(selection.toggle("1", in: "1") && !selection.tagIDs.contains("1"))
    try check(selection.toggle("20", in: "2") && selection.tagIDs == ["20"])

    let client = mockClient([]), owner = UUID().uuidString
    let model = OnlineSession(client: client, cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    model.validationAccount(.init(id: owner, name: "Style fixture"), playlists: [], verifiedCookie: "MUSIC_U=fixture")
    let category = #"{"categoryId":1,"categoryName":"曲风","tagVOList":[{"tagId":10,"tagName":"流行"},{"tagId":11,"tagName":"民谣"}]}"#
    let original = "{\"code\":200,\"data\":{\"dailySongs\":[\(songJSON(1))]}}"
    let style = "{\"code\":200,\"data\":{\"dailySongs\":[\(songJSON(2))],\"tags\":\(category)}}"
    OnlineMockProtocol.state.lock.withLock {
        OnlineMockProtocol.state.styleKeyEnabled = true
        OnlineMockProtocol.state.suggestionReplies = [
            "/weapi/v3/discovery/recommend/songs": [.init(body: original), .init(body: "{\"code\":500}"), .init(body: original, delay: 0.1)],
            "/xeapi/homepage/daily/song/config/get": [.init(body: "{\"code\":200,\"data\":{\"categorys\":[\(category)]}}")],
            "/xeapi/homepage/category/daily/song/list": [.init(body: style), .init(body: "{\"code\":500}"), .init(body: style)],
            "/xeapi/homepage/daily/song/tag/save": [.init(body: "{\"code\":200,\"data\":{\"saveSuccess\":true}}")]
        ]
    }
    model.openRecommendations(style: false); try await waitUntil { !model.loading }
    try check(model.page?.kind == .dailyRecommendations && !model.dailyRefreshUsed())
    model.refreshRecommendations(); try await waitUntil { !model.dailyRefreshing }
    try check(!model.dailyRefreshUsed() && model.page?.tracks.first?.id == "netease/1")
    model.refreshRecommendations(); model.refreshRecommendations()
    try await waitUntil { !model.dailyRefreshing }
    try check(model.dailyRefreshUsed())
    let count = OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.paths.filter { $0 == "/weapi/v3/discovery/recommend/songs" }.count }
    model.refreshRecommendations()
    try check(OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.paths.filter { $0 == "/weapi/v3/discovery/recommend/songs" }.count } == count)
    model.dailyStylePickerOpen = true
    await model.prepareDailyStylePicker()
    try check(model.dailyStyleGroups.first?.tags.count == 2 && model.dailyStyleResponse?.songs.first?.id == "2")
    let chosen = DailyStyleSelection(categoryID: "1", tagIDs: ["11"])
    await model.confirmDailyStyle(chosen)
    try check(model.dailyStylePickerOpen && model.dailyStyleError == "风格已保存，歌曲加载失败，请重试" && model.page?.kind == .dailyRecommendations)
    await model.confirmDailyStyle(chosen)
    try check(!model.dailyStylePickerOpen && model.page?.kind == .dailyStyleRecommendations && model.page?.tracks.first?.id == "netease/2")
    try check(OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.paths.filter { $0 == "/xeapi/homepage/daily/song/tag/save" }.count } == 1)
    model.openRecommendations(style: false)
    try check(model.page?.kind == .dailyRecommendations && model.page?.tracks.first?.id == "netease/1")
    model.openRecommendations(style: true)
    try check(model.page?.kind == .dailyStyleRecommendations && model.page?.tracks.first?.id == "netease/2")
    let reopened = OnlineSession(client: client, cache: OnlineCache(root: try temporaryDirectory()))
    defer { reopened.shutdown() }
    reopened.validationAccount(.init(id: owner, name: "Style fixture"), playlists: [], verifiedCookie: "MUSIC_U=fixture")
    try check(reopened.dailyRefreshUsed())
    reopened.openRecommendations()
    try check(reopened.pendingSourceKey == "daily-recommendations/style")
    reopened.validationAccount(.init(id: UUID().uuidString, name: "Other account"), playlists: [], verifiedCookie: "MUSIC_U=other")
    try check(!reopened.dailyRefreshUsed())

    let track = OnlineSong(try OnlineJSON(data: Data(songJSON(7).utf8))).track
    let entries = [QueueEntry(track: track)]
    var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(SessionDocument(queue: entries, active: entries[0].id, queueSourceKind: .dailyRecommendations))) as! [String: Any]
    legacy["queueSourceKind"] = ["recommendationHistory": ["_0": "2026-11-01"]]
    let migrated = try JSONDecoder().decode(SessionDocument.self, from: RecommendationPersistenceMigration.data(JSONSerialization.data(withJSONObject: legacy), cache: false))
    try check(migrated.queueSourceKind == .playback && migrated.queue.map(\.id) == entries.map(\.id) && migrated.active == entries[0].id)
    var cache = OnlineCache.Document()
    cache.pages = [OnlinePage(kind: .dailyRecommendations, title: "保留")]
    var rawCache = try JSONSerialization.jsonObject(with: JSONEncoder().encode(cache)) as! [String: Any]
    var historical = (rawCache["pages"] as! [[String: Any]])[0]
    historical["kind"] = ["recommendationHistory": ["_0": "2026-11-01"]]
    rawCache["pages"] = (rawCache["pages"] as! [[String: Any]]) + [historical]
    let decoded = try JSONDecoder().decode(OnlineCache.Document.self, from: RecommendationPersistenceMigration.data(JSONSerialization.data(withJSONObject: rawCache), cache: true))
    try check(decoded.pages.count == 1 && decoded.pages[0].kind == .dailyRecommendations)
    print("PASS daily style XEAPI, max-five selection, 6am quota, failure/retry, account isolation, mode memory and legacy migration")
}

@MainActor
func dailyRecommendationLateResponseTests() async throws {
    let client = mockClient([]), owner = UUID().uuidString
    let cache = OnlineCache(root: try temporaryDirectory())
    let model = OnlineSession(client: client, cache: cache)
    defer { model.shutdown() }
    model.validationAccount(.init(id: owner, name: "Late response"), playlists: [], verifiedCookie: "MUSIC_U=fixture")
    let original = "{\"code\":200,\"data\":{\"dailySongs\":[\(songJSON(1))]}}"
    let refreshed = "{\"code\":200,\"data\":{\"dailySongs\":[\(songJSON(2))]}}"
    let groups = #"{"code":200,"data":{"categorys":[{"categoryId":1,"categoryName":"曲风","tagVOList":[{"tagId":10,"tagName":"流行"}]}]}}"#
    let styles = "{\"code\":200,\"data\":{\"dailySongs\":[\(songJSON(3))],\"tags\":{\"categoryId\":1,\"tagVOList\":[{\"tagId\":10,\"tagName\":\"流行\"}]}}}"
    OnlineMockProtocol.state.lock.withLock {
        OnlineMockProtocol.state.styleKeyEnabled = true
        OnlineMockProtocol.state.suggestionReplies = [
            "/weapi/v3/discovery/recommend/songs": [.init(body: original), .init(body: refreshed, delay: 0.2)],
            "/xeapi/homepage/daily/song/config/get": [.init(body: groups, delay: 0.2)],
            "/xeapi/homepage/category/daily/song/list": [.init(body: styles, delay: 0.2)]
        ]
    }
    model.openRecommendations(style: false); try await waitUntil { !model.loading }
    model.dailyStylePickerOpen = true
    let picker = Task { await model.prepareDailyStylePicker() }
    try await waitUntil { model.dailyStyleLoading }
    model.closeDailyStylePicker(); await picker.value
    try check(model.dailyStyleResponse == nil && !model.dailyStyleLoading && model.page?.kind == .dailyRecommendations)
    model.refreshRecommendations()
    // Navigation owns a new page token, while the completed refresh still consumes its original account's quota.
    model.openPlaybackSnapshot([], title: "Other page", kind: .playback)
    try await waitUntil { !model.dailyRefreshing }
    try check(model.dailyRefreshUsed() && model.page?.kind == .playback)
    model.validationResetAccount()
    model.validationAccount(.init(id: UUID().uuidString, name: "Other"), playlists: [], verifiedCookie: "MUSIC_U=other")
    OnlineMockProtocol.state.lock.withLock {
        OnlineMockProtocol.state.suggestionReplies["/weapi/v3/discovery/recommend/songs"] = [.init(body: original), .init(body: refreshed, delay: 0.2)]
    }
    model.openRecommendations(style: false); try await waitUntil { !model.loading }
    let previousOwner = model.account!
    model.refreshRecommendations()
    model.validationResetAccount()
    model.validationAccount(.init(id: UUID().uuidString, name: "Newest"), playlists: [], verifiedCookie: "MUSIC_U=newest")
    try await waitUntil { model.dailyRefreshingOwners.isEmpty }
    try check(model.page == nil && !model.dailyRefreshUsed())
    let restored = OnlineSession(client: client, cache: cache)
    defer { restored.shutdown() }
    restored.validationAccount(previousOwner, playlists: [], verifiedCookie: "MUSIC_U=other")
    try check(restored.dailyRefreshUsed())
    print("PASS closing picker rejects late results; refresh receipt survives navigation and account change without overwriting the new view")
}

@MainActor
func unifiedArtistSearchCategory() async throws {
    try check(SearchCategory.allCases == [.combined, .songs, .albums, .playlists, .artists])
    let artists = #"{"code":200,"result":{"artistCount":1,"artists":[{"id":101,"name":"Artist"}]}}"#
    let model = OnlineSession(searchCoverPreparation: { _, _, _ in }, client: mockClient([
        .init(body: searchJSON([1], total: 1))
    ]), cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.artistReplies = [.init(body: artists)] }
    model.search("unified", category: .songs)
    try await waitUntil { !model.loading }
    model.selectSearchCategory(.artists)
    try await waitUntil { !model.loading }
    try check(model.page?.kind.searchCategory == .artists && model.page?.browseItems.first?.entity?.title == "Artist")
    let id = model.page!.browseItems[0].id
    model.browser.location.anchor = id
    try check(model.quickListEntries().map(\.id) == [id] && model.page?.tracks.isEmpty == true)
    model.selectSearchCategory(.songs)
    try await waitUntil { !model.loading }
    model.selectSearchCategory(.artists)
    try await waitUntil { !model.loading }
    try check(model.browser.location.anchor == id)
    print("PASS unified artist category, entity quick list, cached category return and tab order")
}

@MainActor
func searchCollectionReturnPreservesLocation() async throws {
    let artistSearch = #"{"code":200,"result":{"artistCount":1,"artists":[{"id":71,"name":"Test Artist"}]}}"#
    let playlistSearch = #"{"code":200,"result":{"playlistCount":1,"playlists":[{"id":81,"name":"Test Playlist"}]}}"#
    let playlist = "{\"code\":200,\"playlist\":{\"trackIds\":[{\"id\":3}],\"tracks\":[" + songJSON(3) + "]}}"
    let client = mockClient([
        .init(body: #"{"code":200,"songs":[],"total":0}"#),
        .init(body: #"{"code":200,"artist":{"id":71},"hotSongs":[]}"#),
        .init(body: #"{"code":200,"data":{}}"#),
        .init(body: playlistSearch),
        .init(body: playlist)
    ])
    OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.artistReplies = [.init(body: artistSearch)] }
    let model = OnlineSession(searchCoverPreparation: { _, _, _ in }, client: client, cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    for category in [SearchCategory.artists, .playlists] {
        model.search("query", category: category)
        try await waitUntil { !model.loading }
        let origin = OnlinePageKind.classifiedSearch("query", category)
        let entity = try (model.page?.browseItems.first?.entity).unwrap("Missing search result for \(category)")
        model.browser.location.anchor = entity.id
        let history = model.backStack.count
        model.openEntity(entity)
        try await waitUntil { !model.loading }
        try check(model.page?.kind == entity.destination && model.page?.cachedAt != nil)
        model.back()
        try check(model.page?.kind == origin && model.browser.sourceKey == origin.key)
        try check(model.browser.location.anchor == entity.id && model.backStack.count == history)
    }
    print("PASS search returns from artist and playlist with original result, selection and history")
}

@MainActor
func savedAccountSwitchRejectsPreviousContent() async throws {
    let credentials = OnlineCredentialStore(service: "app.sono.validation.switch." + UUID().uuidString)
    defer { try? credentials.save("") }
    let previous = OnlineAccount(id: "42", name: "Old")
    let replacement = OnlineAccount(id: "99", name: "New")
    try credentials.saveSession("MUSIC_U=synthetic-new", account: replacement)
    let client = mockClient([])
    OnlineMockProtocol.state.lock.withLock {
        OnlineMockProtocol.state.suggestionReplies = [
            "/eapi/cloudsearch/pc": [
                .init(body: searchJSON([2], total: 1)),
                .init(body: searchJSON([9], total: 1), delay: 0.4),
                .init(body: searchJSON([3], total: 1))
            ],
            "/weapi/nuser/account/get": [.init(body: #"{"code":200,"profile":{"userId":99,"nickname":"New"}}"#)],
            "/weapi/user/playlist": [.init(body: #"{"code":200,"playlist":[],"more":false}"#)]
        ]
    }
    let model = OnlineSession(client: client, credentials: credentials, cache: OnlineCache(root: try temporaryDirectory()))
    defer { model.shutdown() }
    model.validationAccount(previous, playlists: [], verifiedCookie: "MUSIC_U=synthetic-old")
    model.search("original")
    try await waitUntil { model.page?.tracks.first?.id == "netease/2" && !model.loading }
    var observed: [String] = []
    model.onPageChange = { if model.account?.id == "99" { observed += model.page?.tracks.map(\.id) ?? [] } }
    model.search("latest")
    try await waitUntil { OnlineMockProtocol.state.lock.withLock { OnlineMockProtocol.state.paths.filter { $0 == "/eapi/cloudsearch/pc" }.count == 2 } }
    model.switchAccount(to: replacement.id)
    try await waitUntil { model.account?.id == "99" && !model.accountLoading && !model.loading && !model.playlistsLoading }
    try await Task.sleep(for: .milliseconds(450))
    try check(model.page?.kind == .search("latest") && model.page?.tracks.map(\.id) == ["netease/3"])
    try check(!observed.isEmpty && observed.allSatisfy { $0 == "netease/3" })
    print("PASS account switch reloads route with new credentials and rejects previous content")
}

@MainActor
func onlineInsertionRejectsLatePrewarm() async throws {
    let root = try temporaryDirectory()
    let audio = root.appendingPathComponent("fixture.wav")
    try writeWave(audio, seconds: 30)
    let client = mockClient([])
    OnlineMockProtocol.state.lock.withLock {
        OnlineMockProtocol.state.suggestionReplies = [
            "/eapi/cloudsearch/pc": [.init(body: searchJSON([1, 2, 3], total: 3))]
        ]
    }
    let online = OnlineSession(client: client, cache: OnlineCache(root: root.appendingPathComponent("cache")))
    var lateWarm: CheckedContinuation<Void, Never>?
    var delayed = false
    let session = PlayerSession(store: FolderStore(url: root.appendingPathComponent("folders.json")),
                                online: online, onlineAudioSource: { info in
        if info.songID == "2" && !delayed {
            delayed = true
            await withCheckedContinuation { lateWarm = $0 }
        }
        return (audio, Date().addingTimeInterval(600))
    })
    defer {
        lateWarm?.resume()
        session.shutdown()
    }
    session.audio.volume = 0
    online.search("architecture fixture")
    try await waitUntil { online.page?.tracks.count == 3 && !online.loading }
    let tracks = try (online.page?.tracks).unwrap("Missing online search fixture")
    try check(tracks.count == 3)
    session.onlineShowing = true
    session.playQuickTrack(tracks[0])
    try await waitUntil { session.audio.current?.id == tracks[0].id && lateWarm != nil }
    session.queueTrackNext(tracks[2])
    try await waitUntil { session.audio.validationWarmID == tracks[2].id && session.audio.validationWarmReady }
    lateWarm?.resume()
    lateWarm = nil
    try await Task.sleep(for: .milliseconds(150))
    try check(session.audio.validationWarmID == tracks[2].id && session.audio.validationWarmReady)
    try check(session.audio.current?.id == tracks[0].id)
    print("PASS late prewarm cannot replace the new warm target after editing")
    session.step(1, automatic: true)
    try await waitUntil { session.audio.current?.id == tracks[2].id && !session.audio.isLoading }
    session.step(1, automatic: true)
    try await waitUntil { session.audio.current?.id == tracks[1].id && !session.audio.isLoading }
    print("PASS online insertion takes priority and resumes the original source")
}

@MainActor
func queueFooterPaginationTests() async throws {
    let root = try temporaryDirectory()
    let tracks = try (1...103).map { OnlineSong(try OnlineJSON(data: Data(songJSON($0).utf8))).track }
    let entries = tracks.prefix(50).map { QueueEntry(track: $0) }
    let ids = tracks.map(\.id)
    let replies = [51...100, 101...103].map { range in
        OnlineReply(body: "{\"code\":200,\"songs\":[" + range.map(songJSON).joined(separator: ",") + "]}")
    }
    let online = OnlineSession(client: mockClient(replies), cache: OnlineCache(root: root))
    try SessionStore(url: root.appendingPathComponent("session-v1.json")).save(
        SessionDocument(queue: entries, active: entries[0].id, queueSourceKind: .playlist("P"), referenceOrder: ids))
    let session = PlayerSession(store: FolderStore(url: root.appendingPathComponent("folders.json")), online: online)
    defer { session.shutdown() }
    session.restore()
    try await waitUntil { !session.scanning }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 640),
                          styleMask: [.titled], backing: .buffered, defer: false)
    let host = NSHostingView(rootView: QueueContent(session: session, state: QueuePresentationState(), scale: 1))
    window.contentView = host
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.compactMap { scrollView(in: $0) }.first
    }
    try await waitUntil { scrollView(in: host)?.documentView?.bounds.height ?? 0 > 3000 }
    guard let scroll = scrollView(in: host), let document = scroll.documentView else {
        throw CheckFailure.failed("Queue scroll view missing")
    }
    for count in [100, 103] {
        let previousHeight = document.bounds.height
        scroll.contentView.scroll(to: CGPoint(x: 0, y: previousHeight - scroll.contentView.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await waitUntil { session.upcoming.count == count && document.bounds.height > previousHeight }
    }
    try check(session.queue.map { $0.track.id } == ids)
    try check(session.nextQueueSongIDs(limit: 50).isEmpty)
}
