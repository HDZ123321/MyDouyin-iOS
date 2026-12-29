import UIKit

/// Native iOS Settings screen built with `.insetGrouped` UIKit chrome,
/// supporting Porcelain Light and Black Hole Dark seamlessly.
@MainActor
final class SettingsViewController: UIViewController {

    private let store: AppStore
    private let router: AppRouting
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let splitSidebarGlass = LiquidGlassSurfaceView(variant: .tintedChrome, cornerRadius: 22, isCapsule: false, interactive: false)
    private let splitSidebarStack = UIStackView()
    private var splitSidebarButtons: [Section: UIButton] = [:]
    private var tableLeadingCompactConstraint: NSLayoutConstraint!
    private var tableLeadingSplitConstraint: NSLayoutConstraint!
    private var activeSplitSection: Section = .companion
    private var suppressNextReload = false
    private var coreHealth: CoreHealth?
    private var imageCacheBytes: Int?
    private var comicOfflineStats: (chapters: Int, bytes: Int) = (0, 0)
    private var isRecoveringCore = false
    private var isClearingCache = false

    private enum Section: Int, CaseIterable {
        case companion
        case appearance
        case playback
        case platforms
        case privacy
        case storageAndNetwork
        case about

        var headerTitle: String {
            switch self {
            case .companion: return "客厅伴侣与同步"
            case .appearance: return "外观与体验"
            case .playback: return "播放与弹幕"
            case .platforms: return "平台与账号"
            case .privacy: return "隐私锁与无痕"
            case .storageAndNetwork: return "网络体检与缓存"
            case .about: return "关于与诊断"
            }
        }

        var symbolName: String {
            switch self {
            case .companion: return "arrow.triangle.2.circlepath"
            case .appearance: return "paintbrush"
            case .playback: return "play.circle"
            case .platforms: return "square.grid.2x2"
            case .privacy: return "lock.shield"
            case .storageAndNetwork: return "network"
            case .about: return "info.circle"
            }
        }
    }

    private enum PrivacyRow: Int, CaseIterable {
        case privacyCenter
        case incognitoToggle
        case clipboardDetectToggle
    }

    private enum StorageNetworkRow: Int, CaseIterable {
        case cloudSync
        case networkHealthCheck
        case autoSyncToggle
        case imageCacheLimit
        case comicOfflineCache
    }

    private enum AppearanceRow: Int, CaseIterable {
        case theme
        case appIcon
        case defaultMode
        case launchPage
        case ambientGlow
        case shortVideoScale
        case shortCaption
        case hongguoProgress
    }

    /// A Mac has no alternate icons.
    private let appearanceRows = AppearanceRow.allCases.filter { $0 != .appIcon || UIApplication.shared.supportsAlternateIcons }

    private enum PlaybackRow: Int, CaseIterable {
        case defaultSpeed
        case defaultQuality
        case autoplayNext
        case autoNextShuffle
        case skipIntroOutro
        case loudnessNorm
        case sleepTimer
        case incognito
        case danmakuAndSubtitles
    }

    private enum PlatformRow: Int, CaseIterable {
        case visibilityAndGroups
        case accountsAndProxy
        case pluginMarket
    }

    private enum AboutRow: Int, CaseIterable {
        case version
        case coreBridge
        case crashDiagnostics
        case resetCoreConnection
        case clearImageCache
        case copyDiagnostics
    }

    init(store: AppStore, router: AppRouting) {
        self.store = store
        self.router = router
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "设置"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = Theme.canvas

        setupTableView()
        observeStoreChanges()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.navigationBar.prefersLargeTitles = false
        tableView.reloadData()
        refreshCoreHealth()
        refreshImageCacheSize()
        refreshComicOfflineStats()
        refreshLaunchPageTitles()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateMasterDetailLayout()
    }

    private func refreshComicOfflineStats() {
        Task { [weak self] in
            let stats = await ComicOfflineStore.shared.stats()
            guard let self else { return }
            self.comicOfflineStats = stats
            if self.isViewLoaded {
                self.tableView.reloadSections(IndexSet(integer: Section.storageAndNetwork.rawValue), with: .none)
            }
        }
    }

    /// The launch page row names its tab, so the launch mode's tabs must be loaded once.
    private func refreshLaunchPageTitles() {
        let mode = store.launchMode
        guard store.channels(for: mode).isEmpty else { return }
        Task { [weak self] in
            _ = try? await self?.store.loadChannels(for: mode)
            self?.tableView.reloadData()
        }
    }

    /// The tab `mode` opens on, by its title.
    private func launchPageTitle(for mode: ModeID) -> String {
        let tabs = store.channels(for: mode)
        let id = store.launchChannels[mode] ?? tabs.first?.id
        return tabs.first(where: { $0.id == id })?.title ?? id ?? "首个页签"
    }

    private func refreshImageCacheSize() {
        Task { [weak self] in
            let bytes = await ImagePipeline.shared.diskCacheSizeBytes()
            guard let self else { return }
            self.imageCacheBytes = bytes
            if self.isViewLoaded {
                self.tableView.reloadSections(IndexSet(integer: Section.about.rawValue), with: .none)
            }
        }
    }

    private var formattedImageCacheSize: String {
        if isClearingCache { return "清理中…" }
        guard let bytes = imageCacheBytes else { return "计算中…" }
        if bytes <= 0 { return "0 KB" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// GET /api/v1/health, for the 内核桥接 row and the diagnostics report.
    private func refreshCoreHealth() {
        guard let client = store.coreClient else {
            coreHealth = nil
            return
        }
        Task { [weak self] in
            let health = try? await client.health()
            guard let self else { return }
            self.coreHealth = health
            self.tableView.reloadData()
        }
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    /// The Go core's state in one line: running with its address and version, not linked, or why it failed.
    private var coreBridgeSummary: String {
        let bypassSuffix = store.loopbackProxyIntercepted ? " · 环回绕过已启" : ""
        switch store.coreState {
        case .running(let endpoint):
            let host = URL(string: endpoint.apiBaseUrl).map { "\($0.host ?? ""):\($0.port ?? 0)" } ?? endpoint.apiBaseUrl
            guard let coreHealth else { return "运行中 · \(host)\(bypassSuffix)" }
            let version = coreHealth.version.isEmpty ? "" : " · v\(coreHealth.version)"
            return (coreHealth.ok ? "运行中 · " : "无响应 · ") + host + version + bypassSuffix
        default:
            return store.coreStateDescription + bypassSuffix
        }
    }

    private func setupTableView() {
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = Theme.canvas
        tableView.separatorColor = Theme.hairline
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 50
        tableView.sectionHeaderTopPadding = 8
        tableView.tableHeaderView = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: 4))
        tableView.cellLayoutMarginsFollowReadableWidth = true
        tableView.dataSource = self
        tableView.delegate = self

        tableView.register(SettingsCompanionSummaryCell.self, forCellReuseIdentifier: SettingsCompanionSummaryCell.reuseId)
        tableView.register(SettingsAppearanceCell.self, forCellReuseIdentifier: SettingsAppearanceCell.reuseId)
        tableView.register(SettingsValueCell.self, forCellReuseIdentifier: SettingsValueCell.reuseId)
        tableView.register(SettingsSwitchCell.self, forCellReuseIdentifier: SettingsSwitchCell.reuseId)

        splitSidebarGlass.translatesAutoresizingMaskIntoConstraints = false
        splitSidebarGlass.isHidden = true
        view.addSubview(splitSidebarGlass)

        splitSidebarStack.axis = .vertical
        splitSidebarStack.spacing = 6
        splitSidebarStack.translatesAutoresizingMaskIntoConstraints = false
        splitSidebarGlass.contentView.addSubview(splitSidebarStack)

        for section in Section.allCases {
            var cfg = UIButton.Configuration.plain()
            cfg.image = UIImage(systemName: section.symbolName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
            cfg.imagePadding = 10
            cfg.title = section.headerTitle
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
            cfg.cornerStyle = .medium
            let btn = UIButton(configuration: cfg)
            btn.contentHorizontalAlignment = .leading
            btn.tag = section.rawValue
            btn.addTarget(self, action: #selector(didTapSplitCategory(_:)), for: .touchUpInside)
            btn.enablePadPointerInteraction(style: .highlight)
            splitSidebarButtons[section] = btn
            splitSidebarStack.addArrangedSubview(btn)
        }
        refreshSplitSidebarSelection()

        view.addSubview(tableView)
        tableLeadingCompactConstraint = tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        tableLeadingSplitConstraint = tableView.leadingAnchor.constraint(equalTo: splitSidebarGlass.trailingAnchor, constant: 8)
        tableLeadingSplitConstraint.isActive = false

        NSLayoutConstraint.activate([
            splitSidebarGlass.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            splitSidebarGlass.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            splitSidebarGlass.widthAnchor.constraint(equalToConstant: 212),
            splitSidebarGlass.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),

            splitSidebarStack.topAnchor.constraint(equalTo: splitSidebarGlass.contentView.topAnchor, constant: 12),
            splitSidebarStack.leadingAnchor.constraint(equalTo: splitSidebarGlass.contentView.leadingAnchor, constant: 8),
            splitSidebarStack.trailingAnchor.constraint(equalTo: splitSidebarGlass.contentView.trailingAnchor, constant: -8),
            splitSidebarStack.bottomAnchor.constraint(equalTo: splitSidebarGlass.contentView.bottomAnchor, constant: -12),

            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableLeadingCompactConstraint,
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func updateMasterDetailLayout() {
        let useSplit = traitCollection.userInterfaceIdiom == .pad && view.bounds.width >= 760
        guard splitSidebarGlass.isHidden == useSplit else { return }
        splitSidebarGlass.isHidden = !useSplit
        tableLeadingCompactConstraint.isActive = !useSplit
        tableLeadingSplitConstraint.isActive = useSplit
    }

    private func refreshSplitSidebarSelection() {
        let accent = Theme.accent(for: store.activeMode)
        for (sec, btn) in splitSidebarButtons {
            var cfg = btn.configuration
            let selected = sec == activeSplitSection
            cfg?.baseForegroundColor = selected ? accent : Theme.textPrimary
            cfg?.background.backgroundColor = selected ? accent.withAlphaComponent(0.14) : .clear
            btn.configuration = cfg
        }
    }

    @objc private func didTapSplitCategory(_ sender: UIButton) {
        guard let sec = Section(rawValue: sender.tag) else { return }
        activeSplitSection = sec
        refreshSplitSidebarSelection()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if tableView.numberOfRows(inSection: sec.rawValue) > 0 {
            tableView.scrollToRow(at: IndexPath(row: 0, section: sec.rawValue), at: .top, animated: true)
        }
    }

    private func observeStoreChanges() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleStoreUpdate),
            name: .myDouyinSettingsDidChange,
            object: store
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleStoreUpdate),
            name: .myDouyinCompanionDidChange,
            object: store
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleStoreUpdate),
            name: .myDouyinModeDidChange,
            object: store
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleCoreStateDidChange),
            name: .myDouyinCoreStateDidChange,
            object: store
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleCoreStateDidChange),
            name: .myDouyinCoreDidRecover,
            object: store
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleStoreUpdate),
            name: .myDouyinPrivacyDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleStoreUpdate),
            name: .myDouyinAutoSyncDidChange,
            object: nil
        )
    }

    @objc private func handleCoreStateDidChange() {
        guard isViewLoaded else { return }
        refreshCoreHealth()
        tableView.reloadData()
    }

    @objc private func handleStoreUpdate() {
        guard isViewLoaded, !suppressNextReload else { return }
        tableView.reloadData()
    }

    private func mutateSettingsWithoutReload(_ mutate: () -> Void) {
        suppressNextReload = true
        mutate()
        suppressNextReload = false
    }

    // MARK: - Formatting Helpers

    private func formattedSpeed(_ speed: Float) -> String {
        if abs(speed - 1.0) < 0.01 { return "1.0x" }
        if abs(speed - 1.5) < 0.01 { return "1.5x" }
        if abs(speed - 2.0) < 0.01 { return "2.0x" }
        return String(format: "%.2gx", speed)
    }

    private func formattedSleepTimer(_ minutes: Int?) -> String {
        guard let minutes else { return "关闭" }
        if minutes == 0 { return "播完当前集" }
        return "\(minutes) 分钟"
    }

    private func danmakuSummaryText() -> String {
        let s = store.settings
        switch (s.danmakuEnabled, s.subtitlesEnabled) {
        case (true, true):
            return s.subtitlesBilingual ? "弹幕开 · 双语字幕" : "弹幕开 · 字幕开"
        case (true, false):
            return "仅弹幕开启"
        case (false, true):
            return s.subtitlesBilingual ? "仅双语字幕" : "仅字幕开启"
        case (false, false):
            return "已关闭"
        }
    }

    private func incognitoText() -> String {
        let s = store.settings
        let state = s.incognito ? "已开启" : "关闭"
        return s.incognitoSources.isEmpty ? state : "\(state) · \(s.incognitoSources.count) 个单独设置"
    }

    private func visibleModesCountText() -> String {
        let all = ModeRegistry.shared.allModes
        let total = all.count
        let visible = all.filter { !store.settings.hiddenModes.contains($0) }.count
        return "\(visible)/\(total)"
    }

    private func signedInCountText() -> String {
        let accountModes = ModeRegistry.shared.allModes.filter(\.supportsAccount)
        let count = accountModes.filter { store.modeStatuses[$0]?.signedIn == true }.count
        return "\(count) 已登录"
    }

    // MARK: - Action Sheets & Diagnostics

    private func presentAppearancePicker(from indexPath: IndexPath) {
        let sheet = UIAlertController(
            title: "外观主题",
            message: "选择应用外观风格",
            preferredStyle: .actionSheet
        )
        for option in AppAppearanceMode.allCases {
            let isSelected = store.settings.appearance == option
            let title = isSelected ? "\(option.label) ✓" : option.label
            sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                self?.store.settings.appearance = option
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        anchorPopover(sheet, to: indexPath)
        present(sheet, animated: true)
    }

    private func presentDefaultModePicker(from indexPath: IndexPath) {
        let visibleModes = ModeRegistry.shared.allModes.filter { !store.settings.hiddenModes.contains($0) }
        let sheet = UIAlertController(
            title: "默认启动平台",
            message: "选择打开 MyDouyin 时默认进入的内容平台",
            preferredStyle: .actionSheet
        )
        for mode in visibleModes {
            let isSelected = store.launchMode == mode
            let title = isSelected ? "\(mode.label) ✓" : mode.label
            sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                self?.store.setLaunchMode(mode)
                ToastPresenter.show("默认启动平台已设为 \(mode.label)", in: self)
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        anchorPopover(sheet, to: indexPath)
        present(sheet, animated: true)
    }

    /// Picks a mode, then the tab it opens on (#1112): a browse tab instead of one that plays on open.
    private func presentLaunchPageModePicker(from indexPath: IndexPath) {
        let visibleModes = ModeRegistry.shared.allModes.filter { !store.settings.hiddenModes.contains($0) }
        let sheet = UIAlertController(
            title: "默认打开页面",
            message: "选择进入各平台时先落在哪个页签，选「精选」「推荐」这类列表页就不会一进来就播放",
            preferredStyle: .actionSheet
        )
        for mode in visibleModes {
            sheet.addAction(UIAlertAction(title: "\(mode.label)：\(launchPageTitle(for: mode))", style: .default) { [weak self] _ in
                self?.presentLaunchPageChannelPicker(for: mode, from: indexPath)
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        anchorPopover(sheet, to: indexPath)
        present(sheet, animated: true)
    }

    private func presentLaunchPageChannelPicker(for mode: ModeID, from indexPath: IndexPath) {
        Task { [weak self] in
            guard let self else { return }
            var tabs = self.store.channels(for: mode)
            if tabs.isEmpty {
                tabs = (try? await self.store.loadChannels(for: mode)) ?? []
            }
            guard !tabs.isEmpty else {
                ToastPresenter.show("\(mode.label) 的页签还没加载出来，稍后再试", in: self)
                return
            }
            let current = self.store.launchChannels[mode] ?? tabs[0].id
            let sheet = UIAlertController(title: "\(mode.label) 默认打开页面", message: nil, preferredStyle: .actionSheet)
            for tab in tabs {
                var title = tab.kind.isImmersiveSwipe ? "\(tab.title)（进入即播放）" : tab.title
                if tab.id == current { title += " ✓" }
                sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                    self?.store.setLaunchChannel(tab.id == tabs[0].id ? nil : tab.id, for: mode)
                    ToastPresenter.show("\(mode.label) 默认打开「\(tab.title)」", in: self)
                })
            }
            sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
            self.anchorPopover(sheet, to: indexPath)
            self.present(sheet, animated: true)
        }
    }

    private func presentVideoScalePicker(from indexPath: IndexPath) {
        let sheet = UIAlertController(
            title: "短视频画面缩放",
            message: "调整抖音与 TikTok 视频的默认填充方式。铺满裁剪只用于竖屏视频，横屏视频仍完整显示",
            preferredStyle: .actionSheet
        )
        for option in VideoScaleOption.allCases {
            let isSelected = store.settings.shortVideoScale == option
            let title = isSelected ? "\(option.rawValue) ✓" : option.rawValue
            sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                self?.store.settings.shortVideoScale = option
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        anchorPopover(sheet, to: indexPath)
        present(sheet, animated: true)
    }

    private func presentSpeedPicker(from indexPath: IndexPath) {
        let options: [Float] = [0.75, 1.0, 1.25, 1.5, 2.0]
        let sheet = UIAlertController(
            title: "默认播放倍速",
            message: "应用于长视频、短剧与剧集播放",
            preferredStyle: .actionSheet
        )
        for speed in options {
            let label = formattedSpeed(speed)
            let isSelected = abs(store.settings.defaultSpeed - speed) < 0.01
            sheet.addAction(UIAlertAction(title: isSelected ? "\(label) ✓" : label, style: .default) { [weak self] _ in
                self?.store.settings.defaultSpeed = speed
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        anchorPopover(sheet, to: indexPath)
        present(sheet, animated: true)
    }

    private func presentDefaultQualityPicker(from indexPath: IndexPath) {
        let sheet = UIAlertController(
            title: "默认清晰度",
            message: "应用于点播与直播，没有对应档位时取更低的一档。播放中手动切换的清晰度，在重开软件前一直沿用。抖音和 TikTok 视频另设了「短视频偏好清晰度」时，以那里为准",
            preferredStyle: .actionSheet
        )
        for quality in DefaultQuality.allCases {
            let isSelected = store.settings.defaultQuality == quality
            sheet.addAction(UIAlertAction(title: isSelected ? "\(quality.title) ✓" : quality.title, style: .default) { [weak self] _ in
                self?.store.settings.defaultQuality = quality
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        anchorPopover(sheet, to: indexPath)
        present(sheet, animated: true)
    }

    private func presentSleepTimerPicker(from indexPath: IndexPath) {
        let options: [(title: String, value: Int?)] = [
            ("关闭", nil),
            ("15 分钟", 15),
            ("30 分钟", 30),
            ("45 分钟", 45),
            ("60 分钟", 60),
            ("播完当前集", 0),
        ]
        let sheet = UIAlertController(
            title: "定时关闭",
            message: "到达设定时间后自动暂停播放",
            preferredStyle: .actionSheet
        )
        for option in options {
            let isSelected = store.settings.sleepTimerMinutes == option.value
            let title = isSelected ? "\(option.title) ✓" : option.title
            sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                self?.store.settings.sleepTimerMinutes = option.value
                if let minutes = option.value {
                    let msg = minutes == 0 ? "已设为播完当前集自动暂停" : "已设定 \(minutes) 分钟后自动暂停"
                    ToastPresenter.show(msg, in: self)
                } else {
                    ToastPresenter.show("已关闭定时关闭", in: self)
                }
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        anchorPopover(sheet, to: indexPath)
        present(sheet, animated: true)
    }

    private func copyDiagnosticsToPasteboard() {
        let s = store.settings
        let activePeer = store.companions.first(where: \.active) ?? store.companions.first
        let allModes = ModeRegistry.shared.allModes
        let visibleCount = allModes.filter { !s.hiddenModes.contains($0) }.count
        let signedInModes = allModes
            .filter { $0.supportsAccount && store.modeStatuses[$0]?.signedIn == true }
            .map(\.rawValue)
            .joined(separator: ", ")

        #if targetEnvironment(macCatalyst)
        let platformName = "Mac Catalyst"
        #else
        let platformName = UIDevice.current.userInterfaceIdiom == .pad ? "iPadOS" : "iOS"
        #endif

        let report = """
        [MyDouyin 诊断信息]
        版本: v\(appVersion)
        内核桥接: \(coreBridgeSummary)
        内核接口: \(store.coreClient?.apiBaseURL.absoluteString ?? "无") | 伴侣在线: \(coreHealth?.companionOnline == true ? "是" : "否")
        环回代理绕过: \(store.loopbackProxyIntercepted ? "已启用（检测到代理拦截 127.0.0.1）" : "未触发（直连环回）")
        图片缓存: \(formattedImageCacheSize)
        运行环境: \(platformName) \(UIDevice.current.systemVersion) (\(UIDevice.current.model))
        外观主题: \(s.appearance.label) | 竖屏氛围光: \(s.oledAmbientGlow ? "开" : "关")
        当前平台: \(store.activeMode.label) (\(store.activeMode.rawValue)) | 默认启动: \(store.launchMode.label) · \(launchPageTitle(for: store.launchMode))
        平台可见: \(visibleCount)/\(allModes.count) | 新增默认隐藏: \(s.newModesDisabled ? "是" : "否")
        播放偏好: \(formattedSpeed(s.defaultSpeed)) | 连播:\(s.autoplayNext ? "开" : "关") | 跳片头:\(s.skipIntroOutro ? "开" : "关") | 响度均衡:\(s.loudnessNorm ? "开" : "关") | 定时:\(formattedSleepTimer(s.sleepTimerMinutes))
        弹幕字幕: 弹幕\(s.danmakuEnabled ? "开" : "关")(密度\(Int(s.danmakuDensity * 100))%/字号\(Int(s.danmakuFontScale * 100))%/透明\(Int(s.danmakuOpacity * 100))%/区域\(Int(s.danmakuArea * 100))%) | 字幕\(s.subtitlesEnabled ? "开" : "关")(双语:\(s.subtitlesBilingual ? "开" : "关"))
        网络代理: \(s.overseasProxyURL.isEmpty ? "未配置" : s.overseasProxyURL) | TVBox代理:\(s.tvboxUseProxy ? "开" : "关") | TikTok地区:\(s.tiktokRegion)
        已登录平台: \(signedInModes.isEmpty ? "无" : signedInModes)
        活跃伴侣: \(activePeer.map { "\($0.name) (\($0.host):\($0.port), \($0.online ? "在线" : "离线"), \($0.lastSyncText))" } ?? "未配对")
        """

        UIPasteboard.general.string = report
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        ToastPresenter.show("已复制诊断信息到剪贴板", in: self)
    }

    private func resetCoreConnection() {
        guard !isRecoveringCore else { return }
        isRecoveringCore = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        tableView.reloadSections(IndexSet(integer: Section.about.rawValue), with: .none)
        Task { [weak self] in
            guard let self else { return }
            let ok = await self.store.recoverCoreIfNeeded(force: true)
            self.isRecoveringCore = false
            self.refreshCoreHealth()
            self.tableView.reloadSections(IndexSet(integer: Section.about.rawValue), with: .none)
            UINotificationFeedbackGenerator().notificationOccurred(ok ? .success : .warning)
            ToastPresenter.show(ok ? "内核连接已重置并恢复正常" : "内核重置未就绪，请稍后重试", in: self)
        }
    }

    private func clearImageCache() {
        guard !isClearingCache else { return }
        isClearingCache = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        tableView.reloadSections(IndexSet(integer: Section.about.rawValue), with: .none)
        Task { [weak self] in
            guard let self else { return }
            await ImagePipeline.shared.clearCache()
            let remaining = await ImagePipeline.shared.diskCacheSizeBytes()
            self.imageCacheBytes = remaining
            self.isClearingCache = false
            self.tableView.reloadSections(IndexSet(integer: Section.about.rawValue), with: .none)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            ToastPresenter.show("已清理图片缓存", in: self)
        }
    }

    private func anchorPopover(_ alert: UIAlertController, to indexPath: IndexPath) {
        guard let popover = alert.popoverPresentationController else { return }
        if let cell = tableView.cellForRow(at: indexPath) {
            popover.sourceView = cell
            popover.sourceRect = cell.bounds
        } else {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        }
    }
}

// MARK: - UITableViewDataSource & UITableViewDelegate

extension SettingsViewController: UITableViewDataSource, UITableViewDelegate {

    func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        Section(rawValue: section)?.headerTitle
    }

    private var configurablePluginModes: [ModeID] {
        (ModeRegistry.shared.installedPlugins ?? []).filter(\.hasSettingsPage)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let sec = Section(rawValue: section) else { return 0 }
        switch sec {
        case .companion: return 2 + BackupFile.allCases.count
        case .appearance: return appearanceRows.count
        case .playback: return PlaybackRow.allCases.count
        case .platforms: return PlatformRow.allCases.count + configurablePluginModes.count
        case .privacy: return PrivacyRow.allCases.count
        case .storageAndNetwork: return StorageNetworkRow.allCases.count
        case .about: return AboutRow.allCases.count
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let section = Section(rawValue: indexPath.section) else { return UITableViewCell() }

        switch section {
        case .companion where indexPath.row == 1:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: SettingsValueCell.reuseId,
                for: indexPath
            ) as! SettingsValueCell
            cell.configure(
                symbol: "arrow.triangle.2.circlepath.circle",
                badgeColor: SettingsPalette.cobalt,
                title: "坚果云 / WebDAV 自动同步",
                subtitle: store.webdav.autoSync ? store.webdav.status() : "登录账号、观看记录、收藏和设置，不在家也能同步",
                value: store.webdav.autoSync ? "已开启" : "未开启",
                showsDisclosure: true
            )
            return cell

        case .companion where indexPath.row > 1:
            let file = BackupFile.allCases[indexPath.row - 2]
            let cell = tableView.dequeueReusableCell(
                withIdentifier: SettingsValueCell.reuseId,
                for: indexPath
            ) as! SettingsValueCell
            cell.configure(
                symbol: file == .liveFollows ? "dot.radiowaves.left.and.right" : compatSymbol("play.square.stack", fallback: "rectangle.stack.badge.play"),
                badgeColor: Theme.accent(for: file == .liveFollows ? .live : .hongguo),
                title: "\(file.title)导入导出",
                value: "与桌面端互通",
                showsDisclosure: true
            )
            return cell

        case .companion:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: SettingsCompanionSummaryCell.reuseId,
                for: indexPath
            ) as! SettingsCompanionSummaryCell
            let activePeer = store.companions.first(where: \.active) ?? store.companions.first
            cell.configure(peer: activePeer, accent: Theme.accent(for: store.activeMode))
            return cell

        case .appearance:
            switch appearanceRows[indexPath.row] {
            case .theme:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: SettingsAppearanceCell.reuseId,
                    for: indexPath
                ) as! SettingsAppearanceCell
                cell.configure(selected: store.settings.appearance) { [weak self] mode in
                    self?.mutateSettingsWithoutReload {
                        self?.store.settings.appearance = mode
                    }
                }
                return cell

            case .appIcon:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: SettingsValueCell.reuseId,
                    for: indexPath
                ) as! SettingsValueCell
                cell.configure(
                    symbol: "app",
                    badgeColor: SettingsPalette.cobalt,
                    title: "应用图标",
                    value: AppIconViewController.current.label,
                    showsDisclosure: true
                )
                return cell

            case .defaultMode:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: SettingsValueCell.reuseId,
                    for: indexPath
                ) as! SettingsValueCell
                cell.configure(
                    symbol: "sparkles",
                    badgeColor: Theme.accent(for: store.settings.defaultMode),
                    title: "默认启动平台",
                    value: store.launchMode.label,
                    showsDisclosure: true
                )
                return cell

            case .launchPage:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: SettingsValueCell.reuseId,
                    for: indexPath
                ) as! SettingsValueCell
                cell.configure(
                    symbol: "rectangle.stack",
                    badgeColor: Theme.accent(for: store.launchMode),
                    title: "默认打开页面",
                    value: launchPageTitle(for: store.launchMode),
                    showsDisclosure: true
                )
                return cell

            case .ambientGlow:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: SettingsSwitchCell.reuseId,
                    for: indexPath
                ) as! SettingsSwitchCell
                cell.configure(
                    symbol: "sun.max",
                    badgeColor: SettingsPalette.amber,
                    title: "竖屏氛围光",
                    subtitle: "暗部边缘柔和取色微光",
                    isOn: store.settings.oledAmbientGlow
                ) { [weak self] isOn in
                    self?.mutateSettingsWithoutReload {
                        self?.store.settings.oledAmbientGlow = isOn
                    }
                }
                return cell

            case .shortCaption:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: SettingsSwitchCell.reuseId,
                    for: indexPath
                ) as! SettingsSwitchCell
                cell.configure(
                    symbol: "text.badge.minus",
                    badgeColor: SettingsPalette.slate,
                    title: "隐藏短视频作者与标题",
                    subtitle: "不挡画面和字幕，右侧点赞评论栏保留",
                    isOn: store.settings.hidesShortCaption
                ) { [weak self] isOn in
                    self?.mutateSettingsWithoutReload {
                        self?.store.settings.hidesShortCaption = isOn
                    }
                }
                return cell

            case .hongguoProgress:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: SettingsSwitchCell.reuseId,
                    for: indexPath
                ) as! SettingsSwitchCell
                cell.configure(
                    symbol: "eye.slash",
                    badgeColor: SettingsPalette.slate,
                    title: "红果隐藏进度条",
                    subtitle: "播放时不显示底部进度条，暂停时显示",
                    isOn: store.settings.hidesHongguoProgress
                ) { [weak self] isOn in
                    self?.mutateSettingsWithoutReload {
                        self?.store.settings.hidesHongguoProgress = isOn
                    }
                }
                return cell

            case .shortVideoScale:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: SettingsValueCell.reuseId,
                    for: indexPath
                ) as! SettingsValueCell
                cell.configure(
                    symbol: "aspectratio",
                    badgeColor: SettingsPalette.indigo,
                    title: "短视频画面缩放",
                    value: store.settings.shortVideoScale.rawValue,
                    showsDisclosure: true
                )
                return cell
            }

        case .playback:
            guard let row = PlaybackRow(rawValue: indexPath.row) else { return UITableViewCell() }
            switch row {
            case .defaultSpeed:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: SettingsValueCell.reuseId,
                    for: indexPath
                ) as! SettingsValueCell
                cell.configure(
                    symbol: compatSymbol("gauge.with.needle", fallback: "speedometer"),
                    badgeColor: SettingsPalette.cobalt,
                    title: "默认播放倍速",
                    value: formattedSpeed(store.settings.defaultSpeed),
                    showsDisclosure: true,
                    tabularValue: true
                )
                return cell

            case .defaultQuality:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: SettingsValueCell.reuseId,
                    for: indexPath
                ) as! SettingsValueCell
                cell.configure(
                    symbol: "sparkles.tv",
                    badgeColor: SettingsPalette.indigo,
                    title: "默认清晰度",
                    value: store.settings.defaultQuality.title,
                    showsDisclosure: true
                )
                return cell

            case .autoplayNext:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: SettingsSwitchCell.reuseId,
                    for: indexPath
                ) as! SettingsSwitchCell
                cell.configure(
                    symbol: "forward.end",
                    badgeColor: SettingsPalette.emerald,
                    title: "自动连播下一集",
                    subtitle: "B 站和 YouTube 接着播列表里的下一个视频",
                    isOn: store.settings.autoplayNext
                ) { [weak self] isOn in
                    self?.mutateSettingsWithoutReload {
                        self?.store.settings.autoplayNext = isOn
                    }
                }
                return cell

            case .autoNextShuffle:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: SettingsSwitchCell.reuseId,
                    for: indexPath
                ) as! SettingsSwitchCell
                cell.configure(
                    symbol: "shuffle",
                    badgeColor: SettingsPalette.emerald,
                    title: "随机连播",
                    subtitle: "B 站和 YouTube 从列表里随机挑下一个，关闭则按顺序",
                    isOn: store.settings.autoNextShuffle
                ) { [weak self] isOn in
                    self?.mutateSettingsWithoutReload {
                        self?.store.settings.autoNextShuffle = isOn
                    }
                }
                return cell

            case .skipIntroOutro:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: SettingsSwitchCell.reuseId,
                    for: indexPath
                ) as! SettingsSwitchCell
                cell.configure(
                    symbol: "forward.frame",
                    badgeColor: SettingsPalette.teal,
                    title: "跳过片头片尾",
                    subtitle: nil,
                    isOn: store.settings.skipIntroOutro
                ) { [weak self] isOn in
                    self?.mutateSettingsWithoutReload {
                        self?.store.settings.skipIntroOutro = isOn
                    }
                }
                return cell

            case .loudnessNorm:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: SettingsSwitchCell.reuseId,
                    for: indexPath
                ) as! SettingsSwitchCell
                cell.configure(
                    symbol: "waveform",
                    badgeColor: SettingsPalette.violet,
                    title: "响度均衡",
                    subtitle: "平滑不同平台之间的音量差异",
                    isOn: store.settings.loudnessNorm
                ) { [weak self] isOn in
                    self?.mutateSettingsWithoutReload {
                        self?.store.settings.loudnessNorm = isOn
                    }
                }
                return cell

            case .sleepTimer:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: SettingsValueCell.reuseId,
                    for: indexPath
                ) as! SettingsValueCell
                cell.configure(
                    symbol: "moon.zzz",
                    badgeColor: SettingsPalette.indigo,
                    title: "定时关闭",
                    value: formattedSleepTimer(store.settings.sleepTimerMinutes),
                    showsDisclosure: true,
                    tabularValue: true
                )
                return cell

            case .incognito:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: SettingsValueCell.reuseId,
                    for: indexPath
                ) as! SettingsValueCell
                cell.configure(
                    symbol: "eye.slash",
                    badgeColor: SettingsPalette.graphite,
                    title: "无痕模式",
                    value: incognitoText(),
                    showsDisclosure: true
                )
                return cell

            case .danmakuAndSubtitles:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: SettingsValueCell.reuseId,
                    for: indexPath
                ) as! SettingsValueCell
                cell.configure(
                    symbol: "captions.bubble",
                    badgeColor: SettingsPalette.rose,
                    title: "弹幕与双语字幕",
                    value: danmakuSummaryText(),
                    showsDisclosure: true
                )
                return cell
            }

        case .platforms:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: SettingsValueCell.reuseId,
                for: indexPath
            ) as! SettingsValueCell
            if let row = PlatformRow(rawValue: indexPath.row) {
                switch row {
                case .visibilityAndGroups:
                    cell.configure(
                        symbol: "square.grid.2x2",
                        badgeColor: SettingsPalette.cobalt,
                        title: "平台显隐与分组",
                        value: visibleModesCountText(),
                        showsDisclosure: true,
                        tabularValue: true
                    )
                case .accountsAndProxy:
                    cell.configure(
                        symbol: "person.crop.circle",
                        badgeColor: SettingsPalette.emerald,
                        title: "平台账号与代理",
                        value: signedInCountText(),
                        showsDisclosure: true,
                        tabularValue: true
                    )
                case .pluginMarket:
                    cell.configure(
                        symbol: "puzzlepiece.extension",
                        badgeColor: SettingsPalette.cobalt,
                        title: "插件市场",
                        value: ModeRegistry.shared.installedPlugins.map { "\($0.count) 已安装" },
                        showsDisclosure: true,
                        tabularValue: true
                    )
                }
            } else {
                let pluginIdx = indexPath.row - PlatformRow.allCases.count
                let plugins = configurablePluginModes
                if plugins.indices.contains(pluginIdx) {
                    let mode = plugins[pluginIdx]
                    cell.configure(
                        symbol: "slider.horizontal.3",
                        badgeColor: Theme.accent(for: mode),
                        title: "\(mode.label) 设置",
                        value: store.modeStatuses[mode]?.statusLabel,
                        showsDisclosure: true
                    )
                }
            }
            return cell

        case .privacy:
            guard let row = PrivacyRow(rawValue: indexPath.row) else { return UITableViewCell() }
            switch row {
            case .privacyCenter:
                let cell = tableView.dequeueReusableCell(withIdentifier: SettingsValueCell.reuseId, for: indexPath) as! SettingsValueCell
                cell.configure(
                    symbol: "lock.shield",
                    badgeColor: SettingsPalette.indigo,
                    title: "隐私锁与防窥保护",
                    subtitle: "支持 \(PrivacySecurityManager.shared.biometricDisplayName) 应用锁、分模块加锁与后台模糊",
                    value: PrivacySecurityManager.shared.summaryText,
                    showsDisclosure: true
                )
                return cell
            case .incognitoToggle:
                let cell = tableView.dequeueReusableCell(withIdentifier: SettingsSwitchCell.reuseId, for: indexPath) as! SettingsSwitchCell
                cell.configure(
                    symbol: "eye.slash",
                    badgeColor: SettingsPalette.slate,
                    title: "无痕浏览模式",
                    subtitle: "开启后不保存观看历史与搜索记录（快捷键 ⌘⇧I）",
                    isOn: PrivacySecurityManager.shared.isIncognitoEnabled
                ) { isOn in
                    PrivacySecurityManager.shared.isIncognitoEnabled = isOn
                }
                return cell
            case .clipboardDetectToggle:
                let cell = tableView.dequeueReusableCell(withIdentifier: SettingsSwitchCell.reuseId, for: indexPath) as! SettingsSwitchCell
                cell.configure(
                    symbol: "doc.on.clipboard",
                    badgeColor: SettingsPalette.teal,
                    title: "剪贴板链接智能识别",
                    subtitle: "复制抖音/B站/YouTube/小红书/漫画链接后切回自动弹窗直达",
                    isOn: PrivacySecurityManager.shared.isClipboardDetectEnabled
                ) { isOn in
                    PrivacySecurityManager.shared.isClipboardDetectEnabled = isOn
                }
                return cell
            }

        case .storageAndNetwork:
            guard let row = StorageNetworkRow(rawValue: indexPath.row) else { return UITableViewCell() }
            switch row {
            case .cloudSync:
                let cell = tableView.dequeueReusableCell(withIdentifier: SettingsValueCell.reuseId, for: indexPath) as! SettingsValueCell
                let status = WebDAVSyncManager.shared.isConfigured
                    ? "WebDAV 已配"
                    : (ICloudKVSyncManager.shared.isEnabled ? "iCloud 已开" : "去配置")
                cell.configure(
                    symbol: "icloud.and.arrow.up",
                    badgeColor: SettingsPalette.cobalt,
                    title: "云同步与下载策略",
                    subtitle: "WebDAV 双向备份、iCloud 轻量同步、仅 Wi-Fi 下载与时效通知",
                    value: status,
                    showsDisclosure: true
                )
                return cell
            case .networkHealthCheck:
                let cell = tableView.dequeueReusableCell(withIdentifier: SettingsValueCell.reuseId, for: indexPath) as! SettingsValueCell
                cell.configure(
                    symbol: "stethoscope",
                    badgeColor: SettingsPalette.emerald,
                    title: "全平台网络连通性体检",
                    subtitle: "一键并发测速国内/海外平台与漫源延迟",
                    value: "点击开始",
                    showsDisclosure: true
                )
                return cell
            case .autoSyncToggle:
                let cell = tableView.dequeueReusableCell(withIdentifier: SettingsSwitchCell.reuseId, for: indexPath) as! SettingsSwitchCell
                cell.configure(
                    symbol: "icloud.and.arrow.up",
                    badgeColor: SettingsPalette.cobalt,
                    title: "前后台自动增量快照同步",
                    subtitle: AutoSyncCoordinator.shared.statusSummary,
                    isOn: AutoSyncCoordinator.shared.isEnabled
                ) { [weak self] isOn in
                    AutoSyncCoordinator.shared.isEnabled = isOn
                    if isOn, let store = self?.store {
                        AutoSyncCoordinator.shared.triggerIfDue(store: store, force: true)
                    }
                }
                return cell
            case .imageCacheLimit:
                let cell = tableView.dequeueReusableCell(withIdentifier: SettingsValueCell.reuseId, for: indexPath) as! SettingsValueCell
                let opt = ImageDiskCacheLimitOption.persisted()
                cell.configure(
                    symbol: "internaldrive",
                    badgeColor: SettingsPalette.amber,
                    title: "图片磁盘缓存上限",
                    subtitle: "iPad 追漫与高清图库建议设为 1 GB 以上",
                    value: opt.shortLabel,
                    showsDisclosure: true,
                    tabularValue: true
                )
                return cell
            case .comicOfflineCache:
                let cell = tableView.dequeueReusableCell(withIdentifier: SettingsValueCell.reuseId, for: indexPath) as! SettingsValueCell
                let sizeText = comicOfflineStats.bytes > 0
                    ? "\(comicOfflineStats.chapters) 话 · \(ByteCountFormatter.string(fromByteCount: Int64(comicOfflineStats.bytes), countStyle: .file))"
                    : "暂无缓存"
                cell.configure(
                    symbol: "book.closed.fill",
                    badgeColor: SettingsPalette.violet,
                    title: "漫画离线章节缓存",
                    subtitle: "点击可一键清理已下载的离线漫画页面",
                    value: sizeText,
                    showsDisclosure: false,
                    selectable: comicOfflineStats.bytes > 0,
                    tabularValue: true
                )
                return cell
            }

        case .about:
            guard let row = AboutRow(rawValue: indexPath.row) else { return UITableViewCell() }
            let cell = tableView.dequeueReusableCell(
                withIdentifier: SettingsValueCell.reuseId,
                for: indexPath
            ) as! SettingsValueCell
            switch row {
            case .version:
                cell.configure(
                    symbol: "info.circle",
                    badgeColor: SettingsPalette.slate,
                    title: "当前版本",
                    value: "v\(appVersion)",
                    showsDisclosure: false,
                    selectable: false
                )
            case .coreBridge:
                cell.configure(
                    symbol: "cpu",
                    badgeColor: SettingsPalette.graphite,
                    title: "内核桥接状态",
                    subtitle: store.loopbackProxyIntercepted ? "已检测到系统代理拦截环回，自动启用原生绕过" : nil,
                    value: coreBridgeSummary,
                    showsDisclosure: false,
                    selectable: false
                )
            case .crashDiagnostics:
                let unread = CrashDiagnosticsManager.shared.unreadCrashCount
                let total = CrashDiagnosticsManager.shared.allReports().count
                cell.configure(
                    symbol: "waveform.path.ecg",
                    badgeColor: unread > 0 ? SettingsPalette.rose : SettingsPalette.emerald,
                    title: "崩溃日志与运行诊断",
                    subtitle: "查看高内存配额、证书权限状态与自动捕获的闪退堆栈",
                    value: unread > 0 ? "\(unread) 条新闪退" : (total > 0 ? "\(total) 条记录" : "运行稳定"),
                    showsDisclosure: true,
                    selectable: true,
                    tabularValue: true
                )
            case .resetCoreConnection:
                cell.configure(
                    symbol: "arrow.triangle.2.circlepath",
                    badgeColor: SettingsPalette.cobalt,
                    title: "重置内核连接",
                    subtitle: "切后台断流或无法加载时手动重建连接",
                    value: isRecoveringCore ? "重置中…" : nil,
                    showsDisclosure: false,
                    selectable: !isRecoveringCore
                )
            case .clearImageCache:
                cell.configure(
                    symbol: "trash",
                    badgeColor: SettingsPalette.amber,
                    title: "清理图片缓存",
                    value: formattedImageCacheSize,
                    showsDisclosure: false,
                    selectable: !isClearingCache,
                    tabularValue: true
                )
            case .copyDiagnostics:
                cell.configure(
                    symbol: "doc.on.doc",
                    badgeColor: Theme.accent(for: store.activeMode),
                    title: "复制诊断信息",
                    value: nil,
                    showsDisclosure: false,
                    selectable: true,
                    titleColor: Theme.accent(for: store.activeMode)
                )
            }
            return cell
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let section = Section(rawValue: indexPath.section) else { return }

        switch section {
        case .companion where indexPath.row == 1:
            navigationController?.pushViewController(WebDAVSyncViewController(store: store), animated: true)

        case .companion where indexPath.row > 1:
            let anchor = tableView.cellForRow(at: indexPath) ?? view!
            BackupTransfer.present(BackupFile.allCases[indexPath.row - 2], store: store, from: self, sourceView: anchor)

        case .companion:
            router.openCompanion(from: self)

        case .appearance:
            switch appearanceRows[indexPath.row] {
            case .theme:
                presentAppearancePicker(from: indexPath)
            case .appIcon:
                navigationController?.pushViewController(AppIconViewController(), animated: true)
            case .defaultMode:
                presentDefaultModePicker(from: indexPath)
            case .launchPage:
                presentLaunchPageModePicker(from: indexPath)
            case .shortVideoScale:
                presentVideoScalePicker(from: indexPath)
            case .ambientGlow, .shortCaption, .hongguoProgress:
                break
            }

        case .playback:
            guard let row = PlaybackRow(rawValue: indexPath.row) else { return }
            switch row {
            case .defaultSpeed:
                presentSpeedPicker(from: indexPath)
            case .defaultQuality:
                presentDefaultQualityPicker(from: indexPath)
            case .sleepTimer:
                presentSleepTimerPicker(from: indexPath)
            case .incognito:
                navigationController?.pushViewController(IncognitoSettingsViewController(store: store), animated: true)
            case .danmakuAndSubtitles:
                let vc = DanmakuSubtitleSettingsViewController(store: store)
                navigationController?.pushViewController(vc, animated: true)
            case .autoplayNext, .autoNextShuffle, .skipIntroOutro, .loudnessNorm:
                break
            }

        case .platforms:
            if let row = PlatformRow(rawValue: indexPath.row) {
                switch row {
                case .visibilityAndGroups:
                    let vc = PlatformManagementViewController(store: store)
                    navigationController?.pushViewController(vc, animated: true)
                case .accountsAndProxy:
                    router.openAccounts(highlighting: nil, from: self)
                case .pluginMarket:
                    navigationController?.pushViewController(PluginMarketViewController(store: store, router: router), animated: true)
                }
            } else {
                let pluginIdx = indexPath.row - PlatformRow.allCases.count
                let plugins = configurablePluginModes
                if plugins.indices.contains(pluginIdx) {
                    let vc = PluginSettingsViewController(store: store, mode: plugins[pluginIdx])
                    navigationController?.pushViewController(vc, animated: true)
                }
            }

        case .privacy:
            guard let row = PrivacyRow(rawValue: indexPath.row) else { return }
            if row == .privacyCenter {
                navigationController?.pushViewController(PrivacySecuritySettingsViewController(store: store), animated: true)
            }

        case .storageAndNetwork:
            guard let row = StorageNetworkRow(rawValue: indexPath.row) else { return }
            switch row {
            case .cloudSync:
                navigationController?.pushViewController(CloudSyncSettingsViewController(store: store), animated: true)
            case .networkHealthCheck:
                navigationController?.pushViewController(NetworkHealthCheckViewController(), animated: true)
            case .autoSyncToggle:
                AutoSyncCoordinator.shared.triggerIfDue(store: store, force: true)
                ToastPresenter.show("已触发自动增量快照同步", in: self)
            case .imageCacheLimit:
                presentImageCacheLimitPicker(from: indexPath)
            case .comicOfflineCache:
                guard comicOfflineStats.bytes > 0 else { return }
                Task { [weak self] in
                    await ComicOfflineStore.shared.clearAll()
                    self?.refreshComicOfflineStats()
                    ToastPresenter.show("已清空漫画离线章节缓存", in: self)
                }
            }

        case .about:
            guard let row = AboutRow(rawValue: indexPath.row) else { return }
            switch row {
            case .crashDiagnostics:
                navigationController?.pushViewController(CrashDiagnosticsViewController(), animated: true)
            case .resetCoreConnection:
                resetCoreConnection()
            case .clearImageCache:
                clearImageCache()
            case .copyDiagnostics:
                copyDiagnosticsToPasteboard()
            case .version, .coreBridge:
                break
            }
        }
    }

    private func presentImageCacheLimitPicker(from indexPath: IndexPath) {
        let current = ImageDiskCacheLimitOption.persisted()
        let sheet = UIAlertController(
            title: "图片磁盘缓存上限",
            message: "调整本地缓存配额；收到系统内存警告时仍会自动清理内存缓存防止杀后台",
            preferredStyle: .actionSheet
        )
        for option in ImageDiskCacheLimitOption.allCases {
            let title = option == current ? "\(option.label) ✓" : option.label
            sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                Task {
                    await ImagePipeline.shared.setDiskLimitOption(option)
                    await MainActor.run {
                        self?.refreshImageCacheSize()
                        self?.tableView.reloadSections(IndexSet(integer: Section.storageAndNetwork.rawValue), with: .none)
                        ToastPresenter.show("图片缓存上限已调整为 \(option.shortLabel)", in: self)
                    }
                }
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        anchorPopover(sheet, to: indexPath)
        present(sheet, animated: true)
    }
}

// MARK: - Privacy Lock & Per-Module Security Subpage

@MainActor
final class PrivacySecuritySettingsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let store: AppStore
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)

    init(store: AppStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "隐私锁与防窥保护"
        view.backgroundColor = Theme.canvas
        tableView.backgroundColor = Theme.canvas
        tableView.separatorColor = Theme.hairline
        tableView.cellLayoutMarginsFollowReadableWidth = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(SettingsSwitchCell.self, forCellReuseIdentifier: SettingsSwitchCell.reuseId)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private var lockableModes: [ModeID] {
        store.visiblePluginModes + [.douyin, .tiktok, .bili, .youtube]
    }

    func numberOfSections(in tableView: UITableView) -> Int { 2 }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "全局隐私保护" : "分模块独立加锁（点击对应模块时触发验证）"
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 3 : lockableModes.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: SettingsSwitchCell.reuseId, for: indexPath) as! SettingsSwitchCell
        let mgr = PrivacySecurityManager.shared
        if indexPath.section == 0 {
            switch indexPath.row {
            case 0:
                cell.configure(
                    symbol: "faceid",
                    badgeColor: SettingsPalette.indigo,
                    title: "\(mgr.biometricDisplayName)全应用锁",
                    subtitle: "重新打开或从后台切回时验证身份",
                    isOn: mgr.isAppLockEnabled
                ) { isOn in
                    mgr.isAppLockEnabled = isOn
                }
            case 1:
                cell.configure(
                    symbol: "lock.rectangle.stack",
                    badgeColor: SettingsPalette.rose,
                    title: "锁定片库与收藏",
                    subtitle: "切换到「片库」标签时要求生物识别或密码",
                    isOn: mgr.isLibraryLockEnabled
                ) { isOn in
                    mgr.isLibraryLockEnabled = isOn
                }
            default:
                cell.configure(
                    symbol: "rectangle.dashed.and.paperclip",
                    badgeColor: SettingsPalette.teal,
                    title: "后台多任务防窥模糊",
                    subtitle: "切入后台预览时自动覆盖高斯模糊遮罩",
                    isOn: mgr.isBackgroundBlurEnabled
                ) { isOn in
                    mgr.isBackgroundBlurEnabled = isOn
                }
            }
        } else {
            let mode = lockableModes[indexPath.row]
            cell.configure(
                symbol: "lock.fill",
                badgeColor: Theme.accent(for: mode),
                title: "锁定「\(mode.label)」",
                subtitle: "进入该平台/插件前需要 \(mgr.biometricDisplayName) 解锁",
                isOn: mgr.lockedModeIDs.contains(mode.rawValue)
            ) { _ in
                mgr.toggleLock(for: mode)
            }
        }
        return cell
    }
}

// MARK: - All-Platform Network Connectivity Health Diagnostics

@MainActor
final class NetworkHealthCheckViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private struct ProbeTarget {
        let name: String
        let category: String
        let urlString: String
        let hint: String
    }

    private enum ProbeStatus {
        case idle
        case probing
        case ok(ms: Int, code: Int)
        case failed(String)

        var summary: String {
            switch self {
            case .idle: return "待检测"
            case .probing: return "测速中…"
            case .ok(let ms, let code):
                let grade = ms < 400 ? "流畅" : (ms < 1200 ? "一般" : "偏慢")
                return "\(grade) · \(ms)ms (HTTP \(code))"
            case .failed(let err):
                return "不可达 · \(err)"
            }
        }
    }

    private let targets: [ProbeTarget] = [
        ProbeTarget(name: "抖音 (国内直连)", category: "国内平台", urlString: "https://www.douyin.com/", hint: "建议直连"),
        ProbeTarget(name: "哔哩哔哩 (B站)", category: "国内平台", urlString: "https://api.bilibili.com/x/web-interface/nav", hint: "建议直连"),
        ProbeTarget(name: "知乎", category: "国内平台", urlString: "https://www.zhihu.com/", hint: "建议直连"),
        ProbeTarget(name: "小红书", category: "国内平台", urlString: "https://www.xiaohongshu.com/", hint: "建议直连"),
        ProbeTarget(name: "YouTube", category: "海外平台", urlString: "https://www.youtube.com/generate_204", hint: "建议开启代理/VPN"),
        ProbeTarget(name: "TikTok", category: "海外平台", urlString: "https://www.tiktok.com/", hint: "建议开启代理/VPN"),
        ProbeTarget(name: "X (Twitter)", category: "海外平台", urlString: "https://x.com/", hint: "建议开启代理/VPN"),
        ProbeTarget(name: "GitHub 自建漫源仓库", category: "漫源与插件", urlString: "https://raw.githubusercontent.com/HDZ123321/MyDouyin/main/plugins/comic/index.json", hint: "订阅与更新漫源"),
        ProbeTarget(name: "紳士漫畫 (Wnacg)", category: "漫源与插件", urlString: "https://www.wnacg.com/albums-index-page-1.html", hint: "多镜像自动容灾"),
        ProbeTarget(name: "美漫中文 (twmanga)", category: "漫源与插件", urlString: "https://www.twmanga.com/classify", hint: "免费中文美漫源"),
    ]

    private var statuses: [String: ProbeStatus] = [:]
    private var isProbing = false
    private let headerGlass = LiquidGlassSurfaceView(variant: .tintedChrome, cornerRadius: 20, isCapsule: false, interactive: false)
    private let summaryLabel = UILabel()
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "全平台网络体检"
        view.backgroundColor = Theme.canvas
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "重新测速",
            style: .done,
            target: self,
            action: #selector(runAllProbes)
        )

        headerGlass.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerGlass)

        summaryLabel.font = .systemFont(ofSize: 13.5, weight: .medium)
        summaryLabel.textColor = Theme.textSecondary
        summaryLabel.numberOfLines = 2
        summaryLabel.text = "正在并发探测国内/海外平台与自建漫源连通性…"
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        headerGlass.contentView.addSubview(summaryLabel)

        tableView.backgroundColor = Theme.canvas
        tableView.separatorColor = Theme.hairline
        tableView.cellLayoutMarginsFollowReadableWidth = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(SettingsValueCell.self, forCellReuseIdentifier: SettingsValueCell.reuseId)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)

        NSLayoutConstraint.activate([
            headerGlass.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            headerGlass.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            headerGlass.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),

            summaryLabel.topAnchor.constraint(equalTo: headerGlass.contentView.topAnchor, constant: 12),
            summaryLabel.leadingAnchor.constraint(equalTo: headerGlass.contentView.leadingAnchor, constant: 16),
            summaryLabel.trailingAnchor.constraint(equalTo: headerGlass.contentView.trailingAnchor, constant: -16),
            summaryLabel.bottomAnchor.constraint(equalTo: headerGlass.contentView.bottomAnchor, constant: -12),

            tableView.topAnchor.constraint(equalTo: headerGlass.bottomAnchor, constant: 8),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        runAllProbes()
    }

    @objc private func runAllProbes() {
        guard !isProbing else { return }
        isProbing = true
        for t in targets { statuses[t.urlString] = .probing }
        summaryLabel.text = "并发探测 \(targets.count) 个节点中（含 TUN VPN Fake-IP 兼容路径）…"
        tableView.reloadData()

        Task { @MainActor [weak self] in
            guard let self else { return }
            var okCount = 0
            await withTaskGroup(of: (String, ProbeStatus).self) { group in
                for t in self.targets {
                    let urlStr = t.urlString
                    group.addTask {
                        guard let url = URL(string: urlStr) else { return (urlStr, .failed("无效地址")) }
                        var req = URLRequest(url: url)
                        req.httpMethod = "HEAD"
                        req.timeoutInterval = 6
                        let start = Date()
                        do {
                            let (_, resp) = try await URLSession.shared.data(for: req)
                            let ms = max(1, Int(Date().timeIntervalSince(start) * 1000))
                            let code = (resp as? HTTPURLResponse)?.statusCode ?? 200
                            if (200..<400).contains(code) {
                                return (urlStr, .ok(ms: ms, code: code))
                            }
                            return (urlStr, .failed("HTTP \(code)"))
                        } catch {
                            return (urlStr, .failed("超时/受限"))
                        }
                    }
                }
                for await (urlStr, st) in group {
                    if case .ok = st { okCount += 1 }
                    self.statuses[urlStr] = st
                    self.tableView.reloadData()
                }
            }
            self.isProbing = false
            self.summaryLabel.text = "体检完成：\(okCount) / \(self.targets.count) 节点连通正常。点击任意行可复制该节点结果。"
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        targets.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: SettingsValueCell.reuseId, for: indexPath) as! SettingsValueCell
        let target = targets[indexPath.row]
        let status = statuses[target.urlString] ?? .idle
        let color: UIColor
        let symbol: String
        switch status {
        case .idle, .probing:
            color = SettingsPalette.slate
            symbol = "network"
        case .ok(let ms, _):
            color = ms < 400 ? SettingsPalette.emerald : SettingsPalette.amber
            symbol = "checkmark.circle.fill"
        case .failed:
            color = SettingsPalette.rose
            symbol = "exclamationmark.triangle.fill"
        }
        cell.configure(
            symbol: symbol,
            badgeColor: color,
            title: target.name,
            subtitle: "\(target.category) · \(target.hint)",
            value: status.summary,
            showsDisclosure: false,
            selectable: true,
            tabularValue: true
        )
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let t = targets[indexPath.row]
        let st = statuses[t.urlString]?.summary ?? "待检测"
        UIPasteboard.general.string = "\(t.name): \(st) (\(t.urlString))"
        ToastPresenter.show("已复制「\(t.name)」测速结果", in: self)
    }
}

// MARK: - Shared Native Settings Palette & Reusable Controls

enum SettingsPalette {
    static let cobalt = Theme.dynamic(light: UIColor(hex: 0x006CE0), dark: UIColor(hex: 0x0A84FF))
    static let indigo = Theme.dynamic(light: UIColor(hex: 0x4F46E5), dark: UIColor(hex: 0x6D6BFF))
    static let violet = Theme.dynamic(light: UIColor(hex: 0x7C3AED), dark: UIColor(hex: 0xA26BFF))
    static let rose = Theme.dynamic(light: UIColor(hex: 0xE11D48), dark: UIColor(hex: 0xFB4E6E))
    static let emerald = Theme.dynamic(light: UIColor(hex: 0x16A34A), dark: UIColor(hex: 0x30D158))
    static let teal = Theme.dynamic(light: UIColor(hex: 0x0D9488), dark: UIColor(hex: 0x2DD4BF))
    static let amber = Theme.dynamic(light: UIColor(hex: 0xD97706), dark: UIColor(hex: 0xFF9F0A))
    static let slate = Theme.dynamic(light: UIColor(hex: 0x475569), dark: UIColor(hex: 0x64748B))
    static let graphite = Theme.dynamic(light: UIColor(hex: 0x334155), dark: UIColor(hex: 0x525B6B))
}

/// Clean borderless monochrome SF Symbol leading icon (no colored square background).
@MainActor
final class SettingsIconBadgeView: UIView {
    private let iconView = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        translatesAutoresizingMaskIntoConstraints = false

        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = Theme.textSecondary
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 24),
            heightAnchor.constraint(equalToConstant: 24),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(lessThanOrEqualToConstant: 22),
            iconView.heightAnchor.constraint(lessThanOrEqualToConstant: 22),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(symbol: String, color: UIColor, pointSize: CGFloat = 18) {
        backgroundColor = .clear
        iconView.tintColor = Theme.textPrimary.withAlphaComponent(0.76)
        let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        iconView.image = UIImage(systemName: symbol, withConfiguration: config)
    }
}

/// Framed official porcelain platform icon with dynamic hairline border for Light & Dark cells.
@MainActor
final class SettingsModeIconView: UIView {
    private let imageView = UIImageView()

    init(size: CGFloat = 30) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = Theme.surfaceElevated
        applyContinuousCorners(size * 0.25)
        clipsToBounds = true
        layer.borderWidth = 1.0 / UIScreen.main.scale

        imageView.contentMode = .scaleAspectFill
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        observeUserInterfaceStyleChange { view in
            view.updateBorder()
        }
        updateBorder()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func updateBorder() {
        layer.borderColor = Theme.hairline.resolvedColor(with: traitCollection).cgColor
    }

    func configure(mode: ModeID) {
        ModeIcon.apply(mode, to: imageView)
    }
}

/// Helper to give every `.insetGrouped` cell consistent Porcelain/Black Hole surfaces and press highlights.
@MainActor
func applyNativeSettingsCellChrome(_ cell: UITableViewCell, selectable: Bool = true) {
    cell.backgroundColor = Theme.surface
    cell.selectionStyle = selectable ? .default : .none
    if selectable {
        let selectedBG = UIView()
        selectedBG.backgroundColor = Theme.surfaceElevated
        cell.selectedBackgroundView = selectedBG
    } else {
        cell.selectedBackgroundView = nil
    }
}

// MARK: - Settings Cells

@MainActor
private final class SettingsCompanionSummaryCell: UITableViewCell {
    static let reuseId = "SettingsCompanionSummaryCell"

    private let iconContainer = UIView()
    private let iconView = UIImageView()
    private let statusHalo = UIView()
    private let statusDot = UIView()
    private let nameLabel = UILabel()
    private let metaLabel = UILabel()
    private let statusPill = PillBadgeView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        applyNativeSettingsCellChrome(self, selectable: true)
        accessoryType = .disclosureIndicator

        iconContainer.backgroundColor = .clear
        iconContainer.layer.borderWidth = 0
        iconContainer.translatesAutoresizingMaskIntoConstraints = false

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 22, weight: .regular)
        iconView.image = UIImage(systemName: "desktopcomputer", withConfiguration: symbolConfig)
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.addSubview(iconView)

        statusHalo.layer.cornerRadius = 6
        statusHalo.translatesAutoresizingMaskIntoConstraints = false

        statusDot.layer.cornerRadius = 3.5
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusHalo.addSubview(statusDot)

        nameLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        nameLabel.textColor = Theme.textPrimary
        nameLabel.numberOfLines = 1
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        metaLabel.font = Theme.Font.tabularMeta(size: 12.5, weight: .regular)
        metaLabel.textColor = Theme.textSecondary
        metaLabel.numberOfLines = 1
        metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metaLabel.translatesAutoresizingMaskIntoConstraints = false

        statusPill.translatesAutoresizingMaskIntoConstraints = false
        statusPill.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusPill.setContentHuggingPriority(.required, for: .horizontal)

        let titleRow = UIStackView(arrangedSubviews: [statusHalo, nameLabel])
        titleRow.axis = .horizontal
        titleRow.alignment = .center
        titleRow.spacing = 6
        titleRow.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleRow.translatesAutoresizingMaskIntoConstraints = false

        let textStack = UIStackView(arrangedSubviews: [titleRow, metaLabel])
        textStack.axis = .vertical
        textStack.spacing = 4
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textStack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(iconContainer)
        contentView.addSubview(textStack)
        contentView.addSubview(statusPill)

        NSLayoutConstraint.activate([
            iconContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Theme.Space.lg),
            iconContainer.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconContainer.widthAnchor.constraint(equalToConstant: 24),
            iconContainer.heightAnchor.constraint(equalToConstant: 24),

            iconView.centerXAnchor.constraint(equalTo: iconContainer.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconContainer.centerYAnchor),

            statusHalo.widthAnchor.constraint(equalToConstant: 12),
            statusHalo.heightAnchor.constraint(equalToConstant: 12),
            statusDot.centerXAnchor.constraint(equalTo: statusHalo.centerXAnchor),
            statusDot.centerYAnchor.constraint(equalTo: statusHalo.centerYAnchor),
            statusDot.widthAnchor.constraint(equalToConstant: 7),
            statusDot.heightAnchor.constraint(equalToConstant: 7),

            textStack.leadingAnchor.constraint(equalTo: iconContainer.trailingAnchor, constant: Theme.Space.md),
            textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
            textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: statusPill.leadingAnchor, constant: -Theme.Space.sm),

            statusPill.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -Theme.Space.sm),
            statusPill.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])

        observeUserInterfaceStyleChange { cell in
            cell.updateBorder()
        }
        updateBorder()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func updateBorder() {
        iconContainer.layer.borderColor = Theme.hairline.resolvedColor(with: traitCollection).cgColor
    }

    func configure(peer: CompanionDevice?, accent: UIColor) {
        iconView.tintColor = Theme.textPrimary.withAlphaComponent(0.82)
        if let peer {
            let dotColor = peer.online ? Theme.positive : Theme.warning
            statusDot.backgroundColor = dotColor
            statusHalo.backgroundColor = dotColor.withAlphaComponent(0.20)
            nameLabel.text = peer.name
            metaLabel.text = "\(peer.host):\(peer.port) · \(peer.lastSyncText)"
            statusPill.configure(
                text: peer.online ? "已连接" : "离线",
                fill: dotColor.withAlphaComponent(0.14),
                ink: dotColor
            )
        } else {
            statusDot.backgroundColor = Theme.warning
            statusHalo.backgroundColor = Theme.warning.withAlphaComponent(0.20)
            nameLabel.text = "尚未连接客厅伴侣"
            metaLabel.text = "配对桌面或 NAS 同步账号与历史"
            statusPill.configure(
                text: "去配对",
                fill: Theme.surfaceElevated,
                ink: Theme.textSecondary
            )
        }
    }
}

@MainActor
private final class SettingsAppearanceCell: UITableViewCell {
    static let reuseId = "SettingsAppearanceCell"

    private let badge = SettingsIconBadgeView()
    private let titleLabel = UILabel()
    private let pickerButton = UIButton(type: .system)
    private var onSelect: ((AppAppearanceMode) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        applyNativeSettingsCellChrome(self, selectable: true)

        badge.configure(symbol: "circle.lefthalf.filled", color: SettingsPalette.indigo)

        titleLabel.text = "外观主题"
        titleLabel.font = Theme.Font.body()
        titleLabel.textColor = Theme.textPrimary
        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        var config = UIButton.Configuration.plain()
        config.baseForegroundColor = Theme.textSecondary
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 0)
        if #available(iOS 16.0, *) {
            config.indicator = .popup
        } else {
            config.image = UIImage(
                systemName: "chevron.up.chevron.down",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .medium)
            )
            config.imagePlacement = .trailing
            config.imagePadding = 4
        }
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFont.systemFont(ofSize: 14, weight: .regular)
            out.foregroundColor = Theme.textSecondary
            return out
        }
        pickerButton.configuration = config
        pickerButton.showsMenuAsPrimaryAction = true
        pickerButton.changesSelectionAsPrimaryAction = true
        pickerButton.setContentHuggingPriority(.required, for: .horizontal)
        pickerButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        pickerButton.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(badge)
        contentView.addSubview(titleLabel)
        contentView.addSubview(pickerButton)

        let minHeight = contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
        minHeight.priority = .defaultHigh

        NSLayoutConstraint.activate([
            minHeight,
            badge.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Theme.Space.lg),
            badge.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: Theme.Space.md),
            titleLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            pickerButton.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: Theme.Space.md),
            pickerButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -Theme.Space.lg),
            pickerButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(selected: AppAppearanceMode, onSelect: @escaping (AppAppearanceMode) -> Void) {
        self.onSelect = onSelect

        let actions = AppAppearanceMode.allCases.map { mode in
            let symbolName: String
            switch mode {
            case .system: symbolName = "circle.lefthalf.filled"
            case .light: symbolName = "sun.max"
            case .dark: symbolName = "moon.stars"
            }
            return UIAction(
                title: mode.label,
                image: UIImage(systemName: symbolName),
                state: mode == selected ? .on : .off
            ) { [weak self] _ in
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                self?.onSelect?(mode)
            }
        }
        pickerButton.menu = UIMenu(children: actions)
    }
}

@MainActor
final class SettingsValueCell: UITableViewCell {
    static let reuseId = "SettingsValueCell"

    private let badge = SettingsIconBadgeView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let valueLabel = UILabel()
    private let textStack = UIStackView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        applyNativeSettingsCellChrome(self, selectable: true)

        titleLabel.font = Theme.Font.body()
        titleLabel.textColor = Theme.textPrimary
        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        subtitleLabel.font = Theme.Font.meta()
        subtitleLabel.textColor = Theme.textSecondary
        subtitleLabel.numberOfLines = 2
        subtitleLabel.isHidden = true

        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(subtitleLabel)

        valueLabel.font = Theme.Font.body()
        valueLabel.textColor = Theme.textSecondary
        valueLabel.textAlignment = .right
        valueLabel.lineBreakMode = .byTruncatingMiddle
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)

        contentView.addSubview(badge)
        contentView.addSubview(textStack)
        contentView.addSubview(valueLabel)

        let minHeight = contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
        minHeight.priority = .defaultHigh

        NSLayoutConstraint.activate([
            minHeight,
            badge.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Theme.Space.lg),
            badge.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            textStack.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: Theme.Space.md),
            textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            textStack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            valueLabel.leadingAnchor.constraint(greaterThanOrEqualTo: textStack.trailingAnchor, constant: Theme.Space.md),
            valueLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -Theme.Space.md),
            valueLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        symbol: String,
        badgeColor: UIColor,
        title: String,
        subtitle: String? = nil,
        value: String?,
        showsDisclosure: Bool,
        selectable: Bool = true,
        tabularValue: Bool = false,
        titleColor: UIColor = Theme.textPrimary,
        isDimmed: Bool = false
    ) {
        badge.configure(symbol: symbol, color: badgeColor)
        titleLabel.text = title
        titleLabel.textColor = titleColor
        if let subtitle, !subtitle.isEmpty {
            subtitleLabel.text = subtitle
            subtitleLabel.isHidden = false
        } else {
            subtitleLabel.isHidden = true
        }
        valueLabel.text = value
        valueLabel.isHidden = (value == nil)
        valueLabel.font = tabularValue
            ? Theme.Font.tabularMeta(size: 14, weight: .regular)
            : .systemFont(ofSize: 14, weight: .regular)
        accessoryType = showsDisclosure ? .disclosureIndicator : .none
        applyNativeSettingsCellChrome(self, selectable: selectable && !isDimmed)
        contentView.alpha = isDimmed ? 0.45 : 1.0
    }
}

@MainActor
final class SettingsSwitchCell: UITableViewCell {
    static let reuseId = "SettingsSwitchCell"

    private let badge = SettingsIconBadgeView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let textStack = UIStackView()
    private let toggle = UISwitch()
    private var onToggle: ((Bool) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        applyNativeSettingsCellChrome(self, selectable: false)

        titleLabel.font = Theme.Font.body()
        titleLabel.textColor = Theme.textPrimary

        subtitleLabel.font = Theme.Font.meta()
        subtitleLabel.textColor = Theme.textSecondary
        subtitleLabel.numberOfLines = 2
        subtitleLabel.isHidden = true

        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(subtitleLabel)

        toggle.onTintColor = Theme.positive
        toggle.translatesAutoresizingMaskIntoConstraints = false
        toggle.addTarget(self, action: #selector(toggleChanged), for: .valueChanged)

        contentView.addSubview(badge)
        contentView.addSubview(textStack)
        contentView.addSubview(toggle)

        let minHeight = contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
        minHeight.priority = .defaultHigh

        NSLayoutConstraint.activate([
            minHeight,
            badge.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Theme.Space.lg),
            badge.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            textStack.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: Theme.Space.md),
            textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -Theme.Space.md),

            toggle.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -Theme.Space.lg),
            toggle.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        symbol: String,
        badgeColor: UIColor,
        title: String,
        subtitle: String?,
        isOn: Bool,
        isEnabled: Bool = true,
        onToggle: @escaping (Bool) -> Void
    ) {
        badge.configure(symbol: symbol, color: badgeColor)
        titleLabel.text = title
        if let subtitle, !subtitle.isEmpty {
            subtitleLabel.text = subtitle
            subtitleLabel.isHidden = false
        } else {
            subtitleLabel.isHidden = true
        }
        self.onToggle = onToggle
        toggle.setOn(isOn, animated: false)
        toggle.isEnabled = isEnabled
        contentView.alpha = isEnabled ? 1.0 : 0.45
    }

    @objc private func toggleChanged() {
        onToggle?(toggle.isOn)
    }
}
