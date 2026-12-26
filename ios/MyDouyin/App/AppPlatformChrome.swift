import UIKit
#if targetEnvironment(macCatalyst)
import AppKit
#endif

/// Platform chrome bridge configuring native navigation/tab bar appearances,
/// iPadOS & Mac Catalyst window geometry/titlebar chrome, and keyboard/menu bar commands.
@MainActor
enum AppPlatformChrome {

    static func configureGlobalAppearances() {
        let navStandard = UINavigationBarAppearance()
        navStandard.configureWithDefaultBackground()
        navStandard.backgroundEffect = UIBlurEffect(style: .systemChromeMaterial)
        navStandard.backgroundColor = Theme.LiquidGlass.tintedSurface
        navStandard.shadowColor = Theme.LiquidGlass.edgeStroke
        navStandard.titleTextAttributes = [
            .foregroundColor: Theme.textPrimary,
            .font: UIFont.systemFont(ofSize: 17, weight: .bold),
        ]
        navStandard.largeTitleTextAttributes = [
            .foregroundColor: Theme.textPrimary,
            .font: UIFont.systemFont(ofSize: 32, weight: .bold),
        ]

        let navScrollEdge = UINavigationBarAppearance()
        navScrollEdge.configureWithOpaqueBackground()
        navScrollEdge.backgroundColor = Theme.canvas
        navScrollEdge.shadowColor = .clear
        navScrollEdge.titleTextAttributes = navStandard.titleTextAttributes
        navScrollEdge.largeTitleTextAttributes = navStandard.largeTitleTextAttributes

        let navBar = UINavigationBar.appearance()
        navBar.standardAppearance = navStandard
        navBar.compactAppearance = navStandard
        navBar.scrollEdgeAppearance = navScrollEdge

        let tabAppearance = UITabBarAppearance()
        tabAppearance.configureWithDefaultBackground()
        tabAppearance.backgroundColor = Theme.LiquidGlass.tintedSurface
        tabAppearance.shadowColor = Theme.LiquidGlass.edgeStroke

        let normalAttrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: Theme.textSecondary,
        ]
        for layout in [
            tabAppearance.stackedLayoutAppearance,
            tabAppearance.inlineLayoutAppearance,
            tabAppearance.compactInlineLayoutAppearance,
        ] {
            layout.normal.iconColor = Theme.textSecondary
            layout.normal.titleTextAttributes = normalAttrs
        }

        let tabBar = UITabBar.appearance()
        tabBar.standardAppearance = tabAppearance
        tabBar.scrollEdgeAppearance = tabAppearance
    }

    static func configureWindowScene(_ windowScene: UIWindowScene) {
        #if targetEnvironment(macCatalyst)
        windowScene.sizeRestrictions?.minimumSize = CGSize(width: 960, height: 680)
        if let titlebar = windowScene.titlebar {
            titlebar.titleVisibility = .hidden
            titlebar.toolbarStyle = .unified
            titlebar.separatorStyle = .automatic
            let toolbar = NSToolbar(identifier: NSToolbar.Identifier("dev.margbug.mydouyin.mainToolbar"))
            titlebar.toolbar = toolbar
        }
        #else
        if UIDevice.current.userInterfaceIdiom == .pad {
            windowScene.sizeRestrictions?.minimumSize = CGSize(width: 420, height: 640)
        }
        #endif
    }

    static func buildMenus(with builder: any UIMenuBuilder) {
        guard builder.system == .main else { return }

        builder.remove(menu: .format)

        // Quick Search (⌘K) inside File menu
        let quickSearchCommand = UIKeyCommand(
            title: "快速搜索",
            image: UIImage(systemName: "magnifyingglass"),
            action: #selector(AppDelegate.myDouyinQuickSearch(_:)),
            input: "k",
            modifierFlags: .command
        )
        quickSearchCommand.discoverabilityTitle = "跨平台快速搜索"
        let refreshCommand = UIKeyCommand(
            title: "刷新当前页面",
            image: UIImage(systemName: "arrow.clockwise"),
            action: #selector(AppDelegate.myDouyinRefreshActiveFeed(_:)),
            input: "r",
            modifierFlags: .command
        )
        refreshCommand.discoverabilityTitle = "刷新当前推荐或信息流"
        let newWindowCommand = UIKeyCommand(
            title: "新建窗口",
            image: UIImage(systemName: "plus.rectangle.on.rectangle"),
            action: #selector(AppDelegate.myDouyinNewWindow(_:)),
            input: "n",
            modifierFlags: .command
        )
        newWindowCommand.discoverabilityTitle = "在 iPadOS 分屏或台前调度中打开第二个窗口"
        let incognitoCommand = UIKeyCommand(
            title: "切换无痕浏览",
            image: UIImage(systemName: "eye.slash"),
            action: #selector(AppDelegate.myDouyinToggleIncognito(_:)),
            input: "i",
            modifierFlags: [.command, .shift]
        )
        incognitoCommand.discoverabilityTitle = "开启或关闭无痕浏览（不记录历史与搜索）"
        let searchMenu = UIMenu(
            title: "",
            identifier: UIMenu.Identifier("dev.margbug.mydouyin.menu.search"),
            options: .displayInline,
            children: [newWindowCommand, quickSearchCommand, refreshCommand, incognitoCommand]
        )
        builder.insertChild(searchMenu, atStartOfMenu: .file)

        // Toggle Sidebar (⌘\) + Light/Dark Theme (⌘⇧D) + System Appearance inside View menu
        let toggleSidebarCommand = UIKeyCommand(
            title: "显示 / 隐藏侧边栏",
            image: UIImage(systemName: "sidebar.left"),
            action: #selector(AppDelegate.myDouyinToggleSidebar(_:)),
            input: "\\",
            modifierFlags: .command
        )
        toggleSidebarCommand.discoverabilityTitle = "折叠或展开 iPad 左侧导航栏"

        let toggleThemeCommand = UIKeyCommand(
            title: "切换亮暗外观",
            image: UIImage(systemName: "circle.lefthalf.filled"),
            action: #selector(AppDelegate.myDouyinToggleAppearance(_:)),
            input: "d",
            modifierFlags: [.command, .shift]
        )
        toggleThemeCommand.discoverabilityTitle = "切换极净瓷白 / 纯黑黑洞外观"

        let followSystemCommand = UICommand(
            title: "外观跟随系统",
            image: UIImage(systemName: "sparkles"),
            action: #selector(AppDelegate.myDouyinFollowSystemAppearance(_:))
        )
        let appearanceMenu = UIMenu(
            title: "",
            identifier: UIMenu.Identifier("dev.margbug.mydouyin.menu.appearance"),
            options: .displayInline,
            children: [toggleSidebarCommand, toggleThemeCommand, followSystemCommand]
        )
        builder.insertChild(appearanceMenu, atStartOfMenu: .view)

        // 6 Mode Groups (⌘1 – ⌘6) + 插件 (⌘7)
        var groupCommands: [UIKeyCommand] = ModeGroup.allCases.map { group in
            let command = UIKeyCommand(
                title: group.title,
                image: UIImage(systemName: symbolName(for: group)),
                action: #selector(AppDelegate.myDouyinSelectModeGroup(_:)),
                input: "\(group.shortcutNumber)",
                modifierFlags: .command,
                propertyList: group.rawValue
            )
            command.discoverabilityTitle = "切换到\(group.title)"
            return command
        }

        let pluginCommand = UIKeyCommand(
            title: "插件",
            image: UIImage(systemName: "puzzlepiece.extension"),
            action: #selector(AppDelegate.myDouyinSelectPluginGroup(_:)),
            input: "7",
            modifierFlags: .command
        )
        pluginCommand.discoverabilityTitle = "切换到已安装插件"
        groupCommands.append(pluginCommand)

        let platformMenu = UIMenu(
            title: "平台模式",
            identifier: UIMenu.Identifier("dev.margbug.mydouyin.menu.modeGroups"),
            children: groupCommands
        )
        builder.insertSibling(platformMenu, afterMenu: .view)
    }

    private static func symbolName(for group: ModeGroup) -> String {
        switch group {
        case .shortVideo: return "play.rectangle.on.rectangle"
        case .hongguo: return "flame"
        case .videoCommunity: return "tv"
        case .vodDrama: return "film"
        case .liveHub: return "dot.radiowaves.left.and.right"
        case .readListen: return "book"
        }
    }
}

// MARK: - AppDelegate Menu Bar & Keyboard Command Routing

@MainActor
extension AppDelegate {

    @objc func myDouyinSelectModeGroup(_ sender: Any?) {
        guard let command = sender as? UICommand,
              let rawValue = command.propertyList as? String,
              let group = ModeGroup(rawValue: rawValue) else {
            return
        }
        AppStore.shared.selectOrCycleBuiltInGroup(group)
        activeMainShell()?.selectTab(.discover, triggerReselectAction: false)
    }

    @objc func myDouyinSelectPluginGroup(_ sender: Any?) {
        guard !AppStore.shared.visiblePluginModes.isEmpty else { return }
        AppStore.shared.selectOrCyclePlugins()
        activeMainShell()?.selectTab(.discover, triggerReselectAction: false)
    }

    @objc func myDouyinQuickSearch(_ sender: Any?) {
        activeMainShell()?.openQuickSearch()
    }

    @objc func myDouyinNewWindow(_ sender: Any?) {
        let activity = NSUserActivity(activityType: "dev.margbug.mydouyin.openWindow")
        if #available(iOS 17.0, *) {
            let request = UISceneSessionActivationRequest(role: .windowApplication, userActivity: activity)
            UIApplication.shared.activateSceneSession(for: request) { _ in }
        } else {
            UIApplication.shared.requestSceneSessionActivation(nil, userActivity: activity, options: nil, errorHandler: nil)
        }
    }

    @objc func myDouyinToggleIncognito(_ sender: Any?) {
        let next = !PrivacySecurityManager.shared.isIncognitoEnabled
        PrivacySecurityManager.shared.isIncognitoEnabled = next
        ToastPresenter.show(next ? "已开启无痕浏览：不记录观看历史与搜索" : "已关闭无痕浏览", in: activeMainShell())
    }

    @objc func myDouyinToggleSidebar(_ sender: Any?) {
        activeMainShell()?.toggleSidebar(animated: true)
    }

    @objc func myDouyinRefreshActiveFeed(_ sender: Any?) {
        activeMainShell()?.refreshActiveFeed()
    }

    @objc func myDouyinToggleAppearance(_ sender: Any?) {
        let store = AppStore.shared
        switch store.settings.appearance {
        case .light:
            store.settings.appearance = .dark
        case .dark:
            store.settings.appearance = .light
        case .system:
            let effectiveStyle = activeKeyWindow()?.traitCollection.userInterfaceStyle ?? .light
            store.settings.appearance = effectiveStyle == .dark ? .light : .dark
        }
    }

    @objc func myDouyinFollowSystemAppearance(_ sender: Any?) {
        AppStore.shared.settings.appearance = .system
    }

    private func activeKeyWindow() -> UIWindow? {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            if let keyWindow = windowScene.windows.first(where: \.isKeyWindow) {
                return keyWindow
            }
        }
        return (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first
    }

    private func activeMainShell() -> MainShellController? {
        activeKeyWindow()?.rootViewController as? MainShellController
    }
}
