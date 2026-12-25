import SwiftUI

struct CatalogView: View {
    @EnvironmentObject var vm: AppViewModel

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if vm.isLoadingCatalog && vm.releases.isEmpty {
                VStack(spacing: 14) {
                    ProgressView()
                        .scaleEffect(1.1)
                    Text("正在从 Apple 官方目录与系统更新服务探测 macOS 14 至最新（及未来）版本...")
                        .font(.headline)
                    Text("自动探测范围：macOS 14 – macOS \(vm.probedMaxMajor)+")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if vm.filteredReleases.isEmpty {
                ContentUnavailableView(
                    "未找到匹配的 macOS 版本",
                    systemImage: "magnifyingglass",
                    description: Text("请尝试清空搜索关键词、切换大版本筛选，或点击右上角刷新按钮。")
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        if !vm.catalogWarnings.isEmpty {
                            ForEach(vm.catalogWarnings, id: \.self) { warn in
                                HStack(spacing: 8) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                    Text(warn)
                                        .font(.caption)
                                    Spacer()
                                }
                                .padding(10)
                                .background(Color.orange.opacity(0.1))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }

                        ForEach(vm.filteredReleases) { release in
                            ReleaseRowCard(release: release)
                        }
                    }
                    .padding(20)
                }
            }
        }
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("macOS 官方系统目录")
                        .font(.title2.bold())
                    Text("覆盖 macOS 14 Sonoma 至当前最新，并动态探测至 macOS \(vm.probedMaxMajor)+ 未来新版本")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()

                Toggle("仅看各大版本最新", isOn: $vm.onlyShowLatestPerMajor)
                    .toggleStyle(.switch)
                    .controlSize(.small)

                TextField("搜索版本 / Build...", text: $vm.searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
            }

            // Major version filter chips (dynamic — automatically adds macOS 28, 29, 30... when released!)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    FilterChip(
                        title: "全部 (\(vm.releases.count))",
                        isSelected: vm.selectedMajorFilter == nil
                    ) {
                        vm.selectedMajorFilter = nil
                    }

                    ForEach(vm.availableMajors, id: \.self) { major in
                        let sampleTitle = vm.releases.first(where: { $0.majorVersion == major })?.familyDisplayName
                            ?? MacOSRelease.fallbackFamilyName(for: major)
                        let count = vm.releases.filter { $0.majorVersion == major }.count
                        FilterChip(
                            title: "\(sampleTitle) (\(count))",
                            isSelected: vm.selectedMajorFilter == major
                        ) {
                            vm.selectedMajorFilter = (vm.selectedMajorFilter == major) ? nil : major
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct FilterChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .regular))
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.14))
                .foregroundStyle(isSelected ? .white : .primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct ReleaseRowCard: View {
    @EnvironmentObject var vm: AppViewModel
    let release: MacOSRelease

    var body: some View {
        HStack(spacing: 14) {
            // Dynamic version badge with deterministic gradient for any current or future major version
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Self.gradient(for: release.majorVersion))
                    .frame(width: 52, height: 52)
                VStack(spacing: 0) {
                    Text("\(release.majorVersion)")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("macOS")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(release.familyDisplayName)
                        .font(.headline)
                    Text(release.version.raw)
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.14))
                        .foregroundStyle(Color.accentColor)
                        .clipShape(RoundedRectangle(cornerRadius: 5))

                    if release.isFutureRecognizedVersion {
                        Text("自动识别新系统")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.purple.opacity(0.16))
                            .foregroundStyle(.purple)
                            .clipShape(Capsule())
                    }
                }

                HStack(spacing: 12) {
                    Label("Build \(release.build)", systemImage: "cpu")
                    Label(release.formattedSize, systemImage: "internaldrive")
                    if release.postDate != nil {
                        Label(release.formattedDate, systemImage: "calendar")
                    }
                    Label(release.source.rawValue, systemImage: "checkmark.seal")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 8) {
                if release.pkgURL != nil {
                    Button {
                        vm.startDownload(release: release, preferSoftwareUpdate: false)
                    } label: {
                        Label("官方直链下载", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .help("从 Apple CDN 直接下载 InstallAssistant.pkg，可提取到 /Applications 或制作 U 盘")
                }

                if release.supportsSoftwareUpdateFetch {
                    Button {
                        vm.startDownload(release: release, preferSoftwareUpdate: true)
                    } label: {
                        Label(release.pkgURL == nil ? "系统更新下载" : "直接获取 .app", systemImage: "apple.terminal")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .help("使用 macOS 原生 softwareupdate --fetch-full-installer 直接下载到 /Applications")
                }
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private static func gradient(for major: Int) -> LinearGradient {
        let colors: [Color]
        switch major {
        case 14: colors = [Color(red: 0.90, green: 0.45, blue: 0.25), Color(red: 0.72, green: 0.22, blue: 0.42)] // Sonoma sunset
        case 15: colors = [Color(red: 0.16, green: 0.56, blue: 0.44), Color(red: 0.08, green: 0.34, blue: 0.46)] // Sequoia forest
        case 26: colors = [Color(red: 0.14, green: 0.52, blue: 0.88), Color(red: 0.28, green: 0.32, blue: 0.82)] // Tahoe alpine lake
        case 27: colors = [Color(red: 0.86, green: 0.30, blue: 0.22), Color(red: 0.92, green: 0.58, blue: 0.18)] // Golden Gate
        default:
            // Deterministic modern palette for future macOS 28, 29, 30+
            let palettes: [[Color]] = [
                [.indigo, .purple],
                [.teal, .blue],
                [.pink, .orange],
                [.mint, .cyan]
            ]
            colors = palettes[abs(major) % palettes.count]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
