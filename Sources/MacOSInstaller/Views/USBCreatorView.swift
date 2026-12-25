import SwiftUI

struct USBCreatorView: View {
    @EnvironmentObject var vm: AppViewModel
    @State private var showEraseConfirm = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("制作可启动 macOS 安装 U 盘")
                        .font(.title2.bold())
                    Text("使用 Apple 官方 createinstallmedia 工具制作启动盘，兼容 Apple Silicon 与 Intel Mac。系统盘已自动隔离保护。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // Step 1: Select Local Installer
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("第 1 步：选择本地 macOS 安装器 (.app)", systemImage: "1.circle.fill")
                                .font(.headline)
                            Spacer()
                            Button("重新扫描") {
                                vm.refreshLocalInstallers()
                            }
                            .controlSize(.small)
                        }

                        let validInstallers = vm.localInstallers.filter(\.hasCreateInstallMedia)
                        if validInstallers.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "info.circle")
                                    .foregroundStyle(.secondary)
                                Text("未在 /Applications 或下载目录中发现可用的 Install macOS .app。请先前往「系统目录」下载并提取安装器。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 6)
                        } else {
                            Picker("安装器", selection: $vm.selectedInstallerForUSB) {
                                ForEach(validInstallers) { inst in
                                    Text("\(inst.name)  (\(inst.version) · \(inst.formattedSize))")
                                        .tag(Optional(inst))
                                }
                            }
                            .labelsHidden()
                        }
                    }
                    .padding(6)
                }

                // Step 2: Select External USB Drive
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("第 2 步：选择目标外部 U 盘（建议 ≥ 20 GB）", systemImage: "2.circle.fill")
                                .font(.headline)
                            Spacer()
                            Button("刷新磁盘") {
                                Task { await vm.refreshExternalVolumes() }
                            }
                            .controlSize(.small)
                        }

                        if vm.externalVolumes.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "externaldrive.badge.xmark")
                                    .foregroundStyle(.orange)
                                Text("未检测到已挂载的外部 U 盘或移动硬盘。请插入 U 盘（容量 ≥ 16 GB，推荐 32 GB），插入后会自动刷新。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 6)
                        } else {
                            ForEach(vm.externalVolumes) { vol in
                                HStack {
                                    Image(systemName: vm.selectedVolumeForUSB == vol ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(vm.selectedVolumeForUSB == vol ? Color.accentColor : .secondary)
                                    Image(systemName: "externaldrive.fill")
                                        .foregroundStyle(.blue)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(vol.volumeName)
                                            .font(.subheadline.weight(.medium))
                                        Text("\(vol.mountPoint.path) · \(vol.deviceNode) · \(vol.fileSystem) · 容量 \(vol.formattedCapacity)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if !vol.isLargeEnough {
                                        Text("容量不足 16 GB")
                                            .font(.caption2.bold())
                                            .foregroundStyle(.red)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.red.opacity(0.12))
                                            .clipShape(Capsule())
                                    }
                                }
                                .padding(8)
                                .background(vm.selectedVolumeForUSB == vol ? Color.accentColor.opacity(0.08) : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    vm.selectedVolumeForUSB = vol
                                }
                            }
                        }
                    }
                    .padding(6)
                }

                // Step 3: Action & Progress
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("第 3 步：开始写入启动盘", systemImage: "3.circle.fill")
                            .font(.headline)

                        HStack(spacing: 12) {
                            Button {
                                showEraseConfirm = true
                            } label: {
                                Label("抹掉 U 盘并制作启动盘", systemImage: "bolt.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .disabled(
                                vm.isCreatingUSB
                                || vm.selectedInstallerForUSB == nil
                                || vm.selectedVolumeForUSB == nil
                                || !(vm.selectedVolumeForUSB?.isLargeEnough ?? false)
                            )

                            if vm.isCreatingUSB {
                                ProgressView()
                                    .controlSize(.small)
                                Text(vm.usbStageText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if vm.isCreatingUSB || vm.usbProgress > 0 {
                            ProgressView(value: vm.usbProgress)
                                .progressViewStyle(.linear)
                        }

                        if let err = vm.usbErrorMessage {
                            HStack(spacing: 8) {
                                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                                Text(err).font(.caption).foregroundStyle(.red)
                            }
                        }

                        if let ok = vm.usbSuccessMessage {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                Text(ok).font(.caption).foregroundStyle(.green)
                            }
                        }

                        if !vm.usbLogText.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("实时输出日志")
                                    .font(.caption.bold())
                                    .foregroundStyle(.secondary)
                                ScrollView {
                                    Text(vm.usbLogText)
                                        .font(.system(size: 11, design: .monospaced))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .textSelection(.enabled)
                                }
                                .frame(height: 150)
                                .padding(8)
                                .background(Color.black.opacity(0.06))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                    .padding(6)
                }
            }
            .padding(20)
        }
        .alert("确认抹掉目标 U 盘？", isPresented: $showEraseConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认抹掉并开始制作", role: .destructive) {
                vm.startUSBCreation()
            }
        } message: {
            if let vol = vm.selectedVolumeForUSB, let inst = vm.selectedInstallerForUSB {
                Text("将完全抹掉外部磁盘「\(vol.volumeName)」（\(vol.mountPoint.path)，容量 \(vol.formattedCapacity)）上的所有数据，并写入「\(inst.name)」。该操作不可撤销。")
            }
        }
    }
}
