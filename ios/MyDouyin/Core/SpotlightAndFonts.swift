import CoreSpotlight
import CoreText
import Foundation
import UIKit
import UniformTypeIdentifiers

extension Notification.Name {
    static let myDouyinSubtitleStyleDidChange = Notification.Name("MyDouyin.SubtitleStyleDidChange")
    static let myDouyinCustomFontsDidChange = Notification.Name("MyDouyin.CustomFontsDidChange")
}

// MARK: - Subtitle Style & Timing Offset Store

struct SubtitleStyleConfig: Codable, Sendable, Equatable {
    var fontSize: CGFloat = 15
    var bottomExtraOffset: CGFloat = 0
    var backgroundOpacity: CGFloat = 0.66
    var textOutlineEnabled: Bool = true
    var timeOffsetSec: Double = 0
    var bilingualSecondaryScale: CGFloat = 0.84

    mutating func clamped() {
        fontSize = min(max(fontSize, 12), 30)
        bottomExtraOffset = min(max(bottomExtraOffset, 0), 140)
        backgroundOpacity = min(max(backgroundOpacity, 0), 0.95)
        timeOffsetSec = min(max((timeOffsetSec * 2).rounded() / 2, -10.0), 10.0)
        bilingualSecondaryScale = min(max(bilingualSecondaryScale, 0.7), 1.0)
    }
}

@MainActor
final class SubtitleStyleStore {
    static let shared = SubtitleStyleStore()
    private static let key = "MyDouyin.subtitle.style.v1"

    private(set) var config: SubtitleStyleConfig

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode(SubtitleStyleConfig.self, from: data) {
            config = decoded
        } else {
            config = SubtitleStyleConfig()
        }
    }

    func update(_ mutate: (inout SubtitleStyleConfig) -> Void) {
        var next = config
        mutate(&next)
        next.clamped()
        guard next != config else { return }
        config = next
        if let data = try? JSONEncoder().encode(next) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
        NotificationCenter.default.post(name: .myDouyinSubtitleStyleDidChange, object: self)
        if ICloudKVSyncManager.shared.isEnabled {
            ICloudKVSyncManager.shared.pushToCloud()
        }
    }

    func reset() {
        update { $0 = SubtitleStyleConfig() }
    }

    /// Adjusted lookup timestamp taking user-configured subtitle sync offset into account.
    nonisolated static func adjustedPlaybackSecond(_ playbackSec: Double, offsetSec: Double) -> Double {
        max(0, playbackSec + offsetSec)
    }
}

// MARK: - Reader Custom Font Library (.ttf / .otf)

struct InstalledCustomFont: Codable, Sendable, Equatable {
    let postScriptName: String
    let displayName: String
    let fileName: String
}

@MainActor
final class CustomFontLibrary {
    static let shared = CustomFontLibrary()

    private static let manifestKey = "MyDouyin.reader.customFonts.v1"
    private static let selectedKey = "MyDouyin.reader.selectedFontName"

    private(set) var fonts: [InstalledCustomFont] = []

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.manifestKey),
           let decoded = try? JSONDecoder().decode([InstalledCustomFont].self, from: data) {
            fonts = decoded
        }
    }

    nonisolated static var fontsDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("MyDouyin", isDirectory: true)
            .appendingPathComponent("custom-fonts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var selectedFontName: String? {
        get {
            let raw = UserDefaults.standard.string(forKey: Self.selectedKey)
            return raw?.isEmpty == false ? raw : nil
        }
        set {
            UserDefaults.standard.set(newValue ?? "", forKey: Self.selectedKey)
            NotificationCenter.default.post(name: .myDouyinCustomFontsDidChange, object: self)
        }
    }

    func registerAllInstalledFonts() {
        for font in fonts {
            let url = Self.fontsDirectoryURL.appendingPathComponent(font.fileName)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    func importFont(from sourceURL: URL) throws -> InstalledCustomFont {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        let safeName = sourceURL.lastPathComponent.isEmpty ? "CustomFont-\(UUID().uuidString.prefix(6)).ttf" : sourceURL.lastPathComponent
        let destURL = Self.fontsDirectoryURL.appendingPathComponent(safeName)
        if FileManager.default.fileExists(atPath: destURL.path) {
            try? FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.copyItem(at: sourceURL, to: destURL)

        var errorRef: Unmanaged<CFError>?
        _ = CTFontManagerRegisterFontsForURL(destURL as CFURL, .process, &errorRef)

        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(destURL as CFURL) as? [CTFontDescriptor],
              let first = descriptors.first,
              let psName = CTFontDescriptorCopyAttribute(first, kCTFontNameAttribute) as? String else {
            try? FileManager.default.removeItem(at: destURL)
            throw NSError(domain: "CustomFontLibrary", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法解析该字体文件，请确认是有效的 TTF/OTF 字体"])
        }
        let family = (CTFontDescriptorCopyAttribute(first, kCTFontDisplayNameAttribute) as? String)
            ?? (CTFontDescriptorCopyAttribute(first, kCTFontFamilyNameAttribute) as? String)
            ?? safeName

        let entry = InstalledCustomFont(postScriptName: psName, displayName: family, fileName: safeName)
        fonts.removeAll { $0.postScriptName == psName }
        fonts.append(entry)
        saveManifest()
        selectedFontName = psName
        return entry
    }

    func removeFont(postScriptName: String) {
        if let entry = fonts.first(where: { $0.postScriptName == postScriptName }) {
            let url = Self.fontsDirectoryURL.appendingPathComponent(entry.fileName)
            CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
            try? FileManager.default.removeItem(at: url)
        }
        fonts.removeAll { $0.postScriptName == postScriptName }
        if selectedFontName == postScriptName {
            selectedFontName = nil
        }
        saveManifest()
    }

    func readerBodyFont(size: CGFloat) -> UIFont {
        if let custom = selectedFontName, let font = UIFont(name: custom, size: size) {
            return font
        }
        return UIFont(name: "PingFangSC-Regular", size: size) ?? .systemFont(ofSize: size, weight: .regular)
    }

    private func saveManifest() {
        if let data = try? JSONEncoder().encode(fonts) {
            UserDefaults.standard.set(data, forKey: Self.manifestKey)
        }
        NotificationCenter.default.post(name: .myDouyinCustomFontsDidChange, object: self)
    }
}

// MARK: - CoreSpotlight & Siri Activity Manager

struct SpotlightMediaEntry: Codable, Sendable, Equatable {
    let identifier: String
    let sourceRaw: String
    let cardId: String
    let title: String
    let subtitle: String
    let author: String
    let coverURLString: String?
    let aspectRaw: String
    let isLive: Bool
    let isVertical: Bool
    let episode: Int
    let totalEpisodes: Int
    let indexedAt: Date

    func toMediaCard() -> MediaCard {
        let mode = ModeID(rawValue: sourceRaw)
        let aspect = MediaAspect(rawValue: aspectRaw) ?? .landscape
        return MediaCard(
            id: cardId,
            source: mode,
            title: title,
            subtitle: subtitle,
            author: author,
            authorId: "",
            aspect: aspect,
            badge: "",
            categoryTag: mode.label,
            score: "",
            durationSec: 0,
            progressSec: 0,
            episode: episode,
            totalEpisodes: totalEpisodes,
            isLive: isLive,
            isVertical: isVertical,
            viewerCountText: "",
            likeCountText: "",
            commentCountText: "",
            publishedText: "",
            artworkMood: .slateCobalt,
            artworkMonogram: String(title.prefix(2)),
            coverURL: coverURLString.flatMap(URL.init(string:))
        )
    }
}

@MainActor
final class SpotlightIndexManager {
    static let shared = SpotlightIndexManager()

    static let domainIdentifier = "app.koala827.aquarius9689.media"
    static let openMediaActivityType = "dev.margbug.mydouyin.openMedia"
    private static let cacheKey = "MyDouyin.spotlight.entries.v1"
    private static let maxEntries = 120

    private var entries: [String: SpotlightMediaEntry] = [:]

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.cacheKey),
           let decoded = try? JSONDecoder().decode([String: SpotlightMediaEntry].self, from: data) {
            entries = decoded
        }
    }

    static func identifier(for card: MediaCard) -> String {
        "mydouyin::\(card.source.rawValue)::\(card.id)"
    }

    /// Privacy filter: never index items from locked modes or while incognito mode is active.
    static func shouldIndex(_ card: MediaCard, incognito: Bool, lockedModes: Set<String>) -> Bool {
        guard !incognito, !card.id.isEmpty, !card.title.isEmpty else { return false }
        return !lockedModes.contains(card.source.rawValue)
    }

    func index(card: MediaCard) {
        let privacy = PrivacySecurityManager.shared
        guard Self.shouldIndex(card, incognito: privacy.isIncognitoEnabled, lockedModes: privacy.lockedModeIDs) else {
            return
        }
        let id = Self.identifier(for: card)
        let entry = SpotlightMediaEntry(
            identifier: id,
            sourceRaw: card.source.rawValue,
            cardId: card.id,
            title: card.title,
            subtitle: card.subtitle,
            author: card.author,
            coverURLString: card.coverURL?.absoluteString,
            aspectRaw: card.aspect.rawValue,
            isLive: card.isLive,
            isVertical: card.isVertical,
            episode: card.episode,
            totalEpisodes: card.totalEpisodes,
            indexedAt: Date()
        )
        entries[id] = entry
        trimAndPersist()

        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }

        let attr = CSSearchableItemAttributeSet(contentType: .content)
        attr.title = card.title
        attr.contentDescription = [card.source.label, card.author, card.subtitle].filter { !$0.isEmpty }.joined(separator: " · ")
        attr.keywords = [card.source.label, card.author, card.categoryTag, "MyDouyin"].filter { !$0.isEmpty }
        let item = CSSearchableItem(uniqueIdentifier: id, domainIdentifier: Self.domainIdentifier, attributeSet: attr)
        item.expirationDate = Date().addingTimeInterval(60 * 60 * 24 * 30)
        CSSearchableIndex.default().indexSearchableItems([item], completionHandler: nil)
    }

    func indexBatch(_ cards: [MediaCard]) {
        for card in cards.prefix(40) {
            index(card: card)
        }
    }

    func removeLockedModeItems() {
        let locked = PrivacySecurityManager.shared.lockedModeIDs
        let idsToDelete = entries.values.filter { locked.contains($0.sourceRaw) }.map(\.identifier)
        guard !idsToDelete.isEmpty else { return }
        for id in idsToDelete {
            entries.removeValue(forKey: id)
        }
        trimAndPersist()
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: idsToDelete, completionHandler: nil)
        }
    }

    func card(forSpotlightIdentifier identifier: String) -> MediaCard? {
        entries[identifier]?.toMediaCard()
    }

    func makeUserActivity(for card: MediaCard) -> NSUserActivity {
        let activity = NSUserActivity(activityType: Self.openMediaActivityType)
        activity.title = "在 MyDouyin 继续看：\(card.title)"
        activity.isEligibleForSearch = true
        activity.isEligibleForHandoff = true
        activity.isEligibleForPrediction = true
        activity.userInfo = [
            "spotlightId": Self.identifier(for: card),
            "mode": card.source.rawValue,
            "cardId": card.id,
        ]
        return activity
    }

    private func trimAndPersist() {
        if entries.count > Self.maxEntries {
            let sorted = entries.values.sorted { $0.indexedAt > $1.indexedAt }.prefix(Self.maxEntries)
            entries = Dictionary(uniqueKeysWithValues: sorted.map { ($0.identifier, $0) })
        }
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
        }
    }
}
