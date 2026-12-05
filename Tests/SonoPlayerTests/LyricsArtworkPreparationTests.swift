import AppKit
import ImageIO

@MainActor func lyricsArtworkPreparationTests() async throws {
    func image(mark:Bool = false, mixed:Bool = false) -> CGImage {
        let c = CGContext(data:nil,width:240,height:180,bitsPerComponent:8,bytesPerRow:960,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(red:0.9,green:0.1,blue:0.1,alpha:1)); c.fill(CGRect(x:0,y:0,width:240,height:180))
        c.setFillColor(CGColor(red:0.1,green:0.3,blue:0.8,alpha:1)); c.fill(CGRect(x:20,y:0,width:220,height:180))
        if mark { c.setFillColor(CGColor(gray:0,alpha:1)); c.fill(CGRect(x:5,y:60,width:1,height:1)) }
        if mixed { c.setFillColor(CGColor(red:0,green:1,blue:0,alpha:1)); c.fill(CGRect(x:0,y:70,width:20,height:30)) }
        return c.makeImage()!
    }
    try check(LyricsArtworkBorderDetector.contentRect(in:image()) == CGRect(x:20,y:0,width:220,height:180))
    try check(LyricsArtworkBorderDetector.contentRect(in:image(mark:true)) == CGRect(x:0,y:0,width:240,height:180))
    try check(LyricsArtworkBorderDetector.contentRect(in:image(mixed:true)) == CGRect(x:0,y:0,width:240,height:180))
    let narrowFrame = CGContext(data:nil,width:400,height:400,bitsPerComponent:8,bytesPerRow:1600,
                                space:CGColorSpace(name:CGColorSpace.sRGB)!,
                                bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    narrowFrame.setFillColor(CGColor(gray:1,alpha:1))
    narrowFrame.fill(CGRect(x:0,y:0,width:400,height:400))
    narrowFrame.setFillColor(CGColor(red:0.89,green:0.94,blue:0.95,alpha:1))
    narrowFrame.fill(CGRect(x:3,y:3,width:394,height:394))
    narrowFrame.setFillColor(CGColor(red:0.84,green:0.89,blue:0.90,alpha:1))
    narrowFrame.fill(CGRect(x:12,y:12,width:376,height:376))
    try check(LyricsArtworkBorderDetector.contentRect(in:narrowFrame.makeImage()!) ==
              CGRect(x:12,y:12,width:376,height:376))
    let thinWhiteFrame = CGContext(data: nil, width: 1200, height: 1200, bitsPerComponent: 8,
                                   bytesPerRow: 4800, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    thinWhiteFrame.setFillColor(CGColor(gray: 1, alpha: 1))
    thinWhiteFrame.fill(CGRect(x: 0, y: 0, width: 1200, height: 1200))
    let expectedCrop = CGRect(x: 2, y: 2, width: 1196, height: 1196)
    thinWhiteFrame.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1))
    thinWhiteFrame.fill(expectedCrop)
    let thinWhiteImage = thinWhiteFrame.makeImage()!
    try check(LyricsArtworkBorderDetector.validationNarrowWhiteLeftPadding(in: thinWhiteImage) == 2)
    try check(LyricsArtworkBorderDetector.contentRect(in: thinWhiteImage) == expectedCrop)
    let dir = try temporaryDirectory(), url = dir.appendingPathComponent("prepared-cover.png")
    let track = LocalTrack(id: "replacement-entry", folderID: UUID(), url: url, title: "Replacement",
                           artist: "", album: "", duration: 0, coverURL: nil, playable: true)
    let handoff = DisplayedLyricsCover.shared
    handoff.remember(ArtworkBitmap(image()), for: track, preferences: .current)
    try check(handoff.prepared(for: track) == nil)
    let playbackCopy = LocalTrack(id: track.id, folderID: track.folderID, url: track.url,
                                  title: track.title, artist: track.artist, album: track.album,
                                  duration: 0, coverURL: url, playable: true)
    await handoff.preparation(for: playbackCopy)?.value
    try check(handoff.preparation(for: track) == nil)
    let lyrics = LyricsArtworkModel()
    lyrics.loadTrack(playbackCopy)
    try check(lyrics.result != nil && lyrics.result === handoff.prepared(for: track)?.result)
    try check(lyrics.analysis != nil)
    lyrics.stop()
    let unavailable = dir.appendingPathComponent("unavailable-cover.png")
    let failedCandidate: LyricsArtworkPrepared? = await withCheckedContinuation { continuation in
        _ = LyricsArtworkPreparation.shared.request(unavailable) { continuation.resume(returning: $0) }
    }
    try check(failedCandidate == nil)
    let output = CGImageDestinationCreateWithURL(url as CFURL,"public.png" as CFString,1,nil)!
    CGImageDestinationAddImage(output,image(),nil); try check(CGImageDestinationFinalize(output))
    let store = BrowseArtworkStore()
    let raw: ArtworkBitmap? = await withCheckedContinuation { continuation in
        _ = store.requestOriginal(url, pixels:1440, foreground:true) { continuation.resume(returning:$0) }
    }
    try check(raw != nil && raw?.preview == nil)
    print("Original-only retained display bytes: \(store.validationCacheBytes)")
    try check(store.validationCacheBytes == 0)
    let display: ArtworkBitmap? = await withCheckedContinuation { continuation in
        _ = store.request(url, pixels:1440, center:true) { continuation.resume(returning:$0) }
    }
    try check(display != nil && store.validationCacheBytes > 0)
    // A second raw subscriber must share the in-flight decode; cancelling one
    // subscriber must leave the remaining subscriber alive.
    let surviving: ArtworkBitmap? = await withCheckedContinuation { continuation in
        let token = store.requestOriginal(url, pixels:1440, foreground:true) { _ in
            preconditionFailure("Cancelled original subscriber was delivered")
        }
        _ = store.requestOriginal(url, pixels:1440, foreground:true) { continuation.resume(returning:$0) }
        store.cancel(token)
    }
    try check(surviving != nil && surviving?.preview == nil)
    // Raw-first demands with two display profiles must share one source decode.
    let shared = BrowseArtworkStore()
    let p3 = ArtworkPresentation(.displayP3)!, srgb = ArtworkPresentation(.sRGB)!
    var sharedRaw: ArtworkBitmap?, p3Display: ArtworkBitmap?, srgbDisplay: ArtworkBitmap?
    BrowseDiagnostics.shared.begin()
    ArtworkLoadOperation.validationDecodeWorkers.isSuspended = true
    _ = shared.requestOriginal(url,pixels:1440,foreground:true) { sharedRaw = $0 }
    _ = shared.request(url,pixels:1440,center:true,progressive:true,presentation:p3) { p3Display = $0 }
    _ = shared.request(url,pixels:1440,center:true,progressive:true,presentation:srgb) { srgbDisplay = $0 }
    ArtworkLoadOperation.validationDecodeWorkers.isSuspended = false
    try await waitUntil { sharedRaw != nil && p3Display != nil && srgbDisplay != nil }
    try check(CFEqual(p3Display!.image.colorSpace,p3.colorSpace))
    try check(CFEqual(srgbDisplay!.image.colorSpace,srgb.colorSpace))
    try check(p3Display!.original == nil && srgbDisplay!.original == nil)
    var revisit: ArtworkBitmap?
    _ = shared.request(url,pixels:1440,center:true,presentation:p3) { revisit = $0 }
    try check(revisit === p3Display)
    let metrics = BrowseDiagnostics.shared.report()["metrics"] as? [String:[String:Any]]
    try check(metrics?["artwork.thumbnailDecode"]?["samples"] as? Int == 1)
    let displayFirst = BrowseArtworkStore()
    var firstDisplay: ArtworkBitmap?, laterRaw: ArtworkBitmap?
    _ = displayFirst.request(url,pixels:1440,center:true,presentation:p3) { firstDisplay = $0 }
    _ = displayFirst.requestOriginal(url,pixels:1440,foreground:true) { laterRaw = $0 }
    try await waitUntil { firstDisplay != nil && laterRaw != nil }
    try check(firstDisplay!.original == nil && CFEqual(firstDisplay!.image.colorSpace,p3.colorSpace))
    var firstRevisit: ArtworkBitmap?
    _ = displayFirst.request(url,pixels:1440,center:true,presentation:p3) { firstRevisit = $0 }
    try check(firstRevisit === firstDisplay)
    let demoted = BrowseArtworkStore()
    var retainedDisplay: ArtworkBitmap?
    ArtworkLoadOperation.validationDecodeWorkers.isSuspended = true
    _ = demoted.requestOriginal(url,pixels:1440,foreground:false) { _ in }
    let visibleDemand = demoted.request(url,pixels:1440,center:true,presentation:p3) { _ in
        preconditionFailure("Cancelled visible display demand was delivered")
    }
    _ = demoted.retain(visibleDemand) { retainedDisplay = $0 }
    demoted.cancel(visibleDemand)
    try check(!demoted.hasForegroundArtworkWork)
    ArtworkLoadOperation.validationDecodeWorkers.isSuspended = false
    try await waitUntil { retainedDisplay != nil }
    try check(CFEqual(retainedDisplay!.image.colorSpace,p3.colorSpace))
    let service = LyricsArtworkPreparation()
    func load() async -> LyricsArtworkPrepared? {
        await withCheckedContinuation { continuation in
            _ = service.request(url) { continuation.resume(returning:$0) }
        }
    }
    let first = await load(), second = await load()
    try check(first != nil && first?.result === second?.result)
    let before = ArtworkPresentation.identity(url,nil)
    // A replaced file must not reuse either the decoded cache or an old in-flight resource identity.
    try FileManager.default.setAttributes([.modificationDate:Date(timeIntervalSince1970:12345)],ofItemAtPath:url.path)
    let after = ArtworkPresentation.identity(url,nil)
    try check(before != after)
    let replaced = await load()
    try check(replaced != nil && first?.result !== replaced?.result)
    print("PASS artwork preparation: non-square pure-color edge, single-pixel design protection, mixed border preservation and prepared-image reuse")
}
