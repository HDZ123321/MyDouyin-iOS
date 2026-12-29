import ObjectiveC
import Photos
import UIKit
import UniformTypeIdentifiers

/// Signature MyDouyin navigation bar pill showing the active mode's official porcelain icon,
/// name, accent status dot, and disclosure chevron on a StyleKit Liquid Glass capsule.
@MainActor
final class ModeSwitcherPill: UIControl {
    var menuProvider: (() -> UIMenu?)?

    private let glassView = LiquidGlassSurfaceView(variant: .tintedChrome, isCapsule: true, interactive: true)
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let accentDot = UIView()
    private let chevronView = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        backgroundColor = .clear

        glassView.isUserInteractionEnabled = false
        glassView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassView)

        iconView.contentMode = .scaleAspectFit
        iconView.applyContinuousCorners(7)
        iconView.clipsToBounds = true
        iconView.isUserInteractionEnabled = false
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.isUserInteractionEnabled = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        accentDot.layer.cornerRadius = 3
        accentDot.isUserInteractionEnabled = false
        accentDot.translatesAutoresizingMaskIntoConstraints = false

        let chevronConfig = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        chevronView.image = UIImage(systemName: "chevron.down", withConfiguration: chevronConfig)
        chevronView.tintColor = Theme.textSecondary
        chevronView.isUserInteractionEnabled = false
        chevronView.translatesAutoresizingMaskIntoConstraints = false

        let host = glassView.contentView
        host.addSubview(iconView)
        host.addSubview(titleLabel)
        host.addSubview(accentDot)
        host.addSubview(chevronView)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 40),

            glassView.topAnchor.constraint(equalTo: topAnchor),
            glassView.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassView.bottomAnchor.constraint(equalTo: bottomAnchor),

            iconView.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 8),
            iconView.centerYAnchor.constraint(equalTo: host.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: host.centerYAnchor),

            accentDot.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6),
            accentDot.centerYAnchor.constraint(equalTo: host.centerYAnchor),
            accentDot.widthAnchor.constraint(equalToConstant: 6),
            accentDot.heightAnchor.constraint(equalToConstant: 6),

            chevronView.leadingAnchor.constraint(equalTo: accentDot.trailingAnchor, constant: 5),
            chevronView.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -12),
            chevronView.centerYAnchor.constraint(equalTo: host.centerYAnchor),
        ])

        isContextMenuInteractionEnabled = true
        enablePadPointerInteraction(style: .highlight)
    }

    override var isHighlighted: Bool {
        didSet {
            animateLiquidPress(isHighlighted)
        }
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let menu = menuProvider?() else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }

    func configure(mode: ModeID) {
        ModeIcon.apply(mode, to: iconView)
        titleLabel.text = mode.label
        accentDot.backgroundColor = Theme.accent(for: mode)
        accessibilityLabel = "当前模式 \(mode.label)，点击切换平台"
    }
}

/// Clean section header used inside compositional collection views.
@MainActor
final class ShelfSectionHeaderView: UICollectionReusableView {
    static let reuseId = "ShelfSectionHeaderView"

    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let actionButton = UIButton(type: .system)
    private var actionHandler: (() -> Void)?
    /// A second action, before the first.
    private let secondButton = UIButton(type: .system)
    private var secondHandler: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)

        titleLabel.font = Theme.Font.sectionTitle()
        titleLabel.textColor = Theme.textPrimary
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.font = Theme.Font.caption()
        subtitleLabel.textColor = Theme.textSecondary
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        actionButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        actionButton.addTarget(self, action: #selector(didTapAction), for: .touchUpInside)
        secondButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        secondButton.addAction(UIAction { [weak self] _ in self?.secondHandler?() }, for: .touchUpInside)

        let actions = UIStackView(arrangedSubviews: [secondButton, actionButton])
        actions.spacing = 16
        actions.translatesAutoresizingMaskIntoConstraints = false

        addSubview(titleLabel)
        addSubview(subtitleLabel)
        addSubview(actions)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6),

            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            subtitleLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -8),

            actions.trailingAnchor.constraint(equalTo: trailingAnchor),
            actions.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func didTapAction() {
        actionHandler?()
    }

    func configure(
        title: String, subtitle: String = "", actionTitle: String? = nil, accent: UIColor? = nil, onAction: (() -> Void)? = nil,
        secondTitle: String? = nil, onSecond: (() -> Void)? = nil
    ) {
        secondButton.isHidden = secondTitle == nil
        secondButton.setTitle(secondTitle, for: .normal)
        secondButton.setTitleColor(accent ?? Theme.textSecondary, for: .normal)
        secondHandler = onSecond
        titleLabel.text = title
        subtitleLabel.text = subtitle
        subtitleLabel.isHidden = subtitle.isEmpty
        actionHandler = onAction
        if let actionTitle {
            actionButton.isHidden = false
            actionButton.setTitle(actionTitle, for: .normal)
            actionButton.setTitleColor(accent ?? Theme.textSecondary, for: .normal)
        } else {
            actionButton.isHidden = true
        }
    }
}

/// Reusable horizontal selectable chip cell for channel strips and filters.
@MainActor
final class FilterChipCell: UICollectionViewCell {
    static let reuseId = "FilterChipCell"

    private let titleLabel = UILabel()
    private let dotView = UIView()
    private var stack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.applyContinuousCorners(16)
        contentView.layer.borderWidth = 1.0 / UIScreen.main.scale

        dotView.layer.cornerRadius = 3
        dotView.isHidden = true
        dotView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dotView.widthAnchor.constraint(equalToConstant: 6),
            dotView.heightAnchor.constraint(equalToConstant: 6),
        ])

        titleLabel.font = .systemFont(ofSize: 14, weight: .medium)
        titleLabel.textAlignment = .center

        stack = UIStackView(arrangedSubviews: [dotView, titleLabel])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 7),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -7),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
        ])
        enablePadPointerInteraction(style: .highlight)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isHighlighted: Bool {
        didSet {
            contentView.animateLiquidPress(isHighlighted)
        }
    }

    func configure(title: String, selected: Bool, accent: UIColor, dotColor: UIColor? = nil, inkOnAccent: UIColor = .white) {
        titleLabel.text = title
        if let dotColor {
            dotView.isHidden = false
            dotView.backgroundColor = selected ? inkOnAccent : dotColor
        } else {
            dotView.isHidden = true
        }

        if selected {
            contentView.backgroundColor = accent
            contentView.layer.borderColor = UIColor.clear.cgColor
            titleLabel.textColor = inkOnAccent
            titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        } else {
            contentView.backgroundColor = Theme.LiquidGlass.tintedSurface
            contentView.layer.borderColor = Theme.LiquidGlass.edgeStroke.resolvedColor(with: traitCollection).cgColor
            titleLabel.textColor = Theme.textSecondary
            titleLabel.font = .systemFont(ofSize: 14, weight: .medium)
        }
    }
}

/// Crisp floating Liquid Glass toast notification banner anchored near the bottom.
/// On iPad regular layouts, constrains horizontally inside the main content area (<= 520pt)
/// so long messages never cut across the floating glass sidebar. Error toasts stay longer
/// and can be tapped to copy the full diagnostic text.
@MainActor
final class ToastPresenter {
    private static let errorHints = ["失败", "错误", "拒绝", "超时", "异常", "error", "blocked", "timeout", "failed"]

    static func show(_ message: String, in viewController: UIViewController?) {
        guard let window = viewController?.view.window else { return }
        let lower = message.lowercased()
        let isErrorLike = errorHints.contains { lower.contains($0) } || message.count > 44

        let pill = LiquidGlassSurfaceView(variant: .transientSheet, isCapsule: !isErrorLike, interactive: isErrorLike)
        if isErrorLike {
            pill.fixedCornerRadius = 18
        }
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.alpha = 0
        pill.transform = CGAffineTransform(translationX: 0, y: 14).scaledBy(x: 0.96, y: 0.96)
        pill.isUserInteractionEnabled = isErrorLike

        let label = UILabel()
        label.text = isErrorLike ? "\(message)\n轻点复制详情" : message
        label.font = .systemFont(ofSize: 13.5, weight: .medium)
        label.textColor = Theme.textPrimary
        label.numberOfLines = isErrorLike ? 4 : 2
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        pill.contentView.addSubview(label)

        if isErrorLike {
            let tap = ToastCopyTapGesture(message: message)
            pill.addGestureRecognizer(tap)
        }

        window.addSubview(pill)

        // Anchor to main content area on iPad so toasts stay centered beside the sidebar.
        let contentFrame: CGRect = {
            if let shell = window.rootViewController as? MainShellController,
               let rect = shell.toastContentFrame(in: window) {
                return rect
            }
            return window.bounds
        }()
        let centerOffsetX = contentFrame.midX - window.bounds.midX
        let maxPillWidth = min(max(contentFrame.width - 48, 220), 520)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: pill.contentView.topAnchor, constant: 11),
            label.bottomAnchor.constraint(equalTo: pill.contentView.bottomAnchor, constant: -11),
            label.leadingAnchor.constraint(equalTo: pill.contentView.leadingAnchor, constant: 18),
            label.trailingAnchor.constraint(equalTo: pill.contentView.trailingAnchor, constant: -18),

            pill.centerXAnchor.constraint(equalTo: window.centerXAnchor, constant: centerOffsetX),
            pill.bottomAnchor.constraint(equalTo: window.safeAreaLayoutGuide.bottomAnchor, constant: -76),
            pill.widthAnchor.constraint(lessThanOrEqualToConstant: maxPillWidth),
        ])

        let enterDuration = UIAccessibility.isReduceMotionEnabled ? 0.14 : Theme.LiquidGlass.Motion.releaseDuration
        if UIAccessibility.isReduceMotionEnabled {
            pill.transform = .identity
            UIView.animate(withDuration: enterDuration) { pill.alpha = 1 }
        } else {
            UIView.animate(
                withDuration: enterDuration,
                delay: 0,
                usingSpringWithDamping: Theme.LiquidGlass.Motion.releaseDamping,
                initialSpringVelocity: Theme.LiquidGlass.Motion.releaseVelocity,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                pill.alpha = 1
                pill.transform = .identity
            }
        }
        let holdDelay: TimeInterval = isErrorLike ? 3.8 : 1.85
        UIView.animate(withDuration: 0.22, delay: holdDelay, options: [.curveEaseIn, .allowUserInteraction]) {
            pill.alpha = 0
            if !UIAccessibility.isReduceMotionEnabled {
                pill.transform = CGAffineTransform(translationX: 0, y: 8).scaledBy(x: 0.98, y: 0.98)
            }
        } completion: { _ in
            pill.removeFromSuperview()
        }
    }
}

@MainActor
private final class ToastCopyTapGesture: UITapGestureRecognizer {
    private let copyPayload: String

    init(message: String) {
        self.copyPayload = message
        super.init(target: nil, action: nil)
        addTarget(self, action: #selector(handleCopy))
    }

    @objc private func handleCopy() {
        UIPasteboard.general.string = copyPayload
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}

// MARK: - Unified Photo / Video Album Saver

@MainActor
enum MediaAlbumSaver {
    static func saveImage(_ image: UIImage, from presenter: UIViewController?) {
        Task {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                ToastPresenter.show("请在系统设置中允许 MyDouyin 访问相册", in: presenter)
                return
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAsset(from: image)
                }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                ToastPresenter.show("已保存高清原图到相册", in: presenter)
            } catch {
                ToastPresenter.show("保存图片失败：\(error.localizedDescription)", in: presenter)
            }
        }
    }

    static func saveImage(from url: URL, from presenter: UIViewController?) {
        Task {
            do {
                let image = try await ImagePipeline.shared.image(for: url)
                saveImage(image, from: presenter)
            } catch {
                ToastPresenter.show("加载原图失败：\(error.localizedDescription)", in: presenter)
            }
        }
    }

    static func saveVideo(from remoteURL: URL, headers: [String: String] = [:], from presenter: UIViewController?) {
        ToastPresenter.show("正在下载原画视频到相册…", in: presenter)
        Task {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                ToastPresenter.show("请在系统设置中允许 MyDouyin 访问相册", in: presenter)
                return
            }
            do {
                let localURL: URL
                var shouldCleanup = false
                if remoteURL.isFileURL {
                    localURL = remoteURL
                } else {
                    var req = URLRequest(url: remoteURL)
                    for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                    let (tmpURL, response) = try await URLSession.shared.download(for: req)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        throw ImagePipelineError.badStatus(http.statusCode)
                    }
                    let dst = FileManager.default.temporaryDirectory
                        .appendingPathComponent("mydouyin-save-\(UUID().uuidString).mp4")
                    try? FileManager.default.removeItem(at: dst)
                    try FileManager.default.moveItem(at: tmpURL, to: dst)
                    localURL = dst
                    shouldCleanup = true
                }
                defer {
                    if shouldCleanup { try? FileManager.default.removeItem(at: localURL) }
                }
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: localURL)
                }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                ToastPresenter.show("已保存原画视频到相册", in: presenter)
            } catch {
                ToastPresenter.show("保存视频失败：\(error.localizedDescription)", in: presenter)
            }
        }
    }
}

/// A vertical gradient that is its own layer, so Auto Layout keeps it the size of
/// whatever it is pinned to. A bare CAGradientLayer framed from another view's bounds
/// goes stale when that view resizes in a later pass (the long player's scrim stayed at
/// the old 16:9 stage height and left a dark band across 4:3 and vertical videos).
@MainActor
final class GradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    var gradientLayer: CAGradientLayer { layer as! CAGradientLayer }

    init(colors: [UIColor] = [], locations: [NSNumber]? = nil) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        translatesAutoresizingMaskIntoConstraints = false
        gradientLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        gradientLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        gradientLayer.colors = colors.map(\.cgColor)
        gradientLayer.locations = locations
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func pin(to view: UIView) {
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: view.topAnchor),
            leadingAnchor.constraint(equalTo: view.leadingAnchor),
            trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }
}

// MARK: - StyleKit Liquid Glass Surface Engine

enum LiquidGlassVariant: Sendable {
    /// Level 1 clear glass over media, photos, or dark cinema canvases.
    case clearOnMedia
    /// Level 2 tinted glass for floating navigation, sidebars, search pills, and audio bars.
    case tintedChrome
    /// Level 2 denser tinted glass for transient sheets, menus, and HUD pills.
    case transientSheet
}

/// Reusable Liquid Glass container implementing StyleKit's liquid-glass specification:
/// - Native `UIGlassEffect` optical refraction on iOS / iPadOS 26+ (interactive curvature & rim glint)
/// - Multi-layer calibrated frosted glass + Salt Mist neutral tint + 1px directional top glint +
///   curved rim specular highlight + quiet ambient shadow on iOS / iPadOS 15–25
/// - Automatic high-contrast solid fallback when `UIAccessibility.isReduceTransparencyEnabled` is on
/// - Independent 2pt Sage Focus ring for iPad hardware keyboard focus
@MainActor
final class LiquidGlassSurfaceView: UIView {

    let contentView = UIView()

    var variant: LiquidGlassVariant {
        didSet {
            if variant != oldValue {
                applyMaterial(forceRebuild: true)
            }
        }
    }

    var isCapsule: Bool {
        didSet {
            updateCornerConfiguration()
            setNeedsLayout()
        }
    }

    var fixedCornerRadius: CGFloat {
        didSet {
            updateCornerConfiguration()
            setNeedsLayout()
        }
    }

    var isFocusRingShown: Bool { isFocusRingVisible }
    var activeCornerRadius: CGFloat { resolvedCornerRadius }

    var isImmersiveDark: Bool = false {
        didSet {
            if isImmersiveDark != oldValue {
                applyMaterial(forceRebuild: true)
            }
        }
    }

    var showsShadow: Bool = true {
        didSet { updateShadow() }
    }

    private let interactive: Bool
    private let clipContainer = UIView()
    private let effectView = UIVisualEffectView(effect: nil)
    private let tintLayerView = UIView()
    private let rimSpecularLayer = CAGradientLayer()
    private let topGlintLayer = CALayer()
    private let focusRingLayer = CAShapeLayer()
    private var isFocusRingVisible = false

    init(
        variant: LiquidGlassVariant = .tintedChrome,
        cornerRadius: CGFloat = Theme.LiquidGlass.Radius.sheet,
        isCapsule: Bool = false,
        interactive: Bool = true
    ) {
        self.variant = variant
        self.fixedCornerRadius = cornerRadius
        self.isCapsule = isCapsule
        self.interactive = interactive
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        backgroundColor = .clear

        clipContainer.backgroundColor = .clear
        clipContainer.clipsToBounds = true
        clipContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(clipContainer)

        effectView.translatesAutoresizingMaskIntoConstraints = false
        clipContainer.addSubview(effectView)

        tintLayerView.isUserInteractionEnabled = false
        tintLayerView.translatesAutoresizingMaskIntoConstraints = false
        clipContainer.addSubview(tintLayerView)

        // Subtle curved-edge specular sheen along the upper rim; center stays optically flat.
        rimSpecularLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        rimSpecularLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        rimSpecularLayer.locations = [0.0, 0.22, 0.86, 1.0]
        clipContainer.layer.addSublayer(rimSpecularLayer)

        // 1px directional glancing top-edge light (no rainbow / neon glow).
        clipContainer.layer.addSublayer(topGlintLayer)

        contentView.backgroundColor = .clear
        contentView.translatesAutoresizingMaskIntoConstraints = false
        clipContainer.addSubview(contentView)

        focusRingLayer.fillColor = UIColor.clear.cgColor
        focusRingLayer.strokeColor = Theme.LiquidGlass.focus.cgColor
        focusRingLayer.lineWidth = Theme.LiquidGlass.focusRingWidth
        focusRingLayer.isHidden = true
        layer.addSublayer(focusRingLayer)

        NSLayoutConstraint.activate([
            clipContainer.topAnchor.constraint(equalTo: topAnchor),
            clipContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            clipContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            clipContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            effectView.topAnchor.constraint(equalTo: clipContainer.topAnchor),
            effectView.leadingAnchor.constraint(equalTo: clipContainer.leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: clipContainer.trailingAnchor),
            effectView.bottomAnchor.constraint(equalTo: clipContainer.bottomAnchor),

            tintLayerView.topAnchor.constraint(equalTo: clipContainer.topAnchor),
            tintLayerView.leadingAnchor.constraint(equalTo: clipContainer.leadingAnchor),
            tintLayerView.trailingAnchor.constraint(equalTo: clipContainer.trailingAnchor),
            tintLayerView.bottomAnchor.constraint(equalTo: clipContainer.bottomAnchor),

            contentView.topAnchor.constraint(equalTo: clipContainer.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: clipContainer.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: clipContainer.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: clipContainer.bottomAnchor),
        ])

        observeUserInterfaceStyleChange { view in
            view.applyMaterial(forceRebuild: false)
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAccessibilityTransparencyChange),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
            object: nil
        )
        applyMaterial(forceRebuild: true)
    }

    @objc private func handleAccessibilityTransparencyChange() {
        applyMaterial(forceRebuild: true)
    }

    private func updateCornerConfiguration() {
        if #available(iOS 26.0, *) {
            effectView.cornerConfiguration = isCapsule
                ? .capsule()
                : .uniformCorners(radius: .fixed(fixedCornerRadius))
        }
    }

    func setFocusRingVisible(_ visible: Bool) {
        isFocusRingVisible = visible
        focusRingLayer.isHidden = !visible
        if visible {
            updateFocusRingPath()
        }
    }

    private var resolvedCornerRadius: CGFloat {
        if isCapsule {
            return bounds.height > 0 ? bounds.height / 2.0 : fixedCornerRadius
        }
        return fixedCornerRadius
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius = resolvedCornerRadius
        clipContainer.applyContinuousCorners(radius)
        if #unavailable(iOS 26.0) {
            effectView.applyContinuousCorners(radius)
        }

        let scale = max(traitCollection.displayScale, 2.0)
        let hairline = 1.0 / scale
        rimSpecularLayer.frame = clipContainer.bounds
        let glintInset = min(max(radius * 0.55, 10), max(0, clipContainer.bounds.width * 0.25))
        topGlintLayer.frame = CGRect(
            x: glintInset,
            y: hairline,
            width: max(0, clipContainer.bounds.width - glintInset * 2),
            height: hairline
        )

        if showsShadow, bounds.width > 0, bounds.height > 0 {
            layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
        } else {
            layer.shadowPath = nil
        }

        if isFocusRingVisible {
            updateFocusRingPath()
        }
    }

    private func updateFocusRingPath() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let outsetRect = bounds.insetBy(dx: -2, dy: -2)
        focusRingLayer.frame = bounds
        focusRingLayer.path = UIBezierPath(roundedRect: outsetRect, cornerRadius: resolvedCornerRadius + 2).cgPath
    }

    private func applyMaterial(forceRebuild: Bool) {
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        let darkAppearance = isImmersiveDark || traitCollection.userInterfaceStyle == .dark
        let scale = max(traitCollection.displayScale, 2.0)

        if reduceTransparency {
            effectView.effect = nil
            effectView.isHidden = true
            switch variant {
            case .clearOnMedia:
                tintLayerView.backgroundColor = darkAppearance
                    ? UIColor(hex: 0x1A2428, alpha: 0.96)
                    : Theme.LiquidGlass.paper
            case .tintedChrome, .transientSheet:
                tintLayerView.backgroundColor = darkAppearance
                    ? UIColor(hex: 0x171D20, alpha: 0.98)
                    : Theme.surface
            }
            rimSpecularLayer.isHidden = true
            topGlintLayer.isHidden = true
            clipContainer.layer.borderWidth = 1.0
            clipContainer.layer.borderColor = Theme.hairlineStrong.resolvedColor(with: traitCollection).cgColor
            updateShadow()
            return
        }

        effectView.isHidden = false
        let usesNativeGlass: Bool
        if #available(iOS 26.0, *) {
            usesNativeGlass = true
            if forceRebuild || !(effectView.effect is UIGlassEffect) {
                let glassStyle: UIGlassEffect.Style = (variant == .clearOnMedia) ? .clear : .regular
                let glass = UIGlassEffect(style: glassStyle)
                glass.isInteractive = interactive
                switch variant {
                case .clearOnMedia:
                    glass.tintColor = isImmersiveDark
                        ? Theme.LiquidGlass.clearOnMediaTint
                        : Theme.LiquidGlass.clearTint
                case .tintedChrome:
                    glass.tintColor = isImmersiveDark
                        ? UIColor(red: 18 / 255, green: 26 / 255, blue: 30 / 255, alpha: 0.62)
                        : Theme.LiquidGlass.mist.withAlphaComponent(darkAppearance ? 0.10 : 0.42)
                case .transientSheet:
                    glass.tintColor = isImmersiveDark
                        ? UIColor(red: 22 / 255, green: 31 / 255, blue: 36 / 255, alpha: 0.72)
                        : Theme.LiquidGlass.mist.withAlphaComponent(darkAppearance ? 0.14 : 0.56)
                }
                effectView.effect = glass
            }
            updateCornerConfiguration()
            switch variant {
            case .clearOnMedia:
                tintLayerView.backgroundColor = isImmersiveDark
                    ? UIColor(red: 15 / 255, green: 25 / 255, blue: 29 / 255, alpha: 0.24)
                    : .clear
            case .tintedChrome:
                tintLayerView.backgroundColor = isImmersiveDark
                    ? UIColor(red: 16 / 255, green: 22 / 255, blue: 26 / 255, alpha: 0.44)
                    : Theme.LiquidGlass.tintedSurface.resolvedColor(with: traitCollection).withAlphaComponent(darkAppearance ? 0.42 : 0.46)
            case .transientSheet:
                tintLayerView.backgroundColor = isImmersiveDark
                    ? UIColor(red: 20 / 255, green: 28 / 255, blue: 32 / 255, alpha: 0.56)
                    : Theme.LiquidGlass.transientSurface.resolvedColor(with: traitCollection).withAlphaComponent(darkAppearance ? 0.54 : 0.58)
            }
        } else {
            usesNativeGlass = false
            if forceRebuild || effectView.effect == nil {
                let blurStyle: UIBlurEffect.Style
                switch variant {
                case .clearOnMedia:
                    blurStyle = darkAppearance ? .systemUltraThinMaterialDark : .systemUltraThinMaterial
                case .tintedChrome:
                    blurStyle = darkAppearance ? .systemThinMaterialDark : .systemChromeMaterial
                case .transientSheet:
                    blurStyle = darkAppearance ? .systemMaterialDark : .systemChromeMaterial
                }
                effectView.effect = UIBlurEffect(style: blurStyle)
            }
            switch variant {
            case .clearOnMedia:
                tintLayerView.backgroundColor = isImmersiveDark
                    ? Theme.LiquidGlass.clearOnMediaTint
                    : Theme.LiquidGlass.clearTint.resolvedColor(with: traitCollection)
            case .tintedChrome:
                tintLayerView.backgroundColor = isImmersiveDark
                    ? UIColor(red: 18 / 255, green: 25 / 255, blue: 29 / 255, alpha: 0.72)
                    : Theme.LiquidGlass.tintedSurface.resolvedColor(with: traitCollection)
            case .transientSheet:
                tintLayerView.backgroundColor = isImmersiveDark
                    ? UIColor(red: 22 / 255, green: 30 / 255, blue: 35 / 255, alpha: 0.80)
                    : Theme.LiquidGlass.transientSurface.resolvedColor(with: traitCollection)
            }
        }

        rimSpecularLayer.isHidden = usesNativeGlass && variant == .clearOnMedia
        let topSheenAlpha: CGFloat = darkAppearance ? 0.14 : (usesNativeGlass ? 0.24 : 0.42)
        let bottomSheenAlpha: CGFloat = darkAppearance ? 0.05 : 0.10
        rimSpecularLayer.colors = [
            UIColor(white: 1.0, alpha: topSheenAlpha).cgColor,
            UIColor.clear.cgColor,
            UIColor.clear.cgColor,
            UIColor(white: 1.0, alpha: bottomSheenAlpha).cgColor,
        ]

        topGlintLayer.isHidden = false
        let glintColor: UIColor = (variant == .clearOnMedia || isImmersiveDark)
            ? Theme.LiquidGlass.edgeGlintOnMedia
            : Theme.LiquidGlass.edgeGlint.resolvedColor(with: traitCollection)
        topGlintLayer.backgroundColor = glintColor.cgColor

        clipContainer.layer.borderWidth = 1.0 / scale
        let strokeColor: UIColor = (variant == .clearOnMedia || isImmersiveDark)
            ? UIColor(white: 1.0, alpha: 0.22)
            : Theme.LiquidGlass.edgeStroke.resolvedColor(with: traitCollection)
        clipContainer.layer.borderColor = strokeColor.cgColor

        updateShadow()
    }

    private func updateShadow() {
        guard showsShadow else {
            layer.shadowOpacity = 0
            return
        }
        let isTransient = variant == .transientSheet
        let color = isTransient ? Theme.LiquidGlass.shadowTransient : Theme.LiquidGlass.shadowFloating
        layer.shadowColor = color.resolvedColor(with: traitCollection).cgColor
        layer.shadowOpacity = 1
        layer.shadowRadius = isTransient ? 24 : 16
        layer.shadowOffset = CGSize(width: 0, height: isTransient ? 12 : 7)
    }
}

// MARK: - iPadOS Trackpad Pointer & Liquid Spring Interactions

enum PadPointerStyleKind: Sendable {
    case highlight
    case lift
}

@MainActor
private final class PadPointerInteractionDelegate: NSObject, UIPointerInteractionDelegate {
    static let highlight = PadPointerInteractionDelegate(kind: .highlight)
    static let lift = PadPointerInteractionDelegate(kind: .lift)

    private let kind: PadPointerStyleKind

    private init(kind: PadPointerStyleKind) {
        self.kind = kind
        super.init()
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        guard let targetView = interaction.view, targetView.window != nil else { return nil }
        let preview = UITargetedPreview(view: targetView)
        switch kind {
        case .highlight:
            return UIPointerStyle(effect: .highlight(preview))
        case .lift:
            return UIPointerStyle(effect: .lift(preview))
        }
    }
}

extension UIView {
    /// Adds native iPadOS trackpad/mouse pointer magnetism to interactive controls and cards.
    @MainActor
    func enablePadPointerInteraction(style: PadPointerStyleKind = .highlight) {
        let delegate: PadPointerInteractionDelegate = style == .lift ? .lift : .highlight
        addInteraction(UIPointerInteraction(delegate: delegate))
    }

    /// StyleKit Liquid Glass tactile press: 110ms compression to 0.96, 420ms spring recovery.
    @MainActor
    func animateLiquidPress(_ pressed: Bool, dimAlpha: CGFloat? = nil) {
        if UIAccessibility.isReduceMotionEnabled {
            transform = .identity
            if let dimAlpha { alpha = pressed ? dimAlpha : 1.0 }
            return
        }
        if pressed {
            UIView.animate(
                withDuration: Theme.LiquidGlass.Motion.pressDuration,
                delay: 0,
                options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
            ) {
                let s = Theme.LiquidGlass.Motion.pressScale
                self.transform = CGAffineTransform(scaleX: s, y: s)
                if let dimAlpha { self.alpha = dimAlpha }
            }
        } else {
            UIView.animate(
                withDuration: Theme.LiquidGlass.Motion.releaseDuration,
                delay: 0,
                usingSpringWithDamping: Theme.LiquidGlass.Motion.releaseDamping,
                initialSpringVelocity: Theme.LiquidGlass.Motion.releaseVelocity,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                self.transform = .identity
                if dimAlpha != nil { self.alpha = 1.0 }
            }
        }
    }

    /// StyleKit Liquid Glass horizontal drag stretch with 420ms spring settle.
    @MainActor
    func animateLiquidDragStretch(active: Bool) {
        guard !UIAccessibility.isReduceMotionEnabled else {
            transform = .identity
            return
        }
        if active {
            UIView.animate(
                withDuration: 0.14,
                delay: 0,
                options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
            ) {
                self.transform = CGAffineTransform(
                    scaleX: Theme.LiquidGlass.Motion.dragStretchX,
                    y: Theme.LiquidGlass.Motion.dragStretchY
                )
            }
        } else {
            UIView.animate(
                withDuration: Theme.LiquidGlass.Motion.releaseDuration,
                delay: 0,
                usingSpringWithDamping: Theme.LiquidGlass.Motion.releaseDamping,
                initialSpringVelocity: Theme.LiquidGlass.Motion.releaseVelocity,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                self.transform = .identity
            }
        }
    }

    /// Installs iPadOS Drag & Drop on any media card or image view so users can drag titles,
    /// links, or images directly into Split View apps (Notes, Messages, Safari).
    @MainActor
    func installPadMediaDrag(provider: @escaping @MainActor () -> (text: String?, image: UIImage?)) {
        let helper = PadMediaDragDelegate(provider: provider)
        objc_setAssociatedObject(self, &PadMediaDragDelegate.associatedKey, helper, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        let interaction = UIDragInteraction(delegate: helper)
        interaction.isEnabled = true
        addInteraction(interaction)
    }
}

@MainActor
private final class PadMediaDragDelegate: NSObject, UIDragInteractionDelegate {
    static var associatedKey: UInt8 = 0
    private let provider: @MainActor () -> (text: String?, image: UIImage?)

    init(provider: @escaping @MainActor () -> (text: String?, image: UIImage?)) {
        self.provider = provider
        super.init()
    }

    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession) -> [UIDragItem] {
        let payload = provider()
        var items: [UIDragItem] = []
        if let image = payload.image {
            let item = UIDragItem(itemProvider: NSItemProvider(object: image))
            items.append(item)
        }
        if let text = payload.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            let item = UIDragItem(itemProvider: NSItemProvider(object: text as NSString))
            items.append(item)
        }
        return items
    }
}
