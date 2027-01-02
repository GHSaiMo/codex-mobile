// Adapted from Multigravity's ShareExtensionHandoff. See ../Multigravity-LICENSE.txt.
import Foundation

/// Shared App Group handoff contract between `ShareExtension` and `CodexMobile` (Modex).
///
/// The Share Extension stages extracted texts, URLs, and media/file copies inside
/// `<AppGroupContainer>/ShareExtensionInbox/<batchId>/` and writes `manifest.json`
/// atomically as the final step. The main app consumes complete batches on deep link
/// (`modex://share?batch=<id>`) or when returning to foreground.
nonisolated public enum ShareExtensionHandoff {
    public static let inboxDirectoryName = "ShareExtensionInbox"
    public static let manifestFileName = "manifest.json"
    public static let filesDirectoryName = "files"
    public static let diagnosticFileName = "ShareExtensionLastDiagnostic.json"
    public static let deepLinkScheme = "modex"
    public static let deepLinkHost = "share"
    public static let maxBatchAge: TimeInterval = 24 * 60 * 60
    public static let maxOrphanAge: TimeInterval = 5 * 60
    public static let maxFilesPerBatch = 20
    /// Baseline staging copy cap inside the memory-constrained extension process.
    public static let maxCopyBytes: Int64 = 250 * 1024 * 1024

    public static let maxUploadMBDefaultsKey = "modex_max_upload_mb"
    public static let defaultMaxUploadMB: Int = 200
    public static let minMaxUploadMB: Int = 10
    public static let maxConfigurableUploadMB: Int = 4096

    public static let relayMaxUploadMBDefaultsKey = "modex_relay_max_upload_mb"
    public static let defaultRelayMaxUploadMB: Int = 64
    public static let minRelayMaxUploadMB: Int = 10
    public static let maxCustomRelayMaxUploadMB: Int = 256

    public static func normalizedMaxUploadMB(_ raw: Int) -> Int {
        guard raw > 0 else { return defaultMaxUploadMB }
        return min(maxConfigurableUploadMB, max(minMaxUploadMB, raw))
    }

    public static func normalizedRelayMaxUploadMB(_ raw: Int, officialHost: Bool = false) -> Int {
        guard raw > 0 else { return defaultRelayMaxUploadMB }
        let upper = officialHost ? defaultRelayMaxUploadMB : maxCustomRelayMaxUploadMB
        return min(upper, max(minRelayMaxUploadMB, raw))
    }

    public static func configuredMaxUploadMB() -> Int {
        if let shared = UserDefaults(suiteName: appGroupID) {
            let v = shared.integer(forKey: maxUploadMBDefaultsKey)
            if v >= minMaxUploadMB {
                return normalizedMaxUploadMB(v)
            }
        }
        let local = UserDefaults.standard.integer(forKey: maxUploadMBDefaultsKey)
        if local >= minMaxUploadMB {
            return normalizedMaxUploadMB(local)
        }
        return defaultMaxUploadMB
    }

    public static func saveConfiguredMaxUploadMB(_ raw: Int) {
        let normalized = normalizedMaxUploadMB(raw)
        UserDefaults.standard.set(normalized, forKey: maxUploadMBDefaultsKey)
        UserDefaults(suiteName: appGroupID)?.set(normalized, forKey: maxUploadMBDefaultsKey)
    }

    public static func configuredRelayMaxUploadMB() -> Int {
        if let shared = UserDefaults(suiteName: appGroupID) {
            let v = shared.integer(forKey: relayMaxUploadMBDefaultsKey)
            if v >= minRelayMaxUploadMB {
                return normalizedRelayMaxUploadMB(v)
            }
        }
        let local = UserDefaults.standard.integer(forKey: relayMaxUploadMBDefaultsKey)
        if local >= minRelayMaxUploadMB {
            return normalizedRelayMaxUploadMB(local)
        }
        return defaultRelayMaxUploadMB
    }

    public static func saveConfiguredRelayMaxUploadMB(_ raw: Int, officialHost: Bool = false) {
        let normalized = normalizedRelayMaxUploadMB(raw, officialHost: officialHost)
        UserDefaults.standard.set(normalized, forKey: relayMaxUploadMBDefaultsKey)
        UserDefaults(suiteName: appGroupID)?.set(normalized, forKey: relayMaxUploadMBDefaultsKey)
    }

    /// Active staging copy cap inside ShareExtension: scales with the gateway-synced upload limit
    /// because payload extraction streams in fixed ~256 KB chunks.
    public static var effectiveMaxCopyBytes: Int64 {
        max(maxCopyBytes, Int64(configuredMaxUploadMB()) * 1024 * 1024)
    }

    public static var appGroupID: String {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "ModexAppGroupIdentifier") as? String,
           !configured.isEmpty,
           !configured.contains("$(") {
            return configured
        }
        if let bid = Bundle.main.bundleIdentifier, !bid.isEmpty {
            let hostBid = bid.hasSuffix(".ShareExtension")
                ? String(bid.dropLast(".ShareExtension".count))
                : bid
            return "group.\(hostBid)"
        }
        return "group.com.example.codexmobile"
    }

    public static func inboxRootURL(fileManager: FileManager = .default) -> URL? {
        guard let container = fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else {
            return nil
        }
        return container.appendingPathComponent(inboxDirectoryName, isDirectory: true)
    }

    public static func diagnosticFileURL(fileManager: FileManager = .default) -> URL? {
        guard let container = fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else {
            return nil
        }
        return container
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Caches", isDirectory: true)
            .appendingPathComponent(diagnosticFileName, isDirectory: false)
    }

    public static func normalizeDarwinPrivatePrefix(_ path: String) -> String {
        for prefix in ["/private/var", "/private/tmp", "/private/etc"] {
            if path == prefix || path.hasPrefix(prefix + "/") {
                return String(path.dropFirst("/private".count))
            }
        }
        return path
    }

    public static func canonicalPath(_ url: URL, resolveSymlinks: Bool, fileManager: FileManager = .default) -> String {
        let std = url.standardized
        guard resolveSymlinks else {
            return normalizeDarwinPrivatePrefix(std.path)
        }
        var current = std
        for _ in 0..<16 {
            if let attrs = try? fileManager.attributesOfItem(atPath: current.path),
               (attrs[.type] as? FileAttributeType) == .typeSymbolicLink,
               let dest = try? fileManager.destinationOfSymbolicLink(atPath: current.path) {
                if dest.hasPrefix("/") {
                    current = URL(fileURLWithPath: dest).standardized
                } else {
                    current = current.deletingLastPathComponent().appendingPathComponent(dest).standardized
                }
                continue
            }
            break
        }
        if fileManager.fileExists(atPath: current.path) {
            return normalizeDarwinPrivatePrefix(current.resolvingSymlinksInPath().standardized.path)
        }
        var tail: [String] = []
        var cursor = current
        while cursor.path != "/" && !cursor.path.isEmpty && !fileManager.fileExists(atPath: cursor.path) {
            tail.append(cursor.lastPathComponent)
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            cursor = parent
        }
        var resolved = cursor.resolvingSymlinksInPath()
        for component in tail.reversed() {
            resolved.appendPathComponent(component)
        }
        return normalizeDarwinPrivatePrefix(resolved.standardized.path)
    }

    public static func isPathContained(
        _ candidate: URL,
        inside directory: URL,
        resolveSymlinks: Bool,
        fileManager: FileManager = .default
    ) -> Bool {
        let basePath = canonicalPath(directory, resolveSymlinks: resolveSymlinks, fileManager: fileManager)
        let targetPath = canonicalPath(candidate, resolveSymlinks: resolveSymlinks, fileManager: fileManager)
        let prefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        return targetPath.hasPrefix(prefix)
    }

    /// Removes `fileURL`'s parent directory only when that parent directory is strictly contained
    /// inside `root` (never removing `root` itself or any path outside `root`).
    @discardableResult
    public static func removeContainedParentDirectory(
        of fileURL: URL,
        inside root: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        let parentDir = fileURL.deletingLastPathComponent()
        guard isPathContained(parentDir, inside: root, resolveSymlinks: false, fileManager: fileManager) else {
            return false
        }
        try? fileManager.removeItem(at: parentDir)
        return true
    }

    public static func deepLinkURL(batchId: String) -> URL? {
        var components = URLComponents()
        components.scheme = deepLinkScheme
        components.host = deepLinkHost
        components.queryItems = [URLQueryItem(name: "batch", value: batchId)]
        return components.url
    }

    public struct FileEntry: Codable, Equatable, Sendable {
        public let storedName: String
        public let originalName: String
        public let isImage: Bool
        public let oversizedBytes: Int64?

        public init(
            storedName: String,
            originalName: String,
            isImage: Bool,
            oversizedBytes: Int64? = nil
        ) {
            self.storedName = storedName
            self.originalName = originalName
            self.isImage = isImage
            self.oversizedBytes = oversizedBytes
        }
    }

    public struct Manifest: Codable, Equatable, Sendable {
        public let id: String
        public let createdAt: Date
        public let text: String?
        public let files: [FileEntry]

        public init(id: String, createdAt: Date = Date(), text: String?, files: [FileEntry]) {
            self.id = id
            self.createdAt = createdAt
            self.text = text
            self.files = files
        }
    }
}
