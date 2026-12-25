import AppKit
import Combine
import Foundation
import SwiftUI

public enum SidebarSection: String, CaseIterable, Identifiable {
    case catalog = "系统目录"
    case downloads = "下载管理"
    case usbCreator = "制作启动盘"
    case localInstallers = "本地安装器"
    case settings = "目录与设置"
    case about = "关于"

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .catalog: return "square.stack.3d.up"
        case .downloads: return "arrow.down.circle"
        case .usbCreator: return "externaldrive.badge.plus"
        case .localInstallers: return "macwindow.on.rectangle"
        case .settings: return "gearshape"
        case .about: return "info.circle"
        }
    }
}

@MainActor
public final class AppViewModel: ObservableObject {
    // Navigation
    @Published public var selectedSection: SidebarSection = .catalog

    // Catalog state
    @Published public var releases: [MacOSRelease] = []
    @Published public var isLoadingCatalog = false
    @Published public var activeCatalogURL: URL?
    @Published public var probedMaxMajor: Int = 30
    @Published public var softwareUpdateCount: Int = 0
    @Published public var sucatalogCount: Int = 0
    @Published public var catalogWarnings: [String] = []
    @Published public var lastRefreshDate: Date?

    // Filters & Settings
    @Published public var searchText: String = ""
    @Published public var selectedMajorFilter: Int? = nil // nil = 全部
    @Published public var onlyShowLatestPerMajor: Bool = false
    @Published public var channel: CatalogChannel = .publicRelease
    @Published public var customCatalogURL: String = ""
    @Published public var downloadDirectory: URL = {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
    }()

    // Downloads & Payment
    @Published public var downloadManager = DownloadManager()
    @Published public var paymentService = PaymentService()
    @Published public var showPaymentSheet = false
    @Published public var showAboutSheet = false
    private var pendingPaidAction: (() -> Void)?
    private var cancellables = Set<AnyCancellable>()

    // Local installers
    @Published public var localInstallers: [LocalInstaller] = []

    // External volumes & USB creator
    @Published public var externalVolumes: [ExternalVolume] = []
    @Published public var selectedInstallerForUSB: LocalInstaller?
    @Published public var selectedVolumeForUSB: ExternalVolume?
    @Published public var isCreatingUSB = false
    @Published public var usbProgress: Double = 0
    @Published public var usbStageText: String = ""
    @Published public var usbLogText: String = ""
    @Published public var usbErrorMessage: String?
    @Published public var usbSuccessMessage: String?

    private let catalogService = CatalogDiscoveryService()
    private let diskService = DiskService()
    private var workspaceObservers: [NSObjectProtocol] = []

    public init() {
        // Forward DownloadManager and PaymentService objectWillChange so views react smoothly
        downloadManager.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        paymentService.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        downloadManager.onInstallerExtracted = { [weak self] in
            Task { @MainActor in
                self?.refreshLocalInstallers()
            }
        }

        // Watch USB mount/unmount notifications
        let nc = NSWorkspace.shared.notificationCenter
        let mountObs = nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refreshExternalVolumes() }
        }
        let unmountObs = nc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refreshExternalVolumes() }
        }
        workspaceObservers = [mountObs, unmountObs]
    }

    deinit {
        let nc = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            nc.removeObserver(obs)
        }
    }

    public func bootstrap() async {
        refreshLocalInstallers()
        async let vols: Void = refreshExternalVolumes()
        async let cat: Void = refreshCatalog()
        _ = await (vols, cat)
    }

    public func refreshCatalog() async {
        isLoadingCatalog = true

        // Phase 1 (Fast, ~1-4s): Immediately fetch Apple SUCatalog and display results right away!
        let fastResult = await catalogService.discoverSUCatalogFast(
            channel: channel,
            customCatalogURL: customCatalogURL.isEmpty ? nil : customCatalogURL
        )
        self.releases = fastResult.releases
        self.activeCatalogURL = fastResult.activeCatalogURL
        self.probedMaxMajor = fastResult.probedMaxMajor
        self.sucatalogCount = fastResult.sucatalogCount
        self.catalogWarnings = fastResult.warnings
        self.lastRefreshDate = Date()
        self.isLoadingCatalog = false

        // Phase 2 (Background, non-blocking): Run slower `softwareupdate --list-full-installers`
        // and merge its results seamlessly without blocking the UI.
        let suResult = await catalogService.discoverSoftwareUpdateOnly()
        self.softwareUpdateCount = suResult.releases.count
        if let w = suResult.warning {
            if !self.catalogWarnings.contains(w) {
                self.catalogWarnings.append(w)
            }
        }
        if !suResult.releases.isEmpty {
            self.releases = CatalogDiscoveryService.mergeReleases(
                sucatalog: fastResult.releases,
                softwareUpdate: suResult.releases
            )
            self.lastRefreshDate = Date()
        }
    }

    public func refreshLocalInstallers() {
        localInstallers = LocalInstallerService.scanInstallers(additionalDirectories: [downloadDirectory])
        if selectedInstallerForUSB == nil || !localInstallers.contains(where: { $0.id == selectedInstallerForUSB?.id }) {
            selectedInstallerForUSB = localInstallers.first(where: { $0.hasCreateInstallMedia })
        }
    }

    public func refreshExternalVolumes() async {
        let vols = await diskService.listExternalVolumes()
        externalVolumes = vols
        if selectedVolumeForUSB == nil || !vols.contains(where: { $0.id == selectedVolumeForUSB?.id }) {
            selectedVolumeForUSB = vols.first
        }
    }

    // MARK: - Computed Filters

    public var availableMajors: [Int] {
        Array(Set(releases.map(\.majorVersion))).sorted(by: >)
    }

    public var filteredReleases: [MacOSRelease] {
        var list = releases

        if let major = selectedMajorFilter {
            list = list.filter { $0.majorVersion == major }
        }

        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let q = searchText.lowercased()
            list = list.filter {
                $0.title.lowercased().contains(q)
                || $0.version.raw.lowercased().contains(q)
                || $0.build.lowercased().contains(q)
            }
        }

        if onlyShowLatestPerMajor {
            var seen = Set<Int>()
            list = list.filter { r in
                if seen.contains(r.majorVersion) { return false }
                seen.insert(r.majorVersion)
                return true
            }
        }

        return list
    }

    public var activeDownloadCount: Int {
        downloadManager.downloads.filter {
            switch $0.status {
            case .downloading, .extractingPkg: return true
            default: return false
            }
        }.count
    }

    public var currentHostOSDescription: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let arch = "Apple Silicon (arm64)"
        #else
        let arch = "Intel (x86_64)"
        #endif
        return "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion) · \(arch)"
    }

    // MARK: - Payment Gate & Actions

    public func requirePaymentOrRun(_ action: @escaping () -> Void) {
        if paymentService.isUnlocked {
            paymentService.recordFreeUsageIfUnlocked()
            action()
        } else {
            pendingPaidAction = action
            showPaymentSheet = true
        }
    }

    public func completePendingPaidActionAfterUnlock() {
        let action = pendingPaidAction
        pendingPaidAction = nil
        action?()
    }

    public func cancelPendingPaidAction() {
        pendingPaidAction = nil
    }

    public func startDownload(release: MacOSRelease, preferSoftwareUpdate: Bool = false) {
        requirePaymentOrRun { [weak self] in
            guard let self else { return }
            self.downloadManager.startDownload(
                release: release,
                destinationDirectory: self.downloadDirectory,
                preferSoftwareUpdate: preferSoftwareUpdate
            )
            self.selectedSection = .downloads
        }
    }

    public func launchLocalInstaller(_ installer: LocalInstaller) {
        requirePaymentOrRun {
            LocalInstallerService.launchInstaller(installer)
        }
    }

    public func jumpToUSBCreator(with installer: LocalInstaller) {
        selectedInstallerForUSB = installer
        selectedSection = .usbCreator
        Task { await refreshExternalVolumes() }
    }

    public func startUSBCreation() {
        requirePaymentOrRun { [weak self] in
            self?.performUSBCreation()
        }
    }

    private func performUSBCreation() {
        guard let installer = selectedInstallerForUSB,
              let volume = selectedVolumeForUSB else { return }

        isCreatingUSB = true
        usbProgress = 0.02
        usbStageText = "正在初始化..."
        usbLogText = ""
        usbErrorMessage = nil
        usbSuccessMessage = nil

        Task {
            do {
                try await diskService.createBootableUSB(
                    installer: installer,
                    volume: volume,
                    onLog: { [weak self] chunk in
                        Task { @MainActor in
                            self?.usbLogText.append(chunk)
                        }
                    },
                    onProgress: { [weak self] prog, stage in
                        Task { @MainActor in
                            self?.usbProgress = prog
                            self?.usbStageText = stage
                        }
                    }
                )
                self.usbSuccessMessage = "启动盘制作完成！您可以重启 Mac（Apple Silicon 长按电源键，Intel 按住 Option 键）从该 U 盘启动安装 \(installer.name)。"
                await self.refreshExternalVolumes()
            } catch {
                self.usbErrorMessage = error.localizedDescription
            }
            self.isCreatingUSB = false
        }
    }

    public func chooseDownloadDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择保存目录"
        panel.directoryURL = downloadDirectory
        if panel.runModal() == .OK, let url = panel.url {
            downloadDirectory = url
            refreshLocalInstallers()
        }
    }
}
