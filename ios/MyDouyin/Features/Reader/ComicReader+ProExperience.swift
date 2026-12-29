import QuartzCore
import UIKit

// MARK: - Comic Auto-Scroll / Auto-Page Cruise & Thumbnail Filmstrip Sheet

enum ComicAutoCruiseSpeed: Int, CaseIterable {
    case off = 0
    case relaxed = 1
    case standard = 2
    case brisk = 3

    var label: String {
        switch self {
        case .off: return "关闭"
        case .relaxed: return "舒缓"
        case .standard: return "标准"
        case .brisk: return "畅快"
        }
    }

    /// Pixels per second in vertical webtoon mode.
    var webtoonPointsPerSecond: CGFloat {
        switch self {
        case .off: return 0
        case .relaxed: return 64
        case .standard: return 116
        case .brisk: return 188
        }
    }

    /// Seconds per page turn in paged / double-spread mode.
    var pagedIntervalSeconds: TimeInterval {
        switch self {
        case .off: return 0
        case .relaxed: return 10.0
        case .standard: return 6.5
        case .brisk: return 4.0
        }
    }

    var nextCycled: ComicAutoCruiseSpeed {
        let all = Self.allCases
        let idx = all.firstIndex(of: self) ?? 0
        return all[(idx + 1) % all.count]
    }
}

@MainActor
private final class ComicCruiseLinkProxy: NSObject {
    private weak var owner: ComicAutoCruiseController?

    init(_ owner: ComicAutoCruiseController) {
        self.owner = owner
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let owner else {
            link.invalidate()
            return
        }
        owner.stepDisplayLink(link)
    }
}

/// Hands-free auto-scroll (60/120Hz smooth subpixel glide for webtoon) and timed page-turn cruise
/// for paged/double-spread manga, pausing automatically while the user touches or drags the canvas.
@MainActor
final class ComicAutoCruiseController {
    private weak var reader: ComicReaderViewController?
    private(set) var speed: ComicAutoCruiseSpeed = .off
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var pagedElapsed: TimeInterval = 0

    init(reader: ComicReaderViewController) {
        self.reader = reader
    }

    var isActive: Bool { speed != .off }

    func setSpeed(_ next: ComicAutoCruiseSpeed) {
        guard speed != next else { return }
        speed = next
        lastTimestamp = 0
        pagedElapsed = 0
        if next == .off {
            stopLink()
        } else {
            startLinkIfNeeded()
        }
    }

    func stop() {
        speed = .off
        stopLink()
    }

    private func startLinkIfNeeded() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: ComicCruiseLinkProxy(self), selector: #selector(ComicCruiseLinkProxy.tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopLink() {
        displayLink?.invalidate()
        displayLink = nil
        lastTimestamp = 0
        pagedElapsed = 0
    }

    fileprivate func stepDisplayLink(_ link: CADisplayLink) {
        guard let reader, speed != .off, reader.viewIfLoaded?.window != nil else {
            stop()
            return
        }
        let now = link.timestamp
        guard lastTimestamp > 0 else {
            lastTimestamp = now
            return
        }
        let dt = min(max(now - lastTimestamp, 0), 0.1)
        lastTimestamp = now

        let activeScroll = reader.readingMode == .webtoon ? reader.webtoonCollectionView! : reader.pagedCollectionView!
        if activeScroll.isTracking || activeScroll.isDragging || activeScroll.isDecelerating {
            pagedElapsed = 0
            return
        }

        if reader.readingMode == .webtoon {
            let maxY = max(0, activeScroll.contentSize.height - activeScroll.bounds.height)
            guard maxY > 1 else { return }
            let nextY = activeScroll.contentOffset.y + speed.webtoonPointsPerSecond * CGFloat(dt)
            if nextY < maxY - 0.5 {
                activeScroll.contentOffset = CGPoint(x: activeScroll.contentOffset.x, y: nextY)
            } else {
                activeScroll.contentOffset = CGPoint(x: activeScroll.contentOffset.x, y: maxY)
                pagedElapsed += dt
                if pagedElapsed >= 1.8 {
                    pagedElapsed = 0
                    reader.advanceCruiseAtChapterBoundary()
                }
            }
        } else {
            pagedElapsed += dt
            let interval = speed.pagedIntervalSeconds
            if interval > 0, pagedElapsed >= interval {
                pagedElapsed = 0
                reader.turnPage(delta: 1)
            }
        }
    }
}

// MARK: - ComicReaderViewController Pro Extension

extension ComicReaderViewController {
    @objc func handleToggleAutoCruiseKey() {
        let next = autoCruise.speed.nextCycled
        applyAutoCruiseSpeed(next)
    }

    @objc func handleOpenFilmstripKey() {
        presentThumbnailFilmstripSheet()
    }

    func applyAutoCruiseSpeed(_ next: ComicAutoCruiseSpeed) {
        autoCruise.setSpeed(next)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        rebuildTopToolsMenu()
        if next == .off {
            ToastPresenter.show("已关闭自动翻页巡航", in: self)
        } else {
            let modeDesc = readingMode == .webtoon ? "平滑自动滚屏" : "定时自动翻页"
            ToastPresenter.show("自动巡航：\(next.label)（\(modeDesc)，触屏自动避让）", in: self)
        }
    }

    func advanceCruiseAtChapterBoundary() {
        if let nextId = chapter?.nextId, !nextId.isEmpty {
            didTapNextChapter()
        } else {
            autoCruise.stop()
            rebuildTopToolsMenu()
            ToastPresenter.show("已读完本话末尾，自动巡航已停止", in: self)
        }
    }

    func makeAutoCruiseMenu() -> UIMenu {
        let current = autoCruise.speed
        let items = ComicAutoCruiseSpeed.allCases.map { option in
            UIAction(
                title: option == .off ? "关闭自动巡航" : "\(option.label)档巡航",
                state: option == current ? .on : .off
            ) { [weak self] _ in
                self?.applyAutoCruiseSpeed(option)
            }
        }
        let subtitle = current == .off ? "解放双手（A）" : "运行中 · \(current.label)"
        return UIMenu(
            title: "自动巡航 · \(subtitle)",
            image: UIImage(systemName: "play.circle"),
            children: items
        )
    }

    func presentThumbnailFilmstripSheet() {
        guard !pages.isEmpty else {
            ToastPresenter.show("当前章节页面尚未加载", in: self)
            return
        }
        let urls: [URL?] = pages.enumerated().map { idx, p in
            resolvedURL(for: p, pageIndex: idx)
        }
        let filmstrip = ComicFilmstripSheetController(
            chapterTitle: chapter?.title.isEmpty == false ? (chapter?.title ?? comic.title) : comic.title,
            pageURLs: urls,
            currentPageIndex: currentPageIndex,
            accentColor: accentColor
        ) { [weak self] pickedIndex in
            guard let self else { return }
            self.scrollToPage(pickedIndex, animated: false)
            self.scheduleProgressSave()
        }
        let nav = UINavigationController(rootViewController: filmstrip)
        if traitCollection.userInterfaceIdiom == .pad {
            nav.modalPresentationStyle = .formSheet
            nav.preferredContentSize = CGSize(width: 640, height: 680)
        }
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = Theme.LiquidGlass.Radius.sheet
        }
        present(nav, animated: true)
    }
}

// MARK: - Thumbnail Filmstrip Grid Sheet

@MainActor
final class ComicFilmstripSheetController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    private let chapterTitle: String
    private let pageURLs: [URL?]
    private let currentPageIndex: Int
    private let accentColor: UIColor
    private let onSelectPage: (Int) -> Void

    private var collectionView: UICollectionView!
    private var didScrollToCurrent = false

    init(
        chapterTitle: String,
        pageURLs: [URL?],
        currentPageIndex: Int,
        accentColor: UIColor,
        onSelectPage: @escaping (Int) -> Void
    ) {
        self.chapterTitle = chapterTitle
        self.pageURLs = pageURLs
        self.currentPageIndex = min(max(0, currentPageIndex), max(pageURLs.count - 1, 0))
        self.accentColor = accentColor
        self.onSelectPage = onSelectPage
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "\(chapterTitle) · 共 \(pageURLs.count) 页"
        view.backgroundColor = Theme.canvas
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "关闭",
            style: .done,
            target: self,
            action: #selector(didTapClose)
        )

        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 10
        layout.minimumLineSpacing = 14
        layout.sectionInset = UIEdgeInsets(top: 14, left: 16, bottom: 24, right: 16)

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(ComicFilmstripThumbCell.self, forCellWithReuseIdentifier: ComicFilmstripThumbCell.reuseId)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if !didScrollToCurrent, collectionView.bounds.width > 0, pageURLs.indices.contains(currentPageIndex) {
            didScrollToCurrent = true
            collectionView.layoutIfNeeded()
            collectionView.scrollToItem(
                at: IndexPath(item: currentPageIndex, section: 0),
                at: .centeredVertically,
                animated: false
            )
        }
    }

    @objc private func didTapClose() {
        dismiss(animated: true)
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        pageURLs.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: ComicFilmstripThumbCell.reuseId,
            for: indexPath
        ) as! ComicFilmstripThumbCell
        cell.configure(
            pageNumber: indexPath.item + 1,
            url: pageURLs[indexPath.item],
            isCurrent: indexPath.item == currentPageIndex,
            accentColor: accentColor
        )
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let picked = indexPath.item
        dismiss(animated: true) { [onSelectPage] in
            onSelectPage(picked)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        let width = max(collectionView.bounds.width - 32, 260)
        let columns: CGFloat = width >= 560 ? 4 : 3
        let itemWidth = floor((width - (columns - 1) * 10) / columns)
        return CGSize(width: itemWidth, height: floor(itemWidth * 1.42) + 24)
    }
}

@MainActor
private final class ComicFilmstripThumbCell: UICollectionViewCell {
    static let reuseId = "ComicFilmstripThumbCell"

    private let imageContainer = UIView()
    private let imageView = UIImageView()
    private let numberLabel = UILabel()
    private var currentURL: URL?
    private var loadTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageContainer.backgroundColor = Theme.surfaceElevated
        imageContainer.applyContinuousCorners(10)
        imageContainer.clipsToBounds = true
        imageContainer.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(imageContainer)

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageContainer.addSubview(imageView)

        numberLabel.font = Theme.Font.tabularMeta(size: 12, weight: .semibold)
        numberLabel.textAlignment = .center
        numberLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(numberLabel)

        NSLayoutConstraint.activate([
            imageContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageContainer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageContainer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -22),

            imageView.topAnchor.constraint(equalTo: imageContainer.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: imageContainer.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: imageContainer.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: imageContainer.bottomAnchor),

            numberLabel.topAnchor.constraint(equalTo: imageContainer.bottomAnchor, constant: 4),
            numberLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            numberLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        ])
        enablePadPointerInteraction(style: .lift)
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
    }

    func configure(pageNumber: Int, url: URL?, isCurrent: Bool, accentColor: UIColor) {
        numberLabel.text = isCurrent ? "当前 · 第 \(pageNumber) 页" : "第 \(pageNumber) 页"
        numberLabel.textColor = isCurrent ? accentColor : Theme.textSecondary
        imageContainer.layer.borderWidth = isCurrent ? 2.5 : 0.5
        imageContainer.layer.borderColor = (isCurrent ? accentColor : Theme.hairline).cgColor

        currentURL = url
        guard let url else {
            imageView.image = nil
            return
        }
        if let cached = ImagePipeline.shared.cachedImage(for: url) {
            imageView.image = cached
            return
        }
        loadTask = Task { [weak self] in
            if let img = try? await ImagePipeline.shared.image(for: url),
               !Task.isCancelled,
               self?.currentURL == url {
                self?.imageView.image = img
            }
        }
    }
}
