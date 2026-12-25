import SwiftUI

struct PaymentSheetView: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var alipayAccount: String = ""
    @State private var feedbackMessage: String?
    @State private var isError: Bool = false

    var body: some View {
        VStack(spacing: 16) {
            // Header
            HStack(spacing: 10) {
                Image(systemName: "qrcode.viewfinder")
                    .font(.system(size: 26))
                    .foregroundStyle(Color(red: 0.09, green: 0.47, blue: 1.0))
                VStack(alignment: .leading, spacing: 2) {
                    Text("支付宝扫码支持 · 仅需 ¥5.00")
                        .font(.title3.bold())
                    Text("首次使用支付 ¥5 并记录您的支付宝账号，第二次及以后使用永久免费")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            // 300x300 Cropped Alipay QR Code
            VStack(spacing: 8) {
                if let qrImage = PaymentService.loadAlipayQRImage() {
                    Image(nsImage: qrImage)
                        .interpolation(.high)
                        .resizable()
                        .frame(width: 220, height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color(red: 0.09, green: 0.47, blue: 1.0).opacity(0.35), lineWidth: 1.5)
                        )
                        .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
                } else {
                    ContentUnavailableView("二维码加载失败", systemImage: "qrcode")
                        .frame(width: 220, height: 220)
                }

                Text("打开支付宝 [扫一扫] 支付 ¥5.00（收款人：**刚）")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color(red: 0.09, green: 0.47, blue: 1.0))
            }

            // Alipay Account Input
            VStack(alignment: .leading, spacing: 6) {
                Text("输入您的支付宝账号（用于记录已付费状态，下次免付）")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextField("例如：138****8888 或 example@alipay.com", text: $alipayAccount)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        handleConfirm()
                    }

                if vm.paymentService.isAccountPaid(alipayAccount) {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        Text("已识别到该支付宝账号的付费记录，本次使用无需再花钱！")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                    }
                }
            }

            if let msg = feedbackMessage {
                HStack(spacing: 6) {
                    Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(isError ? .red : .green)
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(isError ? .red : .green)
                    Spacer()
                }
            }

            if !vm.paymentService.records.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("本机已记录的支付宝账号（点击直接免付使用）：")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(vm.paymentService.records) { rec in
                                Button {
                                    alipayAccount = rec.displayAccount
                                } label: {
                                    Text("\(rec.displayAccount)（已用 \(rec.usageCount) 次）")
                                        .font(.caption2)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color.green.opacity(0.12))
                                        .foregroundStyle(.green)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            Divider()

            HStack {
                Button("稍后再说") {
                    vm.cancelPendingPaidAction()
                    dismiss()
                }
                Spacer()
                Button {
                    handleConfirm()
                } label: {
                    let alreadyPaid = vm.paymentService.isAccountPaid(alipayAccount)
                    Label(
                        alreadyPaid ? "验证账号并免费继续" : "已完成 ¥5 支付并记录账号",
                        systemImage: alreadyPaid ? "checkmark.seal.fill" : "checkmark.circle.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(vm.paymentService.isAccountPaid(alipayAccount) ? .green : Color(red: 0.09, green: 0.47, blue: 1.0))
                .disabled(alipayAccount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 440)
    }

    private func handleConfirm() {
        let result = vm.paymentService.submitAccount(alipayAccount)
        switch result {
        case .invalidAccount(let msg):
            isError = true
            feedbackMessage = msg
        case .alreadyPaidFree(let rec):
            isError = false
            feedbackMessage = "欢迎回来，\(rec.displayAccount)！已记录过付款，本次免费使用。"
            vm.completePendingPaidActionAfterUnlock()
            dismiss()
        case .newlyPaid(let rec):
            isError = false
            feedbackMessage = "感谢支持！已记录支付宝账号 \(rec.displayAccount)，今后再次使用无需再付费。"
            vm.completePendingPaidActionAfterUnlock()
            dismiss()
        }
    }
}
