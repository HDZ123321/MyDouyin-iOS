import CoreSpotlight
import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {

    var window: UIWindow?
    private var router: AppRouter?
    private var settingsObserver: NSObjectProtocol?
    private var modeObserver: NSObjectProtocol?
    private var privacyBlurOverlay: UIVisualEffectView?
    private var appLockOverlay: PrivacyLockOverlayView?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }

        AppPlatformChrome.configureWindowScene(windowScene)

        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            let window = UIWindow(windowScene: windowScene)
            window.rootViewController = UIViewController()
            window.makeKeyAndVisible()
            self.window = window
            return
        }

        let store = AppStore.shared
        CrashDiagnosticsManager.shared.install()
        CustomFontLibrary.shared.registerAllInstalledFonts()
        ICloudKVSyncManager.shared.installIfEnabled()
        DownloadPolicyAndNotifyManager.shared.startMonitoringIfNeeded()
        AudioPlaybackManager.shared.install()
        store.bootstrapCore()
        let router = AppRouter(store: store)
        self.router = router

        let shell = MainShellController(store: store, router: router)
        router.shell = shell

        let window = UIWindow(windowScene: windowScene)
        window.backgroundColor = store.opensImmersive(for: store.activeMode) ? .black : Theme.canvas
        window.rootViewController = shell
        window.tintColor = Theme.accent(for: store.activeMode)
        window.overrideUserInterfaceStyle = store.settings.appearance.interfaceStyle
        window.makeKeyAndVisible()
        self.window = window

        settingsObserver = NotificationCenter.default.addObserver(
            forName: .myDouyinSettingsDidChange,
            object: store,
            queue: .main
        ) { [weak window] _ in
            Task { @MainActor in
                window?.overrideUserInterfaceStyle = store.settings.appearance.interfaceStyle
            }
        }

        modeObserver = NotificationCenter.default.addObserver(
            forName: .myDouyinModeDidChange,
            object: store,
            queue: .main
        ) { [weak window] _ in
            Task { @MainActor in
                window?.tintColor = Theme.accent(for: store.activeMode)
                window?.backgroundColor = store.opensImmersive(for: store.activeMode) ? .black : Theme.canvas
            }
        }

        applyLaunchArgumentsIfPresent(store: store, router: router, shell: shell, window: window)
        for activity in connectionOptions.userActivities {
            if handleUserActivity(activity, store: store, router: router, shell: shell) {
                break
            }
        }
        if let incomingURL = connectionOptions.urlContexts.first?.url {
            _ = router.handleIncomingURL(incomingURL)
        }
        presentAppLockIfNeeded()
        if CrashDiagnosticsManager.shared.unreadCrashCount > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak shell] in
                guard let shell else { return }
                ToastPresenter.show("检测到上次异常闪退，可在「设置 → 崩溃日志与运行诊断」查看堆栈", in: shell)
            }
        }
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        guard let router, let shell = window?.rootViewController as? MainShellController else { return }
        _ = handleUserActivity(userActivity, store: AppStore.shared, router: router, shell: shell)
    }

    @discardableResult
    private func handleUserActivity(
        _ activity: NSUserActivity,
        store: AppStore,
        router: AppRouter,
        shell: MainShellController
    ) -> Bool {
        if activity.activityType == CSSearchableItemActionType,
           let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
           let card = SpotlightIndexManager.shared.card(forSpotlightIdentifier: identifier) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                router.openCard(card, from: shell)
            }
            return true
        }
        if activity.activityType == SpotlightIndexManager.openMediaActivityType,
           let identifier = activity.userInfo?["spotlightId"] as? String,
           let card = SpotlightIndexManager.shared.card(forSpotlightIdentifier: identifier) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                router.openCard(card, from: shell)
            }
            return true
        }
        if let requestedModeRaw = activity.userInfo?["mode"] as? String {
            let requestedMode = ModeID(rawValue: requestedModeRaw)
            if store.isInstalled(requestedMode) {
                store.selectMode(requestedMode)
                shell.selectTab(.discover, triggerReselectAction: false)
                return true
            }
        }
        return false
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        for context in URLContexts {
            if router?.handleIncomingURL(context.url) == true {
                break
            }
        }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
            self.settingsObserver = nil
        }
        if let modeObserver {
            NotificationCenter.default.removeObserver(modeObserver)
            self.modeObserver = nil
        }
        privacyBlurOverlay?.removeFromSuperview()
        privacyBlurOverlay = nil
        appLockOverlay?.removeFromSuperview()
        appLockOverlay = nil
    }

    func sceneWillResignActive(_ scene: UIScene) {
        installBackgroundPrivacyShieldIfNeeded()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        removeBackgroundPrivacyShield()
        presentAppLockIfNeeded()
        if !PrivacySecurityManager.shared.needsAppUnlock {
            checkClipboardAndSync()
        }
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        PrivacySecurityManager.shared.lockOnBackground()
        installBackgroundPrivacyShieldIfNeeded()
        AppStore.shared.handleDidEnterBackground()
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        AppStore.shared.handleWillEnterForeground()
    }

    private func installBackgroundPrivacyShieldIfNeeded() {
        guard PrivacySecurityManager.shared.isBackgroundBlurEnabled || PrivacySecurityManager.shared.isAppLockEnabled,
              let window,
              privacyBlurOverlay == nil else { return }
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        blur.frame = window.bounds
        blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.addSubview(blur)
        privacyBlurOverlay = blur
    }

    private func removeBackgroundPrivacyShield() {
        privacyBlurOverlay?.removeFromSuperview()
        privacyBlurOverlay = nil
    }

    private func presentAppLockIfNeeded() {
        guard PrivacySecurityManager.shared.needsAppUnlock, let window else {
            appLockOverlay?.removeFromSuperview()
            appLockOverlay = nil
            return
        }
        guard appLockOverlay == nil else { return }
        let overlay = PrivacyLockOverlayView { [weak self] in
            Task { @MainActor in
                await self?.performAppUnlock()
            }
        }
        overlay.frame = window.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.addSubview(overlay)
        appLockOverlay = overlay
        Task { @MainActor [weak self] in
            await self?.performAppUnlock()
        }
    }

    private func performAppUnlock() async {
        let ok = await PrivacySecurityManager.shared.authenticate(reason: "验证身份以解锁 MyDouyin")
        guard ok else { return }
        UIView.animate(withDuration: 0.24, animations: {
            self.appLockOverlay?.alpha = 0
        }) { _ in
            self.appLockOverlay?.removeFromSuperview()
            self.appLockOverlay = nil
            self.checkClipboardAndSync()
        }
    }

    private func checkClipboardAndSync() {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        if let link = ClipboardLinkDetector.shared.detectPendingLink(),
           let shell = window?.rootViewController as? MainShellController {
            shell.showClipboardBanner(for: link)
        }
        AutoSyncCoordinator.shared.triggerIfDue(store: AppStore.shared, force: false)
        WebDAVSyncManager.shared.syncIfAutoEnabled(store: AppStore.shared)
    }

    /// Supports deterministic preview / screenshot launches (`-appearance light|dark -screen <name>`).
    private func applyLaunchArgumentsIfPresent(
        store: AppStore,
        router: AppRouter,
        shell: MainShellController,
        window: UIWindow
    ) {
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-appearance"), idx + 1 < args.count {
            switch args[idx + 1].lowercased() {
            case "light":
                store.settings.appearance = .light
                window.overrideUserInterfaceStyle = .light
            case "dark":
                store.settings.appearance = .dark
                window.overrideUserInterfaceStyle = .dark
            default:
                break
            }
        }

        guard let screenIdx = args.firstIndex(of: "-screen"), screenIdx + 1 < args.count else { return }
        let target = args[screenIdx + 1].lowercased()

        Task { @MainActor in
            try? await Task.sleepCompat(milliseconds: 350)
            let activeVC = shell.activeNavigationController.topViewController ?? shell
            switch target {
            case "browse", "douyin":
                store.selectMode(.douyin)
                store.selectChannel("recommend", for: .douyin)
                shell.selectTab(.discover)
            case "douyinpicks":
                store.selectMode(.douyin)
                store.selectChannel("picks", for: .douyin)
                shell.selectTab(.discover)
            case "douyin:comments":
                store.selectMode(.douyin)
                store.selectChannel("recommend", for: .douyin)
                shell.selectTab(.discover)
                if let card = await Self.firstCard(of: .douyin, store: store) {
                    try? await Task.sleepCompat(milliseconds: 250)
                    router.openComments(for: card, from: shell)
                }
            case "douyin:live":
                store.selectMode(.douyin)
                if let media = try? await store.media(),
                   let page = try? await media.feed(mode: .douyin, channelId: "live", cursor: "", filter: [:]),
                   let liveCard = page.snapshot.gridItems.first {
                    router.openShortFeed(items: [liveCard], startIndex: 0, from: shell)
                } else if let liveCard = store.repository.feed(mode: .douyin, channelId: "live", filterChip: nil).gridItems.first {
                    router.openShortFeed(items: [liveCard], startIndex: 0, from: shell)
                }
            case "hongguo":
                store.selectMode(.hongguo)
                store.selectChannel("recommend", for: .hongguo)
                shell.selectTab(.discover)
            case "hongguo:comments":
                store.selectMode(.hongguo)
                store.selectChannel("recommend", for: .hongguo)
                shell.selectTab(.discover)
                if let card = await Self.firstCard(of: .hongguo, store: store) {
                    try? await Task.sleepCompat(milliseconds: 250)
                    let ep = EpisodeItem(index: 0, id: "ep-0", title: "第1集", durationSec: max(card.durationSec, 60), isCurrent: true, badge: "")
                    router.openComments(for: card, episode: ep, defaultToEpisode: false, from: shell)
                }
            case "hongguo:bingecomments":
                store.selectMode(.hongguo)
                if let card = await Self.firstCard(of: .hongguo, store: store) {
                    let detail = (try? await store.media().detail(for: card)) ?? store.repository.detail(for: card)
                    router.openDramaBinge(card: card, detail: detail, episodeIndex: 11, from: shell)
                    try? await Task.sleepCompat(milliseconds: 700)
                    if let presenter = shell.presentedViewController {
                        let ep = detail.routes.first?.episodes.first(where: { $0.index == 11 })
                            ?? EpisodeItem(index: 11, id: "ep-11", title: "第12集", durationSec: max(card.durationSec, 60), isCurrent: true, badge: "")
                        router.openComments(for: card, episode: ep, defaultToEpisode: true, from: presenter)
                    }
                }
            case "hongguo:episodes":
                store.selectMode(.hongguo)
                if let card = await Self.firstCard(of: .hongguo, store: store) {
                    let detail = (try? await store.media().detail(for: card)) ?? store.repository.detail(for: card)
                    router.openDramaBinge(card: card, detail: detail, episodeIndex: 11, from: shell)
                    try? await Task.sleepCompat(milliseconds: 700)
                    if let presenter = shell.presentedViewController {
                        let sheetVC = DramaEpisodeSheetController(
                            card: card,
                            detail: detail,
                            currentEpisodeIndex: 11,
                            accent: Theme.accent(for: card.source),
                            interfaceStyle: store.settings.appearance.resolvedInterfaceStyle,
                            onSelectEpisode: { _ in }
                        )
                        if let sheet = sheetVC.sheetPresentationController {
                            sheet.applyCompatCustomDetent(identifier: "dramaEpisodeSheet", fraction: 0.68)
                            sheet.prefersGrabberVisible = false
                            sheet.preferredCornerRadius = 16
                            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
                        }
                        presenter.present(sheetVC, animated: true)
                    }
                }
            case "hongguogrid":
                store.selectMode(.hongguo)
                store.selectChannel("theater", for: .hongguo)
                shell.selectTab(.discover)
            case "dramabinge":
                store.selectMode(.hongguo)
                if let card = await Self.firstCard(of: .hongguo, store: store) {
                    router.openDramaBinge(card: card, detail: nil, episodeIndex: 11, from: shell)
                }
            case "bili":
                store.selectMode(.bili)
                shell.selectTab(.discover)
            case "live":
                store.selectMode(.live)
                shell.selectTab(.discover)
            case "fanqie":
                store.selectMode(.fanqie)
                shell.selectTab(.discover)
            case "ximalaya":
                store.selectMode(.ximalaya)
                if let track = await Self.firstCard(of: .ximalaya, store: store) {
                    store.startAudio(from: track)
                }
                shell.selectTab(.discover)
            case "modedeck":
                store.selectMode(.douyin)
                router.presentModeDeck(from: shell)
            case "search":
                shell.selectTab(.search)
            case "library":
                shell.selectTab(.library)
            case "settings":
                shell.selectTab(.settings)
            case "webdav":
                shell.selectTab(.settings)
                shell.activeNavigationController.pushViewController(WebDAVSyncViewController(store: store), animated: false)
            case "companion":
                shell.selectTab(.settings)
                router.openCompanion(from: shell.activeNavigationController.topViewController ?? shell)
            case "detail":
                store.selectMode(.hongguo)
                if let card = await Self.firstCard(of: .hongguo, store: store) {
                    router.openDetail(for: card, from: activeVC)
                }
            case "creator":
                if let card = await Self.firstCard(of: .douyin, store: store) {
                    router.openCreator(authorId: card.authorId, name: card.author, source: .douyin, from: activeVC)
                }
            case "shortplayer":
                if let feed = await Self.firstFeed(of: .douyin, store: store) {
                    router.openShortFeed(items: feed.gridItems, startIndex: 0, from: shell)
                }
            case "longplayer":
                if let card = await Self.firstCard(of: .bili, store: store) {
                    router.openLongPlayer(card: card, episodeIndex: 0, multiLive: false, from: shell)
                }
            case "longplayer:comments":
                if let card = await Self.firstCard(of: .bili, store: store) {
                    let vc = LongPlayerViewController(card: card, episodeIndex: 0, multiLive: false, store: store, router: router, initialTab: 1)
                    vc.modalPresentationStyle = .fullScreen
                    vc.modalTransitionStyle = .crossDissolve
                    shell.present(vc, animated: true)
                }
            case "youtube:comments":
                if let card = await Self.firstCard(of: .youtube, store: store) {
                    let vc = LongPlayerViewController(card: card, episodeIndex: 0, multiLive: false, store: store, router: router, initialTab: 1)
                    vc.modalPresentationStyle = .fullScreen
                    vc.modalTransitionStyle = .crossDissolve
                    shell.present(vc, animated: true)
                }
            case "renren:comments":
                if let card = await Self.firstCard(of: .renren, store: store) {
                    let vc = LongPlayerViewController(card: card, episodeIndex: 0, multiLive: false, store: store, router: router, initialTab: 1)
                    vc.modalPresentationStyle = .fullScreen
                    vc.modalTransitionStyle = .crossDissolve
                    shell.present(vc, animated: true)
                }
            case "live:chat":
                if let card = await Self.firstCard(of: .live, store: store) {
                    let vc = LongPlayerViewController(card: card, episodeIndex: 0, multiLive: false, store: store, router: router, initialTab: 1)
                    vc.modalPresentationStyle = .fullScreen
                    vc.modalTransitionStyle = .crossDissolve
                    shell.present(vc, animated: true)
                }
            case "livequad":
                if let card = await Self.firstCard(of: .live, store: store) {
                    router.openLongPlayer(card: card, episodeIndex: 0, multiLive: true, from: shell)
                }
            case "reader":
                if let book = await Self.firstCard(of: .fanqie, store: store) {
                    router.openNovelReader(book: book, chapterIndex: 17, from: shell)
                }
            case "audioplayer":
                if let track = await Self.firstCard(of: .ximalaya, store: store) {
                    store.startAudio(from: track)
                    router.openAudioPlayer(from: shell)
                }
            default:
                // "browse:<mode>[:<channel>]" shows a tab; "tap:<mode>" opens the mode's first card
                // the way a tap on it does.
                let parts = target.split(separator: ":").map(String.init)
                guard parts.count >= 2, !parts[1].isEmpty else { break }
                let mode = ModeID(rawValue: parts[1])
                store.selectMode(mode)
                if parts[0] == "browse", parts.count > 2 { store.selectChannel(parts[2], for: mode) }
                shell.selectTab(.discover)
                if parts[0] == "tap", let card = await Self.firstCard(of: mode, store: store) {
                    router.openCard(card, playlist: [card], from: shell)
                }
            }
        }
    }

    /// The first page of the mode's first channel, from the core or the demo data.
    private static func firstFeed(of mode: ModeID, store: AppStore) async -> FeedSnapshot? {
        guard let media = try? await store.media(),
              let channel = try? await store.loadChannels(for: mode).first,
              let page = try? await media.feed(mode: mode, channelId: channel.id, cursor: "", filter: [:]) else { return nil }
        return page.snapshot
    }

    private static func firstCard(of mode: ModeID, store: AppStore) async -> MediaCard? {
        guard let feed = await firstFeed(of: mode, store: store) else { return nil }
        return feed.gridItems.first ?? feed.shelves.first?.items.first ?? feed.hero
    }
}

@MainActor
private final class PrivacyLockOverlayView: UIView {
    private let onRetry: () -> Void

    init(onRetry: @escaping () -> Void) {
        self.onRetry = onRetry
        super.init(frame: .zero)
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        blur.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blur)

        let card = LiquidGlassSurfaceView(variant: .transientSheet, cornerRadius: 26, isCapsule: false, interactive: false)
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        let icon = UIImageView(image: UIImage(systemName: "lock.shield.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 38, weight: .semibold)))
        icon.tintColor = Theme.LiquidGlass.focus
        icon.translatesAutoresizingMaskIntoConstraints = false

        let title = UILabel()
        title.text = "MyDouyin 已锁定"
        title.font = .systemFont(ofSize: 19, weight: .bold)
        title.textColor = Theme.textPrimary
        title.textAlignment = .center

        let subtitle = UILabel()
        subtitle.text = "使用 \(PrivacySecurityManager.shared.biometricDisplayName) 解锁以继续使用"
        subtitle.font = .systemFont(ofSize: 13.5, weight: .regular)
        subtitle.textColor = Theme.textSecondary
        subtitle.textAlignment = .center

        let unlockButton = UIButton(type: .system)
        var config = UIButton.Configuration.filled()
        config.title = "立即解锁"
        config.cornerStyle = .capsule
        config.baseBackgroundColor = Theme.LiquidGlass.focus
        config.baseForegroundColor = .white
        config.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 24, bottom: 11, trailing: 24)
        unlockButton.configuration = config
        unlockButton.addTarget(self, action: #selector(didTapUnlock), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [icon, title, subtitle, unlockButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.setCustomSpacing(18, after: subtitle)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),

            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 300),

            stack.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 28),
            stack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -24),
            stack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -26),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func didTapUnlock() {
        onRetry()
    }
}
