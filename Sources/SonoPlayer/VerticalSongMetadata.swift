import SwiftUI

struct VerticalSongMetadata: View {
    let track: LocalTrack
    let height: CGFloat
    let ink: LyricsInk
    let openArtist: (OnlineArtist) -> Void
    let openAlbum: (LocalTrack) -> Void

    @State private var choosingArtist = false
    private let size = SonoDesktopTokens.FontSize.itemTitle

    private var artists: [OnlineArtist] {
        guard let online = track.online else { return [] }
        let namedArtists = (online.artists ?? []).filter {
            !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if !namedArtists.isEmpty { return namedArtists }
        return online.artistID.isEmpty ? [] : [OnlineArtist(id: online.artistID, name: track.artist)]
    }

    static func textBudget(height: CGFloat, hasArtist: Bool, hasAlbum: Bool, dot: CGFloat) -> CGFloat {
        let groupGap: CGFloat = hasArtist || hasAlbum ? SonoDesktopTokens.Spacing.s24 : 0
        let separator: CGFloat = hasArtist && hasAlbum ? dot + 2 * SonoDesktopTokens.Spacing.s12 : 0
        return max(0, height - groupGap - separator)
    }

    var body: some View {
        let artist = artists.isEmpty ? track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            : artists.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: " / ")
        let album = track.album
        let dot = size * 0.16
        let budget = Self.textBudget(height: height, hasArtist: !artist.isEmpty, hasAlbum: !album.isEmpty, dot: dot)
        let lengths = [
            SonoTypography.width(VerticalMetadataText.normalize(track.title), size: size, weight: .semibold),
            SonoTypography.width(VerticalMetadataText.normalize(artist), size: size),
            SonoTypography.width(VerticalMetadataText.normalize(album), size: size)
        ].map { ceil($0) }
        let weights: [CGFloat] = [0.40, 0.25, 0.35]
        let baseline = zip(lengths, weights).map { min($0.0, budget * $0.1) }
        let spare = max(0, budget - baseline.reduce(0, +))
        let unmet = zip(lengths, baseline).map { $0.0 - $0.1 }
        let totalUnmet = unmet.reduce(0, +)
        let limits = zip(baseline, unmet).map {
            $0.0 + (totalUnmet > 0 ? min($0.1, spare * $0.1 / totalUnmet) : 0)
        }
        VStack(spacing: SonoDesktopTokens.Spacing.s0) {
            VerticalMetadataField(text: track.title, limit: limits[0], weight: .semibold, color: ink.titleTransport)
            if !artist.isEmpty || !album.isEmpty {
                Spacer().frame(height: SonoDesktopTokens.Spacing.s24)
            }
            if !artist.isEmpty {
                VerticalMetadataField(text: artist, limit: limits[1], weight: .regular, color: ink.secondary, hoverColor: ink.primary,
                                      action: artists.isEmpty ? nil : {
                    if artists.count == 1, let artist = artists.first { openArtist(artist) }
                    else { choosingArtist = true }
                })
                .popover(isPresented: $choosingArtist, arrowEdge: .trailing) {
                    VStack(alignment: .leading, spacing: SonoDesktopTokens.Spacing.s12) {
                        Text("选择歌手").font(.headline)
                        ForEach(artists) { artist in
                            Button(artist.name) { choosingArtist = false; openArtist(artist) }
                        }
                    }.padding(SonoDesktopTokens.Spacing.s20)
                }
            }
            if !artist.isEmpty && !album.isEmpty {
                Circle().fill(Color(nsColor: ink.secondary))
                    .frame(width: dot, height: dot)
                    .padding(.vertical, SonoDesktopTokens.Spacing.s12)
                    .accessibilityHidden(true)
            }
            if !album.isEmpty {
                VerticalMetadataField(text: album, limit: limits[2], weight: .regular, color: ink.secondary, hoverColor: ink.primary,
                                      action: track.online?.albumID.isEmpty == false ? { openAlbum(track) } : nil)
            }
        }
    }
}

enum VerticalMetadataText {
    static func normalize(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

}

private struct VerticalMetadataField: View {
    let text: String
    let limit: CGFloat
    let weight: Font.Weight
    let color: NSColor
    var hoverColor: NSColor?
    var action: (() -> Void)?

    private let size = SonoDesktopTokens.FontSize.itemTitle

    var body: some View {
        let line = VerticalMetadataText.normalize(text)
        ConsoleReadingText(text: line, size: size, weight: weight, color: color, action: action,
                           highlightsOnHover: hoverColor != nil, hoverColor: hoverColor, clockwise: true)
            .frame(width: SonoChromeMetrics.buttonSize, height: limit)
            .help(text)
    }
}
