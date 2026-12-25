import AppKit
import Foundation

/// Scans `/Applications` and user download folders for existing `Install macOS *.app` bundles
/// and launches them for direct in-place upgrade or clean installation.
public enum LocalInstallerService {
    public static func scanInstallers(additionalDirectories: [URL] = []) -> [LocalInstaller] {
        var searchDirs: [URL] = [
            URL(fileURLWithPath: "/Applications", isDirectory: true)
        ]
        searchDirs.append(contentsOf: additionalDirectories)

        let fm = FileManager.default
        var results: [LocalInstaller] = []
        var seenPaths = Set<String>()

        for dir in searchDirs {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in items {
                let name = url.lastPathComponent
                guard name.hasSuffix(".app"),
                      name.localizedCaseInsensitiveContains("Install macOS"),
                      !seenPaths.contains(url.path) else {
                    continue
                }
                seenPaths.insert(url.path)

                let cimPath = url.appendingPathComponent("Contents/Resources/createinstallmedia")
                let hasCIM = fm.isExecutableFile(atPath: cimPath.path)

                let (version, build) = readVersionAndBuild(from: url)
                let size = approximateBundleSize(at: url)

                results.append(LocalInstaller(
                    id: url.path,
                    name: name.replacingOccurrences(of: ".app", with: ""),
                    appURL: url,
                    version: version,
                    build: build,
                    sizeBytes: size,
                    hasCreateInstallMedia: hasCIM
                ))
            }
        }

        return results.sorted { $0.name.localizedStandardCompare($1.name) == .orderedDescending }
    }

    private static func readVersionAndBuild(from appURL: URL) -> (version: String, build: String) {
        // 1. Check SharedSupport InstallInfo.plist or Info.plist
        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
        var version = "未知版本"
        var build = "—"

        if let data = try? Data(contentsOf: infoPlistURL),
           let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            if let shortVer = dict["CFBundleShortVersionString"] as? String {
                version = shortVer
            }
            if let dtBuild = dict["DTSDKBuild"] as? String {
                build = dtBuild
            }
        }

        // 2. Check Contents/SharedSupport/InstallInfo.plist if present (more accurate OS version)
        let installInfoURL = appURL.appendingPathComponent("Contents/SharedSupport/InstallInfo.plist")
        if let data = try? Data(contentsOf: installInfoURL),
           let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let sysImg = dict["System Image Info"] as? [String: Any] {
            if let v = sysImg["version"] as? String, !v.isEmpty { version = v }
            if let b = sysImg["build"] as? String, !b.isEmpty { build = b }
        }

        return (version, build)
    }

    private static func approximateBundleSize(at url: URL) -> Int64 {
        let fm = FileManager.default
        // Fast path: SharedSupport.dmg accounts for ~99% of installer size
        let sharedSupport = url.appendingPathComponent("Contents/SharedSupport/SharedSupport.dmg")
        if let attrs = try? fm.attributesOfItem(atPath: sharedSupport.path),
           let size = attrs[.size] as? Int64 {
            return size
        }
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? Int64 {
            return size
        }
        return 0
    }

    @MainActor
    public static func launchInstaller(_ installer: LocalInstaller) {
        NSWorkspace.shared.openApplication(
            at: installer.appURL,
            configuration: NSWorkspace.OpenConfiguration()
        )
    }

    @MainActor
    public static func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
