import SwiftUI

struct AudioQuality: Identifiable {
    let id: String
    let title: String
    var membership = 0
    var extensionName = ""

    static let automatic = AudioQuality(id: "default", title: "默认最高")
}

extension OnlinePlatform {
    var qualityTitle: String { self == .qq ? "QQ 音乐" : "网易云音乐" }

    var audioQualities: [AudioQuality] {
        switch self {
        case .netease:
            [
                .init(id: "standard", title: "标准"),
                .init(id: "higher", title: "较高"),
                .init(id: "exhigh", title: "极高"),
                .init(id: "lossless", title: "无损", membership: 1),
                .init(id: "hires", title: "Hi-Res", membership: 1),
                .init(id: "jyeffect", title: "高清臻音", membership: 1),
                .init(id: "sky", title: "沉浸环绕声", membership: 2),
                .init(id: "jymaster", title: "超清母带", membership: 2)
            ]
        case .qq:
            [
                .init(id: "C400", title: "流畅 AAC", extensionName: "m4a"),
                .init(id: "M500", title: "标准", extensionName: "mp3"),
                .init(id: "M800", title: "高品质", extensionName: "mp3"),
                .init(id: "F000", title: "无损", membership: 1, extensionName: "flac"),
                .init(id: "RS01", title: "Hi-Res", membership: 2, extensionName: "flac")
            ]
        }
    }
}

struct AudioQualityControl: View {
    @ObservedObject var session: PlayerSession
    @ObservedObject var online: OnlineSession
    let platform: OnlinePlatform
    var compact = false
    @State private var unavailableQualities: Set<String> = []
    @State private var checkedTrack: OnlineTrackInfo?

    var body: some View {
        let key = online.qualityAccountKey(platform)
        let selection = online.preferredQuality(platform)
        let membership = online.qualityMembership
        let track = compact ? session.audio.current?.online : nil
        let unavailable = checkedTrack == track ? unavailableQualities : []
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(compact ? "选择音质" : platform.qualityTitle)
                Spacer()
                Menu(key == nil ? "登录后可设置" : selection.title) {
                    ForEach([AudioQuality.automatic] + platform.audioQualities) { quality in
                        Button {
                            guard online.saveQuality(quality, platform: platform) else { return }
                            session.audio.cancelPrewarm()
                            if let info = session.audio.current?.online, info.platform == platform {
                                session.audio.switchQuality {
                                    try await online.resolveSource(info, reportingFailure: false)
                                }
                            }
                        } label: {
                            let title = quality.title + (membership.map { quality.membership > $0 } == true
                                ? (quality.membership == 2 ? " · 需高级会员" : " · 需会员") : "")
                            if selection.id == quality.id { Label(title, systemImage: "checkmark") }
                            else { Text(title) }
                        }
                        .disabled(quality.membership > (membership ?? 0) || unavailable.contains(quality.id))
                    }
                }
                .menuStyle(.borderedButton)
                .menuIndicator(.visible)
                .fixedSize()
                .disabled(key == nil)
                .accessibilityLabel(compact ? "选择音质" : platform.qualityTitle + "音质")
            }
            if compact {
                Text("当前：" + session.audio.currentQualityDescription(platform))
                    .font(.caption).foregroundStyle(.secondary)
                if let notice = session.audio.notice, notice.hasPrefix("音质切换失败") {
                    Text(notice).font(.caption).foregroundStyle(.secondary)
                }
            }
            if key != nil && membership == nil {
                Button("暂时无法确认权益，重试") { Task { await online.refreshQualityMembership(platform) } }
                    .font(.caption)
            }
        }
        .task(id: key) { await online.refreshQualityMembership(platform) }
        .task(id: AvailabilityRequest(account: key, track: track)) {
            checkedTrack = nil
            unavailableQualities = []
            guard let track, track.platform == platform, key != nil else { return }
            let unavailable = await online.unavailableAudioQualities(for: track)
            guard !Task.isCancelled, online.qualityAccountKey(platform) == key,
                  session.audio.current?.online == track else { return }
            unavailableQualities = unavailable
            checkedTrack = track
        }
    }

    private struct AvailabilityRequest: Equatable {
        let account: String?
        let track: OnlineTrackInfo?
    }
}
