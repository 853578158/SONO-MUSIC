/// Search chrome state belongs to the window. Browsing and online results have
/// their own owners and can outlive the search field's presentation.
struct SearchPresentation {
    var expanded = false
    var focused = false
    var suggestionIndex = -1
    var suggestionScrollIndex: Int?
    var pendingCollection: String?
    private(set) var caretRequest = 0

    mutating func draftDidChange() {
        suggestionIndex = -1
        pendingCollection = nil
    }

    mutating func requestFocus() {
        suggestionIndex = -1
        focused = true
        caretRequest &+= 1
    }

    mutating func collapse() {
        draftDidChange()
        focused = false
        expanded = false
    }

    mutating func moveSuggestion(by direction: Int, count: Int) {
        suggestionIndex = (suggestionIndex + direction + count) % count
        suggestionScrollIndex = suggestionIndex
    }

    func canFinishCollection(source: String, page: String?, pageIsReady: Bool, isCollection: Bool) -> Bool {
        guard let pendingCollection else { return false }
        return source == pendingCollection && page == pendingCollection && pageIsReady && isCollection
    }
}
