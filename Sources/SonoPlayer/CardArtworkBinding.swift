import Foundation

/// One card's subscription. The shared store owns transport, decoding and cache.
@MainActor
final class CardArtworkBinding {
    private(set) var token: UUID?
    private(set) var url: URL?
    private(set) var presentationKey: String?
    private(set) var requestedPixels = 0
    private var generation: UInt64 = 0
    private var awaitingResult = false

    func cancel(in store: BrowseArtworkStore, retainingPixels: Int = 0) {
        generation &+= 1
        awaitingResult = false
        requestedPixels = retainingPixels
        let previous = token
        token = nil
        store.cancel(previous)
    }

    func begin(url: URL?, presentationKey: String?, pixels: Int, in store: BrowseArtworkStore) -> UInt64 {
        cancel(in: store, retainingPixels: pixels)
        self.url = url
        self.presentationKey = presentationKey
        awaitingResult = url != nil
        return generation
    }

    func accepts(_ result: UInt64) -> Bool {
        generation == result && awaitingResult
    }

    func attach(_ token: UUID?, to result: UInt64, in store: BrowseArtworkStore) {
        if accepts(result) { self.token = token }
        else { store.cancel(token) }
    }

    func finish(_ result: UInt64) -> Bool {
        guard accepts(result) else { return false }
        token = nil
        awaitingResult = false
        return true
    }
}
