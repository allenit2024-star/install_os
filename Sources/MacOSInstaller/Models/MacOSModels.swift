import Foundation

/// Semantic macOS version supporting numeric comparison across major transitions
/// (e.g. 14.8.9 < 15.8.5 < 26.7.5 < 27.3.1 < 28.0 < 29.1 ...).
public struct MacOSVersion: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let raw: String

    public init(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        self.raw = trimmed
        let parts = trimmed.split(separator: ".").map { Int($0) ?? 0 }
        self.major = parts.count > 0 ? parts[0] : 0
        self.minor = parts.count > 1 ? parts[1] : 0
        self.patch = parts.count > 2 ? parts[2] : 0
    }

    public var description: String { raw }

    public static func < (lhs: MacOSVersion, rhs: MacOSVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

public enum ReleaseSource: String, Codable, Sendable {
    case sucatalog = "Apple 官方目录"
    case softwareUpdate = "系统更新服务"
    case both = "官方目录 + 系统更新"
}

public enum CatalogChannel: String, CaseIterable, Identifiable, Codable, Sendable {
    case publicRelease = "正式版 (Public)"
    case publicBeta = "公测版 (Public Beta)"
    case developerSeed = "开发者版 (Developer Seed)"

    public var id: String { rawValue }

    /// Suffix used by Apple's merged SUCatalog URLs.
    public var catalogSuffix: String {
        switch self {
        case .publicRelease: return ".merged-1.sucatalog"
        case .publicBeta: return ".merged-1.sucatalog" // probed with beta path prefix
        case .developerSeed: return ".merged-1.sucatalog" // probed with seed path prefix
        }
    }

    public var urlToken: String? {
        switch self {
        case .publicRelease: return nil
        case .publicBeta: return "beta"
        case .developerSeed: return "seed"
        }
    }
}

/// Represents a downloadable macOS full installer release (macOS 14+).
public struct MacOSRelease: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let version: MacOSVersion
    public let build: String
    public let sizeBytes: Int64
    public let postDate: Date?
    public let productID: String?
    public let pkgURL: URL?
    public let source: ReleaseSource
    public let supportsSoftwareUpdateFetch: Bool

    public init(
        id: String,
        title: String,
        version: MacOSVersion,
        build: String,
        sizeBytes: Int64,
        postDate: Date?,
        productID: String?,
        pkgURL: URL?,
        source: ReleaseSource,
        supportsSoftwareUpdateFetch: Bool
    ) {
        self.id = id
        self.title = title
        self.version = version
        self.build = build
        self.sizeBytes = sizeBytes
        self.postDate = postDate
        self.productID = productID
        self.pkgURL = pkgURL
        self.source = source
        self.supportsSoftwareUpdateFetch = supportsSoftwareUpdateFetch
    }

    public var majorVersion: Int { version.major }

    /// Marketing family name derived dynamically from Apple's title, with fallback for known versions.
    public var familyDisplayName: String {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty {
            return cleaned
        }
        return Self.fallbackFamilyName(for: majorVersion)
    }

    public static func fallbackFamilyName(for major: Int) -> String {
        switch major {
        case 14: return "macOS Sonoma"
        case 15: return "macOS Sequoia"
        case 26: return "macOS Tahoe"
        case 27: return "macOS 27 Golden Gate"
        default: return "macOS \(major)"
        }
    }

    public var formattedSize: String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB, .useMB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: sizeBytes)
    }

    public var formattedDate: String {
        guard let postDate else { return "—" }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: postDate)
    }

    /// True if this major version is newer than the ones known at build time (e.g. macOS 28, 29, 30...).
    public var isFutureRecognizedVersion: Bool {
        majorVersion >= 28
    }
}

/// Represents a local `Install macOS *.app` already present on disk.
public struct LocalInstaller: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let appURL: URL
    public let version: String
    public let build: String
    public let sizeBytes: Int64
    public let hasCreateInstallMedia: Bool

    public var createInstallMediaURL: URL {
        appURL.appendingPathComponent("Contents/Resources/createinstallmedia")
    }

    public var formattedSize: String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: sizeBytes)
    }
}

/// Represents a safe external/removable volume eligible for creating a bootable USB installer.
public struct ExternalVolume: Identifiable, Hashable, Sendable {
    public let id: String          // device identifier e.g. disk4s2
    public let volumeName: String
    public let mountPoint: URL
    public let deviceNode: String  // /dev/disk4s2
    public let totalBytes: Int64
    public let freeBytes: Int64
    public let fileSystem: String
    public let isExternal: Bool

    public var isLargeEnough: Bool {
        // Apple recommends at least 16-20 GB for modern macOS installers
        totalBytes >= 16_000_000_000
    }

    public var formattedCapacity: String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: totalBytes)
    }
}
