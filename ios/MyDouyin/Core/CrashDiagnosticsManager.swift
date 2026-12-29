import Darwin
import Foundation
import UIKit
import UserNotifications

// MARK: - Signal-Safe Crash Storage Helpers

private nonisolated(unsafe) var gCrashSignalFilePathBuffer: [CChar] = []
private nonisolated(unsafe) var gCrashActiveScreenBuffer: [CChar] = Array("Unknown".utf8CString)
private nonisolated(unsafe) var gPreviousExceptionHandler: (@convention(c) (NSException) -> Void)?

private func writeCString(_ fd: Int32, _ text: StaticString) {
    text.withUTF8Buffer { buf in
        guard let base = buf.baseAddress else { return }
        _ = Darwin.write(fd, base, buf.count)
    }
}

private func writeInt(_ fd: Int32, _ value: Int32) {
    let v = value
    var buf = [UInt8](repeating: 0, count: 16)
    var idx = buf.count
    let negative = v < 0
    var n = negative ? -Int64(v) : Int64(v)
    if n == 0 {
        idx -= 1
        buf[idx] = 48
    } else {
        while n > 0 {
            idx -= 1
            buf[idx] = UInt8(48 + (n % 10))
            n /= 10
        }
    }
    if negative {
        idx -= 1
        buf[idx] = 45
    }
    buf.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        _ = Darwin.write(fd, base.advanced(by: idx), buf.count - idx)
    }
}

private func myDouyinPosixSignalHandler(_ sig: Int32) {
    if !gCrashSignalFilePathBuffer.isEmpty {
        let fd = gCrashSignalFilePathBuffer.withUnsafeBufferPointer { ptr -> Int32 in
            guard let base = ptr.baseAddress else { return -1 }
            return Darwin.open(base, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        }
        if fd >= 0 {
            writeCString(fd, "SIGNAL=")
            writeInt(fd, sig)
            writeCString(fd, "\nSCREEN=")
            gCrashActiveScreenBuffer.withUnsafeBufferPointer { ptr in
                if let base = ptr.baseAddress, ptr.count > 1 {
                    _ = Darwin.write(fd, base, ptr.count - 1)
                }
            }
            writeCString(fd, "\n")
            Darwin.close(fd)
        }
    }
    Darwin.signal(sig, SIG_DFL)
    Darwin.raise(sig)
}

private func myDouyinUncaughtExceptionHandler(_ exception: NSException) {
    CrashDiagnosticsManager.persistExceptionSynchronously(exception)
    gPreviousExceptionHandler?(exception)
}

// MARK: - Models

struct CrashReportRecord: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let timestamp: Date
    let kind: String
    let name: String
    let reason: String
    let screenName: String
    let appVersion: String
    let osVersion: String
    let deviceModel: String
    let availableMemoryMB: Int
    let callStack: [String]
}

struct RuntimeCapabilityItem: Equatable, Sendable {
    let title: String
    let value: String
    let detail: String
    let healthy: Bool
}

// MARK: - Crash Diagnostics Manager

@MainActor
final class CrashDiagnosticsManager {
    static let shared = CrashDiagnosticsManager()

    private nonisolated static let unreadKey = "MyDouyin.crash.unreadCount"
    private nonisolated static let maxReports = 20

    private var installed = false
    private(set) var activeScreenName: String = "Launch"

    private init() {}

    nonisolated static var reportsDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("MyDouyin", isDirectory: true)
            .appendingPathComponent("crash-reports", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    nonisolated private static var pendingSignalFileURL: URL {
        reportsDirectoryURL.appendingPathComponent("pending-signal.txt")
    }

    func install() {
        guard !installed else { return }
        installed = true
        archivePendingSignalCrashIfPresent()

        let pathString = Self.pendingSignalFileURL.path
        gCrashSignalFilePathBuffer = Array(pathString.utf8CString)

        // Avoid hooking fatal signals during XCTest runs so test runner diagnostics stay intact.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            gPreviousExceptionHandler = NSGetUncaughtExceptionHandler()
            NSSetUncaughtExceptionHandler(myDouyinUncaughtExceptionHandler)
            for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP] {
                Darwin.signal(sig, myDouyinPosixSignalHandler)
            }
        }
    }

    func recordActiveScreen(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        activeScreenName = trimmed
        gCrashActiveScreenBuffer = Array(trimmed.utf8CString)
    }

    var unreadCrashCount: Int {
        UserDefaults.standard.integer(forKey: Self.unreadKey)
    }

    func markAllRead() {
        UserDefaults.standard.set(0, forKey: Self.unreadKey)
    }

    nonisolated static func persistExceptionSynchronously(_ exception: NSException) {
        let screen = gCrashActiveScreenBuffer.withUnsafeBufferPointer { ptr -> String in
            guard let base = ptr.baseAddress else { return "Unknown" }
            return String(cString: base)
        }
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let availMB = currentAvailableMemoryMB()
        let record = CrashReportRecord(
            id: UUID().uuidString,
            timestamp: Date(),
            kind: "NSException",
            name: exception.name.rawValue,
            reason: exception.reason ?? "Unknown exception reason",
            screenName: screen,
            appVersion: appVersion,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            deviceModel: hardwareModelIdentifier(),
            availableMemoryMB: availMB,
            callStack: Array(exception.callStackSymbols.prefix(40))
        )
        saveRecord(record)
        let current = UserDefaults.standard.integer(forKey: unreadKey)
        UserDefaults.standard.set(current + 1, forKey: unreadKey)
        UserDefaults.standard.synchronize()
    }

    func recordDiagnosticEvent(name: String, reason: String, stack: [String] = Thread.callStackSymbols) {
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let record = CrashReportRecord(
            id: UUID().uuidString,
            timestamp: Date(),
            kind: "Diagnostic",
            name: name,
            reason: reason,
            screenName: activeScreenName,
            appVersion: appVersion,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            deviceModel: Self.hardwareModelIdentifier(),
            availableMemoryMB: Self.currentAvailableMemoryMB(),
            callStack: Array(stack.prefix(30))
        )
        Self.saveRecord(record)
    }

    func allReports() -> [CrashReportRecord] {
        let dir = Self.reportsDirectoryURL
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let reports: [CrashReportRecord] = urls
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(CrashReportRecord.self, from: data)
            }
            .sorted { $0.timestamp > $1.timestamp }
        return reports
    }

    func clearAllReports() {
        let dir = Self.reportsDirectoryURL
        if let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for url in urls {
                try? FileManager.default.removeItem(at: url)
            }
        }
        markAllRead()
    }

    private func archivePendingSignalCrashIfPresent() {
        let pendingURL = Self.pendingSignalFileURL
        guard FileManager.default.fileExists(atPath: pendingURL.path),
              let content = try? String(contentsOf: pendingURL, encoding: .utf8) else {
            return
        }
        try? FileManager.default.removeItem(at: pendingURL)

        var sigCode = "UNKNOWN"
        var screen = "Unknown"
        for line in content.components(separatedBy: "\n") {
            if line.hasPrefix("SIGNAL=") {
                sigCode = String(line.dropFirst("SIGNAL=".count))
            } else if line.hasPrefix("SCREEN=") {
                screen = String(line.dropFirst("SCREEN=".count))
            }
        }
        let sigName: String
        switch Int32(sigCode) {
        case SIGABRT: sigName = "SIGABRT (6)"
        case SIGSEGV: sigName = "SIGSEGV (11)"
        case SIGBUS: sigName = "SIGBUS (10)"
        case SIGILL: sigName = "SIGILL (4)"
        case SIGFPE: sigName = "SIGFPE (8)"
        case SIGTRAP: sigName = "SIGTRAP (5)"
        default: sigName = "SIGNAL(\(sigCode))"
        }
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let record = CrashReportRecord(
            id: UUID().uuidString,
            timestamp: Date(),
            kind: "Signal",
            name: sigName,
            reason: "进程收到原生异常信号 \(sigName) 终止",
            screenName: screen,
            appVersion: appVersion,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            deviceModel: Self.hardwareModelIdentifier(),
            availableMemoryMB: Self.currentAvailableMemoryMB(),
            callStack: ["Signal handler captured termination on screen: \(screen)"]
        )
        Self.saveRecord(record)
        UserDefaults.standard.set(unreadCrashCount + 1, forKey: Self.unreadKey)
    }

    nonisolated static func saveRecord(_ record: CrashReportRecord) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(record) else { return }
        let fileName = "crash-\(Int(record.timestamp.timeIntervalSince1970))-\(record.id.prefix(8)).json"
        let url = reportsDirectoryURL.appendingPathComponent(fileName)
        try? data.write(to: url, options: .atomic)
        pruneOldReports()
    }

    nonisolated private static func pruneOldReports() {
        let dir = reportsDirectoryURL
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let jsonURLs = urls.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        if jsonURLs.count > maxReports {
            for obsolete in jsonURLs.dropFirst(maxReports) {
                try? FileManager.default.removeItem(at: obsolete)
            }
        }
    }

    nonisolated static func currentAvailableMemoryMB() -> Int {
        let bytes = os_proc_available_memory()
        return Int(bytes / (1024 * 1024))
    }

    nonisolated static func physicalMemoryGB() -> Double {
        Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)
    }

    nonisolated static func hardwareModelIdentifier() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        return withUnsafePointer(to: &sysinfo.machine) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) {
                String(cString: $0)
            }
        }
    }

    func runtimeCapabilities(notificationAuthorized: Bool, wifiSSID: String?) -> [RuntimeCapabilityItem] {
        let bundleId = Bundle.main.bundleIdentifier ?? "unknown"
        let availMB = Self.currentAvailableMemoryMB()
        let physGB = String(format: "%.1f GB", Self.physicalMemoryGB())
        let highMemLikely = availMB >= 2200 || ProcessInfo.processInfo.physicalMemory >= 6 * 1024 * 1024 * 1024
        let icloudOn = ICloudKVSyncManager.shared.isEnabled
        let wifiDetail = wifiSSID.map { "当前 Wi-Fi：\($0)" } ?? (DownloadPolicyAndNotifyManager.shared.isOnWiFi ? "已连接 Wi-Fi（未授予位置或无 SSID）" : "当前非 Wi-Fi 网络")

        return [
            RuntimeCapabilityItem(
                title: "签名 Bundle ID",
                value: bundleId,
                detail: bundleId == "app.koala827.aquarius9689" ? "已匹配个人高阶 Ad-Hoc 证书" : "开发/通用包标识",
                healthy: true
            ),
            RuntimeCapabilityItem(
                title: "可用内存配额",
                value: "\(availMB) MB（物理 \(physGB)）",
                detail: highMemLikely ? "高内存配额生效，可稳定承载双页漫画与高清硬解" : "标准可用内存区间",
                healthy: availMB >= 600
            ),
            RuntimeCapabilityItem(
                title: "iCloud KV 轻量同步",
                value: icloudOn ? "已开启" : "未开启",
                detail: ICloudKVSyncManager.shared.lastSyncStatusText,
                healthy: true
            ),
            RuntimeCapabilityItem(
                title: "WebDAV 双向云同步",
                value: WebDAVSyncManager.shared.isConfigured ? "已配置" : "未配置",
                detail: WebDAVSyncManager.shared.config.lastSyncSummary.isEmpty ? "可在「云同步」中绑定 NAS / OpenList / 坚果云" : WebDAVSyncManager.shared.config.lastSyncSummary,
                healthy: true
            ),
            RuntimeCapabilityItem(
                title: "网络与 Wi-Fi 策略",
                value: DownloadPolicyAndNotifyManager.shared.wifiOnlyDownloads ? "仅 Wi-Fi 下载" : "不限网络",
                detail: wifiDetail,
                healthy: true
            ),
            RuntimeCapabilityItem(
                title: "时效性通知",
                value: notificationAuthorized ? "已授权" : "未授权",
                detail: "用于离线下载完成与追漫更新提醒",
                healthy: notificationAuthorized
            ),
        ]
    }

    func formattedExportText(reports: [CrashReportRecord]) -> String {
        let formatter = ISO8601DateFormatter()
        var lines: [String] = [
            "=== MyDouyin 崩溃与运行时诊断报告 ===",
            "生成时间: \(formatter.string(from: Date()))",
            "Bundle ID: \(Bundle.main.bundleIdentifier ?? "unknown")",
            "App 版本: \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")",
            "设备型号: \(Self.hardwareModelIdentifier()) | 物理内存: \(String(format: "%.1f", Self.physicalMemoryGB())) GB | 当前可用内存: \(Self.currentAvailableMemoryMB()) MB",
            "历史崩溃条数: \(reports.count)",
            "",
        ]
        for (idx, r) in reports.prefix(5).enumerated() {
            lines.append("--- #\(idx + 1) [\(r.kind)] \(r.name) @ \(formatter.string(from: r.timestamp)) ---")
            lines.append("页面: \(r.screenName) | 可用内存: \(r.availableMemoryMB) MB")
            lines.append("原因: \(r.reason)")
            lines.append(contentsOf: r.callStack.prefix(20))
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Crash Diagnostics View Controller

@MainActor
final class CrashDiagnosticsViewController: UITableViewController {
    private var capabilities: [RuntimeCapabilityItem] = []
    private var reports: [CrashReportRecord] = []

    init() {
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "崩溃日志与运行诊断"
        view.backgroundColor = Theme.canvas
        tableView.backgroundColor = Theme.canvas
        tableView.separatorColor = Theme.hairline
        tableView.cellLayoutMarginsFollowReadableWidth = true
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "diagCell")

        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.up"), style: .plain, target: self, action: #selector(didTapExport)),
            UIBarButtonItem(image: UIImage(systemName: "trash"), style: .plain, target: self, action: #selector(didTapClear)),
        ]
        CrashDiagnosticsManager.shared.markAllRead()
        reloadDataAsync()
    }

    private func reloadDataAsync() {
        reports = CrashDiagnosticsManager.shared.allReports()
        capabilities = CrashDiagnosticsManager.shared.runtimeCapabilities(notificationAuthorized: false, wifiSSID: nil)
        tableView.reloadData()
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }

        Task { [weak self] in
            let notifSettings = await UNUserNotificationCenter.current().notificationSettings()
            let authorized = notifSettings.authorizationStatus == .authorized || notifSettings.authorizationStatus == .provisional
            let ssid = await DownloadPolicyAndNotifyManager.shared.fetchCurrentWiFiSSID()
            guard let self else { return }
            self.capabilities = CrashDiagnosticsManager.shared.runtimeCapabilities(notificationAuthorized: authorized, wifiSSID: ssid)
            self.tableView.reloadData()
        }
    }

    @objc private func didTapExport() {
        let text = CrashDiagnosticsManager.shared.formattedExportText(reports: reports)
        UIPasteboard.general.string = text
        let activity = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.barButtonItem = navigationItem.rightBarButtonItems?.first
        }
        present(activity, animated: true)
    }

    @objc private func didTapClear() {
        CrashDiagnosticsManager.shared.clearAllReports()
        reloadDataAsync()
        ToastPresenter.show("已清空本地崩溃记录", in: self)
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        2
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "证书高阶权限与运行时状态" : "历史崩溃捕获记录（共 \(reports.count) 条）"
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 { return capabilities.count }
        return max(1, reports.count)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "diagCell", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        if indexPath.section == 0 {
            let item = capabilities[indexPath.row]
            content.text = "\(item.title)：\(item.value)"
            content.secondaryText = item.detail
            content.secondaryTextProperties.color = Theme.textSecondary
            content.secondaryTextProperties.numberOfLines = 2
            content.image = UIImage(systemName: item.healthy ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
            content.imageProperties.tintColor = item.healthy ? .systemGreen : .systemOrange
            cell.accessoryType = .none
            cell.selectionStyle = .none
        } else if reports.isEmpty {
            content.text = "运行稳定，暂无崩溃记录"
            content.secondaryText = "已启用 NSException 与 POSIX 异常信号捕获，如发生闪退将在下次启动自动归档堆栈。"
            content.secondaryTextProperties.color = Theme.textSecondary
            content.secondaryTextProperties.numberOfLines = 2
            content.image = UIImage(systemName: "shield.checkmark.fill")
            content.imageProperties.tintColor = .systemGreen
            cell.accessoryType = .none
            cell.selectionStyle = .none
        } else {
            let r = reports[indexPath.row]
            let fmt = DateFormatter()
            fmt.dateFormat = "MM-dd HH:mm:ss"
            content.text = "[\(r.kind)] \(r.name) · \(fmt.string(from: r.timestamp))"
            content.secondaryText = "页面：\(r.screenName) | \(r.reason)"
            content.secondaryTextProperties.color = Theme.textSecondary
            content.secondaryTextProperties.numberOfLines = 2
            content.image = UIImage(systemName: "ant.fill")
            content.imageProperties.tintColor = .systemRed
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
        }
        cell.contentConfiguration = content
        cell.backgroundColor = Theme.surface
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 1, reports.indices.contains(indexPath.row) else { return }
        let report = reports[indexPath.row]
        let stackText = """
        时间: \(report.timestamp)
        类型: \(report.kind) / \(report.name)
        页面: \(report.screenName)
        可用内存: \(report.availableMemoryMB) MB
        原因: \(report.reason)

        \(report.callStack.joined(separator: "\n"))
        """
        let alert = UIAlertController(title: report.name, message: String(stackText.prefix(1800)), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "复制完整堆栈", style: .default) { [weak self] _ in
            UIPasteboard.general.string = stackText
            ToastPresenter.show("已复制崩溃堆栈", in: self)
        })
        alert.addAction(UIAlertAction(title: "关闭", style: .cancel))
        present(alert, animated: true)
    }
}
