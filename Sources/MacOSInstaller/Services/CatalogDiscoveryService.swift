import Foundation

public struct CatalogDiscoveryResult: Sendable {
    public let releases: [MacOSRelease]
    public let activeCatalogURL: URL?
    public let probedMaxMajor: Int
    public let softwareUpdateCount: Int
    public let sucatalogCount: Int
    public let warnings: [String]
}

private struct DistCacheEntry: Codable, Sendable {
    let title: String?
    let version: String
    let build: String
}

/// High-speed dual-engine macOS 14+ release discovery service:
/// - Phase 1 (Fast, ~2-4s cold / ~1s warm): Dynamically probes Apple's official SUCatalog
///   (up to future macOS 28/29/30+), skips legacy <14 products pre-fetch, caches immutable
///   `.dist` metadata by `productID`, and returns results immediately without blocking on `softwareupdate`.
/// - Phase 2 (Background): Runs `softwareupdate --list-full-installers` asynchronously and merges results.
public actor CatalogDiscoveryService {
    public static let minimumMajorVersion = 14

    private static let legacySuffix = "15-14-13-12-10.16-10.15-10.14-10.13-10.12-10.11-10.10-10.9-mountainlion-lion-snowleopard-leopard.merged-1.sucatalog"
    private static let baseCatalogHost = "https://swscan.apple.com/content/catalogs/others/"
    private static let knownLegacyPre14Identifiers: Set<String> = [
        "com.apple.pkg.InstallAssistant.macOSBigSur",
        "com.apple.pkg.InstallAssistant.macOSMonterey",
        "com.apple.pkg.InstallAssistant.macOSVentura"
    ]

    private let session: URLSession
    private var distCache: [String: DistCacheEntry] = [:]
    private let distCacheURL: URL

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 40
        config.httpMaximumConnectionsPerHost = 16
        self.session = URLSession(configuration: config)

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.distCacheURL = appSupport
            .appendingPathComponent("ALlenit_macos安装器", isDirectory: true)
            .appendingPathComponent("dist_metadata_cache.json")

        if let data = try? Data(contentsOf: distCacheURL),
           let decoded = try? JSONDecoder().decode([String: DistCacheEntry].self, from: data) {
            self.distCache = decoded
        }
    }

    private func persistDistCache() {
        guard let data = try? JSONEncoder().encode(distCache) else { return }
        let dir = distCacheURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: distCacheURL, options: .atomic)
    }

    /// Validates and normalizes a catalog or download URL:
    /// - Strictly requires HTTPS (auto-upgrades `http://` only for `*.apple.com` hosts)
    /// - Rejects `file://`, `ftp://`, or arbitrary non-HTTPS URLs.
    public static func sanitizeHTTPSURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var comps = URLComponents(string: trimmed) else { return nil }
        guard let scheme = comps.scheme?.lowercased(), let host = comps.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        if scheme == "https" {
            return comps.url
        }
        if scheme == "http" && (host == "apple.com" || host.hasSuffix(".apple.com")) {
            comps.scheme = "https"
            return comps.url
        }
        return nil
    }

    /// Computes candidate catalog URLs dynamically from future versions down to macOS 14.
    public static func candidateCatalogURLs(
        channel: CatalogChannel,
        customCatalogURL: String? = nil,
        referenceDate: Date = Date()
    ) -> (urls: [(major: Int, url: URL)], maxProbedMajor: Int, customURLWarning: String?) {
        var result: [(Int, URL)] = []

        if let custom = customCatalogURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            if let safeURL = sanitizeHTTPSURL(custom) {
                result.append((999, safeURL))
                return (result, 999, nil)
            } else {
                let auto = candidateCatalogURLs(channel: channel, customCatalogURL: nil, referenceDate: referenceDate)
                return (auto.urls, auto.maxProbedMajor, "自定义目录 URL 无效或非 HTTPS 协议，已自动回退到 Apple 官方目录。")
            }
        }

        let year = Calendar.current.component(.year, from: referenceDate)
        let yearShort = year % 100
        let maxMajor = max(yearShort + 4, 30)

        for top in stride(from: maxMajor, through: 26, by: -1) {
            let modernChain = stride(from: top, through: 26, by: -1).map(String.init).joined(separator: "-")
            if let token = channel.urlToken {
                let seedStr = "\(baseCatalogHost)index-\(top)\(token)-\(modernChain)-\(legacySuffix)"
                if let url = URL(string: seedStr) {
                    result.append((top, url))
                }
            }
            let pubStr = "\(baseCatalogHost)index-\(modernChain)-\(legacySuffix)"
            if let url = URL(string: pubStr) {
                result.append((top, url))
            }
        }

        if let url15 = URL(string: "\(baseCatalogHost)index-\(legacySuffix)") {
            result.append((15, url15))
        }
        let suffix14 = legacySuffix.replacingOccurrences(of: "15-", with: "")
        if let url14 = URL(string: "\(baseCatalogHost)index-\(suffix14)") {
            result.append((14, url14))
        }

        return (result, maxMajor, nil)
    }

    /// Fast Phase-1 discovery: fetches Apple's official SUCatalog only (typically 1-4 seconds).
    public func discoverSUCatalogFast(
        channel: CatalogChannel = .publicRelease,
        customCatalogURL: String? = nil
    ) async -> CatalogDiscoveryResult {
        let (candidates, maxProbed, customWarning) = Self.candidateCatalogURLs(
            channel: channel,
            customCatalogURL: customCatalogURL
        )
        let catalogResult = await fetchFromBestSUCatalog(candidates: candidates)

        var warnings: [String] = []
        if let w = customWarning { warnings.append(w) }
        if let w = catalogResult.warning { warnings.append(w) }

        let sorted = Self.mergeReleases(sucatalog: catalogResult.releases, softwareUpdate: [])
        return CatalogDiscoveryResult(
            releases: sorted,
            activeCatalogURL: catalogResult.catalogURL,
            probedMaxMajor: maxProbed,
            softwareUpdateCount: 0,
            sucatalogCount: catalogResult.releases.count,
            warnings: warnings
        )
    }

    /// Phase-2 background discovery: runs `softwareupdate --list-full-installers`.
    public func discoverSoftwareUpdateOnly() async -> (releases: [MacOSRelease], warning: String?) {
        await fetchFromSoftwareUpdate()
    }

    /// Full combined discovery (both engines).
    public func discoverReleases(
        channel: CatalogChannel = .publicRelease,
        customCatalogURL: String? = nil
    ) async -> CatalogDiscoveryResult {
        async let fastTask = discoverSUCatalogFast(channel: channel, customCatalogURL: customCatalogURL)
        async let suTask = discoverSoftwareUpdateOnly()

        let fast = await fastTask
        let su = await suTask

        var warnings = fast.warnings
        if let w = su.warning { warnings.append(w) }

        let merged = Self.mergeReleases(sucatalog: fast.releases, softwareUpdate: su.releases)
        return CatalogDiscoveryResult(
            releases: merged,
            activeCatalogURL: fast.activeCatalogURL,
            probedMaxMajor: fast.probedMaxMajor,
            softwareUpdateCount: su.releases.count,
            sucatalogCount: fast.sucatalogCount,
            warnings: warnings
        )
    }

    // MARK: - Engine A: Apple SUCatalog Dynamic Probe & Parser

    private func fetchFromBestSUCatalog(
        candidates: [(major: Int, url: URL)]
    ) async -> (releases: [MacOSRelease], catalogURL: URL?, warning: String?) {
        guard let bestURL = await probeHighestAvailableCatalog(candidates: candidates) else {
            return ([], nil, "无法连接到 Apple 官方软件更新目录（swscan.apple.com），正在等待本机 softwareupdate 结果。")
        }

        do {
            let (data, response) = try await session.data(from: bestURL)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                return ([], bestURL, "Apple 目录返回状态码 \(http.statusCode)。")
            }

            let rawProducts = try parseSUCatalogPlist(data)
            let releases = await resolveProductMetadata(rawProducts)
            return (releases, bestURL, nil)
        } catch {
            return ([], bestURL, "解析 Apple 官方目录失败：\(error.localizedDescription)")
        }
    }

    private func probeHighestAvailableCatalog(candidates: [(major: Int, url: URL)]) async -> URL? {
        await withTaskGroup(of: (Int, URL, Bool).self) { group in
            for (index, item) in candidates.enumerated() {
                group.addTask { [session] in
                    var req = URLRequest(url: item.url)
                    req.httpMethod = "HEAD"
                    req.timeoutInterval = 3.5
                    do {
                        let (_, resp) = try await session.data(for: req)
                        if let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                            return (index, item.url, true)
                        }
                    } catch {
                        return (index, item.url, false)
                    }
                    return (index, item.url, false)
                }
            }

            var resolved = Set<Int>()
            var bestHit: (Int, URL)?

            for await (index, url, ok) in group {
                resolved.insert(index)
                if ok {
                    if bestHit == nil || index < bestHit!.0 {
                        bestHit = (index, url)
                    }
                }
                // Early exit as soon as every higher-priority candidate (0 ..< bestHit.index) has finished!
                if let hit = bestHit, (0..<hit.0).allSatisfy({ resolved.contains($0) }) {
                    group.cancelAll()
                    return hit.1
                }
            }
            return bestHit?.1
        }
    }

    private struct RawCatalogProduct: Sendable {
        let productID: String
        let postDate: Date?
        let pkgURL: URL
        let sizeBytes: Int64
        let distURL: URL?
        let sharedSupportID: String?
    }

    private func parseSUCatalogPlist(_ data: Data) throws -> [RawCatalogProduct] {
        guard let root = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let products = root["Products"] as? [String: [String: Any]] else {
            return []
        }

        var items: [RawCatalogProduct] = []
        for (productID, product) in products {
            guard let packages = product["Packages"] as? [[String: Any]] else { continue }
            guard let iaPkg = packages.first(where: {
                ($0["URL"] as? String)?.hasSuffix("InstallAssistant.pkg") == true
            }),
            let urlStr = iaPkg["URL"] as? String,
            let pkgURL = Self.sanitizeHTTPSURL(urlStr) else {
                continue
            }

            var sharedSupportID: String?
            if let emi = product["ExtendedMetaInfo"] as? [String: Any],
               let ids = emi["InstallAssistantPackageIdentifiers"] as? [String: String] {
                sharedSupportID = ids["SharedSupport"]
            }

            // Skip known pre-macOS 14 installers (Big Sur / Monterey / Ventura) BEFORE fetching `.dist`
            // Never skips unknown/future macOS identifiers!
            if let sid = sharedSupportID, Self.knownLegacyPre14Identifiers.contains(sid) {
                continue
            }

            let size = (iaPkg["Size"] as? NSNumber)?.int64Value ?? 0
            let postDate = product["PostDate"] as? Date

            var distURL: URL?
            if let dists = product["Distributions"] as? [String: String] {
                let candidate = dists["English"] ?? dists["en"] ?? dists.values.first
                if let candidate {
                    distURL = Self.sanitizeHTTPSURL(candidate)
                }
            }

            items.append(RawCatalogProduct(
                productID: productID,
                postDate: postDate,
                pkgURL: pkgURL,
                sizeBytes: size,
                distURL: distURL,
                sharedSupportID: sharedSupportID
            ))
        }
        return items
    }

    /// High-concurrency (up to 16) metadata resolution with persistent `productID` cache.
    private func resolveProductMetadata(_ rawProducts: [RawCatalogProduct]) async -> [MacOSRelease] {
        var releases: [MacOSRelease] = []
        var uncached: [RawCatalogProduct] = []

        for raw in rawProducts {
            if let cached = distCache[raw.productID] {
                let version = MacOSVersion(cached.version)
                if version.major >= Self.minimumMajorVersion {
                    let title = Self.normalizeTitle(cached.title, sharedSupportID: raw.sharedSupportID, major: version.major)
                    releases.append(MacOSRelease(
                        id: "\(version.raw)-\(cached.build)-\(raw.productID)",
                        title: title,
                        version: version,
                        build: cached.build,
                        sizeBytes: raw.sizeBytes,
                        postDate: raw.postDate,
                        productID: raw.productID,
                        pkgURL: raw.pkgURL,
                        source: .sucatalog,
                        supportsSoftwareUpdateFetch: false
                    ))
                }
            } else {
                uncached.append(raw)
            }
        }

        if uncached.isEmpty {
            return releases
        }

        let maxConcurrency = 16
        let fetched: [(String, DistCacheEntry, MacOSRelease?)] = await withTaskGroup(of: (String, DistCacheEntry, MacOSRelease?)?.self) { group in
            var iterator = uncached.makeIterator()
            var results: [(String, DistCacheEntry, MacOSRelease?)] = []

            func enqueueNext() {
                guard let raw = iterator.next() else { return }
                group.addTask { [session] in
                    guard let distURL = raw.distURL else { return nil }
                    do {
                        let (data, resp) = try await session.data(from: distURL)
                        if let http = resp as? HTTPURLResponse, http.statusCode != 200 { return nil }
                        guard let text = String(data: data, encoding: .utf8) else { return nil }
                        let parsed = Self.parseDistMetadata(text)
                        guard let versionStr = parsed.version, !versionStr.isEmpty else { return nil }
                        let build = parsed.build ?? "Unknown"
                        let entry = DistCacheEntry(title: parsed.title, version: versionStr, build: build)

                        let version = MacOSVersion(versionStr)
                        guard version.major >= Self.minimumMajorVersion else {
                            return (raw.productID, entry, nil)
                        }

                        let title = Self.normalizeTitle(
                            parsed.title,
                            sharedSupportID: raw.sharedSupportID,
                            major: version.major
                        )
                        let release = MacOSRelease(
                            id: "\(version.raw)-\(build)-\(raw.productID)",
                            title: title,
                            version: version,
                            build: build,
                            sizeBytes: raw.sizeBytes,
                            postDate: raw.postDate,
                            productID: raw.productID,
                            pkgURL: raw.pkgURL,
                            source: .sucatalog,
                            supportsSoftwareUpdateFetch: false
                        )
                        return (raw.productID, entry, release)
                    } catch {
                        return nil
                    }
                }
            }

            for _ in 0..<min(maxConcurrency, uncached.count) {
                enqueueNext()
            }

            for await item in group {
                if let item {
                    results.append(item)
                }
                enqueueNext()
            }
            return results
        }

        var cacheUpdated = false
        for (pid, entry, maybeRelease) in fetched {
            distCache[pid] = entry
            cacheUpdated = true
            if let rel = maybeRelease {
                releases.append(rel)
            }
        }
        if cacheUpdated {
            persistDistCache()
        }

        return releases
    }

    public static func parseDistMetadata(_ xml: String) -> (title: String?, version: String?, build: String?) {
        let title = firstRegexMatch(in: xml, pattern: #"<title>(.*?)</title>"#)
        let version = firstRegexMatch(in: xml, pattern: #"<key>VERSION</key>\s*<string>(.*?)</string>"#)
        let build = firstRegexMatch(in: xml, pattern: #"<key>BUILD</key>\s*<string>(.*?)</string>"#)
        return (title, version, build)
    }

    private static func normalizeTitle(_ title: String?, sharedSupportID: String?, major: Int) -> String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if let sid = sharedSupportID,
           let range = sid.range(of: "InstallAssistant.macOS") {
            let suffix = String(sid[range.upperBound...])
            if !suffix.isEmpty {
                return "macOS \(suffix)"
            }
        }
        return MacOSRelease.fallbackFamilyName(for: major)
    }

    private static func firstRegexMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let swiftRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[swiftRange]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Engine B: `softwareupdate --list-full-installers`

    private func fetchFromSoftwareUpdate() async -> (releases: [MacOSRelease], warning: String?) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/softwareupdate")
                process.arguments = ["--list-full-installers"]

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                do {
                    try process.run()
                    process.waitUntilExit()
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let output = String(data: outData, encoding: .utf8) ?? ""
                    let releases = Self.parseSoftwareUpdateOutput(output)
                    continuation.resume(returning: (releases, nil))
                } catch {
                    continuation.resume(returning: ([], "调用 softwareupdate 失败：\(error.localizedDescription)"))
                }
            }
        }
    }

    public static func parseSoftwareUpdateOutput(_ output: String) -> [MacOSRelease] {
        let pattern = #"\*\s*Title:\s*(.+?),\s*Version:\s*([0-9.]+),\s*Size:\s*([0-9]+)\s*KiB,\s*Build:\s*([A-Za-z0-9]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }

        var releases: [MacOSRelease] = []
        for line in output.components(separatedBy: .newlines) {
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let match = regex.firstMatch(in: line, options: [], range: range),
                  match.numberOfRanges >= 5,
                  let rTitle = Range(match.range(at: 1), in: line),
                  let rVer = Range(match.range(at: 2), in: line),
                  let rSize = Range(match.range(at: 3), in: line),
                  let rBuild = Range(match.range(at: 4), in: line) else {
                continue
            }

            let title = String(line[rTitle]).trimmingCharacters(in: .whitespacesAndNewlines)
            let version = MacOSVersion(String(line[rVer]))
            guard version.major >= minimumMajorVersion else { continue }
            let sizeKiB = Int64(line[rSize]) ?? 0
            let build = String(line[rBuild])

            releases.append(MacOSRelease(
                id: "su-\(version.raw)-\(build)",
                title: title,
                version: version,
                build: build,
                sizeBytes: sizeKiB * 1024,
                postDate: nil,
                productID: nil,
                pkgURL: nil,
                source: .softwareUpdate,
                supportsSoftwareUpdateFetch: true
            ))
        }
        return releases
    }

    // MARK: - Merge & Sort

    public static func mergeReleases(
        sucatalog: [MacOSRelease],
        softwareUpdate: [MacOSRelease]
    ) -> [MacOSRelease] {
        var map: [String: MacOSRelease] = [:]

        func key(for r: MacOSRelease) -> String {
            "\(r.version.raw)|\(r.build)"
        }

        for r in sucatalog {
            let k = key(for: r)
            if let existing = map[k] {
                if (r.postDate ?? .distantPast) > (existing.postDate ?? .distantPast) {
                    map[k] = r
                }
            } else {
                map[k] = r
            }
        }

        for su in softwareUpdate {
            let k = key(for: su)
            if let existing = map[k] {
                map[k] = MacOSRelease(
                    id: existing.id,
                    title: su.title.isEmpty ? existing.title : su.title,
                    version: existing.version,
                    build: existing.build,
                    sizeBytes: existing.sizeBytes > 0 ? existing.sizeBytes : su.sizeBytes,
                    postDate: existing.postDate,
                    productID: existing.productID,
                    pkgURL: existing.pkgURL,
                    source: .both,
                    supportsSoftwareUpdateFetch: true
                )
            } else {
                map[k] = su
            }
        }

        return map.values.sorted { lhs, rhs in
            if lhs.version != rhs.version { return lhs.version > rhs.version }
            if let ld = lhs.postDate, let rd = rhs.postDate, ld != rd { return ld > rd }
            return lhs.build > rhs.build
        }
    }
}
