import Foundation
import Network
import NetworkExtension
import Security
import UIKit
import UserNotifications

// MARK: - Keychain Secret Store

enum KeychainSecretStore {
    private static let service = "MyDouyin.CloudSync.Credentials"

    static func save(_ value: String, account: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(insert as CFDictionary, nil)
    }

    static func load(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - WebDAV Sync Models & Manager

struct WebDAVConfig: Codable, Sendable, Equatable {
    var serverURL: String = ""
    var username: String = ""
    var remoteDirectory: String = "MyDouyinBackup"
    var autoSyncEnabled: Bool = false
    var lastSyncDate: Date?
    var lastSyncSummary: String = ""
}

struct CloudSyncBundlePayload: Codable, Sendable {
    var schemaVersion: Int = 1
    var exportedAt: Date
    var deviceName: String
    var liveFollowsBase64: String?
    var hongguoTrackBase64: String?
    var comicSourceOrder: [String]
    var danmakuBlocklist: [String]
    var subtitleStyle: SubtitleStyleConfig
    var wifiOnlyDownloads: Bool
}

enum WebDAVSyncError: LocalizedError {
    case invalidConfiguration
    case unexpectedHTTPStatus(Int, String)
    case invalidBundleData

    var errorDescription: String? {
        switch self {
        case .invalidConfiguration:
            return "请先填写有效的 WebDAV 服务器地址（http:// 或 https://）"
        case .unexpectedHTTPStatus(let code, let detail):
            return "WebDAV 服务器返回 HTTP \(code)\(detail.isEmpty ? "" : "：\(detail)")"
        case .invalidBundleData:
            return "远端备份文件格式无效"
        }
    }
}

@MainActor
final class WebDAVSyncManager {
    static let shared = WebDAVSyncManager()

    private static let configKey = "MyDouyin.webdav.config.v1"
    private static let passwordAccount = "webdav.password"
    nonisolated static let bundleFileName = "mydouyin-sync-bundle.json"

    private(set) var config: WebDAVConfig

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.configKey),
           let decoded = try? JSONDecoder().decode(WebDAVConfig.self, from: data) {
            config = decoded
        } else {
            config = WebDAVConfig()
        }
    }

    var isConfigured: Bool {
        !config.serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var password: String {
        get { KeychainSecretStore.load(account: Self.passwordAccount) ?? "" }
        set { KeychainSecretStore.save(newValue, account: Self.passwordAccount) }
    }

    func updateConfig(_ mutate: (inout WebDAVConfig) -> Void) {
        mutate(&config)
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.configKey)
        }
    }

    nonisolated static func normalizedDirectoryURL(server: String, directory: String) -> URL? {
        let rawServer = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawServer.isEmpty, var base = URL(string: rawServer),
              let scheme = base.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        let trimmedDir = directory
            .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if !trimmedDir.isEmpty {
            for component in trimmedDir.split(separator: "/") {
                base.appendPathComponent(String(component), isDirectory: true)
            }
        }
        return base
    }

    nonisolated static func bundleFileURL(server: String, directory: String) -> URL? {
        guard let dir = normalizedDirectoryURL(server: server, directory: directory) else { return nil }
        return dir.appendingPathComponent(bundleFileName, isDirectory: false)
    }

    private func authorizedRequest(url: URL, method: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 20
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let user = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let pass = password
        if !user.isEmpty || !pass.isEmpty {
            let token = Data("\(user):\(pass)".utf8).base64EncodedString()
            req.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    func testConnection() async throws -> String {
        guard let baseURL = URL(string: config.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = baseURL.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw WebDAVSyncError.invalidConfiguration
        }
        var req = authorizedRequest(url: baseURL, method: "PROPFIND")
        req.setValue("0", forHTTPHeaderField: "Depth")
        let (_, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw WebDAVSyncError.unexpectedHTTPStatus(0, "无响应")
        }
        if (200...299).contains(http.statusCode) || http.statusCode == 207 {
            return "连接成功（HTTP \(http.statusCode)）"
        }
        throw WebDAVSyncError.unexpectedHTTPStatus(http.statusCode, HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
    }

    func uploadBackup(store: AppStore) async throws -> String {
        guard let dirURL = Self.normalizedDirectoryURL(server: config.serverURL, directory: config.remoteDirectory),
              let fileURL = Self.bundleFileURL(server: config.serverURL, directory: config.remoteDirectory) else {
            throw WebDAVSyncError.invalidConfiguration
        }

        // Best-effort MKCOL to create remote folder if missing (405/301/201 all acceptable).
        let mkcol = authorizedRequest(url: dirURL, method: "MKCOL")
        _ = try? await URLSession.shared.data(for: mkcol)

        let liveData = try? await store.exportBackup(.liveFollows)
        let hongguoData = try? await store.exportBackup(.hongguoTrack)
        let payload = CloudSyncBundlePayload(
            schemaVersion: 1,
            exportedAt: Date(),
            deviceName: UIDevice.current.name,
            liveFollowsBase64: liveData?.base64EncodedString(),
            hongguoTrackBase64: hongguoData?.base64EncodedString(),
            comicSourceOrder: ComicSourceOrderStore.savedOrder(for: ModeID(rawValue: "comic")),
            danmakuBlocklist: DanmakuCustomBlocklistStore.keywords(),
            subtitleStyle: SubtitleStyleStore.shared.config,
            wifiOnlyDownloads: DownloadPolicyAndNotifyManager.shared.wifiOnlyDownloads
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let body = try encoder.encode(payload)

        var putReq = authorizedRequest(url: fileURL, method: "PUT")
        putReq.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        putReq.httpBody = body
        let (_, response) = try await URLSession.shared.data(for: putReq)
        guard let http = response as? HTTPURLResponse else {
            throw WebDAVSyncError.unexpectedHTTPStatus(0, "无响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw WebDAVSyncError.unexpectedHTTPStatus(http.statusCode, HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(body.count), countStyle: .file)
        let summary = "已上传备份（\(sizeText)）"
        updateConfig {
            $0.lastSyncDate = Date()
            $0.lastSyncSummary = summary
        }
        return summary
    }

    func downloadAndRestore(store: AppStore) async throws -> String {
        guard let fileURL = Self.bundleFileURL(server: config.serverURL, directory: config.remoteDirectory) else {
            throw WebDAVSyncError.invalidConfiguration
        }
        let getReq = authorizedRequest(url: fileURL, method: "GET")
        let (data, response) = try await URLSession.shared.data(for: getReq)
        guard let http = response as? HTTPURLResponse else {
            throw WebDAVSyncError.unexpectedHTTPStatus(0, "无响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw WebDAVSyncError.unexpectedHTTPStatus(http.statusCode, HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let payload = try? decoder.decode(CloudSyncBundlePayload.self, from: data) else {
            throw WebDAVSyncError.invalidBundleData
        }

        var parts: [String] = []
        if let b64 = payload.liveFollowsBase64, let raw = Data(base64Encoded: b64) {
            if let res = try? await store.importBackup(.liveFollows, data: raw) {
                parts.append("直播关注+\(res.added)")
            }
        }
        if let b64 = payload.hongguoTrackBase64, let raw = Data(base64Encoded: b64) {
            if let res = try? await store.importBackup(.hongguoTrack, data: raw) {
                parts.append("红果追剧+\(res.added)/更新\(res.updated)")
            }
        }
        if !payload.comicSourceOrder.isEmpty {
            ComicSourceOrderStore.saveOrder(payload.comicSourceOrder, for: ModeID(rawValue: "comic"))
            parts.append("漫源排序\(payload.comicSourceOrder.count)项")
        }
        if !payload.danmakuBlocklist.isEmpty {
            DanmakuCustomBlocklistStore.replaceAll(payload.danmakuBlocklist)
            parts.append("弹幕屏蔽\(payload.danmakuBlocklist.count)条")
        }
        SubtitleStyleStore.shared.update { $0 = payload.subtitleStyle }
        DownloadPolicyAndNotifyManager.shared.wifiOnlyDownloads = payload.wifiOnlyDownloads

        let summary = "已合并恢复（\(parts.isEmpty ? "偏好设置" : parts.joined(separator: " · "))）"
        updateConfig {
            $0.lastSyncDate = Date()
            $0.lastSyncSummary = summary
        }
        return summary
    }

    func syncIfAutoEnabled(store: AppStore) {
        guard config.autoSyncEnabled, isConfigured else { return }
        if let last = config.lastSyncDate, Date().timeIntervalSince(last) < 60 * 30 {
            return
        }
        Task { [weak self] in
            _ = try? await self?.uploadBackup(store: store)
        }
    }
}

// MARK: - iCloud Key-Value Store Sync Manager

@MainActor
final class ICloudKVSyncManager {
    static let shared = ICloudKVSyncManager()

    private static let enabledKey = "MyDouyin.icloudkv.enabled"
    private static let cloudBlocklistKey = "mydouyin.kv.danmakuBlocklist"
    private static let cloudComicOrderKey = "mydouyin.kv.comicSourceOrder"
    private static let cloudSubtitleStyleKey = "mydouyin.kv.subtitleStyle"
    private static let cloudWifiOnlyKey = "mydouyin.kv.wifiOnlyDownloads"
    private static let cloudUpdatedAtKey = "mydouyin.kv.updatedAt"

    private nonisolated(unsafe) var externalObserver: NSObjectProtocol?
    private(set) var lastSyncStatusText: String = "尚未同步"

    private init() {}

    var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.enabledKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledKey)
            if newValue {
                installObserverIfNeeded()
                syncNow()
            }
        }
    }

    func installIfEnabled() {
        guard isEnabled else { return }
        installObserverIfNeeded()
        pullFromCloud()
    }

    private func installObserverIfNeeded() {
        guard externalObserver == nil else { return }
        externalObserver = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: NSUbiquitousKeyValueStore.default,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.pullFromCloud()
            }
        }
    }

    func syncNow() {
        pushToCloud()
        pullFromCloud()
    }

    func pushToCloud() {
        let kv = NSUbiquitousKeyValueStore.default
        kv.set(DanmakuCustomBlocklistStore.keywords(), forKey: Self.cloudBlocklistKey)
        kv.set(ComicSourceOrderStore.savedOrder(for: ModeID(rawValue: "comic")), forKey: Self.cloudComicOrderKey)
        if let styleData = try? JSONEncoder().encode(SubtitleStyleStore.shared.config) {
            kv.set(styleData, forKey: Self.cloudSubtitleStyleKey)
        }
        kv.set(DownloadPolicyAndNotifyManager.shared.wifiOnlyDownloads, forKey: Self.cloudWifiOnlyKey)
        kv.set(Date().timeIntervalSince1970, forKey: Self.cloudUpdatedAtKey)
        let ok = kv.synchronize()
        lastSyncStatusText = ok ? "已同步到 iCloud KV" : "已写入本地缓存，等待 iCloud 同步"
    }

    func pullFromCloud() {
        let kv = NSUbiquitousKeyValueStore.default
        _ = kv.synchronize()
        if let patterns = kv.array(forKey: Self.cloudBlocklistKey) as? [String], !patterns.isEmpty {
            let merged = Array(NSOrderedSet(array: DanmakuCustomBlocklistStore.keywords() + patterns)) as? [String] ?? patterns
            DanmakuCustomBlocklistStore.replaceAll(merged)
        }
        if let order = kv.array(forKey: Self.cloudComicOrderKey) as? [String], !order.isEmpty {
            ComicSourceOrderStore.saveOrder(order, for: ModeID(rawValue: "comic"))
        }
        if let styleData = kv.data(forKey: Self.cloudSubtitleStyleKey),
           let decoded = try? JSONDecoder().decode(SubtitleStyleConfig.self, from: styleData) {
            SubtitleStyleStore.shared.update { $0 = decoded }
        }
        if kv.object(forKey: Self.cloudWifiOnlyKey) != nil {
            DownloadPolicyAndNotifyManager.shared.wifiOnlyDownloads = kv.bool(forKey: Self.cloudWifiOnlyKey)
        }
        let ts = kv.double(forKey: Self.cloudUpdatedAtKey)
        if ts > 0 {
            let fmt = DateFormatter()
            fmt.dateFormat = "MM-dd HH:mm"
            lastSyncStatusText = "最近同步：\(fmt.string(from: Date(timeIntervalSince1970: ts)))"
        }
    }
}

// MARK: - Download Policy (Wi-Fi Info) & Time-Sensitive Notifications

@MainActor
final class DownloadPolicyAndNotifyManager {
    static let shared = DownloadPolicyAndNotifyManager()

    private static let wifiOnlyKey = "MyDouyin.downloads.wifiOnly"
    private static let notifyEnabledKey = "MyDouyin.downloads.timeSensitiveNotify"

    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "MyDouyin.DownloadPolicy.NWPath")
    private var monitorStarted = false
    private var notifiedCompletedJobIDs: Set<String> = []

    private(set) var isOnWiFi: Bool = true
    private(set) var isExpensiveConnection: Bool = false

    private init() {
        startMonitoringIfNeeded()
    }

    var wifiOnlyDownloads: Bool {
        get { UserDefaults.standard.bool(forKey: Self.wifiOnlyKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.wifiOnlyKey) }
    }

    var notificationsEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.notifyEnabledKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: Self.notifyEnabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.notifyEnabledKey)
            if newValue {
                requestNotificationAuthorizationIfNeeded()
            }
        }
    }

    func startMonitoringIfNeeded() {
        guard !monitorStarted else { return }
        monitorStarted = true
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            let expensive = path.isExpensive
            Task { @MainActor in
                self?.isOnWiFi = wifi
                self?.isExpensiveConnection = expensive
            }
        }
        pathMonitor.start(queue: monitorQueue)
    }

    func canStartDownloadNow() -> (allowed: Bool, reason: String?) {
        guard wifiOnlyDownloads else { return (true, nil) }
        if !isOnWiFi && isExpensiveConnection {
            return (false, "已开启「仅 Wi-Fi 下载」，当前为蜂窝网络。可在「设置 → 云同步与下载策略」中关闭限制。")
        }
        return (true, nil)
    }

    func fetchCurrentWiFiSSID() async -> String? {
        await withCheckedContinuation { continuation in
            NEHotspotNetwork.fetchCurrent { network in
                continuation.resume(returning: network?.ssid)
            }
        }
    }

    func requestNotificationAuthorizationIfNeeded() {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func handleDownloadStateChange(previous: CoreDownloadItem?, updated: CoreDownloadItem) {
        guard notificationsEnabled,
              updated.phase == .completed,
              previous?.phase != .completed,
              !notifiedCompletedJobIDs.contains(updated.jobId) else { return }
        notifiedCompletedJobIDs.insert(updated.jobId)
        sendTimeSensitiveNotification(
            identifier: "mydouyin.download.\(updated.jobId)",
            title: "离线缓存已完成",
            body: "\(updated.title)（\(updated.source.label)）已可无网播放"
        )
    }

    func sendTimeSensitiveNotification(identifier: String, title: String, body: String) {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        guard notificationsEnabled else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        let req = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }
}

// MARK: - Cloud Sync & Download Policy Settings View Controller

@MainActor
final class CloudSyncSettingsViewController: UITableViewController {
    private let store: AppStore
    private var currentSSID: String?
    private var isBusy = false

    private enum Section: Int, CaseIterable {
        case webdav
        case icloudKV
        case downloadPolicy
    }

    init(store: AppStore) {
        self.store = store
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "云同步与下载策略"
        view.backgroundColor = Theme.canvas
        tableView.backgroundColor = Theme.canvas
        tableView.separatorColor = Theme.hairline
        tableView.cellLayoutMarginsFollowReadableWidth = true
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "syncCell")
        refreshNetworkInfo()
    }

    private func refreshNetworkInfo() {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        Task { [weak self] in
            let ssid = await DownloadPolicyAndNotifyManager.shared.fetchCurrentWiFiSSID()
            guard let self else { return }
            self.currentSSID = ssid
            self.tableView.reloadData()
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .webdav: return "WebDAV 双向云同步（NAS / OpenList / 坚果云）"
        case .icloudKV: return "iCloud 轻量配置同步"
        case .downloadPolicy: return "离线下载与时效性通知"
        case .none: return nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .webdav: return 6
        case .icloudKV: return 2
        case .downloadPolicy: return 3
        case .none: return 0
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "syncCell", for: indexPath)
        cell.accessoryView = nil
        cell.accessoryType = .none
        cell.selectionStyle = .default
        cell.backgroundColor = Theme.surface
        var content = UIListContentConfiguration.subtitleCell()

        switch Section(rawValue: indexPath.section) {
        case .webdav:
            let cfg = WebDAVSyncManager.shared.config
            switch indexPath.row {
            case 0:
                content.text = "配置 WebDAV 服务器"
                content.secondaryText = cfg.serverURL.isEmpty ? "未配置（密码自动存系统 Keychain）" : "\(cfg.serverURL) · /\(cfg.remoteDirectory)"
                content.image = UIImage(systemName: "externaldrive.connected.to.line.below")
                cell.accessoryType = .disclosureIndicator
            case 1:
                content.text = "测试连接"
                content.secondaryText = cfg.lastSyncSummary.isEmpty ? "发送 PROPFIND 校验账号与路径" : cfg.lastSyncSummary
                content.image = UIImage(systemName: "checkmark.icloud")
            case 2:
                content.text = isBusy ? "同步处理中…" : "立即上传备份到 WebDAV"
                content.secondaryText = "打包直播关注、红果追剧、漫源排序、弹幕屏蔽与字幕样式"
                content.image = UIImage(systemName: "icloud.and.arrow.up")
            case 3:
                content.text = isBusy ? "同步处理中…" : "从 WebDAV 拉取并合并恢复"
                content.secondaryText = "增量合并远端数据，不会清空本地独有记录"
                content.image = UIImage(systemName: "icloud.and.arrow.down")
            case 4:
                content.text = "后台自动定时备份到 WebDAV"
                content.secondaryText = "每 30 分钟切回前台时自动增量上传"
                content.image = UIImage(systemName: "clock.arrow.2.circlepath")
                let sw = UISwitch()
                sw.isOn = cfg.autoSyncEnabled
                sw.onTintColor = Theme.accent(for: store.activeMode)
                sw.addTarget(self, action: #selector(didToggleWebDAVAuto(_:)), for: .valueChanged)
                cell.accessoryView = sw
                cell.selectionStyle = .none
            default:
                content.text = "打开内核全量账号与历史 WebDAV 同步"
                content.secondaryText = "与桌面端 / Android / TV 双向同步加密登录态、片源配置与观看历史"
                content.image = UIImage(systemName: "arrow.triangle.2.circlepath.circle")
                cell.accessoryType = .disclosureIndicator
            }

        case .icloudKV:
            if indexPath.row == 0 {
                content.text = "开启 iCloud KV 轻量同步"
                content.secondaryText = ICloudKVSyncManager.shared.lastSyncStatusText
                content.image = UIImage(systemName: "icloud")
                let sw = UISwitch()
                sw.isOn = ICloudKVSyncManager.shared.isEnabled
                sw.onTintColor = Theme.accent(for: store.activeMode)
                sw.addTarget(self, action: #selector(didToggleICloudKV(_:)), for: .valueChanged)
                cell.accessoryView = sw
                cell.selectionStyle = .none
            } else {
                content.text = "立即双向同步轻量配置"
                content.secondaryText = "同步弹幕屏蔽词、漫源排序、字幕样式与下载策略"
                content.image = UIImage(systemName: "arrow.triangle.2.circlepath.icloud")
            }

        case .downloadPolicy:
            switch indexPath.row {
            case 0:
                content.text = "仅 Wi-Fi 环境允许离线下载"
                let netText = currentSSID.map { "当前 Wi-Fi：\($0)" }
                    ?? (DownloadPolicyAndNotifyManager.shared.isOnWiFi ? "当前网络：Wi-Fi / 有线" : "当前网络：蜂窝移动网络")
                content.secondaryText = netText
                content.image = UIImage(systemName: "wifi")
                let sw = UISwitch()
                sw.isOn = DownloadPolicyAndNotifyManager.shared.wifiOnlyDownloads
                sw.onTintColor = Theme.accent(for: store.activeMode)
                sw.addTarget(self, action: #selector(didToggleWifiOnly(_:)), for: .valueChanged)
                cell.accessoryView = sw
                cell.selectionStyle = .none
            case 1:
                content.text = "下载完成时效性通知"
                content.secondaryText = "后台离线视频/音频缓存完毕立即弹出提醒"
                content.image = UIImage(systemName: "bell.badge")
                let sw = UISwitch()
                sw.isOn = DownloadPolicyAndNotifyManager.shared.notificationsEnabled
                sw.onTintColor = Theme.accent(for: store.activeMode)
                sw.addTarget(self, action: #selector(didToggleNotify(_:)), for: .valueChanged)
                cell.accessoryView = sw
                cell.selectionStyle = .none
            default:
                content.text = "发送一条测试通知"
                content.secondaryText = "验证时效性通知权限与横幅展示"
                content.image = UIImage(systemName: "paperplane")
            }

        case .none:
            break
        }

        content.secondaryTextProperties.color = Theme.textSecondary
        content.secondaryTextProperties.numberOfLines = 2
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .webdav:
            switch indexPath.row {
            case 0:
                presentWebDAVConfigAlert()
            case 1:
                runWebDAVAction { try await WebDAVSyncManager.shared.testConnection() }
            case 2:
                runWebDAVAction { try await WebDAVSyncManager.shared.uploadBackup(store: self.store) }
            case 3:
                runWebDAVAction { try await WebDAVSyncManager.shared.downloadAndRestore(store: self.store) }
            case 5:
                navigationController?.pushViewController(WebDAVSyncViewController(store: store), animated: true)
            default:
                break
            }
        case .icloudKV:
            if indexPath.row == 1 {
                ICloudKVSyncManager.shared.syncNow()
                tableView.reloadData()
                ToastPresenter.show(ICloudKVSyncManager.shared.lastSyncStatusText, in: self)
            }
        case .downloadPolicy:
            if indexPath.row == 2 {
                DownloadPolicyAndNotifyManager.shared.requestNotificationAuthorizationIfNeeded()
                DownloadPolicyAndNotifyManager.shared.sendTimeSensitiveNotification(
                    identifier: "mydouyin.test.\(UUID().uuidString)",
                    title: "MyDouyin 通知测试",
                    body: "时效性通知已就绪，离线缓存完成后将第一时间提醒你。"
                )
                ToastPresenter.show("已发送测试通知", in: self)
            }
        case .none:
            break
        }
    }

    private func runWebDAVAction(_ operation: @escaping () async throws -> String) {
        guard !isBusy else { return }
        isBusy = true
        tableView.reloadData()
        Task { [weak self] in
            guard let self else { return }
            do {
                let message = try await operation()
                self.isBusy = false
                self.tableView.reloadData()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                ToastPresenter.show(message, in: self)
            } catch {
                self.isBusy = false
                self.tableView.reloadData()
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                ToastPresenter.show(error.localizedDescription, in: self)
            }
        }
    }

    private func presentWebDAVConfigAlert() {
        let cfg = WebDAVSyncManager.shared.config
        let alert = UIAlertController(
            title: "WebDAV 服务器配置",
            message: "支持 OpenList / Alist / 坚果云 / 群晖 / 飞牛 NAS 等标准 WebDAV 服务，密码仅加密存于系统 Keychain。",
            preferredStyle: .alert
        )
        alert.addTextField { tf in
            tf.placeholder = "服务器地址，例如 https://dav.jianguoyun.com/dav/"
            tf.text = cfg.serverURL
            tf.keyboardType = .URL
            tf.autocapitalizationType = .none
            tf.autocorrectionType = .no
        }
        alert.addTextField { tf in
            tf.placeholder = "用户名"
            tf.text = cfg.username
            tf.autocapitalizationType = .none
            tf.autocorrectionType = .no
        }
        alert.addTextField { tf in
            tf.placeholder = "应用密码（留空则保持原密码）"
            tf.isSecureTextEntry = true
        }
        alert.addTextField { tf in
            tf.placeholder = "远端目录名（默认 MyDouyinBackup）"
            tf.text = cfg.remoteDirectory
            tf.autocapitalizationType = .none
            tf.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self] _ in
            guard let self, let fields = alert.textFields, fields.count == 4 else { return }
            let url = fields[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let user = fields[1].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let pass = fields[2].text ?? ""
            let dir = fields[3].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            WebDAVSyncManager.shared.updateConfig {
                $0.serverURL = url
                $0.username = user
                $0.remoteDirectory = dir.isEmpty ? "MyDouyinBackup" : dir
            }
            if !pass.isEmpty {
                WebDAVSyncManager.shared.password = pass
            }
            self.tableView.reloadData()
            ToastPresenter.show("WebDAV 配置已保存", in: self)
        })
        present(alert, animated: true)
    }

    @objc private func didToggleWebDAVAuto(_ sender: UISwitch) {
        WebDAVSyncManager.shared.updateConfig { $0.autoSyncEnabled = sender.isOn }
    }

    @objc private func didToggleICloudKV(_ sender: UISwitch) {
        ICloudKVSyncManager.shared.isEnabled = sender.isOn
        tableView.reloadData()
    }

    @objc private func didToggleWifiOnly(_ sender: UISwitch) {
        DownloadPolicyAndNotifyManager.shared.wifiOnlyDownloads = sender.isOn
        if ICloudKVSyncManager.shared.isEnabled {
            ICloudKVSyncManager.shared.pushToCloud()
        }
    }

    @objc private func didToggleNotify(_ sender: UISwitch) {
        DownloadPolicyAndNotifyManager.shared.notificationsEnabled = sender.isOn
    }
}
