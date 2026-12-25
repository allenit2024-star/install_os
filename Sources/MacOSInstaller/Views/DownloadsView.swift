import SwiftUI

struct DownloadsView: View {
    @EnvironmentObject var vm: AppViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("下载管理")
                        .font(.title2.bold())
                    Text("下载目录：\(vm.downloadDirectory.path)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("更改目录...") {
                    vm.chooseDownloadDirectory()
                }
                Button("打开下载目录") {
                    LocalInstallerService.revealInFinder(vm.downloadDirectory)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            if vm.downloadManager.downloads.isEmpty {
                ContentUnavailableView(
                    "暂无下载任务",
                    systemImage: "arrow.down.circle",
                    description: Text("请前往「系统目录」选择任意 macOS 14+ 或最新系统开始下载。")
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(vm.downloadManager.downloads) { item in
                            DownloadItemCard(item: item)
                        }
                    }
                    .padding(20)
                }
            }
        }
    }
}

private struct DownloadItemCard: View {
    @EnvironmentObject var vm: AppViewModel
    let item: ActiveDownload

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(item.release.familyDisplayName) \(item.release.version.raw) (\(item.release.build))")
                        .font(.headline)
                    Text(item.statusDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                statusBadge
            }

            if case .downloading = item.status {
                ProgressView(value: item.progress)
                    .progressViewStyle(.linear)

                HStack {
                    Text(item.formattedProgressBytes)
                    Spacer()
                    if !item.useSoftwareUpdate {
                        Text("速度：\(item.formattedSpeed)")
                        Text("·")
                        Text("预计剩余：\(item.formattedETA)")
                    } else {
                        Text(String(format: "%.1f%%", item.progress * 100))
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            } else if case .extractingPkg = item.status {
                ProgressView()
                    .progressViewStyle(.linear)
            }

            HStack(spacing: 10) {
                switch item.status {
                case .downloading:
                    Button("取消下载", role: .destructive) {
                        vm.downloadManager.cancelDownload(id: item.id)
                    }
                    .controlSize(.small)

                case .extractingPkg:
                    Text("正在解包安装到 /Applications...")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                case .completed(let outURL):
                    if item.downloadedPkgURL != nil && outURL.pathExtension == "pkg" {
                        Button {
                            vm.downloadManager.extractPkgToApplications(downloadID: item.id)
                        } label: {
                            Label("提取到 /Applications 生成安装器 .app", systemImage: "shippingbox.and.arrow.backward.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    } else {
                        Button {
                            vm.refreshLocalInstallers()
                            vm.selectedSection = .localInstallers
                        } label: {
                            Label("前往本地安装器（安装 / 制作 U 盘）", systemImage: "arrow.right.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    Button("在访达中显示") {
                        LocalInstallerService.revealInFinder(outURL)
                    }
                    .controlSize(.small)

                    Spacer()

                    Button("移除记录") {
                        vm.downloadManager.removeDownload(id: item.id)
                    }
                    .controlSize(.small)

                case .failed(let msg):
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Spacer()
                    Button("重试") {
                        vm.startDownload(release: item.release, preferSoftwareUpdate: item.useSoftwareUpdate)
                    }
                    .controlSize(.small)
                    Button("移除") {
                        vm.downloadManager.removeDownload(id: item.id)
                    }
                    .controlSize(.small)

                case .cancelled:
                    Spacer()
                    Button("重新下载") {
                        vm.startDownload(release: item.release, preferSoftwareUpdate: item.useSoftwareUpdate)
                    }
                    .controlSize(.small)
                    Button("移除") {
                        vm.downloadManager.removeDownload(id: item.id)
                    }
                    .controlSize(.small)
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

    @ViewBuilder
    private var statusBadge: some View {
        switch item.status {
        case .downloading:
            Text(String(format: "%.0f%%", item.progress * 100))
                .font(.caption.bold().monospacedDigit())
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.accentColor.opacity(0.15))
                .foregroundStyle(Color.accentColor)
                .clipShape(Capsule())
        case .extractingPkg:
            Text("解包中")
                .font(.caption.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.orange.opacity(0.15))
                .foregroundStyle(.orange)
                .clipShape(Capsule())
        case .completed:
            Text("已完成")
                .font(.caption.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.green.opacity(0.15))
                .foregroundStyle(.green)
                .clipShape(Capsule())
        case .failed:
            Text("失败")
                .font(.caption.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.red.opacity(0.15))
                .foregroundStyle(.red)
                .clipShape(Capsule())
        case .cancelled:
            Text("已取消")
                .font(.caption.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.secondary.opacity(0.15))
                .foregroundStyle(.secondary)
                .clipShape(Capsule())
        }
    }
}
