import AppKit
import SwiftUI
import UniformTypeIdentifiers
import QuartzCore
import CoreText

enum LyricsDockMetrics {
    static let progressHeight: CGFloat = 2
    static let progressTargetHeight: CGFloat = 16
    static let controlsHeight: CGFloat = 72
    static let height = progressTargetHeight + controlsHeight
    // Leave only the visible track at the window edge when the dock is collapsed.
    static let expandedProgressTop = controlsHeight + (progressTargetHeight + progressHeight) / 2
    static let collapsedOffset = controlsHeight + (progressTargetHeight - progressHeight) / 2

    static func metadataBottomInset(collapseProgress: CGFloat) -> CGFloat {
        let expanded = expandedProgressTop + SonoDesktopTokens.Spacing.s8
        let collapsed = SonoChromeMetrics.topInset + SonoDesktopTokens.Spacing.s8
        return expanded + (collapsed - expanded) * collapseProgress
    }
}

enum LyricsPageMode: String, CaseIterable {
    case standard, classic, lyrics

    var title: String {
        switch self {
        case .standard, .classic: "自适应"
        case .lyrics: "歌词"
        }
    }

    static let selectable: [Self] = [.standard, .lyrics]

    var preference: Self { self == .classic ? .standard : self }

    func displayed(narrow: Bool) -> Self {
        preference == .standard && narrow ? .classic : preference
    }
}

struct LyricsPageLayout {
    static let contentInset = 2 * SonoChromeMetrics.horizontalInset + SonoChromeMetrics.buttonSize

    static func centeredLyricsWidth(for width: CGFloat) -> CGFloat {
        min(800, max(0, width - 2 * contentInset))
    }

    static func queueScale(for width: CGFloat) -> CGFloat { min(1, width / 1100) }

    static let metadataSizes = (title: SonoDesktopTokens.FontSize.display, artist: SonoDesktopTokens.FontSize.sectionTitle)

    @MainActor static func metadataLineHeight(size: CGFloat, weight: Font.Weight = SonoDesktopTokens.FontWeight.regular) -> CGFloat {
        let font = SonoTypography.native(size: size, weight: weight)
        return ceil(CTFontGetAscent(font) + CTFontGetDescent(font))
    }

    static func isStacked(size: CGSize, previous: Bool) -> Bool {
        previous ? size.height > size.width : size.height * 20 >= size.width * 21
    }

    static func resizeProgress(_ value: CGFloat) -> CGFloat {
        min(1, max(0, value))
    }

    static let metadataEntryHeight: CGFloat = 690

    static func showsBottomMetadata(height: CGFloat, previouslyVisible: Bool) -> Bool {
        previouslyVisible ? height > metadataEntryHeight - 8 : height >= metadataEntryHeight
    }

    enum TextPlacement { case column, bottom }

    static func centeredCover(in size: CGSize) -> CGRect {
        let side = min(size.width, size.height)
        return CGRect(x: (size.width - side) / 2, y: 0, width: side, height: side)
    }

    @MainActor static var bottomGroupHeight: CGFloat {
        metadataLineHeight(size: metadataSizes.title, weight: SonoDesktopTokens.FontWeight.semibold)
        + 8 + metadataLineHeight(size: metadataSizes.artist) + LyricsTimeline.compactViewportHeight
    }

    @MainActor static func bottomFit(document: LyricDocument, time: Double, width: CGFloat, room: CGFloat, progress: CGFloat) -> (progress: CGFloat, height: CGFloat, showsLyrics: Bool) {
        let line = document.lines.last { !$0.background && $0.start <= time } ?? document.lines.first
        let main = line?.text ?? document.plain.components(separatedBy: .newlines).first ?? ""
        let auxiliary = [line?.translation, line?.romanization].compactMap { $0 }.filter { !$0.isEmpty }
        func textHeight(_ text: String, size: CGFloat) -> CGFloat {
            let font = NSFont.systemFont(ofSize: size, weight: .bold)
            let attributed = NSAttributedString(string: text, attributes: [.font: font])
            let typesetter = CTTypesetterCreateWithAttributedString(attributed)
            var index = 0, count = 0
            while index < attributed.length {
                index += max(1, CTTypesetterSuggestLineBreak(typesetter, index, Double(width)))
                count += 1
            }
            return CGFloat(max(1, count)) * max(size * 1.22, font.ascender - font.descender + font.leading)
        }
        let title = metadataLineHeight(size: 20 + 12 * progress, weight: .semibold)
        let metadata = title + 8 + metadataLineHeight(size: 14 + 6 * progress)
        guard room >= metadata + 32 else { return (progress, metadata, false) }
        let aux = auxiliary.reduce(CGFloat(0)) { $0 + textHeight($1, size: 12 + 2 * progress) }
        let height = ceil(metadata + textHeight(main, size: 20 + 12 * progress) + aux + (auxiliary.isEmpty ? 0 : 8) + (auxiliary.count == 2 ? 6 : 0) + 12)
        return room >= height + 32 ? (progress, height, true) : (progress, metadata, false)
    }

    @MainActor static func resizePresentation(size: CGSize, textLeft: CGFloat, dockInset: CGFloat = LyricsDockMetrics.expandedProgressTop) -> (portrait: CGFloat, coverInsetProgress: CGFloat, text: TextPlacement) {
        let available = size.width - contentInset - textLeft
        let column = resizeProgress((available - 260) / 16)
        let tall = size.height > size.width
        let text: TextPlacement = !tall && available >= 268 ? .column : .bottom
        return (text == .bottom ? 1 : 0, text == .column ? resizeProgress(2 * column - 1) : 0, text)
    }

    let stacked: Bool
    let artwork: CGRect
    let textCentering: CGFloat
    let textLeft: CGFloat
    let textWidth: CGFloat
    let textTop: CGFloat
    let queueHeight: CGFloat
    let queueTop: CGFloat
    let coverReveal: CGFloat
    var coverRadius: CGFloat { SonoDesktopTokens.Radius.medium * coverReveal }

    static func blend(_ start: CGFloat, _ end: CGFloat, _ progress: CGFloat) -> CGFloat {
        start + (end - start) * progress
    }

    var standardCoverInset: CGFloat {
        max(0, artwork.maxX + 36 - textLeft) / 2
    }

    @MainActor init(size: CGSize, contentTop: CGFloat = 0, queueProgress: CGFloat = 0, stacked previous: Bool = false, fill: Bool = false, layoutProgress: CGFloat? = nil) {
        let width = size.width, height = size.height
        stacked = Self.isStacked(size: size, previous: previous)
        let portrait = layoutProgress ?? (stacked ? 1 : 0)
        let inset = Self.contentInset
        let columnGap = max(18, min(48, width * 0.035))
        let existingTextLeft = (width + columnGap) / 2
        let shiftProgress = min(1, max(0, (width - 800) / (1440 - 800)))
        // Preserve the cover composition of the reference 1440 × 900 window.
        let referenceTextLeft = height * (1440 * 0.58 / 900)
        let standardTextLeft = min(max(0, width - inset), max(referenceTextLeft, Self.blend(existingTextLeft, width * 0.58, shiftProgress)))
        let standardTextWidth = max(0, width - inset - standardTextLeft)
        let fillsWindow = fill && (stacked || (layoutProgress != nil && height >= width))
        let sizes = Self.metadataSizes
        let metadataHeight = Self.metadataLineHeight(size: sizes.title, weight: SonoDesktopTokens.FontWeight.semibold)
            + Self.metadataLineHeight(size: sizes.artist) + SonoDesktopTokens.Spacing.s8
        let coverToTextGap: CGFloat = 32
        let coverBudget = height - LyricsDockMetrics.expandedProgressTop - coverToTextGap
            - metadataHeight - LyricsTimeline.compactViewportHeight
        let widthLimit = stacked && !fillsWindow ? width - 48 : width
        let portraitHeight = max(0, min(height * 2 / 3, widthLimit, coverBudget))
        let portraitWidth = fillsWindow ? width : portraitHeight
        textCentering = portrait
        textLeft = Self.blend(standardTextLeft, inset, portrait)
        textWidth = Self.blend(standardTextWidth, width - inset * 2, portrait)
        textTop = Self.blend(contentTop, portraitHeight + coverToTextGap, portrait)

        queueHeight = height * 0.60
        queueTop = height - LyricsDockMetrics.expandedProgressTop - queueHeight
        let smallSide = max(0, min(portraitHeight, queueTop - contentTop - 16))
        let landscapeSide = fill ? min(width, height) : height
        let portraitCoverWidth = Self.blend(portraitWidth, smallSide, queueProgress)
        let portraitCoverHeight = Self.blend(portraitHeight, smallSide, queueProgress)
        coverReveal = portrait * queueProgress
        artwork = CGRect(x: Self.blend(0, (width - portraitCoverWidth) / 2, portrait),
                         y: contentTop * queueProgress * portrait,
                         width: Self.blend(landscapeSide, portraitCoverWidth, portrait),
                         height: Self.blend(landscapeSide, portraitCoverHeight, portrait))
    }
}

private struct LyricsPageMotion<Content: View>: View, Animatable {
    nonisolated var queue: CGFloat
    nonisolated var dock: CGFloat
    nonisolated var portrait: CGFloat
    nonisolated var lyricsOnly: CGFloat
    nonisolated var centered: CGFloat
    @ViewBuilder let content: (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) -> Content

    nonisolated var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>> {
        get { AnimatablePair(AnimatablePair(queue, dock), AnimatablePair(portrait, AnimatablePair(lyricsOnly, centered))) }
        set { queue = newValue.first.first; dock = newValue.first.second; portrait = newValue.second.first; lyricsOnly = newValue.second.second.first; centered = newValue.second.second.second }
    }

    var body: some View { content(queue, dock, portrait, lyricsOnly, centered) }
}

struct LyricsPage<Controls: View>: View {
    @ObservedObject var session: PlayerSession
    @ObservedObject var lyrics: LyricsState
    @ObservedObject var queueState: QueuePresentationState
    let backgroundCanStart: Bool

    let controlsPinned: Bool
    let controls: (Bool, Binding<Bool>) -> Controls
    let openAlbum: (LocalTrack) -> Void
    let openArtist: (OnlineArtist) -> Void
    let close: () -> Void
    @State private var moreActions = false
    @ObservedObject var artwork: LyricsArtworkModel
    @State private var displayedSlot: LyricsPageLayout.TextPlacement?
    @State private var bottomMetadataVisible = false
    @State private var slotAlpha: CGFloat = 1
    @State private var slotRevision = 0
    @State private var wasStacked = false
    @AppStorage("lyricsPageMode", store: PerformanceEnvironment.defaults) private var preferredMode = LyricsPageMode.standard
    #if SONO_RELEASE_CANDIDATE
    private let coverFill = true
    private func selectedEdges(stacked: Bool) -> LyricsCoverEdges {
        stacked ? .portrait : .standard
    }
    #else
    @AppStorage("lyricsCoverFill", store: PerformanceEnvironment.defaults) private var coverFill = false

    private func selectedEdges(stacked: Bool) -> LyricsCoverEdges {
        session.lyricsCoverCustomEdges ?? (stacked ? .portrait : .standard)
    }
    #endif

    @State private var dockCollapsed = false
    @State private var presentedLight: Float = 0
    @AppStorage("lyricsTextureStyle", store: PerformanceEnvironment.defaults) private var textureStyle = LyricsTextureStyle.clear.rawValue
    @AppStorage("lyricsBackgroundAutoMatch", store: PerformanceEnvironment.defaults) private var autoMatch = true
    @AppStorage("lyricsBackgroundDynamic", store: PerformanceEnvironment.defaults) private var backgroundDynamic = true
    private var textureAppearance: LyricsTextureStyle {
        autoMatch ? .clear : (LyricsTextureStyle(rawValue:textureStyle) ?? .clear)
    }
    @AppStorage("lyricsDarkWebBackground", store: PerformanceEnvironment.defaults) private var darkWebBackground = true
    @AppStorage("lyricsLightPaletteStyle", store: PerformanceEnvironment.defaults) private var paletteStyle = LyricsLightPaletteStyle.texture.rawValue
    private var lightPalette: LyricsLightPaletteStyle { LyricsLightPaletteStyle(rawValue: paletteStyle) ?? .texture }
    private var ink: LyricsInk { LyricsInk(light: presentedLight >= 0.5, contentAdaptive: true) }
    private var textOpacity: Double {
        LyricsArtworkProcessor.smooth(0.17, 0.45, abs(Double(presentedLight)-0.5))
    }
    @State private var choosing = false
    @State private var settings = false
    @AppStorage("lyricsMusicMotion", store: PerformanceEnvironment.defaults) private var musicMotion = false
    #if SONO_RELEASE_CANDIDATE
    private let motionStyle = LyricsMusicMotionStyle.balanced.rawValue
    private let motionStrength = 0.5
    #else
    @AppStorage("lyricsMusicMotionStyle", store: PerformanceEnvironment.defaults) private var motionStyle = LyricsMusicMotionStyle.balanced.rawValue
    @AppStorage("lyricsMusicMotionStrength", store: PerformanceEnvironment.defaults) private var motionStrength = 0.5
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorSchemeContrast) private var accessibilityContrast
    @Environment(\.displayScale) private var displayScale
    private var track: LocalTrack? { session.audio.current }
    private func presentSlot(_ target: LyricsPageLayout.TextPlacement?) {
        slotRevision += 1
        let revision = slotRevision
        let enter = Animation.timingCurve(0.16, 1, 0.3, 1, duration: 0.18)
        guard let target, let current = displayedSlot else {
            displayedSlot = target
            slotAlpha = 1
            return
        }
        if current == target {
            withAnimation(enter) { slotAlpha = 1 }
            return
        }
        withAnimation(.easeIn(duration: 0.12), completionCriteria: .removed) {
            slotAlpha = 0
        } completion: {
            guard slotRevision == revision else { return }
            displayedSlot = target
            withAnimation(enter) { slotAlpha = 1 }
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let contentTop = SonoChromeMetrics.topInset + SonoChromeMetrics.buttonSize + 24 - 5
            let narrow = LyricsPageLayout.isStacked(size: size, previous: wasStacked)
            let mode = preferredMode.displayed(narrow: narrow)
            let classic = mode == .classic
            let lyricsOnly = mode == .lyrics
            let automaticFill = preferredMode.preference == .standard
            let fill = coverFill || automaticFill
            let standard = LyricsPageLayout(size: size, fill: fill, layoutProgress: 0)
            let queueOpen = session.queueOpen
            let collapsed = dockCollapsed
            let resize = LyricsPageLayout.resizePresentation(size: size, textLeft: standard.textLeft, dockInset: LyricsDockMetrics.expandedProgressTop - (collapsed ? LyricsDockMetrics.collapsedOffset : 0))
            let textPlacement = resize.text
            let groupSize = size
            let isLightCover = artwork.analysis?.profile.light == 1
            LyricsPageMotion(queue: queueOpen ? 1 : 0, dock: collapsed ? 1 : 0, portrait: automaticFill && resize.text == .bottom ? 1 : 0, lyricsOnly: lyricsOnly ? 1 : 0, centered: automaticFill && resize.text != .column && !queueOpen ? 1 : 0) { queue, dock, classicBlend, lyricsBlend, centerBlend in
                let portrait = classicBlend
                let layout = LyricsPageLayout(size:size, contentTop:contentTop, queueProgress:reduced ? (queueOpen ? 1 : 0) : queue, stacked: narrow, fill: fill, layoutProgress: portrait)
                let automaticCover = automaticFill && queue == 0
                #if SONO_RELEASE_CANDIDATE
                let fade = true
                #else
                let fade = session.lyricsCoverFade
                #endif
                let feather = LyricsCoverFeather(landscape: fade ? selectedEdges(stacked: false) : [], portrait: fade ? selectedEdges(stacked: true) : [], layoutProgress: portrait, reveal: layout.coverReveal, centeredProgress: fade && automaticCover ? centerBlend : 0)
                let inset = feather.landscape.contains(.right) ? standard.standardCoverInset * (1 - centerBlend) * (1 - portrait) * (1 - lyricsBlend) : 0
                let left = automaticCover ? standard.artwork : layout.artwork
                let middle = LyricsPageLayout.centeredCover(in: size)
                let amount = automaticCover ? centerBlend : 0
                let artworkRect = CGRect(x: LyricsPageLayout.blend(left.minX, middle.minX, amount) - inset, y: left.minY, width: LyricsPageLayout.blend(left.width, middle.width, amount), height: LyricsPageLayout.blend(left.height, middle.height, amount))
                let visibleArtworkRect = CGRect(origin: artworkRect.origin, size: CGSize(width: max(0, artworkRect.width - inset), height: artworkRect.height))
                let centeredWidth = LyricsPageLayout.centeredLyricsWidth(for: size.width)
                let textWidth = LyricsPageLayout.blend(layout.textWidth, centeredWidth, lyricsBlend)
                let textLeft = LyricsPageLayout.blend(layout.textLeft, (size.width - centeredWidth) / 2, lyricsBlend)
                let textTop = LyricsPageLayout.blend(layout.textTop, contentTop, lyricsBlend)
                let centering = LyricsPageLayout.blend(layout.textCentering, 1, lyricsBlend)
                let contentOpacity = 1 - 2 * min(lyricsBlend, 1 - lyricsBlend)
                let progressInset = LyricsDockMetrics.expandedProgressTop - dock * LyricsDockMetrics.collapsedOffset
                let dockHeight = LyricsPageLayout.blend(LyricsDockMetrics.height, progressInset, layout.textCentering)
                // Swap slots only at zero opacity. Reverse the same progress when interrupted.
                let bottomText = automaticFill && (displayedSlot ?? textPlacement) == .bottom
                let slotVisibility: CGFloat = bottomText && !bottomMetadataVisible ? 0 : automaticFill ? slotAlpha : 1
                let metadataProgress = LyricsPageLayout.resizeProgress((size.height - LyricsPageLayout.metadataEntryHeight) / (950 - LyricsPageLayout.metadataEntryHeight))
                let groupStandard = standard
                // Keep the reading area independent of the image extending into its feather.
                let readingTop = min(size.height, size.width * 650 / 800)
                let progressY = size.height - progressInset
                let restingProgressY = size.height - (LyricsDockMetrics.expandedProgressTop - LyricsDockMetrics.collapsedOffset)
                let fit = bottomText ? LyricsPageLayout.bottomFit(document: lyrics.document, time: session.audio.preciseTime(), width: max(1, size.width - 2 * LyricsPageLayout.contentInset), room: restingProgressY - readingTop, progress: metadataProgress) : (progress: CGFloat(1), height: CGFloat(0), showsLyrics: true)
                let typeProgress = fit.progress
                let titleSize = 20 + 12 * typeProgress
                let artistSize = 14 + 6 * typeProgress
                let groupHeight = fit.height
                let showsLyrics = !bottomText || (fit.showsLyrics && progressY - readingTop >= groupHeight + 32)
                let bottomLayout = bottomText
                    ? LyricsPageLayout(size: groupSize, contentTop: contentTop, stacked: narrow, fill: fill, layoutProgress: 1)
                    : layout
                let groupLeft = bottomText ? bottomLayout.textLeft : automaticFill ? max(groupStandard.textLeft, visibleArtworkRect.maxX) : textLeft
                let bottomCover = LyricsPageLayout.centeredCover(in: groupSize)
                let restingTop = min(restingProgressY - 16 - groupHeight, (readingTop + restingProgressY - groupHeight) / 2)
                let metadataHeight = LyricsPageLayout.metadataLineHeight(size: titleSize, weight: .semibold) + 8 + LyricsPageLayout.metadataLineHeight(size: artistSize)
                let bottomTop = min(restingTop, progressY - 16 - metadataHeight)
                let bottomHeight = showsLyrics ? progressY - bottomTop : metadataHeight
                let groupTop = bottomText ? bottomTop : automaticFill ? contentTop : textTop
                let groupWidth = bottomText ? bottomLayout.textWidth : automaticFill ? max(268, groupStandard.textWidth) : textWidth
                let groupCentering = bottomText ? CGFloat(1) : automaticFill ? 0 : centering
                ZStack(alignment:.topLeading) {
                    LyricsMetalBackground(analysis:artwork.analysis,artworkRect:lyricsOnly ? .zero : visibleArtworkRect, feather:feather.strengths, reduced:reduced, contrast:accessibilityContrast == .increased, backgroundDynamic:backgroundDynamic, musicMotion:.init(enabled:musicMotion,style:LyricsMusicMotionStyle(rawValue:motionStyle) ?? .balanced,strength:motionStrength), audio:session.audio, paletteStyle: lightPalette, textureStyle: textureAppearance, darkWebBackground: darkWebBackground, backgroundCanStart: backgroundCanStart, showPreparedBackground: !backgroundCanStart && artwork.prepared != nil && artwork.result === DisplayedLyricsCover.shared.prepared(for: track)?.result) { light in
                        presentedLight = light
                    }
                    .frame(width:size.width,height:size.height)
                    .animation(nil, value: size)
                    LyricsArtworkView(model:artwork, size:artworkRect.size, feather:feather, cornerRadius:layout.coverRadius,
                                      landscapeMaskWidth: visibleArtworkRect.width, anchoredFill: fill && queue == 0 && (automaticFill || narrow))
                        .frame(width:artworkRect.width,height:artworkRect.height)
                        .offset(x:artworkRect.minX,y:artworkRect.minY)
                        .opacity(1 - lyricsBlend)
                        .allowsHitTesting(false)
                    if bottomText {
                        let gradientHeight = size.height - bottomTop + 60
                        LinearGradient(colors: [.clear, (ink.light ? Color.white : .black).opacity(0.55)], startPoint: .top, endPoint: .bottom)
                            .frame(width: size.width, height: gradientHeight)
                            .offset(y: size.height - gradientHeight)
                            .animation(slotVisibility == 0 ? .easeIn(duration: 0.12) : .easeOut(duration: 0.18)) { view in view.opacity(slotVisibility) }
                            .opacity(LyricsPageLayout.resizeProgress((bottomCover.maxY - bottomTop + 40) / 80) * (1 - queue))
                            .allowsHitTesting(false)
                    }
                    if session.queueOpen {
                        Color.clear.contentShape(Rectangle())
                            .onTapGesture { session.queueOpen = false }
                    }
                    ZStack(alignment: .topLeading) {
                        Group {
                            VStack(alignment:.leading,spacing:SonoDesktopTokens.Spacing.s0) {
                                VStack(alignment:.leading,spacing:SonoDesktopTokens.Spacing.s8) {
                                    GeometryReader { titleGeometry in
                                        let title = track?.title ?? "选择一首音乐"
                                        let titleWidth = ceil(SonoTypography.width(title, size:titleSize, weight:SonoDesktopTokens.FontWeight.semibold))
                                        ConsoleReadingText(text:title,size:titleSize,weight:SonoDesktopTokens.FontWeight.semibold,color:ink.titleTransport)
                                            .offset(x:max(0, titleGeometry.size.width - titleWidth) * groupCentering / 2)
                                    }.frame(height:LyricsPageLayout.metadataLineHeight(size: titleSize, weight: SonoDesktopTokens.FontWeight.semibold))
                                    LyricsSongMetadata(track: track, size: artistSize, ink: ink, openAlbum: openAlbum, openArtist: openArtist, centering: groupCentering, prioritizesAlbum: bottomText)
                                        .frame(height:LyricsPageLayout.metadataLineHeight(size: artistSize))
                                }.frame(width: bottomText ? min(groupWidth, size.width / 2) : groupWidth)
                                .frame(maxWidth:.infinity,alignment: bottomText ? .center : .leading).zIndex(1)
                                if showsLyrics {
                                NativeLyricsView(document:lyrics.document,revision:lyrics.documentRevision,status:lyrics.status,audio:session.audio,reduced:reduced,contrast:accessibilityContrast == .increased, ink:ink,presented: queue < 0.99, centering: groupCentering, centerCurrentLine: bottomText || mode != .standard, typeProgress: typeProgress, resizingColumn: automaticFill && centerBlend > 0 && centerBlend < 1, layoutMoving: !automaticFill && (classicBlend != 0 || lyricsBlend != (lyricsOnly ? 1 : 0)))
                                    .frame(maxHeight:.infinity)
                                    .transition(.opacity.animation(.easeOut(duration: 0.18)))
                                }
                                if let error = lyrics.error {
                                    Text(error).font(.caption).foregroundStyle(Color(nsColor:ink.secondary))
                                }
                            }
                            .frame(width: groupWidth, height: bottomText ? bottomHeight : max(0, groupSize.height - groupTop - dockHeight))
                            .padding(.leading, LyricsCanvas.leftOverhang)
                            .clipped()
                            .padding(.leading, -LyricsCanvas.leftOverhang)
                            .animation(slotVisibility == 0 ? .easeIn(duration: 0.12) : .timingCurve(0.16,1,0.3,1,duration:0.18)) { view in
                                view.scaleEffect(reduced ? 1 : 0.6 + 0.4 * slotVisibility).opacity(slotVisibility)
                            }
                            .offset(x: groupLeft, y: groupTop)
                            .animation(nil, value: displayedSlot)
                            .opacity((1 - queue) * textOpacity * contentOpacity)
                            .allowsHitTesting(!queueOpen && slotVisibility > 0).accessibilityHidden(queueOpen || slotVisibility == 0)
                        }
                    }
                    .frame(width:size.width,height:size.height,alignment:.topLeading)
                    .clipped()

                    if session.queueEditingAllowed {
                        let queueTop = LyricsPageLayout.blend(contentTop, layout.queueTop, portrait * (1 - lyricsBlend))
                        let queueLeft = bottomText ? min(textLeft, size.width / 2) : textLeft
                        let queueWidth = textWidth + (textLeft - queueLeft)
                        let queueHeight = LyricsPageLayout.blend(max(0, size.height - contentTop - dockHeight), layout.queueHeight, portrait * (1 - lyricsBlend))
                        ZStack(alignment:.topLeading) {
                            QueueContent(session:session,state:queueState,scale:LyricsPageLayout.queueScale(for: size.width),embedded:true,visible:queueOpen)
                                .frame(width:queueWidth + 2 * QueueContent.rowContentInset,height:queueHeight,alignment:.top)
                                .offset(x:queueLeft - QueueContent.rowContentInset,y:queueTop + (!reduced ? (size.height - layout.queueTop) * (1 - queue) * portrait : 0))
                        }
                        .frame(width:size.width,height:max(0,size.height - dockHeight),alignment:.topLeading)
                        .clipped()
                        .opacity((!reduced && queue > 0 ? LyricsPageLayout.blend(queue, 1, portrait) : queue) * textOpacity * contentOpacity)
                        .allowsHitTesting(queueOpen).accessibilityHidden(!queueOpen)
                    }

                    LyricsPlaybackDock(pinned:controlsPinned || moreActions,
                                       collapsed:$dockCollapsed, collapseProgress:dock, controls: { controls($0, $moreActions) })
                        .opacity(textOpacity)
                        .frame(width:size.width,height:LyricsDockMetrics.height)
                        .offset(y:max(0,size.height - LyricsDockMetrics.height))
                        .animation(nil, value: size)
                }
                .frame(width:size.width,height:size.height,alignment:.topLeading)
                .environment(\.lyricsInk,ink)
                .animation(nil, value: size)
            }
            .animation(reduced ? .easeOut(duration:0.12) : .easeOut(duration:0.32),value:queueOpen)
            .animation(reduced ? nil : .timingCurve(0.25,0.1,0.25,1,duration:0.28),value:collapsed)
            .animation(reduced ? nil : .easeOut(duration:0.32),value:preferredMode)
            .animation(reduced ? .linear(duration:0.12) : .easeOut(duration:0.24), value: automaticFill ? textPlacement : nil)
            .overlay {
                if settings {
                    Button {
                        settings = false
                        moreActions = false
                    } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("关闭浮层")
                }
            }
            .overlay(alignment: .topLeading) {
                HStack {
                    LyricsChromeButton(label: "退出歌词页", action: close) {
                        SonoIcon(name: "icon-chevron-down", size: SonoDesktopTokens.SvgSize.s24)
                    }
                    Spacer()
                    LyricsChromeButton(label: "歌词设置", action: { moreActions = false; settings.toggle() }) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: SonoDesktopTokens.SymbolSize.control))
                            .foregroundStyle(Color(nsColor: ink.primary))
                    }
                }
                .environment(\.lyricsInk, ink)
                .padding(.horizontal, SonoChromeMetrics.horizontalInset)
                .padding(.top, SonoChromeMetrics.topInset)
                .frame(width: size.width, alignment: .topLeading)
            }
            .overlay(alignment: .topTrailing) {
                if settings {
                    let top = SonoChromeMetrics.topInset + SonoChromeMetrics.buttonSize + 8
                    let inset = SonoChromeMetrics.horizontalInset
                    LyricsWindowPanel(width: min(320, max(0, size.width - 2 * inset)),
                                      height: max(0, size.height - top - inset)) {
                            VStack(alignment:.leading,spacing:SonoDesktopTokens.Spacing.s16) {
                                SonoThemeSegments("模式", selection: Binding(
                                    get: { preferredMode.preference },
                                    set: { preferredMode = $0 }
                                ), options: LyricsPageMode.selectable) {
                                    $0.title
                                }
                                .zIndex(1)
                                Divider()
                                Button { settings = false; choosing = true } label: {
                                    HStack {
                                        VStack(alignment:.leading,spacing:SonoDesktopTokens.Spacing.s4) {
                                            Text("选择歌词")
                                            Text(lyrics.source + (lyrics.document.wordTimed ? " · 逐字" : lyrics.document.lines.isEmpty ? "" : " · 逐句"))
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName:"chevron.right").foregroundStyle(.secondary)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                if session.audio.currentUsesNeteaseCloud {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text("选择音质")
                                            Spacer()
                                            Text("云盘").foregroundStyle(.secondary)
                                        }
                                        .disabled(true)
                                        Text("当前：" + session.audio.currentQualityDescription(.netease))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                } else if let platform = session.audio.current?.online?.platform {
                                    AudioQualityControl(session: session, online: session.online, platform: platform, compact: true)
                                } else {
                                    HStack {
                                        Text("选择音质")
                                        Spacer()
                                        Text("本地文件").foregroundStyle(.secondary)
                                    }.disabled(true)
                                }
                                Divider()
                                #if !SONO_RELEASE_CANDIDATE
                                if !lyricsOnly {
                                    VStack(alignment: .leading, spacing: SonoDesktopTokens.Spacing.s8) {
                                        Text("封面")
                                        SonoThemeSegments("边缘效果", selection: $session.lyricsCoverFade, options: [false, true]) {
                                            $0 ? "淡出边缘" : "硬边"
                                        }
                                        if session.lyricsCoverFade {
                                            HStack {
                                                ForEach(LyricsCoverEdges.directions, id: \.self) { direction in
                                                    Toggle(direction.title, isOn: Binding(
                                                        get: { selectedEdges(stacked: classic).contains(direction) },
                                                        set: { enabled in
                                                            var edges = selectedEdges(stacked: classic)
                                                            if enabled { edges.insert(direction) }
                                                            else { edges.remove(direction) }
                                                            session.lyricsCoverCustomEdges = edges
                                                        }
                                                    )).toggleStyle(.checkbox)
                                                }
                                            }
                                            if session.lyricsCoverCustomEdges != nil {
                                                Button("按布局自动") {
                                                    session.lyricsCoverCustomEdges = nil
                                                }
                                                .font(.caption)
                                            }
                                        }
                                        SonoThemeSegments("竖排封面尺寸", selection: $coverFill, options: [false, true]) {
                                            $0 ? "填充到左右边缘" : "保持现状"
                                        }
                                    }
                                    Divider()
                                }
                                #endif
                                if isLightCover || artwork.analysis?.textureArtwork != nil {
                                    VStack(alignment: .leading, spacing: SonoDesktopTokens.Spacing.s8) {
                                        Text("背景色")
                                        HStack(spacing: SonoDesktopTokens.Spacing.s8) {
                                            SonoThemeSegments("背景色", selection: Binding(
                                                get: { isLightCover ? lightPalette : (darkWebBackground ? .texture : .artwork) },
                                                set: { style in
                                                    if isLightCover { paletteStyle = style.rawValue }
                                                    else { darkWebBackground = style == .texture }
                                                }
                                            ), options: LyricsLightPaletteStyle.allCases, showsLabel: false, title: \.title)
                                            Toggle("自动匹配",isOn:$autoMatch).toggleStyle(.checkbox)
                                        }
                                        if isLightCover && lightPalette == .texture {
                                            SonoThemeSegments("纹理效果", selection: Binding(
                                                get: { textureAppearance }, set: { textureStyle = $0.rawValue }
                                            ), options: LyricsTextureStyle.allCases, showsLabel: false, title: \.title)
                                                .disabled(autoMatch)
                                        }
                                    }
                                }
                                SonoThemeSegments("背景动效", selection: $backgroundDynamic, options: [false, true]) { $0 ? "动态" : "静态" }
                                Toggle("随音乐律动",isOn:$musicMotion).toggleStyle(.switch).disabled(!backgroundDynamic)
                                #if !SONO_RELEASE_CANDIDATE
                                if backgroundDynamic && musicMotion {
                                    SonoThemeSegments("律动风格", selection: $motionStyle, options: LyricsMusicMotionStyle.allCases.map(\.rawValue)) {
                                        (LyricsMusicMotionStyle(rawValue: $0) ?? .balanced).title
                                    }
                                    VStack(alignment:.leading,spacing:SonoDesktopTokens.Spacing.s8) {
                                        Text("律动强度")
                                        Slider(value:$motionStrength,in:0...1).accessibilityLabel("律动强度")
                                        HStack { Text("轻微"); Spacer(); Text("明显") }.font(.caption).foregroundStyle(.secondary)
                                    }
                                    Button("恢复默认") { motionStyle = LyricsMusicMotionStyle.balanced.rawValue; motionStrength = 0.5 }
                                        .font(.caption)
                                }
                                #endif
                            }
                            .transaction { $0.animation = nil }
                    }
                    .padding(.top, top)
                    .padding(.trailing, inset)
                }
            }
            .onChange(of: moreActions) { _, open in if open { settings = false } }
            .onChange(of: track?.id) { _, _ in moreActions = false }
            .onChange(of: automaticFill ? textPlacement : nil, initial: true) { _, new in presentSlot(new) }
            .onChange(of: size.height, initial: true) { _, height in
                bottomMetadataVisible = LyricsPageLayout.showsBottomMetadata(height: height, previouslyVisible: bottomMetadataVisible)
            }
            .onChange(of: narrow, initial: true) { _, value in wasStacked = value }
            .onChange(of: track) { _, value in artwork.loadTrack(value) }
            .onReceive(NotificationCenter.default.publisher(for: AlbumCoverPreferences.changed)) { _ in artwork.loadTrack(track) }
        }
        .onAppear { lyrics.load(track,online:session.online) }
        .onChange(of:track?.id) { _,_ in lyrics.load(track,online:session.online) }
        .onDisappear { session.audio.setAnalysisEnabled(false); artwork.stop() }
        .sheet(isPresented:$choosing) { LyricsChooser(lyrics:lyrics,session:session).frame(width:820,height:620) }
        .onDrop(of:[UTType.fileURL],isTargeted:nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass:URL.self) { url,_ in
                guard let url else { return }; Task { @MainActor in importFile(url) }
            }; return true
        }
    }
    private func importFile(_ url:URL) {
        guard let track else { return }
        let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do { try lyrics.select(text:(url.pathExtension.lowercased() == "krc" ? try LyricProviders.krc(Data(contentsOf:url)) : try String(contentsOf:url,encoding:.utf8)),format:url.pathExtension.lowercased(),source:url.lastPathComponent,track:track) } catch { lyrics.error = error.localizedDescription }
    }
}

private struct LyricsChromeButton<Icon: View>: View {
    let label: String
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon
    var body: some View {
        Button(action: action) {
            icon()
                .frame(width: SonoChromeMetrics.buttonSize, height: SonoChromeMetrics.buttonSize)
                .contentShape(Circle())
        }
        .buttonStyle(LyricsChromeButtonStyle())
        .help(label)
        .accessibilityLabel(label)
        .environment(\.sonoGlassDensity, .clear)
    }
}

private struct LyricsChromeButtonStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.8 : 1)
            .background {
                if hovered && !configuration.isPressed {
                    Color.clear.chromeSurface().allowsHitTesting(false)
                }
            }
            .onHover { inside in
                hovered = inside
                (inside ? NSCursor.pointingHand : NSCursor.arrow).set()
            }
    }
}

private struct LyricsWindowPanel<Content: View>: View {
    let width: CGFloat
    let height: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var contentHeight: CGFloat?

    var body: some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(SonoDesktopTokens.Spacing.s20)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: width, height: min(height, contentHeight ?? height))
        .glass(radius: SonoDesktopTokens.Radius.large)
    }
}

private struct LyricsPlaybackDock<Controls: View>: View {
    static var height: CGFloat { LyricsDockMetrics.height }
    let pinned: Bool
    @Binding var collapsed: Bool
    let collapseProgress: CGFloat
    let controls: (Bool) -> Controls
    @State private var hovering = false
    private var shouldCollapse: Bool { !hovering && !pinned }

    var body: some View {
        ZStack(alignment:.top) {
            LyricsDockHoverRegion { hovering = $0 }
            controls(collapseProgress < 0.99)
                .frame(height:Self.height)
                .offset(y:collapseProgress * LyricsDockMetrics.collapsedOffset)
        }
            .frame(height:Self.height)
            .contentShape(Rectangle())
            .task(id: shouldCollapse) {
                guard shouldCollapse else { collapsed = false; return }
                do { try await Task.sleep(for: .seconds(2)) }
                catch { return }
                collapsed = true
            }
    }
}

private struct LyricsDockHoverRegion: NSViewRepresentable {
    let changed: (Bool) -> Void
    func makeNSView(context: Context) -> Region { Region(changed:changed) }
    func updateNSView(_ view: Region, context: Context) { view.changed = changed }

    final class Region: NSView {
        var changed: (Bool) -> Void
        private var area: NSTrackingArea?
        private var inside = false
        init(changed: @escaping (Bool) -> Void) { self.changed = changed; super.init(frame:.zero) }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func updateTrackingAreas() {
            if let area { removeTrackingArea(area) }
            let next = NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.mouseMoved,.activeAlways,.inVisibleRect,.enabledDuringMouseDrag],owner:self,userInfo:nil)
            addTrackingArea(next); area = next
            super.updateTrackingAreas()
            updatePointer()
        }
        override func layout() { super.layout(); updatePointer() }
        override func mouseEntered(with event: NSEvent) { report(true) }
        override func mouseExited(with event: NSEvent) { report(false) }
        override func mouseMoved(with event: NSEvent) { updatePointer() }
        private func updatePointer() {
            guard let window else { return }
            report(bounds.contains(convert(window.mouseLocationOutsideOfEventStream,from:nil)))
        }
        private func report(_ value: Bool) {
            guard value != inside else { return }
            inside = value
            DispatchQueue.main.async { [weak self] in self?.changed(value) }
        }
    }
}

private struct LyricsChooser: View {
    @ObservedObject var lyrics:LyricsState; @ObservedObject var session:PlayerSession
    @Environment(\.dismiss) private var dismiss
    @State private var boundTrackID: String?
    @State private var requestID = UUID()
    @State private var requestTask: Task<Void,Never>?
    @State private var selectedSource = LyricSource.qq
    @FocusState private var queryFocused: Bool
    @State private var query = ""; @State private var results:[LyricCandidate] = []; @State private var preview:LyricDocument?; @State private var page = 1; @State private var more = false; @State private var busy = false; @State private var failure:String?
    var body: some View {
        VStack(alignment:.leading,spacing:SonoDesktopTokens.Spacing.s16) {
            HStack { Text("选择歌词").font(.title2); Spacer(); Button("完成") { dismiss() } }
            SonoThemeSegments("歌词来源", selection: $selectedSource, options: LyricSource.allCases, title: \.title)
                .onChange(of: selectedSource) { _, _ in search(reset: true) }
            HStack {
                TextField("搜索曲名、歌手或歌词", text: $query)
                    .textFieldStyle(.plain)
                    .focused($queryFocused)
                    .focusEffectDisabled()
                    .onSubmit { search(reset: true) }
                    .padding(.horizontal, SonoDesktopTokens.Spacing.s12)
                    .frame(height: SonoDesktopTokens.Component.control)
                    .background(Color(nsColor: .textBackgroundColor), in: Capsule())
                    .overlay { Capsule().strokeBorder(Color(nsColor: SonoGeneratedColors.interfaceBorder), lineWidth: SonoDesktopTokens.Border.standard) }
                    .overlay { SonoSearchFocusRing(focused: queryFocused) }
                Button("搜索") { search(reset: true) }.disabled(busy)
            }
            HStack { Button("导入歌词文件") { importFile() }; Button("恢复自动选择") { if let track = session.audio.current { do { try lyrics.reset(track,online:session.online); dismiss() } catch { failure = error.localizedDescription } } } }
            HStack {
                Button("导入翻译 LRC") { importAuxiliary(roman:false) }
                Button("导入音译 LRC") { importAuxiliary(roman:true) }
                Button("移除翻译") { removeAuxiliary(roman:false) }
                Button("移除音译") { removeAuxiliary(roman:true) }
            }.font(.caption)
            if busy { ProgressView().controlSize(.small) }
            if let failure { Text(failure).foregroundStyle(Color(nsColor: SonoGeneratedColors.interfaceError)).font(.caption) }
            HSplitView {
                List(results) { item in Button { fetch(item) } label: { VStack(alignment:.leading) { Text(item.title + " · \(item.score)%"); Text(item.artist + " · " + item.album).font(.caption).foregroundStyle(.secondary); Text(item.duration > 0 ? "\(Int(item.duration)) 秒" : "社区歌词").font(.caption2).foregroundStyle(.secondary) }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle()) }.buttonStyle(.plain) }
                ScrollView { Text(previewText).font(.system(size:SonoDesktopTokens.FontSize.body)).frame(maxWidth:.infinity,alignment:.leading).padding() }.frame(minWidth:230)
            }
            HStack { if more { Button("下一页") { search(reset:false) } }; Spacer(); Button("使用这份歌词") { apply() }.disabled(preview == nil) }
        }.padding(SonoDesktopTokens.Spacing.s24).onAppear { query = session.audio.current?.title ?? ""; boundTrackID = session.audio.current?.id }.onChange(of:session.audio.current?.id) { _,_ in requestTask?.cancel(); requestID = UUID(); preview = nil; dismiss() }.onDisappear { requestTask?.cancel(); requestID = UUID() }
    }
    private var previewText:String { guard let parsed = preview else { return "选择结果预览歌词" }; return (parsed.wordTimed ? "逐字歌词\n\n" : "逐句歌词\n\n") + parsed.lines.map { $0.text + ($0.translation.isEmpty ? "" : "\n"+$0.translation) + ($0.romanization.isEmpty ? "" : "\n"+$0.romanization) }.joined(separator:"\n\n") }
    private func search(reset:Bool) {
        guard let track=session.audio.current else { return }
        requestTask?.cancel(); busy=true; failure=nil; if reset { page=1; results=[] }; let q=query,p=page,token=UUID(),source=selectedSource; requestID=token; preview=nil
        requestTask = Task { do { let items=try await lyrics.providers.search(source,query:q,page:p,track:track,online:session.online); if requestID==token { results=items; more=items.count==20; page=p+1 } } catch { if requestID==token { failure=error.localizedDescription } }; if requestID==token { busy=false } }
    }
    private func fetch(_ item:LyricCandidate) {
        requestTask?.cancel(); busy=true; preview=nil; let token=UUID(); requestID=token
        requestTask = Task { do { let doc=try await lyrics.providers.fetch(item,online:session.online); if requestID==token { preview=doc } } catch { if requestID==token { failure=error.localizedDescription } }; if requestID==token { busy=false } }
    }
    private func importAuxiliary(roman:Bool) {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [UTType(filenameExtension:"lrc") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url, let track = session.audio.current, track.id == boundTrackID else { return }
        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        do { try lyrics.auxiliary(text:(url.pathExtension.lowercased() == "krc" ? try LyricProviders.krc(Data(contentsOf:url)) : try String(contentsOf:url,encoding:.utf8)),romanization:roman,track:track) } catch { failure = error.localizedDescription }
    }
    private func removeAuxiliary(roman:Bool) {
        guard let track = session.audio.current, track.id == boundTrackID else { return }
        do { try lyrics.auxiliary(text:"",romanization:roman,track:track) } catch { failure = error.localizedDescription }
    }
    private func apply() { guard let preview, let track=session.audio.current,track.id==boundTrackID else { return }; do { try lyrics.select(document:preview,source:selectedSource.title,track:track); dismiss() } catch { failure=error.localizedDescription } }
    private func importFile() { let panel = NSOpenPanel(); panel.allowedContentTypes = LyricsParser.formats.compactMap { UTType(filenameExtension:$0) }; guard panel.runModal() == .OK, let url = panel.url, let track = session.audio.current else { return }; let scope = url.startAccessingSecurityScopedResource(); defer { if scope { url.stopAccessingSecurityScopedResource() } }; do { try lyrics.select(text:(url.pathExtension.lowercased() == "krc" ? try LyricProviders.krc(Data(contentsOf:url)) : try String(contentsOf:url,encoding:.utf8)),format:url.pathExtension.lowercased(),source:url.lastPathComponent,track:track); dismiss() } catch { failure = error.localizedDescription } }
}

/// Allocate the available line to artist and album without leaving unused artist slots.
struct LyricsSongMetadata: View {
    let track: LocalTrack?
    let size: CGFloat
    let ink: LyricsInk
    let openAlbum: (LocalTrack) -> Void
    let openArtist: (OnlineArtist) -> Void
    var centering: CGFloat = 0
    var prioritizesAlbum = false

    var body: some View {
        GeometryReader { geometry in
            let artist = track?.artist ?? ""
            let album = track?.album ?? ""
            let artistMeasured = ceil(SonoTypography.width(artist, size: size))
            let albumMeasured = ceil(SonoTypography.width(album, size: size))
            let showsSeparator = !artist.isEmpty && !album.isEmpty
            let dotDiameter = size * 0.16
            let separatorWidth = showsSeparator ? dotDiameter + 2 * SonoDesktopTokens.Spacing.s12 : 0
            let textBudget = max(0, geometry.size.width - separatorWidth)
            let reservedAlbumWidth = prioritizesAlbum ? max(0, textBudget - min(artistMeasured, ceil(SonoTypography.width("…", size: size)))) : textBudget * 0.4
            let artistWidth = min(artistMeasured, max(0, textBudget - min(albumMeasured, reservedAlbumWidth)))
            let albumWidth = min(albumMeasured, max(0, textBudget - artistWidth))
            HStack(spacing: SonoDesktopTokens.Spacing.s0) {
                LyricsArtistNames(track: track, size: size, ink: ink, select: openArtist)
                    .frame(width: artistWidth, alignment: .leading)
                if showsSeparator {
                    Circle().fill(Color(nsColor: ink.secondary))
                        .frame(width: dotDiameter, height: dotDiameter)
                        .padding(.horizontal, SonoDesktopTokens.Spacing.s12)
                        .accessibilityHidden(true)
                }
                if !album.isEmpty {
                    ConsoleReadingText(text: album, size: size, weight: SonoDesktopTokens.FontWeight.regular, color: ink.secondary,
                                       action: track?.online?.albumID.isEmpty == false ? { if let track { openAlbum(track) } } : nil,
                                       highlightsOnHover: true, hoverColor: ink.primary)
                        .frame(width: albumWidth, alignment: .leading)
                }
            }.frame(height: geometry.size.height)
                .offset(x:max(0, geometry.size.width - artistWidth - albumWidth - separatorWidth) * centering / 2)
        }
    }
}

struct LyricsArtistNames: View {
    let track: LocalTrack?
    let size: CGFloat
    let ink: LyricsInk
    var opensUpward = false
    let select: (OnlineArtist) -> Void
    @ViewState private var expanded = false
    private var artists: [OnlineArtist] {
        guard let track, let info = track.online else { return [] }
        if let artists = info.artists, !artists.isEmpty { return artists }
        return info.artistID.isEmpty ? [] : [OnlineArtist(id: info.artistID, name: track.artist)]
    }
    var body: some View {
        GeometryReader { geometry in
            let names = artists
            let rowHeight = geometry.size.height
            let text = names.isEmpty ? (track?.artist ?? "") : names.map(\.name).joined(separator: " / ")
            Group {
                if names.count > 1 && SonoTypography.width(text, size: size) <= geometry.size.width {
                    HStack(spacing: SonoDesktopTokens.Spacing.s0) {
                        ForEach(Array(names.enumerated()), id: \.offset) { index, artist in
                            if index > 0 { Text(" / ").font(SonoTypography.font(size: size)).foregroundStyle(Color(nsColor: ink.secondary)) }
                            ConsoleReadingText(text: artist.name, size: size, weight: SonoDesktopTokens.FontWeight.regular, color: ink.secondary,
                                               action: { select(artist) }, highlightsOnHover: true, hoverColor: ink.primary)
                                .frame(width: ceil(SonoTypography.width(artist.name, size: size)), alignment: .leading)
                        }
                    }
                } else {
                    ConsoleReadingText(text: text, size: size, weight: SonoDesktopTokens.FontWeight.regular, color: ink.secondary,
                                       action: names.isEmpty ? nil : {
                                           if names.count > 1 { expanded.toggle() }
                                           else if let artist = names.first { select(artist) }
                                       }, highlightsOnHover: !names.isEmpty, hoverColor: ink.primary)
                }
            }.overlay(alignment: .topLeading) {
                if expanded {
                    VStack(alignment: .leading, spacing: SonoDesktopTokens.Spacing.s12) {
                        HStack {
                            Text("选择歌手").font(.headline)
                            Spacer()
                            Button { expanded = false } label: { Image(systemName: "xmark") }.accessibilityLabel("关闭歌手选择")
                        }
                        ForEach(names) { artist in
                            Button(artist.name) { expanded = false; select(artist) }
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.buttonStyle(.plain).padding(SonoDesktopTokens.Spacing.s20).frame(width: opensUpward ? 260 : min(300, geometry.size.width))
                        .background(Color(nsColor: SonoGeneratedColors.lyricsPanel), in: RoundedRectangle(cornerRadius: 20))
                        .foregroundStyle(Color(nsColor: SonoGeneratedColors.primaryText)).shadow(color: Color(nsColor: SonoGeneratedColors.lyricsShadow), radius: SonoGeneratedColors.lyricsPanelShadowBlur / 2, x: SonoGeneratedColors.lyricsPanelShadowX, y: SonoGeneratedColors.lyricsPanelShadowY)
                        .alignmentGuide(.top) { dimensions in
                            opensUpward ? dimensions.height + 8 : -rowHeight - 8
                        }
                }
            }
        }.onChange(of: track?.id) { _, _ in expanded = false }
    }
}
