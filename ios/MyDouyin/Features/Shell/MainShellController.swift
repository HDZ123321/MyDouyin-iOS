import AVFoundation
import UIKit

enum AppTab: Int, CaseIterable, Sendable {
    case discover = 0
    case search = 1
    case library = 2
    case settings = 3

    var title: String {
        switch self {
        case .discover: return "发现"
        case .search: return "搜索"
        case .library: return "片库"
        case .settings: return "设置"
        }
    }

    var symbolName: String {
        switch self {
        case .discover: return "sparkles.rectangle.stack"
        case .search: return "magnifyingglass"
        case .library: return compatSymbol("play.square.stack", fallback: "rectangle.stack.badge.play")
        case .settings: return "gearshape"
        }
    }

    var selectedSymbolName: String {
        switch self {
        case .discover: return "sparkles.rectangle.stack.fill"
        case .search: return "magnifyingglass"
        case .library: return compatSymbol("play.square.stack.fill", fallback: "rectangle.stack.badge.play.fill")
        case .settings: return "gearshape.fill"
        }
    }
}

/// Adaptive root shell: native UITabBarController on compact widths (iPhone) and
/// a 240pt frosted sidebar with direct 6-group mode switcher on regular widths (iPad / Mac Catalyst).
@MainActor
final class MainShellController: UIViewController {

    static let sidebarCollapsedKey = "MyDouyin.local.sidebarCollapsed"
    static let sidebarWidth: CGFloat = 240

    private let store: AppStore
    private let router: AppRouting
    private let defaults: UserDefaults

    /// The user's last fold of the regular-width sidebar; nothing but the user changes it.
    private(set) var isSidebarCollapsed: Bool

    /// The regular layout with its sidebar folded away: the content needs its own way back.
    var showsSidebarRevealButton: Bool {
        isRegularLayout == true && isSidebarCollapsed && !(isImmersiveDarkChromeActive && cleanScreenChromeHidden)
    }

    private var isSidebarEffectivelyCollapsed: Bool {
        isSidebarCollapsed || (isImmersiveDarkChromeActive && cleanScreenChromeHidden)
    }

    /// The bottom tab bar is there, and with it 发现 (re-tapped, the mode deck) and 搜索.
    var hasBottomTabBar: Bool { isRegularLayout == false }

    private var selectedTab: AppTab = .discover
    private var isRegularLayout: Bool?
    private var discoverWantsImmersiveDarkChrome = false
    private var cleanScreenChromeHidden = false
    private var lastAppliedImmersiveChrome: Bool?
    private var lastAppliedCompactTabBarHidden: Bool?
    private var lastAppliedCleanScreenChromeHidden: Bool?
    private var pendingSameDiscoverTabAtRoot = false

    private var isImmersiveDarkChromeActive: Bool {
        discoverWantsImmersiveDarkChrome && selectedTab == .discover
    }

    private var discoverBrowseController: BrowseViewController? {
        navControllers.first?.viewControllers.first as? BrowseViewController
    }

    var searchController: SearchViewController? {
        navControllers[AppTab.search.rawValue].viewControllers.first as? SearchViewController
    }

    private lazy var navControllers: [UINavigationController] = [
        makeNav(root: BrowseViewController(store: store, router: router), tab: .discover),
        makeNav(root: SearchViewController(store: store, router: router), tab: .search),
        makeNav(root: LibraryViewController(store: store, router: router), tab: .library),
        makeNav(root: SettingsViewController(store: store, router: router), tab: .settings),
    ]
    private var navPopDelegates: [ObjectIdentifier: NavInteractivePopDelegate] = [:]
    private var installedPopDelegateNavIDs: Set<ObjectIdentifier> = []

    private let compactTabBarController = UITabBarController()

    // Regular layout views (iPadOS Floating Liquid Glass Sidebar)
    private let regularContainerView = UIView()
    private let sidebarView = UIView()
    private let sidebarGlassView = LiquidGlassSurfaceView(
        variant: .tintedChrome,
        cornerRadius: Theme.LiquidGlass.Radius.floatingSidebar,
        isCapsule: false,
        interactive: false
    )
    private let sidebarScrollView = UIScrollView()
    private let sidebarStack = UIStackView()
    private let sidebarBrandSubtitle = UILabel()
    private var sidebarLeadingConstraint: NSLayoutConstraint!
    private lazy var sidebarEdgePan: UIScreenEdgePanGestureRecognizer = {
        let pan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleSidebarEdgePan(_:)))
        pan.edges = .left
        pan.delegate = self
        return pan
    }()
    private lazy var sidebarRevealItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            image: UIImage(systemName: "sidebar.left"),
            style: .plain,
            target: self,
            action: #selector(handleShowSidebar)
        )
        item.accessibilityLabel = "显示侧边栏"
        return item
    }()
    private var sidebarTabButtons: [AppTab: SidebarRowButton] = [:]
    private let sidebarGroupsStack = UIStackView()
    private var sidebarGroupButtons: [ModeGroup: SidebarModeRowButton] = [:]
    private let sidebarPluginsSection = UIStackView()
    private let sidebarPluginsCard = UIView()
    private let sidebarPluginsRowsStack = UIStackView()
    private var sidebarPluginButtons: [ModeID: SidebarPluginTileButton] = [:]
    private let regularContentHost = UIView()
    private weak var embeddedRegularNav: UINavigationController?

    // Persistent audio chrome: unified 2-in-1 single dock on compact iPhone,
    // bottom-trailing mini bar on regular iPad / Mac Catalyst.
    private let unifiedBottomDock = UnifiedBottomDockView()
    private var unifiedDockVisible = false
    private let miniAudioBar = MiniAudioBarView()
    private var regularMiniBarConstraints: [NSLayoutConstraint] = []
    private var miniBarVisible = false

    // In-app floating mini video player (YouTube/Bilibili-style Picture-in-App)
    private let floatingMiniVideoView = FloatingMiniVideoView()
    private var isFloatingVideoVisible = false

    // Top Liquid Glass clipboard quick-jump banner
    private var activeClipboardBanner: ClipboardLinkBannerView?
    private let incognitoBadgePill = UILabel()

    /// Main content area bounds in `targetView` coordinates so ToastPresenter centers cleanly
    /// beside the 240pt iPad floating sidebar rather than cutting across both columns.
    func toastContentFrame(in targetView: UIView) -> CGRect? {
        if isRegularLayout == true, !isSidebarEffectivelyCollapsed, regularContentHost.bounds.width > 120 {
            return regularContentHost.convert(regularContentHost.bounds, to: targetView)
        }
        return view.convert(view.bounds, to: targetView)
    }

    func showFloatingMiniVideo(
        player: AVPlayer,
        card: MediaCard,
        onExpand: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        floatingMiniVideoView.attach(player: player, card: card, onExpand: onExpand, onClose: onClose)
        if !isFloatingVideoVisible {
            isFloatingVideoVisible = true
            floatingMiniVideoView.isHidden = false
            floatingMiniVideoView.alpha = 0
            floatingMiniVideoView.transform = CGAffineTransform(scaleX: 0.88, y: 0.88)
            floatingMiniVideoView.positionInDefaultCorner(in: view, sidebarInset: isRegularLayout == true && !isSidebarEffectivelyCollapsed ? Self.sidebarWidth : 0)
            view.bringSubviewToFront(floatingMiniVideoView)
            UIView.animate(
                withDuration: Theme.LiquidGlass.Motion.releaseDuration,
                delay: 0,
                usingSpringWithDamping: 0.82,
                initialSpringVelocity: 0.4,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                self.floatingMiniVideoView.alpha = 1
                self.floatingMiniVideoView.transform = .identity
            }
        } else {
            view.bringSubviewToFront(floatingMiniVideoView)
        }
    }

    func hideFloatingMiniVideo() {
        guard isFloatingVideoVisible || !floatingMiniVideoView.isHidden else { return }
        isFloatingVideoVisible = false
        floatingMiniVideoView.detach()
        UIView.animate(withDuration: 0.2, animations: {
            self.floatingMiniVideoView.alpha = 0
            self.floatingMiniVideoView.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        }) { _ in
            self.floatingMiniVideoView.isHidden = true
            self.floatingMiniVideoView.transform = .identity
        }
    }

    func showClipboardBanner(for link: ClipboardDetectedLink) {
        activeClipboardBanner?.dismiss(animated: false)
        let banner = ClipboardLinkBannerView(
            link: link,
            onOpen: { [weak self] in
                guard let self else { return }
                self.activeClipboardBanner = nil
                self.router.handleClipboardLink(link)
            },
            onDismiss: { [weak self] in
                self?.activeClipboardBanner = nil
            }
        )
        activeClipboardBanner = banner
        banner.present(in: view, hostFrame: toastContentFrame(in: view) ?? view.bounds)
    }

    var activeNavigationController: UINavigationController {
        navControllers[selectedTab.rawValue]
    }

    init(store: AppStore, router: AppRouting, defaults: UserDefaults = .standard) {
        self.store = store
        self.router = router
        self.defaults = defaults
        self.isSidebarCollapsed = defaults.bool(forKey: Self.sidebarCollapsedKey)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeFirstResponder: Bool {
        true
    }

    override var preferredStatusBarStyle: UIStatusBarStyle {
        isImmersiveDarkChromeActive ? .lightContent : .default
    }

    /// On a phone the app stays upright; the long-video player, presented full screen, turns on its own.
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        traitCollection.userInterfaceIdiom == .phone ? .portrait : .all
    }

    override var keyCommands: [UIKeyCommand]? {
        var commands: [UIKeyCommand] = [
            makeKeyCommand(title: "短视频", input: "1", action: #selector(handleModeGroup1)),
            makeKeyCommand(title: "红果", input: "2", action: #selector(handleModeGroup2)),
            makeKeyCommand(title: "视频社区", input: "3", action: #selector(handleModeGroup3)),
            makeKeyCommand(title: "影视剧集", input: "4", action: #selector(handleModeGroup4)),
            makeKeyCommand(title: "聚合直播", input: "5", action: #selector(handleModeGroup5)),
            makeKeyCommand(title: "阅读听书", input: "6", action: #selector(handleModeGroup6)),
            makeKeyCommand(title: "插件", input: "7", action: #selector(handlePluginModeShortcut)),
            makeKeyCommand(title: "新建窗口", input: "n", action: #selector(handleNewWindowShortcut)),
            UIKeyCommand(title: "无痕浏览", action: #selector(handleIncognitoShortcut), input: "i", modifierFlags: [.command, .shift]),
            makeKeyCommand(title: "刷新当前页面", input: "r", action: #selector(handleRefreshShortcut)),
            makeKeyCommand(title: "全局指令面板", input: "p", action: #selector(handleCommandPaletteShortcut)),
            UIKeyCommand(title: "全局指令面板", action: #selector(handleCommandPaletteShortcut), input: "k", modifierFlags: [.command, .shift]),
            makeKeyCommand(title: "搜索", input: "k", action: #selector(handleSearchShortcut)),
            makeKeyCommand(title: "设置", input: ",", action: #selector(handleSettingsShortcut)),
            UIKeyCommand(title: "发现", action: #selector(handleTabDiscoverShortcut), input: "1", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "搜索页", action: #selector(handleSearchShortcut), input: "2", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "片库", action: #selector(handleTabLibraryShortcut), input: "3", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "设置页", action: #selector(handleSettingsShortcut), input: "4", modifierFlags: [.command, .shift]),
        ]
        if isRegularLayout == true {
            let title = isSidebarCollapsed ? "显示侧边栏" : "隐藏侧边栏"
            commands.append(UIKeyCommand(title: title, action: #selector(handleToggleSidebar), input: "s", modifierFlags: [.command, .control]))
            commands.append(UIKeyCommand(title: title, action: #selector(handleToggleSidebar), input: "\\", modifierFlags: .command))
        }
        for command in commands {
            command.wantsPriorityOverSystemBehavior = true
        }
        return commands
    }

    private func makeKeyCommand(title: String, input: String, action: Selector) -> UIKeyCommand {
        UIKeyCommand(title: title, action: action, input: input, modifierFlags: .command)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.canvas

        configureTabBarAppearance()
        compactTabBarController.delegate = self

        let tabLongPress = UILongPressGestureRecognizer(target: self, action: #selector(handleTabBarLongPress(_:)))
        tabLongPress.minimumPressDuration = 0.35
        tabLongPress.cancelsTouchesInView = true
        compactTabBarController.tabBar.addGestureRecognizer(tabLongPress)

        setupRegularChrome()
        setupMiniAudioBar()
        setupUnifiedBottomDock()
        setupFloatingMiniVideo()

        updateAdaptiveLayout(force: true)
        syncAccentColors()
        syncAudioBar(animated: false)
        syncPrivacyIndicators()

        observeHorizontalSizeClassChange { vc in
            vc.updateAdaptiveLayout(force: false)
        }
        observeUserInterfaceStyleChange { vc in
            vc.updateTraitDependentAppearance()
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleModeDidChange),
            name: .myDouyinModeDidChange,
            object: store
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSettingsDidChange),
            name: .myDouyinSettingsDidChange,
            object: store
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioDidChange),
            name: .myDouyinAudioDidChange,
            object: store
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSettingsSaveFailed(_:)),
            name: .myDouyinSettingsSaveFailed,
            object: store
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handlePrivacyDidChange),
            name: .myDouyinPrivacyDidChange,
            object: nil
        )
    }

    private func setupFloatingMiniVideo() {
        floatingMiniVideoView.isHidden = true
        floatingMiniVideoView.alpha = 0
        view.addSubview(floatingMiniVideoView)
    }

    private func syncPrivacyIndicators() {
        let incognito = PrivacySecurityManager.shared.isIncognitoEnabled
        incognitoBadgePill.isHidden = !incognito
    }

    @objc private func handlePrivacyDidChange() {
        syncPrivacyIndicators()
        refreshSidebarSelections()
    }

    @objc private func handleNewWindowShortcut() {
        router.openNewWindow(mode: store.activeMode)
    }

    @objc private func handleIncognitoShortcut() {
        let next = !PrivacySecurityManager.shared.isIncognitoEnabled
        PrivacySecurityManager.shared.isIncognitoEnabled = next
        ToastPresenter.show(next ? "已开启无痕浏览：不记录历史与搜索" : "已关闭无痕浏览", in: self)
    }

    func selectTab(_ tab: AppTab, triggerReselectAction: Bool = true) {
        if tab == .library, PrivacySecurityManager.shared.needsLibraryUnlock {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let ok = await PrivacySecurityManager.shared.authenticate(
                    reason: "验证身份以访问受保护的片库与收藏",
                    scopeKey: "library"
                )
                if ok {
                    self.selectTab(tab, triggerReselectAction: triggerReselectAction)
                } else {
                    ToastPresenter.show("未通过隐私验证", in: self)
                }
            }
            return
        }
        if selectedTab == tab {
            let wasAtRoot = activeNavigationController.viewControllers.count <= 1
            activeNavigationController.popToRootViewController(animated: true)
            if tab == .discover {
                if wasAtRoot && triggerReselectAction {
                    discoverBrowseController?.refreshActiveFeedAndScrollToTop()
                } else {
                    discoverBrowseController?.syncWithStoreIfNeeded()
                }
            }
            applyImmersiveChromeStyle()
            return
        }
        cleanScreenChromeHidden = false
        selectedTab = tab
        if isRegularLayout == true {
            mountRegularNav(navControllers[tab.rawValue])
            refreshSidebarSelections()
        } else {
            compactTabBarController.selectedIndex = tab.rawValue
        }
        if tab == .discover {
            discoverBrowseController?.syncWithStoreIfNeeded()
        }
        applyImmersiveChromeStyle()
    }

    /// Folds the regular-width sidebar away so the content takes the whole width, or brings it back,
    /// and remembers the choice across launches.
    func setSidebarCollapsed(_ collapsed: Bool, animated: Bool) {
        guard isSidebarCollapsed != collapsed else { return }
        isSidebarCollapsed = collapsed
        defaults.set(collapsed, forKey: Self.sidebarCollapsedKey)
        applySidebarState(animated: animated)
    }

    func toggleSidebar(animated: Bool = true) {
        guard isRegularLayout == true else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        setSidebarCollapsed(!isSidebarCollapsed, animated: animated)
    }

    func refreshActiveFeed() {
        if selectedTab == .discover {
            discoverBrowseController?.refreshActiveFeedAndScrollToTop()
        }
    }

    private func applySidebarState(animated: Bool) {
        let collapsed = isSidebarEffectivelyCollapsed
        sidebarLeadingConstraint.constant = collapsed ? -Self.sidebarWidth : 0
        sidebarEdgePan.isEnabled = showsSidebarRevealButton
        if !collapsed {
            sidebarView.isHidden = false
        }
        let finish = { [weak self] in
            guard let self else { return }
            self.sidebarView.isHidden = self.isSidebarEffectivelyCollapsed
            self.discoverBrowseController?.refreshBottomOverlayInset()
        }
        if animated, view.window != nil, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(
                withDuration: Theme.LiquidGlass.Motion.releaseDuration,
                delay: 0,
                usingSpringWithDamping: 0.84,
                initialSpringVelocity: 0.25,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.view.layoutIfNeeded()
                self.sidebarGlassView.alpha = collapsed ? 0.0 : 1.0
            } completion: { _ in
                finish()
            }
        } else {
            view.setNeedsLayout()
            sidebarGlassView.alpha = collapsed ? 0.0 : 1.0
            finish()
        }
        syncSidebarRevealButtons()
    }

    /// The tab roots carry the reveal button in their navigation bar; Discover, whose bar is hidden,
    /// draws its own in the feed's top row.
    private func syncSidebarRevealButtons() {
        let show = showsSidebarRevealButton
        for nav in navControllers {
            guard let root = nav.viewControllers.first else { continue }
            var items = (root.navigationItem.leftBarButtonItems ?? []).filter { $0 !== sidebarRevealItem }
            if show {
                items.insert(sidebarRevealItem, at: 0)
            }
            root.navigationItem.leftBarButtonItems = items.isEmpty ? nil : items
        }
        discoverBrowseController?.refreshShellButtons()
    }

    /// Switches the root shell chrome (compact Tab Bar / regular left sidebar / status bar)
    /// into cinema-dark mode while `.discover` presents a full-screen immersive swipe stream.
    func setImmersiveDarkChrome(_ active: Bool) {
        discoverWantsImmersiveDarkChrome = active
        if !active {
            cleanScreenChromeHidden = false
        }
        applyImmersiveChromeStyle()
    }

    /// Hides or reveals the dark translucent compact Tab Bar when Clean Screen toggles
    /// inside an embedded immersive swipe feed.
    func setCleanScreenChromeHidden(_ hidden: Bool, animated: Bool) {
        guard cleanScreenChromeHidden != hidden else { return }
        cleanScreenChromeHidden = hidden
        applyImmersiveChromeStyle(animated: animated)
    }

    private var lastReportedClearance: CGFloat = -1

    /// Vertical clearance from the bottom screen edge needed to clear the compact Tab Bar
    /// and floating mini audio bar so embedded full-screen swipe overlays never overlap chrome.
    var compactTabBarClearance: CGFloat {
        if isRegularLayout == true {
            return miniBarVisible ? (view.safeAreaInsets.bottom + 76) : 0
        }
        if unifiedDockVisible {
            return view.safeAreaInsets.bottom + 72
        }
        if lastAppliedCompactTabBarHidden == true {
            return 0
        }
        let tabBar = compactTabBarController.tabBar
        let tabBarHeight: CGFloat
        if tabBar.window != nil, tabBar.bounds.height > 0, let container = tabBar.superview {
            let converted = view.convert(tabBar.frame, from: container)
            let fromBottom = max(0, view.bounds.maxY - converted.minY)
            if fromBottom > 0 && fromBottom <= max(view.bounds.height * 0.35, 120) {
                tabBarHeight = fromBottom
            } else {
                tabBarHeight = max(tabBar.bounds.height, view.safeAreaInsets.bottom + 49)
            }
        } else {
            tabBarHeight = max(view.safeAreaInsets.bottom + 49, 83)
        }
        return tabBarHeight
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if view.bounds.width > 0 {
            updateAdaptiveLayout(force: false)
            if isFloatingVideoVisible {
                floatingMiniVideoView.positionInDefaultCorner(
                    in: view,
                    sidebarInset: isRegularLayout == true && !isSidebarEffectivelyCollapsed ? Self.sidebarWidth : 0
                )
            }
        }
        let clearance = compactTabBarClearance
        if abs(clearance - lastReportedClearance) > 0.5 {
            lastReportedClearance = clearance
            discoverBrowseController?.refreshBottomOverlayInset()
        }
    }

    private func applyImmersiveChromeStyle(force: Bool = false, animated: Bool = false) {
        let immersive = isImmersiveDarkChromeActive
        let cleanHidden = immersive && cleanScreenChromeHidden
        let pushedHidesTabBar = activeNavigationController.viewControllers.count > 1
            && activeNavigationController.topViewController?.hidesBottomBarWhenPushed == true
        let isCompact = isRegularLayout == false
        let showUnifiedDock = isCompact && !immersive && !pushedHidesTabBar && store.activeAudio != nil
        let hideCompactTabBar = isCompact && (cleanHidden || showUnifiedDock || pushedHidesTabBar)

        if !force,
           immersive == lastAppliedImmersiveChrome,
           hideCompactTabBar == lastAppliedCompactTabBarHidden,
           showUnifiedDock == unifiedDockVisible,
           cleanHidden == lastAppliedCleanScreenChromeHidden {
            return
        }
        lastAppliedImmersiveChrome = immersive
        lastAppliedCompactTabBarHidden = hideCompactTabBar
        lastAppliedCleanScreenChromeHidden = cleanHidden
        unifiedDockVisible = showUnifiedDock

        compactTabBarController.overrideUserInterfaceStyle = immersive ? .dark : .unspecified
        compactTabBarController.tabBar.overrideUserInterfaceStyle = immersive ? .dark : .unspecified
        configureTabBarAppearance()
        let activeAccent = Theme.accent(for: store.activeMode)
        compactTabBarController.tabBar.tintColor = immersive ? .white : activeAccent

        if isCompact {
            if hideCompactTabBar {
                if #available(iOS 18.0, *) {
                    compactTabBarController.setTabBarHidden(true, animated: animated)
                }
                if animated {
                    UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
                        self.compactTabBarController.tabBar.alpha = 0
                    } completion: { [weak self] _ in
                        guard let self, self.lastAppliedCompactTabBarHidden == true else { return }
                        self.compactTabBarController.tabBar.isHidden = true
                    }
                } else {
                    compactTabBarController.tabBar.isHidden = true
                    compactTabBarController.tabBar.alpha = 0
                }
            } else {
                compactTabBarController.tabBar.isHidden = false
                if #available(iOS 18.0, *) {
                    compactTabBarController.setTabBarHidden(false, animated: animated)
                }
                if animated {
                    UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                        self.compactTabBarController.tabBar.alpha = 1
                    }
                } else {
                    compactTabBarController.tabBar.alpha = 1
                }
            }

            unifiedBottomDock.updateSelection(tab: selectedTab, accent: activeAccent)
            unifiedBottomDock.isHidden = !showUnifiedDock
            unifiedBottomDock.alpha = showUnifiedDock ? 1 : 0
            if showUnifiedDock {
                view.bringSubviewToFront(unifiedBottomDock)
            }
        } else {
            unifiedBottomDock.isHidden = true
            unifiedBottomDock.alpha = 0
        }

        sidebarView.overrideUserInterfaceStyle = immersive ? .dark : .unspecified
        sidebarGlassView.isImmersiveDark = immersive
        view.backgroundColor = immersive ? .black : Theme.canvas
        regularContainerView.backgroundColor = immersive ? .black : Theme.canvas
        regularContentHost.backgroundColor = immersive ? .black : Theme.canvas

        miniAudioBar.overrideUserInterfaceStyle = immersive ? .dark : .unspecified
        miniAudioBar.setImmersiveDark(immersive)
        if isRegularLayout == true {
            applySidebarState(animated: animated)
        }

        let clearance = compactTabBarClearance
        lastReportedClearance = clearance
        discoverBrowseController?.refreshBottomOverlayInset()

        setNeedsStatusBarAppearanceUpdate()
    }

    // MARK: - Navigation & Tab Bar Setup

    private func makeNav(root: UIViewController, tab: AppTab) -> UINavigationController {
        let nav = UINavigationController(rootViewController: root)
        nav.delegate = self
        let popDelegate = NavInteractivePopDelegate(navigationController: nav)
        let navID = ObjectIdentifier(nav)
        navPopDelegates[navID] = popDelegate
        if let pop = nav.interactivePopGestureRecognizer {
            pop.delegate = popDelegate
            installedPopDelegateNavIDs.insert(navID)
        }
        let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        let selectedConfig = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        nav.tabBarItem = UITabBarItem(
            title: tab.title,
            image: UIImage(systemName: tab.symbolName, withConfiguration: config),
            selectedImage: UIImage(systemName: tab.selectedSymbolName, withConfiguration: selectedConfig)
        )
        applyNavigationBarAppearance(to: nav)
        return nav
    }

    private func ensureInteractivePopDelegate(for nav: UINavigationController) {
        guard let pop = nav.interactivePopGestureRecognizer else { return }
        let navID = ObjectIdentifier(nav)
        let expected: NavInteractivePopDelegate
        if let existing = navPopDelegates[navID] {
            expected = existing
        } else {
            let created = NavInteractivePopDelegate(navigationController: nav)
            navPopDelegates[navID] = created
            expected = created
        }
        if !installedPopDelegateNavIDs.contains(navID) {
            let currentDelegate = pop.delegate as AnyObject?
            let childOwnsDelegate = nav.viewControllers.contains { ($0 as AnyObject) === currentDelegate }
            if !childOwnsDelegate {
                pop.delegate = expected
            }
            installedPopDelegateNavIDs.insert(navID)
        } else if pop.delegate == nil {
            pop.delegate = expected
        }
        if !pop.isEnabled {
            pop.isEnabled = true
        }
    }

    private func applyNavigationBarAppearance(to nav: UINavigationController) {
        let appearance = UINavigationBarAppearance()
        appearance.configureWithDefaultBackground()
        appearance.backgroundEffect = UIBlurEffect(style: .systemChromeMaterial)
        appearance.backgroundColor = Theme.LiquidGlass.tintedSurface
        appearance.shadowColor = Theme.LiquidGlass.edgeStroke
        appearance.titleTextAttributes = [
            .foregroundColor: Theme.textPrimary,
            .font: UIFont.systemFont(ofSize: 17, weight: .bold),
        ]
        appearance.largeTitleTextAttributes = [
            .foregroundColor: Theme.textPrimary,
            .font: Theme.Font.pageTitle(),
        ]
        let scrollEdge = UINavigationBarAppearance()
        scrollEdge.configureWithOpaqueBackground()
        scrollEdge.backgroundColor = Theme.canvas
        scrollEdge.shadowColor = .clear
        scrollEdge.titleTextAttributes = appearance.titleTextAttributes
        scrollEdge.largeTitleTextAttributes = appearance.largeTitleTextAttributes
        nav.navigationBar.standardAppearance = appearance
        nav.navigationBar.scrollEdgeAppearance = scrollEdge
        nav.navigationBar.compactAppearance = appearance
        nav.navigationBar.isTranslucent = true
    }

    private func configureTabBarAppearance() {
        let immersive = isImmersiveDarkChromeActive
        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        appearance.backgroundEffect = UIBlurEffect(style: immersive ? .systemUltraThinMaterialDark : .systemChromeMaterial)
        appearance.backgroundColor = immersive
            ? UIColor.black.withAlphaComponent(0.72)
            : Theme.surface.withAlphaComponent(0.78)
        appearance.shadowColor = immersive
            ? UIColor(white: 1.0, alpha: 0.10)
            : Theme.hairline

        let unselectedColor: UIColor = immersive ? UIColor(white: 1.0, alpha: 0.62) : Theme.textSecondary
        let normalAttrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: unselectedColor,
            .font: UIFont.systemFont(ofSize: 10.5, weight: .medium),
        ]
        let selectedAttrs: [NSAttributedString.Key: Any] = immersive
            ? [
                .foregroundColor: UIColor.white,
                .font: UIFont.systemFont(ofSize: 10.5, weight: .semibold),
            ]
            : [
                .font: UIFont.systemFont(ofSize: 10.5, weight: .semibold),
            ]
        for layout in [appearance.stackedLayoutAppearance, appearance.inlineLayoutAppearance, appearance.compactInlineLayoutAppearance] {
            layout.normal.iconColor = unselectedColor
            layout.normal.titleTextAttributes = normalAttrs
            layout.selected.iconColor = immersive ? .white : nil
            layout.selected.titleTextAttributes = selectedAttrs
        }

        compactTabBarController.tabBar.standardAppearance = appearance
        compactTabBarController.tabBar.scrollEdgeAppearance = appearance
        compactTabBarController.tabBar.unselectedItemTintColor = unselectedColor
        compactTabBarController.tabBar.isTranslucent = true
    }

    // MARK: - Regular Frosted Sidebar Setup

    private func setupRegularChrome() {
        regularContainerView.backgroundColor = Theme.canvas
        regularContainerView.isHidden = true
        regularContainerView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(regularContainerView)

        sidebarView.backgroundColor = .clear
        sidebarView.translatesAutoresizingMaskIntoConstraints = false
        regularContainerView.addSubview(sidebarView)
        regularContainerView.addGestureRecognizer(sidebarEdgePan)

        // Left swipe inside the floating glass sidebar collapses it smoothly with one hand.
        let sidebarCollapseSwipe = UISwipeGestureRecognizer(target: self, action: #selector(handleHideSidebar))
        sidebarCollapseSwipe.direction = .left
        sidebarView.addGestureRecognizer(sidebarCollapseSwipe)

        sidebarGlassView.translatesAutoresizingMaskIntoConstraints = false
        sidebarView.addSubview(sidebarGlassView)

        sidebarScrollView.alwaysBounceVertical = true
        sidebarScrollView.showsVerticalScrollIndicator = false
        sidebarScrollView.translatesAutoresizingMaskIntoConstraints = false
        sidebarGlassView.contentView.addSubview(sidebarScrollView)

        sidebarStack.axis = .vertical
        sidebarStack.spacing = 6
        sidebarStack.translatesAutoresizingMaskIntoConstraints = false
        sidebarScrollView.addSubview(sidebarStack)

        // Brand header
        let brandHeader = makeSidebarBrandHeader()
        sidebarStack.addArrangedSubview(brandHeader)
        sidebarStack.setCustomSpacing(10, after: brandHeader)

        // Floating quick-search capsule (⌘K) inside the sidebar for one-tap jump
        let quickSearchPill = SidebarQuickSearchPill()
        quickSearchPill.onTap = { [weak self] in
            guard let self else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self.openQuickSearch()
        }
        let paletteHold = UILongPressGestureRecognizer(target: self, action: #selector(handleSidebarQuickSearchLongPress(_:)))
        paletteHold.minimumPressDuration = 0.32
        quickSearchPill.addGestureRecognizer(paletteHold)
        sidebarStack.addArrangedSubview(quickSearchPill)
        sidebarStack.setCustomSpacing(12, after: quickSearchPill)

        // Primary 4 navigation rows (with keyboard shortcut badges on iPad)
        let tabShortcuts: [AppTab: String] = [
            .discover: "⌘⇧1",
            .search: "⌘K",
            .library: "⌘⇧3",
            .settings: "⌘,",
        ]
        for tab in AppTab.allCases {
            let row = SidebarRowButton(title: tab.title, symbolName: tab.symbolName, shortcut: tabShortcuts[tab])
            row.onTap = { [weak self] in
                self?.selectTab(tab)
            }
            if tab == .discover {
                let discoverHold = UILongPressGestureRecognizer(target: self, action: #selector(handleSidebarDiscoverLongPress(_:)))
                discoverHold.minimumPressDuration = 0.35
                row.addGestureRecognizer(discoverHold)
            }
            sidebarTabButtons[tab] = row
            sidebarStack.addArrangedSubview(row)
        }

        let divider = UIView()
        divider.backgroundColor = Theme.hairline
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.heightAnchor.constraint(equalToConstant: 1.0 / max(traitCollection.displayScale, 2.0)).isActive = true
        sidebarStack.setCustomSpacing(14, after: sidebarTabButtons[.settings]!)
        sidebarStack.addArrangedSubview(divider)
        sidebarStack.setCustomSpacing(14, after: divider)

        // Mode switcher section header
        let sectionHeader = UIStackView()
        sectionHeader.axis = .horizontal
        sectionHeader.alignment = .center
        sectionHeader.isLayoutMarginsRelativeArrangement = true
        sectionHeader.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 2, trailing: 10)

        let sectionLabel = UILabel()
        sectionLabel.text = "内置平台"
        sectionLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        sectionLabel.textColor = Theme.textTertiary

        let shortcutHint = UILabel()
        shortcutHint.text = "⌘1–6"
        shortcutHint.font = Theme.Font.tabularMeta(size: 11, weight: .medium)
        shortcutHint.textColor = Theme.textTertiary

        sectionHeader.addArrangedSubview(sectionLabel)
        sectionHeader.addArrangedSubview(UIView())
        sectionHeader.addArrangedSubview(shortcutHint)
        sidebarStack.addArrangedSubview(sectionHeader)

        sidebarGroupsStack.axis = .vertical
        sidebarGroupsStack.spacing = 4
        sidebarStack.addArrangedSubview(sidebarGroupsStack)

        // Separated 插件 section (shown when at least one plugin is visible)
        sidebarPluginsSection.axis = .vertical
        sidebarPluginsSection.spacing = 6
        sidebarPluginsSection.accessibilityIdentifier = "sidebar.plugins.section"

        let pluginsHeader = UIStackView()
        pluginsHeader.axis = .horizontal
        pluginsHeader.alignment = .center
        pluginsHeader.isLayoutMarginsRelativeArrangement = true
        pluginsHeader.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10)

        let pluginsLabel = UILabel()
        pluginsLabel.text = "插件"
        pluginsLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        pluginsLabel.textColor = Theme.textTertiary

        let pluginsShortcut = UILabel()
        pluginsShortcut.text = "⌘7"
        pluginsShortcut.font = Theme.Font.tabularMeta(size: 11, weight: .medium)
        pluginsShortcut.textColor = Theme.textTertiary

        pluginsHeader.addArrangedSubview(pluginsLabel)
        pluginsHeader.addArrangedSubview(UIView())
        pluginsHeader.addArrangedSubview(pluginsShortcut)

        sidebarPluginsCard.backgroundColor = Theme.surfaceElevated
        sidebarPluginsCard.applyContinuousCorners(12)
        sidebarPluginsCard.translatesAutoresizingMaskIntoConstraints = false

        sidebarPluginsRowsStack.axis = .vertical
        sidebarPluginsRowsStack.spacing = 4
        sidebarPluginsRowsStack.translatesAutoresizingMaskIntoConstraints = false
        sidebarPluginsCard.addSubview(sidebarPluginsRowsStack)

        NSLayoutConstraint.activate([
            sidebarPluginsRowsStack.topAnchor.constraint(equalTo: sidebarPluginsCard.topAnchor, constant: 6),
            sidebarPluginsRowsStack.leadingAnchor.constraint(equalTo: sidebarPluginsCard.leadingAnchor, constant: 6),
            sidebarPluginsRowsStack.trailingAnchor.constraint(equalTo: sidebarPluginsCard.trailingAnchor, constant: -6),
            sidebarPluginsRowsStack.bottomAnchor.constraint(equalTo: sidebarPluginsCard.bottomAnchor, constant: -6),
        ])

        sidebarPluginsSection.addArrangedSubview(pluginsHeader)
        sidebarPluginsSection.addArrangedSubview(sidebarPluginsCard)

        sidebarStack.setCustomSpacing(12, after: sidebarGroupsStack)
        sidebarStack.addArrangedSubview(sidebarPluginsSection)

        rebuildSidebarModeRows()

        // All platforms deck shortcut button
        let deckRow = SidebarRowButton(title: "展开平台面板", symbolName: "square.grid.2x2")
        deckRow.onTap = { [weak self] in
            guard let self else { return }
            self.router.presentModeDeck(from: self)
        }
        sidebarStack.setCustomSpacing(14, after: sidebarPluginsSection)
        sidebarStack.addArrangedSubview(deckRow)

        regularContentHost.backgroundColor = Theme.canvas
        regularContentHost.translatesAutoresizingMaskIntoConstraints = false
        regularContainerView.addSubview(regularContentHost)

        sidebarLeadingConstraint = sidebarView.leadingAnchor.constraint(equalTo: regularContainerView.leadingAnchor)

        NSLayoutConstraint.activate([
            regularContainerView.topAnchor.constraint(equalTo: view.topAnchor),
            regularContainerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            regularContainerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            regularContainerView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            sidebarView.topAnchor.constraint(equalTo: regularContainerView.topAnchor),
            sidebarLeadingConstraint,
            sidebarView.bottomAnchor.constraint(equalTo: regularContainerView.bottomAnchor),
            sidebarView.widthAnchor.constraint(equalToConstant: Self.sidebarWidth),

            // Floating Liquid Glass panel inset inside the 240pt sidebar lane (preserves contentFrame width)
            sidebarGlassView.topAnchor.constraint(equalTo: sidebarView.safeAreaLayoutGuide.topAnchor, constant: 8),
            sidebarGlassView.leadingAnchor.constraint(equalTo: sidebarView.leadingAnchor, constant: 10),
            sidebarGlassView.trailingAnchor.constraint(equalTo: sidebarView.trailingAnchor, constant: -6),
            sidebarGlassView.bottomAnchor.constraint(equalTo: sidebarView.safeAreaLayoutGuide.bottomAnchor, constant: -10),

            sidebarScrollView.topAnchor.constraint(equalTo: sidebarGlassView.contentView.topAnchor),
            sidebarScrollView.leadingAnchor.constraint(equalTo: sidebarGlassView.contentView.leadingAnchor),
            sidebarScrollView.trailingAnchor.constraint(equalTo: sidebarGlassView.contentView.trailingAnchor),
            sidebarScrollView.bottomAnchor.constraint(equalTo: sidebarGlassView.contentView.bottomAnchor),

            sidebarStack.topAnchor.constraint(equalTo: sidebarScrollView.contentLayoutGuide.topAnchor, constant: Theme.Space.md),
            sidebarStack.leadingAnchor.constraint(equalTo: sidebarScrollView.contentLayoutGuide.leadingAnchor, constant: 10),
            sidebarStack.trailingAnchor.constraint(equalTo: sidebarScrollView.contentLayoutGuide.trailingAnchor, constant: -10),
            sidebarStack.bottomAnchor.constraint(equalTo: sidebarScrollView.contentLayoutGuide.bottomAnchor, constant: -Theme.Space.lg),
            sidebarStack.widthAnchor.constraint(equalTo: sidebarScrollView.frameLayoutGuide.widthAnchor, constant: -20),

            regularContentHost.topAnchor.constraint(equalTo: regularContainerView.topAnchor),
            regularContentHost.leadingAnchor.constraint(equalTo: sidebarView.trailingAnchor),
            regularContentHost.trailingAnchor.constraint(equalTo: regularContainerView.trailingAnchor),
            regularContentHost.bottomAnchor.constraint(equalTo: regularContainerView.bottomAnchor),
        ])
    }

    private func makeSidebarBrandHeader() -> UIView {
        let container = UIView()
        let iconView = UIImageView(image: UIImage(named: "mode_douyin"))
        iconView.contentMode = .scaleAspectFit
        iconView.applyContinuousCorners(9)
        iconView.clipsToBounds = true
        iconView.layer.borderWidth = 1.0 / max(traitCollection.displayScale, 2.0)
        iconView.layer.borderColor = Theme.hairline.resolvedColor(with: traitCollection).cgColor
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let nameLabel = UILabel()
        nameLabel.text = "MyDouyin"
        nameLabel.font = .systemFont(ofSize: 18, weight: .bold)
        nameLabel.textColor = Theme.textPrimary

        sidebarBrandSubtitle.text = store.activeMode.brandName
        sidebarBrandSubtitle.font = Theme.Font.meta()
        sidebarBrandSubtitle.textColor = Theme.textSecondary

        incognitoBadgePill.text = "无痕"
        incognitoBadgePill.font = .systemFont(ofSize: 10, weight: .bold)
        incognitoBadgePill.textColor = .white
        incognitoBadgePill.backgroundColor = Theme.LiquidGlass.focus
        incognitoBadgePill.textAlignment = .center
        incognitoBadgePill.applyContinuousCorners(7)
        incognitoBadgePill.clipsToBounds = true
        incognitoBadgePill.isHidden = !PrivacySecurityManager.shared.isIncognitoEnabled
        incognitoBadgePill.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            incognitoBadgePill.widthAnchor.constraint(greaterThanOrEqualToConstant: 30),
            incognitoBadgePill.heightAnchor.constraint(equalToConstant: 16),
        ])

        let subtitleRow = UIStackView(arrangedSubviews: [sidebarBrandSubtitle, incognitoBadgePill])
        subtitleRow.axis = .horizontal
        subtitleRow.spacing = 5
        subtitleRow.alignment = .center

        let titleStack = UIStackView(arrangedSubviews: [nameLabel, subtitleRow])
        titleStack.axis = .vertical
        titleStack.spacing = 1
        titleStack.translatesAutoresizingMaskIntoConstraints = false

        let collapseButton = UIButton(type: .system)
        collapseButton.setImage(
            UIImage(systemName: "sidebar.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)),
            for: .normal
        )
        collapseButton.tintColor = Theme.textSecondary
        collapseButton.accessibilityLabel = "隐藏侧边栏"
        collapseButton.addTarget(self, action: #selector(handleHideSidebar), for: .touchUpInside)
        collapseButton.enablePadPointerInteraction(style: .highlight)
        collapseButton.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(iconView)
        container.addSubview(titleStack)
        container.addSubview(collapseButton)

        NSLayoutConstraint.activate([
            iconView.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
            iconView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            iconView.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4),
            iconView.widthAnchor.constraint(equalToConstant: 36),
            iconView.heightAnchor.constraint(equalToConstant: 36),

            titleStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            titleStack.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            titleStack.trailingAnchor.constraint(lessThanOrEqualTo: collapseButton.leadingAnchor, constant: -4),

            collapseButton.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            collapseButton.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            collapseButton.widthAnchor.constraint(equalToConstant: 40),
            collapseButton.heightAnchor.constraint(equalToConstant: 40),
        ])
        return container
    }

    private func rebuildSidebarModeRows() {
        sidebarGroupsStack.arrangedSubviews.forEach {
            sidebarGroupsStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        sidebarGroupButtons.removeAll()

        for group in store.visibleBuiltInGroups {
            let row = SidebarModeRowButton()
            row.accessibilityIdentifier = "sidebar.group.\(group.rawValue)"
            row.onTap = { [weak self] in
                guard let self else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                self.store.selectOrCycleBuiltInGroup(group)
                self.selectTab(.discover, triggerReselectAction: false)
            }
            row.menuProvider = { [weak self] in
                guard let self else { return nil }
                let modes = self.store.visibleBuiltInModes(in: group)
                guard !modes.isEmpty else { return nil }
                let actions: [UIAction] = modes.map { mode in
                    let handler: UIActionHandler = { [weak self] _ in
                        guard let self else { return }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        self.store.selectMode(mode)
                        self.selectTab(.discover, triggerReselectAction: false)
                    }
                    let subtitle = mode.label == mode.brandName ? nil : mode.label
                    if #available(iOS 16.0, *) {
                        return UIAction(
                            title: mode.brandName,
                            subtitle: subtitle,
                            state: self.store.activeMode == mode ? .on : .off,
                            handler: handler
                        )
                    } else {
                        return UIAction(
                            title: mode.brandName,
                            discoverabilityTitle: subtitle,
                            state: self.store.activeMode == mode ? .on : .off,
                            handler: handler
                        )
                    }
                }
                var menuChildren: [UIMenuElement] = actions
                if let firstMode = modes.first {
                    let openNewWindow = UIAction(
                        title: "在新窗口打开",
                        image: UIImage(systemName: "plus.rectangle.on.rectangle")
                    ) { [weak self] _ in
                        self?.router.openNewWindow(mode: firstMode)
                    }
                    menuChildren.append(UIMenu(title: "", options: .displayInline, children: [openNewWindow]))
                }
                return UIMenu(title: group.title, children: menuChildren)
            }
            sidebarGroupButtons[group] = row
            sidebarGroupsStack.addArrangedSubview(row)
        }

        sidebarPluginsRowsStack.arrangedSubviews.forEach {
            sidebarPluginsRowsStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        sidebarPluginButtons.removeAll()

        let plugins = store.visiblePluginModes
        sidebarPluginsSection.isHidden = plugins.isEmpty
        let columns = 3
        var index = 0
        while index < plugins.count {
            let rowStack = UIStackView()
            rowStack.axis = .horizontal
            rowStack.distribution = .fillEqually
            rowStack.spacing = 4
            let end = min(index + columns, plugins.count)
            for pluginMode in plugins[index..<end] {
                let tile = SidebarPluginTileButton()
                tile.accessibilityIdentifier = "sidebar.plugin.\(pluginMode.rawValue)"
                tile.onTap = { [weak self] in
                    guard let self else { return }
                    self.selectModeWithPrivacyGuard(pluginMode)
                }
                tile.menuProvider = { [weak self] in
                    guard let self else { return nil }
                    let isLocked = PrivacySecurityManager.shared.lockedModeIDs.contains(pluginMode.rawValue)
                    let openWindow = UIAction(title: "在新窗口打开", image: UIImage(systemName: "plus.rectangle.on.rectangle")) { [weak self] _ in
                        self?.router.openNewWindow(mode: pluginMode)
                    }
                    let toggleLock = UIAction(
                        title: isLocked ? "取消隐私锁" : "加隐私锁（\(PrivacySecurityManager.shared.biometricDisplayName)）",
                        image: UIImage(systemName: isLocked ? "lock.open" : "lock.fill")
                    ) { [weak self] _ in
                        PrivacySecurityManager.shared.toggleLock(for: pluginMode)
                        ToastPresenter.show(isLocked ? "已取消「\(pluginMode.label)」隐私锁" : "已为「\(pluginMode.label)」启用隐私锁", in: self)
                    }
                    return UIMenu(title: pluginMode.label, children: [openWindow, toggleLock])
                }
                sidebarPluginButtons[pluginMode] = tile
                rowStack.addArrangedSubview(tile)
            }
            for _ in 0..<(columns - (end - index)) {
                let spacer = UIView()
                spacer.isUserInteractionEnabled = false
                rowStack.addArrangedSubview(spacer)
            }
            sidebarPluginsRowsStack.addArrangedSubview(rowStack)
            index = end
        }

        refreshSidebarSelections()
    }

    private func refreshSidebarSelections() {
        let activeAccent = Theme.accent(for: store.activeMode)
        sidebarBrandSubtitle.text = store.activeMode.brandName

        for (tab, button) in sidebarTabButtons {
            button.configure(selected: tab == selectedTab, accent: activeAccent)
        }

        for (group, button) in sidebarGroupButtons {
            let isGroupActive = store.isBuiltInGroupActive(group)
            let displayMode = isGroupActive ? store.activeMode : store.primaryBuiltInMode(for: group)
            let visible = store.visibleBuiltInModes(in: group)
            let subtitle: String
            if visible.count > 1 {
                subtitle = visible.map(\.shortLabel).joined(separator: " / ")
            } else {
                subtitle = store.modeStatuses[displayMode]?.statusLabel ?? displayMode.label
            }
            button.configure(
                mode: displayMode,
                title: group.title,
                subtitle: subtitle,
                shortcut: "⌘\(group.shortcutNumber)",
                selected: isGroupActive,
                accent: Theme.accent(for: displayMode)
            )
        }

        let scale = max(traitCollection.displayScale, 2.0)
        sidebarPluginsCard.layer.borderWidth = 1.0 / scale
        sidebarPluginsCard.layer.borderColor = Theme.hairline.resolvedColor(with: traitCollection).cgColor

        for (pluginMode, tile) in sidebarPluginButtons {
            tile.configure(
                mode: pluginMode,
                selected: store.activeMode == pluginMode,
                accent: Theme.accent(for: pluginMode)
            )
        }
    }

    // MARK: - Mini Audio Bar Setup & Docking

    private func setupMiniAudioBar() {
        miniAudioBar.isHidden = true
        miniAudioBar.alpha = 0
        miniAudioBar.translatesAutoresizingMaskIntoConstraints = false
        miniAudioBar.onTap = { [weak self] in
            guard let self else { return }
            self.router.openAudioPlayer(from: self)
        }
        miniAudioBar.onTogglePlayPause = { [weak self] in
            self?.store.toggleAudioPlayPause()
        }
        miniAudioBar.onDismiss = { [weak self] in
            self?.store.dismissAudio()
        }
        view.addSubview(miniAudioBar)
    }

    private func setupUnifiedBottomDock() {
        unifiedBottomDock.isHidden = true
        unifiedBottomDock.alpha = 0
        unifiedBottomDock.translatesAutoresizingMaskIntoConstraints = false
        unifiedBottomDock.onSelectTab = { [weak self] tab in
            self?.selectTab(tab)
        }
        unifiedBottomDock.onHoldDiscover = { [weak self] in
            self?.presentModeDeckFromHold()
        }
        unifiedBottomDock.onTapAudio = { [weak self] in
            guard let self else { return }
            self.router.openAudioPlayer(from: self)
        }
        unifiedBottomDock.onTogglePlayPause = { [weak self] in
            self?.store.toggleAudioPlayPause()
        }
        unifiedBottomDock.onDismissAudio = { [weak self] in
            self?.store.dismissAudio()
        }
        view.addSubview(unifiedBottomDock)

        NSLayoutConstraint.activate([
            unifiedBottomDock.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 14),
            unifiedBottomDock.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),
            unifiedBottomDock.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -4),
        ])
    }

    private func updateMiniBarConstraints(regular: Bool) {
        NSLayoutConstraint.deactivate(regularMiniBarConstraints)
        regularMiniBarConstraints.removeAll()

        if regular {
            let preferredWidth = miniAudioBar.widthAnchor.constraint(equalToConstant: 368)
            preferredWidth.priority = .defaultHigh
            regularMiniBarConstraints = [
                preferredWidth,
                miniAudioBar.leadingAnchor.constraint(greaterThanOrEqualTo: regularContentHost.leadingAnchor, constant: Theme.Space.lg),
                miniAudioBar.trailingAnchor.constraint(equalTo: regularContentHost.trailingAnchor, constant: -Theme.Space.lg),
                miniAudioBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -Theme.Space.lg),
            ]
            NSLayoutConstraint.activate(regularMiniBarConstraints)
            view.bringSubviewToFront(miniAudioBar)
        } else {
            miniAudioBar.isHidden = true
            miniAudioBar.alpha = 0
            view.bringSubviewToFront(unifiedBottomDock)
        }
    }

    private func syncAudioBar(animated: Bool) {
        let isRegular = isRegularLayout == true

        if let track = store.activeAudio {
            miniAudioBar.configure(with: track)
            unifiedBottomDock.configureAudio(with: track)
            unifiedBottomDock.updateSelection(tab: selectedTab, accent: Theme.accent(for: store.activeMode))

            if isRegular {
                if !miniBarVisible {
                    miniBarVisible = true
                    updateChildBottomInsets(visible: true)
                    miniAudioBar.isHidden = false
                    if animated {
                        miniAudioBar.alpha = 0
                        miniAudioBar.transform = CGAffineTransform(translationX: 0, y: 18)
                        UIView.animate(
                            withDuration: 0.32,
                            delay: 0,
                            usingSpringWithDamping: 0.86,
                            initialSpringVelocity: 0.4,
                            options: [.curveEaseOut]
                        ) {
                            self.miniAudioBar.alpha = 1
                            self.miniAudioBar.transform = .identity
                        }
                    } else {
                        miniAudioBar.alpha = 1
                        miniAudioBar.transform = .identity
                    }
                }
            } else {
                miniBarVisible = false
                miniAudioBar.isHidden = true
                miniAudioBar.alpha = 0
                updateChildBottomInsets(visible: false)
                applyImmersiveChromeStyle(force: true)
            }
        } else {
            if miniBarVisible || !miniAudioBar.isHidden {
                miniBarVisible = false
                updateChildBottomInsets(visible: false)
                if animated && isRegular {
                    UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseIn]) {
                        self.miniAudioBar.alpha = 0
                        self.miniAudioBar.transform = CGAffineTransform(translationX: 0, y: 16)
                    } completion: { [weak self] _ in
                        guard let self, self.store.activeAudio == nil else { return }
                        self.miniAudioBar.isHidden = true
                        self.miniAudioBar.transform = .identity
                    }
                } else {
                    miniAudioBar.alpha = 0
                    miniAudioBar.isHidden = true
                    miniAudioBar.transform = .identity
                }
            }
            applyImmersiveChromeStyle(force: true)
        }
    }

    private func updateChildBottomInsets(visible: Bool) {
        let inset: CGFloat = (isRegularLayout == true && visible) ? 72 : 0
        for nav in navControllers {
            nav.additionalSafeAreaInsets.bottom = inset
        }
        discoverBrowseController?.refreshBottomOverlayInset()
    }

    // MARK: - Adaptive Compact / Regular Switching

    private func updateAdaptiveLayout(force: Bool) {
        let width = view.bounds.width
        let supportsWideSplit = width <= 0 || width >= 680
        let shouldBeRegular = traitCollection.horizontalSizeClass == .regular && supportsWideSplit
        if !force, isRegularLayout == shouldBeRegular {
            return
        }
        isRegularLayout = shouldBeRegular

        if shouldBeRegular {
            detachCompactTabBar()
            regularContainerView.isHidden = false
            mountRegularNav(navControllers[selectedTab.rawValue])
            refreshSidebarSelections()
            updateMiniBarConstraints(regular: true)
        } else {
            detachRegularNav()
            regularContainerView.isHidden = true
            mountCompactTabBar()
            updateMiniBarConstraints(regular: false)
        }
        applySidebarState(animated: false)
        applyImmersiveChromeStyle(force: true)
        syncAudioBar(animated: false)
        discoverBrowseController?.refreshBottomOverlayInset()
    }

    private func mountCompactTabBar() {
        compactTabBarController.viewControllers = navControllers
        compactTabBarController.selectedIndex = selectedTab.rawValue

        if compactTabBarController.parent !== self {
            addChild(compactTabBarController)
            compactTabBarController.view.translatesAutoresizingMaskIntoConstraints = false
            view.insertSubview(compactTabBarController.view, belowSubview: miniAudioBar)
            NSLayoutConstraint.activate([
                compactTabBarController.view.topAnchor.constraint(equalTo: view.topAnchor),
                compactTabBarController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                compactTabBarController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                compactTabBarController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
            compactTabBarController.didMove(toParent: self)
        }
    }

    private func detachCompactTabBar() {
        compactTabBarController.viewControllers = []
        if compactTabBarController.parent === self {
            compactTabBarController.willMove(toParent: nil)
            compactTabBarController.view.removeFromSuperview()
            compactTabBarController.removeFromParent()
        }
    }

    private func mountRegularNav(_ nav: UINavigationController) {
        if embeddedRegularNav === nav, nav.parent === self {
            return
        }
        detachRegularNav()
        addChild(nav)
        nav.view.translatesAutoresizingMaskIntoConstraints = false
        regularContentHost.addSubview(nav.view)
        NSLayoutConstraint.activate([
            nav.view.topAnchor.constraint(equalTo: regularContentHost.topAnchor),
            nav.view.leadingAnchor.constraint(equalTo: regularContentHost.leadingAnchor),
            nav.view.trailingAnchor.constraint(equalTo: regularContentHost.trailingAnchor),
            nav.view.bottomAnchor.constraint(equalTo: regularContentHost.bottomAnchor),
        ])
        nav.didMove(toParent: self)
        embeddedRegularNav = nav
    }

    private func detachRegularNav() {
        guard let current = embeddedRegularNav else { return }
        current.willMove(toParent: nil)
        current.view.removeFromSuperview()
        current.removeFromParent()
        embeddedRegularNav = nil
    }

    // MARK: - Observers & Shortcuts

    private func syncAccentColors() {
        let accent = Theme.accent(for: store.activeMode)
        compactTabBarController.tabBar.tintColor = isImmersiveDarkChromeActive ? .white : accent
        unifiedBottomDock.updateSelection(tab: selectedTab, accent: accent)
        for nav in navControllers {
            nav.navigationBar.tintColor = accent
        }
        refreshSidebarSelections()
    }

    private func updateTraitDependentAppearance() {
        configureTabBarAppearance()
        for nav in navControllers {
            applyNavigationBarAppearance(to: nav)
        }
        syncAccentColors()
    }

    private func selectModeWithPrivacyGuard(_ mode: ModeID) {
        if PrivacySecurityManager.shared.isModeLocked(mode) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let ok = await PrivacySecurityManager.shared.authenticate(
                    reason: "验证身份以进入「\(mode.label)」",
                    scopeKey: "mode:\(mode.rawValue)"
                )
                guard ok else {
                    ToastPresenter.show("未通过隐私验证", in: self)
                    return
                }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                self.store.selectMode(mode)
                self.selectTab(.discover, triggerReselectAction: false)
            }
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        store.selectMode(mode)
        selectTab(.discover, triggerReselectAction: false)
    }

    @objc private func handleModeDidChange() {
        syncAccentColors()
    }

    @objc private func handleSettingsDidChange() {
        rebuildSidebarModeRows()
        syncAccentColors()
    }

    /// A toggle the core refused (a debounced save) rolled back; say why over whatever is on screen.
    @objc private func handleSettingsSaveFailed(_ note: Notification) {
        let message = note.userInfo?["message"] as? String ?? ""
        var top: UIViewController = self
        while let presented = top.presentedViewController { top = presented }
        ToastPresenter.show("设置未保存：\(message)", in: top)
    }

    @objc private func handleAudioDidChange() {
        syncAudioBar(animated: true)
    }

    private func selectModeGroup(at index: Int) {
        let all = ModeGroup.allCases
        guard index >= 0, index < all.count else { return }
        let group = all[index]
        guard !store.visibleBuiltInModes(in: group).isEmpty else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        store.selectOrCycleBuiltInGroup(group)
        selectTab(.discover, triggerReselectAction: false)
    }

    @objc private func handleModeGroup1() { selectModeGroup(at: 0) }
    @objc private func handleModeGroup2() { selectModeGroup(at: 1) }
    @objc private func handleModeGroup3() { selectModeGroup(at: 2) }
    @objc private func handleModeGroup4() { selectModeGroup(at: 3) }
    @objc private func handleModeGroup5() { selectModeGroup(at: 4) }
    @objc private func handleModeGroup6() { selectModeGroup(at: 5) }

    @objc private func handlePluginModeShortcut() {
        guard !store.visiblePluginModes.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        store.selectOrCyclePlugins()
        selectTab(.discover, triggerReselectAction: false)
    }

    func openQuickSearch() {
        selectTab(.search)
        DispatchQueue.main.async { [weak self] in
            self?.searchController?.focusSearchField()
        }
    }

    @objc private func handleSearchShortcut() {
        openQuickSearch()
    }

    @objc func handleCommandPaletteShortcut() {
        presentQuickCommandPalette()
    }

    func presentQuickCommandPalette() {
        guard presentedViewController == nil else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let palette = QuickCommandPaletteController(store: store, router: router, shell: self)
        present(palette, animated: true)
    }

    @objc private func handleSidebarQuickSearchLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        presentQuickCommandPalette()
    }

    @objc private func handleSidebarDiscoverLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        presentModeDeckFromHold()
    }

    @objc private func handleSettingsShortcut() {
        selectTab(.settings)
    }

    @objc private func handleTabDiscoverShortcut() {
        selectTab(.discover)
    }

    @objc private func handleTabLibraryShortcut() {
        selectTab(.library)
    }

    @objc private func handleRefreshShortcut() {
        refreshActiveFeed()
    }

    @objc private func handleHideSidebar() {
        setSidebarCollapsed(true, animated: true)
    }

    @objc private func handleShowSidebar() {
        setSidebarCollapsed(false, animated: true)
    }

    @objc private func handleToggleSidebar() {
        guard isRegularLayout == true else { return }
        setSidebarCollapsed(!isSidebarCollapsed, animated: true)
    }

    @objc private func handleSidebarEdgePan(_ gesture: UIScreenEdgePanGestureRecognizer) {
        guard gesture.state == .began else { return }
        setSidebarCollapsed(false, animated: true)
    }

    /// One-handed platform switcher: long-press on the leftmost "发现" tab opens the Mode Deck sheet. A tap
    /// there while Discover shows reloads it from the top (#1755).
    @objc private func handleTabBarLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        let tabBar = compactTabBarController.tabBar
        guard !tabBar.isHidden, tabBar.alpha > 0.1 else { return }
        let width = max(tabBar.bounds.width, 1)
        let location = gesture.location(in: tabBar)
        let tabCount = CGFloat(AppTab.allCases.count)
        guard location.x >= 0, location.x <= width / tabCount else { return }
        presentModeDeckFromHold()
    }

    private func presentModeDeckFromHold() {
        guard presentedViewController == nil else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        router.presentModeDeck(from: self)
    }
}

extension MainShellController: UIGestureRecognizerDelegate {
    /// The left-edge swipe brings a folded sidebar back only on a tab root: deeper pages keep it for going back.
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === sidebarEdgePan else { return true }
        return showsSidebarRevealButton
            && presentedViewController == nil
            && activeNavigationController.viewControllers.count <= 1
    }
}

extension MainShellController: UITabBarControllerDelegate, UINavigationControllerDelegate {
    func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
        if let idx = navControllers.firstIndex(where: { $0 === viewController }),
           let tab = AppTab(rawValue: idx),
           tab == .discover,
           selectedTab == .discover,
           let nav = viewController as? UINavigationController {
            pendingSameDiscoverTabAtRoot = nav.viewControllers.count <= 1
        } else {
            pendingSameDiscoverTabAtRoot = false
        }
        return true
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        if let idx = navControllers.firstIndex(where: { $0 === viewController }),
           let tab = AppTab(rawValue: idx) {
            let reselectedDiscoverAtRoot = (tab == .discover && selectedTab == .discover && pendingSameDiscoverTabAtRoot)
            pendingSameDiscoverTabAtRoot = false
            if selectedTab != tab {
                cleanScreenChromeHidden = false
            }
            selectedTab = tab
            unifiedBottomDock.updateSelection(tab: tab, accent: Theme.accent(for: store.activeMode))
            applyImmersiveChromeStyle()
            if reselectedDiscoverAtRoot {
                discoverBrowseController?.refreshActiveFeedAndScrollToTop()
            }
        }
    }

    func navigationController(_ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool) {
        ensureInteractivePopDelegate(for: navigationController)
        applyImmersiveChromeStyle(force: true)
    }

    func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) {
        ensureInteractivePopDelegate(for: navigationController)
        applyImmersiveChromeStyle(force: true)
    }
}

// MARK: - Safe Interactive Pop Delegate

@MainActor
private final class NavInteractivePopDelegate: NSObject, UIGestureRecognizerDelegate {
    private weak var navigationController: UINavigationController?

    init(navigationController: UINavigationController) {
        self.navigationController = navigationController
        super.init()
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let nav = navigationController else { return false }
        return nav.viewControllers.count > 1 && nav.transitionCoordinator == nil
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard let nav = navigationController,
              nav.viewControllers.count > 1,
              let scrollView = otherGestureRecognizer.view as? UIScrollView,
              otherGestureRecognizer === scrollView.panGestureRecognizer else {
            return false
        }
        let isHorizontallyScrollable = scrollView.contentSize.width > scrollView.bounds.width + 1
        return isHorizontallyScrollable && scrollView.contentOffset.x <= -scrollView.adjustedContentInset.left + 1
    }
}

// MARK: - Sidebar Row Controls (Liquid Glass Tactile Rows)

@MainActor
private final class SidebarQuickSearchPill: UIControl {
    var onTap: (() -> Void)?

    private let iconView = UIImageView()
    private let placeholderLabel = UILabel()
    private let keycapLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        applyContinuousCorners(20)
        layer.borderWidth = 1.0 / max(UIScreen.main.scale, 2.0)

        let cfg = UIImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
        iconView.image = UIImage(systemName: "magnifyingglass", withConfiguration: cfg)
        iconView.tintColor = Theme.textSecondary
        iconView.isUserInteractionEnabled = false
        iconView.translatesAutoresizingMaskIntoConstraints = false

        placeholderLabel.text = "快速搜索…"
        placeholderLabel.font = .systemFont(ofSize: 13.5, weight: .medium)
        placeholderLabel.textColor = Theme.textSecondary
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false

        keycapLabel.text = "⌘K · ⌘P"
        keycapLabel.font = Theme.Font.tabularMeta(size: 10.5, weight: .semibold)
        keycapLabel.textColor = Theme.textTertiary
        keycapLabel.textAlignment = .center
        keycapLabel.applyContinuousCorners(6)
        keycapLabel.clipsToBounds = true
        keycapLabel.isUserInteractionEnabled = false
        keycapLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(placeholderLabel)
        addSubview(keycapLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 40),

            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            placeholderLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            placeholderLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: keycapLabel.leadingAnchor, constant: -6),

            keycapLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            keycapLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            keycapLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 28),
            keycapLabel.heightAnchor.constraint(equalToConstant: 22),
        ])

        accessibilityLabel = "快速搜索"
        accessibilityTraits = .button
        addTarget(self, action: #selector(didTap), for: .touchUpInside)
        enablePadPointerInteraction(style: .highlight)
        observeUserInterfaceStyleChange { view in
            view.updateAppearance()
        }
        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isHighlighted: Bool {
        didSet {
            animateLiquidPress(isHighlighted, dimAlpha: 0.86)
        }
    }

    private func updateAppearance() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        backgroundColor = isDark
            ? UIColor(white: 1.0, alpha: 0.08)
            : UIColor(white: 1.0, alpha: 0.62)
        layer.borderColor = Theme.LiquidGlass.edgeStroke.resolvedColor(with: traitCollection).cgColor
        keycapLabel.backgroundColor = isDark
            ? UIColor(white: 1.0, alpha: 0.08)
            : UIColor(red: 32 / 255, green: 41 / 255, blue: 41 / 255, alpha: 0.07)
    }

    @objc private func didTap() {
        onTap?()
    }
}

@MainActor
private final class SidebarRowButton: UIControl {
    var onTap: (() -> Void)?

    private let symbolView = UIImageView()
    private let titleLabel = UILabel()
    private let shortcutLabel = UILabel()
    private var isActiveRow = false
    private var activeAccent: UIColor = Theme.accent(for: .douyin)

    init(title: String, symbolName: String, shortcut: String? = nil) {
        super.init(frame: .zero)
        applyContinuousCorners(14)

        let config = UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        symbolView.image = UIImage(systemName: symbolName, withConfiguration: config)
        symbolView.contentMode = .scaleAspectFit
        symbolView.tintColor = Theme.textSecondary
        symbolView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 15, weight: .medium)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        shortcutLabel.text = shortcut
        shortcutLabel.font = Theme.Font.tabularMeta(size: 10.5, weight: .medium)
        shortcutLabel.textColor = Theme.textTertiary
        shortcutLabel.isHidden = (shortcut ?? "").isEmpty
        shortcutLabel.setContentHuggingPriority(.required, for: .horizontal)
        shortcutLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        shortcutLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(symbolView)
        addSubview(titleLabel)
        addSubview(shortcutLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

            symbolView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            symbolView.centerYAnchor.constraint(equalTo: centerYAnchor),
            symbolView.widthAnchor.constraint(equalToConstant: 20),
            symbolView.heightAnchor.constraint(equalToConstant: 20),

            titleLabel.leadingAnchor.constraint(equalTo: symbolView.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: shortcutLabel.leadingAnchor, constant: -6),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            shortcutLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            shortcutLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        addTarget(self, action: #selector(didTap), for: .touchUpInside)
        enablePadPointerInteraction(style: .highlight)
        observeUserInterfaceStyleChange { view in
            view.updateAppearance()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isHighlighted: Bool {
        didSet {
            animateLiquidPress(isHighlighted, dimAlpha: 0.85)
        }
    }

    func configure(selected: Bool, accent: UIColor) {
        isActiveRow = selected
        activeAccent = accent
        updateAppearance()
    }

    private func updateAppearance() {
        let scale = max(traitCollection.displayScale, 2.0)
        if isActiveRow {
            let resolved = activeAccent.resolvedColor(with: traitCollection)
            backgroundColor = resolved.withAlphaComponent(0.14)
            layer.borderWidth = 1.0 / scale
            layer.borderColor = resolved.withAlphaComponent(0.24).cgColor
            symbolView.tintColor = activeAccent
            titleLabel.textColor = activeAccent
            titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
            shortcutLabel.textColor = activeAccent.withAlphaComponent(0.8)
        } else {
            backgroundColor = .clear
            layer.borderWidth = 0
            layer.borderColor = nil
            symbolView.tintColor = Theme.textSecondary
            titleLabel.textColor = Theme.textPrimary
            titleLabel.font = .systemFont(ofSize: 15, weight: .medium)
            shortcutLabel.textColor = Theme.textTertiary
        }
    }

    @objc private func didTap() {
        onTap?()
    }
}

@MainActor
private final class SidebarModeRowButton: UIControl {
    var onTap: (() -> Void)?
    var menuProvider: (() -> UIMenu?)?

    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let shortcutLabel = UILabel()
    private let activeDot = UIView()
    private var isActiveRow = false
    private var activeAccent: UIColor = Theme.accent(for: .douyin)

    override init(frame: CGRect) {
        super.init(frame: frame)
        applyContinuousCorners(11)

        iconView.contentMode = .scaleAspectFit
        iconView.applyContinuousCorners(6)
        iconView.clipsToBounds = true
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 14, weight: .medium)
        titleLabel.textColor = Theme.textPrimary

        subtitleLabel.font = .systemFont(ofSize: 11, weight: .regular)
        subtitleLabel.textColor = Theme.textSecondary
        subtitleLabel.lineBreakMode = .byTruncatingTail

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 1
        textStack.isUserInteractionEnabled = false
        textStack.translatesAutoresizingMaskIntoConstraints = false

        shortcutLabel.font = Theme.Font.tabularMeta(size: 11, weight: .medium)
        shortcutLabel.textColor = Theme.textTertiary
        shortcutLabel.translatesAutoresizingMaskIntoConstraints = false

        activeDot.layer.cornerRadius = 3
        activeDot.isHidden = true
        activeDot.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(textStack)
        addSubview(shortcutLabel)
        addSubview(activeDot)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 46),

            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),

            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: shortcutLabel.leadingAnchor, constant: -6),

            activeDot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            activeDot.centerYAnchor.constraint(equalTo: centerYAnchor),
            activeDot.widthAnchor.constraint(equalToConstant: 6),
            activeDot.heightAnchor.constraint(equalToConstant: 6),

            shortcutLabel.trailingAnchor.constraint(equalTo: activeDot.leadingAnchor, constant: -6),
            shortcutLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        addTarget(self, action: #selector(didTap), for: .touchUpInside)
        enablePadPointerInteraction(style: .highlight)
        isContextMenuInteractionEnabled = true
        observeUserInterfaceStyleChange { view in
            view.updateAppearance()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isHighlighted: Bool {
        didSet {
            animateLiquidPress(isHighlighted, dimAlpha: 0.86)
        }
    }

    func configure(
        mode: ModeID,
        title: String,
        subtitle: String,
        shortcut: String,
        selected: Bool,
        accent: UIColor
    ) {
        ModeIcon.apply(mode, to: iconView)
        titleLabel.text = title
        subtitleLabel.text = subtitle
        shortcutLabel.text = shortcut
        isActiveRow = selected
        activeAccent = accent
        activeDot.isHidden = !selected
        activeDot.backgroundColor = accent
        accessibilityTraits = selected ? [.button, .selected] : [.button]
        updateAppearance()
    }

    private func updateAppearance() {
        if isActiveRow {
            let resolved = activeAccent.resolvedColor(with: traitCollection)
            backgroundColor = resolved.withAlphaComponent(0.11)
            titleLabel.textColor = activeAccent
            titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
            shortcutLabel.textColor = activeAccent
        } else {
            backgroundColor = .clear
            titleLabel.textColor = Theme.textPrimary
            titleLabel.font = .systemFont(ofSize: 14, weight: .medium)
            shortcutLabel.textColor = Theme.textTertiary
        }
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let menu = menuProvider?() else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }

    @objc private func didTap() {
        onTap?()
    }
}

@MainActor
private final class SidebarPluginTileButton: UIControl {
    var onTap: (() -> Void)?
    var menuProvider: (() -> UIMenu?)?

    private let activeTintView = UIView()
    private let iconContainer = UIView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private var isActiveTile = false
    private var activeAccent: UIColor = Theme.accent(for: .dongpian)

    override init(frame: CGRect) {
        super.init(frame: frame)
        applyContinuousCorners(10)
        clipsToBounds = true
        isContextMenuInteractionEnabled = true
        showsMenuAsPrimaryAction = false

        activeTintView.isUserInteractionEnabled = false
        activeTintView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(activeTintView)

        iconContainer.backgroundColor = Theme.surface
        iconContainer.applyContinuousCorners(8)
        iconContainer.clipsToBounds = true
        iconContainer.isUserInteractionEnabled = false
        iconContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconContainer)

        iconView.contentMode = .scaleAspectFill
        iconView.isUserInteractionEnabled = false
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.addSubview(iconView)

        titleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isUserInteractionEnabled = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 56),

            activeTintView.topAnchor.constraint(equalTo: topAnchor),
            activeTintView.leadingAnchor.constraint(equalTo: leadingAnchor),
            activeTintView.trailingAnchor.constraint(equalTo: trailingAnchor),
            activeTintView.bottomAnchor.constraint(equalTo: bottomAnchor),

            iconContainer.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            iconContainer.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconContainer.widthAnchor.constraint(equalToConstant: 28),
            iconContainer.heightAnchor.constraint(equalToConstant: 28),

            iconView.topAnchor.constraint(equalTo: iconContainer.topAnchor),
            iconView.leadingAnchor.constraint(equalTo: iconContainer.leadingAnchor),
            iconView.trailingAnchor.constraint(equalTo: iconContainer.trailingAnchor),
            iconView.bottomAnchor.constraint(equalTo: iconContainer.bottomAnchor),

            titleLabel.topAnchor.constraint(equalTo: iconContainer.bottomAnchor, constant: 4),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -4),
        ])

        addTarget(self, action: #selector(didTap), for: .touchUpInside)
        enablePadPointerInteraction(style: .lift)
        observeUserInterfaceStyleChange { view in
            view.updateAppearance()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isHighlighted: Bool {
        didSet {
            animateLiquidPress(isHighlighted, dimAlpha: 0.86)
        }
    }

    func configure(mode: ModeID, selected: Bool, accent: UIColor) {
        ModeIcon.apply(mode, to: iconView)
        titleLabel.text = mode.shortLabel
        accessibilityLabel = mode.label
        accessibilityTraits = selected ? [.button, .selected] : [.button]
        isActiveTile = selected
        activeAccent = accent
        updateAppearance()
    }

    private func updateAppearance() {
        let scale = max(traitCollection.displayScale, 2.0)
        iconContainer.layer.borderWidth = 1.0 / scale
        iconContainer.layer.borderColor = Theme.hairline.resolvedColor(with: traitCollection).cgColor

        if isActiveTile {
            let resolved = activeAccent.resolvedColor(with: traitCollection)
            let isDark = traitCollection.userInterfaceStyle == .dark
            backgroundColor = isDark ? Theme.surface : .white
            activeTintView.backgroundColor = resolved.withAlphaComponent(isDark ? 0.14 : 0.08)
            layer.borderWidth = 1.5
            layer.borderColor = resolved.cgColor
            titleLabel.font = .systemFont(ofSize: 11, weight: .bold)
        } else {
            backgroundColor = .clear
            activeTintView.backgroundColor = .clear
            layer.borderWidth = 0
            layer.borderColor = nil
            titleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        }
    }

    @objc private func didTap() {
        onTap?()
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let provider = menuProvider else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            provider()
        }
    }
}

// MARK: - In-App Floating Mini Video Player (Liquid Glass Picture-in-App)

@MainActor
final class FloatingMiniVideoView: UIView {
    private let glassFrame = LiquidGlassSurfaceView(variant: .clearOnMedia, cornerRadius: 18, isCapsule: false, interactive: true)
    private let playerHost = PlayerLayerHostView()
    private let controlsOverlay = UIView()
    private let titleLabel = UILabel()
    private let playPauseButton = UIButton(type: .system)
    private let forwardButton = UIButton(type: .system)
    private let expandButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)

    private weak var boundPlayer: AVPlayer?
    private var onExpand: (() -> Void)?
    private var onClose: (() -> Void)?
    private var currentWidth: CGFloat = 300
    private var dragStartCenter: CGPoint = .zero
    private var pinchStartWidth: CGFloat = 300
    private var controlsVisible = true
    private var hideWorkItem: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        backgroundColor = .clear
        glassFrame.isImmersiveDark = true
        glassFrame.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassFrame)

        playerHost.backgroundColor = .black
        playerHost.translatesAutoresizingMaskIntoConstraints = false
        glassFrame.contentView.addSubview(playerHost)

        controlsOverlay.backgroundColor = UIColor.black.withAlphaComponent(0.38)
        controlsOverlay.translatesAutoresizingMaskIntoConstraints = false
        glassFrame.contentView.addSubview(controlsOverlay)

        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        configureButton(closeButton, symbol: "xmark", size: 13, action: #selector(didTapClose))
        configureButton(expandButton, symbol: "arrow.up.left.and.arrow.down.right", size: 13, action: #selector(didTapExpand))
        configureButton(playPauseButton, symbol: "pause.fill", size: 20, action: #selector(didTapPlayPause))
        configureButton(forwardButton, symbol: "goforward.15", size: 16, action: #selector(didTapForward))

        controlsOverlay.addSubview(titleLabel)
        controlsOverlay.addSubview(closeButton)
        controlsOverlay.addSubview(expandButton)
        controlsOverlay.addSubview(playPauseButton)
        controlsOverlay.addSubview(forwardButton)

        NSLayoutConstraint.activate([
            glassFrame.topAnchor.constraint(equalTo: topAnchor),
            glassFrame.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassFrame.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassFrame.bottomAnchor.constraint(equalTo: bottomAnchor),

            playerHost.topAnchor.constraint(equalTo: glassFrame.contentView.topAnchor),
            playerHost.leadingAnchor.constraint(equalTo: glassFrame.contentView.leadingAnchor),
            playerHost.trailingAnchor.constraint(equalTo: glassFrame.contentView.trailingAnchor),
            playerHost.bottomAnchor.constraint(equalTo: glassFrame.contentView.bottomAnchor),

            controlsOverlay.topAnchor.constraint(equalTo: glassFrame.contentView.topAnchor),
            controlsOverlay.leadingAnchor.constraint(equalTo: glassFrame.contentView.leadingAnchor),
            controlsOverlay.trailingAnchor.constraint(equalTo: glassFrame.contentView.trailingAnchor),
            controlsOverlay.bottomAnchor.constraint(equalTo: glassFrame.contentView.bottomAnchor),

            closeButton.topAnchor.constraint(equalTo: controlsOverlay.topAnchor, constant: 6),
            closeButton.leadingAnchor.constraint(equalTo: controlsOverlay.leadingAnchor, constant: 6),
            closeButton.widthAnchor.constraint(equalToConstant: 32),
            closeButton.heightAnchor.constraint(equalToConstant: 32),

            expandButton.topAnchor.constraint(equalTo: controlsOverlay.topAnchor, constant: 6),
            expandButton.trailingAnchor.constraint(equalTo: controlsOverlay.trailingAnchor, constant: -6),
            expandButton.widthAnchor.constraint(equalToConstant: 32),
            expandButton.heightAnchor.constraint(equalToConstant: 32),

            playPauseButton.centerXAnchor.constraint(equalTo: controlsOverlay.centerXAnchor, constant: -22),
            playPauseButton.centerYAnchor.constraint(equalTo: controlsOverlay.centerYAnchor),
            playPauseButton.widthAnchor.constraint(equalToConstant: 44),
            playPauseButton.heightAnchor.constraint(equalToConstant: 44),

            forwardButton.leadingAnchor.constraint(equalTo: playPauseButton.trailingAnchor, constant: 8),
            forwardButton.centerYAnchor.constraint(equalTo: controlsOverlay.centerYAnchor),
            forwardButton.widthAnchor.constraint(equalToConstant: 40),
            forwardButton.heightAnchor.constraint(equalToConstant: 40),

            titleLabel.leadingAnchor.constraint(equalTo: controlsOverlay.leadingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(equalTo: controlsOverlay.trailingAnchor, constant: -10),
            titleLabel.bottomAnchor.constraint(equalTo: controlsOverlay.bottomAnchor, constant: -8),
        ])

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(didTapExpand))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        tap.require(toFail: doubleTap)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(pan)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        addGestureRecognizer(pinch)

        enablePadPointerInteraction(style: .lift)
        accessibilityIdentifier = "shell.floatingMiniVideo"
    }

    private func configureButton(_ button: UIButton, symbol: String, size: CGFloat, action: Selector) {
        let cfg = UIImage.SymbolConfiguration(pointSize: size, weight: .semibold)
        button.setImage(UIImage(systemName: symbol, withConfiguration: cfg), for: .normal)
        button.tintColor = .white
        button.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        button.applyContinuousCorners(16)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.addTarget(self, action: action, for: .touchUpInside)
        button.enablePadPointerInteraction(style: .highlight)
    }

    func attach(player: AVPlayer, card: MediaCard, onExpand: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.boundPlayer = player
        self.onExpand = onExpand
        self.onClose = onClose
        playerHost.playerLayer.player = player
        playerHost.playerLayer.videoGravity = .resizeAspect
        titleLabel.text = card.title
        syncPlayPauseIcon()
        showControlsTemporarily()
    }

    func detach() {
        hideWorkItem?.cancel()
        playerHost.playerLayer.player = nil
        boundPlayer = nil
        onExpand = nil
        onClose = nil
    }

    func positionInDefaultCorner(in container: UIView, sidebarInset: CGFloat) {
        let isPad = container.traitCollection.userInterfaceIdiom == .pad
        currentWidth = isPad ? 320 : min(container.bounds.width * 0.56, 236)
        let height = round(currentWidth * 9.0 / 16.0)
        let safe = container.safeAreaInsets
        let x = max(sidebarInset + 16, container.bounds.width - currentWidth - 18)
        let y = max(safe.top + 16, container.bounds.height - safe.bottom - height - 92)
        frame = CGRect(x: x, y: y, width: currentWidth, height: height)
    }

    private func syncPlayPauseIcon() {
        let isPlaying = (boundPlayer?.rate ?? 0) > 0.05
        let cfg = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
        playPauseButton.setImage(UIImage(systemName: isPlaying ? "pause.fill" : "play.fill", withConfiguration: cfg), for: .normal)
    }

    private func showControlsTemporarily() {
        hideWorkItem?.cancel()
        controlsVisible = true
        UIView.animate(withDuration: 0.18) { self.controlsOverlay.alpha = 1 }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.controlsVisible = false
            UIView.animate(withDuration: 0.24) { self.controlsOverlay.alpha = 0 }
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: work)
    }

    @objc private func handleTap() {
        if controlsVisible {
            hideWorkItem?.cancel()
            controlsVisible = false
            UIView.animate(withDuration: 0.2) { self.controlsOverlay.alpha = 0 }
        } else {
            syncPlayPauseIcon()
            showControlsTemporarily()
        }
    }

    @objc private func didTapPlayPause() {
        guard let player = boundPlayer else { return }
        if player.rate > 0.05 {
            player.pause()
        } else {
            player.play()
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        syncPlayPauseIcon()
        showControlsTemporarily()
    }

    @objc private func didTapForward() {
        guard let player = boundPlayer else { return }
        let target = CMTimeAdd(player.currentTime(), CMTime(seconds: 15, preferredTimescale: 600))
        player.seek(to: target)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showControlsTemporarily()
    }

    @objc private func didTapExpand() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onExpand?()
    }

    @objc private func didTapClose() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onClose?()
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let parent = superview else { return }
        switch gesture.state {
        case .began:
            dragStartCenter = center
            animateLiquidDragStretch(active: true)
        case .changed:
            let t = gesture.translation(in: parent)
            center = CGPoint(x: dragStartCenter.x + t.x, y: dragStartCenter.y + t.y)
        case .ended, .cancelled:
            animateLiquidDragStretch(active: false)
            snapToNearestCorner(in: parent, velocity: gesture.velocity(in: parent))
        default:
            break
        }
    }

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        guard let parent = superview else { return }
        switch gesture.state {
        case .began:
            pinchStartWidth = bounds.width
        case .changed:
            let minW: CGFloat = parent.traitCollection.userInterfaceIdiom == .pad ? 240 : 180
            let maxW: CGFloat = parent.traitCollection.userInterfaceIdiom == .pad ? 440 : min(parent.bounds.width - 32, 320)
            let targetW = min(max(pinchStartWidth * gesture.scale, minW), maxW)
            let targetH = round(targetW * 9.0 / 16.0)
            let oldCenter = center
            bounds = CGRect(x: 0, y: 0, width: targetW, height: targetH)
            center = oldCenter
            currentWidth = targetW
        case .ended, .cancelled:
            snapToNearestCorner(in: parent, velocity: .zero)
        default:
            break
        }
    }

    private func snapToNearestCorner(in parent: UIView, velocity: CGPoint) {
        let safe = parent.safeAreaInsets
        let margin: CGFloat = 16
        let halfW = bounds.width / 2
        let halfH = bounds.height / 2
        let projectedX = center.x + velocity.x * 0.08
        let projectedY = center.y + velocity.y * 0.08

        let leftX = safe.left + margin + halfW
        let rightX = parent.bounds.width - safe.right - margin - halfW
        let topY = safe.top + margin + halfH
        let bottomY = parent.bounds.height - safe.bottom - 86 - halfH

        let targetX = abs(projectedX - leftX) < abs(projectedX - rightX) ? leftX : rightX
        let targetY = min(max(projectedY, topY), max(topY, bottomY))

        UIView.animate(
            withDuration: Theme.LiquidGlass.Motion.releaseDuration,
            delay: 0,
            usingSpringWithDamping: 0.80,
            initialSpringVelocity: 0.3,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.center = CGPoint(x: targetX, y: targetY)
        }
    }
}

@MainActor
private final class PlayerLayerHostView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

// MARK: - Top Clipboard Smart Link Liquid Glass Banner

@MainActor
private final class ClipboardLinkBannerView: UIView {
    private let glass = LiquidGlassSurfaceView(variant: .transientSheet, isCapsule: true, interactive: true)
    private let onOpen: () -> Void
    private let onDismiss: () -> Void
    private var autoHideTask: DispatchWorkItem?

    init(link: ClipboardDetectedLink, onOpen: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.onOpen = onOpen
        self.onDismiss = onDismiss
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)

        let badge = UILabel()
        badge.text = link.badgeLabel
        badge.font = .systemFont(ofSize: 11, weight: .bold)
        badge.textColor = .white
        badge.backgroundColor = Theme.LiquidGlass.focus
        badge.textAlignment = .center
        badge.applyContinuousCorners(9)
        badge.clipsToBounds = true
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.translatesAutoresizingMaskIntoConstraints = false

        let textLabel = UILabel()
        textLabel.text = "剪贴板链接：\(link.displayTitle)"
        textLabel.font = .systemFont(ofSize: 13, weight: .medium)
        textLabel.textColor = Theme.textPrimary
        textLabel.lineBreakMode = .byTruncatingTail
        textLabel.translatesAutoresizingMaskIntoConstraints = false

        let openBtn = UIButton(type: .system)
        openBtn.setTitle("打开", for: .normal)
        openBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .bold)
        openBtn.tintColor = Theme.LiquidGlass.focus
        openBtn.setContentHuggingPriority(.required, for: .horizontal)
        openBtn.addTarget(self, action: #selector(didTapOpen), for: .touchUpInside)
        openBtn.translatesAutoresizingMaskIntoConstraints = false

        let closeBtn = UIButton(type: .system)
        closeBtn.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)), for: .normal)
        closeBtn.tintColor = Theme.textTertiary
        closeBtn.addTarget(self, action: #selector(didTapDismiss), for: .touchUpInside)
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        glass.contentView.addSubview(badge)
        glass.contentView.addSubview(textLabel)
        glass.contentView.addSubview(openBtn)
        glass.contentView.addSubview(closeBtn)

        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 46),

            badge.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor, constant: 12),
            badge.centerYAnchor.constraint(equalTo: glass.contentView.centerYAnchor),
            badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 40),
            badge.heightAnchor.constraint(equalToConstant: 20),

            textLabel.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 8),
            textLabel.centerYAnchor.constraint(equalTo: glass.contentView.centerYAnchor),
            textLabel.trailingAnchor.constraint(lessThanOrEqualTo: openBtn.leadingAnchor, constant: -8),

            openBtn.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -6),
            openBtn.centerYAnchor.constraint(equalTo: glass.contentView.centerYAnchor),

            closeBtn.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor, constant: -10),
            closeBtn.centerYAnchor.constraint(equalTo: glass.contentView.centerYAnchor),
            closeBtn.widthAnchor.constraint(equalToConstant: 28),
            closeBtn.heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present(in container: UIView, hostFrame: CGRect) {
        alpha = 0
        transform = CGAffineTransform(translationX: 0, y: -18).scaledBy(x: 0.96, y: 0.96)
        container.addSubview(self)
        let centerOffsetX = hostFrame.midX - container.bounds.midX
        let maxW = min(max(hostFrame.width - 32, 260), 480)
        NSLayoutConstraint.activate([
            centerXAnchor.constraint(equalTo: container.centerXAnchor, constant: centerOffsetX),
            topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor, constant: 10),
            widthAnchor.constraint(lessThanOrEqualToConstant: maxW),
        ])
        UIView.animate(
            withDuration: Theme.LiquidGlass.Motion.releaseDuration,
            delay: 0,
            usingSpringWithDamping: 0.82,
            initialSpringVelocity: 0.3,
            options: [.allowUserInteraction]
        ) {
            self.alpha = 1
            self.transform = .identity
        }
        let work = DispatchWorkItem { [weak self] in self?.dismiss(animated: true) }
        autoHideTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6.0, execute: work)
    }

    func dismiss(animated: Bool) {
        autoHideTask?.cancel()
        let finish = {
            self.removeFromSuperview()
            self.onDismiss()
        }
        if animated {
            UIView.animate(withDuration: 0.2, animations: {
                self.alpha = 0
                self.transform = CGAffineTransform(translationX: 0, y: -14)
            }) { _ in finish() }
        } else {
            finish()
        }
    }

    @objc private func didTapOpen() {
        autoHideTask?.cancel()
        removeFromSuperview()
        onOpen()
    }

    @objc private func didTapDismiss() {
        dismiss(animated: true)
    }
}
