import Foundation
import Testing
@testable import MacOSInstaller

@Suite("CatalogDiscoveryTests")
struct CatalogDiscoveryTests {
    @Test("Version comparison across major transitions (14 -> 15 -> 26 -> 27 -> 28 -> 29)")
    func versionComparisonAcrossMajorTransitions() {
        let versions = [
            MacOSVersion("14.8.9"),
            MacOSVersion("14.8.10"),
            MacOSVersion("15.8.5"),
            MacOSVersion("26.7.5"),
            MacOSVersion("27.0"),
            MacOSVersion("27.3.1"),
            MacOSVersion("28.0"),
            MacOSVersion("29.1.2")
        ]
        for i in 0..<(versions.count - 1) {
            #expect(versions[i] < versions[i + 1])
        }
    }

    @Test("Future catalog URL probing automatically scales in 2027 and 2028+")
    func futureCatalogURLProbingFor2027And2028() {
        var comps2028 = DateComponents()
        comps2028.year = 2028
        comps2028.month = 10
        comps2028.day = 1
        let date2028 = Calendar.current.date(from: comps2028)!

        let (urls, maxMajor, warning) = CatalogDiscoveryService.candidateCatalogURLs(
            channel: .publicRelease,
            referenceDate: date2028
        )
        #expect(warning == nil)
        #expect(maxMajor >= 32)
        #expect(urls.contains(where: { $0.major == 28 && $0.url.absoluteString.contains("index-28-27-26-15-14-") }))
        #expect(urls.contains(where: { $0.major == 29 && $0.url.absoluteString.contains("index-29-28-27-26-15-14-") }))
        #expect(urls.contains(where: { $0.major == 14 }))
    }

    @Test("Security: URL sanitizer rejects file:// and non-Apple http://")
    func sanitizeHTTPSURLSecurity() {
        #expect(CatalogDiscoveryService.sanitizeHTTPSURL("file:///etc/passwd") == nil)
        #expect(CatalogDiscoveryService.sanitizeHTTPSURL("http://evil.example.com/InstallAssistant.pkg") == nil)
        #expect(CatalogDiscoveryService.sanitizeHTTPSURL("javascript:alert(1)") == nil)

        let upgraded = CatalogDiscoveryService.sanitizeHTTPSURL("http://swcdn.apple.com/content/InstallAssistant.pkg")
        #expect(upgraded?.scheme == "https")

        let valid = CatalogDiscoveryService.sanitizeHTTPSURL("https://swscan.apple.com/content/catalog.sucatalog")
        #expect(valid?.scheme == "https")

        // Insecure custom catalog URL falls back safely with warning
        let fallback = CatalogDiscoveryService.candidateCatalogURLs(
            channel: .publicRelease,
            customCatalogURL: "file:///tmp/evil.sucatalog"
        )
        #expect(fallback.customURLWarning != nil)
        #expect(fallback.urls.allSatisfy { $0.url.scheme == "https" })
    }

    @Test("Security: ShellHelper rejects control characters and escapes AppleScript quotes")
    func shellHelperSecurity() {
        #expect(ShellHelper.validateSafeFilePath("/Volumes/My USB"))
        #expect(!ShellHelper.validateSafeFilePath("/Volumes/Bad\nPath"))
        #expect(!ShellHelper.validateSafeFilePath("/Volumes/Bad\rPath"))
        #expect(!ShellHelper.validateSafeFilePath("relative/path"))
        #expect(!ShellHelper.validateSafeFilePath(""))

        let escaped = ShellHelper.appleScriptEscape("foo\"bar\\baz\nqux")
        #expect(escaped == "foo\\\"bar\\\\baz\\nqux")

        let quoted = ShellHelper.singleQuote("/Volumes/Allen's USB")
        #expect(quoted == "'/Volumes/Allen'\\''s USB'")
    }

    @Test("Safety: DiskService excludes virtual .dmg disk images and internal disks")
    func diskServiceExcludesVirtualImagesAndInternal() async {
        let volumes = await DiskService().listExternalVolumes()
        for vol in volumes {
            #expect(vol.isExternal)
            #expect(vol.mountPoint.path.hasPrefix("/Volumes/"))
            #expect(vol.mountPoint.path != "/")
        }
    }

    @Test("Dist metadata parsing handles future macOS 28 XML")
    func distMetadataParsingIncludingFutureMacOS28() {
        let futureDistXML = """
        <?xml version="1.0" encoding="utf-8"?>
        <installer-gui-script minSpecVersion="1">
            <title>macOS 28 Shasta</title>
            <auxinfo>
                <dict>
                    <key>BUILD</key>
                    <string>27A100</string>
                    <key>VERSION</key>
                    <string>28.0</string>
                </dict>
            </auxinfo>
        </installer-gui-script>
        """
        let parsed = CatalogDiscoveryService.parseDistMetadata(futureDistXML)
        #expect(parsed.title == "macOS 28 Shasta")
        #expect(parsed.version == "28.0")
        #expect(parsed.build == "27A100")
    }

    @Test("softwareupdate parser filters below macOS 14 and recognizes future macOS 29")
    func softwareUpdateParserFiltersBelow14AndRecognizesFutureVersions() {
        let sample = """
        Finding available software
        Software Update found the following full installers:
        * Title: macOS 29 Redwood, Version: 29.0.1, Size: 19000000KiB, Build: 28A200, Deferred: NO
        * Title: macOS 27 Golden Gate, Version: 27.3.1, Size: 17587505KiB, Build: 26C91, Deferred: NO
        * Title: macOS Ventura, Version: 13.7.2, Size: 12000000KiB, Build: 22H313, Deferred: NO
        """
        let releases = CatalogDiscoveryService.parseSoftwareUpdateOutput(sample)
        #expect(releases.count == 2)
        #expect(releases[0].title == "macOS 29 Redwood")
        #expect(releases[0].version.major == 29)
        #expect(releases[0].isFutureRecognizedVersion == true)
        #expect(releases[1].version.raw == "27.3.1")
    }

    @Test("Merge combines SUCatalog and softwareupdate without duplicates")
    func mergeCombinesSUCatalogAndSoftwareUpdate() {
        let su = MacOSRelease(
            id: "su-27.3.1-26C91",
            title: "macOS 27 Golden Gate",
            version: MacOSVersion("27.3.1"),
            build: "26C91",
            sizeBytes: 18_000_000_000,
            postDate: nil,
            productID: nil,
            pkgURL: nil,
            source: .softwareUpdate,
            supportsSoftwareUpdateFetch: true
        )
        let cat = MacOSRelease(
            id: "27.3.1-26C91-145-00001",
            title: "macOS 27 Golden Gate",
            version: MacOSVersion("27.3.1"),
            build: "26C91",
            sizeBytes: 18_100_000_000,
            postDate: Date(),
            productID: "145-00001",
            pkgURL: URL(string: "https://swcdn.apple.com/InstallAssistant.pkg"),
            source: .sucatalog,
            supportsSoftwareUpdateFetch: false
        )
        let sonoma = MacOSRelease(
            id: "14.8.9-23J631-140-88558",
            title: "macOS Sonoma",
            version: MacOSVersion("14.8.9"),
            build: "23J631",
            sizeBytes: 13_654_790_295,
            postDate: Date(),
            productID: "140-88558",
            pkgURL: URL(string: "https://swcdn.apple.com/Sonoma.pkg"),
            source: .sucatalog,
            supportsSoftwareUpdateFetch: false
        )

        let merged = CatalogDiscoveryService.mergeReleases(sucatalog: [cat, sonoma], softwareUpdate: [su])
        #expect(merged.count == 2)
        #expect(merged[0].version.raw == "27.3.1")
        #expect(merged[0].source == .both)
        #expect(merged[0].supportsSoftwareUpdateFetch == true)
        #expect(merged[0].pkgURL != nil)
        #expect(merged[1].version.raw == "14.8.9")
    }

    @Test("PaymentService: first use records ¥5 Alipay account, second use is free and persisted")
    @MainActor
    func paymentServiceRecordsAndUnlocksFreeReuse() {
        let suiteName = "test.payment.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let tmpJSON = FileManager.default.temporaryDirectory
            .appendingPathComponent("test_alipay_\(UUID().uuidString).json")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tmpJSON)
        }

        let service = PaymentService(defaults: defaults, storageURL: tmpJSON)
        #expect(!service.isUnlocked)

        // Invalid short account rejected
        if case .invalidAccount = service.submitAccount("ab") {
            // expected
        } else {
            Issue.record("Expected invalidAccount for short string")
        }

        // First payment records ¥5 and unlocks
        let first = service.submitAccount("Allen@Example.com")
        if case .newlyPaid(let rec) = first {
            #expect(rec.paidAmountRMB == 5.0)
            #expect(rec.usageCount == 1)
        } else {
            Issue.record("Expected newlyPaid")
        }
        #expect(service.isUnlocked)
        #expect(service.isAccountPaid("allen@example.com"))

        // Second submission of same Alipay account is free (no second ¥5 charge)
        service.lockSessionForTestingOrSwitch()
        #expect(!service.isUnlocked)
        let second = service.submitAccount("  allen@example.com ")
        if case .alreadyPaidFree(let rec) = second {
            #expect(rec.usageCount == 2)
        } else {
            Issue.record("Expected alreadyPaidFree on second use")
        }
        #expect(service.isUnlocked)

        // Reloading from disk preserves unlocked state
        let reloaded = PaymentService(defaults: defaults, storageURL: tmpJSON)
        #expect(reloaded.isUnlocked)
        #expect(reloaded.activeAccount?.displayAccount == "Allen@Example.com")
    }

    @Test("Alipay QR image resource loads at 300x300")
    @MainActor
    func alipayQRImageLoadsAt300x300() {
        let img = PaymentService.loadAlipayQRImage()
        #expect(img != nil)
        #expect(Int(img?.size.width ?? 0) == 300)
        #expect(Int(img?.size.height ?? 0) == 300)
    }

    @Test("PaymentService: whitelisted account stevenabc@163.com unlocks free immediately")
    @MainActor
    func whitelistedAccountUnlocksFree() {
        let suiteName = "test.whitelist.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let tmpJSON = FileManager.default.temporaryDirectory
            .appendingPathComponent("test_whitelist_\(UUID().uuidString).json")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tmpJSON)
        }

        let service = PaymentService(defaults: defaults, storageURL: tmpJSON)
        #expect(service.isAccountPaid("stevenabc@163.com"))
        #expect(service.isAccountPaid("StevenABC@163.com"))

        let res = service.submitAccount("StevenABC@163.com")
        if case .alreadyPaidFree(let rec) = res {
            #expect(rec.paidAmountRMB == 0.0)
        } else {
            Issue.record("Expected alreadyPaidFree for whitelisted account")
        }
        #expect(service.isUnlocked)
    }
}
