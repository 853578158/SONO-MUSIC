import AppKit

@MainActor func capsuleSelectionMotionTests() throws {
    try check(CapsuleSourceSelection.resolve(requested:"playlist/new",displayed:"local") == "playlist/new")
    try check(CapsuleSourceSelection.resolve(requested:nil,displayed:"playlist/new") == "playlist/new")
    try check(CapsuleSourceSelection.resolve(requested:nil,displayed:"album/a") == nil)
    try check(CapsuleSourceSelection.resolve(requested:nil,displayed:"search/combined/query") == "search")
    try check(CapsuleSourceSelection.resolve(requested:"search/songs/new",displayed:"playlist/old") == "search")
    try check(CapsuleSourceSelection.resolve(requested:"playlist/new",displayed:"search/query") == "playlist/new")
    let browser = MusicBrowser()
    browser.switchSource("artist/a", intent: .catalog, fromSearchSuggestion: true)
    try check(browser.location.isSearchDetail)
    browser.switchSource("artist/a/albums", intent: .replace)
    browser.switchSource("album/b", intent: .push)
    try check(browser.location.isSearchDetail)
    browser.back()
    try check(browser.sourceKey == "artist/a/albums" && browser.location.isSearchDetail)
    browser.switchSource("local", intent: .root)
    browser.switchSource("artist/a", intent: .catalog)
    try check(!browser.location.isSearchDetail)
    let window = NSWindow(contentRect:CGRect(x:0,y:0,width:400,height:400),styleMask:[.borderless],backing:.buffered,defer:false)
    window.isReleasedWhenClosed = false
    let root = NSView(frame:CGRect(x:0,y:0,width:400,height:400))
    let canvas = BrowseCanvas(frame:root.bounds)
    let icon = NSButton(frame:CGRect(x:80,y:80,width:60,height:60))
    window.contentView = root; root.addSubview(canvas); root.addSubview(icon)
    let point = canvas.convert(CGPoint(x:110,y:110),from:root)
    try check(!canvas.validationOwnsPointer(point))
    icon.isHidden = true
    try check(canvas.validationOwnsPointer(point))
    canvas.dispose(); window.close()
    print("PASS foreground input ownership: icon blocks underlying scene, hiding icon restores scene input")
    try searchScopeInteractionTests()
}

@MainActor func searchScopeInteractionTests() throws {
    for name in ["search-scope-global", "search-scope-playlist", "search-scope-global-selected", "search-scope-playlist-selected"] {
        try check(SonoAssets.image(name) != nil)
    }
}
