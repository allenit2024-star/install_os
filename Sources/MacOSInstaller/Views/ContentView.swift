import SwiftUI

struct ContentView: View {
    @EnvironmentObject var vm: AppViewModel

    private let websiteURL = URL(string: "https://allenit.top")!

    var body: some View {
        VStack(spacing: 0) {
            // Top AdSense Banner
            AdBannerView()
            Divider()

            NavigationSplitView {
                List(SidebarSection.allCases, selection: $vm.selectedSection) { section in
                    HStack(spacing: 10) {
                        Image(systemName: section.iconName)
                            .frame(width: 18)
                            .foregroundStyle(vm.selectedSection == section ? .white : .accentColor)
                        Text(section.rawValue)
                        Spacer()
                        if section == .downloads && vm.activeDownloadCount > 0 {
                            Text("\(vm.activeDownloadCount)")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.2))
                                .clipShape(Capsule())
                        } else if section == .localInstallers && !vm.localInstallers.isEmpty {
                            Text("\(vm.localInstallers.count)")
                                .font(.caption2.bold())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tag(section)
                }
                .listStyle(.sidebar)
                .navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 260)
                .safeAreaInset(edge: .bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Divider()
                        HStack(spacing: 6) {
                            Circle()
                                .fill(vm.releases.isEmpty ? Color.orange : Color.green)
                                .frame(width: 7, height: 7)
                            Text(vm.isLoadingCatalog ? "正在探测官方目录..." : "已识别 \(vm.releases.count) 个版本")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text(vm.currentHostOSDescription)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            } detail: {
                Group {
                    switch vm.selectedSection {
                    case .catalog:
                        CatalogView()
                    case .downloads:
                        DownloadsView()
                    case .usbCreator:
                        USBCreatorView()
                    case .localInstallers:
                        LocalInstallersView()
                    case .settings:
                        SettingsView()
                    case .about:
                        AboutView(isEmbeddedPage: true)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()

            // Persistent Bottom Footer Bar
            HStack(spacing: 12) {
                HStack(spacing: 5) {
                    Text("版权所有 Allenit信息小站")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Link("allenit.top", destination: websiteURL)
                        .font(.caption.weight(.medium))
                }

                Spacer()

                if let active = vm.paymentService.activeAccount {
                    Button {
                        vm.showAboutSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.seal.fill")
                                .foregroundStyle(.green)
                            Text("已解锁：\(active.displayAccount)（再次使用免费）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        vm.showPaymentSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "qrcode")
                                .foregroundStyle(Color(red: 0.09, green: 0.47, blue: 1.0))
                            Text("支付宝 ¥5 解锁下载（记录账号后免复付）")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color(red: 0.09, green: 0.47, blue: 1.0))
                        }
                    }
                    .buttonStyle(.plain)
                }

                Divider()
                    .frame(height: 12)

                Button("关于") {
                    vm.selectedSection = .about
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .navigationTitle("ALlenit_macos安装器")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    vm.showPaymentSheet = true
                } label: {
                    Label(
                        vm.paymentService.isUnlocked ? "已解锁" : "支付 ¥5 解锁",
                        systemImage: vm.paymentService.isUnlocked ? "checkmark.seal.fill" : "qrcode"
                    )
                }
                .help("首次下载需支付宝支付 ¥5，记录账号后再次使用免费")

                Button {
                    vm.selectedSection = .about
                } label: {
                    Label("关于", systemImage: "info.circle")
                }
                .help("关于 ALlenit_macos安装器")

                Button {
                    Task {
                        await vm.refreshCatalog()
                        vm.refreshLocalInstallers()
                        await vm.refreshExternalVolumes()
                    }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .disabled(vm.isLoadingCatalog)
                .help("重新从 Apple 官方目录与系统更新服务探测所有 macOS 版本")
            }
        }
        .sheet(isPresented: $vm.showPaymentSheet) {
            PaymentSheetView()
                .environmentObject(vm)
        }
        .sheet(isPresented: $vm.showAboutSheet) {
            AboutView()
                .environmentObject(vm)
        }
    }
}
