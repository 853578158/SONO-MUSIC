import Foundation
import AVFoundation
import Metal
import MetalKit
import MetalPerformanceShaders
import AppKit
import ImageIO
import QuartzCore
import simd

func lyricsParsingTests() throws {
    let menuLines = [(1.0, 3.0), (3.4, 5.0), (12.0, 15.0)].map {
        LyricLine(start: $0.0, end: $0.1, words: [])
    }
    let menuTiming = LyricTiming(lines: menuLines)
    for (time, expected) in [(0.0, nil), (3.0, 0), (3.39, 0), (3.4, 1), (5.0, nil), (12.0, 2), (15.0, nil)] as [(Double, Int?)] {
        try check(menuTiming.menuBarLineIndex(at: time, lines: menuLines) == expected)
    }

    let overlapping = [
        LyricLine(start: 1, end: 8, words: [], background: true),
        LyricLine(start: 3, end: 4, words: []),
        LyricLine(start: 2, end: 5, words: []),
        LyricLine(start: 0, end: 6, words: [], background: true)
    ]
    let overlapTiming = LyricTiming(lines: overlapping)
    for (time, expected) in [(0, 3), (1, 0), (2, 2), (3, 1), (4, 2), (5, 0), (6, 0)] {
        try check(overlapTiming.menuBarLineIndex(at: Double(time), lines: overlapping) == expected)
    }

    // Original lyrics encrypted using pinned LDDC's Python core.
    let qrcVectors = [
        ("d6a2be95d6447372feb48b981074ab7c4d9c0e2dd72ce65eca8cbd6bfb78f706a6fc4e4ad426493247461c49b0c34488b38dd3c125619fcada4f3bf20361faf5", "[1000,800]星(1000,400) A!(1400,400)\n[2000,400]光(2000,400)\n[3000,500]到站(3000,500)"),
        ("32dabb4c5e9846fa26bc8374fba2081b99dd71ab822a196a294890d24d4f3db184c579c1ab7370a6d3330d1eddf496b8d0d8f1cda43879bc", "[00:01.000]Star A!\n[00:02.000]Light\n[00:03.000]Arrival"),
        ("32dabb4c5e9846fa6faa444feadee03968f3f16e77618e6acb7dd38ee7ff2c535e559651894ab24f59553d61716860f28f2d8a6839cc44ad", "[00:01.000]xing A!\n[00:02.000]guang\n[00:03.000]dao zhan"),
    ]
    for (ciphertext, plaintext) in qrcVectors {
        try check(Array(LyricProviders.qrc(ciphertext).utf8) == Array(plaintext.utf8))
    }
    let krcPlaintext = "[1000,800]<0,400,0>星<400,400,0>光"
    let krcCiphertext = Data(hex: "6b72633138dbea416a024497e00601a57be3be5841756c9bc0ffec285254705581895568e7306b49")
    try check(LyricProviders.krc(krcCiphertext) == krcPlaintext)
    try check(LyricProviders.krc(Data(krcPlaintext.utf8)) == krcPlaintext)
    let lrc = try LyricsParser.parse("[offset:200]\n[00:01.00][00:03.00]重复\n[00:05.00]结束",format:"lrc")
    try check(lrc.lines.count == 3 && abs(lrc.lines[0].start-1.2)<0.001 && !lrc.wordTimed)
    let yrc = try LyricsParser.parse("[1000,2000](1000,500,0)你(1500,1500,0)好",format:"yrc")
    try check(yrc.wordTimed && yrc.lines[0].text == "你好" && yrc.lines[0].words[1].end == 3)
    let qrc = try LyricsParser.parse("[1000,2000]你(1000,500)好(1500,1500)",format:"qrc")
    try check(qrc.wordTimed && qrc.lines[0].text == "你好")
    let lys = try LyricsParser.parse("[0]你(1000,500)好(1500,500)",format:"lys")
    try check(lys.wordTimed && lys.lines[0].start == 1)
    let es = try LyricsParser.parse("[00:01.00]<00:01.00>你<00:02.00>好",format:"eslrc")
    try check(es.wordTimed && es.lines[0].text == "你好")
    let ttml = try LyricsParser.parse("<tt xmlns:ttm=\"http://www.w3.org/ns/ttml#metadata\"><body><div><p begin=\"1s\" end=\"3s\" ttm:agent=\"v2\"><span begin=\"1s\" end=\"2s\">Hello </span><span begin=\"2s\" end=\"3s\">world</span><span ttm:role=\"x-translation\">你好</span></p></div></body></tt>",format:"ttml")
    try check(ttml.wordTimed && ttml.lines[0].translation == "你好" && ttml.lines[0].voice == "v2")
    do { _ = try LyricsParser.parse("<tt><p>",format:"ttml"); throw CheckFailure.failed("Malformed XML accepted") } catch is CheckFailure { throw CheckFailure.failed("Malformed XML accepted") } catch { }
    let plain = try LyricsParser.parse("没有时间的文字",format:"lrc")
    try check(plain.lines.isEmpty && !plain.plain.isEmpty)
    let single = try LyricsParser.parse("[1000,1000](1000,1000,0)Hello",format:"yrc")
    try check(single.wordTimed && single.lines[0].words.count == 1)
    let broken = try LyricsParser.parse("[1000,1000](3000,500,0)wrong",format:"yrc")
    try check(broken.lines.isEmpty && !broken.wordTimed)
    // Wake (Live): both occurrences were discarded because the comma is 0 ms.
    let wake = try LyricsParser.parse("""
    [30960,1710](30960,150,0)our (31110,600,0)lives(31710,0,0), (31710,330,0)a (32040,600,0)light
    [102270,1980](102270,330,0)with (102600,510,0)fire (103110,240,0)in (103350,240,0)our (103590,660,0)eyes
    [104250,1710](104250,120,0)our (104370,600,0)lives(104970,0,0), (104970,300,0)a (105270,660,0)light
    [105960,1830](105960,240,0)your (106200,600,0)love (106800,960,0)untamed
    """,format:"yrc")
    try check(wake.wordTimed && wake.lines.map(\.text) == ["our lives, a light","with fire in our eyes","our lives, a light","your love untamed"])
    try check(wake.lines[2].start == 104.25 && wake.lines[2].end == 105.96)
    try check(wake.lines[2].words[2].text == ", " && wake.lines[2].words[2].start == wake.lines[2].words[2].end)
    let comma = LyricCoverage(word:wake.lines[2].words[2],start:0,end:10,wordIndex:2,sweepLength:10)
    try check(comma.progress(at:104.25,active:true) == 0 && comma.progress(at:104.969,active:true) == 0)
    try check(comma.progress(at:104.97,active:true) == 1 && comma.progress(at:105,active:true) == 1)
    try check(comma.progress(at:104.8,active:true) == 0) // Seeking back removes the highlight.
    let untimed = LyricCoverage(word:.init(text:",",start:0,end:0),start:0,end:10,wordIndex:0)
    try check(untimed.progress(at:0,active:true) == 1 && untimed.progress(at:0,active:false) == 0)
    let zeroQRC = try LyricsParser.parse("[104250,1710]our (104250,120)lives(104370,600), (104970,0)a (104970,300)light(105270,660)",format:"qrc")
    try check(zeroQRC.wordTimed && zeroQRC.lines.map(\.text) == ["our lives, a light"])
    let nested = try LyricsParser.parse("<tt xmlns:m=\"http://www.w3.org/ns/ttml#metadata\"><body><div><p begin=\"1s\" end=\"5s\"><span><span begin=\"1s\" end=\"3s\">Lead</span></span><span m:role=\"x-bg\"><span begin=\"2s\" end=\"4s\">Harmony</span></span></p></div></body></tt>",format:"ttml")
    try check(nested.lines.count == 2 && nested.lines[0].text == "Lead" && nested.lines[1].background)
    let credit = #"{"t":-1,"c":[{"tx":"作曲: "},{"tx":"Composer"}]}"#
    let untimedCredit = #"{"c":[{"tx":"作曲: "},{"tx":"Composer"}]}"#
    try check(try LyricsParser.parse(untimedCredit,format:"lrc").plain.isEmpty)
    let metadataOnly = try LyricsParser.parse(credit + "\n",format:"lrc")
    try check(metadataOnly.lines.isEmpty && metadataOnly.plain.isEmpty)
    let mixed = try LyricsParser.parse(credit + "\n[00:01.00]正文\n[00:03.00]下一句",format:"lrc")
    try check(mixed.lines.map(\.text) == ["正文","下一句"] && mixed.plain.isEmpty)
    try check(try LyricsParser.parse(credit + "\n无时间正文",format:"lrc").plain == "无时间正文")
    try check(try LyricsParser.parse("[ar:歌手]\n[ti:歌名]",format:"lrc").plain.isEmpty)
    try check(try LyricsParser.parse("{这是歌词}",format:"lrc").plain == "{这是歌词}")
    let roman = try LyricsParser.parse("<tt xmlns:m=\"http://www.w3.org/ns/ttml#metadata\"><body><div><p begin=\"1s\" end=\"5s\"><span begin=\"1s\" end=\"3s\">主唱</span><span m:role=\"x-roman\">zhu chang</span><span m:role=\"x-translation\">Lead</span><span m:role=\"x-bg\" begin=\"2s\" end=\"4s\"><span begin=\"2s\" end=\"4s\">和声</span><span m:role=\"x-roman\">he sheng</span><span m:role=\"x-translation\">Harmony</span></span></p></div></body></tt>",format:"ttml")
    try check(roman.wordTimed && roman.lines[0].text == "主唱" && roman.lines[0].romanization == "zhu chang" && roman.lines[0].translation == "Lead")
    try check(roman.lines[1].text == "和声" && roman.lines[1].romanization == "he sheng" && roman.lines[1].translation == "Harmony")
    let krc=try LyricsParser.parse("[1000,2000]<0,500,0>你<500,1500,0>好",format:"krc")
    try check(krc.wordTimed && krc.lines[0].words[1].start == 1.5 && krc.lines[0].words[1].end == 3)
    let target=LocalTrack(id:"match",folderID:UUID(),url:URL(fileURLWithPath:"/unused"),title:"续集",artist:"容祖儿",album:"续集",duration:319,coverURL:nil,playable:true)
    var candidate=LyricCandidate(source:.qq,key:"1",title:"续集",artist:"容祖兒",album:"续集",duration:319)
    candidate.score=LyricProviders.score(candidate,track:target)
    try check(candidate.reliable(for:target))
    candidate.title="续集 (Live)"; candidate.score=100
    try check(!candidate.reliable(for:target))
    try lyricsTimingProvenanceTests()
    print("PASS lyrics: six formats, metadata-only/mixed Netease LRC, TTML timing, separate lead/harmony translation and x-roman")
}

@MainActor func lyricsAudioProbe() async throws {
    let client = NeteaseClient()
    let url = try await client.audioURL("139774",cookie:"")
    let track = LocalTrack(id:"analysis-probe",folderID:UUID(),url:url,title:"Analysis probe",artist:"",album:"",duration:0,coverURL:nil,playable:true)
    let audio = PlaybackController(); audio.volume = 0; audio.setAnalysisEnabled(true)
    defer { audio.shutdown() }
    audio.play(track,resolve:{ url })
    let deadline = Date().addingTimeInterval(20)
    while Date() < deadline && audio.analyzedSampleCount == 0 { try await Task.sleep(for:.milliseconds(100)) }
    try check(audio.analyzedSampleCount > 0)
    print("PASS actual Netease PCM: \(audio.analyzedSampleCount) frames, energy=\(audio.audioEnergy); URL and credentials omitted")
}

func lyricsCommunityTests() async throws {
    let root = try temporaryDirectory()
    let cacheURL = root.appendingPathComponent("community.json")
    let community = CommunityLyrics(cacheURL:cacheURL)
    let document = try await community.netease("186016")
    try check(document?.wordTimed == true && document?.lines.first?.words.count == 6)
    let missing = try await community.netease("1899760343")
    try check(missing == nil)
    let search = try await community.search("晴天",page:1)
    try check(!search.items.isEmpty)
    let detail = try await community.get(["id":String(search.items[0].id)])
    try check(try LyricsParser.parse(detail.lyrics ?? "",format:"ttml").wordTimed)
    let restored = try await CommunityLyrics(cacheURL:cacheURL).netease("186016")
    try check(restored?.lines.count == document?.lines.count)
    print("PASS live AMLL: exact Netease ID TTML timing, missing 8D version, search/detail and persistent cache")
}

@MainActor func multiSourceLyricsTests() async throws {
    let providers=LyricProviders(), online=OnlineSession()
    defer { online.shutdown() }
    let track=LocalTrack(id:"lyric-test",folderID:UUID(),url:URL(fileURLWithPath:"/unused"),title:"续集",artist:"容祖儿",album:"续集",duration:319,coverURL:nil,playable:true)
    for source in [LyricSource.qq,.kugou] {
        let items=try await providers.search(source,query:"续集 容祖儿",page:1,track:track,online:online)
        guard let c=items.first(where: { $0.reliable(for:track) }) else { throw CheckFailure.failed("No reliable \(source) candidate") }
        let doc=try await providers.fetch(c,online:online)
        try check(doc.wordTimed && doc.lines.count > 10)
        print("PASS live \(source.title): \(doc.lines.count) timed lines")
    }
}

// Prevent inferred LRC ends and legacy cache fields from becoming vocal gaps.
func lyricsTimingProvenanceTests() throws {
    let inferred = try LyricsParser.parse("[00:01.00]First\n[00:10.00]Next",format:"lrc")
    let explicit = try LyricsParser.parse("[1000,2000](1000,2000,0)Held",format:"yrc")
    let encoder = JSONEncoder()
    let inferredJSON = try JSONSerialization.jsonObject(with:encoder.encode(inferred)) as! [String:Any]
    let explicitJSON = try JSONSerialization.jsonObject(with:encoder.encode(explicit)) as! [String:Any]
    let a = (inferredJSON["lines"] as! [[String:Any]])[0]
    let b = (explicitJSON["lines"] as! [[String:Any]])[0]
    try check(a["endSource"] as? String == "inferred")
    try check(b["endSource"] as? String == "explicit")
    let legacy = Data(#"{"lines":[{"id":0,"start":1,"end":8,"words":[{"text":"old","start":1,"end":8,"timed":true}],"translation":"","romanization":"","voice":"","background":false}],"plain":"","instrumental":false}"#.utf8)
    let restored = try JSONDecoder().decode(LyricDocument.self,from:legacy)
    try check(restored.lines[0].text == "old")
}

@MainActor func lyricsReconstructionTests() throws {
    // A superseded seek must never restart playback; pause revokes autoplay.
    var position = PlaybackPosition()
    let first = position.begin(10,play:true), last = position.begin(10.1,play:true)
    try check(position.finish(first) == nil)
    position.pause()
    let finished = position.finish(last)
    try check(finished?.target == 10.1 && finished?.play == false)
    let cancelled = position.begin(5,play:true); position.cancel()
    try check(position.finish(cancelled) == nil)
    var outgoing = LyricsRowMotion(), focus = LyricsRowMotion(), following = LyricsRowMotion()
    outgoing.move(to:100,delay:0,at:0)
    focus.move(to:100,delay:LyricsTimeline.lineDelay,at:0)
    following.move(to:100,delay:2*LyricsTimeline.lineDelay,at:0)
    for frame in 1...3 {
        let now = Double(frame)/60
        outgoing.advance(dt:1.0/60,at:now); focus.advance(dt:1.0/60,at:now); following.advance(dt:1.0/60,at:now)
    }
    try check(outgoing.position > 0 && focus.position == 0 && following.position == 0)
    for frame in 4...6 {
        let now = Double(frame)/60
        outgoing.advance(dt:1.0/60,at:now); focus.advance(dt:1.0/60,at:now); following.advance(dt:1.0/60,at:now)
    }
    try check(outgoing.position > focus.position && focus.position > 0 && following.position == 0)
    // A new step preserves the current position/velocity; a seek cancels it.
    let interruptedPosition = focus.position, interruptedVelocity = focus.velocity
    focus.move(to:200,delay:LyricsTimeline.lineDelay,at:0.1)
    try check(focus.position == interruptedPosition && focus.velocity == interruptedVelocity)
    focus.snap(to:300); focus.advance(dt:1,at:1)
    try check(focus.position == 300 && !focus.isMoving)
    var settled:[CGFloat] = []
    for fps in [30,60,120] {
        var motion = LyricsRowMotion(); motion.move(to:100,delay:LyricsTimeline.lineDelay,at:0)
        for frame in 1...2*fps { motion.advance(dt:1/Double(fps),at:Double(frame)/Double(fps)) }
        settled.append(motion.position)
        try check(abs(motion.position-100)<0.05 && !motion.isMoving)
    }
    try check(settled.max()!-settled.min()! < 0.00001)
    // Resume from far above or below the playback line. The shared spring
    // travels the full distance while stagger leaves room for readable lyrics.
    for destination in [CGFloat(-1800),1800] {
        var shared = LyricsRowMotion(), upper = LyricsRowMotion(), lower = LyricsRowMotion()
        shared.move(to:destination,delay:0,at:0)
        upper.move(to:destination,delay:0,at:0)
        lower.move(to:destination,delay:LyricsTimeline.lineDelay,at:0)
        try check(lower.displayPosition(relativeTo:shared.position) == 0)
        var sawSpacingChange = false, sawRebound = false
        for frame in 1...120 {
            let dt = 1.0/60, now = Double(frame)*dt
            shared.advance(dt:dt,at:now); upper.advance(dt:dt,at:now); lower.advance(dt:dt,at:now)
            let spacingChange = upper.displayPosition(relativeTo:shared.position)-lower.displayPosition(relativeTo:shared.position)
            try check(LyricsTimeline.lineSpacing+spacingChange > 8)
            sawSpacingChange = sawSpacingChange || abs(spacingChange)>2
            sawRebound = sawRebound || (shared.position-destination)*destination > 0
        }
        try check(sawSpacingChange && sawRebound && abs(lower.displayPosition(relativeTo:shared.position)-destination)<0.05)
    }
    let lrc = try LyricsParser.parse("[00:01.00]First\n[00:12.00]Next",format:"lrc")
    try check(LyricsTimeline.gaps(in:lrc).isEmpty)
    let voices = try LyricsParser.parse("<tt><body><div><p begin=\"1s\" end=\"2s\">a</p><p begin=\"1.5s\" end=\"4s\">b</p><p begin=\"12s\" end=\"13s\">c</p></div></body></tt>",format:"ttml")
    let gaps = LyricsTimeline.gaps(in:voices)
    try check(gaps.count == 1 && gaps[0].start == 4 && gaps[0].end == 12)
    try check(LyricsTimeline.edgeLength(height:100,manual:false) == 50)
    let word = LyricWord(text:"office",start:1,end:3,timed:true,endSource:.explicit)
    let shaped = LyricsTypesetter.shape("office e\u{301} مرحبا 👩‍👩‍👧‍👦",words:[word],size:38,width:260,right:false)
    try check(shaped.count > 1)
    let clusters = shaped.flatMap(\.clusters)
    try check(!clusters.isEmpty && clusters.allSatisfy { $0.frame.width > 0 && $0.frame.width.isFinite })
    // Combining marks and surrogate pairs must not become independent timing cells.
    let combined = LyricsTypesetter.shape("e\u{301}👩‍👩‍👧‍👦",words:[],size:38,width:400,right:false).flatMap(\.clusters)
    try check(combined.count == 2 && combined[0].range.length == 2 && combined[1].range.length == 11)
    let rtl = LyricsTypesetter.shape("مرحبا",words:[],size:38,width:300,right:false).flatMap(\.clusters)
    try check(rtl.contains { $0.rtl })
    print("PASS lyrics reconstruction: elastic resume spacing, latest seek, pause intent, vocal union gaps, short mask, Core Text clusters and RTL")
}

func lyricsSpectrumTests() throws {
    let analysis = PlaybackAnalysis()
    let format = AVAudioFormat(standardFormatWithSampleRate:48000,channels:2)!
    analysis.prepare(format.streamDescription.pointee)
    let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:2048)!
    buffer.frameLength = 2048
    let values = buffer.floatChannelData!
    for i in 0..<2048 { values[0][i] = 0; values[1][i] = Float(sin(Double(i)*2*Double.pi*1000/48000))*0.8 }
    analysis.setEnabled(true)
    analysis.consume(buffer.mutableAudioBufferList,frames:2048)
    let value = analysis.spectrum
    try check(value.y > value.x*5 && value.y > value.z*5 && value.w > 0)
    // Realistic mastered levels must retain amplitude differences instead of
    // reaching the old visual ceiling. A mono .8 sine has RMS .8/sqrt(2).
    var levels:[Float] = []
    for amplitude:Float in [0.1,0.4,0.8] {
        for i in 0..<2048 {
            let sample = Float(sin(Double(i)*2*Double.pi*1000/48000))*amplitude
            values[0][i] = sample; values[1][i] = sample
        }
        analysis.consume(buffer.mutableAudioBufferList,frames:2048)
        levels.append(analysis.spectrum.y)
    }
    try check(abs(levels[2]-0.8/sqrt(2)) < 0.01)
    try check(abs(levels[2]/levels[1]-2) < 0.01 && abs(levels[1]/levels[0]-4) < 0.01)
    let count = analysis.samples.load(ordering:.relaxed)
    analysis.setEnabled(false)
    analysis.consume(buffer.mutableAudioBufferList,frames:2048)
    try check(analysis.samples.load(ordering:.relaxed) == count && analysis.spectrum == .zero)
    var responses:[Float] = []
    for fps in [30,60,120] {
        var response = LyricsSpectrumResponse()
        for _ in 0..<4 { response.append(SIMD4<Float>(repeating:0.4)) }
        var level:Float = 0
        for _ in 0..<fps/10 { level = response.advance(deltaTime:1/Float(fps)).x }
        try check(level > 0.45 && level < 0.5)
        responses.append(level)
        for _ in 0..<4 { response.append(.zero) }
        for _ in 0..<fps { level = response.advance(deltaTime:1/Float(fps)).x }
        try check(level < 0.005)
        response.reset(); try check(response.advance() == .zero)
    }
    try check(responses.max()!-responses.min()! < 0.00001)
    func motion(_ sample:SIMD4<Float>,_ style:LyricsMusicMotionStyle = .balanced,_ strength:Double = 0.5) -> SIMD4<Float> {
        var response = LyricsSpectrumResponse(), output = SIMD4<Float>.zero
        for _ in 0..<240 {
            response.append(sample)
            output = response.advance(settings:.init(enabled:true,style:style,strength:strength))
        }
        return output
    }
    let melody = SIMD4<Float>(0,0.025,0,0.025)
    try check(motion(melody).y > 0.05 && motion(melody).x == 0)
    try check(motion(melody,.gentle).y > motion(melody,.rhythm).y*2)
    let bass = SIMD4<Float>(0.04,0,0,0.04)
    try check(motion(bass,.rhythm).x > motion(bass,.gentle).x*3)
    try check(motion(melody,.balanced,0) == .zero)
    let midpoint = motion(melody,.balanced,0.5)
    let upper = motion(melody,.balanced,0.75)
    let maximum = motion(melody,.balanced,1)
    try check(abs(upper.y/midpoint.y - 1.7625) < 0.001)
    try check(abs(maximum.y/midpoint.y - 2.7) < 0.001)
    try check(abs(maximum.w/midpoint.w - 2) < 0.001)
    func remainingBassFraction(_ style:LyricsMusicMotionStyle) -> Float {
        let settings = LyricsMusicMotionSettings(enabled:true,style:style)
        var response = LyricsSpectrumResponse()
        var peak:Float = 0
        for _ in 0..<60 {
            response.append(SIMD4(0.6,0,0,0.6))
            peak = response.advance(settings:settings).x
        }
        for _ in 0..<4 { response.append(.zero) }
        var remaining:Float = 0
        for _ in 0..<6 { remaining = response.advance(settings:settings).x }
        return remaining/peak
    }
    let balancedTail = remainingBassFraction(.balanced)
    try check(remainingBassFraction(.rhythm) < balancedTail*0.7)
    try check(remainingBassFraction(.gentle) > balancedTail)
    try check(motion(.zero) == .zero && motion(SIMD4<Float>(repeating:0.0005)) == .zero)
    var resetMotion = LyricsSpectrumResponse()
    for _ in 0..<4 { resetMotion.append(bass) }
    _ = resetMotion.advance(); resetMotion.reset()
    try check(resetMotion.advance() == .zero)
    print("PASS motion presets: quiet melody, bass weighting, strength endpoints, silence/noise gate and reset")
    print("PASS spectrum: second planar channel, mid-band isolation, disabled counter and stale response clearing")
}

@MainActor func lyricsBackgroundTests() throws {
    let wideCover = CGContext(data:nil,width:80,height:50,bitsPerComponent:8,bytesPerRow:0,
                              space:CGColorSpace(name:CGColorSpace.sRGB)!,
                              bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    wideCover.setFillColor(CGColor(gray:0.92,alpha:1))
    wideCover.fill(CGRect(x:0,y:0,width:80,height:50))
    let small = try LyricsArtworkProcessor.analyze(wideCover.makeImage()!).textureArtwork?.image
    try check(small?.width == 40 && small?.height == 25)

    let source = [SIMD2<Float>(0,0),SIMD2<Float>(1,0),SIMD2<Float>(0,1),SIMD2<Float>(1,1)]
    let mesh = LyricsBackdropMesh.subdivide(source,segments:1)
    try check(mesh.count == 25 && simd_distance(mesh.first!,SIMD2<Float>(0,0)) < 0.000001 && simd_distance(mesh.last!,SIMD2<Float>(1,1)) < 0.000001)
    try check(simd_distance(mesh[12],SIMD2<Float>(0.5,0.5)) < 0.000001)
    for table in LyricsBackdropControlPoints.tables { for pair in table.pairs {
        let from = LyricsBackdropMesh.subdivide(pair[0],segments:table.segments), to = LyricsBackdropMesh.subdivide(pair[1],segments:table.segments)
        let segments = table.segments*4, edge = segments+1
        for phase:Float in [0,0.5,1] {
            let mesh = zip(from,to).map { $0*(1-phase)+$1*phase }
            for y in 0..<segments { for x in 0..<segments {
                let i = y*edge+x, a = mesh[i+1]-mesh[i], b = mesh[i+edge]-mesh[i]
                try check(a.x*b.y-a.y*b.x > 0)
            } }
        }
    } }
    let lut = LyricsBackdropLUT.bytes()
    // Independent channel/slice sentinels: x=R, y=G, z=B, RGBA bytes.
    try check(lut.count == 131072)
    try check(lut[4*31] == 159 && lut[4*31+1] == 0 && lut[4*31+2] == 0)
    try check(lut[4*32*31+1] == 159 && lut[4*32*31] == 0)
    try check(lut[4*32*32*31+2] == 159 && lut[4*32*32*31] == 0)
    var previous:UInt8 = 0
    for level in 0..<32 {
        let index = ((level*32+level)*32+level)*4
        try check(lut[index] == lut[index+1] && lut[index] == lut[index+2])
        try check(level == 0 || lut[index] > previous)
        previous = lut[index]
    }
    try awaitBackgroundReadback(lut)
    try lyricsDarkFlowTests()
    print("PASS background: independent LUT RGB/slice GPU readback and subdivided identity-grid geometry")
}


@MainActor private func lyricsDarkFlowTests() throws {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw CheckFailure.failed("Metal unavailable") }
    let library = try device.makeLibrary(source:LyricsBackdropShaders.source,options:nil)
    func pipeline(_ vertex:String,_ fragment:String,_ format:MTLPixelFormat) throws -> MTLRenderPipelineState {
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name:vertex); d.fragmentFunction = library.makeFunction(name:fragment)
        d.colorAttachments[0].pixelFormat = format
        return try device.makeRenderPipelineState(descriptor:d)
    }
    func texture(_ format:MTLPixelFormat) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:160,height:100,mipmapped:false)
        d.usage = [.renderTarget,.shaderRead,.shaderWrite]; d.storageMode = .shared
        return device.makeTexture(descriptor:d)!
    }
    let rotation = try pipeline("rotateArtwork","colorArtwork",.rgba16Float)
    let display = try pipeline("fullscreen","displayArtwork",.bgra8Unorm)
    let image = texture(.rgba8Unorm), rotated = texture(.rgba16Float), blurred = texture(.rgba16Float), output = texture(.bgra8Unorm)
    var pixels = [UInt8](repeating:255,count:160*100*4)
    for y in 0..<100 { for x in 0..<160 {
        let i = (y*160+x)*4
        pixels[i] = UInt8(20+x); pixels[i+1] = UInt8(15+y); pixels[i+2] = UInt8(30+(x+y)/2)
    } }
    pixels.withUnsafeBytes { image.replace(region:MTLRegionMake2D(0,0,160,100),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:640) }
    let lut = LyricsBackdropLUT.texture(device:device)!
    let blur = MPSImageGaussianBlur(device:device,sigma:5); blur.edgeMode = .clamp
    func render(_ flow:SIMD4<Float>,_ phase:Float, snapshot:MTLTexture? = nil, progress:Float = 1, light:Float = 0) throws -> [UInt8] {
        var u = LyricsMetalBackground.Renderer.Uniforms(control:SIMD4(phase,1,0.5,1.5),spectrum:.zero,geometry:SIMD4(1.6,1,0.1,0.35),flow:flow)
        u.appearance.w = light
        u.scene = SIMD4(progress,snapshot == nil ? 0 : 1,0,0)
        let command = queue.makeCommandBuffer()!
        func pass(_ texture:MTLTexture) -> MTLRenderPassDescriptor {
            let p = MTLRenderPassDescriptor(); p.colorAttachments[0].texture = texture
            p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].storeAction = .store
            p.colorAttachments[0].clearColor = MTLClearColor(red:0.08,green:0.09,blue:0.12,alpha:1)
            return p
        }
        let first = command.makeRenderCommandEncoder(descriptor:pass(rotated))!
        first.setRenderPipelineState(rotation); first.setFragmentTexture(image,index:0)
        first.setVertexBytes(&u,length:MemoryLayout.size(ofValue:u),index:0); first.setFragmentBytes(&u,length:MemoryLayout.size(ofValue:u),index:0)
        first.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:6,instanceCount:3); first.endEncoding()
        blur.encode(commandBuffer:command,sourceTexture:rotated,destinationTexture:blurred)
        let final = command.makeRenderCommandEncoder(descriptor:pass(output))!
        final.setRenderPipelineState(display); final.setFragmentTexture(blurred,index:0); final.setFragmentTexture(lut,index:1)
        final.setFragmentTexture(blurred,index:2); final.setFragmentTexture(snapshot ?? blurred,index:3); final.setFragmentBytes(&u,length:MemoryLayout.size(ofValue:u),index:0)
        final.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3); final.endEncoding()
        command.commit(); command.waitUntilCompleted(); try check(command.status == .completed)
        var bytes = [UInt8](repeating:0,count:160*100*4)
        bytes.withUnsafeMutableBytes { output.getBytes($0.baseAddress!,bytesPerRow:640,from:MTLRegionMake2D(0,0,160,100),mipmapLevel:0) }
        return bytes
    }
    let seed = SIMD4<Float>(1.2,-2.4,0.8,-0.08)
    let a = try render(seed,0), b = try render(SIMD4(-2.1,1.4,-1.1,0.1),0), later = try render(seed,8)
    try check(a == render(seed,0))
    func change(_ other:[UInt8]) -> Float {
        let differences: [Float] = stride(from:0,to:a.count,by:4).map { i -> Float in
            let from = SIMD3<Float>(Float(a[i]),Float(a[i+1]),Float(a[i+2]))
            let to = SIMD3<Float>(Float(other[i]),Float(other[i+1]),Float(other[i+2]))
            return simd_distance(from,to)/255
        }.sorted()
        return differences[differences.count*9/10]
    }
    try check(change(b) > 0.02 && change(later) > 0.01)
    func freezeFrame() throws -> MTLTexture {
        let snapshot = texture(.bgra8Unorm), command = queue.makeCommandBuffer()!
        let blit = command.makeBlitCommandEncoder()!
        blit.copy(from:output,to:snapshot); blit.endEncoding()
        command.commit(); command.waitUntilCompleted(); try check(command.status == .completed)
        return snapshot
    }
    // Long-running ambient clocks exposed the old seed interpolation sweep.
    // Freeze the actual rendered background and blend complete scenes instead.
    for light:Float in [0,1] {
        let old = try render(seed,1000,light:light), frozen = try freezeFrame()
        let nextSeed = SIMD4<Float>(-2.8,2.7,-2.9,0.1)
        let next = try render(nextSeed,1000,light:light)
        for progress:Float in [0,0.05,0.25,0.5,0.75,0.95,1] {
            let frame = try render(nextSeed,1000,snapshot:frozen,progress:progress,light:light)
            let weight = progress*progress*(3-2*progress)
            for i in frame.indices {
                let expected = Float(old[i])+(Float(next[i])-Float(old[i]))*weight
                try check(abs(Float(frame[i])-expected) <= 1.01)
            }
        }
        let interrupted = try render(nextSeed,1000,snapshot:frozen,progress:0.35,light:light)
        let retarget = try freezeFrame()
        let restarted = try render(SIMD4(2.9,-2.7,3,0),1000,snapshot:retarget,progress:0,light:light)
        try check(interrupted == restarted)
    }
    print("PASS scene transition: bounded whole-frame crossfade and seamless rapid retarget in light/dark modes")
    print("PASS dark background: stable cover variation, distinct layout and silent ambient flow")
}

@MainActor private func awaitBackgroundReadback(_ bytes:[UInt8]) throws {
    guard let device = MTLCreateSystemDefaultDevice(), let texture = LyricsBackdropLUT.texture(device:device), let queue = device.makeCommandQueue() else { throw CheckFailure.failed("Metal device unavailable") }
    let productionLibrary = try device.makeLibrary(source:LyricsBackdropShaders.source,options:nil)
    for (vertex,fragment,format) in [("fullscreen","blendArtwork",MTLPixelFormat.rgba16Float),("rotateArtwork","colorArtwork",.rgba16Float),("warpArtwork","displayArtwork",.bgra8Unorm),("fullscreen","flowArtwork",.rgba16Float)] {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = productionLibrary.makeFunction(name:vertex); descriptor.fragmentFunction = productionLibrary.makeFunction(name:fragment)
        descriptor.colorAttachments[0].pixelFormat = format
        _ = try device.makeRenderPipelineState(descriptor:descriptor)
    }
    // Exercise the production post-blur UV field at the center and throughout
    // the interior, where the previous source-quad scale had little effect.
    let motionLibrary = try device.makeLibrary(source:LyricsBackdropShaders.source + """
    kernel void probeMusicMotion(device float2 *out [[buffer(0)]],constant Uniforms *uniforms [[buffer(1)]],uint i [[thread_position_in_grid]]) {
        float2 uv = float2(.2+.15*(i%5),.2+.15*(i/5));
        for (uint mode=0;mode<3;mode++) {
                out[mode*25+i] = musicArtworkUV(uv,uniforms[mode],uniforms[mode].spectrum.xyz);
        }
    }
    """,options:nil)
    let motionPipeline = try device.makeComputePipelineState(function:motionLibrary.makeFunction(name:"probeMusicMotion")!)
    let motionOutput = device.makeBuffer(length:75*MemoryLayout<SIMD2<Float>>.stride,options:.storageModeShared)!
    let motionCommand = queue.makeCommandBuffer()!, motionEncoder = motionCommand.makeComputeCommandEncoder()!
    motionEncoder.setComputePipelineState(motionPipeline); motionEncoder.setBuffer(motionOutput,offset:0,index:0)
    var motionUniforms = (0..<3).map { LyricsMetalBackground.Renderer.Uniforms(control:.zero,spectrum:SIMD4<Float>(repeating:Float($0)*0.4),geometry:SIMD4<Float>(1.6,1,0.1,0.35)) }
    motionUniforms.withUnsafeMutableBytes { motionEncoder.setBytes($0.baseAddress!,length:$0.count,index:1) }
    motionEncoder.dispatchThreads(MTLSize(width:25,height:1,depth:1),threadsPerThreadgroup:MTLSize(width:25,height:1,depth:1)); motionEncoder.endEncoding()
    motionCommand.commit(); motionCommand.waitUntilCompleted(); try check(motionCommand.status == .completed)
    let motion = motionOutput.contents().bindMemory(to:SIMD2<Float>.self,capacity:75)
    var moderateTotal:Float = 0, strongTotal:Float = 0
    for i in 0..<25 {
        let uv = SIMD2<Float>(0.2+0.15*Float(i%5),0.2+0.15*Float(i/5))
        try check(simd_distance(motion[i],uv) < 0.000001)
        let moderate = simd_distance(motion[25+i],uv), strong = simd_distance(motion[50+i],uv)
        try check(moderate > 0.003 && strong > 0.003)
        moderateTotal += moderate; strongTotal += strong
        try check(motion[50+i].x > 0 && motion[50+i].x < 1 && motion[50+i].y > 0 && motion[50+i].y < 1)
    }
    try check(strongTotal > moderateTotal*1.5)
    print("PASS music motion: GPU interior/center response, intensity, disabled identity and frame-rate independent envelope")
    let source = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void readLUT(texture3d<float,access::sample> lut [[texture(0)]], device float4 *out [[buffer(0)]],uint i [[thread_position_in_grid]]) {
        constexpr sampler s(coord::normalized,filter::linear,address::clamp_to_edge);
        float3 p = i==0 ? float3(31.5,.5,.5) : i==1 ? float3(.5,31.5,.5) : float3(.5,.5,31.5);
        out[i] = lut.sample(s,p/32.0);
    }
    """
    let library = try device.makeLibrary(source:source,options:nil)
    let pipeline = try device.makeComputePipelineState(function:library.makeFunction(name:"readLUT")!)
    let output = device.makeBuffer(length:48,options:.storageModeShared)!
    let command = queue.makeCommandBuffer()!, encoder = command.makeComputeCommandEncoder()!
    encoder.setComputePipelineState(pipeline); encoder.setTexture(texture,index:0); encoder.setBuffer(output,offset:0,index:0)
    encoder.dispatchThreads(MTLSize(width:3,height:1,depth:1),threadsPerThreadgroup:MTLSize(width:3,height:1,depth:1)); encoder.endEncoding()
    command.commit(); command.waitUntilCompleted()
    try check(command.status == .completed)
    let values = output.contents().bindMemory(to:SIMD4<Float>.self,capacity:3)
    let peak = Float(159)/255
    try check(simd_distance(values[0],SIMD4<Float>(peak,0,0,1)) < 0.00001 && simd_distance(values[1],SIMD4<Float>(0,peak,0,1)) < 0.00001 && simd_distance(values[2],SIMD4<Float>(0,0,peak,1)) < 0.00001)
}

@MainActor func lyricsCanvasInterruptionTests() async throws {
    let directory = try temporaryDirectory(), file = directory.appendingPathComponent("lyric-seek.wav")
    try writeWave(file,seconds:8)
    let track = LocalTrack(id:"lyrics-seek",folderID:UUID(),url:file,title:"Lyrics seek",artist:"",album:"",duration:8,coverURL:nil,playable:true)
    let audio = PlaybackController(); audio.volume = 0
    defer { audio.shutdown() }
    audio.play(track)
    try await waitUntil { audio.current != nil }
    audio.setPlaying(false)
    audio.seek(1,play:true); audio.seek(3,play:true); audio.setPlaying(false)
    try await waitUntil { audio.pendingSeekTarget == nil }
    try check(!audio.isPlaying && abs(audio.preciseTime()-3)<0.1)
    audio.seek(1,play:true)
    try await waitUntil { audio.isPlaying && audio.pendingSeekTarget == nil }
    try check(audio.preciseTime() >= 1 && audio.preciseTime() < 2)
    audio.setPlaying(false)
    let document = try LyricsParser.parse("<tt><body><div><p begin=\"1s\" end=\"4s\"><span begin=\"1s\" end=\"4s\">First</span></p></div></body></tt>",format:"ttml")
    let canvas = LyricsCanvas(frame:NSRect(x:0,y:0,width:400,height:600))
    // Reduced transparency must preserve readable foreground/background separation.
    for name in [NSAppearance.Name.aqua, .darkAqua] {
        let appearance = NSAppearance(named: name)!
        canvas.appearance = appearance
        canvas.updateResumeAppearance(reduceTransparency: true)
        let button = canvas.subviews.compactMap { $0 as? NSButton }.first!
        let foreground = (button.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as! NSColor).sonoResolved(in: appearance)
        let background = NSColor(cgColor: button.layer!.backgroundColor!)!.sonoResolved(in: appearance)
        let alpha = Float(foreground.alphaComponent)
        let fill = SIMD3(Float(background.redComponent), Float(background.greenComponent), Float(background.blueComponent))
        let ink = SIMD3(Float(foreground.redComponent), Float(foreground.greenComponent), Float(foreground.blueComponent))
        let a = LyricsColor.luminance(ink * alpha + fill * (1 - alpha))
        let b = LyricsColor.luminance(fill)
        let ratio = (max(a, b) + 0.05) / (min(a, b) + 0.05)
        guard background.alphaComponent == 1, ratio >= 4.5 else {
            throw CheckFailure.failed("Resume button contrast in \(name.rawValue): \(ratio), background alpha \(background.alphaComponent)")
        }
    }
    canvas.appearance = nil
    canvas.updateResumeAppearance(reduceTransparency: false)

    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let window = NSWindow(contentRect:canvas.bounds,styleMask:[.titled],backing:.buffered,defer:false)
    window.center()
    window.contentView = canvas
    window.level = .floating
    window.orderFrontRegardless()
    window.makeKey()
    app.activate()
    defer { canvas.stop(); window.orderOut(nil) }
    try await waitUntil {
        while let event = app.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true) {
            app.sendEvent(event)
        }
        return window.occlusionState.contains(.visible)
    }
    func imageParents(_ layer:CALayer) -> [CALayer] {
        var result:[CALayer] = []
        if layer.sublayers?.contains(where:{ $0.contents != nil }) == true { result.append(layer) }
        for child in layer.sublayers ?? [] { result += imageParents(child) }
        return result
    }
    audio.seek(2)
    canvas.setPresented(false)
    canvas.configure(document,revision:1,status:"",audio:audio,reduced:false,contrast:false)
    canvas.configure(document,revision:1,status:"",audio:audio,reduced:false,contrast:false,layoutMoving:true)
    canvas.setPresented(true)
    canvas.configure(document,revision:1,status:"",audio:audio,reduced:false,contrast:false)
    try check(imageParents(canvas.layer!).contains { $0.transform.m42 < -2 })
    audio.seek(0)
    canvas.configure(document,revision:1,status:"",audio:audio,reduced:false,contrast:false)
    var failures:[String] = []
    if !imageParents(canvas.layer!).allSatisfy({ abs($0.transform.m42)<0.01 && abs($0.transform.m11-1)<0.01 }) { failures.append("seek retains old glyph transform") }
    audio.seek(2)
    canvas.configure(document,revision:1,status:"",audio:audio,reduced:false,contrast:false)
    let glyphs = imageParents(canvas.layer!)
    let masks = glyphs.compactMap { $0.sublayers?.last?.mask?.sublayers?.first }
    if masks.count < 2 || masks.last?.opacity != 0 { failures.append("timed word highlights all glyphs simultaneously") }
    let replacement = try LyricsParser.parse("<tt><body><div><p begin=\"1s\" end=\"4s\">Second</p></div></body></tt>",format:"ttml")
    canvas.configure(replacement,revision:2,status:"",audio:audio,reduced:false,contrast:false)
    let labels = (canvas.accessibilityChildren() as? [NSAccessibilityElement] ?? []).compactMap { $0.accessibilityLabel() }
    if labels != ["Second"] { failures.append("accessibility labels retain replaced document") }
    if !(canvas.accessibilityChildren() as? [NSAccessibilityElement] ?? []).allSatisfy({ $0.isAccessibilityEnabled() }) { failures.append("synchronized accessibility action is disabled") }
    let oldY = imageParents(canvas.layer!).first.map { $0.convert($0.bounds,to:canvas.layer).minY } ?? 0
    canvas.frame.size.height = 400
    canvas.configure(replacement,revision:2,status:"",audio:audio,reduced:false,contrast:false)
    let newY = imageParents(canvas.layer!).first.map { $0.convert($0.bounds,to:canvas.layer).minY } ?? 0
    if abs(newY-(oldY-100)) > 0.1 { failures.append("resize reapplies existing scroll transform to layout") }
    let rtl = try LyricsParser.parse("<tt><body><div><p begin=\"1s\" end=\"3s\"><span begin=\"1s\" end=\"2s\">ل</span><span begin=\"2s\" end=\"3s\">ا</span></p></div></body></tt>",format:"ttml")
    audio.seek(1.8)
    canvas.configure(rtl,revision:3,status:"",audio:audio,reduced:false,contrast:false)
    let sharedMasks = imageParents(canvas.layer!).compactMap { $0.sublayers?.last?.mask?.sublayers }.filter { $0.count == 2 }
    if sharedMasks.isEmpty || sharedMasks.contains(where:{ $0[0].frame.intersection($0[1].frame).width > 0.01 }) { failures.append("shared RTL ligature coverage overlaps") }
    let paragraphs = (0..<25).map { "<p begin=\"\(Double($0)/10)s\" end=\"\(Double($0+1)/10)s\">Long line \($0) for resizing the scrolled viewport</p>" }.joined()
    let longDocument = try LyricsParser.parse("<tt><body><div>"+paragraphs+"</div></body></tt>",format:"ttml")
    audio.seek(2)
    canvas.frame.size = NSSize(width:400,height:600)
    canvas.configure(longDocument,revision:4,status:"",audio:audio,reduced:false,contrast:false)
    canvas.frame.size = NSSize(width:300,height:400)
    canvas.configure(longDocument,revision:4,status:"",audio:audio,reduced:false,contrast:false)
    let active = imageParents(canvas.layer!).filter { $0.sublayers?.last?.opacity == 1 }
    if active.isEmpty || !active.contains(where:{ $0.convert($0.bounds,to:canvas.layer).intersects(canvas.bounds) }) { failures.append("scrolled lyrics disappear on narrow resize") }
    if !failures.isEmpty { print("CANVAS FAILURES: " + failures.joined(separator:"; ")) }
    try check(failures.isEmpty)
    let transitionDocument = try LyricsParser.parse("""
        <tt><body><div>
        <p begin="1s" end="3s"><span begin="1s" end="3s">First line</span></p>
        <p begin="3s" end="5s"><span begin="3s" end="5s">Second line</span></p>
        </div></body></tt>
        """, format: "ttml")
    func litGlyphs() -> [CALayer] {
        imageParents(canvas.layer!).filter { ($0.sublayers?.last?.opacity ?? 0) > 0 }
    }
    audio.seek(2)
    canvas.frame.size = NSSize(width: 350, height: 500)
    canvas.configure(transitionDocument, revision: 41, status: "", audio: audio, reduced: false, contrast: false)
    let originalGlyph = try litGlyphs().first.unwrap("Expected a highlighted glyph before the layout transition")
    let origin = originalGlyph.convert(originalGlyph.bounds, to: canvas.layer).origin
    canvas.configure(transitionDocument, revision: 41, status: "", audio: audio, reduced: false, contrast: false,
                     centering: 0.25, centerCurrentLine: true, layoutMoving: true)
    audio.seek(4)
    canvas.frame.size.width = 500
    canvas.configure(transitionDocument, revision: 41, status: "", audio: audio, reduced: false, contrast: false,
                     centering: 0.5, centerCurrentLine: true, layoutMoving: true)
    try check(litGlyphs().first === originalGlyph)
    let mid = originalGlyph.convert(originalGlyph.bounds, to: canvas.layer).origin
    try check(mid.x > origin.x && abs(mid.y - origin.y) < 0.01)
    let lockedLineMasks = litGlyphs().flatMap { $0.sublayers?.last?.mask?.sublayers ?? [] }
    try check(!lockedLineMasks.isEmpty && lockedLineMasks.allSatisfy { $0.opacity == 1 })
    canvas.configure(transitionDocument, revision: 41, status: "", audio: audio, reduced: false, contrast: false,
                     centering: 1, centerCurrentLine: true)
    try check(litGlyphs().first !== originalGlyph && !litGlyphs().isEmpty)
    canvas.setInk(LyricsInk(light: true, contentAdaptive: true))
    audio.seek(3)
    canvas.configure(transitionDocument, revision: 41, status: "", audio: audio, reduced: true, contrast: false,
                     centering: 1, centerCurrentLine: true)
    let timedGlyph = try litGlyphs().last(where: { $0.sublayers?.last?.mask?.sublayers?.isEmpty == false }).unwrap("Expected a glyph with a timing mask in the active word")
    let timedPoint = timedGlyph.convert(CGPoint(x: timedGlyph.bounds.midX, y: timedGlyph.bounds.midY), to: canvas.layer)
    let timedHover = NSEvent.mouseEvent(with: .mouseMoved, location: canvas.convert(timedPoint, to: nil),
                                        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                        context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
    canvas.mouseMoved(with: timedHover)
    try check(timedGlyph.sublayers?.last?.mask?.sublayers?.last?.opacity == 0)
    try check(abs(timedGlyph.sublayers!.first!.opacity - Float(SonoGeneratedColors.lyricLightIdle.alphaComponent)) < 0.01)
    canvas.mouseExited(with: timedHover)
    canvas.setInk(LyricsInk())
    let interlude = try LyricsParser.parse("<tt><body><div><p begin=\"0s\" end=\"0.5s\">Before</p><p begin=\"6.5s\" end=\"7.5s\">After</p></div></body></tt>",format:"ttml")
    canvas.frame.size = NSSize(width:400,height:600)
    func lineDistance() -> CGFloat {
        let elements = canvas.accessibilityChildren() as? [NSAccessibilityElement] ?? []
        return abs(elements[1].accessibilityFrame().midY-elements[0].accessibilityFrame().midY)
    }
    audio.seek(0.25)
    canvas.configure(interlude,revision:5,status:"",audio:audio,reduced:false,contrast:false)
    let normalDistance = lineDistance()
    audio.seek(4)
    canvas.configure(interlude,revision:5,status:"",audio:audio,reduced:false,contrast:false)
    try check(lineDistance() > normalDistance+80)
    let content = canvas.layer!.sublayers!.first!.sublayers!.first!
    let dots = content.sublayers!.first!
    try check(!dots.isHidden)
    let lyricLayers = content.sublayers!.filter { $0 !== dots }.sorted { $0.frame.minY < $1.frame.minY }
    func inkBounds(_ text:String,layer:CALayer) -> CGRect {
        let shaped = LyricsTypesetter.shape(text,words:[],size:LyricsTimeline.fontSize,width:canvas.bounds.width,right:false)
        let bounds = shaped.reduce(CGRect.null) { bounds,line in
            let ink = CTLineGetImageBounds(line.line,nil)
            return bounds.union(CGRect(x:line.baseline.x+ink.minX,y:line.baseline.y-ink.maxY,width:ink.width,height:ink.height))
        }
        return layer.convert(bounds,to:content)
    }
    let above = dots.frame.midY-inkBounds("Before",layer:lyricLayers[0]).maxY
    let below = inkBounds("After",layer:lyricLayers[1]).minY-dots.frame.midY
    try check(above >= 20 && below >= 20)
    let hoverPoint = lyricLayers[0].convert(CGPoint(x:20,y:10),to:canvas.layer)
    let hover = NSEvent.mouseEvent(with:.mouseMoved,location:canvas.convert(hoverPoint,to:nil),modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:0,pressure:0)!
    canvas.mouseMoved(with:hover)
    try check(imageParents(lyricLayers[0]).allSatisfy { $0.sublayers!.first!.opacity > 0.8 })
    canvas.mouseExited(with:hover)
    let idleOpacity = Float(SonoGeneratedColors.lyricDarkIdle.alphaComponent)
    try check(imageParents(lyricLayers[0]).allSatisfy { abs($0.sublayers!.first!.opacity - idleOpacity) < 0.01 })
    audio.seek(7)
    canvas.configure(interlude,revision:5,status:"",audio:audio,reduced:false,contrast:false)
    try check(abs(lineDistance()-normalDistance)<0.1 && dots.isHidden)
    let intro = try LyricsParser.parse("<tt><body><div><p begin=\"6.5s\" end=\"7.5s\">Opening line</p></div></body></tt>", format: "ttml")
    canvas.frame.size = NSSize(width: 400, height: 170)
    audio.seek(4)
    canvas.configure(intro, revision: 55, status: "", audio: audio, reduced: false, contrast: false,
                     centering: 1, centerCurrentLine: true)
    let openingLine = content.sublayers!.first { $0 !== dots }!
    try check(!dots.isHidden && dots.frame.midX == canvas.bounds.midX)
    try check(inkBounds("Opening line", layer: openingLine).minY >= dots.frame.maxY)
    // Collapsing the playback controls changes only the canvas height while
    // the opening line is displaced by the fully expanded interlude.
    canvas.frame.size.height += 80
    canvas.configure(intro, revision: 55, status: "", audio: audio, reduced: false, contrast: false,
                     centering: 1, centerCurrentLine: true)
    try check(inkBounds("Opening line", layer: openingLine).minY >= dots.frame.maxY)
    audio.seek(7)
    canvas.configure(intro, revision: 55, status: "", audio: audio, reduced: false, contrast: false,
                     centering: 1, centerCurrentLine: true)
    let openingInk = content.convert(inkBounds("Opening line", layer: openingLine), to: canvas.layer)
    try check(dots.isHidden && abs(openingInk.midY - canvas.bounds.midY) < 0.1)
    canvas.frame.size = NSSize(width: 400, height: 600)
    let clickable = try LyricsParser.parse("<tt><body><div><p begin=\"0s\" end=\"2s\">First line</p><p begin=\"2s\" end=\"4s\">Second line</p><p begin=\"4s\" end=\"7.5s\">Third line</p></div></body></tt>",format:"ttml")
    audio.setPlaying(false); audio.seek(0.5)
    canvas.configure(clickable,revision:6,status:"",audio:audio,reduced:false,contrast:false)
    let clickRows = content.sublayers!.filter { $0 !== dots }.sorted { $0.frame.minY < $1.frame.minY }
    func center(_ layer:CALayer) -> CGFloat { layer.convert(layer.bounds,to:canvas.layer).midY }
    func click(_ layer:CALayer) {
        let point = layer.convert(CGPoint(x:20,y:10),to:canvas.layer)
        let event = NSEvent.mouseEvent(with:.leftMouseDown,location:canvas.convert(point,to:nil),modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
        canvas.mouseDown(with:event)
    }
    let beforeClick = center(clickRows[2])
    click(clickRows[2])
    try check(abs(audio.preciseTime()-4)<0.1 && abs(center(clickRows[2])-beforeClick)<0.1)
    canvas.configure(clickable,revision:6,status:"",audio:audio,reduced:false,contrast:false)
    try check(abs(center(clickRows[2])-beforeClick)<0.1)
    // A second click before settling must also preserve the current geometry.
    let beforeRetarget = center(clickRows[1])
    click(clickRows[1])
    try check(abs(audio.preciseTime()-2)<0.1 && abs(center(clickRows[1])-beforeRetarget)<0.1)
    audio.setPlaying(false); audio.seek(0.5)
    canvas.configure(clickable,revision:6,status:"",audio:audio,reduced:false,contrast:false)
    try check(abs(center(clickRows[0])-canvas.bounds.midY)<0.1)
    canvas.configure(clickable,revision:6,status:"",audio:audio,reduced:true,contrast:false)
    click(clickRows[2])
    try check(abs(center(clickRows[2])-canvas.bounds.midY)<0.1)
    let result = "PASS actual canvas: seek transforms, continuous coverage, RTL, accessibility, interlude spacing/collapse and animated lyric clicks"
    try FileHandle.standardOutput.write(contentsOf: Data((result + "\n").utf8))
}

func lyricsStaticTimingTests() throws {
    let document = try LyricsParser.parse("<tt><body><div><p>Static lyrics</p><p>没有计时</p></div></body></tt>",format:"ttml")
    try check(document.lines.isEmpty && document.plain == "Static lyrics\n没有计时")
    let timed = try LyricsParser.parse("<tt><body><div><p><span begin=\"3s\" end=\"5s\">Timed child</span></p></div></body></tt>",format:"ttml")
    try check(timed.lines.first?.start == 3 && timed.lines.first?.end == 5)
    print("PASS TTML static presentation and child-derived vocal interval")
}

@MainActor func lyricsArtworkBlendTests() async throws {
    try check(LyricsLightPaletteStyle.allCases.map(\.rawValue) == ["artwork","texture"])
    for retired in ["analogous","complementary"] {
        try check((LyricsLightPaletteStyle(rawValue:retired) ?? .artwork) == .artwork)
    }
    func solid(_ value:CGFloat) -> CGImage {
        let c = CGContext(data:nil,width:128,height:128,bitsPerComponent:8,bytesPerRow:512,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(gray:value,alpha:1)); c.fill(CGRect(x:0,y:0,width:128,height:128))
        return c.makeImage()!
    }
    func pixel(_ image:CGImage,_ x:Int,_ y:Int) -> [UInt8] {
        var bytes = [UInt8](repeating:0,count:128*128*4)
        bytes.withUnsafeMutableBytes { b in
            let c = CGContext(data:b.baseAddress,width:128,height:128,bitsPerComponent:8,bytesPerRow:512,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.draw(image,in:CGRect(x:0,y:0,width:128,height:128))
        }
        let i = (y*128+x)*4; return Array(bytes[i..<i+4])
    }
    let preferredMode = LyricsPageMode.standard
    try check(preferredMode.displayed(narrow: true) == .classic)
    try check(preferredMode.displayed(narrow: false) == .standard)
    try check(LyricsPageMode.classic.preference == .standard)
    try check(LyricsPageMode.classic.displayed(narrow: false) == .standard)
    try check(LyricsPageMode.lyrics.displayed(narrow: true) == .lyrics)
    try check(LyricsPageMode.lyrics.displayed(narrow: false) == .lyrics)
    try check(LyricsPageLayout.centeredLyricsWidth(for: 800) == 664)
    try check(LyricsPageLayout.centeredLyricsWidth(for: 1400) == 800)
    try check(LyricsPageMode.selectable == [.standard, .lyrics])
    let compactMetadata = LyricsPageLayout.metadataSizes
    try check(compactMetadata.title == 32 && compactMetadata.artist == 20)
    let compactMetadataHeight = LyricsPageLayout.metadataLineHeight(size: compactMetadata.title, weight: SonoDesktopTokens.FontWeight.semibold)
        + LyricsPageLayout.metadataLineHeight(size: compactMetadata.artist) + SonoDesktopTokens.Spacing.s4
    let compactClassic = LyricsPageLayout(size: CGSize(width: 800, height: 650), fill: true, layoutProgress: 1)
    try check(compactClassic.artwork.width == compactClassic.artwork.height)
    try check(compactClassic.artwork.midX == 400)
    let availableLyricsHeight = 650 - compactClassic.textTop - compactMetadataHeight - LyricsDockMetrics.expandedProgressTop
    try check(availableLyricsHeight + 0.001 >= LyricsTimeline.compactViewportHeight)
    let wideClassic = LyricsPageLayout(size: CGSize(width: 1440, height: 650), fill: true, layoutProgress: 1)
    try check(wideClassic.artwork.size == compactClassic.artwork.size && wideClassic.artwork.midX == 720)
    let artist = VerticalMetadataText.normalize("  譚詠麟 / 陳慧嫻 / 周慧敏 / 回春丹")
    try check(artist == "譚詠麟 / 陳慧嫻 / 周慧敏 / 回春丹")
    let expandedInset = LyricsDockMetrics.metadataBottomInset(collapseProgress: 0)
    let collapsedInset = LyricsDockMetrics.metadataBottomInset(collapseProgress: 1)
    let halfwayInset = LyricsDockMetrics.metadataBottomInset(collapseProgress: 0.5)
    try check(expandedInset == 89 && collapsedInset == 44 && halfwayInset == 66.5)
    let metadataBudget = VerticalSongMetadata.textBudget(height: 450, hasArtist: true, hasAlbum: true, dot: 2.56)
    try check(abs(metadataBudget + 24 + 24 + 2.56 - 450) < 0.01)
    let minimum = LyricsPageLayout(size:CGSize(width:800,height:650))
    try check(LyricsPageLayout.contentInset == 68)
    try check(abs(minimum.textLeft - 603.2) < 0.001 && minimum.textLeft + minimum.textWidth == 732)
    try check(minimum.artwork == CGRect(x:0,y:0,width:650,height:650))
    let queueOpen = LyricsPageLayout(size:CGSize(width:800,height:1050),contentTop:75,queueProgress:1)
    try check(queueOpen.textLeft == 68 && queueOpen.textWidth == 664)
    try check(queueOpen.queueHeight == 630 && queueOpen.artwork.minY == 75)
    try check(queueOpen.artwork.maxY + 16 == 1050 - LyricsDockMetrics.expandedProgressTop - 630)
    let intermediate = LyricsPageLayout(size: CGSize(width: 1120, height: 700))
    try check(intermediate.artwork == CGRect(x: 0, y: 0, width: 700, height: 700))
    try check(abs(intermediate.textLeft - 649.6) < 0.01)
    try check(intermediate.textLeft + intermediate.textWidth == 1052)
    let reference = LyricsPageLayout(size: CGSize(width: 1440, height: 900))
    try check(reference.artwork == CGRect(x: 0, y: 0, width: 900, height: 900))
    try check(abs(reference.textLeft - 835.2) < 0.01)
    try check(reference.textLeft + reference.textWidth == 1372)
    let squeezed = LyricsPageLayout(size: CGSize(width: 1200, height: 900))
    try check(squeezed.standardCoverInset == reference.standardCoverInset && squeezed.textLeft == reference.textLeft)
    try check(abs(reference.textWidth - squeezed.textWidth - 240) < 0.001)
    var metadataVisible = false
    for (height, expected) in [(650,false),(689,false),(690,true),(700,true),(685,true),(682,false),(685,false),(650,false)] {
        metadataVisible = LyricsPageLayout.showsBottomMetadata(height: CGFloat(height), previouslyVisible: metadataVisible)
        try check(metadataVisible == expected)
    }
    let columnTextLeft: CGFloat = 660
    for available in 259...277 {
        let width = columnTextLeft + LyricsPageLayout.contentInset + CGFloat(available)
        let state = LyricsPageLayout.resizePresentation(size: CGSize(width: width, height: 750), textLeft: columnTextLeft)
        try check(state.text == (available >= 268 ? .column : .bottom))
    }
    let heights: [CGFloat] = [650, 725, 800, 840, 1047]
    for height in heights + heights.reversed() {
        let state = LyricsPageLayout.resizePresentation(size: CGSize(width: 800, height: height), textLeft: 660)
        try check(state.text == .bottom)
        let side = min(800, height)
        try check(LyricsPageLayout.centeredCover(in: CGSize(width: 800, height: height)) == CGRect(x: (800 - side) / 2, y: 0, width: side, height: side))
    }
    let justBeforePortrait = LyricsPageLayout(size: CGSize(width: 800, height: 839), contentTop: 75)
    try check(!justBeforePortrait.stacked && justBeforePortrait.textTop == 75)
    let filledPortrait = LyricsPageLayout(size: CGSize(width: 800, height: 840), contentTop: 75, fill: true)
    try check(filledPortrait.stacked && filledPortrait.artwork.width == 800 && filledPortrait.artwork.height <= 560)
    try check(filledPortrait.textTop == filledPortrait.artwork.maxY + 32)
    for progress in [CGFloat(0), 0.25, 0.5, 0.75, 1] {
        let resizing = LyricsPageLayout(size: CGSize(width: 800, height: 1012),
                                        contentTop: 75, fill: true, layoutProgress: progress)
        try check(resizing.artwork.origin == .zero && resizing.artwork.width == 800)
    }
    let midpoint = LyricsPageLayout(size: CGSize(width: 800, height: 840), contentTop: 75, layoutProgress: 0.5)
    let squarePortrait = LyricsPageLayout(size: CGSize(width: 800, height: 840), contentTop: 75)
    try check(midpoint.textTop == (75 + squarePortrait.textTop) / 2 && midpoint.textCentering == 0.5)
    try check(midpoint.textLeft + midpoint.textWidth == 732)
    try check(midpoint.textLeft < justBeforePortrait.textLeft && midpoint.textLeft > filledPortrait.textLeft)
    let queueMidpoint = LyricsPageLayout(size: CGSize(width: 800, height: 1050), contentTop: 75, queueProgress: 0.5)
    try check(queueMidpoint.coverRadius == 5 && queueOpen.coverRadius == 10)
    try check(queueMidpoint.artwork.width > queueOpen.artwork.width && queueMidpoint.artwork.width < 1050)
    try check(LyricsPageLayout(size: CGSize(width: 800, height: 650), queueProgress: 1).coverRadius == 0)
    let portraitEdges = LyricsArtworkProcessor.mask(side: 128, edges: .portrait)
    try check(pixel(portraitEdges, 64, 0)[3] == 255 && pixel(portraitEdges, 64, 127)[3] < 4)
    try check(pixel(portraitEdges, 0, 64)[3] < 4 && pixel(portraitEdges, 127, 64)[3] < 4)
    let changingEdges = LyricsCoverFeather(landscape: .standard, portrait: .portrait, layoutProgress: 0.5, reveal: 0)
    try check(changingEdges.strengths == SIMD4(0.5, 1, 0.5, 1))
    func movingEdgeWidth(_ progress: CGFloat) -> CGFloat {
        LyricsCoverFeather(landscape: .standard, portrait: .portrait, layoutProgress: progress, reveal: 0).movingEdgeWidth
    }
    try check(movingEdgeWidth(0) == 0 && movingEdgeWidth(1) == 0)
    try check(movingEdgeWidth(0.01) > 0 && movingEdgeWidth(0.99) > 0)
    try check(movingEdgeWidth(0.08) < movingEdgeWidth(0.5))
    try check(abs(movingEdgeWidth(0.08) - movingEdgeWidth(0.92)) < 0.0001)
    let revealed = LyricsCoverFeather(landscape: .standard, portrait: .portrait, layoutProgress: 1, reveal: 1)
    try check(revealed.strengths == .zero)
    try check(LyricsPageLayout(size: CGSize(width: 800, height: 801), stacked: true).stacked)
    try check(!LyricsPageLayout(size: CGSize(width: 800, height: 800), stacked: true).stacked)
    let topOnly = LyricsArtworkProcessor.mask(side: 128, edges: .top)
    try check(pixel(topOnly, 64, 0)[3] < 4 && pixel(topOnly, 64, 127)[3] == 255)
    try check(pixel(topOnly, 0, 64)[3] == 255 && pixel(topOnly, 127, 64)[3] == 255)
    let compactLandscape = LyricsPageLayout(size: CGSize(width: 1440, height: 900))
    try check(abs(compactLandscape.standardCoverInset - 50.4) < 0.001)
    try check(abs(compactLandscape.textLeft - (compactLandscape.artwork.maxX - 2 * compactLandscape.standardCoverInset) - 36) < 0.001)
    let referenceLandscape = LyricsPageLayout(size: CGSize(width: 1513, height: 840))
    try check(referenceLandscape.standardCoverInset == 0)
    let widePage = LyricsPageLayout(size:CGSize(width:1430,height:650))
    try check(!widePage.stacked && widePage.artwork == CGRect(x:0,y:0,width:650,height:650))
    let tallPage = LyricsPageLayout(size:CGSize(width:800,height:1050))
    try check(tallPage.stacked && tallPage.artwork == CGRect(x:50,y:0,width:700,height:700))
    try check(LyricsPageLayout(size:CGSize(width:800,height:960)).stacked)
    try check(LyricsPageLayout(size:CGSize(width:800,height:1400)).artwork.minX == 24)
    let centeredRows = LyricsTypesetter.shape("A centered lyric with several words",words:[],size:24,width:110,right:true,centered:true)
    try check(centeredRows.count > 1)
    for row in centeredRows {
        let width = CGFloat(CTLineGetTypographicBounds(row.line,nil,nil,nil))
        try check(abs(row.baseline.x - max(0,110-width)/2) < 0.01)
    }
    let feather = LyricsArtworkProcessor.mask(side:128,featherLeft:true)
    let existing = LyricsArtworkProcessor.mask(side:128)
    try check(pixel(feather,12,64) == pixel(feather,115,64))
    try check(pixel(feather,115,64) == pixel(existing,115,64))
    try check(pixel(feather,12,64)[3] < pixel(existing,12,64)[3])
    try lyricsArtworkBorderTests(pixel:pixel)
    var motionSamples: [LyricsArtworkAnalysis] = []
    if let root = ProcessInfo.processInfo.environment["SONO_LYRICS_SAMPLES"] {
        for name in ["yellow","roses","shede","insomnia"] {
            guard let image = NSImage(contentsOfFile:root+"/"+name+".jpg")?.cgImage(forProposedRect:nil,context:nil,hints:nil) else {
                print("SKIP missing lyrics artwork sample", name)
                continue
            }
            let analysis = try LyricsArtworkProcessor.analyze(image)
            let profile = analysis.profile
            if profile.light == 1 { motionSamples.append(analysis) }
            print("SAMPLE",name,profile.light,profile.median,profile.base)
            if name == "yellow" { let c = LyricsColor.lab(profile.base); try check(sqrt(c.y*c.y+c.z*c.z) > 0.14) }
            if name == "roses" || name == "shede" {
                let c = LyricsColor.lab(profile.base)
                try check(hypot(c.y,c.z) < 0.04)
                try check(analysis.background.width == 6 && analysis.textureArtwork != nil)
            }
            try check(profile.light == (name == "insomnia" ? 0 : 1))
        }
    }
    var referenceCovers: [LyricsArtworkAnalysis] = []
    if let root = ProcessInfo.processInfo.environment["SONO_LYRICS_REFERENCE_COVERS"] {
        for name in ["cover-1", "cover-3"] {
            guard let image = NSImage(contentsOfFile:root+"/"+name+".png")?.cgImage(forProposedRect:nil,context:nil,hints:nil) else {
                print("SKIP missing lyrics reference cover", name)
                continue
            }
            let cropped = image.cropping(to: LyricsArtworkBorderDetector.contentRect(in: image))!
            let analysis = try LyricsArtworkProcessor.analyze(cropped)
            let repeatAnalysis = try LyricsArtworkProcessor.analyze(cropped)
            print("REFERENCE", name, analysis.profile.light, analysis.profile.median, LyricsColor.lab(analysis.profile.base))
            try check(analysis.profile.light == 1 && analysis.profile.light == repeatAnalysis.profile.light)
            try check(analysis.profile.base == repeatAnalysis.profile.base)
            let resampled = CGContext(data:nil,width:192,height:192,bitsPerComponent:8,bytesPerRow:768,
                                      space:CGColorSpace(name:CGColorSpace.sRGB)!,
                                      bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
            resampled.interpolationQuality = .high
            resampled.draw(cropped,in:CGRect(x:0,y:0,width:192,height:192))
            let jpeg = NSBitmapImageRep(cgImage:resampled.makeImage()!)
                .representation(using:.jpeg,properties:[.compressionFactor:0.82])!
            let compressed = NSBitmapImageRep(data:jpeg)!.cgImage!
            try check(try LyricsArtworkProcessor.analyze(compressed).profile.light == 1)

            let small = analysis.thumbnail
            let context = CGContext(data:nil,width:128,height:128,bitsPerComponent:8,bytesPerRow:512,
                                    space:CGColorSpace(name:CGColorSpace.sRGB)!,
                                    bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
            let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
            for offset: Float in [-0.01, 0.01] {
                context.clear(CGRect(x:0,y:0,width:128,height:128))
                context.draw(small,in:CGRect(x:0,y:0,width:128,height:128))
                for i in stride(from:0,to:128*128*4,by:4) where bytes[i+3] > 0 {
                    let alpha = Float(bytes[i+3])
                    var lab = LyricsColor.lab(SIMD3(Float(bytes[i]),Float(bytes[i+1]),Float(bytes[i+2]))/alpha)
                    lab.x = min(1, max(0, lab.x+offset))
                    let rgb = LyricsColor.gamutRGB(lab)
                    for channel in 0..<3 {
                        bytes[i+channel] = UInt8(min(alpha, max(0, (rgb[channel]*alpha).rounded())))
                    }
                }
                let changed = try LyricsArtworkProcessor.analyze(context.makeImage()!)
                try check(changed.profile.light == 1)
                try check(abs(LyricsColor.lab(changed.profile.base).x - LyricsColor.lab(analysis.profile.base).x) < 0.03)
            }
            referenceCovers.append(analysis)
        }
    } else { print("SKIP optional lyrics reference covers (SONO_LYRICS_REFERENCE_COVERS)") }
    let white = solid(1), black = solid(0)
    let result = try LyricsArtworkProcessor.prepare(white)
    try check(pixel(result.image,40,64) == [255,255,255,255])
    try check(pixel(result.image,127,64)[3] == 0)
    let edge = pixel(result.image,100,64)
    try check(edge[0] <= edge[3] && edge[0] > 0) // Valid premultiplied, softly toned edge.
    let whiteAnalysis = try LyricsArtworkProcessor.analyze(white)
    let portraitSource = solid(0.2)
    let portrait = try LyricsArtworkProcessor.prepare(portraitSource,analysis:whiteAnalysis).image
    let alphas = (100...127).map { pixel(portrait,$0,64)[3] }
    try check(alphas[2] >= 242 && alphas[8] >= 180 && alphas[14] >= 95)
    try check(alphas.last == 0 && zip(alphas,alphas.dropFirst()).allSatisfy { $0.0 >= $0.1 && Int($0.0)-Int($0.1) <= 18 })
    try check(pixel(portrait,97,64) == pixel(portraitSource,97,64))
    try check(pixel(portrait,40,0)[3] == 0 && pixel(portrait,40,127)[3] == 0)
    let whiteProfile = whiteAnalysis.profile
    try check(whiteAnalysis.background.width == 6 && whiteAnalysis.textureArtwork != nil)
    let blackAnalysis = try LyricsArtworkProcessor.analyze(black)
    let blackProfile = blackAnalysis.profile
    try check(whiteAnalysis.flow == LyricsArtworkProcessor.analyze(white).flow)
    try check(whiteAnalysis.flow != blackAnalysis.flow)
    try check(whiteProfile.bright > 0.99 && blackProfile.bright == 0)
    try check(whiteProfile.light == 1 && blackProfile.light == 0)
    try check(whiteProfile.tintAmount == 0 && blackProfile.tintAmount == 0)
    let c = CGContext(data:nil,width:128,height:128,bitsPerComponent:8,bytesPerRow:512,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setFillColor(CGColor(red:1,green:0.8,blue:0,alpha:1)); c.fill(CGRect(x:0,y:0,width:128,height:128))
    let yellow = c.makeImage()!, yellowAnalysis = try LyricsArtworkProcessor.analyze(yellow)
    try check(yellowAnalysis.profile.saturation < 1.1 && yellowAnalysis.profile.tintAmount > 0)
    try check(yellowAnalysis.profile.light == 1)
    try check(LyricsColor.luminance(whiteProfile.base) >= 0.82)
    for color in [yellowAnalysis.profile.base] {
        let y = LyricsColor.luminance(color)
        try check(y >= 0.359 && y <= 0.721)
        let secondary = SIMD3<Float>(37/255,43/255,52/255)
        try check((y+0.05)/(LyricsColor.luminance(secondary)+0.05) >= 4.5)
    }
    c.setFillColor(CGColor(red:0.05,green:0.05,blue:0.5,alpha:1)); c.fill(CGRect(x:0,y:0,width:128,height:128))
    try check(try LyricsArtworkProcessor.analyze(c.makeImage()!).profile.light == 0)
    c.setFillColor(CGColor(gray:1,alpha:1)); c.fill(CGRect(x:0,y:0,width:128,height:128))
    c.setFillColor(CGColor(gray:0,alpha:1)); c.fill(CGRect(x:40,y:32,width:48,height:64))
    let monochrome = try LyricsArtworkProcessor.analyze(c.makeImage()!)
    try check(monochrome.profile.light == 1)
    try check(monochrome.background.width == 6)
    c.clear(CGRect(x:0,y:0,width:128,height:128))
    try check(try LyricsArtworkProcessor.analyze(c.makeImage()!).profile.light == 0)
    let whole = CGRect(x:0,y:0,width:128,height:128)
    let blackInk = CGColor(gray:0.02,alpha:1)
    let blueInk = CGColor(red:0.22,green:0.67,blue:0.91,alpha:1)
    let grayInk = CGColor(red:0.83,green:0.84,blue:0.89,alpha:1)
    let redInk = CGColor(red:0.92,green:0.08,blue:0.18,alpha:1)
    for (base, accent, expected) in [(blueInk, blackInk, Float(1)), (blackInk, blueInk, 0),
                                     (blackInk, CGColor(gray:1,alpha:1), 0),
                                     (CGColor(gray:1,alpha:1), blueInk, 1), (grayInk, redInk, 1)] {
        c.setFillColor(base); c.fill(whole)
        c.setFillColor(accent)
        c.fillEllipse(in:CGRect(x:36,y:32,width:32,height:32))
        c.fill(CGRect(x:24,y:88,width:68,height:10))
        let analysis = try LyricsArtworkProcessor.analyze(c.makeImage()!)
        try check(analysis.profile.light == expected)
        if expected == 1 {
            try check(analysis.background.width == 6 && analysis.textureArtwork != nil)
            motionSamples.append(analysis)
        }
    }
    // Pale single-color covers must retain a visible moving tonal field.
    for color in [CGColor(gray:0.88,alpha:1),
                  CGColor(red:0.97,green:0.82,blue:0.88,alpha:1),
                  CGColor(red:0.70,green:0.85,blue:0.96,alpha:1),
                  CGColor(red:0.98,green:0.92,blue:0.68,alpha:1)] {
        c.setFillColor(color); c.fill(whole)
        let analysis = try LyricsArtworkProcessor.analyze(c.makeImage()!)
        try check(analysis.profile.light == 1)
        motionSamples.append(analysis)
    }
    var pigmentPair: [LyricsArtworkAnalysis] = []
    for accent in [redInk,blueInk] {
        c.setFillColor(CGColor(gray:0.9,alpha:1)); c.fill(whole)
        c.setFillColor(accent); c.fill(CGRect(x:32,y:32,width:64,height:64))
        pigmentPair.append(try LyricsArtworkProcessor.analyze(c.makeImage()!))
    }
    try check(pigmentPair[0].profile.base == pigmentPair[1].profile.base)
    var flatProfile = LyricsArtworkProfile()
    flatProfile.light = 1
    let flatBitmap = solid(0.5)
    let flatPixel = pixel(flatBitmap,0,0)
    flatProfile.base = SIMD3(Float(flatPixel[0]),Float(flatPixel[1]),Float(flatPixel[2]))/255
    let flatInput = LyricsArtworkAnalysis(thumbnail: flatBitmap, profile: flatProfile)
    try verifyLightBackdrop(referenceCovers + motionSamples + [whiteAnalysis,yellowAnalysis,monochrome],
                            flatInput: flatInput, pigmentPair: pigmentPair, compareReferenceCovers: referenceCovers.count == 2)
    let yellowResult = try LyricsArtworkProcessor.prepare(yellow,analysis:yellowAnalysis)
    try check(pixel(yellowResult.image,40,64) == pixel(yellow,40,64))
    let root = try temporaryDirectory()
    let a = root.appendingPathComponent("white.png"), b = root.appendingPathComponent("black.png")
    try NSBitmapImageRep(cgImage:white).representation(using:.png,properties:[:])!.write(to:a)
    try NSBitmapImageRep(cgImage:black).representation(using:.png,properties:[:])!.write(to:b)
    let model = LyricsArtworkModel(); defer { model.stop() }
    model.load(a); model.load(b)
    let deadline = Date().addingTimeInterval(10)
    while model.result == nil && Date() < deadline { try await Task.sleep(for:.milliseconds(20)) }
    try check(model.result != nil)
    try await Task.sleep(for:.milliseconds(100))
    try check(pixel(model.result!.image,40,64)[0] == 0)
    let last = model.result?.image
    model.load(root.appendingPathComponent("missing-cover.png"))
    try await waitUntil { model.result != nil && model.result?.image !== last }
    print("PASS lyrics artwork: feathering, stale load cancellation and missing cover fallback")
}

private func lyricsArtworkBorderTests(pixel: (CGImage, Int, Int) -> [UInt8]) throws {
    let portrait = CGRect(x:0,y:0,width:440,height:620)
    let crop = LyricsArtworkProcessor.coverSquare(in:portrait)
    try check(crop == CGRect(x:0,y:18,width:440,height:440))
    let nearSquare = CGRect(x:0,y:0,width:471,height:480)
    try check(LyricsArtworkProcessor.coverSquare(in:nearSquare) == CGRect(x:0,y:0,width:471,height:471))
    let landscape = CGRect(x:0,y:0,width:480,height:471)
    try check(LyricsArtworkProcessor.coverSquare(in:landscape) == CGRect(x:4,y:0,width:471,height:471))
    let square = CGRect(x:0,y:0,width:440,height:440)
    try check(LyricsArtworkProcessor.coverSquare(in:square) == square)
    let colorSpace = CGColorSpace(name:CGColorSpace.sRGB)!
    let format = CGImageAlphaInfo.premultipliedLast.rawValue
    let marked = CGContext(data:nil,width:440,height:620,bitsPerComponent:8,bytesPerRow:0,space:colorSpace,bitmapInfo:format)!
    marked.setFillColor(CGColor(red:0,green:0,blue:1,alpha:1))
    marked.fill(portrait)
    marked.setFillColor(CGColor(red:1,green:0,blue:0,alpha:1))
    marked.fill(CGRect(x:0,y:556,width:440,height:64))
    let cropped = marked.makeImage()!.cropping(to:crop)!
    let top = pixel(cropped,64,5)
    let bottom = pixel(cropped,64,120)
    try check(top[0] > top[2] && bottom[2] > bottom[0])
    let size = 240
    func cover(_ paint: (CGContext) -> Void) -> CGImage {
        let canvas = CGContext(data:nil,width:size,height:size,bitsPerComponent:8,bytesPerRow:size*4,
                               space:CGColorSpace(name:CGColorSpace.sRGB)!,
                               bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        paint(canvas)
        return canvas.makeImage()!
    }
    func fill(_ canvas: CGContext, _ color: CGColor, _ rect: CGRect) {
        canvas.setFillColor(color)
        canvas.fill(rect)
    }
    let whole = CGRect(x:0,y:0,width:size,height:size)
    let blue = CGColor(red:0.12,green:0.36,blue:0.75,alpha:1)
    let white = CGColor(gray:0.95,alpha:1), black = CGColor(gray:0.02,alpha:1)
    let subject = CGRect(x:30,y:36,width:190,height:180)
    let nested = cover {
        fill($0,black,whole)
        fill($0,CGColor(gray:0.62,alpha:1),CGRect(x:20,y:0,width:210,height:size))
        fill($0,white,CGRect(x:22,y:0,width:206,height:size))
        fill($0,blue,subject)
    }
    try check(LyricsArtworkBorderDetector.contentRect(in:nested) == CGRect(x:30,y:24,width:190,height:180))
    // A gray JPEG matte can end in several blended columns. A sharp edge and
    // a printed black keyline beside the same matte must retain their first pixel.
    let matte = CGColor(gray:0.76,alpha:1)
    for (steps, expectedX) in [([0.64, 0.49, 0.39], 23), ([], 20), ([0.0], 20)] {
        let image = cover { canvas in
            fill(canvas,CGColor(gray:0.33,alpha:1),whole)
            fill(canvas,matte,CGRect(x:0,y:0,width:20,height:size))
            for (offset, level) in steps.enumerated() {
                fill(canvas,CGColor(gray:level,alpha:1),CGRect(x:20+offset,y:0,width:1,height:size))
            }
        }
        try check(LyricsArtworkBorderDetector.contentRect(in:image) == CGRect(x:expectedX,y:0,width:size-expectedX,height:size))
    }
    let letterbox = cover {
        fill($0,white,whole)
        fill($0,blue,CGRect(x:0,y:42,width:231,height:153))
    }
    try check(LyricsArtworkBorderDetector.contentRect(in:letterbox) == CGRect(x:0,y:45,width:231,height:153))
    for background in [white,black,blue] {
        let portrait = cover {
            fill($0,background,whole)
            fill($0,CGColor(red:0.8,green:0.2,blue:0.3,alpha:1),CGRect(x:92,y:75,width:56,height:110))
        }
        try check(LyricsArtworkBorderDetector.contentRect(in:portrait) == whole)
    }
    let printedFrame = cover {
        fill($0,white,whole)
        fill($0,blue,CGRect(x:20,y:0,width:200,height:size))
        fill($0,black,CGRect(x:6,y:174,width:5,height:12))
    }
    try check(LyricsArtworkBorderDetector.contentRect(in:printedFrame) == CGRect(x:0,y:0,width:220,height:size))
    // Fill perpendicular corners with the crossing strip's own color.
    // The slightly noisy trailing rows exercise validation beyond flat frames.
    let frameColors = [(0.78, 0.49, 0.47), (0.71, 0.53, 0.34),
                       (0.90, 0.85, 0.78), (0.42, 0.69, 0.54)]
    for mask in 0..<16 {
        let widths = [8, 9, 10, 11].enumerated().map { index, width in
            mask & (1 << index) == 0 ? 0 : width
        }
        let framed = cover { canvas in
            fill(canvas, blue, whole)
            for (index, width) in widths.enumerated() where width > 0 {
                let (r, g, b) = frameColors[index]
                let paint = CGColor(red:r, green:g, blue:b, alpha:1)
                let noise = CGColor(red:r+0.063, green:g, blue:b, alpha:1)
                let rects = [CGRect(x:0,y:0,width:width,height:size),
                             CGRect(x:size-width,y:0,width:width,height:size),
                             CGRect(x:0,y:size-width,width:size,height:width),
                             CGRect(x:0,y:0,width:size,height:width)]
                let specks = [CGRect(x:width-1,y:15,width:1,height:2),
                              CGRect(x:size-width,y:15,width:1,height:2),
                              CGRect(x:15,y:size-width,width:2,height:1),
                              CGRect(x:15,y:width-1,width:2,height:1)]
                fill(canvas, paint, rects[index])
                fill(canvas, noise, specks[index])
            }
        }
        let expected = CGRect(x:widths[0],y:widths[2],width:size-widths[0]-widths[1],
                              height:size-widths[2]-widths[3])
        try check(LyricsArtworkBorderDetector.contentRect(in:framed) == expected)
    }
    print("PASS lyrics artwork border detection")
}

@MainActor private func verifyLightBackdrop(_ samples:[LyricsArtworkAnalysis], flatInput: LyricsArtworkAnalysis, pigmentPair: [LyricsArtworkAnalysis], compareReferenceCovers: Bool) throws {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
        throw CheckFailure.failed("Metal device unavailable")
    }

    let library = try device.makeLibrary(source:LyricsBackdropShaders.source,options:nil)
    func pipeline(_ vertex:String,_ fragment:String,_ format:MTLPixelFormat) throws -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name:vertex)
        descriptor.fragmentFunction = library.makeFunction(name:fragment)
        descriptor.colorAttachments[0].pixelFormat = format
        return try device.makeRenderPipelineState(descriptor:descriptor)
    }
    let field = try pipeline("fullscreen","flowArtwork",.rgba16Float)
    let display = try pipeline("fullscreen","displayArtwork",.bgra8Unorm)
    func texture(_ width:Int,_ height:Int,_ format:MTLPixelFormat) -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:width,height:height,mipmapped:false)
        descriptor.usage = [.renderTarget,.shaderRead,.shaderWrite]
        descriptor.storageMode = .shared
        return device.makeTexture(descriptor:descriptor)!
    }
    let blurred = texture(160,100,.rgba16Float)
    let output = texture(640,400,.bgra8Unorm)
    let texturePipelines = try LyricsTextureBackdrop.Pipelines(
        layers: pipeline("fullscreen","layerTextureArtwork",.rgba8Unorm),
        twist: pipeline("fullscreen","twistTextureArtwork",.rgba8Unorm),
        blur: pipeline("fullscreen","blurTextureArtwork",.rgba8Unorm),
        display: pipeline("fullscreen","displayTextureArtwork",.bgra8Unorm))
    let loader = MTKTextureLoader(device:device)
    func artwork(_ image: CGImage) throws -> LyricsTextureBackdrop.Artwork {
        .init(texture:try loader.newTexture(cgImage:image,options:[.SRGB:false]))
    }
    let firstCover = try artwork(pigmentPair[0].textureArtwork!.image)
    let secondCover = try artwork(pigmentPair[1].textureArtwork!.image)
    func render(_ renderer: LyricsTextureBackdrop, _ cover: LyricsTextureBackdrop.Artwork,
                into target: MTLTexture, style: LyricsTextureStyle = .web,
                elapsed: Float = 1/15, spectrum: SIMD4<Float> = .zero, dynamic: Bool = true,
                readback: Bool = true) throws -> [UInt8] {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        var uniforms = LyricsMetalBackground.Renderer.Uniforms(control:.zero,spectrum:spectrum,
            geometry:SIMD4(Float(target.width)/Float(target.height),1,0.1,0.35))
        let command = queue.makeCommandBuffer()!
        try check(renderer.encode(command,artwork:cover,style:style,
                                  size:SIMD2(target.width,target.height),elapsed:elapsed,
                                  reduced:false,dynamic:dynamic,uniforms:&uniforms,output:pass))
        command.commit()
        renderer.didSubmit()
        command.waitUntilCompleted()
        if command.status != .completed { throw CheckFailure.failed(String(describing:command.error)) }
        guard readback else { return [] }
        var bytes = [UInt8](repeating:0,count:target.width*target.height*4)
        bytes.withUnsafeMutableBytes {
            target.getBytes($0.baseAddress!,bytesPerRow:target.width*4,
                from:MTLRegionMake2D(0,0,target.width,target.height),mipmapLevel:0)
        }
        return bytes
    }
    let smallOutput = texture(320,200,.bgra8Unorm)
    let bassHit = SIMD4<Float>(0.5,0,0,0.5)
    let uniformCover = try artwork(flatInput.thumbnail)
    let uniformRenderer = LyricsTextureBackdrop(pipelines:texturePipelines)
    for _ in 0..<30 { _ = try render(uniformRenderer,uniformCover,into:smallOutput,readback:false) }
    for style in LyricsTextureStyle.allCases {
        let still = try render(uniformRenderer,uniformCover,into:smallOutput,style:style,elapsed:0)
        let beat = try render(uniformRenderer,uniformCover,into:smallOutput,style:style,elapsed:0,spectrum:bassHit)
        // Moving a uniform field cannot create a new pattern or brighten it.
        guard zip(still,beat).allSatisfy({ abs(Int($0.0)-Int($0.1)) <= 1 }) else {
            throw CheckFailure.failed("\(style.title) bass hit added a pattern to a uniform texture")
        }
    }
    let renderer = LyricsTextureBackdrop(pipelines:texturePipelines)
    for _ in 0..<25 { _ = try render(renderer,firstCover,into:smallOutput,readback:false) }
    let first = try render(renderer,firstCover,into:smallOutput,elapsed:0)
    for _ in 0..<20 { _ = try render(renderer,firstCover,into:smallOutput,readback:false) }
    let web = try render(renderer,firstCover,into:smallOutput,elapsed:0)
    try check(web != first)
    let clear = try render(renderer,firstCover,into:smallOutput,style:.clear,elapsed:0)
    for (style, baseline) in [(LyricsTextureStyle.web, web), (.clear, clear)] {
        // Freeze the ambient phase so the only source of motion is the bass hit.
        let beat = try render(renderer,firstCover,into:smallOutput,style:style,elapsed:0,spectrum:bassHit)
        let centerDifference = (50..<150).flatMap { y in (80..<240).map { x in
            let i = (y*320+x)*4
            return (0..<3).map { abs(Int(beat[i+$0])-Int(baseline[i+$0])) }.max()!
        } }.max()!
        guard centerDifference > 1 else {
            throw CheckFailure.failed("\(style.title) bass hit did not move the existing colors: center RGB delta \(centerDifference)")
        }
        try check(try render(renderer,firstCover,into:smallOutput,style:style,elapsed:0) == baseline)
    }
    print("PASS bass moves existing colors in both texture tones without adding a pattern or changing ambient phase")
    var clearChroma: Float = 0, webChroma: Float = 0
    for i in stride(from:0,to:clear.count,by:4) {
        let rgb = SIMD3(Float(clear[i+2]),Float(clear[i+1]),Float(clear[i]))/255
        let old = SIMD3(Float(web[i+2]),Float(web[i+1]),Float(web[i]))/255
        try check(LyricsArtworkProcessor.lightContrastScore(rgb) > -0.02)
        let lab = LyricsColor.lab(rgb), oldLab = LyricsColor.lab(old)
        clearChroma += hypot(lab.y,lab.z)
        webChroma += hypot(oldLab.y,oldLab.z)
    }
    try check(clearChroma > webChroma)
    print("PASS AM clear: readable dark text and retained chromatic contrast")
    let returned = try render(renderer,firstCover,into:smallOutput,elapsed:0)
    try check(returned == web)
    try check(try render(renderer,firstCover,into:smallOutput,elapsed:0.1,dynamic:false) == web)
    let staticRenderer = LyricsTextureBackdrop(pipelines:texturePipelines)
    let staticFirst = try render(staticRenderer,firstCover,into:smallOutput,dynamic:false)
    let staticSecond = try render(staticRenderer,secondCover,into:smallOutput,dynamic:false)
    try check(staticFirst != staticSecond)
    try check(try render(staticRenderer,secondCover,into:smallOutput,elapsed:0.1,dynamic:false) == staticSecond)
    try check(try render(staticRenderer,secondCover,into:smallOutput,elapsed:0.1) != staticSecond)
    let retargeted = try render(renderer,secondCover,into:smallOutput,elapsed:0)
    try check(retargeted == web)
    for _ in 0..<8 { _ = try render(renderer,secondCover,into:smallOutput,readback:false) }
    let midway = try render(renderer,secondCover,into:smallOutput,elapsed:0)
    try check(midway != web)
    let interrupted = try render(renderer,firstCover,into:smallOutput,elapsed:0)
    try check(interrupted == midway)
    print("PASS texture backdrop: ambient motion, switch phase, interrupted fade")

    if let directory = ProcessInfo.processInfo.environment["SONO_AM_REPLAY_DIRECTORY"] {
        struct Replay: Decodable {
            struct Track: Decodable { let name: String; let frames: [[[Int]]] }
            let points: [[Double]]
            let tracks: [Track]
        }
        let root = URL(fileURLWithPath:directory)
        let replay = try JSONDecoder().decode(Replay.self,from:Data(contentsOf:root.appendingPathComponent("pixel-samples.json")))
        let target = texture(640,357,.bgra8Unorm)
        for track in replay.tracks {
            let url = root.appendingPathComponent(track.name+".webp")
            guard let source = CGImageSourceCreateWithURL(url as CFURL,nil),
                  let image = CGImageSourceCreateImageAtIndex(source,0,nil) else {
                throw CheckFailure.failed("Could not read "+url.path)
            }
            let cover = try artwork(image)
            let renderer = LyricsTextureBackdrop(pipelines:texturePipelines)
            for tick in 1...180 {
                let sampling = tick == 30 || tick == 180
                let frame = try render(renderer,cover,into:target,readback:sampling)
                guard sampling else { continue }
                let clear = try render(renderer,cover,into:target,style:.clear,elapsed:0)
                let mean = stride(from:0,to:clear.count,by:4).reduce(0.0) { sum, i in
                    sum + Double(clear[i])+Double(clear[i+1])+Double(clear[i+2])
                } / Double(640*357*3)
                print("AM clear \(track.name) \(tick/15)s mean RGB \(mean)")
                let index = tick == 30 ? 0 : 1
                let samples = replay.points.map { point in
                    let x = Int(640*point[0]), y = 356-Int(357*(1-point[1]))
                    let i = (y*640+x)*4
                    return [Int(frame[i+2]),Int(frame[i+1]),Int(frame[i])]
                }
                let errors = zip(samples,track.frames[index]).flatMap { actual, expected in
                    zip(actual,expected).map { abs($0-$1) }
                }
                print("AM replay \(track.name) \(tick/15)s MAE \(Double(errors.reduce(0,+))/Double(errors.count)), max \(errors.max()!), RGB \(samples)")
            }
        }
    }
    let lut = LyricsBackdropLUT.texture(device:device)!
    let ink = SIMD3<Float>(28/255,33/255,40/255)
    let secondary = LyricsColor.luminance(SIMD3<Float>(37/255,43/255,52/255))
    var referenceLevels: [Float] = []
    var referenceChroma: [Float] = []
    var motionFailures: [String] = []
    var pigmentFrames: [[SIMD3<Float>]] = []
    for (sampleIndex,sample) in (samples + pigmentPair + [flatInput]).enumerated() {
        let checkingSeams = sampleIndex == samples.count + pigmentPair.count
        let base = LyricsColor.lab(sample.profile.base)
        let baseChroma = SIMD2(base.y,base.z)
        let source = try MTKTextureLoader(device:device).newTexture(cgImage:sample.background,options:[.SRGB:false])
        var frames:[[SIMD3<Float>]] = []
        var pigmentPeak: Float = 0
        var leftFrames:[[SIMD3<Float>]] = [], rightFrames:[[SIMD3<Float>]] = []
        // Same geometry/time isolates music response; later phase checks ordinary flow.
        let poses: [(Float, Float)] = checkingSeams ? [(0,0),(64,1)] :
            [(0,0),(0,0.25),(0,0.5),(8,0),(8,0.5),(20,1),(37,1),(64,1),(88,1),(20,0),(0,0),(0,0),(0,0),(8,0),(0,0)]
        for (poseIndex,pose) in poses.enumerated() {
            let (phase,pulse) = pose
            var uniforms = LyricsMetalBackground.Renderer.Uniforms(
                control:SIMD4(phase,1,(sin(phase/3.5)+1)/2,1),
                spectrum:SIMD4(repeating:pulse),geometry:SIMD4(1.6,1,0.1,0.35),
                artwork:SIMD4(0.4875,0.78,0.095,0.08),
                appearance:SIMD4(sample.profile.base,1))
            if poseIndex >= 12 {
                uniforms.flow = sample.flow
            } else if poseIndex >= 10 {
                uniforms.flow = poseIndex == 10 ? SIMD4(1.2,-2.4,0.8,-0.08) : SIMD4(-2.1,1.4,-1.1,0.1)
            }
            let command = queue.makeCommandBuffer()!
            func pass(_ texture:MTLTexture) -> MTLRenderPassDescriptor {
                let result = MTLRenderPassDescriptor()
                result.colorAttachments[0].texture = texture
                result.colorAttachments[0].loadAction = .clear
                result.colorAttachments[0].storeAction = .store
                let base = sample.profile.base
                result.colorAttachments[0].clearColor = MTLClearColor(red:Double(base.x),green:Double(base.y),blue:Double(base.z),alpha:1)
                return result
            }
            let first = command.makeRenderCommandEncoder(descriptor:pass(blurred))!
            first.setRenderPipelineState(field)
            first.setFragmentTexture(source,index:0)
            first.setVertexBytes(&uniforms,length:MemoryLayout.size(ofValue:uniforms),index:0)
            first.setFragmentBytes(&uniforms,length:MemoryLayout.size(ofValue:uniforms),index:0)
            first.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
            first.endEncoding()
            let final = command.makeRenderCommandEncoder(descriptor:pass(output))!
            final.setRenderPipelineState(display)
            final.setVertexBytes(&uniforms,length:MemoryLayout.size(ofValue:uniforms),index:1)
            final.setFragmentBytes(&uniforms,length:MemoryLayout.size(ofValue:uniforms),index:0)
            final.setFragmentTexture(blurred,index:0)
            final.setFragmentTexture(lut,index:1)
            final.setFragmentTexture(blurred,index:2)
            final.setFragmentTexture(blurred,index:3)
            final.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
            final.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            try check(command.status == .completed)
            var bytes = [UInt8](repeating:0,count:640*400*4)
            bytes.withUnsafeMutableBytes { output.getBytes($0.baseAddress!,bytesPerRow:640*4,from:MTLRegionMake2D(0,0,640,400),mipmapLevel:0) }
            var colors: [SIMD3<Float>] = []
            var leftColors: [SIMD3<Float>] = [], rightColors: [SIMD3<Float>] = []
            for y in stride(from:8,to:400,by:8) { for x in stride(from:8,to:640,by:8) {
                let i = (y*640+x)*4
                let rgb = SIMD3(Float(bytes[i+2]),Float(bytes[i+1]),Float(bytes[i]))/255
                let lab = LyricsColor.lab(rgb)
                if x < 250 && (y < 40 || y > 350) { leftColors.append(lab) }
                if x > 352 { rightColors.append(lab) }
                for neighbor in [i-4, i-640*4] {
                    let adjacent = SIMD3(Float(bytes[neighbor+2]),Float(bytes[neighbor+1]),Float(bytes[neighbor]))/255
                    if simd_distance(rgb,adjacent) >= 0.035 {
                        throw CheckFailure.failed("Gradient jump at \(x),\(y), phase \(phase), pulse \(pulse): \(rgb) to \(adjacent)")
                    }
                }
                if x >= 352 && x < 616 && y >= 40 && y < 360 {
                    if compareReferenceCovers && sampleIndex < 2 {
                        referenceLevels.append(lab.x)
                        referenceChroma.append(lab.z)
                    }
                    let luminance = LyricsColor.luminance(rgb)
                    let effectiveInk = LyricsColor.luminance(ink*0.90+rgb*0.10)
                    if (luminance+0.05)/(max(effectiveInk,secondary)+0.05) < 4.5 { throw CheckFailure.failed("Contrast sample \(sampleIndex) at \(x),\(y): \(rgb)") }
                }
                // Exclude the opaque cover center; the shader still renders the feathered edges.
                if !checkingSeams && x < 240 && y > 90 && y < 298 { continue }
                colors.append(lab)
            } }
            if simd_length(baseChroma) < 0.025 {
                // Local cover pigments remain visible while most of the field stays neutral.
                let distances = rightColors.map { simd_distance(SIMD2($0.y,$0.z),baseChroma) }.sorted()
                try check(distances[distances.count/2] < 0.045)
                try check(distances[distances.count*95/100] < 0.085)
                pigmentPeak = max(pigmentPeak, distances[distances.count*95/100])
            }
            if !checkingSeams && sample.profile.tintAmount == 0 && simd_length(baseChroma) < 0.0001 {
                try check(rightColors.allSatisfy { hypot($0.y,$0.z) < 0.003 })
            }
            frames.append(colors)
            leftFrames.append(leftColors); rightFrames.append(rightColors)
        }
        if !checkingSeams {
            // Identical palette and silent audio, distinct cover flow parameters.
            let differences = zip(frames[10],frames[11]).map { simd_distance($0,$1) }.sorted()
            try check(differences[differences.count*9/10] > 0.015)
            // Same cover, frozen song position and zero spectrum: ambient motion continues.
            let ambient = zip(frames[12],frames[13]).map { simd_distance($0,$1) }.sorted()
            try check(ambient[ambient.count*9/10] > 0.01)
            try check(frames[12] == frames[14])
        }
        if !checkingSeams && simd_length(baseChroma) < 0.025 && sample.profile.tintAmount > 0.01 {
            print("PIGMENT PEAK",sampleIndex,pigmentPeak)
            try check(pigmentPeak > 0.018)
        }
        if checkingSeams {
            for frame in frames {
                // A constant field must stay constant across the cover,
                // lyrics and dock boundaries, including under music warp.
                let levels = frame.map(\.x)
                try check(levels.max()!-levels.min()! < 0.005)
            }
            continue
        }
        for (index,region) in [leftFrames,rightFrames].enumerated() {
            func change(_ a: Int, _ b: Int) -> Float {
                let changes = zip(region[a],region[b]).map { simd_distance($0,$1) }.sorted()
                return changes[changes.count*9/10]
            }
            let music = max(change(0,2),change(3,4))
            let flow = max(change(0,3),change(0,9))
            if music <= 0.01 || flow <= 0.01 {
                throw CheckFailure.failed("Background region \(index), sample \(sampleIndex): music \(music), flow \(flow)")
            }
        }
        if sampleIndex >= samples.count { pigmentFrames.append(frames.flatMap { $0 }) }
        if compareReferenceCovers && sampleIndex < 2 {
            // Check the visible output, after rotation, blur, mesh and the luminance floor.
            let separation = frames.map { frame -> Float in
                let ordered = frame.sorted { $0.x < $1.x }
                let count = ordered.count/4
                func chroma(_ values: ArraySlice<SIMD3<Float>>) -> Float {
                    values.reduce(0) { $0+hypot($1.y,$1.z) }/Float(count)
                }
                return chroma(ordered.prefix(count))-chroma(ordered.suffix(count))
            }.max()!
            print("LIGHT LAYER chroma separation",sampleIndex,separation)
            // A darker saturated blue can have less absolute Oklab chroma after
            // gamut mapping. Compare perceptual separation, not chroma ordering.
            let tonalSeparation = frames.map { frame -> Float in
                let ordered = frame.sorted { $0.x < $1.x }
                let count = ordered.count/4
                let dark = ordered.prefix(count).reduce(SIMD3<Float>.zero,+)/Float(count)
                let light = ordered.suffix(count).reduce(SIMD3<Float>.zero,+)/Float(count)
                return simd_distance(dark,light)
            }.max()!
            try check(tonalSeparation > 0.025)
        }
        let baseLevel = LyricsColor.lab(sample.profile.base).x
        let peakCoreCoverage = frames.map { frame in
            Float(frame.filter { $0.x < baseLevel-0.025 }.count)/Float(frame.count)
        }.max()!
        let peakHighlightCoverage = frames.map { frame in
            Float(frame.filter { $0.x > baseLevel+0.05 }.count)/Float(frame.count)
        }.max()!
        print("LAYER COVERAGE",sampleIndex,peakCoreCoverage,peakHighlightCoverage)
        try check(peakCoreCoverage > 0.015)
        try check(peakHighlightCoverage < 0.15)
        let levels = frames[0].map(\.x)
        let range = levels.max()!-levels.min()!
        let orderedLevels = levels.sorted()
        try check(orderedLevels[orderedLevels.count*9/10]-orderedLevels[orderedLevels.count/10] > 0.035)
        let music = zip(frames[0],frames[2]).map { simd_distance($0,$1) }.sorted()
        let flow = zip(frames[0],frames[3]).map { simd_distance($0,$1) }.sorted()
        print("LIGHT OUTPUT",sampleIndex,"range",range,"musicP90",music[music.count*9/10],"flowP90",flow[flow.count*9/10])
        if range <= 0.045 || music[music.count*9/10] <= 0.015 || flow[flow.count*9/10] <= 0.015 {
            motionFailures.append("\(sampleIndex)")
        }
    }
    if compareReferenceCovers {
        let count = referenceLevels.count/2
        let difference = (referenceLevels.prefix(count).reduce(0,+) - referenceLevels.suffix(count).reduce(0,+))/Float(count)
        print("REFERENCE Metal lyric region lightness difference", difference)
        try check(difference >= 0.01)
        try check(referenceChroma.prefix(count).reduce(0,+)/Float(count) < -0.04)
        try check(referenceChroma.suffix(count).reduce(0,+)/Float(count) < -0.04)
    }
    let pigmentDifferences = zip(pigmentFrames[0],pigmentFrames[1]).map {
        simd_distance(SIMD2($0.y,$0.z),SIMD2($1.y,$1.z))
    }.sorted()
    try check(pigmentDifferences[pigmentDifferences.count*95/100] > 0.02)
    guard motionFailures.isEmpty else { throw CheckFailure.failed("Light backdrop motion: "+motionFailures.joined(separator: ", ")) }
    print("PASS light backdrop: production color field, cover anchor, color variation and text contrast")
}

func lyricsCacheOwnershipTests() async throws {
    let directory = try temporaryDirectory()
    let cache = LyricsCacheStorage(directory:directory)
    let doc = try LyricsParser.parse("[00:01.00]Cached line",format:"lrc")
    try await cache.setAutomatic(.init(date:Date(),document:doc,source:"网易云",preference:.qq,parserVersion:LyricsParser.cacheVersion),for:"track")
    try await cache.setCommunity(.init(date:Date(),data:Data("community".utf8)),for:"url")
    let restored = LyricsCacheStorage(directory:directory)
    let automatic = await restored.automaticRecord("track")
    let community = await restored.communityRecord("url")
    try check(automatic?.document?.lines.first?.text == "Cached line" && community?.data == Data("community".utf8))
    for index in 0..<256 {
        try await cache.setCommunity(.init(date:Date(),data:Data([UInt8(index % 255)])),for:"resource-\(index)")
    }
    let counts = await cache.validationCounts()
    try check(counts.automatic + counts.community == 256)
    let manualURL = directory.appendingPathComponent("manual-records.json")
    try await cache.write(["old-a":"original A","old-b":"original B"],at:manualURL)
    // A state that has not hydrated knows only this new edit. Actor-level keyed
    // writes must preserve both old records, and reset must remove only its key.
    try await cache.updateManual("new lyrics",for:"new",at:manualURL)
    let merged = try await cache.read([String:String].self,at:manualURL)
    try check(merged?.count == 3 && merged?["old-a"] == "original A" && merged?["new"] == "new lyrics")
    try await cache.updateManual(Optional<String>.none,for:"old-a",at:manualURL)
    let afterReset = try await cache.read([String:String].self,at:manualURL)
    try check(afterReset?.count == 2 && afterReset?["old-b"] == "original B" && afterReset?["old-a"] == nil)
    let cancelled = Task {
        try Task.checkCancellation()
        try await cache.setAutomatic(.init(date:Date(),document:doc,source:"cancelled",preference:.qq,parserVersion:LyricsParser.cacheVersion),for:"cancelled")
    }
    cancelled.cancel()
    do { try await cancelled.value } catch is CancellationError { }
    let cancelledValue = await cache.automaticRecord("cancelled")
    try check(cancelledValue == nil)
    print("PASS lyrics cache: shared persistence, bounded combined ownership and cancellation")
}

@MainActor func lyricsPreparationHandoffTests() async throws {
    let directory = try temporaryDirectory()
    let fileA = directory.appendingPathComponent("handoff-a.wav")
    let fileB = directory.appendingPathComponent("handoff-b.wav")
    try Data().write(to:fileA); try Data().write(to:fileB)
    try "[00:01.00]Handoff A".write(to:fileA.deletingPathExtension().appendingPathExtension("lrc"),atomically:true,encoding:.utf8)
    try "[00:01.00]Next B".write(to:fileB.deletingPathExtension().appendingPathExtension("lrc"),atomically:true,encoding:.utf8)
    let a = LocalTrack(id:"handoff-a",folderID:UUID(),url:fileA,title:"A",artist:"",album:"",duration:5,coverURL:nil,playable:true)
    let b = LocalTrack(id:"handoff-b",folderID:UUID(),url:fileB,title:"B",artist:"",album:"",duration:5,coverURL:nil,playable:true)
    let state = LyricsState(), online = OnlineSession()
    let originalAutomatic = state.automatic
    state.automatic = false
    defer { state.stop(); state.automatic = originalAutomatic; online.shutdown() }
    state.prepare(a,online:online)
    try check(state.validationPreparationID == a.id)
    state.load(a,online:online)
    try check(state.validationPreparationID == nil)
    state.prepare(b,online:online)
    state.cancelPreparation()
    // Finishing A must not clear a freshly scheduled next target either.
    state.prepare(b,online:online)
    try await waitUntil { state.document.lines.first?.text == "Handoff A" && state.status.isEmpty }
    try check(state.validationPreparationID == b.id && state.document.lines.first?.text == "Handoff A")
    print("PASS lyrics preparation: synchronous handoff survives next-target replacement and cancellation")
}

private final class LyricContractProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func field(_ name: String) -> String? { query.first { $0.name == name }?.value }
        let payload: String
        switch (url.host, url.path) {
        case ("c.y.qq.com", "/soso/fcgi-bin/client_search_cp") where field("p") == "2":
            payload = #"{"code":0,"data":{"song":{"list":[{"songid":42,"songmid":"SyntheticQQ42","songname":"星光","interval":3}]}}}"#
        case ("u.y.qq.com", "/cgi-bin/musicu.fcg") where request.httpMethod == "POST":
            payload = #"{"code":0,"request":{"code":0,"data":{"lyric":"d6a2be95d6447372feb48b981074ab7c4d9c0e2dd72ce65eca8cbd6bfb78f706a6fc4e4ad426493247461c49b0c34488b38dd3c125619fcada4f3bf20361faf5"}}}"#
        case ("mobiles.kugou.com", "/api/v3/search/song") where field("page") == "2":
            payload = #"{"data":{"info":[{"hash":"synthetic-kg","songname":"星光","duration":3}]}}"#
        case ("lyrics.kugou.com", "/v1/search") where field("hash") == "synthetic-kg" && field("duration") == "3000" && field("signature")?.count == 32:
            payload = #"{"candidates":[{"id":"7","accesskey":"fixture-only"}]}"#
        case ("lyrics.kugou.com", "/download") where field("id") == "7" && field("fmt") == "krc" && field("accesskey") == "fixture-only":
            let content = Data(hex: "6b72633138dbea416a024497e00601a57be3be5841756c9bc0ffec285254705581895568e7306b49").base64EncodedString()
            payload = #"{"content":"\#(content)"}"#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor func lyricRequestContractTests() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [LyricContractProtocol.self]
    let providers = LyricProviders(session: URLSession(configuration: configuration))
    let online = OnlineSession()
    defer { online.shutdown() }
    let track = LocalTrack(id: "synthetic", folderID: UUID(), url: URL(string: "https://example.invalid/audio")!,
                           title: "星光", artist: "", album: "", duration: 3, coverURL: nil, playable: false)
    for source in [LyricSource.qq, .kugou] {
        let items = try await providers.search(source, query: track.title, page: 2, track: track, online: online)
        try check(items.count == 1 && items[0].title == track.title)
        let document = try await providers.fetch(items[0], online: online)
        try check(document.wordTimed && document.lines.first?.text.hasPrefix("星") == true)
    }
    print("PASS QQ and Kugou request replay")
}

@MainActor
func lyricsMetadataReadingTests() throws {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 320),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    let view = ConsoleTextSurface.ReadingView(frame: NSRect(x: 10, y: 10, width: 32, height: 148))
    window.contentView!.addSubview(view)
    let text = "声生不息 · 家年华 第8期 完整专辑"
    let measured = ceil(SonoTypography.width(text, size: 16))
    view.clockwise = true
    view.configure(text: text, size: 16, weight: .regular, color: .white,
                   appearance: NSAppearance(named: .darkAqua)!, measuredWidth: measured,
                   reduceMotion: false, highlightsOnHover: true, hoverColor: .white)
    let root = view.layer!
    let plane = root.sublayers!.first!
    let label = plane.sublayers!.first as! CATextLayer
    for length: CGFloat in [148, 190, 148] {
        view.setFrameSize(CGSize(width: 32, height: length))
        view.layoutSubtreeIfNeeded()
        print("metadata viewport", length, view.bounds, root.bounds, plane.frame)
        try check(plane.frame.equalTo(view.bounds))
        try check(label.bounds.height < plane.bounds.height && label.frame.midY == plane.bounds.midY)
        try check(label.frame.minX == 0 && label.frame.maxX == length && label.truncationMode == .end)
        let point = view.convert(CGPoint(x: 16, y: length / 2), to: nil)
        let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
        view.mouseMoved(with: event)
        let expected = CATextLayer()
        SonoTextReading.update(expected, width: length, measured: measured, active: true)
        let actualMotion = label.animation(forKey: "reading") as? CAKeyframeAnimation
        let expectedMotion = expected.animation(forKey: "reading") as? CAKeyframeAnimation
        try check(actualMotion != nil && actualMotion?.keyTimes == expectedMotion?.keyTimes)
        try check(actualMotion?.duration == expectedMotion?.duration && label.frame.minX == 0)
        view.mouseExited(with: event)
        try check(label.animation(forKey: "reading") == nil && label.truncationMode == .end)
    }
    print("PASS rotated metadata viewport, hover motion and dock resize")
}
