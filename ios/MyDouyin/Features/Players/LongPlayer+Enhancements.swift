import Darwin
import Foundation
import UIKit
import UniformTypeIdentifiers

// MARK: - LongPlayer Modular Enhancements (Subtitles, External SRT/VTT, Live Room Cycling, Siri Activity)

@MainActor
private final class ExternalSubtitlePickerProxy: NSObject, UIDocumentPickerDelegate {
    static var active: ExternalSubtitlePickerProxy?
    private let onPick: (URL) -> Void

    init(onPick: @escaping (URL) -> Void) {
        self.onPick = onPick
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        Self.active = nil
        if let url = urls.first {
            onPick(url)
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        Self.active = nil
    }
}

extension LongPlayerViewController {
    /// Applies persisted subtitle size, outline shadow, opacity, bilingual scaling, and vertical lift.
    func applySubtitleVisualStyle() {
        let cfg = SubtitleStyleStore.shared.config
        subtitleContainer.backgroundColor = UIColor(white: 0.0, alpha: cfg.backgroundOpacity)
        subtitleZhLabel.font = .systemFont(ofSize: cfg.fontSize, weight: .semibold)
        subtitleEnLabel.font = .systemFont(ofSize: max(10, round(cfg.fontSize * cfg.bilingualSecondaryScale)), weight: .medium)

        let shadowOpacity: Float = cfg.textOutlineEnabled ? 0.85 : 0.0
        for label in [subtitleZhLabel, subtitleEnLabel] {
            label.layer.shadowColor = UIColor.black.cgColor
            label.layer.shadowOffset = CGSize(width: 0, height: 1)
            label.layer.shadowRadius = cfg.textOutlineEnabled ? 2.2 : 0
            label.layer.shadowOpacity = shadowOpacity
        }

        let baseBottom: CGFloat = isHUDVisible ? (isFullscreen ? -88 : (isLiveMode ? -46 : -68)) : -12
        subtitleBottomConstraint.constant = baseBottom - cfg.bottomExtraOffset
    }

    /// Presents subtitle styling, time-offset fine tuning, and local `.srt` / `.vtt` file import.
    @objc func presentSubtitleStyleAndImportSheet() {
        let cfg = SubtitleStyleStore.shared.config
        let offsetLabel = cfg.timeOffsetSec == 0
            ? "0.0s"
            : String(format: "%+.1fs", cfg.timeOffsetSec)
        let sheet = UIAlertController(
            title: "字幕增强与外挂字幕",
            message: "字号 \(Int(cfg.fontSize))pt · 偏移 \(offsetLabel) · 抬高 \(Int(cfg.bottomExtraOffset))pt",
            preferredStyle: .actionSheet
        )
        sheet.overrideUserInterfaceStyle = store.settings.appearance.resolvedInterfaceStyle

        sheet.addAction(UIAlertAction(title: "导入本地 .srt / .vtt 外挂字幕…", style: .default) { [weak self] _ in
            self?.presentExternalSubtitlePicker()
        })
        sheet.addAction(UIAlertAction(title: "字号放大 (+2pt)", style: .default) { [weak self] _ in
            SubtitleStyleStore.shared.update { $0.fontSize += 2 }
            self?.applySubtitleVisualStyle()
            ToastPresenter.show("字幕字号：\(Int(SubtitleStyleStore.shared.config.fontSize))pt", in: self)
        })
        sheet.addAction(UIAlertAction(title: "字号缩小 (-2pt)", style: .default) { [weak self] _ in
            SubtitleStyleStore.shared.update { $0.fontSize -= 2 }
            self?.applySubtitleVisualStyle()
            ToastPresenter.show("字幕字号：\(Int(SubtitleStyleStore.shared.config.fontSize))pt", in: self)
        })
        sheet.addAction(UIAlertAction(title: "字幕提前 0.5 秒（校准慢半拍）", style: .default) { [weak self] _ in
            SubtitleStyleStore.shared.update { $0.timeOffsetSec += 0.5 }
            self?.refreshDanmakuAndSubtitleVisuals()
            ToastPresenter.show(String(format: "字幕时间轴偏移：%+.1fs", SubtitleStyleStore.shared.config.timeOffsetSec), in: self)
        })
        sheet.addAction(UIAlertAction(title: "字幕延后 0.5 秒（校准快半拍）", style: .default) { [weak self] _ in
            SubtitleStyleStore.shared.update { $0.timeOffsetSec -= 0.5 }
            self?.refreshDanmakuAndSubtitleVisuals()
            ToastPresenter.show(String(format: "字幕时间轴偏移：%+.1fs", SubtitleStyleStore.shared.config.timeOffsetSec), in: self)
        })
        sheet.addAction(UIAlertAction(title: "字幕位置上移 (+24pt)", style: .default) { [weak self] _ in
            SubtitleStyleStore.shared.update { $0.bottomExtraOffset = $0.bottomExtraOffset >= 96 ? 0 : $0.bottomExtraOffset + 24 }
            self?.applySubtitleVisualStyle()
            ToastPresenter.show("字幕抬高偏移：\(Int(SubtitleStyleStore.shared.config.bottomExtraOffset))pt", in: self)
        })
        sheet.addAction(UIAlertAction(title: cfg.backgroundOpacity > 0.2 ? "切换透明无底框描边字幕" : "恢复半透明字幕底框", style: .default) { [weak self] _ in
            SubtitleStyleStore.shared.update {
                $0.backgroundOpacity = $0.backgroundOpacity > 0.2 ? 0.0 : 0.66
                $0.textOutlineEnabled = true
            }
            self?.applySubtitleVisualStyle()
        })
        sheet.addAction(UIAlertAction(title: "恢复默认字幕样式与时间轴", style: .destructive) { [weak self] _ in
            SubtitleStyleStore.shared.reset()
            self?.applySubtitleVisualStyle()
            self?.refreshDanmakuAndSubtitleVisuals()
            ToastPresenter.show("已恢复默认字幕样式", in: self)
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))

        if let popover = sheet.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        }
        present(sheet, animated: true)
    }

    func presentExternalSubtitlePicker() {
        var types: [UTType] = [.plainText, .text]
        if let srtType = UTType(filenameExtension: "srt") { types.append(srtType) }
        if let vttType = UTType(filenameExtension: "vtt") { types.append(vttType) }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        let proxy = ExternalSubtitlePickerProxy { [weak self] url in
            self?.loadExternalSubtitleFile(at: url)
        }
        ExternalSubtitlePickerProxy.active = proxy
        picker.delegate = proxy
        present(picker, animated: true)
    }

    func loadExternalSubtitleFile(at url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            ToastPresenter.show("无法读取该字幕文件（需 UTF-8 / UTF-16 编码的 .srt 或 .vtt）", in: self)
            return
        }
        let parsed = SubtitleParser.parse(raw, bilingual: store.settings.subtitlesBilingual)
        guard !parsed.cues.isEmpty else {
            ToastPresenter.show("未在文件中解析到有效字幕时间轴", in: self)
            return
        }
        subtitleTrack = parsed
        subtitleItem = nil
        store.settings.subtitlesEnabled = true
        applySubtitleVisualStyle()
        refreshDanmakuAndSubtitleVisuals()
        rebuildMoreMenu()
        ToastPresenter.show("已载入外挂字幕：\(url.lastPathComponent)（\(parsed.cues.count) 条）", in: self)
    }

    /// Cycles across followed/active live rooms (#758 parity for iPad keyboard & menu switching).
    func switchLiveRoom(delta: Int) {
        guard isLiveMode, liveRooms.count > 1 else {
            ToastPresenter.show("暂无其他可切换的开播直播间", in: self)
            return
        }
        let currentIdx = liveRooms.firstIndex(where: { $0.id == card.id }) ?? activeLiveTileIndex
        let nextIdx = (currentIdx + delta + liveRooms.count) % liveRooms.count
        activeLiveTileIndex = nextIdx
        card = liveRooms[nextIdx]
        store.recordHistory(card)
        donateCurrentMediaUserActivity()
        refreshStageContent()
        rebuildInfoTab(preservingScroll: false)
        startStream()
        let host = card.author.isEmpty ? card.title : card.author
        ToastPresenter.show("已切到直播间（\(nextIdx + 1)/\(liveRooms.count)）：\(host)", in: self)
    }

    @objc func handleKeyPrevLiveRoom() {
        switchLiveRoom(delta: -1)
    }

    @objc func handleKeyNextLiveRoom() {
        switchLiveRoom(delta: 1)
    }

    func donateCurrentMediaUserActivity() {
        CrashDiagnosticsManager.shared.recordActiveScreen("LongPlayerViewController(\(card.source.rawValue))")
        guard !PrivacySecurityManager.shared.isIncognitoEnabled,
              !store.settings.isIncognito(card.source),
              !PrivacySecurityManager.shared.isModeLocked(card.source) else { return }
        SpotlightIndexManager.shared.index(card: card)
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let activity = SpotlightIndexManager.shared.makeUserActivity(for: card)
        self.userActivity = activity
        activity.becomeCurrent()
    }

    // MARK: - Horizontal Mirror Flip (Dance / Tutorial Follow-Along) & Eye-Care Tone Filter

    private static let mirrorTag = 984_110
    private static let eyeCareOverlayTag = 984_111

    enum VideoEyeCarePreset: String, CaseIterable {
        case standard = "标准原彩"
        case warmCinema = "影院暖调护眼"
        case midnightDim = "深夜防眩暗光"
    }

    var isVideoMirroredHorizontally: Bool {
        videoHost.transform.a < 0
    }

    var activeVideoEyeCarePreset: VideoEyeCarePreset {
        guard let overlay = videoHost.viewWithTag(Self.eyeCareOverlayTag) else { return .standard }
        return overlay.accessibilityIdentifier.flatMap(VideoEyeCarePreset.init(rawValue:)) ?? .standard
    }

    @objc func handleKeyToggleVideoMirror() {
        toggleVideoHorizontalMirror()
    }

    func toggleVideoHorizontalMirror() {
        let nextMirrored = !isVideoMirroredHorizontally
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
            self.videoHost.transform = nextMirrored ? CGAffineTransform(scaleX: -1, y: 1) : .identity
        }
        rebuildMoreMenu()
        ToastPresenter.show(nextMirrored ? "已开启画面水平镜像（字幕与弹幕保持正向）" : "已恢复正常画面方向", in: self)
    }

    func applyVideoEyeCarePreset(_ preset: VideoEyeCarePreset) {
        let existing = videoHost.viewWithTag(Self.eyeCareOverlayTag)
        if preset == .standard {
            existing?.removeFromSuperview()
            rebuildMoreMenu()
            ToastPresenter.show("画面色调：标准原彩", in: self)
            return
        }
        let overlay: UIView
        if let existing {
            overlay = existing
        } else {
            let v = UIView()
            v.tag = Self.eyeCareOverlayTag
            v.isUserInteractionEnabled = false
            v.translatesAutoresizingMaskIntoConstraints = false
            videoHost.addSubview(v)
            NSLayoutConstraint.activate([
                v.topAnchor.constraint(equalTo: videoHost.topAnchor),
                v.leadingAnchor.constraint(equalTo: videoHost.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: videoHost.trailingAnchor),
                v.bottomAnchor.constraint(equalTo: videoHost.bottomAnchor),
            ])
            overlay = v
        }
        overlay.accessibilityIdentifier = preset.rawValue
        videoHost.bringSubviewToFront(overlay)
        switch preset {
        case .standard:
            overlay.backgroundColor = .clear
        case .warmCinema:
            overlay.backgroundColor = UIColor(red: 1.0, green: 0.68, blue: 0.24, alpha: 0.11)
        case .midnightDim:
            overlay.backgroundColor = UIColor(red: 0.04, green: 0.03, blue: 0.02, alpha: 0.34)
        }
        rebuildMoreMenu()
        ToastPresenter.show("已应用画面滤镜：\(preset.rawValue)", in: self)
    }

    func makeVideoEyeCareMenu() -> UIMenu {
        let current = activeVideoEyeCarePreset
        let items = VideoEyeCarePreset.allCases.map { preset in
            UIAction(
                title: preset.rawValue,
                state: preset == current ? .on : .off
            ) { [weak self] _ in
                self?.applyVideoEyeCarePreset(preset)
            }
        }
        return UIMenu(
            title: "护眼与深夜滤镜 · \(current.rawValue)",
            image: UIImage(systemName: "sun.max.trianglebadge.exclamationmark"),
            children: items
        )
    }
}

// MARK: - Lightweight UPnP / DLNA LAN Cast Engine (SSDP + AVTransport SOAP)

struct DLNADevice: Hashable, Sendable {
    let friendlyName: String
    let host: String
    let locationURL: URL
    let controlURL: URL
}

actor DLNACastManager {
    static let shared = DLNACastManager()

    func discoverDevices(timeoutSeconds: Double = 2.0) async -> [DLNADevice] {
        let locations = await Task.detached(priority: .userInitiated) {
            Self.ssdpDiscoverLocations(timeoutSeconds: timeoutSeconds)
        }.value
        var found: [DLNADevice] = []
        var seenControls = Set<String>()
        for loc in locations {
            if let dev = await fetchDeviceDescription(locationURL: loc),
               seenControls.insert(dev.controlURL.absoluteString).inserted {
                found.append(dev)
            }
        }
        return found.sorted { $0.friendlyName.localizedCaseInsensitiveCompare($1.friendlyName) == .orderedAscending }
    }

    func cast(url: URL, title: String, to device: DLNADevice) async throws {
        let escapedURL = Self.xmlEscape(url.absoluteString)
        let escapedTitle = Self.xmlEscape(title)
        let didl = """
        &lt;DIDL-Lite xmlns=&quot;urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/&quot; xmlns:dc=&quot;http://purl.org/dc/elements/1.1/&quot; xmlns:upnp=&quot;urn:schemas-upnp-org:metadata-1-0/upnp/&quot;&gt;&lt;item id=&quot;0&quot; parentID=&quot;-1&quot; restricted=&quot;1&quot;&gt;&lt;dc:title&gt;\(escapedTitle)&lt;/dc:title&gt;&lt;upnp:class&gt;object.item.videoItem&lt;/upnp:class&gt;&lt;res protocolInfo=&quot;http-get:*:video/mp4:*&quot;&gt;\(escapedURL)&lt;/res&gt;&lt;/item&gt;&lt;/DIDL-Lite&gt;
        """
        let setBody = """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
          <s:Body>
            <u:SetAVTransportURI xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
              <InstanceID>0</InstanceID>
              <CurrentURI>\(escapedURL)</CurrentURI>
              <CurrentURIMetaData>\(didl)</CurrentURIMetaData>
            </u:SetAVTransportURI>
          </s:Body>
        </s:Envelope>
        """
        try await sendSOAP(controlURL: device.controlURL, action: "SetAVTransportURI", body: setBody)

        let playBody = """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
          <s:Body>
            <u:Play xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
              <InstanceID>0</InstanceID>
              <Speed>1</Speed>
            </u:Play>
          </s:Body>
        </s:Envelope>
        """
        try await sendSOAP(controlURL: device.controlURL, action: "Play", body: playBody)
    }

    private func sendSOAP(controlURL: URL, action: String, body: String) async throws {
        var req = URLRequest(url: controlURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 6
        req.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        req.setValue("\"urn:schemas-upnp-org:service:AVTransport:1#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        req.httpBody = Data(body.utf8)
        let (_, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NSError(domain: "DLNACast", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "设备拒绝投屏（HTTP \(http.statusCode)）"])
        }
    }

    private func fetchDeviceDescription(locationURL: URL) async -> DLNADevice? {
        var req = URLRequest(url: locationURL)
        req.timeoutInterval = 3
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let xml = String(data: data, encoding: .utf8) else { return nil }
        let name = Self.extractXMLTag("friendlyName", from: xml) ?? (locationURL.host ?? "DLNA 设备")
        guard let controlPath = Self.extractAVTransportControlURL(from: xml),
              let controlURL = URL(string: controlPath, relativeTo: locationURL)?.absoluteURL else {
            return nil
        }
        return DLNADevice(friendlyName: name, host: locationURL.host ?? "", locationURL: locationURL, controlURL: controlURL)
    }

    private static func extractXMLTag(_ tag: String, from xml: String) -> String? {
        guard let open = xml.range(of: "<\(tag)>", options: .caseInsensitive),
              let close = xml.range(of: "</\(tag)>", options: .caseInsensitive, range: open.upperBound..<xml.endIndex) else {
            return nil
        }
        return String(xml[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractAVTransportControlURL(from xml: String) -> String? {
        guard let svcRange = xml.range(of: "AVTransport", options: .caseInsensitive) else { return nil }
        let tail = String(xml[svcRange.lowerBound...])
        return extractXMLTag("controlURL", from: tail)
    }

    private static func xmlEscape(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func ssdpDiscoverLocations(timeoutSeconds: Double) -> [URL] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }

        var tv = timeval(tv_sec: 0, tv_usec: 350_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = in_port_t(1900).bigEndian
        inet_pton(AF_INET, "239.255.255.250", &dest.sin_addr)

        let probe = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: urn:schemas-upnp-org:service:AVTransport:1\r\n\r\n"
        probe.withCString { cstr in
            withUnsafePointer(to: &dest) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    _ = sendto(fd, cstr, strlen(cstr), 0, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        var found: [URL] = []
        var seen = Set<String>()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            let received = recv(fd, &buffer, buffer.count, 0)
            if received <= 0 { continue }
            guard let text = String(bytes: buffer[0..<received], encoding: .utf8) else { continue }
            for line in text.components(separatedBy: "\r\n") {
                if line.lowercased().hasPrefix("location:") {
                    let raw = line.dropFirst("location:".count).trimmingCharacters(in: .whitespacesAndNewlines)
                    if seen.insert(raw).inserted, let url = URL(string: raw) {
                        found.append(url)
                    }
                }
            }
        }
        return found
    }
}
