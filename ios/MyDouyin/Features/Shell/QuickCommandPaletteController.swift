import UIKit

// MARK: - Raycast / Spotlight-Grade Liquid Glass Quick Command Palette (⌘P / ⇧⌘K)

struct QuickCommandItem: Equatable {
    enum Category: String {
        case platform = "切换平台"
        case action = "快捷操作"
        case history = "继续观看"
    }

    let id: String
    let category: Category
    let title: String
    let subtitle: String
    let symbolName: String
    let searchTokens: String
}

@MainActor
final class QuickCommandPaletteController: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate {

    private let store: AppStore
    private let router: AppRouting
    private weak var shell: MainShellController?

    private var allItems: [(item: QuickCommandItem, handler: () -> Void)] = []
    private var filtered: [(item: QuickCommandItem, handler: () -> Void)] = []
    private var selectedIndex: Int = 0

    private let backdropControl = UIControl()
    private let cardGlass = LiquidGlassSurfaceView(variant: .transientSheet, cornerRadius: 24, isCapsule: false, interactive: false)
    private let searchIcon = UIImageView()
    private let searchField = UITextField()
    private let escHintBadge = UILabel()
    private let divider = UIView()
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyLabel = UILabel()

    init(store: AppStore, router: AppRouting, shell: MainShellController?) {
        self.store = store
        self.router = router
        self.shell = shell
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        let cmds = [
            UIKeyCommand(title: "上一项", action: #selector(handleMoveUp), input: UIKeyCommand.inputUpArrow, modifierFlags: []),
            UIKeyCommand(title: "下一项", action: #selector(handleMoveDown), input: UIKeyCommand.inputDownArrow, modifierFlags: []),
            UIKeyCommand(title: "执行选中项", action: #selector(handleConfirmSelection), input: "\r", modifierFlags: []),
            UIKeyCommand(title: "关闭指令面板", action: #selector(didTapDismiss), input: UIKeyCommand.inputEscape, modifierFlags: []),
        ]
        cmds.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return cmds
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        setupViews()
        buildCommands()
        applyFilter(query: "")
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        searchField.becomeFirstResponder()
    }

    static func filterItems<T>(
        _ source: [(item: QuickCommandItem, handler: T)],
        query: String
    ) -> [(item: QuickCommandItem, handler: T)] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return source }
        let terms = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        return source.filter { entry in
            let hay = entry.item.searchTokens.lowercased()
            return terms.allSatisfy { hay.contains($0) }
        }
    }

    private func buildCommands() {
        var built: [(item: QuickCommandItem, handler: () -> Void)] = []

        // 1. All visible built-in modes & installed plugins
        let modes = store.visibleBuiltInGroups.flatMap(store.visibleBuiltInModes(in:)) + store.visiblePluginModes
        for mode in modes {
            let isCurrent = store.activeMode == mode
            let sub = isCurrent ? "当前所在平台 · \(mode.group.title)" : "\(mode.group.title) · \(mode.isPlugin ? "插件" : "内置平台")"
            let item = QuickCommandItem(
                id: "mode:\(mode.rawValue)",
                category: .platform,
                title: "切换到 \(mode.label)",
                subtitle: sub,
                symbolName: mode.isPlugin ? "puzzlepiece.extension" : "sparkles.rectangle.stack",
                searchTokens: "\(mode.label) \(mode.shortLabel) \(mode.rawValue) \(mode.group.title) 平台 切换"
            )
            built.append((item, { [weak self] in
                guard let self else { return }
                self.store.selectMode(mode)
                self.shell?.selectTab(.discover, triggerReselectAction: false)
            }))
        }

        // 2. High-frequency quick actions
        let incognitoOn = PrivacySecurityManager.shared.isIncognitoEnabled
        built.append((
            QuickCommandItem(
                id: "act:incognito",
                category: .action,
                title: incognitoOn ? "关闭全局无痕浏览模式" : "开启全局无痕浏览模式",
                subtitle: "快捷键 ⌘⇧I · 开启后不记录历史与搜索",
                symbolName: "eye.slash",
                searchTokens: "无痕 隐私 incognito privacy 历史"
            ),
            { [weak self] in
                let next = !PrivacySecurityManager.shared.isIncognitoEnabled
                PrivacySecurityManager.shared.isIncognitoEnabled = next
                if let shell = self?.shell {
                    ToastPresenter.show(next ? "已开启全局无痕浏览" : "已关闭全局无痕浏览", in: shell)
                }
            }
        ))

        built.append((
            QuickCommandItem(
                id: "act:search",
                category: .action,
                title: "前往全平台搜索页",
                subtitle: "快捷键 ⌘K · 搜索当前或任意平台内容",
                symbolName: "magnifyingglass",
                searchTokens: "搜索 查找 search find"
            ),
            { [weak self] in
                self?.shell?.openQuickSearch()
            }
        ))

        if let comicMode = modes.first(where: { $0.capabilities.contains(.comicSources) }) {
            built.append((
                QuickCommandItem(
                    id: "act:comic_sources",
                    category: .action,
                    title: "打开漫源管理（订阅 / 测速 / 排序）",
                    subtitle: "管理紳士漫畫、美漫中文、Inkfold 等漫源插件",
                    symbolName: compatSymbol("book.pages", fallback: "book"),
                    searchTokens: "漫源 漫画 插件 comic source wnacg meiman inkfold"
                ),
                { [weak self] in
                    guard let self, let presenter = self.shell else { return }
                    self.router.openComicSources(mode: comicMode, from: presenter)
                }
            ))
        }

        built.append((
            QuickCommandItem(
                id: "act:toggle_sidebar",
                category: .action,
                title: "收起 / 展开 iPad 侧边导航栏",
                subtitle: "快捷键 ⌘\\ 或 ⌃⌘S · 沉浸全宽浏览",
                symbolName: "sidebar.left",
                searchTokens: "侧边栏 折叠 展开 sidebar 全宽"
            ),
            { [weak self] in
                self?.shell?.toggleSidebar(animated: true)
            }
        ))

        built.append((
            QuickCommandItem(
                id: "act:new_window",
                category: .action,
                title: "新建 iPad 分屏 / 台前调度窗口",
                subtitle: "快捷键 ⌘N · 一边看直播/视频一边刷漫画",
                symbolName: "macwindow.badge.plus",
                searchTokens: "新建 窗口 分屏 台前调度 window"
            ),
            { [weak self] in
                guard let self else { return }
                self.router.openNewWindow(mode: self.store.activeMode)
            }
        ))

        built.append((
            QuickCommandItem(
                id: "act:cloud_sync",
                category: .action,
                title: "打开云同步与下载策略",
                subtitle: "WebDAV 备份、iCloud 轻量同步、仅 Wi-Fi 下载",
                symbolName: "icloud.and.arrow.up",
                searchTokens: "云同步 webdav icloud 下载 wifi 备份"
            ),
            { [weak self] in
                guard let self, let shell = self.shell else { return }
                shell.selectTab(.settings, triggerReselectAction: false)
                shell.activeNavigationController.pushViewController(CloudSyncSettingsViewController(store: self.store), animated: true)
            }
        ))

        built.append((
            QuickCommandItem(
                id: "act:crash_diag",
                category: .action,
                title: "打开崩溃日志与运行诊断",
                subtitle: "检查高内存权限、证书状态与历史异常堆栈",
                symbolName: "waveform.path.ecg",
                searchTokens: "崩溃 诊断 内存 证书 crash log"
            ),
            { [weak self] in
                guard let shell = self?.shell else { return }
                shell.selectTab(.settings, triggerReselectAction: false)
                shell.activeNavigationController.pushViewController(CrashDiagnosticsViewController(), animated: true)
            }
        ))

        // 3. Recent watch/read history quick resume (top 6)
        for card in store.watchHistory.prefix(6) {
            guard !PrivacySecurityManager.shared.isModeLocked(card.source) else { continue }
            let item = QuickCommandItem(
                id: "hist:\(card.source.rawValue):\(card.id)",
                category: .history,
                title: card.title,
                subtitle: "继续观看 · \(card.source.label)\(card.author.isEmpty ? "" : " · \(card.author)")",
                symbolName: "play.circle",
                searchTokens: "\(card.title) \(card.author) \(card.source.label) 继续 历史"
            )
            built.append((item, { [weak self] in
                guard let self, let shell = self.shell else { return }
                self.router.openCard(card, playlist: [], from: shell)
            }))
        }

        allItems = built
    }

    private func applyFilter(query: String) {
        filtered = Self.filterItems(allItems, query: query)
        selectedIndex = 0
        emptyLabel.isHidden = !filtered.isEmpty
        tableView.reloadData()
        safeScrollToRow(0, at: .top, animated: false)
    }

    private func safeScrollToRow(_ row: Int, at position: UITableView.ScrollPosition, animated: Bool) {
        guard tableView.dataSource != nil,
              tableView.numberOfSections > 0,
              row >= 0,
              row < tableView.numberOfRows(inSection: 0) else { return }
        tableView.scrollToRow(at: IndexPath(row: row, section: 0), at: position, animated: animated)
    }

    private func setupViews() {
        backdropControl.backgroundColor = UIColor.black.withAlphaComponent(0.36)
        backdropControl.translatesAutoresizingMaskIntoConstraints = false
        backdropControl.addTarget(self, action: #selector(didTapDismiss), for: .touchUpInside)
        view.addSubview(backdropControl)

        cardGlass.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(cardGlass)

        let host = cardGlass.contentView

        searchIcon.image = UIImage(
            systemName: "command",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        )
        searchIcon.tintColor = Theme.accent(for: store.activeMode)
        searchIcon.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(searchIcon)

        searchField.placeholder = "输入平台、功能、漫源或历史记录名称秒达…"
        searchField.font = .systemFont(ofSize: 16, weight: .medium)
        searchField.textColor = Theme.textPrimary
        searchField.clearButtonMode = .whileEditing
        searchField.returnKeyType = .go
        searchField.autocorrectionType = .no
        searchField.autocapitalizationType = .none
        searchField.delegate = self
        searchField.addTarget(self, action: #selector(handleTextChanged), for: .editingChanged)
        searchField.accessibilityIdentifier = "quickCommand.searchField"
        searchField.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(searchField)

        escHintBadge.text = "ESC"
        escHintBadge.font = Theme.Font.tabularMeta(size: 10.5, weight: .semibold)
        escHintBadge.textColor = Theme.textTertiary
        escHintBadge.textAlignment = .center
        escHintBadge.backgroundColor = Theme.surfaceElevated
        escHintBadge.applyContinuousCorners(6)
        escHintBadge.clipsToBounds = true
        escHintBadge.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(escHintBadge)

        divider.backgroundColor = Theme.hairline
        divider.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(divider)

        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.rowHeight = 56
        tableView.keyboardDismissMode = .onDrag
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(QuickCommandRowCell.self, forCellReuseIdentifier: QuickCommandRowCell.reuseId)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(tableView)

        emptyLabel.text = "没有匹配的平台或指令"
        emptyLabel.font = .systemFont(ofSize: 14, weight: .medium)
        emptyLabel.textColor = Theme.textTertiary
        emptyLabel.textAlignment = .center
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(emptyLabel)

        let preferredW = cardGlass.widthAnchor.constraint(equalTo: view.safeAreaLayoutGuide.widthAnchor, constant: -28)
        preferredW.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            backdropControl.topAnchor.constraint(equalTo: view.topAnchor),
            backdropControl.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdropControl.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backdropControl.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            cardGlass.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 48),
            cardGlass.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            cardGlass.widthAnchor.constraint(lessThanOrEqualToConstant: 600),
            preferredW,
            cardGlass.heightAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.heightAnchor, constant: -96),
            cardGlass.heightAnchor.constraint(equalToConstant: 430).withPriority(.defaultHigh),

            searchIcon.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 18),
            searchIcon.topAnchor.constraint(equalTo: host.topAnchor, constant: 18),
            searchIcon.widthAnchor.constraint(equalToConstant: 22),
            searchIcon.heightAnchor.constraint(equalToConstant: 22),

            searchField.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 12),
            searchField.centerYAnchor.constraint(equalTo: searchIcon.centerYAnchor),
            searchField.trailingAnchor.constraint(equalTo: escHintBadge.leadingAnchor, constant: -10),

            escHintBadge.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -16),
            escHintBadge.centerYAnchor.constraint(equalTo: searchIcon.centerYAnchor),
            escHintBadge.widthAnchor.constraint(equalToConstant: 36),
            escHintBadge.heightAnchor.constraint(equalToConstant: 22),

            divider.topAnchor.constraint(equalTo: searchIcon.bottomAnchor, constant: 16),
            divider.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 0.5),

            tableView.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 4),
            tableView.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -8),

            emptyLabel.centerXAnchor.constraint(equalTo: tableView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: tableView.centerYAnchor),
        ])
    }

    @objc private func handleTextChanged() {
        applyFilter(query: searchField.text ?? "")
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        executeItem(at: selectedIndex)
        return false
    }

    @objc private func handleMoveUp() {
        guard !filtered.isEmpty else { return }
        selectedIndex = max(0, selectedIndex - 1)
        tableView.reloadData()
        safeScrollToRow(selectedIndex, at: .none, animated: true)
    }

    @objc private func handleMoveDown() {
        guard !filtered.isEmpty else { return }
        selectedIndex = min(filtered.count - 1, selectedIndex + 1)
        tableView.reloadData()
        safeScrollToRow(selectedIndex, at: .none, animated: true)
    }

    @objc private func handleConfirmSelection() {
        executeItem(at: selectedIndex)
    }

    @objc private func didTapDismiss() {
        dismiss(animated: true)
    }

    private func executeItem(at index: Int) {
        guard filtered.indices.contains(index) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let action = filtered[index].handler
        dismiss(animated: true) {
            action()
        }
    }

    // MARK: - TableView

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        filtered.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: QuickCommandRowCell.reuseId, for: indexPath) as! QuickCommandRowCell
        let item = filtered[indexPath.row].item
        cell.configure(
            item: item,
            isHighlightedSelection: indexPath.row == selectedIndex,
            accent: Theme.accent(for: store.activeMode)
        )
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        executeItem(at: indexPath.row)
    }
}

private extension NSLayoutConstraint {
    func withPriority(_ p: UILayoutPriority) -> NSLayoutConstraint {
        priority = p
        return self
    }
}

@MainActor
private final class QuickCommandRowCell: UITableViewCell {
    static let reuseId = "QuickCommandRowCell"

    private let rowBg = UIView()
    private let iconBadge = UIView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let categoryPill = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none

        rowBg.applyContinuousCorners(12)
        rowBg.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(rowBg)

        iconBadge.applyContinuousCorners(9)
        iconBadge.translatesAutoresizingMaskIntoConstraints = false
        rowBg.addSubview(iconBadge)

        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBadge.addSubview(iconView)

        titleLabel.font = .systemFont(ofSize: 14.5, weight: .semibold)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.lineBreakMode = .byTruncatingTail

        subtitleLabel.font = .systemFont(ofSize: 12, weight: .regular)
        subtitleLabel.textColor = Theme.textSecondary
        subtitleLabel.lineBreakMode = .byTruncatingTail

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false
        rowBg.addSubview(textStack)

        categoryPill.font = Theme.Font.tabularMeta(size: 10.5, weight: .semibold)
        categoryPill.textAlignment = .center
        categoryPill.applyContinuousCorners(6)
        categoryPill.clipsToBounds = true
        categoryPill.translatesAutoresizingMaskIntoConstraints = false
        rowBg.addSubview(categoryPill)

        NSLayoutConstraint.activate([
            rowBg.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 3),
            rowBg.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
            rowBg.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
            rowBg.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -3),

            iconBadge.leadingAnchor.constraint(equalTo: rowBg.leadingAnchor, constant: 10),
            iconBadge.centerYAnchor.constraint(equalTo: rowBg.centerYAnchor),
            iconBadge.widthAnchor.constraint(equalToConstant: 34),
            iconBadge.heightAnchor.constraint(equalToConstant: 34),

            iconView.centerXAnchor.constraint(equalTo: iconBadge.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBadge.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 17),
            iconView.heightAnchor.constraint(equalToConstant: 17),

            textStack.leadingAnchor.constraint(equalTo: iconBadge.trailingAnchor, constant: 11),
            textStack.centerYAnchor.constraint(equalTo: rowBg.centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: categoryPill.leadingAnchor, constant: -8),

            categoryPill.trailingAnchor.constraint(equalTo: rowBg.trailingAnchor, constant: -10),
            categoryPill.centerYAnchor.constraint(equalTo: rowBg.centerYAnchor),
            categoryPill.widthAnchor.constraint(greaterThanOrEqualToConstant: 56),
            categoryPill.heightAnchor.constraint(equalToConstant: 22),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(item: QuickCommandItem, isHighlightedSelection: Bool, accent: UIColor) {
        titleLabel.text = item.title
        subtitleLabel.text = item.subtitle
        categoryPill.text = " \(item.category.rawValue) "
        iconView.image = UIImage(systemName: item.symbolName)

        if isHighlightedSelection {
            rowBg.backgroundColor = accent.withAlphaComponent(0.14)
            iconBadge.backgroundColor = accent
            iconView.tintColor = .white
            categoryPill.backgroundColor = accent.withAlphaComponent(0.18)
            categoryPill.textColor = accent
        } else {
            rowBg.backgroundColor = .clear
            iconBadge.backgroundColor = Theme.surfaceElevated
            iconView.tintColor = Theme.textSecondary
            categoryPill.backgroundColor = Theme.surfaceElevated
            categoryPill.textColor = Theme.textTertiary
        }
    }
}
