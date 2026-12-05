import AppKit
import Combine
import CoreText

@MainActor
final class MenuBarPlayback: NSObject {
    private let item: NSStatusItem
    private let content: MenuBarPlaybackView

    init(session: PlayerSession, openWindow: @escaping () -> Void) {
        item = NSStatusBar.system.statusItem(withLength: 116)
        item.autosaveName = "SonoPlayback"
        content = MenuBarPlaybackView(session: session, openWindow: openWindow)
        super.init()
        if let button = item.button {
            content.frame = button.bounds
            content.autoresizingMask = [.width, .height]
            button.addSubview(content)
            button.target = self
            button.action = #selector(statusPressed(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("SONO MUSIC")
        }
    }

    @objc private func statusPressed(_ sender: NSStatusBarButton) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            item.menu = content.logoMenu()
            sender.performClick(nil)
            item.menu = nil
            return
        }
        guard NSApp.currentEvent?.type == .leftMouseUp, let window = sender.window else { content.reopen(); return }
        let point = content.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        if content.bounds.contains(point), point.x < content.logoFrame.minX {
            content.activate(atX: point.x)
        } else {
            content.reopen()
        }
    }

    func remove() {
        content.stop()
        NSStatusBar.system.removeStatusItem(item)
    }
}

@MainActor
private final class MenuBarPlaybackView: NSView {
    private let session: PlayerSession
    private let openWindow: () -> Void
    private let logo = SonoAssets.image("sono-logo")
    var logoFrame: NSRect { NSRect(x: bounds.width - 23, y: (bounds.height - 20) / 2, width: 20, height: 20) }
    private let lyric = MenuBarLyricView()
    private let previous = NSButton()
    private let play = NSButton()
    private let next = NSButton()
    private var hovering = false
    private var hoverArea: NSTrackingArea?
    private var timer: Timer?
    private var updates: AnyCancellable?
    private var logoFocusUpdates: AnyCancellable?

    init(session: PlayerSession, openWindow: @escaping () -> Void) {
        self.session = session
        self.openWindow = openWindow
        super.init(frame: .zero)
        let notifications = NotificationCenter.default
        logoFocusUpdates = Publishers.MergeMany([
            NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
            NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification
        ].map { notifications.publisher(for: $0) })
        .sink { [weak self] _ in
            guard let self else { return }
            self.setNeedsDisplay(self.logoFrame)
        }
        addSubview(lyric)
        configure(previous, "上一曲", "backward.end.fill", #selector(goBack))
        configure(play, "播放", "play.fill", #selector(togglePlayback))
        configure(next, "下一曲", "forward.end.fill", #selector(goForward))
        updates = session.objectWillChange.merge(with: session.audio.objectWillChange, session.lyrics.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    private func configure(_ button: NSButton, _ label: String, _ symbol: String, _ action: Selector) {
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.target = self
        button.action = action
        button.setAccessibilityLabel(label)
        button.toolTip = label
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.isHidden = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width - 26
        let lyricFrame = NSRect(x: 4, y: (bounds.height - 16) / 2, width: max(0, width - 8), height: 16)
        if lyric.frame != lyricFrame { lyric.frame = lyricFrame }
        for (index, button) in [previous, play, next].enumerated() where button.superview === self {
            let step = width / 3
            let frame = NSRect(x: CGFloat(index) * step, y: 0, width: step, height: bounds.height)
            if button.frame != frame { button.frame = frame }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if let logo, dirtyRect.intersects(logoFrame) {
            let frame = backingAlignedRect(logoFrame, options: .alignAllEdgesNearest)
            let focused = NSApp.isActive && NSApp.mainWindow != nil
            logo.draw(in: frame, from: .zero, operation: .sourceOver, fraction: focused ? 1 : 0.30, respectFlipped: true,
                      hints: [.interpolation: NSImageInterpolation.high.rawValue])
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea, trackingAreas.contains(hoverArea) { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; refresh() }
    override func mouseExited(with event: NSEvent) { hovering = false; refresh() }

    private func refresh() {
        let showControls = hovering || NSWorkspace.shared.isVoiceOverEnabled
        if lyric.isHidden != showControls { lyric.isHidden = showControls }
        for button in [previous, play, next] where button.isHidden == showControls {
            if showControls { addSubview(button) } else { button.removeFromSuperview() }
            button.isHidden = !showControls
            needsLayout = true
        }
        let canGoBack = !session.history.isEmpty
        let canGoForward = !session.queue.isEmpty
        if previous.isEnabled != canGoBack { previous.isEnabled = canGoBack }
        if next.isEnabled != canGoForward { next.isEnabled = canGoForward }
        let audio = session.audio
        let canPlay = audio.current != nil || canGoForward || !session.tracks.isEmpty || audio.isLoading
        if play.isEnabled != canPlay { play.isEnabled = canPlay }
        let label = audio.isPlaying ? "暂停" : "播放"
        if play.toolTip != label {
            play.setAccessibilityLabel(label)
            play.toolTip = label
            play.image = NSImage(systemSymbolName: audio.isPlaying ? "pause.fill" : "play.fill", accessibilityDescription: nil)
        }

        if audio.isPlaying && !showControls {
            if timer == nil {
                let timer = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(refreshLyric), userInfo: nil, repeats: true)
                self.timer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        } else {
            timer?.invalidate()
            timer = nil
        }
        if !showControls { refreshLyric() }
    }

    @objc private func refreshLyric() {
        let audio = session.audio
        let time = audio.preciseTime()
        let entry = audio.isPlaying ? session.lyrics.menuBarLine(trackID: audio.current?.id, at: time) : nil
        let text = audio.isPlaying ? (entry.flatMap { $0.text.isEmpty ? nil : $0.text } ?? "...") : (audio.current?.title ?? session.displayedTrack?.title ?? "SONO MUSIC")
        lyric.update(text: text, line: entry?.line, time: time)
        if let timer {
            if lyric.scrollsWithTime {
                // A new long line may arrive while the timer is waiting for a static line to end.
                if timer.fireDate.timeIntervalSinceNow > 1.0 / 60 {
                    timer.fireDate = Date(timeIntervalSinceNow: 1.0 / 60)
                }
            } else if let next = session.lyrics.nextMenuBarBoundary(trackID: audio.current?.id, after: time) {
                timer.fireDate = Date(timeIntervalSinceNow: max(1.0 / 60, next - time))
            } else {
                timer.fireDate = .distantFuture
            }
        }
    }

    // The native status button receives clicks across the complete item.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func logoMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let track = session.audio.current ?? session.displayedTrack
        let details = [track?.title, track?.artist].compactMap { $0 }.filter { !$0.isEmpty }
        menu.addItem(withTitle: details.isEmpty ? "暂无播放歌曲" : details.joined(separator: " / "),
                     action: nil, keyEquivalent: "").isEnabled = false
        menu.addItem(.separator())
        if let track, let action = session.menuBarFavoriteAction?(track) {
            menu.addItem(SongMenuItem(SongAction(title: action.title, enabled: action.enabled) { [weak self] in
                if self?.session.online.favoriteState(for: track).isFavorite == true { self?.openWindow() }
                action.perform()
            }))
        } else {
            menu.addItem(withTitle: "收藏", action: nil, keyEquivalent: "").isEnabled = false
        }
        menu.addItem(.separator())
        for button in [previous, play, next] {
            let item = menu.addItem(withTitle: button.toolTip ?? "", action: button.action, keyEquivalent: "")
            item.target = self
            item.image = button.image
            item.isEnabled = button.isEnabled
        }
        return menu
    }

    func activate(atX x: CGFloat) {
        guard let button = [previous, play, next].first(where: {
            !$0.isHidden && x >= $0.frame.minX && x < $0.frame.maxX
        }), button.isEnabled else { return }
        if button === previous { goBack() }
        else if button === play { togglePlayback() }
        else if button === next { goForward() }
    }

    func stop() {
        logoFocusUpdates?.cancel()
        updates?.cancel()
        timer?.invalidate()
        timer = nil
    }

    @objc private func goBack() { session.step(-1) }
    @objc private func togglePlayback() { session.togglePlayback() }
    @objc private func goForward() { session.step(1) }
    @objc func reopen() { openWindow() }
}

@MainActor
private final class MenuBarLyricView: NSView {
    private static let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .medium),
        NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
    ]
    private var text = ""
    private var shaped: CTLine?
    private var fullWidth: CGFloat = 0
    private var lyricLine: LyricLine?
    private var time = 0.0
    private var drawnX: CGFloat?
    private var targetX: CGFloat = 0

    func update(text: String, line: LyricLine?, time: Double) {
        let textChanged = text != self.text
        if textChanged {
            self.text = text
            let shaped = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: Self.attributes))
            self.shaped = shaped
            fullWidth = CTLineGetTypographicBounds(shaped, nil, nil, nil)
            setAccessibilityLabel(text)
        }
        lyricLine = line
        self.time = time
        targetX = horizontalOrigin
        if textChanged || targetX != drawnX {
            needsDisplay = true
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let sizeChanged = newSize != frame.size
        super.setFrameSize(newSize)
        if sizeChanged {
            targetX = horizontalOrigin
            needsDisplay = true
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    var scrollsWithTime: Bool { lyricLine != nil && fullWidth > bounds.width }

    private var horizontalOrigin: CGFloat {
        if fullWidth <= bounds.width {
            return (bounds.width - fullWidth) / 2
        }
        if let line = lyricLine, let shaped {
            var focus = fullWidth * min(1, max(0, (time - line.start) / max(0.001, line.end - line.start)))
            if line.words.contains(where: { $0.timed }) {
                var index = 0
                var active: (word: LyricWord, start: Int, end: Int)?
                focus = 0
                for word in line.words {
                    let next = index + word.text.utf16.count
                    if word.timed && time >= word.start {
                        active = (word, index, next)
                    }
                    index = next
                }
                if let active {
                    let start = CTLineGetOffsetForStringIndex(shaped, active.start, nil)
                    let end = CTLineGetOffsetForStringIndex(shaped, active.end, nil)
                    focus = start + (end - start) * LyricTiming.wordProgress(active.word, at: time)
                }
            }
            return -min(fullWidth - bounds.width, max(0, focus - bounds.width * 0.4))
        }
        return 0
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let shaped, let context = NSGraphicsContext.current?.cgContext, bounds.width > 0 else { return }
        var ascent: CGFloat = 0, descent: CGFloat = 0
        CTLineGetTypographicBounds(shaped, &ascent, &descent, nil)
        let x = targetX
        drawnX = x
        let origin = CGPoint(x: x, y: (bounds.height - ascent - descent) / 2 + descent)
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        context.saveGState()
        defer { context.restoreGState() }
        context.textMatrix = .identity
        context.textPosition = origin
        context.setFillColor((dark ? NSColor.white : .black).cgColor)
        context.clip(to: bounds)
        CTLineDraw(shaped, context)
    }
}
