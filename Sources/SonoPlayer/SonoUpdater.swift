import AppKit
import SwiftUI
#if canImport(Sparkle)
import Sparkle
#endif

@MainActor
final class SonoUpdater: NSObject, ObservableObject {
    static let shared = SonoUpdater()

    @Published var panelOpen = false
    @Published var restartPrompt = false
    private var promptAfterPanel = false
    @Published private(set) var version: String?
    @Published private(set) var notes: String?
    @Published private(set) var status: String?
    @Published private(set) var progress: Double?
    enum Phase: Equatable {
        case idle, checking, available, downloading, cancelling, cancelled, preparing, ready, installing, failed
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var received: UInt64 = 0
    var busy: Bool { [.checking, .downloading, .cancelling, .preparing, .installing].contains(phase) }
    var ready: Bool { phase == .ready }
    var failed: Bool { phase == .failed }
    var canRetryExit: Bool {
        #if canImport(Sparkle)
        retryTermination != nil
        #else
        false
        #endif
    }

    func openReleaseHelp() {
        if let guide = Bundle.main.url(forResource: "UpdateRecovery", withExtension: "txt") {
            NSWorkspace.shared.open(guide)
        }
    }

    static let blue = Color(nsColor: NSColor(srgbRed: 0, green: 0.478431, blue: 1, alpha: 1))

    func panelDidClose() {
        if promptAfterPanel {
            promptAfterPanel = false
            restartPrompt = true
        }
    }
    let enabled = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil
    var hasUpdate: Bool { version != nil }
    var currentVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return "\(version) (\(build))"
    }

    #if canImport(Sparkle)
    private var updater: SPUUpdater?
    private enum Request {
        case check, download(String), skip(String)
    }
    private var queuedRequest: Request?
    private var activeRequest: Request?
    private var candidateBuild: String?
    private var restartChoice: ((SPUUserUpdateChoice) -> Void)?
    private var retryTermination: (() -> Void)?
    private var interactive = false
    private var cancelDownloadAction: (() -> Void)?

    private var expected: UInt64 = 0
    #endif

    func start() {
        #if canImport(Sparkle)
        guard enabled, updater == nil else { return }
        let engine = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        do {
            try engine.start()
            updater = engine
            if engine.lastUpdateCheckDate == nil {
                engine.checkForUpdatesInBackground()
            }
        } catch {
            phase = .failed
            status = "无法启动更新检查。请重新打开 Sono 后再试。"
        }
        #endif
    }

    func check() {
        #if canImport(Sparkle)
        request(.check)
        #endif
    }

    func download() {
        #if canImport(Sparkle)
        guard let candidateBuild else { return }
        request(.download(candidateBuild))
        #endif
    }

    func skip() {
        #if canImport(Sparkle)
        guard let candidateBuild else { return }
        request(.skip(candidateBuild))
        #endif
    }

    #if canImport(Sparkle)
    private func request(_ request: Request) {
        guard !busy, !ready else { return }
        if updater == nil { start() }
        guard let updater else { return }
        phase = .checking
        status = "正在检查更新"
        queuedRequest = request
        beginQueuedCheck(updater)
    }

    private func beginQueuedCheck(_ updater: SPUUpdater) {
        guard let request = queuedRequest, !updater.sessionInProgress, updater.canCheckForUpdates else { return }
        queuedRequest = nil
        activeRequest = request
        interactive = true
        updater.checkForUpdates()
    }
    #endif

    func cancelDownload() {
        #if canImport(Sparkle)
        guard phase == .downloading, let cancel = cancelDownloadAction else { return }
        cancelDownloadAction = nil
        phase = .cancelling
        status = "正在取消下载"
        cancel()
        #endif
    }

    func restart() {
        #if canImport(Sparkle)
        if let reply = restartChoice {
            restartChoice = nil
            reply(.install)
        } else {
            retryTermination?()
        }
        #endif
    }

    func later() {
        // Sparkle can install on ordinary quit while this reply is pending.
        // Keeping the reply also lets a later explicit restart request relaunch.
        restartPrompt = false
    }
}

#if canImport(Sparkle)
extension SonoUpdater: SPUUserDriver, SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        Task { @MainActor in
            beginQueuedCheck(updater)
        }
    }

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        phase = .checking
        status = "正在检查更新"
    }

    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let request = activeRequest
        activeRequest = nil
        if queuedRequest != nil, state.stage != .installing {
            reply(.dismiss)
            return
        }
        guard !item.isInformationOnlyUpdate else {
            candidateBuild = nil
            version = nil
            notes = nil
            phase = .failed
            status = "请查看 Sono 的发行页面"
            reply(.dismiss)
            return
        }

        candidateBuild = item.versionString
        version = "\(item.displayVersionString) (\(item.versionString))"
        notes = item.itemDescription?.trimmingCharacters(in: .whitespacesAndNewlines)
        interactive = state.userInitiated

        if state.stage == .installing {
            queuedRequest = nil
            showReady(toInstallAndRelaunch: reply)
        } else if case .skip(let build) = request, build == item.versionString {
            candidateBuild = nil
            version = nil
            notes = nil
            status = nil
            phase = .idle
            panelOpen = false
            reply(.skip)
        } else if case .download(let build) = request, build == item.versionString {
            phase = state.stage == .downloaded ? .preparing : .downloading
            status = state.stage == .downloaded ? "正在验证并准备更新" : "正在下载"
            reply(.install)
        } else {
            status = nil
            phase = .available
            reply(.dismiss)
        }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        let hadCandidate = candidateBuild != nil
        activeRequest = nil
        candidateBuild = nil
        version = nil
        notes = nil
        if queuedRequest == nil {
            phase = .idle
            if interactive {
                let reason = (error as NSError).userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber
                switch reason?.intValue {
                case 3, 4: status = "有新版，但当前 macOS 版本不受支持。"
                case 5: status = "有新版，但当前 Mac 硬件不受支持。"
                case 1, 2: status = hadCandidate ? "原更新已撤下或目前没有适用的更新" : "已是最新版本"
                default: status = "目前没有适用的更新"
                }
            } else {
                status = nil
            }
        }
        interactive = false
        acknowledgement()
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        let previousPhase = phase
        cancelDownloadAction = nil
        progress = nil
        restartChoice = nil
        retryTermination = nil
        activeRequest = nil
        if interactive {
            phase = .failed
            let failure = error as NSError
            let causes = Array(sequence(first: failure) { $0.userInfo[NSUnderlyingErrorKey] as? NSError }.prefix(8))
            let signatureFailed = causes.contains {
                $0.domain == SUSparkleErrorDomain && [3001, 3002].contains($0.code)
            }
            let networkFailed = causes.contains {
                $0.domain == NSURLErrorDomain && [-1001, -1003, -1004, -1005, -1009].contains($0.code)
            }
            if previousPhase == .cancelling {
                phase = .cancelled
                status = "已取消下载"
            } else if signatureFailed {
                status = "更新包签名校验失败，安装已停止。"
            } else if networkFailed {
                status = previousPhase == .downloading
                    ? "下载连接已中断。请检查网络后重新下载。"
                    : "无法连接更新服务。请检查网络后重新检查。"
            } else {
                let fallback = previousPhase == .downloading
                    ? "下载更新失败，请重试。"
                    : "更新未能完成，请重试或查看恢复帮助。"
                switch causes.first(where: { $0.domain == SUSparkleErrorDomain && [1003, 1005, 4004, 4005, 4012].contains($0.code) })?.code {
                case 1003, 1005: status = "请退出 Sono，用访达将应用移到「应用程序」或其他可写文件夹，再重新打开。"
                case 4004: status = "无法重启 Sono，请重新打开应用并检查当前版本。"
                case 4005, 4012: status = "安装失败。请检查磁盘空间和应用目录的写入权限。"
                default: status = fallback
                }
            }
        } else {
            if queuedRequest == nil { phase = candidateBuild == nil ? .idle : .available }
        }
        interactive = false
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        cancelDownloadAction = cancellation
        received = 0
        expected = 0
        progress = nil
        phase = .downloading
        status = "正在下载"
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        expected = expectedContentLength
        if expected > 0 { progress = min(Double(received) / Double(expected), 1) }
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        received += length
        if expected > 0 { progress = min(Double(received) / Double(expected), 1) }
    }

    func showDownloadDidStartExtractingUpdate() {
        cancelDownloadAction = nil
        phase = .preparing
        progress = nil
        status = "正在验证并准备更新"
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        self.progress = progress
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        phase = .ready
        progress = nil
        status = "更新已准备好"
        restartChoice = reply
        if panelOpen {
            promptAfterPanel = true
            panelOpen = false
        } else {
            restartPrompt = true
        }
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        phase = .installing
        status = "正在安装更新"
        retryTermination = applicationTerminated ? nil : retryTerminatingApplication
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        if phase == .cancelling {
            phase = .cancelled
            status = "已取消下载"
            interactive = false
        } else if busy && queuedRequest == nil && activeRequest == nil {
            phase = .idle
        }
        cancelDownloadAction = nil
        progress = nil
    }
}
#endif

struct SonoUpdateContent: View {
    @ObservedObject var updater: SonoUpdater
    var inDialog = false

    var body: some View {
        VStack(alignment: .leading, spacing: SonoDesktopTokens.Spacing.s16) {
            if let version = updater.version {
                Text(version).foregroundStyle(SonoUpdater.blue).fontWeight(.semibold)
                if inDialog { Text("当前版本 \(updater.currentVersion)").foregroundStyle(.secondary) }
            }
            if updater.hasUpdate, let notes = updater.notes, !notes.isEmpty {
                Divider()
                Text("更新内容").fontWeight(.semibold)
                if inDialog {
                    ScrollView {
                        Text(notes).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }.frame(idealHeight: 160, maxHeight: 240)
                } else {
                    Text(notes).textSelection(.enabled)
                }
            }
            if let status = updater.status { Text(status).foregroundStyle(.secondary) }
            if updater.phase == .downloading, updater.received > 0 {
                Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: updater.received), countStyle: .file))
                    .foregroundStyle(.secondary)
            }
            if updater.busy {
                if let progress = updater.progress {
                    ProgressView(value: progress) { Text(progress.formatted(.percent.precision(.fractionLength(0)))) }
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SonoUpdateActions: View {
    @ObservedObject var updater: SonoUpdater
    var inDialog = false
    var openHistory: (() -> Void)?
    @Environment(\.sonoTheme) private var theme

    @State private var hoveringDownload = false
    @FocusState private var downloadFocused: Bool

    private var rowTitle: String {
        switch updater.phase {
        case .checking: return "当前版本：" + updater.currentVersion
        case .available: return "新版本：" + (updater.version ?? "")
        case .ready: return "更新已准备好：" + (updater.version ?? "")
        case .downloading: return "正在更新"
        default: return updater.status ?? ("当前版本：" + updater.currentVersion)
        }
    }

    var body: some View {
        if inDialog {
            controls
        } else {
            VStack(alignment: .trailing, spacing: SonoDesktopTokens.Spacing.s8) {
                if let openHistory {
                    action("更新记录", perform: openHistory)
                        .padding(.trailing, SonoDesktopTokens.Spacing.s12)
                }
                if updater.enabled {
                    HStack(spacing: SonoDesktopTokens.Spacing.s8) {
                        Text(rowTitle).lineLimit(1).help(rowTitle)
                        if updater.busy && updater.phase != .downloading {
                            ProgressView().controlSize(.small)
                        }
                        Spacer(minLength: 0)
                        controls.fixedSize()
                    }
                    .frame(height: SonoDesktopTokens.Component.recommendationButton)
                    .padding(SonoDesktopTokens.Spacing.s12)
                    .background(Color(nsColor: SonoGeneratedColors.settingsCard), in: RoundedRectangle(cornerRadius: SonoDesktopTokens.Radius.large))
                }
            }.frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var controls: some View {
        HStack(spacing: SonoDesktopTokens.Spacing.s8) {
            if updater.phase == .downloading {
                if inDialog {
                    action("取消下载") { updater.cancelDownload() }
                } else {
                    let cancel = hoveringDownload || downloadFocused
                    let progress = updater.progress?.formatted(.percent.precision(.fractionLength(0))) ?? "下载中"
                    action(cancel ? "取消" : progress, primary: cancel) { updater.cancelDownload() }
                        .focused($downloadFocused).onHover { hoveringDownload = $0 }
                        .accessibilityLabel("取消下载").accessibilityValue(progress)
                }
            } else if inDialog {
                action(updater.busy ? "关闭" : "取消") { updater.panelOpen = false }.keyboardShortcut(.cancelAction)
            }
            if updater.ready {
                action("立即重启", primary: true) { updater.restart() }
            } else if updater.phase == .available {
                action(inDialog ? "跳过此版本" : "忽略") { updater.skip() }
                action("立即更新", primary: true) { updater.download() }.keyboardShortcut(.defaultAction)
                
            } else if updater.phase == .cancelled {
                action("重新下载", primary: true) { updater.download() }
            } else if updater.failed {
                if updater.hasUpdate {
                    action("重新下载", primary: true) { updater.download() }
                } else {
                    action("重新检查", primary: true) { updater.check() }
                }
                action("恢复帮助") { updater.openReleaseHelp() }
            } else if updater.canRetryExit {
                action("重试退出") { updater.restart() }
            } else if !inDialog && updater.enabled && !updater.busy {
                action("检查更新") { updater.check() }
            }
            if !inDialog && updater.phase == .checking { action("正在检查") {}.disabled(true).opacity(0.55) }
        }
    }

    private func action(_ title: String, primary: Bool = false, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title)
                .font(SonoTypography.font(size: SonoDesktopTokens.FontSize.label, weight: primary ? .bold : .regular))
                .padding(.horizontal, SonoDesktopTokens.Spacing.s12)
                .frame(minWidth: 64)
                .frame(height: SonoDesktopTokens.Component.recommendationButton)
                .foregroundStyle(primary ? Color(nsColor: theme.foreground()) : Color(nsColor: SonoGeneratedColors.navigationText))
                .background(Color(nsColor: primary ? theme.accent : SonoGeneratedColors.settingsPath), in: RoundedRectangle(cornerRadius: SonoDesktopTokens.Radius.small))
                .contentShape(Capsule())
        }.buttonStyle(.plain)
    }
}

struct SonoUpdatePanel: View {
    @ObservedObject var updater: SonoUpdater

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("发现新版本")
                    .font(SonoTypography.font(size: SonoDesktopTokens.FontSize.sectionTitle, weight: .bold))
                Spacer()
                Button { updater.panelOpen = false } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: SonoDesktopTokens.SymbolSize.control))
                        .frame(width: 32, height: 32)
                }.buttonStyle(SonoPanelCloseStyle()).accessibilityLabel("关闭更新")
            }.padding(SonoDesktopTokens.Spacing.s24)
            Divider()
            SonoUpdateContent(updater: updater, inDialog: true).padding(SonoDesktopTokens.Spacing.s24)
            Divider()
            SonoUpdateActions(updater: updater, inDialog: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(SonoDesktopTokens.Spacing.s16)
        }
        .frame(width: 560)
        .font(SonoTypography.font(size: SonoDesktopTokens.FontSize.body))
        .presentationCornerRadius(SonoDesktopTokens.Radius.window)
        .presentationBackground(Color(nsColor: SonoGeneratedColors.recommendationPanel))
    }
}

struct SonoReleaseHistoryPanel: View {
    private struct Entry: Decodable, Identifiable {
        let version: String
        let build: Int
        let added: [String]?
        let improved: [String]?
        let fixed: [String]?
        var id: Int { build }

        enum CodingKeys: String, CodingKey {
            case version, build
            case added = "新增"
            case improved = "优化"
            case fixed = "修复"
        }
    }

    @Environment(\.dismiss) private var dismiss
    private let entries: [Entry] = {
        guard let url = Bundle.main.url(forResource: "ReleaseHistory", withExtension: "json") else { return [] }
        do {
            let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: url))
            return entries.sorted { $0.build > $1.build }
        } catch {
            NSLog("Sono release history: %@", error.localizedDescription)
            return []
        }
    }()
    private let currentBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("更新记录").font(SonoTypography.font(size: SonoDesktopTokens.FontSize.sectionTitle, weight: .bold))
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: SonoDesktopTokens.SymbolSize.control))
                        .frame(width: 32, height: 32)
                }.buttonStyle(SonoPanelCloseStyle()).keyboardShortcut(.cancelAction).accessibilityLabel("关闭更新记录")
            }.padding(SonoDesktopTokens.Spacing.s24)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: SonoDesktopTokens.Spacing.s16) {
                    if entries.isEmpty { Text("暂无更新记录").foregroundStyle(.secondary) }
                    ForEach(entries) { entry in
                        HStack {
                            Text("\(entry.version) (\(entry.build))").fontWeight(.semibold)
                            if String(entry.build) == currentBuild {
                                Text("当前版本").foregroundStyle(.secondary)
                            }
                        }
                        section("新增", lines: entry.added)
                        section("优化", lines: entry.improved)
                        section("修复", lines: entry.fixed)
                        Divider()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(SonoDesktopTokens.Spacing.s24)
            }.frame(maxHeight: 400)
        }
        .frame(width: 560)
        .font(SonoTypography.font(size: SonoDesktopTokens.FontSize.body))
        .presentationCornerRadius(SonoDesktopTokens.Radius.window)
        .presentationBackground(Color(nsColor: SonoGeneratedColors.recommendationPanel))
    }

    @ViewBuilder private func section(_ title: String, lines: [String]?) -> some View {
        if let lines, !lines.isEmpty {
            VStack(alignment: .leading, spacing: SonoDesktopTokens.Spacing.s8) {
                Text(title).fontWeight(.medium)
                ForEach(lines.indices, id: \.self) { index in
                    Text("• \(lines[index])").textSelection(.enabled)
                }
            }
        }
    }
}
