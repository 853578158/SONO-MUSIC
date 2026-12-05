import AppKit
import ImageIO
import QuartzCore

@MainActor
func browserGeometryReuse() throws {
    let folder = UUID(), size = CGSize(width: 1440, height: 900)
    let tracks = (0..<1376).map { i in LocalTrack(id: "reuse-\(i)", folderID: folder, url: URL(fileURLWithPath: "/\(i).wav"), title: "歌曲 \(i)", artist: "Artist", album: "", duration: 10, coverURL: nil, playable: true) }
    let browser = MusicBrowser()
    let field = browser.geometry(tracks: tracks, viewport: size)
    let data = browser.data(for: tracks)
    for _ in 0..<30 {
        browser.pan(to: CGPoint(x: -500, y: -200), tracks: tracks, viewport: size)
        try check(browser.geometry(tracks: tracks, viewport: size) === field)
        try check(browser.data(for: tracks) === data)
    }
    try check(browser.filtered(tracks) == tracks)
    var changed = tracks
    let first = tracks[0]
    changed[0] = LocalTrack(id: first.id, folderID: first.folderID, url: first.url, title: "Updated title", artist: first.artist, album: first.album, duration: first.duration, coverURL: first.coverURL, playable: first.playable)
    try check(browser.data(for: changed) !== data)
    try check(browser.geometry(tracks: changed, viewport: size) !== field)
    browser.search("Updated", in: changed)
    try check(browser.filtered(changed).map(\.id) == [first.id])
    try check(browser.filtered(tracks).isEmpty)
    try check(ArtworkPixelSize.steps.allSatisfy { ArtworkPixelSize.bucket($0) == $0 })
    for pixels in 1...1440 { try check(ArtworkPixelSize.bucket(pixels) >= pixels) }
    let online = MusicBrowser()
    online.sourceTotal = tracks.count
    online.switchSource("playlist/seat-revalidation", intent: .root)
    let onlineData = online.data(for: tracks)
    let onlineGeometry = online.geometry(tracks: tracks, viewport: size)
    let refreshed = online.data(for: changed)
    try check(refreshed.tracks[0].title == "Updated title" && refreshed !== onlineData)
    try check(refreshed.assignment == onlineData.assignment)
    try check(online.geometry(tracks: changed, viewport: size) === onlineGeometry)
    // Retina cards use the nearest sufficient bucket; expansion upgrades separately.
    try check(ArtworkPixelSize.bucket(560) == 640 && ArtworkPixelSize.bucket(848) == 896)
    try check(ArtworkPixelSize.bucket(272) == 320)
}

private final class ArtworkProtocolState: @unchecked Sendable {
    let lock = NSLock()
    var data = Data(), requests: [URLRequest] = []
    var statusOverrides: [String: Int] = [:]
    var active = 0, peak = 0
}
private final class ArtworkTestProtocol: URLProtocol, @unchecked Sendable {
    static let state = ArtworkProtocolState()
    private let lock = NSRecursiveLock()
    private var closed = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.state.lock.withLock {
            Self.state.requests.append(request); Self.state.active += 1
            Self.state.peak = max(Self.state.peak, Self.state.active)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.08) { [self] in
            lock.withLock {
                guard !closed else { return }
                closed = true
                let data = Self.state.lock.withLock { Self.state.active -= 1; return Self.state.data }
                let bad = request.url!.path.contains("corrupt")
                let status = Self.state.lock.withLock { Self.state.statusOverrides[request.url!.path] }
                    ?? (request.url!.path.contains("failed") ? 503 : request.url!.path.contains("missing") ? 404 : 200)
                client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: bad ? Data("not an image".utf8) : data)
                client?.urlProtocolDidFinishLoading(self)
            }
        }
    }
    override func stopLoading() {
        lock.withLock {
            guard !closed else { return }; closed = true
            Self.state.lock.withLock { Self.state.active -= 1 }
        }
    }
}

@MainActor
func artworkLargerEncodedReuse() async throws {
    let context = CGContext(data:nil,width:900,height:600,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
    let bytes = NSMutableData(), writer = CGImageDestinationCreateWithData(bytes,"public.png" as CFString,1,nil)!
    CGImageDestinationAddImage(writer,context.makeImage()!,nil); try check(CGImageDestinationFinalize(writer))
    ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.data = bytes as Data; ArtworkTestProtocol.state.requests = [] }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ArtworkTestProtocol.self]
    configuration.urlCache = URLCache(memoryCapacity:16*1024*1024,diskCapacity:0,diskPath:nil)
    let session = URLSession(configuration:configuration); defer { session.invalidateAndCancel() }
    let store = BrowseArtworkStore(session:session), url = URL(string:"https://p3.music.126.net/encoded-reuse?variant=a")!
    let raw: ArtworkBitmap? = await withCheckedContinuation { continuation in
        _ = store.requestOriginal(url,pixels:1200,foreground:true) { continuation.resume(returning:$0) }
    }
    try check(raw?.image.width == 900 && store.validationCacheBytes == 0)
    let profile = ArtworkPresentation(.displayP3)!
    let display: ArtworkBitmap? = await withCheckedContinuation { continuation in
        _ = store.request(url,pixels:512,center:true,presentation:profile) { continuation.resume(returning:$0) }
    }
    try check(display?.image.width == 512 && display?.original == nil && CFEqual(display!.image.colorSpace,profile.colorSpace))
    try check(ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests.count } == 1)
    var revisit: ArtworkBitmap?
    _ = store.request(url,pixels:512,center:true,presentation:profile) { revisit = $0 }
    try check(revisit === display)
    // Other query variants and a lower-resolution encoded rendition cannot satisfy this demand.
    let different = URL(string:"https://p3.music.126.net/encoded-reuse?variant=b")!
    let _: ArtworkBitmap? = await withCheckedContinuation { continuation in
        _ = store.request(different,pixels:512,center:true,presentation:profile) { continuation.resume(returning:$0) }
    }
    try check(ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests.count } == 2)
    let previewURL = URL(string:"https://p3.music.126.net/encoded-reuse?variant=c")!
    for pixels in [192,1200] {
        let bitmap: ArtworkBitmap? = await withCheckedContinuation { continuation in
            _ = store.requestOriginal(previewURL,pixels:pixels,foreground:true) { continuation.resume(returning:$0) }
        }
        try check(bitmap != nil)
    }
    let requests = ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests }
    try check(requests.count == 4 && requests.last?.url?.query?.contains("param=1200y1200") == true)
    print("PASS encoded artwork reuse: late display uses cached larger CDN rendition, correct size/profile/identity, variants and final originals remain isolated")
}

@MainActor
func artworkDerivedFailureRecovery() async throws {
    let context = CGContext(data:nil,width:16,height:16,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
    let data = NSMutableData(), writer = CGImageDestinationCreateWithData(data,"public.png" as CFString,1,nil)!
    CGImageDestinationAddImage(writer,context.makeImage()!,nil); try check(CGImageDestinationFinalize(writer))
    ArtworkTestProtocol.state.lock.withLock {
        ArtworkTestProtocol.state.data = data as Data; ArtworkTestProtocol.state.requests = []
        ArtworkTestProtocol.state.statusOverrides = [:]
    }
    defer { ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.statusOverrides = [:] } }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ArtworkTestProtocol.self]; configuration.urlCache = nil
    let session = URLSession(configuration:configuration); defer { session.invalidateAndCancel() }
    let profiles = [ArtworkPresentation(.sRGB)!, ArtworkPresentation(.displayP3)!]
    for (path, retryable) in [("derived-failed",true),("derived-missing",false)] {
        let store = BrowseArtworkStore(session:session), url = URL(string:"https://derived.test/"+path)!
        var delivered = 0
        _ = store.requestOriginal(url,pixels:1200,foreground:true) { bitmap in precondition(bitmap == nil); delivered += 1 }
        for profile in profiles {
            _ = store.request(url,pixels:1200,center:true,progressive:true,presentation:profile) { bitmap in precondition(bitmap == nil); delivered += 1 }
        }
        try await waitUntil { delivered == 3 }
        for profile in profiles {
            try check(store.hasFailure(url,presentation:profile))
            try check(store.retryableFailure(url,presentation:profile) == retryable)
        }
        try check(ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests.filter { $0.url!.path == url.path }.count } == 1)
        ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.statusOverrides[url.path] = 200 }
        // A fresh explicit demand can recover; success must clear old profile failures.
        var recovered = 0
        _ = store.requestOriginal(url,pixels:1200,foreground:true) { bitmap in precondition(bitmap != nil); recovered += 1 }
        for profile in profiles {
            _ = store.request(url,pixels:1200,center:true,presentation:profile) { bitmap in precondition(bitmap?.original == nil && bitmap != nil); recovered += 1 }
        }
        try await waitUntil { recovered == 3 }
        for profile in profiles { try check(!store.hasFailure(url,presentation:profile)) }
        try check(ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests.filter { $0.url!.path == url.path }.count } == 2)
    }
    print("PASS derived artwork failures: shared 503/404 classification per profile, one transfer and successful recovery")
}

@MainActor
func artworkNetworkDemandIsolation() async throws {
    let context = CGContext(data: nil, width: 900, height: 900, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(gray: 0.5, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 900, height: 900))
    let encoded = NSMutableData()
    let writer = CGImageDestinationCreateWithData(encoded, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil); try check(CGImageDestinationFinalize(writer))
    ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.data = encoded as Data; ArtworkTestProtocol.state.requests = []; ArtworkTestProtocol.state.active = 0; ArtworkTestProtocol.state.peak = 0 }
    let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ArtworkTestProtocol.self]
    let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
    let store = BrowseArtworkStore(session: session, bitmapBudget: 48 * 1024 * 1024), url = URL(string: "https://p3.music.126.net/coalesced?param=99y99")!
    let shardURL = URL(string: "https://p4.music.126.net/coalesced?param=99y99")!
    try check(ArtworkResource.matches(url, shardURL))
    try check(!ArtworkResource.matches(url, URL(string: "https://example.test/coalesced?param=99y99")!))
    try check(!ArtworkResource.matches(url, URL(string: "https://p4.music.126.net/changed?param=99y99")!))
    var cancelled = false, result: ArtworkBitmap?
    let first = store.request(url, pixels: 280, center: false) { _ in cancelled = true }
    let second = store.request(shardURL, pixels: 300, center: true) { result = $0 }
    try check(store.validationPendingRequests == 1)
    try check(store.validationPriority(first) == .veryHigh)
    store.setPriority(second, center: false)
    try check(store.validationPriority(first) == .normal)
    store.setPriority(first, center: true)
    try check(store.validationPriority(second) == .veryHigh)
    store.cancel(first)
    try check(store.validationPriority(second) == .normal)
 try await waitUntil { result != nil }
    try check(!cancelled && result!.image.width == 320)
    var cached: ArtworkBitmap?
    try check(store.request(shardURL, pixels: 144, center: true) { cached = $0 } == nil)
    try check(cached === result)
    let requests = ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests }
    try check(requests.count == 1)
    let parameters = URLComponents(url: requests[0].url!, resolvingAgainstBaseURL: false)!.queryItems!.filter { $0.name == "param" }
    try check(parameters.count == 1 && parameters[0].value == "320y320")
    var preview: ArtworkBitmap?, upgraded: ArtworkBitmap?
    let upgradeToken = store.request(url, pixels: 640, center: true, preview: { preview = $0 }) { upgraded = $0 }
    try check(preview === result && upgraded == nil && upgradeToken != nil)
    store.cancel(upgradeToken)
    var successes = 0
    let shared = URL(string: "https://example.test/shared")!
    _ = store.request(shared, pixels: 640, center: false) { if $0 != nil { successes += 1 } }
    _ = store.request(shared, pixels: 448, center: true) { if $0 != nil { successes += 1 } }
    try check(store.validationPendingRequests == 1)
    try await waitUntil { successes == 2 }
    var failed = 0
    for name in ["corrupt", "failed"] {
        _ = store.request(URL(string: "https://example.test/\(name)")!, pixels: 144, center: false) { if $0 == nil { failed += 1 } }
    }
    try await waitUntil { failed == 2 }
    try check(store.validationWorkerLimit == 7)
    for i in 0..<30 {
        let token = store.request(URL(string: "https://example.test/cancel-\(i)")!, pixels: 640, center: false) { _ in cancelled = true }
        store.cancel(token)
    }
    try await waitUntil { store.validationOperationCount == 0 }
    try check(store.validationPendingRequests == 0 && !cancelled)
    try check(ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests.filter { $0.url!.path == "/corrupt" }.count } == 1)
    var filled = 0
    for i in 0..<24 {
        _ = store.request(URL(string: "https://example.test/budget-\(i)")!, pixels: 848, center: false) { if $0 != nil { filled += 1 } }
    }
    try await waitUntil { filled == 24 }
    let peak = ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.peak }
    try check(peak > 2 && peak <= store.validationWorkerLimit)
    try check(store.validationCacheBytes <= 48 * 1024 * 1024 && store.validationCacheEntries <= 160)
    try check(store.validationCacheEntries < 24) // Larger than the budget must actually evict.

    // Six occupied neighbor slots must not block a newly selected center.
    let reserved = BrowseArtworkStore(session: session)
    var reservedCompletions = 0
    for i in 0..<8 {
        _ = reserved.request(URL(string: "https://example.test/reserved-\(i)")!, pixels: 144, center: false, visible: i < 6) { _ in reservedCompletions += 1 }
    }
    try await waitUntil { ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests.filter { $0.url!.path.hasPrefix("/reserved-") }.count == 6 } }
    _ = reserved.request(URL(string: "https://example.test/urgent-center")!, pixels: 144, center: true) { _ in reservedCompletions += 1 }
    try await waitUntil(seconds: 0.06) { ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests.contains { $0.url!.path == "/urgent-center" } } }
    let order = ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests.map { $0.url!.path } }
    try check(!order.contains("/reserved-6"))
    try await waitUntil { reservedCompletions == 9 }

    // A new bitmap store (e.g. a revisited scene) reuses downloaded bytes even
    // without the first store's decoded memory, independent of HTTP freshness.
    let encodedCache = URLCache(memoryCapacity: 2 * 1024 * 1024, diskCapacity: 0)
    let reusableConfig = URLSessionConfiguration.ephemeral
    reusableConfig.protocolClasses = [ArtworkTestProtocol.self]; reusableConfig.urlCache = encodedCache
    let reusableSession = URLSession(configuration: reusableConfig)
    defer { reusableSession.invalidateAndCancel() }
    let reusableURL = URL(string: "https://p3.music.126.net/revisit")!
    let alternateURL = URL(string: "https://p4.music.126.net/revisit")!
    var initial: ArtworkBitmap?, revisited: ArtworkBitmap?
    let initialStore = BrowseArtworkStore(session: reusableSession, bitmapBudget: 48 * 1024 * 1024)
    _ = initialStore.request(reusableURL, pixels: 320, center: true) { initial = $0 }
    try await waitUntil { initial != nil }
    let requestCount = ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests.count }
    let revisitedStore = BrowseArtworkStore(session: reusableSession)
    _ = revisitedStore.request(alternateURL, pixels: 320, center: true) { revisited = $0 }
    try await waitUntil { revisited != nil }
    try check(ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests.count } == requestCount)
    try check(initial !== revisited && revisited!.image.width == 320)
    var pressureReady = 0
    for index in 0..<24 {
        _ = initialStore.request(URL(string: "https://example.test/revisit-pressure-\(index)")!, pixels: 848, center: false) {
            if $0 != nil { pressureReady += 1 }
        }
    }
    try await waitUntil { pressureReady == 24 }
    let afterPressure = ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests.count }
    var immediate: ArtworkBitmap?, restored: ArtworkBitmap?
    _ = initialStore.request(reusableURL, pixels: 320, center: true, preview: { immediate = $0 }) { restored = $0 }
    try check(immediate?.image === initial?.preview?.image && immediate != nil && restored == nil)
    try await waitUntil { restored != nil }
    try check(ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests.count } == afterPressure)
    try check(initialStore.validationPreviewBytes <= 64 * 1024 * 1024 && initialStore.validationPreviewEntries <= 2048)
}

@MainActor
func artworkPipelineBackpressureAndCacheLane() async throws {
    let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let bytes = NSMutableData()
    let writer = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil); try check(CGImageDestinationFinalize(writer))
    ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.data = bytes as Data; ArtworkTestProtocol.state.requests = []; ArtworkTestProtocol.state.active = 0; ArtworkTestProtocol.state.peak = 0 }
    let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ArtworkTestProtocol.self]
    config.urlCache = URLCache(memoryCapacity: 4 * 1024 * 1024, diskCapacity: 0)
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let store = BrowseArtworkStore(session: session)
    let queue = ArtworkLoadOperation.validationDecodeWorkers
    queue.isSuspended = true
    defer { queue.isSuspended = false }
    var completed = 0
    for i in 0..<18 {
        _ = store.request(URL(string: "https://pipeline.test/network-\(i)")!, pixels: 128, center: false) { if $0 != nil { completed += 1 } }
    }
    try await waitUntil { store.validationDecodeBacklog >= 4 && store.validationNetworkCount == 0 }
    let dispatched = ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests.count }
    try check(dispatched >= 6 && dispatched < 18 && completed == 0)
    // The network lane has been released even though decode workers are blocked.
    try check(store.validationDecodeBacklog >= dispatched)
    queue.isSuspended = false
    try await waitUntil { completed == 18 && store.validationOperationCount == 0 }
    let cachedURL = URL(string: "https://pipeline.test/cached")!
    let request = URLRequest(url: cachedURL, cachePolicy: .returnCacheDataElseLoad)
    config.urlCache!.storeCachedResponse(CachedURLResponse(response: HTTPURLResponse(url: cachedURL, statusCode: 200, httpVersion: nil, headerFields: nil)!, data: bytes as Data), for: request)
    var cached = false
    let count = ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests.count }
    _ = store.request(cachedURL, pixels: 128, center: true) { cached = $0 != nil }
    try await waitUntil { cached }
    try check(ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests.count } == count)
    var cancelled = false
    store.updateRequests {
        for i in 0..<40 {
            let token = store.request(URL(string: "https://pipeline.test/never-started-\(i)")!, pixels: 128, center: false) { _ in cancelled = true }
            store.cancel(token)
        }
    }
    try await waitUntil { store.validationOperationCount == 0 }
    try check(!cancelled && store.validationPendingRequests == 0)
}

@MainActor
func artworkExpansionPreservesBestCover() async throws {
    let root = try temporaryDirectory(), viewport = CGSize(width: 1440, height: 900), folder = UUID()
    let source = root.appendingPathComponent("expansion.png")
    let context = CGContext(data: nil, width: 1200, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(gray: 0.6, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 1200, height: 1200))
    let writer = CGImageDestinationCreateWithURL(source as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil); try check(CGImageDestinationFinalize(writer))
    let tracks = try (0..<180).map { index in
        let cover = root.appendingPathComponent("expansion-\(index).png")
        try FileManager.default.linkItem(at: source, to: cover)
        return LocalTrack(id: "expansion-\(index)", folderID: folder, url: root.appendingPathComponent("\(index).wav"),
                          title: "Track \(index)", artist: "Test", album: "", duration: 10, coverURL: cover, playable: true)
    }
    let browser = MusicBrowser(), originalLayout = browser.layout
    defer { browser.setLayout(originalLayout) }
    browser.setLayout(.wall); browser.prepare(tracks: tracks, viewport: viewport)
    let store = BrowseArtworkStore(bitmapBudget: 48 * 1024 * 1024)
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport), artworkStore: store)
    defer { scene.dispose() }
    func configure() { scene.configure(tracks: tracks, browser: browser, reduceMotion: true, play: { _ in }) }
    configure()
    try await waitUntil { store.validationPendingRequests == 0 }
    let before = scene.validationSnapshot(), camera = browser.location.camera
    let candidate = try tracks.first { track in
        guard let rect = before.frames[track.id], let pixels = before.loadedPixels[track.id] else { return false }
        return rect.intersects(CGRect(origin: .zero, size: viewport)) && pixels > 96 && pixels <= 512
    }.unwrap("No visible small wall card for expansion regression")
    // Evict the resource cache while the visible CALayer still retains its sharper bitmap.
    for track in tracks.suffix(12) {
        var ready = false
        _ = store.request(track.coverURL!, pixels: 1200, center: false) { ready = $0 != nil }
        try await waitUntil { ready }
    }
    var fallback: ArtworkBitmap?
    let token = store.request(candidate.coverURL!, pixels: 1200, center: true, preview: { fallback = $0 }) { _ in }
    try check(fallback?.image.width == 96) // Confirm eviction, rather than accidentally testing a warm full-size hit.
    store.cancel(token)
    browser.expand(candidate.id, tracks: tracks, viewport: viewport); configure()
    let expanding = scene.validationSnapshot()
    try check(expanding.loadedPixels[candidate.id]! >= before.loadedPixels[candidate.id]!)
    try check(expanding.images[candidate.id] == before.images[candidate.id])
    try await waitUntil { store.validationPendingRequests == 0 }
    try check(scene.validationSnapshot().loadedPixels[candidate.id]! >= expanding.requestedPixels[candidate.id]!)

    // A new small card borrows an already decoded 896px result. Record the real
    // bitmap size so it remains reusable even after the shared cache evicts it.
    browser.collapse(); browser.pan(to: camera, tracks: tracks, viewport: viewport)
    let reused = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport), artworkStore: store)
    defer { reused.dispose() }
    reused.configure(tracks: tracks, browser: browser, reduceMotion: true, play: { _ in })
    try await waitUntil { store.validationPendingRequests == 0 }
    let borrowed = reused.validationSnapshot()
    try check(borrowed.requestedPixels[candidate.id] == 320 && borrowed.loadedPixels[candidate.id] == 896)
    for track in tracks.suffix(24).prefix(12) {
        var ready = false
        _ = store.request(track.coverURL!, pixels: 1200, center: false) { ready = $0 != nil }
        try await waitUntil { ready }
    }
    fallback = nil
    let checkEviction = store.request(candidate.coverURL!, pixels: 1200, center: true, preview: { fallback = $0 }) { _ in }
    try check(fallback?.image.width == 96)
    store.cancel(checkEviction)
    browser.expand(candidate.id, tracks: tracks, viewport: viewport)
    reused.configure(tracks: tracks, browser: browser, reduceMotion: true, play: { _ in })
    let retained = reused.validationSnapshot()
    try check(retained.images[candidate.id] == borrowed.images[candidate.id])
    try check(retained.requestedPixels[candidate.id] == 320 && retained.loadedPixels[candidate.id] == 896)
    try await waitUntil { store.validationPendingRequests == 0 }

    // An unsuccessful larger rendition must retain the valid cover, too.
    try Data("broken upgrade".utf8).write(to: candidate.coverURL!)
    let larger = CGSize(width: 1800, height: 1125)
    reused.frame.size = larger
    browser.expand(candidate.id, tracks: tracks, viewport: larger)
    reused.configure(tracks: tracks, browser: browser, reduceMotion: true, play: { _ in })
    try check(reused.validationSnapshot().requestedPixels[candidate.id] == 1200)
    try await waitUntil { store.validationPendingRequests == 0 }
    try check(reused.validationSnapshot().images[candidate.id] == retained.images[candidate.id])
    try check(reused.validationSnapshot().loadedPixels[candidate.id] == 896)
}

@MainActor
func artworkPanReturnAfterEviction() async throws {
    let root = try temporaryDirectory(), viewport = CGSize(width: 1440, height: 900), folder = UUID()
    let source = root.appendingPathComponent("cover.png")
    let context = CGContext(data: nil, width: 1200, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(gray: 0.7, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 1200, height: 1200))
    let writer = CGImageDestinationCreateWithURL(source as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil); try check(CGImageDestinationFinalize(writer))
    let tracks = try (0..<180).map { index in
        let cover = root.appendingPathComponent("cover-\(index).png")
        try FileManager.default.linkItem(at: source, to: cover)
        return LocalTrack(id: "pan-return-\(index)", folderID: folder, url: root.appendingPathComponent("\(index).wav"),
                          title: "Track \(index)", artist: "Test", album: "", duration: 10, coverURL: cover, playable: true)
    }
    let browser = MusicBrowser(), originalLayout = browser.layout
    defer { browser.setLayout(originalLayout) }
    browser.setLayout(.wall); browser.prepare(tracks: tracks, viewport: viewport)
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport))
    defer { scene.dispose() }
    func configure() { scene.configure(tracks: tracks, browser: browser, reduceMotion: true, play: { _ in }) }
    configure()
    try await waitUntil { scene.validationSnapshot().loadedPixels.values.allSatisfy { $0 > 0 } }
    let first = scene.validationSnapshot(), camera = browser.location.camera
    try check(!first.identities.isEmpty)
    let field = browser.geometry(tracks: tracks, viewport: viewport)
    browser.pan(to: field.centered(on: tracks.count - 1), tracks: tracks, viewport: viewport); configure()
    try check(!Set(scene.validationSnapshot().identities.keys).isSuperset(of: first.identities.keys))
    // Moving through several Retina screens evicts the first screen's full bitmaps.
    for track in tracks.suffix(36) {
        var ready = false
        _ = BrowseArtworkStore.shared.request(track.coverURL!, pixels: 1200, center: false) { _ in ready = true }
        try await waitUntil { ready }
    }
    browser.pan(to: camera, tracks: tracks, viewport: viewport)
    configure()
    let returned = scene.validationSnapshot()
    // The visible viewport is ready synchronously; the screen-edge buffer can
    // be rebuilt on later display ticks without delaying this camera commit.
    let firstVisible = Set(first.frames.filter { $0.value.intersects(scene.bounds) }.map(\.key))
    try check(Set(returned.identities.keys).isSuperset(of: firstVisible))
    try check(Set(returned.identities.keys).isSubset(of: Set(first.identities.keys)))
    // Inspect synchronously: disk reads/decoding on a later turn cannot hide a blank return.
    try check(returned.loadedPixels.values.allSatisfy { $0 > 0 })
    try check(returned.loadedPixels.values.contains { $0 == 96 }) // Test actually exercises the compact rendition path.
}

@MainActor
func artworkPanAfterEntranceRevealsNewCards() async throws {
    let viewport = CGSize(width: 1024, height: 720), folder = UUID()
    let tracks = (0..<180).map { index in
        LocalTrack(id: "entrance-pan-\(index)", folderID: folder, url: URL(fileURLWithPath: "/\(index).wav"),
                   title: "Track \(index)", artist: "Test", album: "", duration: 10, coverURL: nil, playable: true)
    }
    let browser = MusicBrowser(), originalLayout = browser.layout
    defer { browser.setLayout(originalLayout) }
    browser.setLayout(.wall); browser.prepare(tracks: tracks, viewport: viewport)
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: viewport), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport))
    window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    func configure() { scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in }) }
    configure()
    try await waitUntil { scene.validationSnapshot().phase == "idle" && scene.validationSnapshot().entranceStarts.isEmpty }
    let first = scene.validationSnapshot(), camera = browser.location.camera
    // mouseDown/scrollWheel both run this exact production interruption path.
    scene.validationInterruptLayout()
    browser.pan(to: browser.geometry(tracks: tracks, viewport: viewport).centered(on: 179), tracks: tracks, viewport: viewport)
    configure()
    let away = scene.validationSnapshot()
    try check(!away.identities.isEmpty && !Set(away.identities.keys).isSuperset(of: first.identities.keys))
    // First viewport entry must animate even when the bitmap is immediately
    // available. A cached bitmap is not a completed per-source reveal record.
    try check(!away.entranceStarts.isEmpty)
    try check(Set(away.entranceStarts.keys).isDisjoint(with: first.identities.keys))
    try await waitUntil { scene.validationSnapshot().entranceStarts.isEmpty }
    scene.validationInterruptLayout()
    browser.pan(to: camera, tracks: tracks, viewport: viewport); configure()
    let returned = scene.validationSnapshot()
    func visibleIDs(_ snapshot: BrowseCanvas.ValidationSnapshot) -> Set<String> {
        Set(snapshot.frames.filter { $0.value.intersects(scene.bounds) }.map(\.key))
    }
    let firstVisible = visibleIDs(first)
    try check(!firstVisible.isEmpty && visibleIDs(returned) == firstVisible)
    try check(firstVisible.allSatisfy { returned.hidden[$0] == false && (returned.opacities[$0] ?? 0) > 0.99 })
    try check(returned.entranceStarts.isEmpty)
    // Offscreen preparation is incremental and can pause while occluded.
    // Confirm that a previously revealed visible card was actually culled.
    let culled = visibleIDs(away).intersection(away.entranceStarts.keys).subtracting(returned.identities.keys)
    try check(!culled.isEmpty)
    // Recreated layers must preserve their completed reveal.
    browser.pan(to: browser.geometry(tracks: tracks, viewport: viewport).centered(on: 179), tracks: tracks, viewport: viewport)
    configure()
    let revisited = scene.validationSnapshot()
    try check(visibleIDs(revisited) == visibleIDs(away))
    try check(culled.allSatisfy { revisited.hidden[$0] == false && (revisited.opacities[$0] ?? 0) > 0.99 })
    try check(revisited.entranceStarts.isEmpty)
}

@MainActor
func artworkSceneReplacementAndTeardown() async throws {
    let root = try temporaryDirectory(), folder = UUID(), viewport = CGSize(width: 1440, height: 900)
    func track(_ url: URL) -> LocalTrack {
        LocalTrack(id: "same-id", folderID: folder, url: root.appendingPathComponent("song.wav"), title: "Artwork", artist: "Test", album: "", duration: 1, coverURL: url, playable: true)
    }
    func image(_ name: String, gray: CGFloat) throws -> URL {
        let url = root.appendingPathComponent(name + ".png")
        let context = CGContext(data: nil, width: 1200, height: 1200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(gray: gray, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 1200, height: 1200))
        let writer = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, context.makeImage()!, nil); try check(CGImageDestinationFinalize(writer))
        return url
    }
    let a = try track(image("a", gray: 0.2)), b = try track(image("b", gray: 0.8))
    let browser = MusicBrowser(), original = browser.layout
    defer { browser.setLayout(original) }
    browser.setLayout(.carousel); browser.prepare(tracks: [a], viewport: viewport)
    var scene: BrowseCanvas? = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport))
    scene!.configure(tracks: [a], browser: browser, reduceMotion: true, play: { _ in })
    scene!.configure(tracks: [b], browser: browser, reduceMotion: true, play: { _ in })
    try await waitUntil { (scene!.validationSnapshot().loadedPixels[b.id] ?? 0) > 0 }
    let pixels = scene!.validationSnapshot().loadedPixels[b.id]!
    var expected: ArtworkBitmap?
    _ = BrowseArtworkStore.shared.request(b.coverURL!, pixels: pixels, center: true) { expected = $0 }
    try await waitUntil { expected != nil }
    try check(scene!.validationSnapshot().images[b.id] == ObjectIdentifier(expected!.image))
    try await Task.sleep(for: .milliseconds(100))
    try check(scene!.validationSnapshot().images[b.id] == ObjectIdentifier(expected!.image))
    let corrupt = root.appendingPathComponent("corrupt.png"); try Data("broken".utf8).write(to: corrupt)
    BrowseDiagnostics.shared.begin()
    scene!.configure(tracks: [track(corrupt)], browser: browser, reduceMotion: true, play: { _ in })
    try await waitUntil { BrowseArtworkStore.shared.validationPendingRequests == 0 }
    scene!.validationScroll(delta: 0, precise: true, phase: .began)
    for _ in 0..<30 { scene!.validationScroll(delta: 1, precise: true, phase: .changed) }
    let report = BrowseDiagnostics.shared.report(), counts = report["counts"] as! [String: Int]
    try check(counts["artwork.request"] == 1 && counts["artwork.failed"] == 1)
    // A failed replacement switches to Electron default artwork without claiming decoded source pixels.
    try check(scene!.validationSnapshot().loadedPixels[b.id] == 0)
    try check(scene!.validationSnapshot().images[b.id] != nil && scene!.validationSnapshot().images[b.id] != ObjectIdentifier(expected!.image))
    scene!.dispose()
    try check(scene!.validationSnapshot().identities.isEmpty && !scene!.validationSnapshot().snapActive && !scene!.validationSnapshot().transitioning)
    weak var released = scene
    scene = nil
    try await waitUntil { released == nil }
}

/// Runs the production canvas in an on-screen NSWindow. Automated state/input
/// calls are controlled workloads; they do not replace physical gesture testing.
@MainActor
func browsePerformanceProbe() async throws {
    let args = CommandLine.arguments
    guard let index = args.firstIndex(of: "--browse-performance"), args.indices.contains(index + 1) else { throw CheckFailure.failed("Missing performance output path") }
    let output = URL(fileURLWithPath: args[index + 1])
    let root = output.deletingLastPathComponent().appendingPathComponent("fixtures-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let folder = UUID(), viewport = CGSize(width: 1440, height: 900)
    var results: [[String: Any]] = []
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let browser = MusicBrowser(), previous = browser.layout
    defer { browser.setLayout(previous) }
    BrowseDiagnostics.shared.begin()
    let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 30, y: 30), size: viewport), styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.title = "Sono — controlled browse performance"
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport))
    window.contentView = scene; window.makeKeyAndOrderFront(nil); app.activate()
    defer { scene.dispose(); window.close() }
    let budget = (window.screen?.minimumRefreshInterval ?? 1 / 60) * 1000
    func pause(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }
    func measure(_ name: String, round: Int, _ action: () async throws -> Void) async throws {
        BrowseDiagnostics.shared.begin(metadata: ["scenario": name, "round": String(round), "tracks": "1376", "viewport": "1440x900 (resize scenario varies)",
                                                "screenMaxFPS": String(window.screen?.maximumFramesPerSecond ?? 0), "backingScale": String(describing: window.backingScaleFactor),
                                                "cache": "bitmap cold uses unique local paths; OS disk cache not purged; hot reuses same paths"])
        try await action()
        results.append(BrowseDiagnostics.shared.report(frameBudgetMs: budget))
        print("BROWSE_PROBE \(round) \(name)")
    }
    for round in 1...5 {
        var covers: [URL] = []
        for imageIndex in 0..<24 {
            let url = root.appendingPathComponent("r\(round)-\(imageIndex).jpg")
            let context = CGContext(data: nil, width: 1800, height: 1800, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.setFillColor(CGColor(red: Double(imageIndex % 7) / 7, green: Double(imageIndex % 5) / 5, blue: 0.45, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 1800, height: 1800))
            context.setFillColor(CGColor(gray: 0.8, alpha: 1)); context.fillEllipse(in: CGRect(x: imageIndex * 12, y: 250, width: 1100, height: 1100))
            let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, context.makeImage()!, nil)
            try check(CGImageDestinationFinalize(destination)); covers.append(url)
        }
        let tracks = (0..<1376).map { i in
            LocalTrack(id: "track-\(i)", folderID: folder, url: root.appendingPathComponent("song-\(i).wav"), title: "歌曲 \(i) · Controlled Artwork", artist: "Sono performance sample", album: "Sample", duration: 120, coverURL: i % 11 == 0 ? nil : covers[i % covers.count], playable: true)
        }
        func configure() { scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in }) }
        browser.setLayout(.wall); browser.location = BrowserLocation(); browser.prepare(tracks: tracks, viewport: viewport)
        // This phase may include departure from the previous layout. Fresh cold
        // measurements use ColdBrowseProbe, with a new canvas each round.
        try await measure("wall-entry", round: round) { configure(); try await pause(0.8) }
        try await measure("wall-hot-pan", round: round) {
            for i in 0..<120 {
                let start = BrowseDiagnostics.shared.start()
                let camera = browser.location.camera
                browser.pan(to: CGPoint(x: camera.x + (i % 60 < 30 ? 18 : -18), y: camera.y + (i % 40 < 20 ? 9 : -9)), tracks: tracks, viewport: viewport)
                configure(); BrowseDiagnostics.shared.end("input.panAndConfigure", start)
                try await pause(1 / 120)
            }
        }
        try await measure("wall-input", round: round) {
            for i in 0..<240 {
                let start = BrowseDiagnostics.shared.start()
                scene.validationWallPan(dx: i % 120 < 60 ? 9 : -9, dy: i % 80 < 40 ? 4.5 : -4.5)
                configure()
                BrowseDiagnostics.shared.end("input.wallEvent", start)
                try await pause(1 / 240)
            }
            scene.validationWallPan(dx: 0, dy: 0, ended: true)
            configure(); try await pause(0.1)
        }
        browser.setLayout(.carousel); configure(); try await pause(1.5)
        try await measure("carousel-scroll", round: round) {
            scene.validationScroll(delta: 0, precise: true, phase: .began)
            for i in 0..<120 {
                let start = BrowseDiagnostics.shared.start()
                scene.validationScroll(delta: i % 60 < 30 ? 8 : -8, precise: true, phase: .changed)
                BrowseDiagnostics.shared.end("input.carouselEvent", start)
                try await pause(1 / 120)
            }
            scene.validationSettleScroll(); try await pause(0.3)
        }
        try await measure("layout-interrupt", round: round) {
            for i in 0..<8 { browser.setLayout(i % 2 == 0 ? .wall : .carousel); configure(); try await pause(0.18) }
            try await pause(1.5)
        }
        try await measure("selection", round: round) {
            for i in 0..<12 { browser.location.anchor = tracks[100 + i * 3].id; configure(); try await pause(0.08) }
            try await pause(0.6)
        }
        try await measure("resize", round: round) {
            for i in 0..<40 {
                let factor = i < 20 ? Double(i) / 19 : Double(39 - i) / 19
                window.setContentSize(CGSize(width: 1440 - 640 * factor, height: 900 - 300 * factor)); scene.layoutSubtreeIfNeeded()
                browser.prepare(tracks: tracks, viewport: scene.bounds.size); configure(); try await pause(1 / 120)
            }
            try await pause(0.2)
        }
    }
    let data = try JSONSerialization.data(withJSONObject: ["runs": results, "boundary": "Production CALayer canvas in real window; scripted state/input calls; no SwiftUI overlays, network or physical gestures; callback timing is not GPU presentation"], options: [.prettyPrinted, .sortedKeys])
    try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: output, options: .atomic)
}

@MainActor
func pendingArtworkNeverShowsBlackCards() async throws {
    let root = try temporaryDirectory()
    let context = CGContext(data: nil, width: 1200, height: 1200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(red: 0.15, green: 0.55, blue: 0.7, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 1200, height: 1200))
    let bytes = NSMutableData()
    let writer = CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil); try check(CGImageDestinationFinalize(writer))
    let tracks = try (0..<180).map { i in
        let cover = root.appendingPathComponent("cover-\(i).jpg")
        try (bytes as Data).write(to: cover)
        return LocalTrack(id: "hidden-\(i)", folderID: UUID(), url: root.appendingPathComponent("song-\(i).wav"), title: "Cover \(i)", artist: "Artist", album: "", duration: 0, coverURL: cover, playable: true)
    }
    let browser = MusicBrowser(), previous = browser.layout
    defer { browser.setLayout(previous) }
    browser.setLayout(.wall)
    // Search sources force carousel layout, whose pending placeholders are intentional.
    browser.switchSource("playlist/pending-covers", intent: .root)
    let store = BrowseArtworkStore()
    let scene = BrowseCanvas(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), artworkStore: store)
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    func configure() { scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in }) }
    configure()
    let pending = scene.validationSnapshot()
    try check(pending.layout == .wall)
    try check(!pending.identities.isEmpty && pending.images.isEmpty && pending.hidden.values.allSatisfy { $0 })
    try check(scene.accessibilityChildren()?.isEmpty != false)
    try await waitUntil { store.validationPendingRequests == 0 && scene.validationSnapshot().hidden.values.allSatisfy { !$0 } }
    try await waitUntil { scene.validationSnapshot().entranceStarts.isEmpty }
    let originalCamera = browser.location.camera
    scene.validationWallPan(dx: -2000, dy: -900, ended: true); configure()
    let moved = scene.validationSnapshot()
    let additions = Set(moved.identities.keys).subtracting(pending.identities.keys)
    try check(!additions.isEmpty)
    try check(additions.allSatisfy { moved.images[$0] != nil || moved.hidden[$0] == true })
    try await waitUntil {
        let state = scene.validationSnapshot()
        return store.validationPendingRequests == 0 && state.frames.allSatisfy { id, rect in
            !rect.intersects(scene.bounds) || state.hidden[id] == false
        }
    }
    try await waitUntil { scene.validationSnapshot().entranceStarts.isEmpty }
    let currentCamera = browser.location.camera
    scene.validationWallPan(dx: originalCamera.x - currentCamera.x, dy: originalCamera.y - currentCamera.y, ended: true)
    configure()
    let returned = scene.validationSnapshot()
    try check(returned.loadedPixels.values.allSatisfy { $0 > 0 })
    try check(returned.frames.allSatisfy { id, rect in !rect.intersects(scene.bounds) || returned.hidden[id] == false })
    try check(returned.entranceStarts.isEmpty) // A real cached cover return never replays entrance.
    // Electron applies its real default artwork on a permanent decode failure.
    let broken = LocalTrack(id: "broken-cover", folderID: UUID(), url: root.appendingPathComponent("absent.wav"), title: "Failed cover", artist: "", album: "", duration: 0, coverURL: root.appendingPathComponent("absent.jpg"), playable: true)
    browser.switchSource("local/broken-cover", intent: .root)
    scene.configure(tracks: [broken], browser: browser, reduceMotion: true, play: { _ in })
    try await waitUntil { store.validationPendingRequests == 0 && scene.validationSnapshot().hidden[broken.id] == false && scene.validationSnapshot().images[broken.id] != nil }
}

@MainActor
func searchArtworkWaitsForDisplayableImage() async throws {
    let context = CGContext(data: nil, width: 1200, height: 1200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(gray: 0.7, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 1200, height: 1200))
    let bytes = NSMutableData(), writer = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil); try check(CGImageDestinationFinalize(writer))
    for reduced in [false, true] {
        FrontierArtworkProtocol.reset(data: bytes as Data)
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FrontierArtworkProtocol.self]; config.urlCache = nil
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let store = BrowseArtworkStore(session: session), browser = MusicBrowser()
        browser.switchSource("search/songs/controlled-\(reduced)", intent: .root)
        let track = LocalTrack(id: "search-cover", folderID: UUID(), url: URL(fileURLWithPath: "/song.wav"), title: "Search", artist: "Artist", album: "", duration: 0, coverURL: URL(string: "https://frontier.test/search-\(reduced)")!, playable: true)
        let scene = BrowseCanvas(frame: CGRect(x: 0, y: 0, width: 1024, height: 720), artworkStore: store)
        let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
        defer { scene.dispose(); window.close() }
        scene.configure(tracks: [track], browser: browser, reduceMotion: reduced, play: { _ in })
        try await waitUntil { !FrontierArtworkProtocol.paths.isEmpty }
        let pending = scene.validationSnapshot()
        try check(pending.layout == .carousel)
        try check(pending.images[track.id] == nil && pending.loadedPixels[track.id] == 0)
        try check(scene.validationCarouselPlaceholderIDs.contains(track.id))
        try FrontierArtworkProtocol.complete(track.coverURL!.path)
        try await waitUntil { scene.validationSnapshot().loadedPixels[track.id, default: 0] > 0 && scene.validationSnapshot().hidden[track.id] == false }
        try check(!scene.validationCarouselPlaceholderIDs.contains(track.id))
        try await waitUntil { !scene.validationSnapshot().transitioning }
        let image = scene.validationSnapshot().images[track.id]
        scene.configure(tracks: [track], browser: browser, reduceMotion: reduced, play: { _ in })
        try check(scene.validationSnapshot().images[track.id] == image)

        let missing = LocalTrack(id: "missing", folderID: track.folderID, url: track.url, title: track.title, artist: track.artist, album: "", duration: 0, coverURL: nil, playable: true)
        browser.switchSource("search/songs/missing-\(reduced)", intent: .root)
        scene.configure(tracks: [missing], browser: browser, reduceMotion: reduced, play: { _ in })
        try await waitUntil {
            let snapshot = scene.validationSnapshot()
            return snapshot.hidden[missing.id] == false && !snapshot.transitioning
        }
        let fallback = scene.validationSnapshot()
        let pixels = fallback.requestedPixels[missing.id]!
        try check(fallback.images[missing.id] == ObjectIdentifier(SonoAssets.bitmap("local-default", pixels: pixels)!))
        try check(fallback.loadedPixels[missing.id] == 0)

        FrontierArtworkProtocol.reset(data: Data("invalid image".utf8))
        let broken = LocalTrack(id: "broken", folderID: track.folderID, url: track.url, title: track.title, artist: track.artist, album: "", duration: 0, coverURL: URL(string: "https://frontier.test/broken-\(reduced)")!, playable: true)
        browser.switchSource("search/songs/broken-\(reduced)", intent: .root)
        scene.configure(tracks: [broken], browser: browser, reduceMotion: reduced, play: { _ in })
        try await waitUntil { !FrontierArtworkProtocol.paths.isEmpty }
        try check(scene.validationSnapshot().images[broken.id] == nil)
        try FrontierArtworkProtocol.complete(broken.coverURL!.path)
        try await waitUntil {
            let snapshot = scene.validationSnapshot()
            return snapshot.images[broken.id] != nil && snapshot.hidden[broken.id] == false
        }
        let failed = scene.validationSnapshot()
        try check(failed.images[broken.id] == ObjectIdentifier(SonoAssets.bitmap("local-default", pixels: failed.requestedPixels[broken.id]!)!))
        try check(failed.loadedPixels[broken.id] == 0)
    }
}

@MainActor
func carouselColdJumpKeepsVisibleCards() async throws {
    let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
    let bytes = NSMutableData()
    let destination = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    try check(CGImageDestinationFinalize(destination))
    FrontierArtworkProtocol.reset(data: bytes as Data)
    let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FrontierArtworkProtocol.self]
    let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
    let store = BrowseArtworkStore(session: session)
    let viewport = CGSize(width: 1440, height: 900), folder = UUID()
    let tracks = (0..<240).map { index in
        LocalTrack(id: "jump-\(index)", folderID: folder, url: URL(fileURLWithPath: "/\(index).wav"),
                   title: "Track \(index)", artist: "Test", album: "", duration: 10,
                   coverURL: URL(string: "https://frontier.test/jump-\(index)")!, playable: true)
    }
    let browser = MusicBrowser()
    browser.setLayout(.carousel)
    browser.switchSource("playlist/carousel-jump", intent: .root)
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport), artworkStore: store)
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    scene.configure(tracks: tracks, browser: browser, reduceMotion: true, play: { _ in })
    try await waitUntil { FrontierArtworkProtocol.paths.contains("/jump-0") }
    try FrontierArtworkProtocol.complete("/jump-0")
    try await waitUntil { scene.validationSnapshot().hidden["jump-0"] == false }
    scene.validationNavigateCarousel(to: 239)
    scene.validationCarouselTick()
    let snapshot = scene.validationSnapshot()
    try check(snapshot.captionText == "Track 239")
    let visible = snapshot.frames.filter { $0.value.intersects(scene.bounds) }.map(\.key)
    try check(visible.count >= 3)
    try check(snapshot.hidden["jump-239"] == false && scene.validationCarouselPlaceholderIDs.contains("jump-239"))
    try check(visible.allSatisfy { snapshot.hidden[$0] == false })
    try check(store.validationPendingRequests > 0)
    try await waitUntil { FrontierArtworkProtocol.paths.contains("/jump-239") }
    try FrontierArtworkProtocol.complete("/jump-239")
    try await waitUntil { scene.validationCarouselTick(); return scene.validationSnapshot().loadedPixels["jump-239", default: 0] > 0 }
    try check(scene.validationSnapshot().hidden["jump-239"] == false)

    // A new physical scroll cancels a pending cold locate, including its popup.
    var popup = false
    browser.afterFocus = ("jump-200", { popup = true })
    scene.validationNavigateCarousel(to: 200)
    try check(browser.afterFocus != nil)
    scene.validationScroll(delta: -1, precise: false)
    scene.validationCarouselTick()
    try check(browser.afterFocus == nil && !popup)
    try check(scene.validationSnapshot().hidden["jump-239"] == false)
    scene.validationScroll(delta: 1, precise: true, phase: .began)
    scene.validationScroll(delta: 0, precise: true, phase: .ended)
    scene.validationSettleScroll(); scene.validationCarouselTick()
    try check(scene.validationSnapshot().hidden["jump-239"] == false)
}

/// Responses are released explicitly so network timing cannot hide demand-order bugs.
private final class FrontierArtworkProtocol: URLProtocol, @unchecked Sendable {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var loads: [FrontierArtworkProtocol] = []
        var data = Data()
    }
    private static let state = State()
    private let lock = NSRecursiveLock()
    private var closed = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.state.lock.withLock { Self.state.loads.append(self) } }
    override func stopLoading() { lock.withLock { closed = true } }
    static var paths: [String] { state.lock.withLock { state.loads.map { $0.request.url!.path } } }
    static func reset(data: Data) { state.lock.withLock { state.loads = []; state.data = data } }
    static func complete(_ path: String) throws {
        let load = state.lock.withLock { state.loads.last { $0.request.url!.path == path } }
        try check(load != nil)
        load?.lock.withLock {
            guard let load, !load.closed else { return }
            load.closed = true
            load.client?.urlProtocol(load, didReceive: HTTPURLResponse(url: load.request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            load.client?.urlProtocol(load, didLoad: state.lock.withLock { state.data })
            load.client?.urlProtocolDidFinishLoading(load)
        }
    }
}

@MainActor
func artworkWallFrontierScheduling() async throws {
    let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(gray: 0.5, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
    let bytes = NSMutableData()
    let destination = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil); try check(CGImageDestinationFinalize(destination))
    FrontierArtworkProtocol.reset(data: bytes as Data)
    let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FrontierArtworkProtocol.self]
    let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
    let store = BrowseArtworkStore(session: session)
    var tokens: [String: UUID] = [:], completed = 0
    defer { for token in tokens.values { store.cancel(token) } }
    // Older distant demand must not occupy slots while a complete viewport batch
    // is still being published. Same URL consumers retain independent demand.
    store.updateRequests {
        for index in 0..<8 {
            let name = "/far-\(index)"
            tokens[name] = store.request(URL(string: "https://frontier.test\(name)")!, pixels: 144, center: false, distance: 500) { _ in completed += 1 }
        }
        for index in 0..<6 {
            let name = "/near-\(index)"
            tokens[name] = store.request(URL(string: "https://frontier.test\(name)")!, pixels: 144, center: false, distance: 8) { _ in
                completed += 1
                // The viewport/frontier changed while these requests were running.
                // Reorder the waiting tail before the released slot is reused.
                store.setPriority(tokens["/far-7"], center: false, distance: 0)
            }
        }
    }
    try await waitUntil { FrontierArtworkProtocol.paths.count == 6 }
    let initialPaths = FrontierArtworkProtocol.paths
    guard Set(initialPaths) == Set((0..<6).map { "/near-\($0)" }) else {
        throw CheckFailure.failed("Initial wall cover admissions: \(initialPaths)")
    }
    // Network admission now precedes decoded-image delivery. A demand change
    // must affect transfers not yet admitted, without waiting for image decode.
    store.setPriority(tokens["/far-7"], center: false, distance: 0)
    try FrontierArtworkProtocol.complete("/near-0")
    try await waitUntil { FrontierArtworkProtocol.paths.count == 7 }
    try check(FrontierArtworkProtocol.paths.last == "/far-7")
    try await waitUntil { completed == 1 }
    for token in tokens.values { store.cancel(token) }
    tokens = [:]
    try await waitUntil { store.validationOperationCount == 0 }

    // Exercise the production canvas, including a cached seed away from the
    // initial anchor, buffered camera-only pan, and a newly arrived cover.
    FrontierArtworkProtocol.reset(data: bytes as Data)
    let viewport = CGSize(width: 1440, height: 900), folder = UUID()
    let tracks = (0..<180).map { index in
        LocalTrack(id: "frontier-\(index)", folderID: folder, url: URL(fileURLWithPath: "/\(index).wav"),
                   title: "Track \(index)", artist: "Test", album: "", duration: 10,
                   coverURL: URL(string: "https://frontier.test/wall-\(index)")!, playable: true)
    }
    let browser = MusicBrowser(), original = browser.layout
    defer { browser.setLayout(original) }
    browser.setLayout(.wall); browser.prepare(tracks: tracks, viewport: viewport)
    let field = browser.geometry(tracks: tracks, viewport: viewport), camera = browser.location.camera
    let view = CGRect(origin: .zero, size: viewport)
    let visible = field.visibleIndices(camera: camera, margin: 0).filter { field.rect($0).offsetBy(dx: camera.x, dy: camera.y).intersects(view) }
    let seed = visible.max { field.rect($0).midX < field.rect($1).midX }!
    var seeded = false
    _ = store.request(tracks[seed].coverURL!, pixels: 1440, center: false) { _ in seeded = true }
    try await waitUntil { FrontierArtworkProtocol.paths.count == 1 }
    try FrontierArtworkProtocol.complete("/wall-\(seed)")
    try await waitUntil { seeded }
    let scene = BrowseCanvas(frame: view, artworkStore: store)
    defer { scene.dispose() }
    scene.configure(tracks: tracks, browser: browser, reduceMotion: true, play: { _ in })
    try await waitUntil { FrontierArtworkProtocol.paths.count == 7 }
    func assertNearestDispatch(_ dispatched: Set<String>, state: BrowseCanvas.ValidationSnapshot, ready: [CGRect]) throws {
        let anchor = browser.location.anchor
        let pending = state.frames.filter { id, rect in
            state.loadedPixels[id] == 0 && rect.intersects(view) && id != anchor
        }
        let chosen = pending.filter { dispatched.contains($0.key) }, waiting = pending.filter { !dispatched.contains($0.key) }
        try check(!chosen.isEmpty && !waiting.isEmpty)
        let furthestChosen = chosen.values.map { WallArtworkLoading.distance($0, loaded: ready, fallback: .zero) }.max()!
        let nearestWaiting = waiting.values.map { WallArtworkLoading.distance($0, loaded: ready, fallback: .zero) }.min()!
        try check(furthestChosen <= nearestWaiting)
    }
    func dispatchedIDs() -> Set<String> { Set(FrontierArtworkProtocol.paths.dropFirst().map { $0.replacingOccurrences(of: "/wall-", with: "frontier-") }) }
    var state = scene.validationSnapshot()
    try check(state.loadedPixels[tracks[seed].id]! > 0)
    try assertNearestDispatch(dispatchedIDs(), state: state, ready: [state.frames[tracks[seed].id]!])
    let identities = state.identities
    scene.validationWallPan(dx: -35, dy: 0, ended: true)
    state = scene.validationSnapshot()
    try check(state.identities == identities) // Must exercise the camera-only path.
    let active = dispatchedIDs(), arrival = active.first { $0 != browser.location.anchor && state.frames[$0]!.intersects(view) }!
    try FrontierArtworkProtocol.complete(arrival.replacingOccurrences(of: "frontier-", with: "/wall-"))
    try await waitUntil { FrontierArtworkProtocol.paths.count == 8 }
    try await waitUntil { scene.validationSnapshot().loadedPixels[arrival]! > 0 }
    state = scene.validationSnapshot()
    let next = FrontierArtworkProtocol.paths.last!.replacingOccurrences(of: "/wall-", with: "frontier-")
    // This request was admitted at transfer completion, before the new decoded
    // cover entered the displayed frontier. Evaluate the demand at admission.
    let ready = [tracks[seed].id].compactMap { state.frames[$0] }.filter { $0.intersects(view) }
    let nextDistance = WallArtworkLoading.distance(state.frames[next]!, loaded: ready, fallback: .zero)
    let remaining = state.frames.filter { id, rect in !active.contains(id) && id != tracks[seed].id && id != next && rect.intersects(view) }
    try check(!remaining.isEmpty && remaining.values.allSatisfy { WallArtworkLoading.distance($0, loaded: ready, fallback: .zero) >= nextDistance })
    scene.validationWallPan(dx: -180, dy: 0, ended: true)
    try await waitUntil { !scene.validationDirectionalDemand.isEmpty }
    let forward = scene.validationDirectionalDemand
    try check(!forward.isEmpty && forward.count <= 24 && forward.values.allSatisfy { ArtworkPixelSize.steps.contains($0) })
    scene.validationWallPan(dx: 360, dy: 0, ended: true)
    try await waitUntil { Set(scene.validationDirectionalDemand.keys) != Set(forward.keys) }
    let backward = scene.validationDirectionalDemand
    try check(!backward.isEmpty && backward.count <= 24 && Set(forward.keys) != Set(backward.keys))
    scene.dispose()
    try check(scene.validationDirectionalDemand.isEmpty)
}

@MainActor
func indexedWallCoverage() throws {
    for search in [false, true] {
        for count in [5, 12, 180, 1376] {
            for expanded in [nil, 0, count / 2] as [Int?] {
                let field = WallGeometry(count: count, viewport: CGSize(width: 1440, height: 900), expanded: expanded, search: search)
                for index in [0, count / 2, count - 1] {
                    let camera = field.centered(on: index)
                    let view = CGRect(x: -camera.x, y: -camera.y, width: 1440, height: 900).insetBy(dx: -80, dy: -80)
                    let expected = Set((0..<count).filter { field.rect($0).intersects(view) })
                    let actual = field.visibleIndices(camera: camera, margin: 80)
                    try check(Set(actual) == expected && Set(actual).count == actual.count)
                }
            }
        }
    }
}

@MainActor
func artworkWaveAndAdmission() async throws {
    let context = CGContext(data: nil, width: 1200, height: 1200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(gray: 0.7, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 1200, height: 1200))
    let bytes = NSMutableData(), writer = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil); try check(CGImageDestinationFinalize(writer))
    FrontierArtworkProtocol.reset(data: bytes as Data)
    let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FrontierArtworkProtocol.self]; config.urlCache = nil
    let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
    let store = BrowseArtworkStore(session: session)
    var tokens: [UUID] = []
    for i in 0..<8 {
        if let token = store.request(URL(string: "https://frontier.test/background-\(i)")!, pixels: 128, center: false, visible: false, completion: { _ in }) { tokens.append(token) }
    }
    try await waitUntil { FrontierArtworkProtocol.paths.count == 1 }
    try await Task.sleep(for: .milliseconds(40))
    try check(FrontierArtworkProtocol.paths.count == 1)
    store.updateRequests {
        for i in 0..<5 {
            if let token = store.request(URL(string: "https://frontier.test/visible-\(i)")!, pixels: 128, center: false, visible: true, completion: { _ in }) { tokens.append(token) }
        }
    }
    try await waitUntil { FrontierArtworkProtocol.paths.count == 6 }
    try check(FrontierArtworkProtocol.paths.filter { $0.contains("background") }.count == 1)
    for token in tokens { store.cancel(token) }
    try await waitUntil { store.validationOperationCount == 0 }

    FrontierArtworkProtocol.reset(data: bytes as Data)
    let viewport = CGSize(width: 1024, height: 720), folder = UUID()
    let tracks = (0..<180).map { i in
        LocalTrack(id: "wave-\(i)", folderID: folder, url: URL(fileURLWithPath: "/\(i).wav"), title: "Track \(i)", artist: "Test", album: "", duration: 10, coverURL: URL(string: "https://frontier.test/wave-\(i)")!, playable: true)
    }
    let browser = MusicBrowser(), saved = browser.layout
    browser.setLayout(.wall); defer { browser.setLayout(saved) }
    browser.switchSource("playlist/cold-wave", intent: .root)
    browser.startupRecoverySource = browser.sourceKey
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: viewport), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport), artworkStore: store)
    window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in })
    try await waitUntil { FrontierArtworkProtocol.paths.count >= 6 }
    let anchor = browser.location.anchor!, snapshot = scene.validationSnapshot()
    let path = "/" + anchor
    let outside = FrontierArtworkProtocol.paths.first { $0 != path }!
    try FrontierArtworkProtocol.complete(outside)
    try await Task.sleep(for: .milliseconds(40))
    try check(scene.validationSnapshot().entranceStarts.isEmpty)
    try check(scene.validationSnapshot().hidden[String(outside.dropFirst())] == true)
    let readyAt = CACurrentMediaTime()
    try FrontierArtworkProtocol.complete(path)
    try await Task.sleep(for: .milliseconds(70))
    try check(scene.validationSnapshot().entranceStarts.isEmpty)
    try await waitUntil { !scene.validationSnapshot().entranceStarts.isEmpty }
    let wave = scene.validationSnapshot()
    let started = wave.entranceStarts[anchor]!
    try check(started - readyAt >= 1.4 && started - readyAt < 1.8)
    let farStart = wave.entranceStarts[String(outside.dropFirst())]!
    let centerRect = snapshot.frames[anchor]!
    try check(farStart >= started)
    try check(centerRect.intersects(scene.bounds))
    // A cached/successful late cover must not reset the shared wave clock.
    let late = FrontierArtworkProtocol.paths.first { $0 != path && $0 != outside }!
    try FrontierArtworkProtocol.complete(late)
    try await waitUntil { scene.validationSnapshot().loadedPixels[String(late.dropFirst()), default: 0] > 0 }
    try check(scene.validationSnapshot().entranceStarts[anchor] == started)

    // Native frames do not publish pan into SwiftUI until capture/end.
    scene.validationInterruptLayout()
    let previous = browser.location.camera
    scene.validationWallPan(dx: -20, dy: 0)
    try await Task.sleep(for: .milliseconds(45))
    try check(browser.location.camera == previous)
    let captured = browser.captureView!()
    try check(captured.camera != previous && browser.location.camera == captured.camera)

    // Persisted search timeout flags cannot permanently suppress a real URL.
    var searchTrack = tracks[0]; searchTrack.searchCoverFallback = true
    try check(SearchArtwork.prepare([searchTrack])[0].searchCoverFallback == false)
}


@MainActor
func artworkUpgradeReusesCompactBitmap() async throws {
    let root = try temporaryDirectory(), url = root.appendingPathComponent("preview-reuse.png")
    let context = CGContext(data: nil, width: 1200, height: 1200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(gray: 0.7, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 1200, height: 1200))
    let writer = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil); try check(CGImageDestinationFinalize(writer))
    let store = BrowseArtworkStore()
    var first: ArtworkBitmap?, upgraded: ArtworkBitmap?
    _ = store.request(url, pixels: 512, center: true) { first = $0 }
    try await waitUntil { first != nil }
    _ = store.request(url, pixels: 1200, center: true) { upgraded = $0 }
    try await waitUntil { upgraded != nil }
    try check(first!.image.width == 512 && upgraded!.image.width == 1200)
    try check(first!.preview?.image.width == 96)
    try check(upgraded!.preview === first!.preview)
}


func artworkLayerPreparationPreservesPixels() throws {
    let space = CGColorSpace(name: CGColorSpace.displayP3)!
    let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
    let source = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32, space: space, bitmapInfo: format)!
    source.setFillColor(CGColor(colorSpace: space, components: [0.85, 0.12, 0.31, 1])!)
    source.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    source.setFillColor(CGColor(colorSpace: space, components: [0.05, 0.74, 0.2, 0.5])!)
    source.fill(CGRect(x: 2, y: 2, width: 4, height: 4))
    let original = source.makeImage()!, prepared = ArtworkBitmap.preparedForLayer(original)
    try check(prepared.width == original.width && prepared.height == original.height)
    try check(CFEqual(prepared.colorSpace, original.colorSpace))
    func pixels(_ image: CGImage, in target: CGColorSpace? = nil) -> [UInt8] {
        let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32, space: target ?? space, bitmapInfo: format)!
        context.setBlendMode(.copy); context.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        return Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: 256))
    }
    try check(zip(pixels(original), pixels(prepared)).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
    try check(ArtworkBitmap.preparedForLayer(prepared) === prepared)
    let target = ArtworkPresentation(.sRGB)!, wide = ArtworkPresentation(.displayP3)!
    let converted = ArtworkBitmap.preparedForLayer(original, presentation: target)
    try check(CFEqual(converted.colorSpace, target.colorSpace))
    try check(zip(pixels(original, in: target.colorSpace), pixels(converted, in: target.colorSpace)).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
    let url = URL(string: "https://p3.music.126.net/profile-test")!
    try check(target.key == ArtworkPresentation(.sRGB)!.key && target.key != wide.key)
    try check(ArtworkPresentation.identity(url, target) != ArtworkPresentation.identity(url, wide))

    let gray = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 8, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!.makeImage()!
    try check(ArtworkBitmap.preparedForLayer(gray) === gray)
    try check(ArtworkBitmap.compactPreview(gray) == nil)
}

@MainActor
func artworkCompactPreviewPreservesOrientation() async throws {
    let root = try temporaryDirectory(), url = root.appendingPathComponent("oriented-preview.jpg")
    let space = CGColorSpace(name: CGColorSpace.displayP3)!
    let context = CGContext(data: nil, width: 600, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
    context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); context.fill(CGRect(x: 300, y: 0, width: 300, height: 300))
    let writer = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, [kCGImagePropertyOrientation: 6] as CFDictionary)
    try check(CGImageDestinationFinalize(writer))
    let store = BrowseArtworkStore(), presentation = ArtworkPresentation(.sRGB)!
    var bitmap: ArtworkBitmap?
    _ = store.request(url, pixels: 512, center: true, presentation: presentation) { bitmap = $0 }
    try await waitUntil { bitmap != nil }
    let preview = bitmap!.preview!.image
    try check(bitmap!.image.width == 256 && bitmap!.image.height == 512)
    try check(preview.width == 48 && preview.height == 96 && CFEqual(preview.colorSpace, presentation.colorSpace))
    // Compare with the old independently EXIF-oriented ImageIO rendition, in
    // the same color space, to catch double rotation, flips and color loss.
    let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
    let reference = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 96] as CFDictionary)!
    func pixels(_ image: CGImage) -> [UInt8] {
        let target = CGContext(data: nil, width: 48, height: 96, bitsPerComponent: 8, bytesPerRow: 192,
                               space: presentation.colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        target.draw(image, in: CGRect(x: 0, y: 0, width: 48, height: 96))
        return Array(UnsafeBufferPointer(start: target.data!.assumingMemoryBound(to: UInt8.self), count: 192 * 96))
    }
    let actual = pixels(preview), expected = pixels(reference)
    for y in [12, 84] {
        for component in 0..<4 { try check(abs(Int(actual[y * 192 + 24 * 4 + component]) - Int(expected[y * 192 + 24 * 4 + component])) <= 3) }
    }
    let tiny = CGContext(data: nil, width: 24, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    tiny.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 0.5)); tiny.fill(CGRect(x: 0, y: 0, width: 24, height: 12))
    let compact = ArtworkBitmap.compactPreview(tiny.makeImage()!)!
    try check(compact.width == 24 && compact.height == 12 && CFEqual(compact.colorSpace, space))
    let raw = compact.dataProvider!.data! as Data
    try check(abs(Int(raw[3]) - 128) <= 1)
}


@MainActor
func artworkBackingProfilesRemainIsolated() async throws {
    let root = try temporaryDirectory(), url = root.appendingPathComponent("profiles.png")
    let wide = ArtworkPresentation(.displayP3)!, standard = ArtworkPresentation(.sRGB)!
    let context = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 0, space: wide.colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(colorSpace: wide.colorSpace, components: [0.9, 0.1, 0.2, 1])!); context.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
    let writer = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil); try check(CGImageDestinationFinalize(writer))
    let store = BrowseArtworkStore()
    var a: ArtworkBitmap?, b: ArtworkBitmap?, revisit: ArtworkBitmap?
    _ = store.request(url, pixels: 128, center: true, presentation: standard) { a = $0 }
    _ = store.request(url, pixels: 128, center: true, presentation: wide) { b = $0 }
    try await waitUntil { a != nil && b != nil }
    try check(a !== b && CFEqual(a!.image.colorSpace, standard.colorSpace) && CFEqual(b!.image.colorSpace, wide.colorSpace))
    _ = store.request(url, pixels: 128, center: true, presentation: standard) { revisit = $0 }
    try check(revisit === a)
}

func coldEntrancePolicyBoundaries() throws {
    var gate = ColdEntranceGate()
    func evaluate(_ now: Double, _ ready: Int, _ available: Int, _ area: Double, _ inner: Bool, _ failed: Int = 0) -> ColdEntranceGate.Decision {
        gate.evaluate(now: now, total: 10, ready: ready, available: available, failed: failed, readyArea: area, totalArea: 100, innerReady: inner)
    }
    try check(evaluate(10, 0, 0, 0, false) == .waiting)
    try check(gate.deadline == 13)
    try check(evaluate(10.4, 1, 1, 10, false) == .waiting)
    try check(gate.deadline == 11.9)
    try check(evaluate(11, 9, 9, 94, true) == .waiting)
    try check(evaluate(11.1, 9, 9, 95, false) == .waiting)
    try check(evaluate(11.2, 9, 9, 95, true) == .release("coverage"))
    try check(evaluate(11.9, 2, 2, 20, false) == .release("deadline"))
    gate = ColdEntranceGate()
    try check(evaluate(20, 0, 0, 0, false) == .waiting)
    try check(evaluate(23, 0, 0, 0, false) == .waiting)
    try check(evaluate(25, 1, 1, 10, false) == .release("deadline"))
    gate = ColdEntranceGate()
    try check(evaluate(0, 0, 0, 0, false, 10) == .emptyFailure)
    gate = ColdEntranceGate()
    try check(gate.evaluate(now: 0, total: 0, ready: 0, available: 0, failed: 0, readyArea: 0, totalArea: 0, innerReady: true) == .noResources)
    for (points, expected) in [(136,320),(208,448),(280,640),(352,768),(424,896)] {
        try check(ArtworkPixelSize.demand(width: CGFloat(points), height: CGFloat(points), scale: 2) == expected)
    }
    try check(ArtworkPixelSize.demand(width: 280, height: 280, scale: 2, source: CGSize(width: 1000, height: 500)) == 1200)
    try check(ArtworkPixelSize.demand(width: 424, height: 424, scale: 2, source: CGSize(width: 500, height: 1000), remote: true) == 1200)
}


/// Normal motion (not Reduce Motion) must publish synchronous cache results in
/// the same render that recreates a culled card. No later callback is required.
@MainActor
func carouselCachedReturnRemainsVisible() async throws {
    let context = CGContext(data: nil, width: 1200, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 1200, height: 1200))
    let bytes = NSMutableData()
    let destination = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    try check(CGImageDestinationFinalize(destination))
    FrontierArtworkProtocol.reset(data: bytes as Data)
    let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FrontierArtworkProtocol.self]; config.urlCache = nil
    let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
    let store = BrowseArtworkStore(session: session, bitmapBudget: 48 * 1024 * 1024), url = URL(string: "https://frontier.test/cached-return")!
    let folder = UUID(), viewport = CGSize(width: 1440, height: 900)
    let tracks = (0..<1376).map { index in
        LocalTrack(id: "return-\(index)", folderID: folder, url: URL(fileURLWithPath: "/\(index).wav"),
                   title: "Track \(index)", artist: "Test", album: "", duration: 10, coverURL: url, playable: true)
    }
    let browser = MusicBrowser(); browser.setLayout(.carousel)
    browser.switchSource("playlist/cached-return", intent: .root)
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport), artworkStore: store)
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    let presentation = (window.colorSpace ?? window.screen?.colorSpace).flatMap { ArtworkPresentation($0) }
    var warmed: ArtworkBitmap?
    _ = store.request(url, pixels: 1200, center: true, presentation: presentation) { warmed = $0 }
    try await waitUntil { FrontierArtworkProtocol.paths.contains("/cached-return") }
    try FrontierArtworkProtocol.complete("/cached-return")
    try await waitUntil { warmed != nil }
    scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in })
    try await waitUntil { scene.validationSnapshot().phase == "idle" }
    scene.validationInterruptLayout()
    var visited: Set<String> = []
    for index in [40, 80, 0, 40, 0] {
        scene.validationCarouselJump(to: index)
        let snapshot = scene.validationSnapshot()
        let visible = snapshot.frames.filter { $0.value.intersects(scene.bounds) }.map(\.key)
        try check(!visible.isEmpty)
        try check(visible.allSatisfy { snapshot.images[$0] != nil && snapshot.hidden[$0] == false })
        try check(visible.allSatisfy { snapshot.loadedPixels[$0, default: 0] > 0 })
        try check(visible.filter { visited.contains($0) }.allSatisfy { snapshot.positionAnimationStarts[$0] == nil && snapshot.entranceStarts[$0] == nil })
        visited.formUnion(visible)
    }
    try check(FrontierArtworkProtocol.paths.count == 1)
    // Evict the full rendition, retaining the separate compact revisit cache.
    for index in 0..<12 {
        let path = "/evict-\(index)"
        var complete = false
        _ = store.request(URL(string: "https://frontier.test" + path)!, pixels: 1200, center: true) { _ in complete = true }
        try await waitUntil { FrontierArtworkProtocol.paths.contains(path) }
        try FrontierArtworkProtocol.complete(path)
        try await waitUntil { complete }
    }
    scene.validationCarouselJump(to: 100)
    let preview = scene.validationSnapshot()
    let visible = preview.frames.filter { $0.value.intersects(scene.bounds) }.map(\.key)
    try check(visible.allSatisfy { preview.loadedPixels[$0] == 96 && preview.hidden[$0] == false })
    try await waitUntil { FrontierArtworkProtocol.paths.filter { $0 == "/cached-return" }.count == 2 }
    try FrontierArtworkProtocol.complete("/cached-return")
    let rect = preview.frames["return-100"]!
    let expected = ArtworkPixelSize.demand(width: rect.width, height: rect.height, scale: window.backingScaleFactor, remote: true)
    try await waitUntil { scene.validationSnapshot().loadedPixels["return-100", default: 0] >= expected }
    let upgraded = scene.validationSnapshot()
    try check(visible.allSatisfy { upgraded.hidden[$0] == false && upgraded.positionAnimationStarts[$0] == preview.positionAnimationStarts[$0] })
}


@MainActor
func carouselDemandFollowsPresentedCenter() async throws {
    let root = try temporaryDirectory(), art = root.appendingPathComponent("priority.png")
    let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let data = NSMutableData(), writer = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil); try check(CGImageDestinationFinalize(writer)); try (data as Data).write(to: art)
    let session = URLSession(configuration: .ephemeral); defer { session.invalidateAndCancel() }
    let store = BrowseArtworkStore(session: session), folder = UUID(), size = CGSize(width: 1440, height: 900)
    let tracks = (0..<1376).map { index in
        LocalTrack(id: "priority-\(index)", folderID: folder, url: URL(fileURLWithPath: "/\(index).wav"),
                   title: "Track \(index)", artist: "Test", album: "", duration: 10,
                   coverURL: art, playable: true)
    }
    let browser = MusicBrowser(); browser.setLayout(.carousel)
    browser.switchSource("playlist/carousel-priority", intent: .root)
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: size), artworkStore: store)
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in })
    scene.validationInterruptLayout()
    scene.validationCarouselJump(to: 40)
    try await waitUntil { scene.validationSnapshot().loadedPixels[tracks[42].id, default: 0] > 0 }
    scene.validationScroll(delta: 0, precise: true, phase: .began)
    scene.validationScroll(delta: -240, precise: true, phase: .changed)
    scene.validationCarouselTick()
    try check(browser.location.anchor == tracks[40].id)
    let snapshot = scene.validationSnapshot()
    let center = Int(snapshot.motion!.position.rounded())
    try check(center > 40)
    try check(scene.validationSnapshot().loadedPixels[tracks[center].id, default: 0] > 0)
    try check(scene.validationCarouselPrefetch.count <= 32)
    let visible = snapshot.frames.filter { $0.value.intersects(scene.bounds) }.map { Int($0.key.split(separator: "-").last!)! }
    try check((6...24).contains(scene.validationCarouselPrefetch.filter { $0 > visible.max()! }.count))
    try check(scene.validationCarouselPrefetch.filter { $0 < visible.min()! }.count == 8)
    let beforeReverse = snapshot.motion!.position
    scene.validationScroll(delta: 480, precise: true, phase: .changed)
    scene.validationCarouselTick()
    let reversed = scene.validationSnapshot()
    try check(reversed.motion!.position < beforeReverse)
    let reverseVisible = reversed.frames.filter { $0.value.intersects(scene.bounds) }.map { Int($0.key.split(separator: "-").last!)! }
    try check((6...24).contains(scene.validationCarouselPrefetch.filter { $0 < reverseVisible.min()! }.count))
    try check(scene.validationCarouselPrefetch.filter { $0 > reverseVisible.max()! }.count == 8)
    try check(store.validationNetworkCount <= 7)
    scene.dispose()
    try await waitUntil { store.validationOperationCount == 0 }
    try check(store.validationPendingRequests == 0)
}


@MainActor
func carouselLongArtistKeepsFullLineHeight() throws {
    let browser = MusicBrowser(); browser.setLayout(.carousel)
    let artist = "谭咏麟 / 陈慧娴 / 周慧敏 / 回春丹 / 方力申 / 薛凯琪 / 黄子弘凡 / 李宇春 / 容祖儿 / 周笔畅 / 陈小春 / 李昊 / 卫兰 / 古巨基 / 全场观众"
    let track = LocalTrack(id: "long-artist", folderID: UUID(), url: URL(fileURLWithPath: "/long-artist.wav"), title: "好歌献给你 (live)",
                           artist: artist, album: "", duration: 10, coverURL: nil, playable: true)
    let scene = BrowseCanvas(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    for width in [1440.0, 800.0] {
        window.setContentSize(CGSize(width: width, height: 900))
        scene.frame.size = CGSize(width: width, height: 900)
        scene.configure(tracks: [track], browser: browser, reduceMotion: true, play: { _ in })
        try check(scene.validationSnapshot().artistText == artist)
        // Inspect actual rasterized text rather than just asserting the frame.
        try check(scene.validationCaptionArtistInkRows() >= 18)
    }
}

// Real ImageIO decodes through the production store; compare bounded retention,
// not synthetic dictionary hits or GPU/presentation performance.
@MainActor
func artworkCacheBudgetComparison(output: URL) async throws {
    let root = try temporaryDirectory()
    let source = root.appendingPathComponent("cache-budget-source.jpg")
    let context = CGContext(data: nil, width: 1200, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(red: 0.22, green: 0.5, blue: 0.7, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 1200, height: 1200))
    let writer = CGImageDestinationCreateWithURL(source as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil); try check(CGImageDestinationFinalize(writer))
    let covers = try (0..<40).map { index in
        let url = root.appendingPathComponent("budget-cover-\(index).jpg")
        try FileManager.default.linkItem(at: source, to: url)
        return url
    }
    func cpuTime() -> Double {
        var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }
    var rows: [[String: Any]] = []
    for (round, budgets) in [[48, 96, 128], [128, 48, 96], [96, 128, 48]].enumerated() {
        for budget in budgets {
            for count in [24, 40] {
                let store = BrowseArtworkStore(bitmapBudget: budget * 1024 * 1024)
                func load(_ url: URL) async throws -> Bool {
                    var ready = false
                    let token = store.request(url, pixels: 896, center: true) { ready = $0 != nil }
                    let synchronous = ready && token == nil
                    try await waitUntil { ready }
                    return synchronous
                }
                for url in covers.prefix(count) { _ = try await load(url) }
                let retained = store.validationCacheBytes
                BrowseDiagnostics.shared.begin()
                let beforeCPU = cpuTime(), start = CACurrentMediaTime()
                var immediate = 0
                for url in covers.prefix(count) { if try await load(url) { immediate += 1 } }
                let wallMs = (CACurrentMediaTime() - start) * 1000, cpu = cpuTime() - beforeCPU
                let report = BrowseDiagnostics.shared.report()
                rows.append(["round": round + 1, "budgetMiB": budget, "covers": count, "pixels": 896,
                             "immediateFullQuality": immediate, "revisitWallMs": wallMs, "revisitCPUSeconds": cpu,
                             "retainedBeforeRevisitMiB": Double(retained) / 1048576,
                             "retainedAfterRevisitMiB": Double(store.validationCacheBytes) / 1048576,
                             "metrics": report["metrics"]!, "counts": report["counts"]!])
                print("CACHE_BUDGET round=\(round + 1) budget=\(budget) covers=\(count) immediate=\(immediate)")
            }
        }
    }
    try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try JSONSerialization.data(withJSONObject: ["runs": rows,
        "boundary": "Auxiliary production-store/ImageIO experiment; unique local identities with identical image pixels; sequential 896px requests then full revisit. Three rotated budget orders. Not main-app, CDN, GPU, FPS or physical gesture proof."], options: [.prettyPrinted, .sortedKeys])
    try data.write(to: output, options: .atomic)
}

@MainActor
func artworkMemoryPressureKeepsVisibleOwnership() async throws {
    let root = try temporaryDirectory(), source = root.appendingPathComponent("pressure.jpg")
    let context = CGContext(data: nil, width: 1200, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let writer = CGImageDestinationCreateWithURL(source as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil); try check(CGImageDestinationFinalize(writer))
    let store = BrowseArtworkStore()
    var visible: ArtworkBitmap?
    for index in 0..<28 {
        let cover = root.appendingPathComponent("pressure-\(index).jpg")
        try FileManager.default.linkItem(at: source, to: cover)
        var ready = false
        _ = store.request(cover, pixels: 896, center: true) { bitmap in
            if index == 0 { visible = bitmap }
            ready = bitmap != nil
        }
        try await waitUntil { ready }
    }
    try check(store.validationCacheBytes > 48 * 1024 * 1024)
    try check(store.validationCacheBytes <= BrowseArtworkStore.defaultBitmapBudget)
    store.validationMemoryPressure(.warning)
    try check(store.validationCacheBytes <= 24 * 1024 * 1024 && store.validationPreviewBytes <= 16 * 1024 * 1024)
    store.validationMemoryPressure(.critical)
    try check(store.validationCacheBytes == 0 && store.validationPreviewBytes == 0)
    try check(visible?.image.width == 896) // A visible layer's strong reference remains usable.
    var afterPressure: ArtworkBitmap?
    _ = store.request(source, pixels: 896, center: true) { afterPressure = $0 }
    try await waitUntil { afterPressure != nil }
    try check(store.validationCacheBytes == 0) // New decodes cannot refill a critically pressured cache.
    store.validationMemoryPressure(.normal)
    try check(store.validationCacheLimit == BrowseArtworkStore.defaultBitmapBudget)
    var restored = false
    _ = store.request(source, pixels: 896, center: true) { restored = $0 != nil }
    try await waitUntil { restored }
    try check(store.validationCacheBytes > 0)
}

@MainActor
func carouselProgressiveLoadingLifecycle() async throws {
    var planner = CarouselArtworkPlanner()
    _ = planner.demand(position: 40, target: nil, settled: false, visible: Set(36...44), count: 1376, now: 1)
    let forward = planner.demand(position: 44, target: nil, settled: false, visible: Set(40...48), count: 1376, now: 1.1)
    try check(forward.prefetch.filter { $0 < 40 }.count == 8)
    try check((6...24).contains(forward.prefetch.filter { $0 > 48 }.count))
    let reverse = planner.demand(position: 40, target: nil, settled: false, visible: Set(36...44), count: 1376, now: 1.2)
    try check(reverse.prefetch.filter { $0 > 44 }.count == 8)
    let jump = planner.demand(position: 50, target: 1318, settled: false, visible: Set(46...54), count: 1376, now: 1.3)
    try check(jump.center == 1318 && jump.resources.allSatisfy { (1306...1330).contains($0) })
    let stopped = planner.demand(position: 1318, target: nil, settled: true, visible: Set(1314...1322), count: 1376, now: 1.5)
    try check(stopped.prefetch == Set(1306...1313).union(1323...1330))

    let blocked = planner.demand(position: 40, target: nil, settled: false, visible: Set(36...44), count: 1376, now: 2, intentVelocity: 100)
    try check(blocked.prefetch.filter { $0 > 44 }.count == 24)
    let repeated = planner.demand(position: 40, target: nil, settled: false, visible: Set(36...44), count: 1376, now: 2.01, intentVelocity: 100)
    try check(blocked == repeated)

    let context = CGContext(data: nil, width: 900, height: 900, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let encoded = NSMutableData(), writer = CGImageDestinationCreateWithData(encoded, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil); try check(CGImageDestinationFinalize(writer))
    ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.data = encoded as Data; ArtworkTestProtocol.state.requests = [] }
    let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ArtworkTestProtocol.self]; config.urlCache = nil
    let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
    let store = BrowseArtworkStore(session: session)
    let url = URL(string: "https://p3.music.126.net/progressive-lifecycle")!
    var previewWidths: [Int] = [], final: ArtworkBitmap?, retainedDone = false
    let prefetch = store.request(url, pixels: 192, center: false, visible: false, prefetch: true, progressive: true) { _ in retainedDone = true }
    try await waitUntil { ArtworkTestProtocol.state.lock.withLock { !ArtworkTestProtocol.state.requests.isEmpty } }
    let visible = store.request(url, pixels: 896, center: true, progressive: true, preview: { previewWidths.append($0.image.width) }) { final = $0 }
    store.cancel(prefetch)
    try await waitUntil { final != nil }
    try check(previewWidths == [192] && final?.image.width == 896 && !retainedDone)
    let requests = ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests }
    try check(requests.count == 2)
    try check(requests[0].url!.query == "param=192y192" && requests[1].url!.query == "param=896y896")
    store.cancel(visible)
    var cached: ArtworkBitmap?
    _ = store.request(url, pixels: 896, center: true, progressive: true) { cached = $0 }
    try check(cached?.image.width == 896)
    try check(ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests.count } == 2)
    store.validationMemoryPressure(.critical)
    try check(store.validationCacheBytes == 0 && store.validationPreviewBytes == 0 && final?.image.width == 896)
    try await waitUntil { store.validationOperationCount == 0 }
    try check(store.validationPendingRequests == 0)
}

@MainActor
func carouselFiniteFailureRecovery() async throws {
    ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests = [] }
    let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ArtworkTestProtocol.self]; config.urlCache = nil
    let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
    let store = BrowseArtworkStore(session: session), browser = MusicBrowser(), folder = UUID()
    browser.setLayout(.carousel); browser.switchSource("playlist/finite-recovery", intent: .root)
    let tracks = (0..<24).map { index in
        let name = index < 3 ? ["failed", "missing", "corrupt"][index] : "no-source"
        return LocalTrack(id: "recovery-\(index)", folderID: folder, url: URL(fileURLWithPath: "/\(index).wav"), title: name, artist: "Test", album: "", duration: 10,
                   coverURL: index < 3 ? URL(string: "https://failure.test/\(name)")! : nil, playable: true)
    }
    let scene = BrowseCanvas(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), artworkStore: store)
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    scene.configure(tracks: tracks, browser: browser, reduceMotion: true, play: { _ in })
    try await waitUntil { ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests.filter { $0.url!.path == "/failed" }.count == 2 } && store.validationPendingRequests == 0 }
    scene.validationCarouselJump(to: 23)
    scene.validationCarouselJump(to: 0)
    for _ in 0..<6 {
        scene.configure(tracks: tracks, browser: browser, reduceMotion: true, play: { _ in })
        try await Task.sleep(for: .milliseconds(30))
    }
    let requests = ArtworkTestProtocol.state.lock.withLock { ArtworkTestProtocol.state.requests }
    try check(requests.filter { $0.url!.path == "/failed" }.count == 2)
    try check(requests.filter { $0.url!.path == "/missing" }.count == 1)
    try check(requests.filter { $0.url!.path == "/corrupt" }.count == 1)
    let presentation = (window.colorSpace ?? window.screen?.colorSpace).flatMap { ArtworkPresentation($0) }
    try check(store.retryableFailure(tracks[0].coverURL!, presentation: presentation))
    try check(!store.retryableFailure(tracks[1].coverURL!, presentation: presentation))
}

@MainActor
func sourceSwitchDoesNotBindPreviousCover() async throws {
    let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(red: 0.25, green: 0.65, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
    let bytes = NSMutableData()
    let writer = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil)
    try check(CGImageDestinationFinalize(writer))
    FrontierArtworkProtocol.reset(data: bytes as Data)
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [FrontierArtworkProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let store = BrowseArtworkStore(session: session)
    let browser = MusicBrowser(), previous = browser.layout, folder = UUID()
    browser.setLayout(.carousel)
    defer { browser.setLayout(previous) }
    let scene = BrowseCanvas(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), artworkStore: store)
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }

    func show(_ source: String) {
        let track = LocalTrack(id: "shared-track", folderID: folder, url: URL(fileURLWithPath: "/cover.wav"),
                               title: "Shared", artist: "", album: "", duration: 1,
                               coverURL: URL(string: "https://frontier.test/" + source), playable: true)
        browser.switchSource("playlist/" + source, intent: .root)
        scene.configure(tracks: [track], browser: browser, reduceMotion: true, play: { _ in })
    }
    show("old-source")
    try await waitUntil { FrontierArtworkProtocol.paths.contains("/old-source") }
    show("new-source")
    try await waitUntil { FrontierArtworkProtocol.paths.contains("/new-source") }
    try FrontierArtworkProtocol.complete("/old-source")
    try check(scene.validationSnapshot().loadedPixels["shared-track", default: 0] == 0)
    try FrontierArtworkProtocol.complete("/new-source")
    try await waitUntil { scene.validationSnapshot().loadedPixels["shared-track", default: 0] > 0 }
    try check(scene.validationSnapshot().source == "playlist/new-source")
    print("PASS source switch rejects a previous cover for the same track ID")
}

@MainActor
func carouselOutOfOrderCoversFillInPlace() async throws {
    let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let bytes = NSMutableData(), writer = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil); try check(CGImageDestinationFinalize(writer))
    FrontierArtworkProtocol.reset(data: bytes as Data)
    let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FrontierArtworkProtocol.self]
    let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
    let store = BrowseArtworkStore(session: session), browser = MusicBrowser(), folder = UUID()
    browser.setLayout(.carousel); browser.switchSource("playlist/continuous", intent: .root)
    let tracks = (0..<8).map { i in LocalTrack(id: "continuous-\(i)", folderID: folder, url: URL(fileURLWithPath: "/\(i).wav"), title: "Track \(i)", artist: "Test", album: "", duration: 10, coverURL: i < 3 ? URL(string: "https://frontier.test/continuous-\(i)")! : nil, playable: true) }
    let scene = BrowseCanvas(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), artworkStore: store)
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    scene.configure(tracks: tracks, browser: browser, reduceMotion: true, play: { _ in })
    try await waitUntil { FrontierArtworkProtocol.paths.contains("/continuous-2") }
    try FrontierArtworkProtocol.complete("/continuous-0"); try FrontierArtworkProtocol.complete("/continuous-2")
    try await waitUntil { scene.validationSnapshot().loadedPixels["continuous-2", default: 0] > 0 }
    let pending = scene.validationSnapshot()
    try check(pending.images["continuous-1"] == nil && pending.hidden["continuous-1"] == false)
    try check(pending.hidden["continuous-2"] == false && scene.validationCarouselPlaceholderIDs.contains("continuous-1"))
    scene.validationNavigateCarousel(to: 1); scene.validationCarouselTick()
    try check(scene.validationSnapshot().motion?.position == 1)
    try FrontierArtworkProtocol.complete("/continuous-1")
    try await waitUntil { scene.validationSnapshot().hidden["continuous-2"] == false }
    let settled = scene.validationSnapshot()
    try check(settled.motion?.position == 1) // Arrival never moves the browse position.
    try check(scene.validationArtworkReasons["continuous-3"] == "暂无封面")
    scene.validationNavigateCarousel(to: 1)
    scene.validationCarouselTick()
}

@MainActor
func carouselLoadingNeverStopsGesture() async throws {
    let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let bytes = NSMutableData(), writer = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil); try check(CGImageDestinationFinalize(writer))
    FrontierArtworkProtocol.reset(data: bytes as Data)
    let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FrontierArtworkProtocol.self]; config.urlCache = nil
    let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
    let store = BrowseArtworkStore(session: session), browser = MusicBrowser(), folder = UUID()
    browser.setLayout(.carousel); browser.switchSource("playlist/boundary-reveal", intent: .root)
    let tracks = (0..<20).map { i in LocalTrack(id: "boundary-\(i)", folderID: folder,
        url: URL(fileURLWithPath: "/\(i).wav"), title: "Track \(i)", artist: "Test", album: "", duration: 10,
        coverURL: i < 2 ? nil : URL(string: "https://frontier.test/boundary-\(i)")!, playable: true) }
    let scene = BrowseCanvas(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), artworkStore: store)
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in })
    try await waitUntil { scene.validationSnapshot().phase == "idle" && scene.validationSnapshot().hidden["boundary-1"] == false }
    let step = BrowseMetrics(viewport: scene.bounds.size, count: tracks.count).side * 0.42
    scene.validationScroll(delta: 0, precise: true, phase: .began)
    scene.validationScroll(delta: -3 * step, precise: true, phase: .changed)
    scene.validationCarouselTick()
    let moving = scene.validationSnapshot()
    try check(abs(moving.motion!.position - 3) < 0.001 && moving.motion?.phase == .tracking)
    try check(moving.hidden["boundary-3"] == false && scene.validationCarouselPlaceholderIDs.contains("boundary-3"))
    try await waitUntil { FrontierArtworkProtocol.paths.contains("/boundary-3") }
    try FrontierArtworkProtocol.complete("/boundary-3")
    try await waitUntil { scene.validationSnapshot().loadedPixels["boundary-3", default: 0] > 0 }
    try check(scene.validationSnapshot().hidden["boundary-3"] == false)
    try check(scene.validationSnapshot().positionAnimationStarts["boundary-3"] == nil)
    // Missing card 2 must not hide loaded card 3 or terminate the finger stream.
    scene.validationScroll(delta: -step, precise: true, phase: .changed)
    scene.validationCarouselTick()
    try check(abs(scene.validationSnapshot().motion!.position - 4) < 0.001)
    scene.validationScroll(delta: 0, precise: true, phase: .ended)
    scene.validationScroll(delta: -step, precise: true, momentum: .began)
    scene.validationCarouselTick()
    try check(abs(scene.validationSnapshot().motion!.position - 5) < 0.001)
    scene.validationScroll(delta: 0, precise: true, momentum: .ended)

}

@MainActor
func carouselInteractiveCenterNeverKeepsFoldMask() async throws {
    let folder = UUID(), browser = MusicBrowser()
    browser.setLayout(.carousel); browser.switchSource("playlist/fold-ownership", intent: .root)
    let tracks = (0..<80).map { i in LocalTrack(id: "fold-\(i)", folderID: folder, url: URL(fileURLWithPath: "/\(i).wav"), title: "Track \(i)", artist: "Test", album: "", duration: 10, coverURL: nil, playable: true) }
    let scene = BrowseCanvas(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in })
    try await waitUntil { scene.validationSnapshot().phase == "idle" }
    scene.validationInterruptLayout()
    scene.validationHoldArtwork("fold-1"); scene.validationArtworkArrival("fold-1")
    try check(scene.validationFoldMaskCount == 0) // Late cover arrival no longer starts a fold wave.
    scene.validationScroll(delta: 0, precise: true, phase: .began)
    scene.validationScroll(delta: -420, precise: true, phase: .changed)
    scene.validationCarouselTick()
    let snap = scene.validationSnapshot(), center = Int(snap.motion!.position.rounded())
    try check(scene.validationCenterHasFoldMask == false)
    try check(snap.hidden["fold-\(center)"] == false)
    scene.validationScroll(delta: 420, precise: true, phase: .changed)
    scene.validationCarouselTick()
    try check(scene.validationCenterHasFoldMask == false)
}

@MainActor
func carouselScrubbingSkipsIntermediateArtwork() async throws {
    let context = CGContext(data: nil, width: 512, height: 512, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(gray: 0.5, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 512, height: 512))
    let bytes = NSMutableData(), writer = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil); try check(CGImageDestinationFinalize(writer))
    FrontierArtworkProtocol.reset(data: bytes as Data)
    let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FrontierArtworkProtocol.self]; config.urlCache = nil
    let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
    let store = BrowseArtworkStore(session: session), browser = MusicBrowser(), folder = UUID()
    let previous = browser.layout; defer { browser.setLayout(previous) }
    browser.setLayout(.carousel); browser.switchSource("playlist/scrub-network", intent: .root)
    let tracks = (0..<1000).map { index in
        LocalTrack(id: "scrub-\(index)", folderID: folder, url: URL(fileURLWithPath: "/\(index).wav"), title: "Track \(index)", artist: "Artist", album: "", duration: 10,
                   coverURL: URL(string: "https://frontier.test/scrub-\(index)"), playable: true)
    }
    let scene = BrowseCanvas(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), artworkStore: store)
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    scene.configure(tracks: tracks, browser: browser, reduceMotion: true, play: { _ in })
    guard let rail = scene.subviews.compactMap({ $0 as? CarouselRail }).first else { throw CheckFailure.failed("Missing scrub rail") }
    func event(_ type: NSEvent.EventType, fraction: CGFloat) -> NSEvent {
        let local = CGPoint(x: rail.knob.width / 2 + fraction * (rail.bounds.width - rail.knob.width), y: rail.knob.midY)
        return NSEvent.mouseEvent(with: type, location: rail.convert(local, to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    rail.scrollActivity()
    rail.mouseDown(with: event(.leftMouseDown, fraction: 0.4)); scene.validationCarouselTick()
    try check(store.validationPendingRequests == 0)
    rail.mouseDragged(with: event(.leftMouseDragged, fraction: 0.8)); scene.validationCarouselTick()
    try await Task.sleep(for: .milliseconds(100))
    try check(store.validationPendingRequests == 0 && !FrontierArtworkProtocol.paths.contains(where: { path in
        Int(path.split(separator: "-").last ?? "") ?? 0 > 100
    }))
    rail.mouseUp(with: event(.leftMouseUp, fraction: 0.8)); scene.validationCarouselTick(); scene.validationCarouselTick()
    try await waitUntil { FrontierArtworkProtocol.paths.contains("/scrub-799") }
    try check(!FrontierArtworkProtocol.paths.contains(where: { $0.hasPrefix("/scrub-39") || $0.hasPrefix("/scrub-40") }))
    try check(scene.validationCarouselOrdinal == 799 && scene.validationSnapshot().hidden["scrub-799"] == false)
    // Thumb dragging loads only visible thumbnails and fills them before release.
    rail.scrollActivity()
    let origin = rail.knob.midX
    let down = NSEvent.mouseEvent(with: .leftMouseDown, location: rail.convert(CGPoint(x: origin, y: rail.knob.midY), to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    rail.mouseDown(with: down)
    try check(scene.validationPreviewPhase == "moving")
    rail.mouseDragged(with: event(.leftMouseDragged, fraction: 0.5)); scene.validationCarouselTick()
    try check(scene.validationPreviewPhase == "moving" && store.validationPendingRequests > 0 && store.validationPendingRequests <= 7)
    try await waitUntil { FrontierArtworkProtocol.paths.contains("/scrub-499") }
    try FrontierArtworkProtocol.complete("/scrub-499")
    let targetURL = tracks[499].coverURL!
    let presentation = (window.colorSpace ?? window.screen?.colorSpace).flatMap { ArtworkPresentation($0) }
    try await waitUntil { store.availablePreview(targetURL, presentation: presentation) != nil }
    try check(store.availablePreview(targetURL, presentation: presentation)!.image.width <= 320)
    let preview = scene.layer!.sublayers!.compactMap { $0 as? CarouselPreview }.first!
    try check(preview.sublayers!.contains { $0.sublayers?.first?.contents != nil })
    let released = CACurrentMediaTime()
    rail.mouseUp(with: event(.leftMouseUp, fraction: 0.5))
    try await waitUntil { scene.validationPreviewPhase == "off" }
    try check(CACurrentMediaTime() - released < 2 && !scene.validationPreviewContentHidden)

}

@MainActor
func carouselPaginationUnfoldsOnlyNewCovers() async throws {
    let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let bytes = NSMutableData(), writer = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil); try check(CGImageDestinationFinalize(writer))
    FrontierArtworkProtocol.reset(data: bytes as Data)
    let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FrontierArtworkProtocol.self]
    let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
    let store = BrowseArtworkStore(session: session), browser = MusicBrowser(), folder = UUID()
    browser.switchSource("search/albums/pagination", intent: .root)
    let tracks = (0..<10).map { i in LocalTrack(id: "append-\(i)", folderID: folder, url: URL(fileURLWithPath: "/\(i).wav"), title: "Album \(i)", artist: "Test", album: "", duration: 10, coverURL: i == 6 ? URL(string: "https://frontier.test/append-6")! : nil, playable: true) }
    browser.location.anchor = tracks[5].id; browser.location.expanded = tracks[5].id
    let scene = BrowseCanvas(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), artworkStore: store)
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    scene.configure(tracks: Array(tracks.prefix(6)), browser: browser, reduceMotion: false, play: { _ in })
    try await waitUntil { !scene.validationSnapshot().transitioning }
    scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in })
    try check(scene.validationCarouselOrdinal == 5)
    try check(!scene.validationPaginationRevealIDs.contains("append-5"))
    try check(scene.validationPaginationRevealIDs.contains("append-7"))
    try check(scene.validationSnapshot().hidden["append-6"] == true)
    try await waitUntil { FrontierArtworkProtocol.paths.contains("/append-6") }
    try await waitUntil {
        try? FrontierArtworkProtocol.complete("/append-6")
        return scene.validationPaginationRevealIDs.contains("append-6")
    }
    try check(scene.validationPaginationReflectionIDs.contains("append-6"))
    try check(scene.validationCarouselOrdinal == 5)
    try await Task.sleep(for: .milliseconds(550))
    scene.validationRefreshScene()
    try check(scene.validationPaginationRevealIDs.isEmpty)
    scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in })
    try check(scene.validationPaginationRevealIDs.isEmpty)
    scene.validationCarouselJump(to: 9)
    let extra = (10..<12).map { i in LocalTrack(id: "append-\(i)", folderID: folder, url: URL(fileURLWithPath: "/\(i).wav"), title: "Album \(i)", artist: "Test", album: "", duration: 10, coverURL: nil, playable: true) }
    scene.configure(tracks: tracks + extra, browser: browser, reduceMotion: true, play: { _ in })
    try check(scene.validationPaginationRevealIDs.isEmpty && scene.validationCarouselOrdinal == 9)
}
