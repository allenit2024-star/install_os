import SwiftUI

struct AboutView: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss

    var isEmbeddedPage: Bool = false

    private let websiteURL = URL(string: "https://allenit.top")!

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                // App Icon
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 84, height: 84)
                }

                VStack(spacing: 4) {
                    Text("ALlenit_macos安装器")
                        .font(.title2.bold())
                    Text("版本 1.0.0 · 原生 SwiftUI macOS 安装工具")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text("支持 macOS 14 Sonoma 至当前最新系统，并内置面向未来新版本（2027/2028+）的双引擎自动探测机制，支持官方直链下载、本机安装升级与可启动 U 盘制作。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)

                Divider()

                // Copyright & Website
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "c.circle")
                            .foregroundStyle(.secondary)
                        Text("版权所有：Allenit信息小站")
                            .font(.subheadline.weight(.medium))
                    }

                    HStack(spacing: 6) {
                        Image(systemName: "globe")
                            .foregroundStyle(Color.accentColor)
                        Text("官方网站：")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Link("https://allenit.top", destination: websiteURL)
                            .font(.subheadline.weight(.semibold))
                    }
                }

                // Payment status summary
                GroupBox {
                    HStack {
                        if let active = vm.paymentService.activeAccount {
                            Image(systemName: "checkmark.seal.fill")
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("已解锁（再次使用免费）")
                                    .font(.caption.bold())
                                    .foregroundStyle(.green)
                                Text("已记录支付宝账号：\(active.displayAccount)（累计使用 \(active.usageCount) 次）")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("切换账号") {
                                vm.paymentService.lockSessionForTestingOrSwitch()
                                if !isEmbeddedPage { dismiss() }
                                vm.showPaymentSheet = true
                            }
                            .controlSize(.small)
                        } else {
                            Image(systemName: "qrcode")
                                .foregroundStyle(Color(red: 0.09, green: 0.47, blue: 1.0))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("未解锁（点击下载系统时需支付宝支付 ¥5.00）")
                                    .font(.caption.bold())
                                Text("记录支付宝账号后，第二次及以后使用永久免费")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("去支付 / 验证") {
                                if !isEmbeddedPage { dismiss() }
                                vm.showPaymentSheet = true
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                    .padding(4)
                }

                HStack {
                    Link("访问 Allenit信息小站 (allenit.top)", destination: websiteURL)
                        .font(.caption)
                    Spacer()
                    if !isEmbeddedPage {
                        Button("关闭") {
                            dismiss()
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: isEmbeddedPage ? 520 : 430)
            .frame(maxWidth: .infinity)
        }
        .frame(width: isEmbeddedPage ? nil : 430)
    }
}
