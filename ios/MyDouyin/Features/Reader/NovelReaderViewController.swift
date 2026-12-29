import UIKit
import UniformTypeIdentifiers

@MainActor
final class NovelReaderViewController: UIViewController {

    private let book: MediaCard
    private let store: AppStore
    private var currentChapterIndex: Int
    private var chapterData: ReadChapterData

    private var isHUDVisible: Bool = false
    private var isTTSActive: Bool = false
    private var bookmarkedChapters: Set<Int> = []

    // Reading canvas: the chapter one page (or iPad two-page spread) at a time, turned by pan, swipes, taps, and keys.
    private let pageHost = UIView()
    private var pageHostWidthConstraint: NSLayoutConstraint?
    private var pageView: UIView?
    private let pagePanGesture = UIPanGestureRecognizer()
    private var panDirection: Int = 0 // +1 forward (drag left), -1 backward (drag right)
    private var panPeekView: UIView?
    private var panPeekIsCrossChapter = false
    private var panPeekIsUpdateCheck = false
    private var panCancelledForHUD = false
    private let loadingSpinner = UIActivityIndicatorView(style: .medium)
    private let checkUpdatesButton = UIButton(type: .system)
    /// The chapter laid out for `pageHost`'s column size; rebuilt when its text, font, colours or size change.
    private var pages: ChapterPages?
    private var pageIndex = 0
    /// Where to land once `pageHost` has a size to lay the chapter out in.
    private var pendingPageTarget: PageTarget = .first
    private var laidOutSize: CGSize = .zero
    private var laidOutTwoPage = false
    private var lastTrackpadPageTurnAt: CFTimeInterval = 0

    struct SpreadMetrics: Equatable {
        let isTwoPage: Bool
        let hostWidth: CGFloat
        let columnWidth: CGFloat
        let gutter: CGFloat
    }

    static func spreadMetrics(for containerWidth: CGFloat, idiom: UIUserInterfaceIdiom) -> SpreadMetrics {
        guard containerWidth > 0 else {
            return SpreadMetrics(isTwoPage: false, hostWidth: 0, columnWidth: 0, gutter: 0)
        }
        if idiom != .phone && containerWidth >= 760 {
            let gutter: CGFloat = 56
            let hostWidth = min(containerWidth - 88, 1120)
            let columnWidth = max(240, floor((hostWidth - gutter) / 2))
            return SpreadMetrics(isTwoPage: true, hostWidth: hostWidth, columnWidth: columnWidth, gutter: gutter)
        }
        let hostWidth = max(120, min(containerWidth - 44, 660))
        return SpreadMetrics(isTwoPage: false, hostWidth: hostWidth, columnWidth: hostWidth, gutter: 0)
    }

    private var currentSpreadMetrics: SpreadMetrics {
        Self.spreadMetrics(for: view.bounds.width, idiom: traitCollection.userInterfaceIdiom)
    }

    private var isTwoPageSpread: Bool {
        laidOutTwoPage
    }

    private var spreadPageStep: Int {
        isTwoPageSpread ? 2 : 1
    }

    private func alignedSpreadStart(for rawIndex: Int, totalPages: Int) -> Int {
        guard totalPages > 0 else { return 0 }
        let clamped = min(max(0, rawIndex), totalPages - 1)
        return isTwoPageSpread ? (clamped - (clamped % 2)) : clamped
    }

    // Persistent minimal footer
    private let footerBar = UIView()
    private let footerChapterLabel = UILabel()
    private let footerProgressLabel = UILabel()
    private let footerStatusLabel = UILabel()
    private var wasBatteryMonitoringEnabled = false
    private nonisolated(unsafe) var clockTimer: Timer?

    // Floating Top HUD (StyleKit Liquid Glass floating island over solid eye-care canvas)
    private let topHUD = UIView()
    private let topHUDGlass = LiquidGlassSurfaceView(variant: .tintedChrome, cornerRadius: 24, isCapsule: false, interactive: false)
    private let backButton = UIButton(type: .system)
    private let topTitleLabel = UILabel()
    private let ttsButton = UIButton(type: .system)
    private let bookmarkButton = UIButton(type: .system)

    // TTS active indicator pill
    private let ttsBanner = UIView()
    private let ttsBannerLabel = UILabel()

    // Floating Bottom Control Panel (StyleKit Liquid Glass transient island)
    private let bottomPanel = UIView()
    private let bottomPanelGlass = LiquidGlassSurfaceView(variant: .transientSheet, cornerRadius: Theme.LiquidGlass.Radius.sheet, isCapsule: false, interactive: false)
    private let sliderPrevButton = UIButton(type: .system)
    private let chapterSlider = UISlider()
    private let sliderNextButton = UIButton(type: .system)
    private let sliderPreviewLabel = UILabel()
    private let brightnessDimIcon = UIImageView()
    private let brightnessSlider = UISlider()
    private let brightnessBrightIcon = UIImageView()

    private let fontDecreaseButton = UIButton(type: .system)
    private let fontSizeLabel = UILabel()
    private let fontIncreaseButton = UIButton(type: .system)
    private var themeSwatchButtons: [UIButton] = []

    private let tocButton = UIButton(type: .system)
    private let autoReadButton = UIButton(type: .system)
    private let customFontButton = UIButton(type: .system)

    private nonisolated(unsafe) var autoTurnTimer: Timer?

    /// The book's chapters from the core's detail (`EpisodeItem.id` is the chapter's item id).
    private var toc: [EpisodeItem] = []
    private var loadToken = 0
    private var isChapterLoading = false
    private var isCheckingUpdates = false
    private var tocLoadTask: Task<Void, Never>?
    private var updateCheckTask: Task<Void, Never>?
    private let tts: FanqieAudioPlayer
    private var spokenParagraph: Int?
    /// Whether TTS should go on reading once the next chapter has loaded.
    private var continueTTSAfterLoad = false
    private var usesCore: Bool { store.coreRepository != nil }

    /// Read-only snapshots for tests and diagnostics.
    var currentChapterData: ReadChapterData { chapterData }
    var currentTOC: [EpisodeItem] { toc }
    var isCheckUpdatesButtonVisible: Bool { !checkUpdatesButton.isHidden }

    /// End-of-chapter/book footer text matching Android #1319 (`readerEndFooterText`).
    nonisolated static func endOfChapterText(
        hasNextChapter: Bool,
        bookStatus: String,
        supportsUpdateCheck: Bool
    ) -> String {
        if hasNextChapter {
            return "本章完 · 继续翻页进入下一章"
        }
        if bookStatus == "已完结" {
            return "全书完"
        }
        return supportsUpdateCheck ? "已读到最新章节 · 再翻一页检查更新" : "已读到最新章节"
    }

    nonisolated static func endOfBookToast(bookStatus: String) -> String {
        bookStatus == "已完结" ? "全书完" : "已读到最新章节"
    }

    nonisolated static func tocRefreshToast(addedCount: Int) -> String {
        addedCount > 0 ? "已更新至最新目录（新增 \(addedCount) 章）" : "已是最新目录"
    }

    private var accentColor: UIColor { Theme.accent(for: book.source) }
    /// Official read-aloud voices are 番茄's own (/api/v1/fanqie/audio); any other book, an imported
    /// one too, reads in the system voice.
    private var hasOfficialVoices: Bool { usesCore && Self.hasOfficialVoices(book) }
    nonisolated static func hasOfficialVoices(_ book: MediaCard) -> Bool { book.source == .fanqie && !book.isLocalBook }
    private var paperTheme: ReaderPaperTheme { store.settings.readerPaperTheme }
    private var fontSize: CGFloat { store.settings.readerFontSize }
    /// Auto read's pace in characters a minute; 0 is off.
    private var autoReadCPM: Int { store.settings.readerAutoScrollWPM }

    // MARK: - Init

    init(book: MediaCard, chapterIndex: Int, store: AppStore) {
        self.book = book
        self.store = store
        self.tts = FanqieAudioPlayer(client: Self.hasOfficialVoices(book) ? store.coreClient : nil)
        self.currentChapterIndex = max(0, chapterIndex)
        self.chapterData = store.coreRepository == nil
            ? store.repository.chapter(for: book, chapterIndex: max(0, chapterIndex))
            : ReadChapterData(
                bookId: book.id, bookTitle: book.title, author: book.author, chapterIndex: max(0, chapterIndex),
                totalChapters: max(book.totalEpisodes, 1), title: book.title, wordCount: 0, paragraphs: [], tocTitles: []
            )
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        autoTurnTimer?.invalidate()
        clockTimer?.invalidate()
    }

    private var activeScreen: UIScreen {
        view.window?.windowScene?.screen ?? UIScreen.main
    }

    private static let footerClockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    override var preferredStatusBarStyle: UIStatusBarStyle {
        paperTheme == .oledInk ? .lightContent : .darkContent
    }

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        [
            makeKeyCommand(input: UIKeyCommand.inputRightArrow, title: "下一页", action: #selector(handleNextPageKey)),
            makeKeyCommand(input: UIKeyCommand.inputDownArrow, title: "下一页", action: #selector(handleNextPageKey)),
            makeKeyCommand(input: " ", title: "下一页", action: #selector(handleNextPageKey)),
            makeKeyCommand(input: "j", title: "下一页", action: #selector(handleNextPageKey)),
            makeKeyCommand(input: UIKeyCommand.inputLeftArrow, title: "上一页", action: #selector(handlePrevPageKey)),
            makeKeyCommand(input: UIKeyCommand.inputUpArrow, title: "上一页", action: #selector(handlePrevPageKey)),
            makeKeyCommand(input: "k", title: "上一页", action: #selector(handlePrevPageKey)),
            makeKeyCommand(input: "]", title: "下一章", action: #selector(didTapNextChapter)),
            makeKeyCommand(input: "[", title: "上一章", action: #selector(didTapPrevChapter)),
            makeKeyCommand(input: "=", title: "增大字号", action: #selector(didTapFontLarger)),
            makeKeyCommand(input: "+", title: "增大字号", action: #selector(didTapFontLarger)),
            makeKeyCommand(input: "-", title: "减小字号", action: #selector(didTapFontSmaller)),
            makeKeyCommand(input: "t", title: "章节目录", action: #selector(didTapTOC)),
            makeKeyCommand(input: "b", title: "添加/移除书签", action: #selector(didTapBookmark)),
            makeKeyCommand(input: "m", title: "显示/隐藏阅读菜单", action: #selector(handleToggleHUDKey)),
            makeKeyCommand(input: UIKeyCommand.inputEscape, title: "返回", action: #selector(handleEscapeKey)),
        ]
    }

    private func makeKeyCommand(input: String, title: String, action: Selector) -> UIKeyCommand {
        let command = UIKeyCommand(title: title, action: action, input: input, modifierFlags: [])
        command.wantsPriorityOverSystemBehavior = true
        return command
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        setupFooter()
        setupReadingCanvas()
        setupTopHUD()
        setupBottomPanel()
        if let slideBack = slideBackTransition {
            let edgePan = slideBack.attachPan(to: self, edgeWidth: 28)
            pagePanGesture.require(toFail: edgePan)
        }
        applyPaperTheme()
        renderChapter(at: .first)
        setHUDVisible(false, animated: false)

        tts.onParagraphChanged = { [weak self] index in self?.highlightSpokenParagraph(index) }
        tts.onChapterFinished = { [weak self] in self?.ttsFinishedChapter() }
        tts.onStateChanged = { [weak self] in self?.syncTTSUI() }
        tts.onNotice = { [weak self] message in
            guard let self else { return }
            ToastPresenter.show(message, in: self)
        }
        if usesCore {
            openInitialChapter()
        }
        if hasOfficialVoices {
            tts.loadTones(bookId: book.id)
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleBatteryDidChange),
            name: UIDevice.batteryLevelDidChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleBatteryDidChange),
            name: UIDevice.batteryStateDidChangeNotification,
            object: nil
        )
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        wasBatteryMonitoringEnabled = UIDevice.current.isBatteryMonitoringEnabled
        UIDevice.current.isBatteryMonitoringEnabled = true
        refreshFooterStatus()
        startClockTimer()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        store.recordHistory(book)
        brightnessSlider.value = Float(activeScreen.brightness)
        syncAutoTurnTimer()
        syncIdleTimer()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let metrics = currentSpreadMetrics
        if metrics.hostWidth > 0, let widthConstraint = pageHostWidthConstraint, abs(widthConstraint.constant - metrics.hostWidth) > 0.5 {
            widthConstraint.constant = metrics.hostWidth
            view.layoutIfNeeded()
        }
        if pageHost.bounds.width > 0, pageHost.bounds.size != laidOutSize || metrics.isTwoPage != laidOutTwoPage {
            relayoutKeepingPlace()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopAutoTurnTimer()
        stopClockTimer()
        UIDevice.current.isBatteryMonitoringEnabled = wasBatteryMonitoringEnabled
        UIApplication.shared.isIdleTimerDisabled = false
        saveProgress()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || isMovingFromParent {
            stopAutoTurnTimer()
            stopClockTimer()
            tocLoadTask?.cancel()
            updateCheckTask?.cancel()
            UIApplication.shared.isIdleTimerDisabled = false
            tts.stop()
        }
    }

    // MARK: - Layout Setup

    private func setupReadingCanvas() {
        pageHost.clipsToBounds = true
        pageHost.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pageHost)

        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(handleCanvasTap(_:)))
        tapGesture.delegate = self
        view.addGestureRecognizer(tapGesture)

        // Smooth finger-following horizontal pan for page turns; vertical swipes remain supported.
        pagePanGesture.addTarget(self, action: #selector(handleHorizontalPan(_:)))
        pagePanGesture.maximumNumberOfTouches = 1
        pagePanGesture.delegate = self
        view.addGestureRecognizer(pagePanGesture)

        for direction: UISwipeGestureRecognizer.Direction in [.up, .down] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
            swipe.direction = direction
            swipe.delegate = self
            view.addGestureRecognizer(swipe)
        }

        // Magic Keyboard trackpad two-finger scroll & mouse wheel page turning on iPad
        let scrollPan = UIPanGestureRecognizer(target: self, action: #selector(handleTrackpadScroll(_:)))
        scrollPan.allowedScrollTypesMask = .all
        scrollPan.maximumNumberOfTouches = 0
        scrollPan.delegate = self
        view.addGestureRecognizer(scrollPan)

        loadingSpinner.hidesWhenStopped = true
        loadingSpinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(loadingSpinner)

        var checkCfg = UIButton.Configuration.filled()
        checkCfg.cornerStyle = .capsule
        checkCfg.image = UIImage(
            systemName: "arrow.clockwise",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        )
        checkCfg.imagePadding = 6
        checkCfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)
        checkCfg.attributedTitle = AttributedString(
            "检查新章节",
            attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 13, weight: .semibold)])
        )
        checkUpdatesButton.configuration = checkCfg
        checkUpdatesButton.isHidden = true
        checkUpdatesButton.accessibilityLabel = "检查新章节"
        checkUpdatesButton.addTarget(self, action: #selector(didTapCheckUpdates), for: .touchUpInside)
        checkUpdatesButton.enablePadPointerInteraction(style: .highlight)
        checkUpdatesButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(checkUpdatesButton)

        let widthConstraint = pageHost.widthAnchor.constraint(equalToConstant: 660)
        widthConstraint.priority = UILayoutPriority(999)
        pageHostWidthConstraint = widthConstraint
        let maxFrameWidth = pageHost.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -44)

        NSLayoutConstraint.activate([
            pageHost.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            pageHost.bottomAnchor.constraint(equalTo: footerBar.topAnchor, constant: -8),
            pageHost.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            maxFrameWidth,
            widthConstraint,

            loadingSpinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loadingSpinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),

            checkUpdatesButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            checkUpdatesButton.bottomAnchor.constraint(equalTo: footerBar.topAnchor, constant: -14),
            checkUpdatesButton.heightAnchor.constraint(equalToConstant: 36),
        ])
    }

    private func setupFooter() {
        footerBar.isUserInteractionEnabled = false
        footerBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(footerBar)

        footerChapterLabel.font = Theme.Font.meta()
        footerChapterLabel.lineBreakMode = .byTruncatingTail
        footerChapterLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footerChapterLabel.translatesAutoresizingMaskIntoConstraints = false

        footerProgressLabel.font = Theme.Font.tabularMeta(size: 11, weight: .medium)
        footerProgressLabel.textAlignment = .right
        footerProgressLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        footerProgressLabel.setContentHuggingPriority(.required, for: .horizontal)
        footerProgressLabel.translatesAutoresizingMaskIntoConstraints = false

        footerStatusLabel.font = Theme.Font.tabularMeta(size: 11, weight: .medium)
        footerStatusLabel.textAlignment = .right
        footerStatusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        footerStatusLabel.setContentHuggingPriority(.required, for: .horizontal)
        footerStatusLabel.translatesAutoresizingMaskIntoConstraints = false

        let rightStack = UIStackView(arrangedSubviews: [footerProgressLabel, footerStatusLabel])
        rightStack.axis = .horizontal
        rightStack.alignment = .center
        rightStack.spacing = 10
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        footerBar.addSubview(footerChapterLabel)
        footerBar.addSubview(rightStack)

        NSLayoutConstraint.activate([
            footerBar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 22),
            footerBar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -22),
            footerBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -4),
            footerBar.heightAnchor.constraint(equalToConstant: 24),

            footerChapterLabel.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor),
            footerChapterLabel.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor),
            footerChapterLabel.trailingAnchor.constraint(lessThanOrEqualTo: rightStack.leadingAnchor, constant: -10),

            rightStack.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor),
            rightStack.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor),
        ])
    }

    private func setupTopHUD() {
        topHUD.backgroundColor = .clear
        topHUD.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topHUD)

        topHUDGlass.translatesAutoresizingMaskIntoConstraints = false
        topHUD.addSubview(topHUDGlass)

        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        topHUDGlass.contentView.addSubview(row)

        configureTopIcon(backButton, symbol: "chevron.backward", action: #selector(didTapBack))

        topTitleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        topTitleLabel.lineBreakMode = .byTruncatingTail
        topTitleLabel.text = book.title

        configureTopIcon(ttsButton, symbol: "headphones", action: #selector(didTapTTS))
        ttsButton.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(didLongPressTTS(_:))))
        configureTopIcon(bookmarkButton, symbol: "bookmark", action: #selector(didTapBookmark))

        row.addArrangedSubview(backButton)
        row.addArrangedSubview(topTitleLabel)
        row.addArrangedSubview(UIView())
        row.addArrangedSubview(ttsButton)
        row.addArrangedSubview(bookmarkButton)

        // Floating TTS badge when active
        ttsBanner.applyContinuousCorners(16)
        ttsBanner.isHidden = true
        ttsBanner.translatesAutoresizingMaskIntoConstraints = false
        ttsBannerLabel.font = Theme.Font.tabularMeta(size: 12, weight: .semibold)
        ttsBannerLabel.textColor = .white
        ttsBannerLabel.lineBreakMode = .byTruncatingTail
        ttsBannerLabel.text = ""
        ttsBanner.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(didTapTTSBanner)))
        ttsBannerLabel.translatesAutoresizingMaskIntoConstraints = false
        ttsBanner.addSubview(ttsBannerLabel)
        view.addSubview(ttsBanner)

        let topPreferredWidth = topHUD.widthAnchor.constraint(equalTo: view.safeAreaLayoutGuide.widthAnchor, constant: -24)
        topPreferredWidth.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            topHUD.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            topHUD.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            topHUD.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            topHUD.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            topHUD.widthAnchor.constraint(lessThanOrEqualToConstant: 720),
            topPreferredWidth,

            topHUDGlass.topAnchor.constraint(equalTo: topHUD.topAnchor),
            topHUDGlass.leadingAnchor.constraint(equalTo: topHUD.leadingAnchor),
            topHUDGlass.trailingAnchor.constraint(equalTo: topHUD.trailingAnchor),
            topHUDGlass.bottomAnchor.constraint(equalTo: topHUD.bottomAnchor),

            row.topAnchor.constraint(equalTo: topHUDGlass.contentView.topAnchor, constant: 5),
            row.leadingAnchor.constraint(equalTo: topHUDGlass.contentView.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: topHUDGlass.contentView.trailingAnchor, constant: -10),
            row.bottomAnchor.constraint(equalTo: topHUDGlass.contentView.bottomAnchor, constant: -5),
            row.heightAnchor.constraint(equalToConstant: 44),

            ttsBanner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 68),
            ttsBanner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            ttsBanner.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor, constant: -24),
            ttsBannerLabel.topAnchor.constraint(equalTo: ttsBanner.topAnchor, constant: 6),
            ttsBannerLabel.bottomAnchor.constraint(equalTo: ttsBanner.bottomAnchor, constant: -6),
            ttsBannerLabel.leadingAnchor.constraint(equalTo: ttsBanner.leadingAnchor, constant: 14),
            ttsBannerLabel.trailingAnchor.constraint(equalTo: ttsBanner.trailingAnchor, constant: -14),
        ])
    }

    private func setupBottomPanel() {
        bottomPanel.backgroundColor = .clear
        bottomPanel.clipsToBounds = false
        bottomPanel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomPanel)

        bottomPanelGlass.translatesAutoresizingMaskIntoConstraints = false
        bottomPanel.addSubview(bottomPanelGlass)

        let panelStack = UIStackView()
        panelStack.axis = .vertical
        panelStack.spacing = 14
        panelStack.translatesAutoresizingMaskIntoConstraints = false
        bottomPanelGlass.contentView.addSubview(panelStack)

        // Row 1: Chapter progress slider + preview
        sliderPreviewLabel.font = Theme.Font.tabularMeta(size: 12, weight: .medium)
        sliderPreviewLabel.textAlignment = .center

        let sliderRow = UIStackView()
        sliderRow.axis = .horizontal
        sliderRow.alignment = .center
        sliderRow.spacing = 10

        sliderPrevButton.setTitle("上一章", for: .normal)
        sliderPrevButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        sliderPrevButton.addTarget(self, action: #selector(didTapPrevChapter), for: .touchUpInside)

        chapterSlider.minimumTrackTintColor = accentColor
        chapterSlider.addTarget(self, action: #selector(chapterSliderChanged), for: .valueChanged)
        chapterSlider.addTarget(self, action: #selector(chapterSliderEnded), for: [.touchUpInside, .touchUpOutside])

        sliderNextButton.setTitle("下一章", for: .normal)
        sliderNextButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        sliderNextButton.addTarget(self, action: #selector(didTapNextChapter), for: .touchUpInside)

        sliderRow.addArrangedSubview(sliderPrevButton)
        sliderRow.addArrangedSubview(chapterSlider)
        sliderRow.addArrangedSubview(sliderNextButton)

        // Row 1.5: Screen Brightness Slider
        let brightnessRow = UIStackView()
        brightnessRow.axis = .horizontal
        brightnessRow.alignment = .center
        brightnessRow.spacing = 10

        brightnessDimIcon.image = UIImage(
            systemName: "sun.min",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        )
        brightnessDimIcon.contentMode = .scaleAspectFit
        brightnessDimIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            brightnessDimIcon.widthAnchor.constraint(equalToConstant: 18),
            brightnessDimIcon.heightAnchor.constraint(equalToConstant: 18),
        ])

        brightnessSlider.minimumValue = 0
        brightnessSlider.maximumValue = 1
        brightnessSlider.minimumTrackTintColor = accentColor
        brightnessSlider.accessibilityLabel = "屏幕亮度"
        brightnessSlider.addTarget(self, action: #selector(brightnessSliderChanged), for: .valueChanged)

        brightnessBrightIcon.image = UIImage(
            systemName: "sun.max.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        )
        brightnessBrightIcon.contentMode = .scaleAspectFit
        brightnessBrightIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            brightnessBrightIcon.widthAnchor.constraint(equalToConstant: 20),
            brightnessBrightIcon.heightAnchor.constraint(equalToConstant: 20),
        ])

        brightnessRow.addArrangedSubview(brightnessDimIcon)
        brightnessRow.addArrangedSubview(brightnessSlider)
        brightnessRow.addArrangedSubview(brightnessBrightIcon)

        // Row 2: Font size + Paper Theme swatches
        let styleRow = UIStackView()
        styleRow.axis = .horizontal
        styleRow.alignment = .center
        styleRow.spacing = 10

        configureFontStepButton(fontDecreaseButton, title: "A-", action: #selector(didTapFontSmaller))
        fontSizeLabel.font = Theme.Font.tabularMeta(size: 13, weight: .semibold)
        fontSizeLabel.textAlignment = .center
        fontSizeLabel.widthAnchor.constraint(equalToConstant: 42).isActive = true
        configureFontStepButton(fontIncreaseButton, title: "A+", action: #selector(didTapFontLarger))

        let fontGroup = UIStackView(arrangedSubviews: [fontDecreaseButton, fontSizeLabel, fontIncreaseButton])
        fontGroup.axis = .horizontal
        fontGroup.alignment = .center
        fontGroup.spacing = 6

        let swatchesGroup = UIStackView()
        swatchesGroup.axis = .horizontal
        swatchesGroup.alignment = .center
        swatchesGroup.spacing = 10

        for (idx, theme) in ReaderPaperTheme.allCases.enumerated() {
            let swatch = UIButton(type: .system)
            swatch.tag = idx
            swatch.layer.cornerRadius = 18
            swatch.clipsToBounds = true
            swatch.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                swatch.widthAnchor.constraint(equalToConstant: 36),
                swatch.heightAnchor.constraint(equalToConstant: 36),
            ])
            swatch.addTarget(self, action: #selector(didSelectPaperTheme(_:)), for: .touchUpInside)
            swatch.accessibilityLabel = theme.rawValue
            themeSwatchButtons.append(swatch)
            swatchesGroup.addArrangedSubview(swatch)
        }

        styleRow.addArrangedSubview(fontGroup)
        styleRow.addArrangedSubview(UIView())
        styleRow.addArrangedSubview(swatchesGroup)

        // Row 3: TOC / Auto page turn / Custom font
        let actionsRow = UIStackView()
        actionsRow.axis = .horizontal
        actionsRow.distribution = .fillEqually
        actionsRow.spacing = 10

        configureBottomActionButton(tocButton, symbol: "list.bullet", title: "目录", action: #selector(didTapTOC))
        configureBottomActionButton(autoReadButton, symbol: compatSymbol("book.pages", fallback: "book"), title: "自动翻页", action: #selector(didTapCycleAutoRead))
        configureBottomActionButton(customFontButton, symbol: "textformat", title: "字体", action: #selector(didTapCustomFontPicker))

        actionsRow.addArrangedSubview(tocButton)
        actionsRow.addArrangedSubview(autoReadButton)
        actionsRow.addArrangedSubview(customFontButton)

        panelStack.addArrangedSubview(sliderPreviewLabel)
        panelStack.addArrangedSubview(sliderRow)
        panelStack.addArrangedSubview(brightnessRow)
        panelStack.addArrangedSubview(styleRow)
        panelStack.addArrangedSubview(actionsRow)

        let bottomPreferredWidth = bottomPanel.widthAnchor.constraint(equalTo: view.safeAreaLayoutGuide.widthAnchor, constant: -24)
        bottomPreferredWidth.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            bottomPanel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            bottomPanel.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            bottomPanel.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            bottomPanel.widthAnchor.constraint(lessThanOrEqualToConstant: 680),
            bottomPreferredWidth,
            bottomPanel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -10),

            bottomPanelGlass.topAnchor.constraint(equalTo: bottomPanel.topAnchor),
            bottomPanelGlass.leadingAnchor.constraint(equalTo: bottomPanel.leadingAnchor),
            bottomPanelGlass.trailingAnchor.constraint(equalTo: bottomPanel.trailingAnchor),
            bottomPanelGlass.bottomAnchor.constraint(equalTo: bottomPanel.bottomAnchor),

            panelStack.topAnchor.constraint(equalTo: bottomPanelGlass.contentView.topAnchor, constant: 16),
            panelStack.leadingAnchor.constraint(equalTo: bottomPanelGlass.contentView.leadingAnchor, constant: 20),
            panelStack.trailingAnchor.constraint(equalTo: bottomPanelGlass.contentView.trailingAnchor, constant: -20),
            panelStack.bottomAnchor.constraint(equalTo: bottomPanelGlass.contentView.bottomAnchor, constant: -16),
        ])
    }

    private func configureTopIcon(_ button: UIButton, symbol: String, action: Selector) {
        var cfg = UIButton.Configuration.plain()
        cfg.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        )
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)
        button.configuration = cfg
        button.configurationUpdateHandler = { btn in
            btn.animateLiquidPress(btn.isHighlighted)
        }
        button.addTarget(self, action: action, for: .touchUpInside)
        button.enablePadPointerInteraction(style: .highlight)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    private func configureFontStepButton(_ button: UIButton, title: String, action: Selector) {
        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
        cfg.attributedTitle = AttributedString(
            title,
            attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 14, weight: .semibold)])
        )
        button.configuration = cfg
        button.configurationUpdateHandler = { btn in
            btn.animateLiquidPress(btn.isHighlighted)
        }
        button.heightAnchor.constraint(equalToConstant: 38).isActive = true
        button.addTarget(self, action: action, for: .touchUpInside)
        button.enablePadPointerInteraction(style: .highlight)
    }

    private func configureBottomActionButton(_ button: UIButton, symbol: String, title: String, action: Selector) {
        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        )
        cfg.imagePadding = 6
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 8, bottom: 10, trailing: 8)
        cfg.attributedTitle = AttributedString(
            title,
            attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 13, weight: .semibold)])
        )
        button.configuration = cfg
        button.configurationUpdateHandler = { btn in
            btn.animateLiquidPress(btn.isHighlighted)
        }
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        button.addTarget(self, action: action, for: .touchUpInside)
        button.enablePadPointerInteraction(style: .highlight)
    }

    // MARK: - Rendering & Theming

    private func applyPaperTheme() {
        let colors = Theme.readerColors(for: paperTheme)
        let isDarkPaper = paperTheme == .oledInk
        overrideUserInterfaceStyle = isDarkPaper ? .dark : .light
        setNeedsStatusBarAppearanceUpdate()

        // Reading canvas remains strictly solid and clean per StyleKit Solid Reading Card rules.
        view.backgroundColor = colors.background
        footerBar.backgroundColor = colors.background
        loadingSpinner.color = colors.inkDim
        footerChapterLabel.textColor = colors.inkDim
        footerProgressLabel.textColor = colors.inkDim
        footerStatusLabel.textColor = colors.inkDim

        topHUD.backgroundColor = .clear
        topHUDGlass.isImmersiveDark = isDarkPaper
        topTitleLabel.textColor = colors.ink
        backButton.tintColor = colors.ink
        ttsButton.tintColor = isTTSActive ? accentColor : colors.ink
        bookmarkButton.tintColor = bookmarkedChapters.contains(currentChapterIndex) ? accentColor : colors.ink
        ttsBanner.backgroundColor = accentColor

        bottomPanel.backgroundColor = .clear
        bottomPanelGlass.isImmersiveDark = isDarkPaper
        sliderPreviewLabel.textColor = colors.inkDim
        sliderPrevButton.setTitleColor(colors.ink, for: .normal)
        sliderNextButton.setTitleColor(colors.ink, for: .normal)
        chapterSlider.maximumTrackTintColor = colors.inkDim.withAlphaComponent(0.25)
        brightnessDimIcon.tintColor = colors.inkDim
        brightnessBrightIcon.tintColor = colors.inkDim
        brightnessSlider.maximumTrackTintColor = colors.inkDim.withAlphaComponent(0.25)
        fontSizeLabel.textColor = colors.ink

        for btn in [fontDecreaseButton, fontIncreaseButton, tocButton, autoReadButton, customFontButton] {
            var cfg = btn.configuration
            cfg?.baseBackgroundColor = colors.background
            cfg?.baseForegroundColor = colors.ink
            btn.configuration = cfg
        }

        var checkCfg = checkUpdatesButton.configuration
        checkCfg?.baseBackgroundColor = colors.surface
        checkCfg?.baseForegroundColor = accentColor
        checkCfg?.background.strokeColor = accentColor.withAlphaComponent(0.45)
        checkCfg?.background.strokeWidth = 1
        checkUpdatesButton.configuration = checkCfg

        for (idx, theme) in ReaderPaperTheme.allCases.enumerated() where themeSwatchButtons.indices.contains(idx) {
            let swatch = themeSwatchButtons[idx]
            let swatchColors = Theme.readerColors(for: theme)
            let isSelected = theme == paperTheme
            swatch.backgroundColor = swatchColors.background
            swatch.layer.borderWidth = isSelected ? 2.5 : 1.0
            swatch.layer.borderColor = (isSelected ? accentColor : colors.inkDim.withAlphaComponent(0.35)).cgColor
            swatch.tintColor = swatchColors.ink
            swatch.setImage(
                isSelected ? UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)) : nil,
                for: .normal
            )
        }

        refreshControlStates()
        // The page colours are in the laid-out text.
        relayoutKeepingPlace()
    }

    /// Chapter titles for the slider and TOC: the core's episode list, else the catalogue's.
    private var chapterTitles: [String] {
        toc.isEmpty ? chapterData.tocTitles : toc.map(\.title)
    }

    private var chapterCount: Int {
        max(chapterData.totalChapters, chapterTitles.count, 1)
    }

    private var hasPrevChapter: Bool {
        usesCore ? !chapterData.prevItemId.isEmpty : currentChapterIndex > 0
    }

    private var hasNextChapter: Bool {
        usesCore ? !chapterData.nextItemId.isEmpty : currentChapterIndex + 1 < chapterTitles.count
    }

    private var canCheckForNewChapters: Bool {
        usesCore && book.source == .fanqie && !hasNextChapter && chapterData.bookStatus != "已完结"
    }

    /// Shows `chapterData` at the page `target` names, turning to it when `turn` says how.
    private func renderChapter(at target: PageTarget, turn: PageTurn? = nil) {
        footerChapterLabel.text = chapterData.title

        let maxTocIdx = max(1, chapterCount - 1)
        chapterSlider.minimumValue = 0
        chapterSlider.maximumValue = Float(maxTocIdx)
        chapterSlider.value = Float(min(currentChapterIndex, maxTocIdx))
        chapterSlider.isEnabled = !usesCore || !toc.isEmpty
        sliderPreviewLabel.text = "\(chapterData.title)  (\(currentChapterIndex + 1)/\(chapterCount))"

        refreshBookmarkVisual()
        layoutChapter(at: target, turn: turn)
    }

    // MARK: - Pages

    /// The chapter as one text: title, byline and any notice, then the paragraphs, with where each
    /// paragraph starts so progress and TTS can name one.
    private func chapterText() -> (NSAttributedString, [Int]) {
        let colors = Theme.readerColors(for: paperTheme)
        let text = NSMutableAttributedString()
        func append(_ string: String, font: UIFont, color: UIColor, style: NSParagraphStyle) {
            if text.length > 0 { text.append(NSAttributedString(string: "\n")) }
            text.append(NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style]))
        }
        func style(spacingAfter: CGFloat, indent: CGFloat = 0, lineSpacing: CGFloat = 0) -> NSParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = spacingAfter
            style.firstLineHeadIndent = indent
            style.lineSpacing = lineSpacing
            style.lineBreakMode = .byWordWrapping
            return style
        }

        append(chapterData.title, font: .systemFont(ofSize: min(fontSize + 6, 30), weight: .bold), color: colors.ink, style: style(spacingAfter: 6))
        let author = chapterData.author.isEmpty ? book.author : chapterData.author
        let meta = [author, chapterData.wordCount > 0 ? "本章约 \(chapterData.wordCount) 字" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
        if !meta.isEmpty {
            append(meta, font: Theme.Font.meta(), color: colors.inkDim, style: style(spacingAfter: fontSize * 1.1))
        }
        let notice = chapterData.locked && chapterData.notice.isEmpty ? "本章为付费章节，暂时无法阅读" : chapterData.notice
        if !notice.isEmpty {
            append(notice, font: .systemFont(ofSize: 14, weight: .medium), color: accentColor, style: style(spacingAfter: fontSize))
        }

        let bodyFont = CustomFontLibrary.shared.readerBodyFont(size: fontSize)
        let body = style(spacingAfter: fontSize * 0.85, indent: fontSize * 2, lineSpacing: fontSize * 0.65)
        var starts: [Int] = []
        for paragraph in chapterData.locked ? [] : chapterData.paragraphs {
            starts.append(text.length + (text.length > 0 ? 1 : 0))
            append(paragraph, font: bodyFont, color: colors.ink, style: body)
        }
        if !chapterData.locked && !chapterData.paragraphs.isEmpty {
            let footerText = Self.endOfChapterText(
                hasNextChapter: hasNextChapter,
                bookStatus: chapterData.bookStatus,
                supportsUpdateCheck: usesCore && book.source == .fanqie
            )
            let footerStyle = NSMutableParagraphStyle()
            footerStyle.paragraphSpacingBefore = fontSize * 1.4
            footerStyle.paragraphSpacing = fontSize * 0.6
            footerStyle.alignment = .center
            append(footerText, font: Theme.Font.meta(), color: colors.inkDim, style: footerStyle)
        }
        return (text, starts)
    }

    /// Lays the chapter out for the page (or two-page column) size and shows the spread `target` names.
    private func layoutChapter(at target: PageTarget, turn: PageTurn? = nil) {
        let size = pageHost.bounds.size
        guard size.width > 0, size.height > 0 else {
            pendingPageTarget = target
            return
        }
        let metrics = currentSpreadMetrics
        laidOutSize = size
        laidOutTwoPage = metrics.isTwoPage
        let columnSize: CGSize
        if metrics.isTwoPage {
            let colW = max(200, floor((size.width - metrics.gutter) / 2))
            columnSize = CGSize(width: colW, height: size.height)
        } else {
            columnSize = size
        }
        let (text, starts) = chapterText()
        let laidOut = ChapterPages(
            text: text, paragraphStarts: starts, pageSize: columnSize,
            background: Theme.readerColors(for: paperTheme).background
        )
        laidOut.highlight(paragraph: spokenParagraph, color: accentColor.withAlphaComponent(0.16))
        pages = laidOut
        showPage(laidOut.index(for: target), turn: turn)
    }

    private func makeSpreadView(startingAt startIndex: Int, pages: ChapterPages) -> UIView {
        guard isTwoPageSpread else {
            return pages.view(for: startIndex)
        }
        let bounds = pageHost.bounds
        let colors = Theme.readerColors(for: paperTheme)
        let gutter = currentSpreadMetrics.gutter
        let colW = max(200, floor((bounds.width - gutter) / 2))

        let spread = UIView(frame: bounds)
        spread.backgroundColor = colors.background

        let leftView = pages.view(for: startIndex)
        leftView.frame = CGRect(x: 0, y: 0, width: colW, height: bounds.height)
        spread.addSubview(leftView)

        let spineWidth = 1.0 / max(traitCollection.displayScale, 2.0)
        let spineX = round(colW + gutter / 2)
        let spine = UIView(frame: CGRect(x: spineX, y: 8, width: spineWidth, height: max(0, bounds.height - 16)))
        spine.backgroundColor = colors.inkDim.withAlphaComponent(0.18)
        spine.isUserInteractionEnabled = false
        spread.addSubview(spine)

        if startIndex + 1 < pages.count {
            let rightView = pages.view(for: startIndex + 1)
            rightView.frame = CGRect(x: colW + gutter, y: 0, width: colW, height: bounds.height)
            spread.addSubview(rightView)
        }
        return spread
    }

    /// Lays the chapter out again (new font, colours or size) on the page holding the first
    /// character of the one on screen.
    private func relayoutKeepingPlace() {
        guard let pages else {
            layoutChapter(at: pendingPageTarget)
            return
        }
        layoutChapter(at: .character(pages.characterRange(of: pageIndex).location))
    }

    private func showPage(_ index: Int, turn: PageTurn? = nil) {
        cleanupPanPeek()
        guard let pages else { return }
        pageIndex = alignedSpreadStart(for: index, totalPages: pages.count)
        let incoming = makeSpreadView(startingAt: pageIndex, pages: pages)
        let outgoing = pageView
        incoming.frame = pageHost.bounds
        incoming.transform = .identity
        incoming.alpha = 1
        clearPageShadow(incoming)
        pageHost.addSubview(incoming)
        pageView = incoming

        if let turn, let outgoing, outgoing !== incoming {
            // The new page slides in from the side the finger left; the old one goes the other way.
            let distance = turn.vertical ? pageHost.bounds.height : pageHost.bounds.width
            let sign: CGFloat = turn.forward ? 1 : -1
            let shift = { (amount: CGFloat) in
                turn.vertical ? CGAffineTransform(translationX: 0, y: amount) : CGAffineTransform(translationX: amount, y: 0)
            }
            incoming.transform = shift(sign * distance)
            UIView.animate(withDuration: 0.26, delay: 0, options: [.curveEaseOut]) {
                incoming.transform = .identity
                outgoing.transform = shift(-sign * distance * 0.35)
                outgoing.alpha = 0
            } completion: { _ in
                if outgoing !== self.pageView { outgoing.removeFromSuperview() }
                outgoing.transform = .identity
                outgoing.alpha = 1
            }
        } else if outgoing !== incoming {
            outgoing?.removeFromSuperview()
        }

        updateFooterProgressLabel(pagesCount: pages.count)
        fontSizeLabel.text = "\(Int(fontSize))"
        syncCheckUpdatesButton()
        syncAutoTurnTimer()
    }

    private func syncCheckUpdatesButton() {
        let onLastPage = pages.map { pageIndex + spreadPageStep >= $0.count } ?? false
        let visible = canCheckForNewChapters && !isChapterLoading && !isHUDVisible && onLastPage
        checkUpdatesButton.isHidden = !visible
        checkUpdatesButton.isEnabled = !isCheckingUpdates
        var cfg = checkUpdatesButton.configuration
        cfg?.attributedTitle = AttributedString(
            isCheckingUpdates ? "正在检查新章节…" : "检查新章节",
            attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 13, weight: .semibold)])
        )
        checkUpdatesButton.configuration = cfg
    }

    private func updateFooterProgressLabel(pagesCount: Int) {
        if isTwoPageSpread && pageIndex + 1 < pagesCount {
            footerProgressLabel.text = "\(currentChapterIndex + 1)/\(chapterCount)章 · \(pageIndex + 1)-\(pageIndex + 2)/\(pagesCount)页"
        } else {
            footerProgressLabel.text = "\(currentChapterIndex + 1)/\(chapterCount)章 · \(pageIndex + 1)/\(pagesCount)页"
        }
    }

    private func refreshFooterStatus() {
        let timeText = Self.footerClockFormatter.string(from: Date())
        let level = UIDevice.current.batteryLevel
        if level >= 0 {
            let pct = Int(round(level * 100))
            let charging = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
            footerStatusLabel.text = charging ? "\(timeText) · ⚡\(pct)%" : "\(timeText) · \(pct)%"
        } else {
            footerStatusLabel.text = timeText
        }
    }

    private func startClockTimer() {
        stopClockTimer()
        clockTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshFooterStatus()
            }
        }
    }

    private func stopClockTimer() {
        clockTimer?.invalidate()
        clockTimer = nil
    }

    @objc private func handleBatteryDidChange() {
        refreshFooterStatus()
    }

    private func syncIdleTimer() {
        let keepAwake = (autoReadCPM > 0 || isTTSActive) && isViewLoaded && view.window != nil
        UIApplication.shared.isIdleTimerDisabled = keepAwake
    }

    /// One page (or spread) on, or into the next chapter's first page; back lands on the previous chapter's last.
    func turnPage(forward: Bool, vertical: Bool) {
        guard let pages, !isChapterLoading else { return }
        let turn = PageTurn(forward: forward, vertical: vertical)
        let step = spreadPageStep
        if forward {
            if pageIndex + step < pages.count {
                showPage(pageIndex + step, turn: turn)
                saveProgress()
            } else if hasNextChapter {
                transitionToChapter(currentChapterIndex + 1, landing: .first, turn: turn)
            } else if canCheckForNewChapters {
                checkForNewChapters(advanceToNext: true, turn: turn)
            } else {
                ToastPresenter.show(Self.endOfBookToast(bookStatus: chapterData.bookStatus), in: self)
            }
        } else {
            if pageIndex > 0 {
                showPage(max(0, pageIndex - step), turn: turn)
                saveProgress()
            } else if hasPrevChapter {
                transitionToChapter(currentChapterIndex - 1, landing: .last, turn: turn)
            } else {
                ToastPresenter.show("已是第一页", in: self)
            }
        }
    }

    // MARK: - Core chapters

    /// The chapter the reader opened with: where the book was left (an empty item id lets the core
    /// resume, paragraph included) unless another chapter was asked for, which maps through the TOC.
    private func openInitialChapter() {
        guard let repository = store.coreRepository else { return }
        let requested = currentChapterIndex
        let resumes = requested == 0 || requested == max(0, book.episode - 1)
        let shouldRefresh = book.source == .fanqie
        if resumes {
            loadChapter(itemId: "", refresh: shouldRefresh)
        } else {
            isChapterLoading = true
            loadingSpinner.startAnimating()
        }
        let book = book
        tocLoadTask?.cancel()
        tocLoadTask = Task { [weak self] in
            let detail = try? await repository.detail(for: book, refresh: shouldRefresh)
            guard !Task.isCancelled, let self else { return }
            self.toc = detail?.routes.first?.episodes ?? []
            if !resumes {
                let itemId = self.toc.indices.contains(requested) ? self.toc[requested].id : ""
                self.loadChapter(itemId: itemId, refresh: shouldRefresh)
            } else if !self.isChapterLoading {
                if let detail {
                    self.syncCurrentChapterFromDetail(detail)
                }
                // The TOC fills in the chapter count; stay on the page.
                self.renderChapter(at: .character(self.pages.map { $0.characterRange(of: self.pageIndex).location } ?? 0))
            }
        }
    }

    /// Fetches chapter `itemId` ("" for where the book was left, at its paragraph) and shows it at
    /// `landing`, turning to it when `turn` says how.
    private func loadChapter(itemId: String, landing: PageTarget = .first, turn: PageTurn? = nil, refresh: Bool = false) {
        guard let repository = store.coreRepository else { return }
        saveProgress()
        updateCheckTask?.cancel()
        isCheckingUpdates = false
        loadToken += 1
        let token = loadToken
        isChapterLoading = true
        syncCheckUpdatesButton()
        loadingSpinner.startAnimating()
        let bookId = book.id
        let mode = book.source
        Task { [weak self] in
            do {
                let chapter = try await repository.chapter(mode: mode, bookId: bookId, itemId: itemId, refresh: refresh)
                guard let self, token == self.loadToken else { return }
                self.finishLoading()
                self.chapterData = chapter
                self.currentChapterIndex = chapter.chapterIndex
                if self.hasOfficialVoices {
                    self.tts.loadTones(bookId: chapter.bookId.isEmpty ? bookId : chapter.bookId)
                }
                self.renderChapter(at: itemId.isEmpty ? .paragraph(chapter.resumeParagraph) : landing, turn: turn)
                self.saveProgress()
                if self.continueTTSAfterLoad {
                    self.continueTTSAfterLoad = false
                    self.startTTS(fromParagraph: 0)
                }
            } catch {
                guard let self, token == self.loadToken else { return }
                self.finishLoading()
                self.continueTTSAfterLoad = false
                self.syncTTSUI()
                ToastPresenter.show("章节加载失败：\(PlaybackEngine.message(for: error))", in: self)
            }
        }
    }

    /// Refreshes the open chapter against upstream (`refresh=1`) to pick up newly published chapters (#1319).
    func checkForNewChapters(advanceToNext: Bool, turn: PageTurn? = nil, stopTTS: Bool = true) {
        guard let repository = store.coreRepository, !isCheckingUpdates, !isChapterLoading else { return }
        let expectedToken = loadToken
        let currentItemId = chapterData.itemId
        let bookId = chapterData.bookId.isEmpty ? book.id : chapterData.bookId
        let mode = book.source
        isCheckingUpdates = true
        syncCheckUpdatesButton()
        updateCheckTask?.cancel()
        updateCheckTask = Task { [weak self] in
            do {
                let fresh = try await repository.chapter(mode: mode, bookId: bookId, itemId: currentItemId, refresh: true)
                guard !Task.isCancelled, let self,
                      self.loadToken == expectedToken,
                      self.chapterData.itemId == currentItemId else { return }
                self.isCheckingUpdates = false
                if !fresh.nextItemId.isEmpty {
                    self.chapterData = fresh
                    self.currentChapterIndex = fresh.chapterIndex
                    self.refreshTOCInBackground()
                    if advanceToNext {
                        if stopTTS && self.isTTSActive {
                            self.setTTSActive(false)
                        } else if !stopTTS && self.isTTSActive {
                            self.continueTTSAfterLoad = true
                            self.syncTTSUI()
                        }
                        ToastPresenter.show("发现新章节，正在加载下一章", in: self)
                        self.loadChapter(itemId: fresh.nextItemId, landing: .first, turn: turn)
                    } else {
                        self.renderChapter(at: .character(self.pages.map { $0.characterRange(of: self.pageIndex).location } ?? 0))
                        ToastPresenter.show("发现新章节，共 \(fresh.totalChapters) 章", in: self)
                    }
                } else {
                    if fresh.bookStatus != self.chapterData.bookStatus || fresh.totalChapters != self.chapterData.totalChapters {
                        self.chapterData = fresh
                        self.renderChapter(at: .character(self.pages.map { $0.characterRange(of: self.pageIndex).location } ?? 0))
                    } else {
                        self.syncCheckUpdatesButton()
                    }
                    if !stopTTS && self.isTTSActive {
                        self.setTTSActive(false)
                    }
                    ToastPresenter.show(Self.endOfBookToast(bookStatus: fresh.bookStatus), in: self)
                }
            } catch {
                guard !Task.isCancelled, let self, self.loadToken == expectedToken else { return }
                self.isCheckingUpdates = false
                self.syncCheckUpdatesButton()
                if !stopTTS && self.isTTSActive {
                    self.setTTSActive(false)
                }
                ToastPresenter.show("检查新章节失败：\(PlaybackEngine.message(for: error))", in: self)
            }
        }
    }

    private func refreshTOCInBackground() {
        guard let repository = store.coreRepository else { return }
        let book = book
        tocLoadTask?.cancel()
        tocLoadTask = Task { [weak self] in
            guard let detail = try? await repository.detail(for: book, refresh: true),
                  !Task.isCancelled,
                  let self else { return }
            let episodes = detail.routes.first?.episodes ?? []
            if !episodes.isEmpty {
                self.toc = episodes
            }
        }
    }

    /// Re-fetches the book catalog with `refresh=1`, updates `toc` and the current chapter's
    /// `nextItemId`/`totalChapters`/`bookStatus`, and returns the delta for the TOC sheet (#1319).
    func refreshTOC() async throws -> TOCRefreshResult {
        guard let repository = store.coreRepository else {
            return TOCRefreshResult(titles: chapterTitles, currentIndex: currentChapterIndex, addedCount: 0)
        }
        let previousCount = toc.isEmpty ? chapterData.totalChapters : toc.count
        let detail = try await repository.detail(for: book, refresh: true)
        let episodes = detail.routes.first?.episodes ?? []
        if !episodes.isEmpty {
            toc = episodes
            syncCurrentChapterFromDetail(detail)
            if !isChapterLoading {
                let anchor = pages.map { $0.characterRange(of: pageIndex).location } ?? 0
                renderChapter(at: .character(anchor))
            }
        }
        let added = max(0, episodes.count - previousCount)
        return TOCRefreshResult(titles: chapterTitles, currentIndex: currentChapterIndex, addedCount: added)
    }

    private func syncCurrentChapterFromDetail(_ detail: MediaDetailData) {
        let episodes = detail.routes.first?.episodes ?? []
        guard !episodes.isEmpty else { return }
        let idx: Int
        if !chapterData.itemId.isEmpty, let found = episodes.firstIndex(where: { $0.id == chapterData.itemId }) {
            idx = found
        } else if episodes.indices.contains(currentChapterIndex) {
            idx = currentChapterIndex
        } else {
            return
        }
        let prevId = idx > 0 ? episodes[idx - 1].id : ""
        let nextId = idx + 1 < episodes.count ? episodes[idx + 1].id : ""
        let status: String
        if detail.tags.contains("已完结") {
            status = "已完结"
        } else if detail.tags.contains("连载中") {
            status = "连载中"
        } else {
            status = chapterData.bookStatus
        }
        chapterData = ReadChapterData(
            bookId: chapterData.bookId,
            bookTitle: chapterData.bookTitle,
            author: chapterData.author,
            chapterIndex: idx,
            totalChapters: episodes.count,
            title: chapterData.title,
            wordCount: chapterData.wordCount,
            paragraphs: chapterData.paragraphs,
            tocTitles: episodes.map(\.title),
            itemId: chapterData.itemId.isEmpty ? episodes[idx].id : chapterData.itemId,
            prevItemId: prevId,
            nextItemId: nextId,
            resumeParagraph: chapterData.resumeParagraph,
            locked: chapterData.locked,
            notice: chapterData.notice,
            images: chapterData.images,
            bookStatus: status
        )
        currentChapterIndex = idx
    }

    private func finishLoading() {
        isChapterLoading = false
        loadingSpinner.stopAnimating()
        syncCheckUpdatesButton()
    }

    /// The paragraph the page on screen starts in.
    private var visibleParagraph: Int {
        guard let pages else { return 0 }
        return pages.paragraph(containing: pages.characterRange(of: pageIndex).location)
    }

    private func saveProgress() {
        guard let client = store.coreClient, !chapterData.itemId.isEmpty, !isChapterLoading else { return }
        let progress = CoreReadProgress(
            bookId: chapterData.bookId.isEmpty ? book.id : chapterData.bookId,
            itemId: chapterData.itemId,
            paragraph: spokenParagraph ?? visibleParagraph
        )
        Task { [mode = book.source] in try? await client.saveReadProgress(mode: mode, progress) }
    }

    // MARK: - TTS

    /// Marks the paragraph being read and turns to its spread when it starts on another.
    private func highlightSpokenParagraph(_ index: Int) {
        spokenParagraph = index
        renderParagraphHighlight()
        guard let pages else { return }
        let page = pages.index(for: .paragraph(index))
        let targetSpread = alignedSpreadStart(for: page, totalPages: pages.count)
        if targetSpread != pageIndex {
            showPage(targetSpread, turn: PageTurn(forward: targetSpread > pageIndex, vertical: false))
        }
    }

    private func renderParagraphHighlight() {
        pages?.highlight(paragraph: spokenParagraph, color: accentColor.withAlphaComponent(0.16))
    }

    private func ttsFinishedChapter() {
        spokenParagraph = nil
        renderParagraphHighlight()
        guard hasNextChapter else {
            if canCheckForNewChapters {
                checkForNewChapters(advanceToNext: true, stopTTS: false)
                return
            }
            setTTSActive(false)
            ToastPresenter.show(Self.endOfBookToast(bookStatus: chapterData.bookStatus), in: self)
            return
        }
        let turn = PageTurn(forward: true, vertical: false)
        if usesCore {
            continueTTSAfterLoad = true
            syncTTSUI()
            loadChapter(itemId: chapterData.nextItemId, turn: turn)
        } else {
            transitionToChapter(currentChapterIndex + 1, turn: turn)
            startTTS(fromParagraph: 0)
        }
    }

    private func startTTS(fromParagraph paragraph: Int) {
        let bookId = chapterData.bookId.isEmpty ? book.id : chapterData.bookId
        tts.start(
            bookId: bookId,
            itemId: chapterData.itemId,
            paragraphs: chapterData.paragraphs,
            fromParagraph: paragraph
        )
    }

    private func setTTSActive(_ active: Bool) {
        isTTSActive = active
        if active {
            startTTS(fromParagraph: visibleParagraph)
        } else {
            continueTTSAfterLoad = false
            tts.stop()
            spokenParagraph = nil
            renderParagraphHighlight()
        }
        syncIdleTimer()
        syncTTSUI()
    }

    private func syncTTSUI() {
        let active = tts.isActive || continueTTSAfterLoad
        isTTSActive = active
        ttsBanner.isHidden = !active
        ttsButton.tintColor = active ? accentColor : Theme.readerColors(for: paperTheme).ink
        let text = tts.bannerText
        if !text.isEmpty {
            ttsBannerLabel.text = text
        } else if continueTTSAfterLoad {
            ttsBannerLabel.text = "♪ 正在加载下一章…"
        }
    }

    private func refreshControlStates() {
        let colors = Theme.readerColors(for: paperTheme)
        fontSizeLabel.text = "\(Int(fontSize))"

        let autoTitle: String
        switch autoReadCPM {
        case 180: autoTitle = "自动翻页 · 慢"
        case 260: autoTitle = "自动翻页 · 中"
        case 380: autoTitle = "自动翻页 · 快"
        default: autoTitle = "自动翻页"
        }
        var autoCfg = autoReadButton.configuration
        autoCfg?.attributedTitle = AttributedString(
            autoTitle,
            attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 13, weight: .semibold)])
        )
        autoCfg?.baseForegroundColor = autoReadCPM > 0 ? accentColor : colors.ink
        autoReadButton.configuration = autoCfg
    }

    private func refreshBookmarkVisual() {
        let marked = bookmarkedChapters.contains(currentChapterIndex)
        var cfg = bookmarkButton.configuration
        cfg?.image = UIImage(
            systemName: marked ? "bookmark.fill" : "bookmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        )
        bookmarkButton.configuration = cfg
        bookmarkButton.tintColor = marked ? accentColor : Theme.readerColors(for: paperTheme).ink
    }

    private func setHUDVisible(_ visible: Bool, animated: Bool) {
        isHUDVisible = visible
        if visible {
            brightnessSlider.value = Float(activeScreen.brightness)
        }
        let apply = {
            self.topHUD.alpha = visible ? 1 : 0
            self.topHUD.transform = (visible || UIAccessibility.isReduceMotionEnabled)
                ? .identity
                : CGAffineTransform(translationX: 0, y: -14).scaledBy(x: 0.98, y: 0.98)
            self.bottomPanel.alpha = visible ? 1 : 0
            self.bottomPanel.transform = (visible || UIAccessibility.isReduceMotionEnabled)
                ? .identity
                : CGAffineTransform(translationX: 0, y: 20).scaledBy(x: 0.98, y: 0.98)
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(
                withDuration: Theme.LiquidGlass.Motion.releaseDuration,
                delay: 0,
                usingSpringWithDamping: visible ? Theme.LiquidGlass.Motion.releaseDamping : 0.86,
                initialSpringVelocity: visible ? Theme.LiquidGlass.Motion.releaseVelocity : 0.2,
                options: [.allowUserInteraction, .beginFromCurrentState],
                animations: apply
            )
        } else if animated {
            UIView.animate(withDuration: 0.16, delay: 0, options: [.beginFromCurrentState], animations: apply)
        } else {
            apply()
        }
        topHUD.isUserInteractionEnabled = visible
        bottomPanel.isUserInteractionEnabled = visible
        syncCheckUpdatesButton()
        syncAutoTurnTimer()
    }

    private func transitionToChapter(_ index: Int, landing: PageTarget = .first, turn: PageTurn? = nil) {
        let clamped = min(max(0, index), chapterCount - 1)
        guard clamped != currentChapterIndex else { return }
        if usesCore {
            let itemId: String
            if clamped == currentChapterIndex + 1, hasNextChapter {
                itemId = chapterData.nextItemId
            } else if clamped == currentChapterIndex - 1, hasPrevChapter {
                itemId = chapterData.prevItemId
            } else if toc.indices.contains(clamped) {
                itemId = toc[clamped].id
            } else {
                return
            }
            if isTTSActive { setTTSActive(false) }
            loadChapter(itemId: itemId, landing: landing, turn: turn)
            return
        }
        currentChapterIndex = clamped
        chapterData = store.repository.chapter(for: book, chapterIndex: clamped)
        renderChapter(at: landing, turn: turn)
    }

    // MARK: - Auto page turn

    /// Turns the page after the time its text takes at the chosen pace (at least four seconds).
    private func syncAutoTurnTimer() {
        stopAutoTurnTimer()
        syncIdleTimer()
        guard autoReadCPM > 0, !isHUDVisible, !isChapterLoading, let pages else { return }
        var characters = Double(pages.characterRange(of: pageIndex).length)
        if isTwoPageSpread && pageIndex + 1 < pages.count {
            characters += Double(pages.characterRange(of: pageIndex + 1).length)
        }
        let seconds = max(4, characters / (Double(autoReadCPM) / 60))
        autoTurnTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.autoTurnPage()
            }
        }
    }

    private func stopAutoTurnTimer() {
        autoTurnTimer?.invalidate()
        autoTurnTimer = nil
    }

    private func autoTurnPage() {
        guard let pages else { return }
        if pageIndex + spreadPageStep < pages.count || hasNextChapter {
            turnPage(forward: true, vertical: false)
        } else {
            store.settings.readerAutoScrollWPM = 0
            refreshControlStates()
            syncIdleTimer()
            let suffix = chapterData.bookStatus == "已完结" ? "全书完，自动翻页已关闭" : "已读到最新章节，自动翻页已关闭"
            ToastPresenter.show(suffix, in: self)
        }
    }

    // MARK: - Actions

    /// The outer thirds turn the page; the middle, or any tap while the menus show, toggles them.
    @objc private func handleCanvasTap(_ gesture: UITapGestureRecognizer) {
        let x = gesture.location(in: view).x
        let width = max(view.bounds.width, 1)
        if !isHUDVisible && x < width * 0.3 {
            turnPage(forward: false, vertical: false)
        } else if !isHUDVisible && x > width * 0.7 {
            turnPage(forward: true, vertical: false)
        } else {
            setHUDVisible(!isHUDVisible, animated: true)
        }
    }

    /// Vertical swipe turns the page; horizontal drag is handled by the interactive pan recognizer.
    @objc private func handleSwipe(_ gesture: UISwipeGestureRecognizer) {
        if isHUDVisible {
            setHUDVisible(false, animated: true)
            return
        }
        switch gesture.direction {
        case .up: turnPage(forward: true, vertical: true)
        case .down: turnPage(forward: false, vertical: true)
        default: break
        }
    }

    private func applyPageShadow(_ page: UIView) {
        page.layer.shadowColor = UIColor.black.cgColor
        page.layer.shadowOpacity = 0.22
        page.layer.shadowRadius = 10
        page.layer.shadowOffset = CGSize(width: 4, height: 0)
    }

    private func clearPageShadow(_ page: UIView?) {
        page?.layer.shadowOpacity = 0
    }

    private func cleanupPanPeek() {
        if let peek = panPeekView {
            clearPageShadow(peek)
            if peek !== pageView {
                peek.removeFromSuperview()
            }
            peek.transform = .identity
        }
        panPeekView = nil
        panDirection = 0
        panPeekIsCrossChapter = false
        panPeekIsUpdateCheck = false
    }

    private func makeChapterEdgePreview(text: String) -> UIView {
        let colors = Theme.readerColors(for: paperTheme)
        let container = UIView(frame: pageHost.bounds)
        container.backgroundColor = colors.background
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = colors.inkDim
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        return container
    }

    @objc private func handleHorizontalPan(_ gesture: UIPanGestureRecognizer) {
        let width = max(pageHost.bounds.width, 1)
        switch gesture.state {
        case .began:
            if isHUDVisible {
                panCancelledForHUD = true
                setHUDVisible(false, animated: true)
                return
            }
            panCancelledForHUD = false
            cleanupPanPeek()

        case .changed:
            guard !panCancelledForHUD, let current = pageView, let pages, !isChapterLoading else { return }
            let tx = gesture.translation(in: pageHost).x
            let desiredDir = tx < 0 ? 1 : (tx > 0 ? -1 : 0)

            if desiredDir != 0, desiredDir != panDirection {
                cleanupPanPeek()
                current.transform = .identity
                clearPageShadow(current)
                panDirection = desiredDir
                panPeekIsCrossChapter = false
                panPeekIsUpdateCheck = false

                let step = spreadPageStep
                if desiredDir == 1 {
                    if pageIndex + step < pages.count {
                        let nextView = makeSpreadView(startingAt: pageIndex + step, pages: pages)
                        nextView.frame = pageHost.bounds
                        nextView.transform = .identity
                        nextView.alpha = 1
                        clearPageShadow(nextView)
                        pageHost.insertSubview(nextView, belowSubview: current)
                        panPeekView = nextView
                    } else if hasNextChapter {
                        let preview = makeChapterEdgePreview(text: "松开进入下一章")
                        pageHost.insertSubview(preview, belowSubview: current)
                        panPeekView = preview
                        panPeekIsCrossChapter = true
                    } else if canCheckForNewChapters {
                        let preview = makeChapterEdgePreview(text: "松开检查新章节")
                        pageHost.insertSubview(preview, belowSubview: current)
                        panPeekView = preview
                        panPeekIsUpdateCheck = true
                    }
                } else {
                    if pageIndex > 0 {
                        let prevView = makeSpreadView(startingAt: max(0, pageIndex - step), pages: pages)
                        prevView.frame = pageHost.bounds
                        prevView.alpha = 1
                        prevView.transform = CGAffineTransform(translationX: -width, y: 0)
                        pageHost.insertSubview(prevView, aboveSubview: current)
                        panPeekView = prevView
                    } else if hasPrevChapter {
                        let preview = makeChapterEdgePreview(text: "松开返回上一章")
                        preview.transform = CGAffineTransform(translationX: -width, y: 0)
                        pageHost.insertSubview(preview, aboveSubview: current)
                        panPeekView = preview
                        panPeekIsCrossChapter = true
                    }
                }
            }

            if panDirection == 1 {
                if let peek = panPeekView {
                    let clamped = max(-width, min(0, tx))
                    current.transform = CGAffineTransform(translationX: clamped, y: 0)
                    applyPageShadow(current)
                    peek.transform = CGAffineTransform(translationX: (width + clamped) * 0.10, y: 0)
                } else {
                    clearPageShadow(current)
                    current.transform = CGAffineTransform(translationX: tx * 0.22, y: 0)
                }
            } else if panDirection == -1 {
                if let peek = panPeekView {
                    let clamped = min(width, max(0, tx))
                    peek.transform = CGAffineTransform(translationX: -width + clamped, y: 0)
                    applyPageShadow(peek)
                    current.transform = CGAffineTransform(translationX: clamped * 0.10, y: 0)
                } else {
                    clearPageShadow(current)
                    current.transform = CGAffineTransform(translationX: tx * 0.22, y: 0)
                }
            }

        case .ended, .cancelled, .failed:
            guard !panCancelledForHUD else {
                panCancelledForHUD = false
                return
            }
            guard let current = pageView, let pages else {
                cleanupPanPeek()
                return
            }
            let tx = gesture.translation(in: pageHost).x
            let vx = gesture.velocity(in: pageHost).x
            let isValidEnd = gesture.state == .ended
            let dir = panDirection
            let peek = panPeekView
            let isCrossChapter = panPeekIsCrossChapter
            let isUpdateCheck = panPeekIsUpdateCheck

            let commitForward = isValidEnd && dir == 1 && peek != nil && (-tx > width * 0.25 || vx < -350)
            let commitBackward = isValidEnd && dir == -1 && peek != nil && (tx > width * 0.25 || vx > 350)

            panPeekView = nil
            panDirection = 0
            panPeekIsCrossChapter = false
            panPeekIsUpdateCheck = false

            if commitForward && isUpdateCheck {
                UIView.animate(
                    withDuration: 0.24,
                    delay: 0,
                    usingSpringWithDamping: 0.88,
                    initialSpringVelocity: 0.4,
                    options: [.curveEaseOut, .allowUserInteraction]
                ) {
                    current.transform = .identity
                    peek?.transform = .identity
                } completion: { [weak self] _ in
                    guard let self else { return }
                    self.clearPageShadow(current)
                    self.clearPageShadow(peek)
                    peek?.removeFromSuperview()
                    self.checkForNewChapters(advanceToNext: true, turn: PageTurn(forward: true, vertical: false))
                }
            } else if commitForward || commitBackward {
                if isCrossChapter {
                    UIView.animate(withDuration: 0.20, delay: 0, options: [.curveEaseOut]) {
                        if commitForward {
                            current.transform = CGAffineTransform(translationX: -width, y: 0)
                            peek?.transform = .identity
                        } else {
                            peek?.transform = .identity
                            current.transform = CGAffineTransform(translationX: width * 0.12, y: 0)
                        }
                    } completion: { [weak self] _ in
                        guard let self else { return }
                        self.clearPageShadow(current)
                        self.clearPageShadow(peek)
                        peek?.removeFromSuperview()
                        current.transform = .identity
                        let nextChapter = self.currentChapterIndex + (commitForward ? 1 : -1)
                        self.transitionToChapter(nextChapter, landing: commitForward ? .first : .last, turn: nil)
                    }
                } else if let incoming = peek {
                    let step = spreadPageStep
                    let targetIndex = commitForward ? (pageIndex + step) : max(0, pageIndex - step)
                    UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut]) {
                        if commitForward {
                            current.transform = CGAffineTransform(translationX: -width, y: 0)
                            incoming.transform = .identity
                        } else {
                            incoming.transform = .identity
                            current.transform = CGAffineTransform(translationX: width * 0.12, y: 0)
                        }
                    } completion: { [weak self] _ in
                        guard let self else { return }
                        self.clearPageShadow(current)
                        self.clearPageShadow(incoming)
                        if current !== incoming {
                            current.removeFromSuperview()
                        }
                        current.transform = .identity
                        incoming.transform = .identity
                        self.pageView = incoming
                        self.pageIndex = self.alignedSpreadStart(for: targetIndex, totalPages: pages.count)
                        self.updateFooterProgressLabel(pagesCount: pages.count)
                        self.syncCheckUpdatesButton()
                        self.saveProgress()
                        self.syncAutoTurnTimer()
                    }
                }
            } else {
                UIView.animate(
                    withDuration: 0.28,
                    delay: 0,
                    usingSpringWithDamping: 0.88,
                    initialSpringVelocity: 0.4,
                    options: [.curveEaseOut, .allowUserInteraction]
                ) {
                    current.transform = .identity
                    if dir == -1 {
                        peek?.transform = CGAffineTransform(translationX: -width, y: 0)
                    } else {
                        peek?.transform = .identity
                    }
                } completion: { [weak self] _ in
                    self?.clearPageShadow(current)
                    self?.clearPageShadow(peek)
                    if peek !== self?.pageView {
                        peek?.removeFromSuperview()
                    }
                    peek?.transform = .identity
                }
                if isValidEnd && peek == nil {
                    if dir == 1 && -tx > width * 0.18 {
                        ToastPresenter.show(Self.endOfBookToast(bookStatus: chapterData.bookStatus), in: self)
                    } else if dir == -1 && tx > width * 0.18 {
                        ToastPresenter.show("已是第一页", in: self)
                    }
                }
            }

        default:
            break
        }
    }

    @objc private func handleNextPageKey() {
        if isHUDVisible { setHUDVisible(false, animated: true) }
        turnPage(forward: true, vertical: false)
    }

    @objc private func handlePrevPageKey() {
        if isHUDVisible { setHUDVisible(false, animated: true) }
        turnPage(forward: false, vertical: false)
    }

    @objc private func handleToggleHUDKey() {
        setHUDVisible(!isHUDVisible, animated: true)
    }

    @objc private func handleEscapeKey() {
        if isHUDVisible {
            setHUDVisible(false, animated: true)
        } else {
            didTapBack()
        }
    }

    @objc private func handleTrackpadScroll(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .changed || gesture.state == .ended else { return }
        guard !isHUDVisible, !isChapterLoading else { return }
        let now = CACurrentMediaTime()
        guard now - lastTrackpadPageTurnAt >= 0.34 else { return }
        let translation = gesture.translation(in: view)
        let dominantX = abs(translation.x) >= abs(translation.y)
        let delta = dominantX ? translation.x : translation.y
        guard abs(delta) >= 28 else { return }
        lastTrackpadPageTurnAt = now
        gesture.setTranslation(.zero, in: view)
        let forward = delta < 0
        turnPage(forward: forward, vertical: !dominantX)
    }

    @objc private func brightnessSliderChanged() {
        activeScreen.brightness = CGFloat(brightnessSlider.value)
    }

    @objc private func didTapBack() {
        stopAutoTurnTimer()
        dismiss(animated: true)
    }

    @objc private func didTapTTSBanner() {
        presentTTSMenu(sourceView: ttsBanner)
    }

    @objc private func didLongPressTTS(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        presentTTSMenu(sourceView: ttsButton)
    }

    @objc private func didTapTTS() {
        if tts.isActive, tts.isPaused {
            tts.resume()
            ToastPresenter.show("继续朗读", in: self)
            return
        }
        guard isTTSActive || !chapterData.paragraphs.isEmpty else {
            ToastPresenter.show("本章没有可朗读的正文", in: self)
            return
        }
        let willStart = !isTTSActive
        setTTSActive(willStart)
        ToastPresenter.show(willStart ? "已开启听书朗读" : "已停止听书朗读", in: self)
    }

    private func presentTTSMenu(sourceView: UIView) {
        if hasOfficialVoices, tts.tones.isEmpty {
            let bookId = chapterData.bookId.isEmpty ? book.id : chapterData.bookId
            tts.loadTones(bookId: bookId)
        }
        let summary = tts.bannerText.isEmpty
            ? "当前音色：\(tts.activeToneLabel) · \(FanqieAudioPlayer.formatSpeed(tts.speed))"
            : tts.bannerText
        let sheet = UIAlertController(title: "\(book.source.shortLabel)听书", message: summary, preferredStyle: .actionSheet)

        if tts.isActive {
            let toggleTitle = tts.isPaused ? "继续朗读" : "暂停朗读"
            sheet.addAction(UIAlertAction(title: toggleTitle, style: .default) { [weak self] _ in
                guard let self else { return }
                if self.tts.isPaused { self.tts.resume() } else { self.tts.pause() }
            })
            sheet.addAction(UIAlertAction(title: "上一段", style: .default) { [weak self] _ in
                self?.tts.stepParagraph(-1)
            })
            sheet.addAction(UIAlertAction(title: "下一段", style: .default) { [weak self] _ in
                self?.tts.stepParagraph(1)
            })
        } else if !chapterData.paragraphs.isEmpty {
            sheet.addAction(UIAlertAction(title: "开始朗读", style: .default) { [weak self] _ in
                self?.setTTSActive(true)
            })
        }

        if hasOfficialVoices {
            let toneLabel = tts.provider == .official ? tts.activeToneLabel : "系统离线语音"
            sheet.addAction(UIAlertAction(title: "官方音色 · \(toneLabel)", style: .default) { [weak self] _ in
                self?.presentTTSTonePicker(sourceView: sourceView)
            })

            let streamMark = tts.preferStreamTTS ? "✓ " : ""
            sheet.addAction(UIAlertAction(title: "\(streamMark)逐句流式合成（需登录）", style: .default) { [weak self] _ in
                guard let self else { return }
                let next = !self.tts.preferStreamTTS
                self.tts.setPreferStreamTTS(next)
                ToastPresenter.show(next ? "已开启逐句流式合成" : "已切换为整章官方朗读", in: self)
            })

            let switchTitle = tts.provider == .official ? "切换为系统离线语音" : "切换为官方智能朗读"
            sheet.addAction(UIAlertAction(title: switchTitle, style: .default) { [weak self] _ in
                guard let self else { return }
                let next: FanqieTTSProvider = self.tts.provider == .official ? .system : .official
                self.tts.setProvider(next)
                ToastPresenter.show(next == .official ? "已切换为官方智能朗读" : "已切换为系统离线语音", in: self)
            })
        }

        sheet.addAction(UIAlertAction(title: "语速 · \(FanqieAudioPlayer.formatSpeed(tts.speed))", style: .default) { [weak self] _ in
            self?.presentTTSSpeedPicker(sourceView: sourceView)
        })

        if isTTSActive {
            sheet.addAction(UIAlertAction(title: "停止朗读", style: .destructive) { [weak self] _ in
                guard let self else { return }
                self.setTTSActive(false)
                ToastPresenter.show("已停止听书朗读", in: self)
            })
        }

        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        configurePopover(sheet, sourceView: sourceView)
        present(sheet, animated: true)
    }

    private func presentTTSTonePicker(sourceView: UIView) {
        let sheet = UIAlertController(title: "选择官方音色", message: nil, preferredStyle: .actionSheet)
        for tone in tts.availableTones {
            let isCurrent = tts.provider == .official && tone.id == tts.toneId
            let mark = isCurrent ? "✓ " : ""
            let badge = tone.badge.isEmpty ? "" : " · \(tone.badge)"
            sheet.addAction(UIAlertAction(title: "\(mark)\(tone.displayLabel)\(badge)", style: .default) { [weak self] _ in
                guard let self else { return }
                self.tts.selectTone(tone.id)
                ToastPresenter.show("已选择音色：\(tone.displayLabel)", in: self)
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        configurePopover(sheet, sourceView: sourceView)
        present(sheet, animated: true)
    }

    private func presentTTSSpeedPicker(sourceView: UIView) {
        let sheet = UIAlertController(title: "朗读语速", message: nil, preferredStyle: .actionSheet)
        for preset in FanqieAudioPlayer.speedPresets {
            let isCurrent = abs(tts.speed - preset) < 0.01
            let title = "\(isCurrent ? "✓ " : "")\(FanqieAudioPlayer.formatSpeed(preset))"
            sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                self?.tts.setSpeed(preset)
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        configurePopover(sheet, sourceView: sourceView)
        present(sheet, animated: true)
    }

    private func configurePopover(_ controller: UIAlertController, sourceView: UIView) {
        if let popover = controller.popoverPresentationController {
            popover.sourceView = sourceView
            popover.sourceRect = sourceView.bounds
        }
    }

    @objc private func didTapBookmark() {
        if bookmarkedChapters.contains(currentChapterIndex) {
            bookmarkedChapters.remove(currentChapterIndex)
            ToastPresenter.show("已移除本章书签", in: self)
        } else {
            bookmarkedChapters.insert(currentChapterIndex)
            if !store.isCollected(book) {
                _ = store.toggleCollection(book)
            }
            ToastPresenter.show("已添加书签 · 第 \(currentChapterIndex + 1) 章", in: self)
        }
        refreshBookmarkVisual()
    }

    @objc private func didTapPrevChapter() {
        guard hasPrevChapter else {
            ToastPresenter.show("已是第一章", in: self)
            return
        }
        transitionToChapter(currentChapterIndex - 1, turn: PageTurn(forward: false, vertical: false))
    }

    @objc private func didTapCheckUpdates() {
        checkForNewChapters(advanceToNext: true, turn: PageTurn(forward: true, vertical: false))
    }

    @objc private func didTapNextChapter() {
        if hasNextChapter {
            transitionToChapter(currentChapterIndex + 1, turn: PageTurn(forward: true, vertical: false))
        } else if canCheckForNewChapters {
            checkForNewChapters(advanceToNext: true, turn: PageTurn(forward: true, vertical: false))
        } else {
            ToastPresenter.show(Self.endOfBookToast(bookStatus: chapterData.bookStatus), in: self)
        }
    }

    @objc private func chapterSliderChanged() {
        let idx = Int(round(chapterSlider.value))
        let titles = chapterTitles
        if titles.indices.contains(idx) {
            sliderPreviewLabel.text = "\(titles[idx])  (\(idx + 1)/\(titles.count))"
        }
    }

    @objc private func chapterSliderEnded() {
        let idx = Int(round(chapterSlider.value))
        transitionToChapter(idx)
    }

    @objc private func didTapFontSmaller() {
        store.settings.readerFontSize = max(14, fontSize - 2)
        refreshControlStates()
        relayoutKeepingPlace()
    }

    @objc private func didTapFontLarger() {
        store.settings.readerFontSize = min(28, fontSize + 2)
        refreshControlStates()
        relayoutKeepingPlace()
    }

    @objc private func didSelectPaperTheme(_ sender: UIButton) {
        let all = ReaderPaperTheme.allCases
        guard all.indices.contains(sender.tag) else { return }
        store.settings.readerPaperTheme = all[sender.tag]
        applyPaperTheme()
    }

    @objc private func didTapTOC() {
        let onRefresh: (() async throws -> TOCRefreshResult)? = usesCore ? { [weak self] in
            guard let self else {
                return TOCRefreshResult(titles: [], currentIndex: 0, addedCount: 0)
            }
            return try await self.refreshTOC()
        } : nil
        let tocVC = ReaderTOCViewController(
            bookTitle: book.title,
            titles: chapterTitles,
            currentIndex: currentChapterIndex,
            paperTheme: paperTheme,
            accent: accentColor,
            onRefresh: onRefresh
        ) { [weak self] selectedIdx in
            self?.transitionToChapter(selectedIdx)
            self?.setHUDVisible(false, animated: true)
        }
        let nav = UINavigationController(rootViewController: tocVC)
        if traitCollection.userInterfaceIdiom == .pad {
            nav.modalPresentationStyle = .formSheet
            nav.preferredContentSize = CGSize(width: 500, height: 680)
        }
        if let sheet = nav.sheetPresentationController {
            sheet.applyCompatCustomDetent(identifier: "novelTOCSheet", fraction: 0.72)
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = Theme.Radius.sheet
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
        }
        present(nav, animated: true)
    }

    @objc private func didTapCycleAutoRead() {
        let speeds = [0, 180, 260, 380]
        let idx = speeds.firstIndex(of: autoReadCPM) ?? 0
        let next = speeds[(idx + 1) % speeds.count]
        store.settings.readerAutoScrollWPM = next
        refreshControlStates()
        if next > 0 {
            setHUDVisible(false, animated: true)
            ToastPresenter.show("自动翻页已开启（\(next) 字/分）", in: self)
        } else {
            stopAutoTurnTimer()
            ToastPresenter.show("自动翻页已关闭", in: self)
        }
        syncIdleTimer()
    }

    @objc private func didTapCustomFontPicker() {
        let current = CustomFontLibrary.shared.selectedFontName
        let sheet = UIAlertController(
            title: "阅读器字体（支持导入本地 TTF / OTF）",
            message: current.map { "当前字体：\($0)" } ?? "当前字体：系统默认（苹方）",
            preferredStyle: .actionSheet
        )
        sheet.overrideUserInterfaceStyle = (paperTheme == .oledInk) ? .dark : .light
        sheet.addAction(UIAlertAction(title: current == nil ? "系统默认（苹方） ✓" : "系统默认（苹方）", style: .default) { [weak self] _ in
            CustomFontLibrary.shared.selectedFontName = nil
            self?.layoutChapter(at: .first)
            ToastPresenter.show("已切换为系统默认字体", in: self)
        })
        for font in CustomFontLibrary.shared.fonts {
            let selected = (current == font.postScriptName)
            sheet.addAction(UIAlertAction(title: selected ? "\(font.displayName) ✓" : font.displayName, style: .default) { [weak self] _ in
                CustomFontLibrary.shared.selectedFontName = font.postScriptName
                self?.layoutChapter(at: .first)
                ToastPresenter.show("已切换字体：\(font.displayName)", in: self)
            })
        }
        sheet.addAction(UIAlertAction(title: "从「文件」导入 .ttf / .otf 字体…", style: .default) { [weak self] _ in
            self?.presentCustomFontDocumentPicker()
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = customFontButton
            popover.sourceRect = customFontButton.bounds
        }
        present(sheet, animated: true)
    }

    private func presentCustomFontDocumentPicker() {
        var types: [UTType] = [.font]
        if let ttf = UTType(filenameExtension: "ttf") { types.append(ttf) }
        if let otf = UTType(filenameExtension: "otf") { types.append(otf) }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }
}

extension NovelReaderViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        do {
            let imported = try CustomFontLibrary.shared.importFont(from: url)
            layoutChapter(at: .first)
            ToastPresenter.show("已导入并应用字体：\(imported.displayName)", in: self)
        } catch {
            ToastPresenter.show(error.localizedDescription, in: self)
        }
    }
}

extension NovelReaderViewController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === pagePanGesture {
            guard !isChapterLoading else { return false }
            let v = pagePanGesture.velocity(in: view)
            if slideBackTransition != nil && v.x > 0 {
                let currentX = pagePanGesture.location(in: view).x
                let startX = currentX - pagePanGesture.translation(in: view).x
                if min(currentX, startX) <= 28 {
                    return false
                }
            }
            return abs(v.x) > abs(v.y)
        }
        return true
    }

    /// Page taps and swipes belong to the page: not to a control, nor to the menus over it.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view: UIView? = touch.view
        while let current = view {
            if current is UIControl || current === topHUD || current === bottomPanel || current === ttsBanner {
                return false
            }
            view = current.superview
        }
        return true
    }
}

// MARK: - Internal TOC Sheet

struct TOCRefreshResult: Equatable, Sendable {
    let titles: [String]
    let currentIndex: Int
    let addedCount: Int
}

/// Splits long novel tables of contents into 100-chapter sections (#1502).
enum NovelTOCSections {
    static let defaultChunkSize = 100

    static func ranges(totalCount: Int, chunkSize: Int = defaultChunkSize) -> [Range<Int>] {
        guard totalCount > 0, chunkSize > 0 else { return [] }
        var result: [Range<Int>] = []
        var start = 0
        while start < totalCount {
            let end = min(start + chunkSize, totalCount)
            result.append(start..<end)
            start = end
        }
        return result
    }

    static func sectionIndex(for chapterIndex: Int, totalCount: Int, chunkSize: Int = defaultChunkSize) -> Int {
        guard totalCount > 0, chunkSize > 0 else { return 0 }
        let clamped = min(max(chapterIndex, 0), totalCount - 1)
        return clamped / chunkSize
    }
}

@MainActor
private final class ReaderTOCViewController: UITableViewController, UISearchResultsUpdating {
    private let bookTitle: String
    private var titles: [String]
    private var currentIndex: Int
    private let paperTheme: ReaderPaperTheme
    private let accent: UIColor
    private let onRefresh: (() async throws -> TOCRefreshResult)?
    private let onSelect: (Int) -> Void

    private var reversedOrder: Bool = false
    private var isRefreshing: Bool = false
    private var refreshBarButton: UIBarButtonItem?
    private var selectedSectionIndex: Int = 0
    private var searchQuery: String = ""
    private var sectionRanges: [Range<Int>] = []
    private let sectionBarScroll = UIScrollView()
    private let sectionBarStack = UIStackView()
    private var sectionButtons: [UIButton] = []
    private let searchController = UISearchController(searchResultsController: nil)

    init(
        bookTitle: String,
        titles: [String],
        currentIndex: Int,
        paperTheme: ReaderPaperTheme,
        accent: UIColor,
        onRefresh: (() async throws -> TOCRefreshResult)? = nil,
        onSelect: @escaping (Int) -> Void
    ) {
        self.bookTitle = bookTitle
        self.titles = titles
        self.currentIndex = currentIndex
        self.paperTheme = paperTheme
        self.accent = accent
        self.onRefresh = onRefresh
        self.onSelect = onSelect
        super.init(style: .plain)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var visibleChapterIndices: [Int] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            let matches = titles.indices.filter { titles[$0].localizedCaseInsensitiveContains(query) }
            return reversedOrder ? Array(matches.reversed()) : matches
        }
        let baseIndices: [Int]
        if sectionRanges.count > 1, sectionRanges.indices.contains(selectedSectionIndex) {
            baseIndices = Array(sectionRanges[selectedSectionIndex])
        } else {
            baseIndices = Array(titles.indices)
        }
        return reversedOrder ? Array(baseIndices.reversed()) : baseIndices
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let colors = Theme.readerColors(for: paperTheme)
        overrideUserInterfaceStyle = (paperTheme == .oledInk) ? .dark : .light
        view.backgroundColor = colors.background
        tableView.backgroundColor = colors.background
        tableView.separatorColor = colors.inkDim.withAlphaComponent(0.18)
        tableView.rowHeight = 50
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "toc")

        navigationItem.title = "目录 · \(bookTitle)"

        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = "搜索章节名（共 \(titles.count) 章）"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false

        if onRefresh != nil {
            let refreshItem = UIBarButtonItem(
                title: "刷新目录",
                style: .plain,
                target: self,
                action: #selector(didTapRefresh)
            )
            refreshItem.tintColor = accent
            refreshItem.accessibilityLabel = "刷新目录"
            navigationItem.leftBarButtonItem = refreshItem
            refreshBarButton = refreshItem

            let control = UIRefreshControl()
            control.tintColor = accent
            control.addTarget(self, action: #selector(didTapRefresh), for: .valueChanged)
            tableView.refreshControl = control
        }

        let reverseBtn = UIBarButtonItem(
            title: "倒序",
            style: .plain,
            target: self,
            action: #selector(didTapReverse)
        )
        reverseBtn.tintColor = accent
        let locateBtn = UIBarButtonItem(
            title: "定位",
            style: .plain,
            target: self,
            action: #selector(didTapLocateCurrent)
        )
        locateBtn.tintColor = accent
        navigationItem.rightBarButtonItems = [reverseBtn, locateBtn]

        rebuildSections(selectCurrentChapterSection: true)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        scrollToCurrentChapter(animated: false)
        if titles.isEmpty, onRefresh != nil {
            didTapRefresh()
        }
    }

    private func rebuildSections(selectCurrentChapterSection: Bool) {
        sectionRanges = NovelTOCSections.ranges(totalCount: titles.count)
        if selectCurrentChapterSection {
            selectedSectionIndex = NovelTOCSections.sectionIndex(for: currentIndex, totalCount: titles.count)
        } else if !sectionRanges.indices.contains(selectedSectionIndex) {
            selectedSectionIndex = 0
        }
        searchController.searchBar.placeholder = "搜索章节名（共 \(titles.count) 章）"

        guard sectionRanges.count > 1 else {
            tableView.tableHeaderView = nil
            return
        }

        let colors = Theme.readerColors(for: paperTheme)
        let header = UIView(frame: CGRect(x: 0, y: 0, width: max(view.bounds.width, 320), height: 48))
        header.backgroundColor = colors.background

        sectionBarScroll.showsHorizontalScrollIndicator = false
        sectionBarScroll.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(sectionBarScroll)

        sectionBarStack.arrangedSubviews.forEach {
            sectionBarStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        sectionButtons.removeAll()
        sectionBarStack.axis = .horizontal
        sectionBarStack.spacing = 8
        sectionBarStack.translatesAutoresizingMaskIntoConstraints = false
        sectionBarScroll.addSubview(sectionBarStack)

        for (idx, range) in sectionRanges.enumerated() {
            var cfg = UIButton.Configuration.filled()
            cfg.cornerStyle = .capsule
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
            cfg.attributedTitle = AttributedString(
                "\(range.lowerBound + 1)-\(range.upperBound)",
                attributes: AttributeContainer([.font: Theme.Font.tabularMeta(size: 12, weight: .semibold)])
            )
            let btn = UIButton(configuration: cfg)
            btn.tag = idx
            btn.addTarget(self, action: #selector(didTapSectionChip(_:)), for: .touchUpInside)
            sectionButtons.append(btn)
            sectionBarStack.addArrangedSubview(btn)
        }

        NSLayoutConstraint.activate([
            sectionBarScroll.topAnchor.constraint(equalTo: header.topAnchor),
            sectionBarScroll.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            sectionBarScroll.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            sectionBarScroll.bottomAnchor.constraint(equalTo: header.bottomAnchor),

            sectionBarStack.topAnchor.constraint(equalTo: sectionBarScroll.contentLayoutGuide.topAnchor, constant: 8),
            sectionBarStack.bottomAnchor.constraint(equalTo: sectionBarScroll.contentLayoutGuide.bottomAnchor, constant: -8),
            sectionBarStack.leadingAnchor.constraint(equalTo: sectionBarScroll.contentLayoutGuide.leadingAnchor, constant: 14),
            sectionBarStack.trailingAnchor.constraint(equalTo: sectionBarScroll.contentLayoutGuide.trailingAnchor, constant: -14),
            sectionBarStack.heightAnchor.constraint(equalToConstant: 32),
        ])
        refreshSectionChipStyles()
        tableView.tableHeaderView = header
    }

    private func refreshSectionChipStyles() {
        let colors = Theme.readerColors(for: paperTheme)
        for (idx, btn) in sectionButtons.enumerated() {
            let selected = idx == selectedSectionIndex
            var cfg = btn.configuration
            cfg?.baseBackgroundColor = selected ? accent : colors.surface
            cfg?.baseForegroundColor = selected ? .white : colors.ink
            btn.configuration = cfg
        }
    }

    @objc private func didTapSectionChip(_ sender: UIButton) {
        guard sectionRanges.indices.contains(sender.tag) else { return }
        selectedSectionIndex = sender.tag
        refreshSectionChipStyles()
        tableView.reloadData()
        if tableView.numberOfRows(inSection: 0) > 0 {
            tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: true)
        }
    }

    @objc private func didTapLocateCurrent() {
        searchQuery = ""
        searchController.searchBar.text = nil
        selectedSectionIndex = NovelTOCSections.sectionIndex(for: currentIndex, totalCount: titles.count)
        refreshSectionChipStyles()
        tableView.reloadData()
        scrollToCurrentChapter(animated: true)
    }

    private func scrollToCurrentChapter(animated: Bool) {
        let rows = visibleChapterIndices
        if let row = rows.firstIndex(of: currentIndex), row < rows.count {
            tableView.scrollToRow(at: IndexPath(row: row, section: 0), at: .middle, animated: animated)
        }
    }

    func updateSearchResults(for searchController: UISearchController) {
        searchQuery = searchController.searchBar.text ?? ""
        tableView.reloadData()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        visibleChapterIndices.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "toc", for: indexPath)
        let rows = visibleChapterIndices
        guard rows.indices.contains(indexPath.row) else { return cell }
        let actualIdx = rows[indexPath.row]
        let isCurrent = actualIdx == currentIndex
        let colors = Theme.readerColors(for: paperTheme)

        cell.backgroundColor = .clear
        var content = cell.defaultContentConfiguration()
        content.text = titles[actualIdx]
        content.textProperties.font = isCurrent ? .systemFont(ofSize: 15, weight: .semibold) : .systemFont(ofSize: 15, weight: .regular)
        content.textProperties.color = isCurrent ? accent : colors.ink
        if isCurrent {
            content.secondaryText = "当前阅读"
            content.secondaryTextProperties.color = accent
            content.secondaryTextProperties.font = Theme.Font.meta()
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let rows = visibleChapterIndices
        guard rows.indices.contains(indexPath.row) else { return }
        let actualIdx = rows[indexPath.row]
        dismiss(animated: true) { [onSelect] in
            onSelect(actualIdx)
        }
    }

    @objc private func didTapReverse() {
        reversedOrder.toggle()
        navigationItem.rightBarButtonItems?.first?.title = reversedOrder ? "正序" : "倒序"
        tableView.reloadData()
    }

    @objc private func didTapRefresh() {
        guard let onRefresh, !isRefreshing else {
            tableView.refreshControl?.endRefreshing()
            return
        }
        isRefreshing = true
        refreshBarButton?.title = "刷新中…"
        refreshBarButton?.isEnabled = false
        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await onRefresh()
                self.titles = result.titles
                self.currentIndex = result.currentIndex
                self.rebuildSections(selectCurrentChapterSection: true)
                self.tableView.reloadData()
                ToastPresenter.show(NovelReaderViewController.tocRefreshToast(addedCount: result.addedCount), in: self)
            } catch {
                ToastPresenter.show("刷新目录失败：\(PlaybackEngine.message(for: error))", in: self)
            }
            self.isRefreshing = false
            self.refreshBarButton?.title = "刷新目录"
            self.refreshBarButton?.isEnabled = true
            self.tableView.refreshControl?.endRefreshing()
        }
    }
}

// MARK: - Pagination

/// Which page of a chapter to show once it is laid out.
enum PageTarget {
    case first
    case last
    /// The page body paragraph `n` starts on (a resume point, the paragraph being read).
    case paragraph(Int)
    /// The page holding character `n` (keeps the place across a relayout).
    case character(Int)
}

/// How a page turn animates: which way, and along which axis the finger went.
struct PageTurn {
    let forward: Bool
    let vertical: Bool
}

/// A chapter's text laid out into pages of one size. Every page shares one layout manager, so
/// each page starts on exactly the character the one before it stopped at.
@MainActor
final class ChapterPages {
    private let storage: NSTextStorage
    private let layout = NSLayoutManager()
    private var containers: [NSTextContainer] = []
    private var views: [Int: UITextView] = [:]
    private let paragraphStarts: [Int]
    private let background: UIColor

    init(text: NSAttributedString, paragraphStarts: [Int], pageSize: CGSize, background: UIColor) {
        storage = NSTextStorage(attributedString: text)
        self.paragraphStarts = paragraphStarts
        self.background = background
        storage.addLayoutManager(layout)
        // One container per page until the text runs out (or a page cannot fit a line).
        while true {
            let container = NSTextContainer(size: pageSize)
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            containers.append(container)
            let glyphs = layout.glyphRange(for: container)
            if glyphs.length == 0 || NSMaxRange(glyphs) >= layout.numberOfGlyphs { break }
        }
    }

    var count: Int { containers.count }

    func characterRange(of page: Int) -> NSRange {
        layout.characterRange(forGlyphRange: layout.glyphRange(for: containers[page]), actualGlyphRange: nil)
    }

    func index(for target: PageTarget) -> Int {
        switch target {
        case .first: return 0
        case .last: return count - 1
        case .paragraph(let n):
            return paragraphStarts.indices.contains(n) ? page(containing: paragraphStarts[n]) : 0
        case .character(let n): return page(containing: n)
        }
    }

    func paragraph(containing character: Int) -> Int {
        paragraphStarts.lastIndex { $0 <= character } ?? 0
    }

    /// The page's text view, made on first use; it draws its slice of the shared layout.
    func view(for page: Int) -> UITextView {
        if let made = views[page] { return made }
        let view = UITextView(frame: CGRect(origin: .zero, size: containers[page].size), textContainer: containers[page])
        view.isEditable = false
        view.isSelectable = false
        view.isScrollEnabled = false
        view.isUserInteractionEnabled = false
        view.textContainerInset = .zero
        view.backgroundColor = background
        views[page] = view
        return view
    }

    func highlight(paragraph: Int?, color: UIColor) {
        storage.beginEditing()
        storage.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: storage.length))
        if let paragraph, paragraphStarts.indices.contains(paragraph) {
            let start = paragraphStarts[paragraph]
            let end = paragraphStarts.indices.contains(paragraph + 1) ? paragraphStarts[paragraph + 1] - 1 : storage.length
            storage.addAttribute(.backgroundColor, value: color, range: NSRange(location: start, length: max(0, end - start)))
        }
        storage.endEditing()
    }

    private func page(containing character: Int) -> Int {
        guard storage.length > 0 else { return 0 }
        let glyph = layout.glyphIndexForCharacter(at: min(max(0, character), storage.length - 1))
        guard let container = layout.textContainer(forGlyphAt: glyph, effectiveRange: nil) else { return count - 1 }
        return containers.firstIndex { $0 === container } ?? 0
    }
}
