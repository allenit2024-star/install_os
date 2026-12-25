import SwiftUI

struct LocalInstallersView: View {
    @EnvironmentObject var vm: AppViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("本地 macOS 安装器")
                        .font(.title2.bold())
                    Text("自动扫描 /Applications 及下载目录中的 Install macOS *.app，可直接启动本机升级或安装到其它 APFS 卷宗")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    vm.refreshLocalInstallers()
                } label: {
                    Label("重新扫描", systemImage: "arrow.clockwise")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            if vm.localInstallers.isEmpty {
                ContentUnavailableView(
                    "本机尚未发现 macOS 安装器",
                    systemImage: "macwindow.on.rectangle",
                    description: Text("请先在「系统目录」下载所需版本的 macOS，并提取到 /Applications。")
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(vm.localInstallers) { inst in
                            HStack(spacing: 14) {
                                Image(systemName: "app.badge.checkmark.fill")
                                    .font(.system(size: 30))
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 46, height: 46)
                                    .background(Color.accentColor.opacity(0.12))
                                    .clipShape(RoundedRectangle(cornerRadius: 10))

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(inst.name)
                                        .font(.headline)
                                    HStack(spacing: 12) {
                                        Label("版本 \(inst.version)", systemImage: "tag")
                                        Label("Build \(inst.build)", systemImage: "cpu")
                                        Label(inst.formattedSize, systemImage: "internaldrive")
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    Text(inst.appURL.path)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }

                                Spacer()

                                HStack(spacing: 8) {
                                    Button {
                                        vm.launchLocalInstaller(inst)
                                    } label: {
                                        Label("启动本机安装", systemImage: "play.fill")
                                    }
                                    .buttonStyle(.borderedProminent)

                                    if inst.hasCreateInstallMedia {
                                        Button {
                                            vm.jumpToUSBCreator(with: inst)
                                        } label: {
                                            Label("制作 U 盘", systemImage: "externaldrive.badge.plus")
                                        }
                                        .buttonStyle(.bordered)
                                    }

                                    Button {
                                        LocalInstallerService.revealInFinder(inst.appURL)
                                    } label: {
                                        Image(systemName: "folder")
                                    }
                                    .help("在访达中显示")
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
                    }
                    .padding(20)
                }
            }
        }
    }
}
