import AppKit
import Combine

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
            button.action = #selector(statusItemPressed)
            button.sendAction(on: [.leftMouseDown])
            button.setAccessibilityLabel("打开 SONO MUSIC")
        }
    }

    @objc private func statusItemPressed() {
        guard NSApp.currentEvent?.type == .leftMouseDown, let window = content.window else {
            content.openPlayerWindow()
            return
        }
        let frame = window.convertToScreen(content.convert(content.bounds, to: nil))
        content.activate(atX: NSEvent.mouseLocation.x - frame.minX)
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
    private let lyric = NSTextField(labelWithString: "")
    private let previous = NSButton()
    private let play = NSButton()
    private let next = NSButton()
    private let logo = NSButton()
    private var hovering = false
    private var hoverArea: NSTrackingArea?
    private var timer: Timer?
    private var updates: AnyCancellable?

    init(session: PlayerSession, openWindow: @escaping () -> Void) {
        self.session = session
        self.openWindow = openWindow
        super.init(frame: .zero)
        lyric.font = .systemFont(ofSize: 12, weight: .medium)
        lyric.alignment = .center
        lyric.lineBreakMode = .byTruncatingTail
        addSubview(lyric)
        configure(previous, "上一曲", "backward.end.fill", #selector(goBack))
        configure(play, "播放", "play.fill", #selector(togglePlayback))
        configure(next, "下一曲", "forward.end.fill", #selector(goForward))
        configure(logo, "打开 SONO MUSIC", "music.note", #selector(reopen))
        if let artwork = SonoAssets.image("sono-logo") {
            // Draw the existing SVG at the display's backing resolution.
            logo.image = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { bounds in
                artwork.draw(in: bounds)
                return true
            }
        }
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
        addSubview(button)
    }

    override func layout() {
        super.layout()
        let width = bounds.width - 26
        lyric.frame = NSRect(x: 4, y: (bounds.height - 16) / 2, width: max(0, width - 8), height: 16)
        logo.frame = NSRect(x: width, y: 0, width: 26, height: bounds.height)
        for (index, button) in [previous, play, next].enumerated() {
            let step = width / 3
            button.frame = NSRect(x: CGFloat(index) * step, y: 0, width: step, height: bounds.height)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; refresh() }
    override func mouseExited(with event: NSEvent) { hovering = false; refresh() }

    private func refresh() {
        let showControls = hovering || NSWorkspace.shared.isVoiceOverEnabled
        lyric.isHidden = showControls
        for button in [previous, play, next] { button.isHidden = !showControls }
        previous.isEnabled = !session.history.isEmpty
        next.isEnabled = !session.queue.isEmpty
        let audio = session.audio
        play.isEnabled = audio.current != nil || !session.queue.isEmpty || !session.tracks.isEmpty || audio.isLoading
        let label = audio.isPlaying ? "暂停" : "播放"
        play.setAccessibilityLabel(label)
        play.toolTip = label
        play.image = NSImage(systemSymbolName: audio.isPlaying ? "pause.fill" : "play.fill", accessibilityDescription: nil)

        if !showControls { refreshLyric() }
        if audio.isPlaying && !showControls {
            if timer == nil {
                let timer = Timer(timeInterval: 1.0 / 15, target: self, selector: #selector(refreshLyric), userInfo: nil, repeats: true)
                self.timer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    @objc private func refreshLyric() {
        let audio = session.audio
        let time = audio.preciseTime()
        guard let line = session.lyrics.menuBarLine(trackID: audio.current?.id, at: time) else {
            lyric.stringValue = audio.current?.title ?? "SONO MUSIC"
            return
        }
        let text = NSMutableAttributedString()
        for word in line.words {
            let progress = word.timed ? LyricTiming.wordProgress(word, at: time) : 0
            let count = Int((Double(word.text.count) * progress).rounded(.down))
            text.append(NSAttributedString(string: String(word.text.prefix(count)), attributes: [.foregroundColor: NSColor.controlAccentColor]))
            text.append(NSAttributedString(string: String(word.text.dropFirst(count))))
        }
        lyric.attributedStringValue = text
    }

    // NSStatusBarButton owns mouse dispatch in the system menu bar.
    // The child controls provide drawing and share the same action methods.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func openPlayerWindow() { openWindow() }

    func activate(atX x: CGFloat) {
        guard let button = [previous, play, next, logo].first(where: {
            !$0.isHidden && x >= $0.frame.minX && x < $0.frame.maxX
        }), button.isEnabled else { return }
        if button === previous { goBack() }
        else if button === play { togglePlayback() }
        else if button === next { goForward() }
        else { reopen() }
    }

    func stop() {
        updates?.cancel()
        timer?.invalidate()
        timer = nil
    }

    @objc private func goBack() { session.step(-1) }
    @objc private func togglePlayback() { session.togglePlayback() }
    @objc private func goForward() { session.step(1) }
    @objc private func reopen() { openWindow() }
}
