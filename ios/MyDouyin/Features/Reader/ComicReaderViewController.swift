import CryptoKit
import UIKit

/// One visible spread slot in paged or iPad double-page spread comic reading.
struct ComicSpreadSlot: Equatable, Sendable {
    let pageIndices: [Int]
    var primaryIndex: Int { pageIndices.first ?? 0 }
}

/// Pure spread pagination planner for iPad horizontal double-page comic reading.
/// Wide landscape splash pages (height/width < 0.87) automatically occupy a full single slot
/// so double-page art is never split across seams.
enum ComicSpreadLayoutBuilder {
    static let widePageHeightToWidthThreshold: CGFloat = 0.87

    static func buildSlots(
        pageCount: Int,
        measuredAspects: [Int: CGFloat],
        pageSizes: [(width: Int, height: Int)] = [],
        useDoubleSpread: Bool,
        coverOffset: Bool
    ) -> [ComicSpreadSlot] {
        guard pageCount > 0 else { return [] }
        guard useDoubleSpread else {
            return (0..<pageCount).map { ComicSpreadSlot(pageIndices: [$0]) }
        }

        func isWideSplash(_ idx: Int) -> Bool {
            if let measured = measuredAspects[idx] {
                return measured < widePageHeightToWidthThreshold
            }
            if pageSizes.indices.contains(idx) {
                let s = pageSizes[idx]
                if s.width > 0, s.height > 0 {
                    return (CGFloat(s.height) / CGFloat(s.width)) < widePageHeightToWidthThreshold
                }
            }
            return false
        }

        var slots: [ComicSpreadSlot] = []
        var idx = 0
        if coverOffset {
            slots.append(ComicSpreadSlot(pageIndices: [0]))
            idx = 1
        }
        while idx < pageCount {
            if isWideSplash(idx) {
                slots.append(ComicSpreadSlot(pageIndices: [idx]))
                idx += 1
                continue
            }
            if idx + 1 < pageCount, !isWideSplash(idx + 1) {
                slots.append(ComicSpreadSlot(pageIndices: [idx, idx + 1]))
                idx += 2
            } else {
                slots.append(ComicSpreadSlot(pageIndices: [idx]))
                idx += 1
            }
        }
        return slots
    }
}

/// Persistent offline chapter image store for comics under Application Support/ComicOffline.
actor ComicOfflineStore {
    static let shared = ComicOfflineStore()

    private let rootDirectory: URL

    init(rootDirectory: URL? = nil) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.rootDirectory = rootDirectory ?? base.appendingPathComponent("ComicOffline", isDirectory: true)
    }

    nonisolated static func hashKey(_ raw: String) -> String {
        SHA256.hash(data: Data(raw.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated func localFileURL(bookId: String, chapterId: String, pageIndex: Int) -> URL {
        rootDirectory
            .appendingPathComponent(Self.hashKey(bookId), isDirectory: true)
            .appendingPathComponent(Self.hashKey(chapterId), isDirectory: true)
            .appendingPathComponent(String(format: "%04d.img", pageIndex))
    }

    nonisolated func cachedFileURLIfPresent(bookId: String, chapterId: String, pageIndex: Int) -> URL? {
        let url = localFileURL(bookId: bookId, chapterId: chapterId, pageIndex: pageIndex)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func cacheChapter(bookId: String, chapterId: String, pageURLs: [URL], bearerToken: String?) async -> Int {
        guard !pageURLs.isEmpty else { return 0 }
        let dir = rootDirectory
            .appendingPathComponent(Self.hashKey(bookId), isDirectory: true)
            .appendingPathComponent(Self.hashKey(chapterId), isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let session = URLSession(configuration: CoreClient.loopbackConfiguration(.default))
        var saved = 0
        for (idx, url) in pageURLs.enumerated() {
            let dst = localFileURL(bookId: bookId, chapterId: chapterId, pageIndex: idx)
            if FileManager.default.fileExists(atPath: dst.path) {
                saved += 1
                continue
            }
            var req = URLRequest(url: url)
            if let bearerToken, !bearerToken.isEmpty,
               (url.host == "127.0.0.1" || url.host == "localhost") {
                req.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
            }
            if let (data, response) = try? await session.data(for: req),
               let http = response as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               !data.isEmpty {
                if (try? data.write(to: dst, options: .atomic)) != nil {
                    saved += 1
                }
            }
        }
        session.finishTasksAndInvalidate()
        return saved
    }

    func stats() -> (chapters: Int, bytes: Int) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: rootDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return (0, 0)
        }
        var totalBytes = 0
        var chapterDirs = Set<String>()
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if values?.isDirectory == false {
                totalBytes += values?.fileSize ?? 0
                chapterDirs.insert(url.deletingLastPathComponent().path)
            }
        }
        return (chapterDirs.count, totalBytes)
    }

    func clearAll() {
        try? FileManager.default.removeItem(at: rootDirectory)
    }
}

@MainActor
final class ComicReaderViewController: UIViewController {

    private enum DefaultsKey {
        static let readingMode = "MyDouyin.local.comicReadingMode"
        static let nightDimmer = "MyDouyin.local.comicNightDimmer"
        static let coverOffset = "MyDouyin.local.comicSpreadCoverOffset"
        static let smartCrop = "MyDouyin.local.comicSmartCrop"
    }

    fileprivate enum TapZone {
        case left
        case center
        case right
    }

    // MARK: - State

    let comic: MediaCard
    private let store: AppStore
    private var detail: MediaDetailData?
    private var pendingChapterId: String?

    var chapter: ComicChapterData?
    var pages: [ComicPageData] = []
    private var measuredAspects: [Int: CGFloat] = [:]

    var readingMode: ComicReadingMode
    private var nightDimmer: Float
    private var coverOffsetEnabled: Bool
    private var smartCropEnabled: Bool
    private var spreadSlots: [ComicSpreadSlot] = []
    private var preloadedNextChapter: ComicChapterData?
    private var preloadingNextChapterId: String?
    var currentPageIndex: Int = 0
    private var isHUDVisible: Bool = false
    private var isLoadingChapter: Bool = false
    private var loadToken: Int = 0
    private var hasAppliedInitialScroll: Bool = false
    private var lastLaidOutWidth: CGFloat = 0
    lazy var autoCruise = ComicAutoCruiseController(reader: self)

    private var activeUsesDoubleSpread: Bool {
        readingMode.isSpread && view.bounds.width >= 700
    }

    private var progressSaveTask: Task<Void, Never>?
    private var lastSavedKey: String = ""

    var accentColor: UIColor { Theme.accent(for: comic.source) }

    // MARK: - Views

    // Vertical Webtoon Canvas (zoomable UIScrollView hosting zero-gap UICollectionView)
    private let webtoonZoomScrollView = UIScrollView()
    private let webtoonZoomContent = UIView()
    var webtoonCollectionView: UICollectionView!

    // Horizontal Paged Canvas (LTR / RTL)
    var pagedCollectionView: UICollectionView!

    // Night Dimmer Overlay (above comic pages, below HUD)
    private let dimmerOverlay = UIView()

    // Status & Loading Overlay
    private let stateOverlay = UIView()
    private let loadingSpinner = UIActivityIndicatorView(style: .large)
    private let stateLabel = UILabel()
    private let retryButton = UIButton(type: .system)

    // Persistent Minimal Status Pill (visible when HUD is hidden)
    private let miniStatusPill = LiquidGlassSurfaceView(variant: .clearOnMedia, isCapsule: true, interactive: false)
    private let miniStatusLabel = UILabel()

    // Top Floating HUD
    private let topHUD = UIView()
    private let topHUDBlur = LiquidGlassSurfaceView(variant: .tintedChrome, cornerRadius: 24, isCapsule: false, interactive: false)
    private let backButton = UIButton(type: .system)
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let topToolsButton = UIButton(type: .system)
    private let topTOCButton = UIButton(type: .system)

    // Bottom Floating HUD
    private let bottomHUD = UIView()
    private let bottomHUDBlur = LiquidGlassSurfaceView(variant: .transientSheet, cornerRadius: Theme.LiquidGlass.Radius.sheet, isCapsule: false, interactive: false)
    private let modeSegment = UISegmentedControl(items: ComicReadingMode.allCases.map(\.label))
    private let prevChapterButton = UIButton(type: .system)
    private let pageSlider = UISlider()
    private let nextChapterButton = UIButton(type: .system)
    private let pageJumpButton = UIButton(type: .system)
    private let dimmerIconView = UIImageView()
    private let dimmerSlider = UISlider()
    private let dimmerValueLabel = UILabel()
    private let tocActionButton = UIButton(type: .system)
    private let shelfActionButton = UIButton(type: .system)

    private var webtoonDoubleTap: UITapGestureRecognizer!
    private var webtoonSingleTap: UITapGestureRecognizer!

    // MARK: - Init

    init(comic: MediaCard, initialChapterId: String?, detail: MediaDetailData?, store: AppStore) {
        self.comic = comic
        self.pendingChapterId = initialChapterId
        self.detail = detail
        self.store = store
        let savedMode = UserDefaults.standard.string(forKey: DefaultsKey.readingMode)
            .flatMap(ComicReadingMode.init(rawValue:)) ?? .webtoon
        self.readingMode = savedMode
        let savedDimmer = UserDefaults.standard.object(forKey: DefaultsKey.nightDimmer) as? Float ?? 0
        self.nightDimmer = min(max(savedDimmer, 0), 0.75)
        if UserDefaults.standard.object(forKey: DefaultsKey.coverOffset) == nil {
            self.coverOffsetEnabled = true
        } else {
            self.coverOffsetEnabled = UserDefaults.standard.bool(forKey: DefaultsKey.coverOffset)
        }
        self.smartCropEnabled = UserDefaults.standard.bool(forKey: DefaultsKey.smartCrop)
        super.init(nibName: nil, bundle: nil)
        overrideUserInterfaceStyle = .dark
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override var prefersStatusBarHidden: Bool { !isHUDVisible }

    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        setupWebtoonCanvas()
        setupPagedCanvas()
        setupDimmerOverlay()
        setupStateOverlay()
        setupMiniStatusPill()
        setupTopHUD()
        setupBottomHUD()

        let pencil = UIPencilInteraction()
        pencil.delegate = self
        view.addInteraction(pencil)

        if let slideBack = slideBackTransition {
            let edgePan = slideBack.attachPan(to: self, edgeWidth: 26)
            pagedCollectionView.panGestureRecognizer.require(toFail: edgePan)
            webtoonCollectionView.panGestureRecognizer.require(toFail: edgePan)
        }

        applyReadingModeVisibility()
        applyDimmerVisual()
        refreshShelfButton()
        setHUDVisible(false, animated: false)

        loadChapter(chapterId: pendingChapterId ?? "")
        if detail == nil {
            loadDetailForTOC()
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(appWillResignActive), name: UIApplication.willResignActiveNotification, object: nil
        )
    }

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        let commands: [UIKeyCommand] = [
            UIKeyCommand(title: "下一页", action: #selector(handleNextComicKey), input: UIKeyCommand.inputRightArrow, modifierFlags: []),
            UIKeyCommand(title: "下一页", action: #selector(handleNextComicKey), input: UIKeyCommand.inputDownArrow, modifierFlags: []),
            UIKeyCommand(title: "下一页", action: #selector(handleNextComicKey), input: " ", modifierFlags: []),
            UIKeyCommand(title: "下一页", action: #selector(handleNextComicKey), input: "j", modifierFlags: []),
            UIKeyCommand(title: "上一页", action: #selector(handlePrevComicKey), input: UIKeyCommand.inputLeftArrow, modifierFlags: []),
            UIKeyCommand(title: "上一页", action: #selector(handlePrevComicKey), input: UIKeyCommand.inputUpArrow, modifierFlags: []),
            UIKeyCommand(title: "上一页", action: #selector(handlePrevComicKey), input: "k", modifierFlags: []),
            UIKeyCommand(title: "上一话", action: #selector(didTapPrevChapter), input: "[", modifierFlags: []),
            UIKeyCommand(title: "下一话", action: #selector(didTapNextChapter), input: "]", modifierFlags: []),
            UIKeyCommand(title: "章节目录", action: #selector(didTapTOC), input: "t", modifierFlags: []),
            UIKeyCommand(title: "页面缩略图速览", action: #selector(handleOpenFilmstripKey), input: "g", modifierFlags: []),
            UIKeyCommand(title: "自动翻页巡航", action: #selector(handleToggleAutoCruiseKey), input: "a", modifierFlags: []),
            UIKeyCommand(title: "显示/隐藏阅读菜单", action: #selector(handleToggleComicHUDKey), input: "m", modifierFlags: []),
            UIKeyCommand(title: "返回", action: #selector(handleEscapeComicKey), input: UIKeyCommand.inputEscape, modifierFlags: []),
        ]
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return commands
    }

    @objc private func handleNextComicKey() {
        if isHUDVisible { setHUDVisible(false, animated: true) }
        if readingMode == .webtoon {
            let step = max(webtoonCollectionView.bounds.height * 0.8, 320)
            let maxY = max(0, webtoonCollectionView.contentSize.height - webtoonCollectionView.bounds.height)
            let targetY = min(webtoonCollectionView.contentOffset.y + step, maxY)
            if targetY > webtoonCollectionView.contentOffset.y + 4 {
                webtoonCollectionView.setContentOffset(CGPoint(x: 0, y: targetY), animated: true)
            } else {
                didTapNextChapter()
            }
        } else {
            turnPage(delta: readingMode.isRTL ? -1 : +1)
        }
    }

    @objc private func handlePrevComicKey() {
        if isHUDVisible { setHUDVisible(false, animated: true) }
        if readingMode == .webtoon {
            let step = max(webtoonCollectionView.bounds.height * 0.8, 320)
            let targetY = max(0, webtoonCollectionView.contentOffset.y - step)
            if targetY < webtoonCollectionView.contentOffset.y - 4 {
                webtoonCollectionView.setContentOffset(CGPoint(x: 0, y: targetY), animated: true)
            } else {
                didTapPrevChapter()
            }
        } else {
            turnPage(delta: readingMode.isRTL ? +1 : -1)
        }
    }

    @objc private func handleToggleComicHUDKey() {
        setHUDVisible(!isHUDVisible, animated: true)
    }

    @objc private func handleEscapeComicKey() {
        if isHUDVisible {
            setHUDVisible(false, animated: true)
        } else {
            didTapBack()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        store.recordHistory(comic)
    }

    /// The core stops, and the system may end the app, once it is in the background.
    @objc private func appWillResignActive() {
        flushProgress()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = view.bounds.width
        if width > 0, !isLaidOut {
            rebuildSpreadSlots()
            webtoonZoomScrollView.zoomScale = 1.0
            webtoonZoomContent.frame = webtoonZoomScrollView.bounds
            webtoonZoomScrollView.contentSize = webtoonZoomScrollView.bounds.size
            webtoonCollectionView.collectionViewLayout.invalidateLayout()
            pagedCollectionView.collectionViewLayout.invalidateLayout()
            pagedCollectionView.reloadData()
            if hasAppliedInitialScroll, !pages.isEmpty {
                activePages.layoutIfNeeded()
                scrollToPage(currentPageIndex, animated: false)
            }
            lastLaidOutWidth = width
        }
    }

    /// Whether the pages are laid out for the window as it is. Until they are, as it turns, where they are
    /// scrolled to is not the page being read.
    private var isLaidOut: Bool { abs(view.bounds.width - lastLaidOutWidth) <= 0.5 }

    /// The canvas of the reading mode; the other one is hidden, and stays where it was.
    private var activePages: UICollectionView { readingMode == .webtoon ? webtoonCollectionView : pagedCollectionView }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        autoCruise.stop()
        flushProgress()
    }

    deinit {
        progressSaveTask?.cancel()
    }

    // MARK: - Setup UI

    private func setupWebtoonCanvas() {
        webtoonZoomScrollView.backgroundColor = .black
        webtoonZoomScrollView.minimumZoomScale = 1.0
        webtoonZoomScrollView.maximumZoomScale = 3.0
        webtoonZoomScrollView.bouncesZoom = true
        webtoonZoomScrollView.showsHorizontalScrollIndicator = false
        webtoonZoomScrollView.showsVerticalScrollIndicator = false
        webtoonZoomScrollView.contentInsetAdjustmentBehavior = .never
        webtoonZoomScrollView.delegate = self
        webtoonZoomScrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webtoonZoomScrollView)

        webtoonZoomContent.backgroundColor = .black
        webtoonZoomContent.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webtoonZoomScrollView.addSubview(webtoonZoomContent)

        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        layout.sectionInset = .zero

        webtoonCollectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        webtoonCollectionView.backgroundColor = .black
        webtoonCollectionView.alwaysBounceVertical = true
        webtoonCollectionView.showsVerticalScrollIndicator = false
        webtoonCollectionView.contentInsetAdjustmentBehavior = .never
        webtoonCollectionView.dataSource = self
        webtoonCollectionView.delegate = self
        webtoonCollectionView.prefetchDataSource = self
        webtoonCollectionView.register(ComicWebtoonCell.self, forCellWithReuseIdentifier: ComicWebtoonCell.reuseId)
        webtoonCollectionView.register(
            ComicChapterFooterView.self,
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter,
            withReuseIdentifier: ComicChapterFooterView.reuseId
        )
        webtoonCollectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webtoonZoomContent.addSubview(webtoonCollectionView)

        webtoonDoubleTap = UITapGestureRecognizer(target: self, action: #selector(handleWebtoonDoubleTap(_:)))
        webtoonDoubleTap.numberOfTapsRequired = 2
        webtoonZoomScrollView.addGestureRecognizer(webtoonDoubleTap)

        webtoonSingleTap = UITapGestureRecognizer(target: self, action: #selector(handleWebtoonSingleTap(_:)))
        webtoonSingleTap.numberOfTapsRequired = 1
        webtoonSingleTap.require(toFail: webtoonDoubleTap)
        webtoonSingleTap.delegate = self
        webtoonZoomScrollView.addGestureRecognizer(webtoonSingleTap)

        NSLayoutConstraint.activate([
            webtoonZoomScrollView.topAnchor.constraint(equalTo: view.topAnchor),
            webtoonZoomScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webtoonZoomScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webtoonZoomScrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func setupPagedCanvas() {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        layout.sectionInset = .zero

        pagedCollectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        pagedCollectionView.backgroundColor = .black
        pagedCollectionView.isPagingEnabled = true
        pagedCollectionView.showsHorizontalScrollIndicator = false
        pagedCollectionView.showsVerticalScrollIndicator = false
        pagedCollectionView.contentInsetAdjustmentBehavior = .never
        pagedCollectionView.dataSource = self
        pagedCollectionView.delegate = self
        pagedCollectionView.prefetchDataSource = self
        pagedCollectionView.register(ComicPagedCell.self, forCellWithReuseIdentifier: ComicPagedCell.reuseId)
        pagedCollectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pagedCollectionView)

        NSLayoutConstraint.activate([
            pagedCollectionView.topAnchor.constraint(equalTo: view.topAnchor),
            pagedCollectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pagedCollectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pagedCollectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func setupDimmerOverlay() {
        dimmerOverlay.backgroundColor = .black
        dimmerOverlay.alpha = 0
        dimmerOverlay.isUserInteractionEnabled = false
        dimmerOverlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dimmerOverlay)

        NSLayoutConstraint.activate([
            dimmerOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            dimmerOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dimmerOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dimmerOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func setupStateOverlay() {
        stateOverlay.backgroundColor = UIColor.black.withAlphaComponent(0.76)
        stateOverlay.isHidden = true
        stateOverlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stateOverlay)

        loadingSpinner.color = .white
        loadingSpinner.hidesWhenStopped = true

        stateLabel.font = .systemFont(ofSize: 14, weight: .medium)
        stateLabel.textColor = UIColor(white: 1, alpha: 0.85)
        stateLabel.textAlignment = .center
        stateLabel.numberOfLines = 0

        var retryConfig = UIButton.Configuration.filled()
        retryConfig.cornerStyle = .capsule
        retryConfig.baseBackgroundColor = accentColor
        retryConfig.baseForegroundColor = .white
        retryConfig.title = "重新加载"
        retryConfig.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20)
        retryButton.configuration = retryConfig
        retryButton.addTarget(self, action: #selector(didTapRetry), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [loadingSpinner, stateLabel, retryButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        stateOverlay.addSubview(stack)

        NSLayoutConstraint.activate([
            stateOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            stateOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stateOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stateOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stack.centerXAnchor.constraint(equalTo: stateOverlay.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: stateOverlay.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: stateOverlay.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: stateOverlay.trailingAnchor, constant: -28),
        ])
    }

    private func setupMiniStatusPill() {
        miniStatusPill.isImmersiveDark = true
        miniStatusPill.showsShadow = false
        miniStatusPill.isUserInteractionEnabled = false
        miniStatusPill.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(miniStatusPill)

        miniStatusLabel.font = Theme.Font.tabularMeta(size: 11, weight: .medium)
        miniStatusLabel.textColor = UIColor(white: 1, alpha: 0.88)
        miniStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        miniStatusPill.contentView.addSubview(miniStatusLabel)

        NSLayoutConstraint.activate([
            miniStatusPill.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),
            miniStatusPill.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -10),

            miniStatusLabel.topAnchor.constraint(equalTo: miniStatusPill.contentView.topAnchor, constant: 5),
            miniStatusLabel.bottomAnchor.constraint(equalTo: miniStatusPill.contentView.bottomAnchor, constant: -5),
            miniStatusLabel.leadingAnchor.constraint(equalTo: miniStatusPill.contentView.leadingAnchor, constant: 11),
            miniStatusLabel.trailingAnchor.constraint(equalTo: miniStatusPill.contentView.trailingAnchor, constant: -11),
        ])
    }

    private func setupTopHUD() {
        topHUD.backgroundColor = .clear
        topHUD.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topHUD)

        topHUDBlur.isImmersiveDark = true
        topHUDBlur.translatesAutoresizingMaskIntoConstraints = false
        topHUD.addSubview(topHUDBlur)

        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        topHUDBlur.contentView.addSubview(row)

        configureIconButton(backButton, symbol: "chevron.backward", action: #selector(didTapBack))
        backButton.accessibilityLabel = "返回"

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.text = comic.title

        subtitleLabel.font = Theme.Font.tabularMeta(size: 12, weight: .medium)
        subtitleLabel.textColor = UIColor(white: 1, alpha: 0.72)
        subtitleLabel.lineBreakMode = .byTruncatingTail

        let titlesStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        titlesStack.axis = .vertical
        titlesStack.spacing = 2
        titlesStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        configureIconButton(topToolsButton, symbol: "ellipsis.circle", action: #selector(didTapNoOp))
        topToolsButton.accessibilityLabel = "阅读工具、离线缓存与换源"
        topToolsButton.showsMenuAsPrimaryAction = true
        rebuildTopToolsMenu()

        configureIconButton(topTOCButton, symbol: "list.bullet", action: #selector(didTapTOC))
        topTOCButton.accessibilityLabel = "章节目录"

        row.addArrangedSubview(backButton)
        row.addArrangedSubview(titlesStack)
        row.addArrangedSubview(topToolsButton)
        row.addArrangedSubview(topTOCButton)

        let topPreferredWidth = topHUD.widthAnchor.constraint(equalTo: view.safeAreaLayoutGuide.widthAnchor, constant: -24)
        topPreferredWidth.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            topHUD.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            topHUD.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            topHUD.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            topHUD.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            topHUD.widthAnchor.constraint(lessThanOrEqualToConstant: 720),
            topPreferredWidth,

            topHUDBlur.topAnchor.constraint(equalTo: topHUD.topAnchor),
            topHUDBlur.leadingAnchor.constraint(equalTo: topHUD.leadingAnchor),
            topHUDBlur.trailingAnchor.constraint(equalTo: topHUD.trailingAnchor),
            topHUDBlur.bottomAnchor.constraint(equalTo: topHUD.bottomAnchor),

            row.topAnchor.constraint(equalTo: topHUDBlur.contentView.topAnchor, constant: 5),
            row.leadingAnchor.constraint(equalTo: topHUDBlur.contentView.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: topHUDBlur.contentView.trailingAnchor, constant: -8),
            row.bottomAnchor.constraint(equalTo: topHUDBlur.contentView.bottomAnchor, constant: -5),
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    private func setupBottomHUD() {
        bottomHUD.backgroundColor = .clear
        bottomHUD.clipsToBounds = false
        bottomHUD.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomHUD)

        bottomHUDBlur.isImmersiveDark = true
        bottomHUDBlur.translatesAutoresizingMaskIntoConstraints = false
        bottomHUD.addSubview(bottomHUDBlur)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        bottomHUDBlur.contentView.addSubview(stack)

        // Row 1: Reading Mode Segmented Control
        modeSegment.selectedSegmentIndex = ComicReadingMode.allCases.firstIndex(of: readingMode) ?? 0
        modeSegment.selectedSegmentTintColor = accentColor
        modeSegment.setTitleTextAttributes([.foregroundColor: UIColor(white: 1, alpha: 0.72), .font: UIFont.systemFont(ofSize: 13, weight: .medium)], for: .normal)
        modeSegment.setTitleTextAttributes([.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 13, weight: .semibold)], for: .selected)
        modeSegment.addTarget(self, action: #selector(handleReadingModeChanged), for: .valueChanged)

        // Row 2: Page Slider + Prev/Next Chapter
        var jumpConfig = UIButton.Configuration.plain()
        jumpConfig.image = UIImage(systemName: "arrow.turn.down.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        jumpConfig.imagePlacement = .trailing
        jumpConfig.imagePadding = 6
        jumpConfig.baseForegroundColor = UIColor(white: 1, alpha: 0.85)
        jumpConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        jumpConfig.titleLineBreakMode = .byTruncatingMiddle
        pageJumpButton.configuration = jumpConfig
        pageJumpButton.accessibilityHint = "输入页码跳转"
        pageJumpButton.addTarget(self, action: #selector(didTapPageJump), for: .touchUpInside)

        let navRow = UIStackView()
        navRow.axis = .horizontal
        navRow.alignment = .center
        navRow.spacing = 10

        prevChapterButton.setTitle("上一话", for: .normal)
        prevChapterButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        prevChapterButton.tintColor = .white
        prevChapterButton.addTarget(self, action: #selector(didTapPrevChapter), for: .touchUpInside)
        prevChapterButton.enablePadPointerInteraction(style: .highlight)

        pageSlider.minimumValue = 0
        pageSlider.maximumValue = 1
        pageSlider.minimumTrackTintColor = accentColor
        pageSlider.maximumTrackTintColor = UIColor(white: 1, alpha: 0.25)
        pageSlider.addTarget(self, action: #selector(handlePageSliderChanged), for: .valueChanged)
        pageSlider.addTarget(self, action: #selector(handlePageSliderEnded), for: [.touchUpInside, .touchUpOutside])

        nextChapterButton.setTitle("下一话", for: .normal)
        nextChapterButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        nextChapterButton.tintColor = .white
        nextChapterButton.addTarget(self, action: #selector(didTapNextChapter), for: .touchUpInside)
        nextChapterButton.enablePadPointerInteraction(style: .highlight)

        navRow.addArrangedSubview(prevChapterButton)
        navRow.addArrangedSubview(pageSlider)
        navRow.addArrangedSubview(nextChapterButton)

        // Row 3: Night Dimmer Slider
        let dimmerRow = UIStackView()
        dimmerRow.axis = .horizontal
        dimmerRow.alignment = .center
        dimmerRow.spacing = 10

        dimmerIconView.image = UIImage(systemName: "moon.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium))
        dimmerIconView.tintColor = UIColor(white: 1, alpha: 0.72)
        dimmerIconView.contentMode = .scaleAspectFit
        dimmerIconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dimmerIconView.widthAnchor.constraint(equalToConstant: 20),
            dimmerIconView.heightAnchor.constraint(equalToConstant: 20),
        ])

        dimmerSlider.minimumValue = 0
        dimmerSlider.maximumValue = 0.75
        dimmerSlider.value = nightDimmer
        dimmerSlider.minimumTrackTintColor = accentColor
        dimmerSlider.maximumTrackTintColor = UIColor(white: 1, alpha: 0.25)
        dimmerSlider.accessibilityLabel = "夜间护眼暗度"
        dimmerSlider.addTarget(self, action: #selector(handleDimmerChanged), for: .valueChanged)

        dimmerValueLabel.font = Theme.Font.tabularMeta(size: 12, weight: .medium)
        dimmerValueLabel.textColor = UIColor(white: 1, alpha: 0.72)
        dimmerValueLabel.textAlignment = .right
        dimmerValueLabel.widthAnchor.constraint(equalToConstant: 42).isActive = true

        dimmerRow.addArrangedSubview(dimmerIconView)
        dimmerRow.addArrangedSubview(dimmerSlider)
        dimmerRow.addArrangedSubview(dimmerValueLabel)

        // Row 4: Action Buttons (TOC / Bookshelf)
        let actionsRow = UIStackView()
        actionsRow.axis = .horizontal
        actionsRow.distribution = .fillEqually
        actionsRow.spacing = 10

        configureBottomPill(tocActionButton, symbol: "list.bullet", title: "目录", action: #selector(didTapTOC))
        configureBottomPill(shelfActionButton, symbol: "star", title: "加入书架", action: #selector(didTapToggleShelf))

        actionsRow.addArrangedSubview(tocActionButton)
        actionsRow.addArrangedSubview(shelfActionButton)

        stack.addArrangedSubview(modeSegment)
        stack.addArrangedSubview(pageJumpButton)
        stack.addArrangedSubview(navRow)
        stack.addArrangedSubview(dimmerRow)
        stack.addArrangedSubview(actionsRow)

        let bottomPreferredWidth = bottomHUD.widthAnchor.constraint(equalTo: view.safeAreaLayoutGuide.widthAnchor, constant: -24)
        bottomPreferredWidth.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            bottomHUD.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            bottomHUD.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            bottomHUD.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            bottomHUD.widthAnchor.constraint(lessThanOrEqualToConstant: 680),
            bottomPreferredWidth,
            bottomHUD.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -10),

            bottomHUDBlur.topAnchor.constraint(equalTo: bottomHUD.topAnchor),
            bottomHUDBlur.leadingAnchor.constraint(equalTo: bottomHUD.leadingAnchor),
            bottomHUDBlur.trailingAnchor.constraint(equalTo: bottomHUD.trailingAnchor),
            bottomHUDBlur.bottomAnchor.constraint(equalTo: bottomHUD.bottomAnchor),

            stack.topAnchor.constraint(equalTo: bottomHUDBlur.contentView.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: bottomHUDBlur.contentView.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: bottomHUDBlur.contentView.trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(equalTo: bottomHUDBlur.contentView.bottomAnchor, constant: -16),
        ])
    }

    private func configureIconButton(_ button: UIButton, symbol: String, action: Selector) {
        var cfg = UIButton.Configuration.plain()
        cfg.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
        cfg.baseForegroundColor = .white
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)
        button.configuration = cfg
        button.configurationUpdateHandler = { btn in
            btn.animateLiquidPress(btn.isHighlighted)
        }
        button.enablePadPointerInteraction(style: .highlight)
        button.addTarget(self, action: action, for: .touchUpInside)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    private func configureBottomPill(_ button: UIButton, symbol: String, title: String, action: Selector) {
        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = UIColor(white: 1, alpha: 0.12)
        cfg.baseForegroundColor = .white
        cfg.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        cfg.imagePadding = 6
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 8, bottom: 10, trailing: 8)
        cfg.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 13, weight: .semibold)]))
        button.configuration = cfg
        button.configurationUpdateHandler = { btn in
            btn.animateLiquidPress(btn.isHighlighted)
        }
        button.enablePadPointerInteraction(style: .highlight)
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    // MARK: - Data Loading

    private func loadDetailForTOC() {
        Task { [weak self] in
            guard let self else { return }
            if let loaded = try? await self.store.media().detail(for: self.comic) {
                self.detail = loaded
                if !self.store.usesMockData {
                    self.store.setCollected(loaded.collected, card: self.comic)
                    self.refreshShelfButton()
                }
            }
        }
    }

    private func loadChapter(chapterId: String, startAtLastPage: Bool = false) {
        flushProgress()
        loadToken += 1
        let token = loadToken
        pendingChapterId = chapterId
        if let preloaded = preloadedNextChapter, !chapterId.isEmpty, preloaded.chapterId == chapterId {
            preloadedNextChapter = nil
            preloadingNextChapterId = nil
            applyChapter(preloaded, startAtLastPage: startAtLastPage)
            return
        }
        preloadedNextChapter = nil
        preloadingNextChapterId = nil
        isLoadingChapter = true
        showState(loading: true, message: "正在加载章节…")

        Task { [weak self] in
            guard let self else { return }
            do {
                let loaded = try await self.store.comicChapter(mode: self.comic.source, bookId: self.comic.id, chapterId: chapterId)
                guard token == self.loadToken else { return }
                self.applyChapter(loaded, startAtLastPage: startAtLastPage)
            } catch {
                guard token == self.loadToken else { return }
                self.isLoadingChapter = false
                self.showState(loading: false, message: "章节加载失败：\(error.localizedDescription)")
            }
        }
    }

    private func applyChapter(_ loaded: ComicChapterData, startAtLastPage: Bool) {
        isLoadingChapter = false
        chapter = loaded
        pages = loaded.pages
        measuredAspects.removeAll()
        lastSavedKey = ""
        hasAppliedInitialScroll = false

        if pages.isEmpty {
            showState(loading: false, message: "本章暂无图片页面")
        } else {
            hideStateOverlay()
        }

        let initialPage: Int
        if startAtLastPage {
            initialPage = max(0, pages.count - 1)
        } else if loaded.pageIndex > 0, loaded.pageIndex < pages.count {
            initialPage = loaded.pageIndex
        } else {
            initialPage = 0
        }
        currentPageIndex = initialPage

        webtoonZoomScrollView.zoomScale = 1.0
        webtoonCollectionView.isScrollEnabled = true
        rebuildSpreadSlots()
        webtoonCollectionView.reloadData()
        pagedCollectionView.reloadData()
        rebuildTopToolsMenu()

        updateHUDLabels()
        if !pages.isEmpty {
            view.layoutIfNeeded()
            scrollToPage(currentPageIndex, animated: false)
            hasAppliedInitialScroll = true
            prefetchAhead(from: currentPageIndex)
            scheduleProgressSave()
        }
    }

    private func showState(loading: Bool, message: String) {
        stateOverlay.isHidden = false
        if loading {
            loadingSpinner.startAnimating()
        } else {
            loadingSpinner.stopAnimating()
        }
        stateLabel.text = message
        retryButton.isHidden = loading
    }

    private func hideStateOverlay() {
        loadingSpinner.stopAnimating()
        stateOverlay.isHidden = true
    }

    // MARK: - Reading Mode & Page Indexing

    private func applyReadingModeVisibility() {
        let isWebtoon = readingMode == .webtoon
        webtoonZoomScrollView.isHidden = !isWebtoon
        pagedCollectionView.isHidden = isWebtoon
        if !isWebtoon {
            webtoonZoomScrollView.zoomScale = 1.0
            webtoonCollectionView.isScrollEnabled = true
        }
        modeSegment.selectedSegmentIndex = ComicReadingMode.allCases.firstIndex(of: readingMode) ?? 0
    }

    private func rebuildSpreadSlots() {
        let sizes = pages.map { (width: $0.width, height: $0.height) }
        spreadSlots = ComicSpreadLayoutBuilder.buildSlots(
            pageCount: pages.count,
            measuredAspects: measuredAspects,
            pageSizes: sizes,
            useDoubleSpread: activeUsesDoubleSpread,
            coverOffset: coverOffsetEnabled
        )
    }

    private func slotIndex(forLogicalPage pageIdx: Int) -> Int {
        guard !spreadSlots.isEmpty else { return 0 }
        if let idx = spreadSlots.firstIndex(where: { $0.pageIndices.contains(pageIdx) }) {
            return idx
        }
        return min(max(0, pageIdx), spreadSlots.count - 1)
    }

    private func displayIndex(forLogical pageIdx: Int) -> Int {
        guard !spreadSlots.isEmpty else { return 0 }
        let logicalSlot = slotIndex(forLogicalPage: pageIdx)
        return readingMode.isRTL ? (spreadSlots.count - 1 - logicalSlot) : logicalSlot
    }

    private func logicalSlot(forDisplay displayIdx: Int) -> ComicSpreadSlot? {
        guard !spreadSlots.isEmpty else { return nil }
        let clamped = min(max(0, displayIdx), spreadSlots.count - 1)
        let idx = readingMode.isRTL ? (spreadSlots.count - 1 - clamped) : clamped
        return spreadSlots[idx]
    }

    private func logicalIndex(forDisplay displayIdx: Int) -> Int {
        logicalSlot(forDisplay: displayIdx)?.primaryIndex ?? 0
    }

    func scrollToPage(_ pageIdx: Int, animated: Bool) {
        guard !pages.isEmpty else { return }
        let clamped = min(max(0, pageIdx), pages.count - 1)

        if readingMode == .webtoon {
            let indexPath = IndexPath(item: clamped, section: 0)
            webtoonCollectionView.scrollToItem(at: indexPath, at: .top, animated: animated)
        } else {
            let dIdx = displayIndex(forLogical: clamped)
            let pageWidth = pagedCollectionView.bounds.width
            if pageWidth > 0 {
                pagedCollectionView.setContentOffset(CGPoint(x: CGFloat(dIdx) * pageWidth, y: 0), animated: animated)
            } else {
                pagedCollectionView.scrollToItem(at: IndexPath(item: dIdx, section: 0), at: .centeredHorizontally, animated: animated)
            }
        }
        currentPageIndex = clamped // scrolling may have read another one off the strip, below a short page
        updateHUDLabels()
        prefetchAhead(from: clamped)
    }

    private func prefetchAhead(from pageIdx: Int) {
        guard !pages.isEmpty else { return }
        let start = min(pageIdx + 1, pages.count)
        let end = min(pageIdx + 5, pages.count)
        if start < end {
            let urls = pages[start..<end].compactMap { resolvedURL(for: $0) }
            if !urls.isEmpty {
                Task(priority: .utility) {
                    await ImagePipeline.shared.prefetch(urls: urls)
                }
            }
        }
        // Seamless cross-chapter preload when reaching the final 3 pages.
        if pageIdx >= max(0, pages.count - 3),
           let nextId = chapter?.nextId,
           !nextId.isEmpty,
           preloadedNextChapter?.chapterId != nextId,
           preloadingNextChapterId != nextId {
            preloadingNextChapterId = nextId
            let mode = comic.source
            let bookId = comic.id
            Task(priority: .utility) { [weak self] in
                guard let self else { return }
                if let nextChapter = try? await self.store.comicChapter(mode: mode, bookId: bookId, chapterId: nextId) {
                    await MainActor.run {
                        guard self.chapter?.nextId == nextId else { return }
                        self.preloadedNextChapter = nextChapter
                        let warmURLs = nextChapter.pages.prefix(4).compactMap { self.resolvedURL(for: $0) }
                        if !warmURLs.isEmpty {
                            Task(priority: .utility) {
                                await ImagePipeline.shared.prefetch(urls: warmURLs)
                            }
                        }
                    }
                }
            }
        }
    }

    func resolvedURL(for page: ComicPageData, pageIndex: Int? = nil) -> URL? {
        if let pageIndex, let chapterId = chapter?.chapterId, !chapterId.isEmpty {
            let bookKey = (chapter?.bookId.isEmpty == false ? chapter?.bookId : nil) ?? comic.id
            if let offline = ComicOfflineStore.shared.cachedFileURLIfPresent(
                bookId: bookKey,
                chapterId: chapterId,
                pageIndex: pageIndex
            ) {
                return offline
            }
        }
        guard !page.url.isEmpty else { return nil }
        if let url = URL(string: page.url), url.scheme != nil {
            return url
        }
        return store.coreClient?.tokenizedURL(page.url)
    }

    // MARK: - HUD & Progress

    private func setHUDVisible(_ visible: Bool, animated: Bool) {
        isHUDVisible = visible
        topHUD.isUserInteractionEnabled = visible
        bottomHUD.isUserInteractionEnabled = visible
        let changes = {
            self.topHUD.alpha = visible ? 1 : 0
            self.topHUD.transform = (visible || UIAccessibility.isReduceMotionEnabled)
                ? .identity
                : CGAffineTransform(translationX: 0, y: -14).scaledBy(x: 0.98, y: 0.98)
            self.bottomHUD.alpha = visible ? 1 : 0
            self.bottomHUD.transform = (visible || UIAccessibility.isReduceMotionEnabled)
                ? .identity
                : CGAffineTransform(translationX: 0, y: 18).scaledBy(x: 0.98, y: 0.98)
            self.miniStatusPill.alpha = visible ? 0 : 1
            self.setNeedsStatusBarAppearanceUpdate()
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(
                withDuration: Theme.LiquidGlass.Motion.releaseDuration,
                delay: 0,
                usingSpringWithDamping: visible ? Theme.LiquidGlass.Motion.releaseDamping : 0.86,
                initialSpringVelocity: visible ? Theme.LiquidGlass.Motion.releaseVelocity : 0.2,
                options: [.allowUserInteraction, .beginFromCurrentState],
                animations: changes
            )
        } else if animated {
            UIView.animate(withDuration: 0.16, delay: 0, options: [.beginFromCurrentState], animations: changes)
        } else {
            changes()
        }
    }

    private func updateHUDLabels() {
        let bookTitle = (chapter?.bookTitle.isEmpty == false ? chapter?.bookTitle : nil) ?? comic.title
        let chapterTitle = chapter?.title.isEmpty == false ? (chapter?.title ?? "") : "加载中"
        let total = pages.count
        let humanPage = total > 0 ? (currentPageIndex + 1) : 0

        titleLabel.text = bookTitle
        subtitleLabel.text = total > 0 ? "\(chapterTitle) · \(humanPage) / \(total)" : chapterTitle
        showPageReadout(total > 0 ? "\(chapterTitle)   \(humanPage) / \(total) 页" : chapterTitle)
        pageJumpButton.isEnabled = total > 1
        miniStatusLabel.text = total > 0 ? "\(chapterTitle) · \(humanPage)/\(total)" : chapterTitle

        pageSlider.minimumValue = 0
        pageSlider.maximumValue = Float(max(total - 1, 1))
        pageSlider.isEnabled = total > 1
        if !pageSlider.isTracking {
            pageSlider.value = Float(min(currentPageIndex, max(total - 1, 0)))
        }

        let hasPrev = !(chapter?.prevId.isEmpty ?? true)
        let hasNext = !(chapter?.nextId.isEmpty ?? true)
        prevChapterButton.isEnabled = hasPrev
        prevChapterButton.alpha = hasPrev ? 1.0 : 0.4
        nextChapterButton.isEnabled = hasNext
        nextChapterButton.alpha = hasNext ? 1.0 : 0.4
    }

    private func showPageReadout(_ text: String) {
        pageJumpButton.configuration?.attributedTitle = AttributedString(
            text, attributes: AttributeContainer([.font: Theme.Font.tabularMeta(size: 12, weight: .semibold)])
        )
    }

    private func applyDimmerVisual() {
        dimmerOverlay.alpha = CGFloat(nightDimmer)
        dimmerValueLabel.text = "\(Int(round(nightDimmer * 100)))%"
    }

    private func refreshShelfButton() {
        let collected = store.isCollected(comic)
        var cfg = shelfActionButton.configuration
        cfg?.image = UIImage(
            systemName: collected ? "star.fill" : "star",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        )
        cfg?.baseForegroundColor = collected ? UIColor(hex: 0xFFCA4B) : .white
        cfg?.attributedTitle = AttributedString(
            collected ? "已在书架" : "加入书架",
            attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 13, weight: .semibold)])
        )
        shelfActionButton.configuration = cfg
    }

    func scheduleProgressSave() {
        guard let chapter, !chapter.chapterId.isEmpty, !pages.isEmpty else { return }
        progressSaveTask?.cancel()
        progressSaveTask = Task { [weak self] in
            try? await Task.sleepCompat(milliseconds: 1200)
            guard !Task.isCancelled, let self else { return }
            self.flushProgress()
        }
    }

    private func flushProgress() {
        progressSaveTask?.cancel()
        progressSaveTask = nil
        guard let chapter, !chapter.chapterId.isEmpty, !pages.isEmpty else { return }
        let clampedPage = min(max(0, currentPageIndex), pages.count - 1)
        let fraction = pages.count > 1 ? Double(clampedPage) / Double(pages.count - 1) : 1.0
        let key = "\(chapter.chapterId)#\(clampedPage)"
        guard key != lastSavedKey else { return }
        lastSavedKey = key

        let request = ComicProgressRequest(
            bookId: chapter.bookId.isEmpty ? comic.id : chapter.bookId,
            chapterId: chapter.chapterId,
            chapterTitle: chapter.title,
            chapterIndex: chapter.index,
            pageIndex: clampedPage,
            totalPages: pages.count,
            scrollFraction: fraction
        )
        let mode = comic.source
        let store = self.store
        Task {
            try? await store.saveComicProgress(mode: mode, request)
        }
    }

    // MARK: - Actions

    @objc private func didTapBack() {
        flushProgress()
        if let nav = navigationController, nav.viewControllers.first !== self {
            nav.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }

    @objc private func didTapRetry() {
        loadChapter(chapterId: pendingChapterId ?? "")
    }

    @objc private func handleReadingModeChanged() {
        let idx = modeSegment.selectedSegmentIndex
        guard ComicReadingMode.allCases.indices.contains(idx) else { return }
        let nextMode = ComicReadingMode.allCases[idx]
        guard nextMode != readingMode else { return }
        readingMode = nextMode
        UserDefaults.standard.set(nextMode.rawValue, forKey: DefaultsKey.readingMode)
        rebuildSpreadSlots()
        applyReadingModeVisibility()
        rebuildTopToolsMenu()
        if readingMode == .webtoon {
            webtoonCollectionView.reloadData()
        } else {
            pagedCollectionView.reloadData()
        }
        view.layoutIfNeeded()
        scrollToPage(currentPageIndex, animated: false)
    }

    @objc private func didTapNoOp() {}

    func rebuildTopToolsMenu() {
        let coverAction = UIAction(
            title: "双页封面单页偏移",
            image: UIImage(systemName: compatSymbol("book.pages", fallback: "book")),
            state: coverOffsetEnabled ? .on : .off
        ) { [weak self] _ in
            guard let self else { return }
            self.coverOffsetEnabled.toggle()
            UserDefaults.standard.set(self.coverOffsetEnabled, forKey: DefaultsKey.coverOffset)
            self.rebuildSpreadSlots()
            self.pagedCollectionView.reloadData()
            self.scrollToPage(self.currentPageIndex, animated: false)
            self.rebuildTopToolsMenu()
            ToastPresenter.show(self.coverOffsetEnabled ? "已开启封面单页对齐" : "已关闭封面单页对齐", in: self)
        }

        let cropAction = UIAction(
            title: "智能切白边（放大去框）",
            image: UIImage(systemName: "crop"),
            state: smartCropEnabled ? .on : .off
        ) { [weak self] _ in
            guard let self else { return }
            self.smartCropEnabled.toggle()
            UserDefaults.standard.set(self.smartCropEnabled, forKey: DefaultsKey.smartCrop)
            self.pagedCollectionView.reloadData()
            self.webtoonCollectionView.reloadData()
            self.rebuildTopToolsMenu()
            ToastPresenter.show(self.smartCropEnabled ? "已开启智能切白边" : "已关闭智能切白边", in: self)
        }

        let filmstripAction = UIAction(
            title: "整话缩略图胶片速览（G）",
            image: UIImage(systemName: "square.grid.3x2")
        ) { [weak self] _ in
            self?.presentThumbnailFilmstripSheet()
        }

        let cruiseMenu = makeAutoCruiseMenu()

        let savePageAction = UIAction(
            title: "保存当前页到相册",
            image: UIImage(systemName: "photo.badge.arrow.down")
        ) { [weak self] _ in
            self?.saveCurrentPageToAlbum()
        }

        let cacheCurrentAction = UIAction(
            title: "离线缓存本话",
            image: UIImage(systemName: "arrow.down.circle")
        ) { [weak self] _ in
            self?.cacheCurrentChapterOffline(extraNextCount: 0)
        }

        let cacheBatchAction = UIAction(
            title: "离线缓存本话及后续 5 话",
            image: UIImage(systemName: "arrow.down.doc.fill")
        ) { [weak self] _ in
            self?.cacheCurrentChapterOffline(extraNextCount: 5)
        }

        let switchSourceAction = UIAction(
            title: "一键同名换源阅读",
            image: UIImage(systemName: "arrow.triangle.2.circlepath.circle")
        ) { [weak self] _ in
            self?.presentSwitchSourceSheet()
        }

        topToolsButton.menu = UIMenu(title: "漫画阅读工具", children: [
            UIMenu(title: "速览与巡航", options: .displayInline, children: [filmstripAction, cruiseMenu]),
            UIMenu(title: "排版与显示", options: .displayInline, children: [coverAction, cropAction]),
            UIMenu(title: "离线与保存", options: .displayInline, children: [cacheCurrentAction, cacheBatchAction, savePageAction]),
            switchSourceAction,
        ])
    }

    private func saveCurrentPageToAlbum() {
        guard pages.indices.contains(currentPageIndex),
              let url = resolvedURL(for: pages[currentPageIndex], pageIndex: currentPageIndex) else {
            ToastPresenter.show("当前页面尚未加载", in: self)
            return
        }
        MediaAlbumSaver.saveImage(from: url, from: self)
    }

    private func cacheCurrentChapterOffline(extraNextCount: Int) {
        guard let chapter, !chapter.chapterId.isEmpty else { return }
        let bookKey = chapter.bookId.isEmpty ? comic.id : chapter.bookId
        let token = store.coreState.endpoint?.token
        let currentURLs = pages.enumerated().compactMap { resolvedURL(for: $0.element, pageIndex: $0.offset) }
        ToastPresenter.show(extraNextCount > 0 ? "开始后台离线缓存本话及后续 \(extraNextCount) 话…" : "正在离线缓存本话…", in: self)
        let mode = comic.source
        let bookId = comic.id
        let routes = detail?.routes ?? []
        Task { [weak self] in
            var cachedChapters = 0
            var cachedPages = 0
            let n = await ComicOfflineStore.shared.cacheChapter(
                bookId: bookKey,
                chapterId: chapter.chapterId,
                pageURLs: currentURLs,
                bearerToken: token
            )
            if n > 0 { cachedChapters += 1; cachedPages += n }

            if extraNextCount > 0 {
                let allEps = routes.flatMap(\.episodes)
                if let curIdx = allEps.firstIndex(where: { $0.id == chapter.chapterId }) {
                    let nextEps = Array(allEps.dropFirst(curIdx + 1).prefix(extraNextCount))
                    for ep in nextEps {
                        if let ch = try? await self?.store.comicChapter(mode: mode, bookId: bookId, chapterId: ep.id) {
                            let urls = ch.pages.compactMap { p -> URL? in
                                if let u = URL(string: p.url), u.scheme != nil { return u }
                                return self?.store.coreClient?.tokenizedURL(p.url)
                            }
                            let c = await ComicOfflineStore.shared.cacheChapter(
                                bookId: bookKey,
                                chapterId: ch.chapterId,
                                pageURLs: urls,
                                bearerToken: token
                            )
                            if c > 0 { cachedChapters += 1; cachedPages += c }
                        }
                    }
                }
            }
            await MainActor.run {
                ToastPresenter.show("离线缓存完成：共 \(cachedChapters) 话（\(cachedPages) 页）", in: self)
            }
        }
    }

    private func presentSwitchSourceSheet() {
        let titleQuery = (chapter?.bookTitle.isEmpty == false ? chapter?.bookTitle : nil) ?? comic.title
        guard !titleQuery.isEmpty else { return }
        ToastPresenter.show("正在搜索「\(titleQuery)」的其他漫源…", in: self)
        let mode = comic.source
        let store = self.store
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let sections = try await store.media().search(query: titleQuery, mode: mode, cursor: "")
                let candidates = sections.flatMap(\.items).filter { $0.id != self.comic.id }
                let sheet = UIAlertController(
                    title: "同名换源 · \(titleQuery)",
                    message: candidates.isEmpty ? "其他启用漫源暂未搜到同名漫画，可在漫源管理中开启更多漫源。" : "选择一个结果立即换源继续阅读",
                    preferredStyle: .actionSheet
                )
                for item in candidates.prefix(8) {
                    let sub = item.subtitle.isEmpty ? item.author : item.subtitle
                    let label = sub.isEmpty ? item.title : "\(item.title) · \(sub)"
                    sheet.addAction(UIAlertAction(title: label, style: .default) { [weak self] _ in
                        guard let self else { return }
                        self.autoCruise.stop()
                        self.flushProgress()
                        let store = self.store
                        if let nav = self.navigationController, nav.viewControllers.first !== self {
                            var stack = nav.viewControllers
                            stack.removeLast()
                            stack.append(ComicReaderViewController(comic: item, initialChapterId: nil, detail: nil, store: store))
                            nav.setViewControllers(stack, animated: true)
                        } else if let presenter = self.presentingViewController {
                            self.dismiss(animated: true) {
                                let replacement = ComicReaderViewController(comic: item, initialChapterId: nil, detail: nil, store: store)
                                replacement.installSlideBackTransition()
                                presenter.present(replacement, animated: true)
                            }
                        } else {
                            let replacement = ComicReaderViewController(comic: item, initialChapterId: nil, detail: nil, store: store)
                            replacement.modalPresentationStyle = .fullScreen
                            self.present(replacement, animated: true)
                        }
                    })
                }
                sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
                sheet.popoverPresentationController?.sourceView = self.topToolsButton
                sheet.popoverPresentationController?.sourceRect = self.topToolsButton.bounds
                self.present(sheet, animated: true)
            } catch {
                ToastPresenter.show("搜索换源失败：\(error.localizedDescription)", in: self)
            }
        }
    }

    @objc private func handlePageSliderChanged() {
        let target = Int(round(pageSlider.value))
        guard !pages.isEmpty else { return }
        let clamped = min(max(0, target), pages.count - 1)
        let chapterTitle = chapter?.title ?? ""
        showPageReadout("\(chapterTitle)   \(clamped + 1) / \(pages.count) 页")
    }

    @objc private func handlePageSliderEnded() {
        let target = Int(round(pageSlider.value))
        scrollToPage(target, animated: false)
        scheduleProgressSave()
    }

    @objc private func didTapPageJump() {
        let alert = UIAlertController(title: "跳转到第几页", message: "1 - \(pages.count)，当前第 \(currentPageIndex + 1) 页", preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "页码"
            field.keyboardType = .numberPad
        }
        let go = UIAlertAction(title: "跳转", style: .default) { [weak self, weak alert] _ in
            guard let number = Int(alert?.textFields?.first?.text ?? "") else { return }
            self?.goToPage(number: number)
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(go)
        alert.preferredAction = go
        present(alert, animated: true)
    }

    /// Shows the page numbered from 1, or the nearest there is.
    func goToPage(number: Int) {
        scrollToPage(number - 1, animated: false)
        scheduleProgressSave()
    }

    @objc private func handleDimmerChanged() {
        nightDimmer = min(max(dimmerSlider.value, 0), 0.75)
        UserDefaults.standard.set(nightDimmer, forKey: DefaultsKey.nightDimmer)
        applyDimmerVisual()
    }

    @objc private func didTapPrevChapter() {
        guard let prevId = chapter?.prevId, !prevId.isEmpty else {
            ToastPresenter.show("已经是第一话了", in: self)
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        loadChapter(chapterId: prevId, startAtLastPage: false)
    }

    @objc func didTapNextChapter() {
        guard let nextId = chapter?.nextId, !nextId.isEmpty else {
            ToastPresenter.show("已经是最新一话了", in: self)
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        loadChapter(chapterId: nextId, startAtLastPage: false)
    }

    @objc private func didTapToggleShelf() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let wanted = !store.isCollected(comic)
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.store.setCollectedRemotely(wanted, card: self.comic)
                ToastPresenter.show(wanted ? "已加入书架" : "已移出书架", in: self)
            } catch {
                ToastPresenter.show("操作失败：\(error.localizedDescription)", in: self)
            }
            self.refreshShelfButton()
        }
    }

    @objc private func didTapTOC() {
        let routes = detail?.routes ?? []
        if routes.isEmpty {
            ToastPresenter.show("章节目录加载中，请稍候", in: self)
            loadDetailForTOC()
            return
        }
        let sheetVC = ComicTOCSheetController(
            bookTitle: chapter?.bookTitle.isEmpty == false ? (chapter?.bookTitle ?? comic.title) : comic.title,
            routes: routes,
            currentChapterId: chapter?.chapterId ?? "",
            accentColor: accentColor
        ) { [weak self] episode in
            self?.loadChapter(chapterId: episode.id, startAtLastPage: false)
        }
        let nav = UINavigationController(rootViewController: sheetVC)
        if traitCollection.userInterfaceIdiom == .pad {
            nav.modalPresentationStyle = .formSheet
            nav.preferredContentSize = CGSize(width: 500, height: 680)
        }
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = Theme.Radius.sheet
        }
        present(nav, animated: true)
    }

    @objc private func handleWebtoonSingleTap(_ gesture: UITapGestureRecognizer) {
        setHUDVisible(!isHUDVisible, animated: true)
    }

    @objc private func handleWebtoonDoubleTap(_ gesture: UITapGestureRecognizer) {
        if webtoonZoomScrollView.zoomScale > 1.05 {
            webtoonZoomScrollView.setZoomScale(1.0, animated: true)
        } else {
            let point = gesture.location(in: webtoonZoomContent)
            let scale: CGFloat = 2.2
            let w = webtoonZoomScrollView.bounds.width / scale
            let h = webtoonZoomScrollView.bounds.height / scale
            let rect = CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)
            webtoonZoomScrollView.zoom(to: rect, animated: true)
        }
    }

    private func handlePagedTap(zone: TapZone) {
        if isHUDVisible {
            setHUDVisible(false, animated: true)
            return
        }
        switch zone {
        case .center:
            setHUDVisible(true, animated: true)
        case .left:
            if readingMode.isRTL {
                turnPage(delta: +1)
            } else {
                turnPage(delta: -1)
            }
        case .right:
            if readingMode.isRTL {
                turnPage(delta: -1)
            } else {
                turnPage(delta: +1)
            }
        }
    }

    func turnPage(delta: Int) {
        guard !pages.isEmpty else { return }
        if activeUsesDoubleSpread, !spreadSlots.isEmpty {
            let curSlot = slotIndex(forLogicalPage: currentPageIndex)
            let nextSlot = curSlot + delta
            if spreadSlots.indices.contains(nextSlot) {
                scrollToPage(spreadSlots[nextSlot].primaryIndex, animated: true)
                scheduleProgressSave()
                return
            }
            // Stepped past the first or final double-page spread: cross chapter boundary directly instead of stalling on the right page of the same spread.
            if delta > 0 {
                if let nextId = chapter?.nextId, !nextId.isEmpty {
                    loadChapter(chapterId: nextId, startAtLastPage: false)
                } else {
                    autoCruise.stop()
                    ToastPresenter.show("已经是最后一页了", in: self)
                }
            } else {
                if let prevId = chapter?.prevId, !prevId.isEmpty {
                    loadChapter(chapterId: prevId, startAtLastPage: true)
                } else {
                    ToastPresenter.show("已经是第一页了", in: self)
                }
            }
            return
        }
        let target = currentPageIndex + delta
        if target >= 0 && target < pages.count {
            scrollToPage(target, animated: true)
            scheduleProgressSave()
        } else if delta > 0 {
            if let nextId = chapter?.nextId, !nextId.isEmpty {
                loadChapter(chapterId: nextId, startAtLastPage: false)
            } else {
                ToastPresenter.show("已经是最后一页了", in: self)
            }
        } else {
            if let prevId = chapter?.prevId, !prevId.isEmpty {
                loadChapter(chapterId: prevId, startAtLastPage: true)
            } else {
                ToastPresenter.show("已经是第一页了", in: self)
            }
        }
    }

    private func recordMeasuredImageSize(_ size: CGSize, forPageIndex index: Int) {
        guard size.width > 1, size.height > 1 else { return }
        let aspect = size.height / size.width
        let existing = measuredAspects[index]
        if let existing, abs(existing - aspect) < 0.01 { return }
        measuredAspects[index] = aspect
        if readingMode == .webtoon {
            webtoonCollectionView.collectionViewLayout.invalidateLayout()
        } else if activeUsesDoubleSpread {
            let prev = spreadSlots
            rebuildSpreadSlots()
            if spreadSlots != prev {
                pagedCollectionView.reloadData()
                scrollToPage(currentPageIndex, animated: false)
            }
        }
    }

    private func pageAspectHeightToWidth(at index: Int) -> CGFloat {
        if let measured = measuredAspects[index] {
            return measured
        }
        if pages.indices.contains(index) {
            let p = pages[index]
            if p.width > 0, p.height > 0 {
                return CGFloat(p.height) / CGFloat(p.width)
            }
        }
        return 1.45
    }
}

// MARK: - UICollectionViewDataSource, Delegate, FlowLayout, Prefetching

extension ComicReaderViewController: UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UICollectionViewDataSourcePrefetching, UIGestureRecognizerDelegate {

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === webtoonSingleTap {
            if let touched = touch.view, touched is UIControl {
                return false
            }
        }
        return true
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        if collectionView === pagedCollectionView {
            return spreadSlots.count
        }
        return pages.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        if collectionView === webtoonCollectionView {
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: ComicWebtoonCell.reuseId,
                for: indexPath
            ) as? ComicWebtoonCell else { return UICollectionViewCell() }
            let idx = indexPath.item
            let url = pages.indices.contains(idx) ? resolvedURL(for: pages[idx], pageIndex: idx) : nil
            cell.configure(pageNumber: idx + 1, url: url) { [weak self] size in
                self?.recordMeasuredImageSize(size, forPageIndex: idx)
            }
            return cell
        } else {
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: ComicPagedCell.reuseId,
                for: indexPath
            ) as? ComicPagedCell else { return UICollectionViewCell() }
            let slot = logicalSlot(forDisplay: indexPath.item)
            let indices = slot?.pageIndices ?? [logicalIndex(forDisplay: indexPath.item)]
            let orderedIndices = (readingMode.isRTL && indices.count == 2) ? Array(indices.reversed()) : indices
            let primaryIdx = orderedIndices.first ?? 0
            let secondaryIdx = orderedIndices.count > 1 ? orderedIndices[1] : nil
            let primaryURL = pages.indices.contains(primaryIdx) ? resolvedURL(for: pages[primaryIdx], pageIndex: primaryIdx) : nil
            let secondaryURL = secondaryIdx.flatMap { pages.indices.contains($0) ? resolvedURL(for: pages[$0], pageIndex: $0) : nil }
            cell.configureSpread(
                primaryPageNumber: primaryIdx + 1,
                primaryURL: primaryURL,
                secondaryURL: secondaryURL,
                smartCrop: smartCropEnabled,
                onMeasurePrimary: { [weak self] size in
                    self?.recordMeasuredImageSize(size, forPageIndex: primaryIdx)
                },
                onMeasureSecondary: { [weak self] size in
                    if let sIdx = secondaryIdx {
                        self?.recordMeasuredImageSize(size, forPageIndex: sIdx)
                    }
                },
                onZoneTap: { [weak self] zone in
                    self?.handlePagedTap(zone: zone)
                }
            )
            return cell
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        viewForSupplementaryElementOfKind kind: String,
        at indexPath: IndexPath
    ) -> UICollectionReusableView {
        guard collectionView === webtoonCollectionView,
              kind == UICollectionView.elementKindSectionFooter,
              let footer = collectionView.dequeueReusableSupplementaryView(
                  ofKind: kind,
                  withReuseIdentifier: ComicChapterFooterView.reuseId,
                  for: indexPath
              ) as? ComicChapterFooterView else {
            return UICollectionReusableView()
        }
        footer.configure(
            chapterTitle: chapter?.title ?? "",
            hasPrev: !(chapter?.prevId.isEmpty ?? true),
            hasNext: !(chapter?.nextId.isEmpty ?? true),
            accent: accentColor,
            onPrev: { [weak self] in self?.didTapPrevChapter() },
            onNext: { [weak self] in self?.didTapNextChapter() }
        )
        return footer
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        if collectionView === webtoonCollectionView {
            let width = max(collectionView.bounds.width, 1)
            let ratio = min(max(pageAspectHeightToWidth(at: indexPath.item), 0.25), 8.0)
            return CGSize(width: width, height: ceil(width * ratio))
        }
        return CGSize(width: max(collectionView.bounds.width, 1), height: max(collectionView.bounds.height, 1))
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        referenceSizeForFooterInSection section: Int
    ) -> CGSize {
        guard collectionView === webtoonCollectionView, !pages.isEmpty else { return .zero }
        return CGSize(width: max(collectionView.bounds.width, 1), height: 150)
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        let urls: [URL] = indexPaths.flatMap { ip -> [URL] in
            if collectionView === pagedCollectionView, let slot = logicalSlot(forDisplay: ip.item) {
                return slot.pageIndices.compactMap { idx in
                    pages.indices.contains(idx) ? resolvedURL(for: pages[idx], pageIndex: idx) : nil
                }
            }
            let idx = ip.item
            guard pages.indices.contains(idx), let url = resolvedURL(for: pages[idx], pageIndex: idx) else { return [] }
            return [url]
        }
        guard !urls.isEmpty else { return }
        Task(priority: .utility) {
            await ImagePipeline.shared.prefetch(urls: urls)
        }
    }

    // MARK: - UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        scrollView === webtoonZoomScrollView ? webtoonZoomContent : nil
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        if scrollView === webtoonZoomScrollView {
            webtoonCollectionView.isScrollEnabled = scrollView.zoomScale <= 1.02
        }
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        if scrollView === webtoonZoomScrollView {
            webtoonCollectionView.isScrollEnabled = scale <= 1.02
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        if (scrollView === webtoonCollectionView || scrollView === pagedCollectionView), isHUDVisible {
            setHUDVisible(false, animated: true)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !pages.isEmpty, scrollView === activePages, isLaidOut else { return }
        if scrollView === webtoonCollectionView {
            let centerPoint = CGPoint(
                x: webtoonCollectionView.bounds.midX,
                y: webtoonCollectionView.contentOffset.y + webtoonCollectionView.bounds.height * 0.35
            )
            if let ip = webtoonCollectionView.indexPathForItem(at: centerPoint), ip.item != currentPageIndex {
                currentPageIndex = ip.item
                updateHUDLabels()
                prefetchAhead(from: currentPageIndex)
                scheduleProgressSave()
            }
        } else {
            let width = pagedCollectionView.bounds.width
            guard width > 0 else { return }
            let dIdx = Int(round(pagedCollectionView.contentOffset.x / width))
            let slot = logicalSlot(forDisplay: dIdx)
            if slot?.pageIndices.contains(currentPageIndex) != true {
                let logical = slot?.primaryIndex ?? 0
                if logical != currentPageIndex {
                    currentPageIndex = logical
                    updateHUDLabels()
                    prefetchAhead(from: currentPageIndex)
                    scheduleProgressSave()
                }
            }
        }
    }
}

// MARK: - Webtoon Page Cell

@MainActor
private final class ComicWebtoonCell: UICollectionViewCell {
    static let reuseId = "ComicWebtoonCell"

    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let placeholderLabel = UILabel()
    private let retryButton = UIButton(type: .system)

    private var currentURL: URL?
    private var loadTask: Task<Void, Never>?
    private var onImageLoaded: ((CGSize) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        contentView.backgroundColor = .black

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(imageView)

        spinner.color = UIColor(white: 1, alpha: 0.6)
        spinner.hidesWhenStopped = true

        placeholderLabel.font = Theme.Font.tabularMeta(size: 13, weight: .medium)
        placeholderLabel.textColor = UIColor(white: 1, alpha: 0.45)
        placeholderLabel.textAlignment = .center

        var cfg = UIButton.Configuration.tinted()
        cfg.cornerStyle = .capsule
        cfg.title = "重试"
        cfg.baseForegroundColor = .white
        cfg.baseBackgroundColor = UIColor(white: 1, alpha: 0.2)
        retryButton.configuration = cfg
        retryButton.isHidden = true
        retryButton.addTarget(self, action: #selector(didTapRetry), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [spinner, placeholderLabel, retryButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            stack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        currentURL = nil
        imageView.image = nil
        spinner.stopAnimating()
        placeholderLabel.isHidden = true
        retryButton.isHidden = true
    }

    func configure(pageNumber: Int, url: URL?, onImageLoaded: @escaping (CGSize) -> Void) {
        self.onImageLoaded = onImageLoaded
        self.currentURL = url
        placeholderLabel.text = "第 \(pageNumber) 页"
        loadImage(url: url)
    }

    private func loadImage(url: URL?) {
        loadTask?.cancel()
        retryButton.isHidden = true
        guard let url else {
            imageView.image = nil
            spinner.stopAnimating()
            placeholderLabel.isHidden = false
            return
        }
        if let cached = ImagePipeline.shared.cachedImage(for: url) {
            imageView.image = cached
            spinner.stopAnimating()
            placeholderLabel.isHidden = true
            onImageLoaded?(cached.size)
            return
        }
        imageView.image = nil
        placeholderLabel.isHidden = false
        spinner.startAnimating()
        loadTask = Task { [weak self] in
            do {
                let image = try await ImagePipeline.shared.image(for: url)
                guard !Task.isCancelled, let self, self.currentURL == url else { return }
                self.imageView.image = image
                self.spinner.stopAnimating()
                self.placeholderLabel.isHidden = true
                self.onImageLoaded?(image.size)
            } catch {
                guard !Task.isCancelled, let self, self.currentURL == url else { return }
                self.spinner.stopAnimating()
                self.placeholderLabel.isHidden = false
                self.retryButton.isHidden = false
            }
        }
    }

    @objc private func didTapRetry() {
        loadImage(url: currentURL)
    }
}

// MARK: - Paged Zoomable Cell (LTR / RTL)

@MainActor
private final class ComicPagedCell: UICollectionViewCell, UIScrollViewDelegate {
    static let reuseId = "ComicPagedCell"

    private let scrollView = UIScrollView()
    private let spreadHost = UIView()
    private let imageView = UIImageView()
    private let secondaryImageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let placeholderLabel = UILabel()
    private let retryButton = UIButton(type: .system)

    private var currentURL: URL?
    private var secondaryURL: URL?
    private var loadTask: Task<Void, Never>?
    private var secondaryLoadTask: Task<Void, Never>?
    private var hasSecondaryPage = false
    private var isSmartCropEnabled = false
    private var onMeasurePrimary: ((CGSize) -> Void)?
    private var onMeasureSecondary: ((CGSize) -> Void)?
    private var onZoneTap: ((ComicReaderViewController.TapZone) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        contentView.backgroundColor = .black

        scrollView.backgroundColor = .black
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 3.5
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.delegate = self
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(scrollView)

        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .black
        scrollView.addSubview(imageView)

        spinner.color = UIColor(white: 1, alpha: 0.65)
        spinner.hidesWhenStopped = true

        placeholderLabel.font = Theme.Font.tabularMeta(size: 13, weight: .medium)
        placeholderLabel.textColor = UIColor(white: 1, alpha: 0.48)
        placeholderLabel.textAlignment = .center

        var cfg = UIButton.Configuration.tinted()
        cfg.cornerStyle = .capsule
        cfg.title = "重试"
        cfg.baseForegroundColor = .white
        cfg.baseBackgroundColor = UIColor(white: 1, alpha: 0.2)
        retryButton.configuration = cfg
        retryButton.isHidden = true
        retryButton.addTarget(self, action: #selector(didTapRetry), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [spinner, placeholderLabel, retryButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: contentView.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            stack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if scrollView.zoomScale <= 1.001 {
            spreadHost.frame = scrollView.bounds
            scrollView.contentSize = scrollView.bounds.size
            layoutSpreadImages()
        }
    }

    private func layoutSpreadImages() {
        let bounds = spreadHost.bounds
        let cropScale: CGFloat = isSmartCropEnabled ? 1.06 : 1.0
        if hasSecondaryPage {
            let halfW = bounds.width * 0.5
            imageView.frame = CGRect(x: 0, y: 0, width: halfW, height: bounds.height)
            secondaryImageView.frame = CGRect(x: halfW, y: 0, width: halfW, height: bounds.height)
            secondaryImageView.isHidden = false
        } else {
            imageView.frame = bounds
            secondaryImageView.isHidden = true
        }
        imageView.transform = cropScale > 1.0 ? CGAffineTransform(scaleX: cropScale, y: cropScale) : .identity
        secondaryImageView.transform = cropScale > 1.0 ? CGAffineTransform(scaleX: cropScale, y: cropScale) : .identity
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        secondaryLoadTask?.cancel()
        secondaryLoadTask = nil
        currentURL = nil
        secondaryURL = nil
        hasSecondaryPage = false
        scrollView.zoomScale = 1.0
        imageView.image = nil
        secondaryImageView.image = nil
        secondaryImageView.isHidden = true
        spinner.stopAnimating()
        placeholderLabel.isHidden = true
        retryButton.isHidden = true
    }

    func configure(pageNumber: Int, url: URL?, onZoneTap: @escaping (ComicReaderViewController.TapZone) -> Void) {
        configureSpread(
            primaryPageNumber: pageNumber,
            primaryURL: url,
            secondaryURL: nil,
            smartCrop: false,
            onMeasurePrimary: nil,
            onMeasureSecondary: nil,
            onZoneTap: onZoneTap
        )
    }

    func configureSpread(
        primaryPageNumber: Int,
        primaryURL: URL?,
        secondaryURL: URL?,
        smartCrop: Bool,
        onMeasurePrimary: ((CGSize) -> Void)?,
        onMeasureSecondary: ((CGSize) -> Void)?,
        onZoneTap: @escaping (ComicReaderViewController.TapZone) -> Void
    ) {
        self.onZoneTap = onZoneTap
        self.currentURL = primaryURL
        self.secondaryURL = secondaryURL
        self.hasSecondaryPage = (secondaryURL != nil)
        self.isSmartCropEnabled = smartCrop
        self.onMeasurePrimary = onMeasurePrimary
        self.onMeasureSecondary = onMeasureSecondary
        if spreadHost.superview == nil {
            spreadHost.backgroundColor = .black
            spreadHost.clipsToBounds = true
            scrollView.addSubview(spreadHost)
            imageView.removeFromSuperview()
            spreadHost.addSubview(imageView)
            secondaryImageView.contentMode = .scaleAspectFit
            secondaryImageView.backgroundColor = .black
            spreadHost.addSubview(secondaryImageView)
        }
        scrollView.zoomScale = 1.0
        spreadHost.frame = scrollView.bounds
        layoutSpreadImages()
        placeholderLabel.text = "第 \(primaryPageNumber) 页"
        loadImage(url: primaryURL)
        loadSecondaryImage(url: secondaryURL)
    }

    private func loadSecondaryImage(url: URL?) {
        secondaryLoadTask?.cancel()
        guard let url else {
            secondaryImageView.image = nil
            secondaryImageView.isHidden = true
            return
        }
        secondaryImageView.isHidden = false
        if let cached = ImagePipeline.shared.cachedImage(for: url) {
            secondaryImageView.image = cached
            onMeasureSecondary?(cached.size)
            return
        }
        secondaryImageView.image = nil
        secondaryLoadTask = Task { [weak self] in
            if let image = try? await ImagePipeline.shared.image(for: url) {
                guard !Task.isCancelled, let self, self.secondaryURL == url else { return }
                self.secondaryImageView.image = image
                self.onMeasureSecondary?(image.size)
            }
        }
    }

    private func loadImage(url: URL?) {
        loadTask?.cancel()
        retryButton.isHidden = true
        guard let url else {
            imageView.image = nil
            spinner.stopAnimating()
            placeholderLabel.isHidden = false
            return
        }
        if let cached = ImagePipeline.shared.cachedImage(for: url) {
            imageView.image = cached
            onMeasurePrimary?(cached.size)
            spinner.stopAnimating()
            placeholderLabel.isHidden = true
            return
        }
        imageView.image = nil
        placeholderLabel.isHidden = false
        spinner.startAnimating()
        loadTask = Task { [weak self] in
            do {
                let image = try await ImagePipeline.shared.image(for: url)
                guard !Task.isCancelled, let self, self.currentURL == url else { return }
                self.imageView.image = image
                self.onMeasurePrimary?(image.size)
                self.spinner.stopAnimating()
                self.placeholderLabel.isHidden = true
            } catch {
                guard !Task.isCancelled, let self, self.currentURL == url else { return }
                self.spinner.stopAnimating()
                self.placeholderLabel.isHidden = false
                self.retryButton.isHidden = false
            }
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        spreadHost.superview != nil ? spreadHost : imageView
    }

    @objc private func didTapRetry() {
        loadImage(url: currentURL)
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if scrollView.zoomScale > 1.05 {
            scrollView.setZoomScale(1.0, animated: true)
        } else {
            let point = gesture.location(in: imageView)
            let scale: CGFloat = 2.2
            let w = scrollView.bounds.width / scale
            let h = scrollView.bounds.height / scale
            scrollView.zoom(to: CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h), animated: true)
        }
    }

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        let x = gesture.location(in: contentView).x
        let width = max(contentView.bounds.width, 1)
        if x < width * 0.28 {
            onZoneTap?(.left)
        } else if x > width * 0.72 {
            onZoneTap?(.right)
        } else {
            onZoneTap?(.center)
        }
    }
}

// MARK: - Webtoon Seamless Chapter Footer

@MainActor
private final class ComicChapterFooterView: UICollectionReusableView {
    static let reuseId = "ComicChapterFooterView"

    private let titleLabel = UILabel()
    private let prevButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)
    private var onPrev: (() -> Void)?
    private var onNext: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black

        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = UIColor(white: 1, alpha: 0.56)
        titleLabel.textAlignment = .center

        prevButton.addTarget(self, action: #selector(didTapPrev), for: .touchUpInside)
        nextButton.addTarget(self, action: #selector(didTapNext), for: .touchUpInside)

        let buttons = UIStackView(arrangedSubviews: [prevButton, nextButton])
        buttons.axis = .horizontal
        buttons.distribution = .fillEqually
        buttons.spacing = 12

        let stack = UIStackView(arrangedSubviews: [titleLabel, buttons])
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            prevButton.heightAnchor.constraint(equalToConstant: 44),
            nextButton.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        chapterTitle: String,
        hasPrev: Bool,
        hasNext: Bool,
        accent: UIColor,
        onPrev: @escaping () -> Void,
        onNext: @escaping () -> Void
    ) {
        self.onPrev = onPrev
        self.onNext = onNext
        titleLabel.text = chapterTitle.isEmpty ? "本话已读完" : "「\(chapterTitle)」已读完"

        var prevCfg = UIButton.Configuration.filled()
        prevCfg.cornerStyle = .capsule
        prevCfg.baseBackgroundColor = UIColor(white: 1, alpha: 0.14)
        prevCfg.baseForegroundColor = .white
        prevCfg.title = "上一话"
        prevButton.configuration = prevCfg
        prevButton.isEnabled = hasPrev
        prevButton.alpha = hasPrev ? 1 : 0.4

        var nextCfg = UIButton.Configuration.filled()
        nextCfg.cornerStyle = .capsule
        nextCfg.baseBackgroundColor = hasNext ? accent : UIColor(white: 1, alpha: 0.12)
        nextCfg.baseForegroundColor = .white
        nextCfg.title = hasNext ? "继续看下一话" : "已是最新话"
        nextButton.configuration = nextCfg
        nextButton.isEnabled = hasNext
        nextButton.alpha = hasNext ? 1 : 0.5
    }

    @objc private func didTapPrev() { onPrev?() }
    @objc private func didTapNext() { onNext?() }
}

// MARK: - Chapter TOC Sheet (Grouped Routes)

@MainActor
private final class ComicTOCSheetController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    private let bookTitle: String
    private let routes: [MediaRoute]
    private let currentChapterId: String
    private let accentColor: UIColor
    private let onSelect: (EpisodeItem) -> Void

    private var selectedRouteIndex: Int = 0
    private var isReversed: Bool = false

    private let routeControl = UISegmentedControl()
    private let tableView = UITableView(frame: .zero, style: .plain)

    private var currentEpisodes: [EpisodeItem] {
        guard routes.indices.contains(selectedRouteIndex) else { return [] }
        let base = routes[selectedRouteIndex].episodes
        return isReversed ? Array(base.reversed()) : base
    }

    init(
        bookTitle: String,
        routes: [MediaRoute],
        currentChapterId: String,
        accentColor: UIColor,
        onSelect: @escaping (EpisodeItem) -> Void
    ) {
        self.bookTitle = bookTitle
        self.routes = routes
        self.currentChapterId = currentChapterId
        self.accentColor = accentColor
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
        if let hit = routes.firstIndex(where: { $0.episodes.contains(where: { $0.id == currentChapterId }) }) {
            selectedRouteIndex = hit
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.canvas
        navigationItem.title = "目录 · \(bookTitle)"
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "关闭", style: .plain, target: self, action: #selector(didTapClose))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "倒序", style: .plain, target: self, action: #selector(didTapToggleOrder))

        var topAnchorView: NSLayoutYAxisAnchor = view.safeAreaLayoutGuide.topAnchor
        if routes.count > 1 {
            for (idx, route) in routes.enumerated() {
                routeControl.insertSegment(withTitle: route.name.isEmpty ? "分组 \(idx + 1)" : route.name, at: idx, animated: false)
            }
            routeControl.selectedSegmentIndex = selectedRouteIndex
            routeControl.addTarget(self, action: #selector(didChangeRoute), for: .valueChanged)
            routeControl.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(routeControl)
            NSLayoutConstraint.activate([
                routeControl.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
                routeControl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
                routeControl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            ])
            topAnchorView = routeControl.bottomAnchor
        }

        tableView.backgroundColor = Theme.canvas
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "ChapterCell")
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: topAnchorView, constant: routes.count > 1 ? 10 : 0),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    @objc private func didTapClose() {
        dismiss(animated: true)
    }

    @objc private func didTapToggleOrder() {
        isReversed.toggle()
        navigationItem.rightBarButtonItem?.title = isReversed ? "正序" : "倒序"
        tableView.reloadData()
    }

    @objc private func didChangeRoute() {
        selectedRouteIndex = routeControl.selectedSegmentIndex
        tableView.reloadData()
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        currentEpisodes.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "ChapterCell", for: indexPath)
        let ep = currentEpisodes[indexPath.row]
        let isCurrent = !currentChapterId.isEmpty && ep.id == currentChapterId
        var cfg = cell.defaultContentConfiguration()
        cfg.text = ep.title.isEmpty ? "第 \(ep.index + 1) 话" : ep.title
        cfg.textProperties.font = .systemFont(ofSize: 15, weight: isCurrent ? .semibold : .regular)
        cfg.textProperties.color = isCurrent ? accentColor : Theme.textPrimary
        cfg.secondaryText = isCurrent ? "正在阅读" : nil
        cfg.secondaryTextProperties.color = accentColor
        cell.contentConfiguration = cfg
        cell.backgroundColor = Theme.surface
        cell.accessoryType = isCurrent ? .checkmark : .none
        cell.tintColor = accentColor
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let ep = currentEpisodes[indexPath.row]
        dismiss(animated: true) { [onSelect] in
            onSelect(ep)
        }
    }
}

extension ComicReaderViewController: UIPencilInteractionDelegate {
    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        handleNextComicKey()
    }
}
