import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var vm: AppViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("目录与未来版本识别设置")
                    .font(.title2.bold())

                // Future-proofing status card
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("未来新系统自动识别机制（2027 / 2028+）", systemImage: "sparkles")
                            .font(.headline)
                            .foregroundStyle(.purple)

                        Text("本应用不写死最高系统版本号，通过双重动态引擎自动识别明年、后年及未来发布的 macOS 新系统：")
                            .font(.subheadline)

                        VStack(alignment: .leading, spacing: 6) {
                            Label("引擎 1（动态前向探测）：根据当前年份自动向上探测 Apple 官方目录（当前已探测至 macOS \(vm.probedMaxMajor)），新系统发布当日即可解析其官方名称、版本号与直链。", systemImage: "network")
                            Label("引擎 2（系统更新服务兜底）：同步调用 macOS 原生 softwareupdate --list-full-installers，即使未来 Apple 更改目录网址格式，也能无缝发现新系统。", systemImage: "arrow.triangle.2.circlepath")
                            Label("兜底自定义目录：支持在下方手动填写任意新目录 URL（如未来新测试版或企业内部镜像目录）。", systemImage: "link")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        Divider()

                        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                            GridRow {
                                Text("当前探测到的最新目录：").foregroundStyle(.secondary)
                                Text(vm.activeCatalogURL?.lastPathComponent ?? "未连接")
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                            }
                            GridRow {
                                Text("双引擎识别统计：").foregroundStyle(.secondary)
                                Text("官方目录 \(vm.sucatalogCount) 个 · softwareupdate \(vm.softwareUpdateCount) 个 · 合并后 \(vm.releases.count) 个（macOS 14+）")
                            }
                            GridRow {
                                Text("最近刷新时间：").foregroundStyle(.secondary)
                                Text(vm.lastRefreshDate?.formatted(date: .abbreviated, time: .standard) ?? "—")
                            }
                        }
                        .font(.caption)
                    }
                    .padding(6)
                }

                // Channel & custom catalog
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Apple 软件更新频道", systemImage: "antenna.radiowaves.left.and.right")
                            .font(.headline)

                        Picker("目录频道", selection: $vm.channel) {
                            ForEach(CatalogChannel.allCases) { ch in
                                Text(ch.rawValue).tag(ch)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: vm.channel) { _, _ in
                            Task { await vm.refreshCatalog() }
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("自定义 SUCatalog URL（可选，留空则自动探测）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack {
                                TextField("https://swscan.apple.com/content/catalogs/others/index-...", text: $vm.customCatalogURL)
                                    .textFieldStyle(.roundedBorder)
                                Button("应用并刷新") {
                                    Task { await vm.refreshCatalog() }
                                }
                                .buttonStyle(.borderedProminent)
                                if !vm.customCatalogURL.isEmpty {
                                    Button("恢复自动") {
                                        vm.customCatalogURL = ""
                                        Task { await vm.refreshCatalog() }
                                    }
                                }
                            }
                        }
                    }
                    .padding(6)
                }

                // Download directory
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("默认下载保存路径", systemImage: "folder")
                            .font(.headline)
                        HStack {
                            Text(vm.downloadDirectory.path)
                                .font(.callout.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button("选择文件夹...") {
                                vm.chooseDownloadDirectory()
                            }
                        }
                    }
                    .padding(6)
                }
            }
            .padding(20)
        }
    }
}
