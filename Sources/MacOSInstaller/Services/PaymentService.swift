import AppKit
import Foundation

public struct PaidAlipayRecord: Codable, Identifiable, Hashable, Sendable {
    public var id: String { normalizedAccount }
    public let normalizedAccount: String
    public let displayAccount: String
    public let paidAmountRMB: Double
    public let firstPaidAt: Date
    public var usageCount: Int

    public init(
        account: String,
        paidAmountRMB: Double = 5.0,
        firstPaidAt: Date = Date(),
        usageCount: Int = 1
    ) {
        let trimmed = account.trimmingCharacters(in: .whitespacesAndNewlines)
        self.normalizedAccount = trimmed.lowercased()
        self.displayAccount = trimmed
        self.paidAmountRMB = paidAmountRMB
        self.firstPaidAt = firstPaidAt
        self.usageCount = usageCount
    }
}

public enum PaymentSubmissionResult: Equatable, Sendable {
    case invalidAccount(String)
    case newlyPaid(PaidAlipayRecord)
    case alreadyPaidFree(PaidAlipayRecord)
}

/// Manages the ¥5 first-time Alipay payment gate and persists paid Alipay accounts locally.
/// Once an Alipay account is recorded as paid, subsequent uses are permanently free.
@MainActor
public final class PaymentService: ObservableObject {
    public static let priceRMB: Double = 5.0
    public static let whitelistedAccounts: Set<String> = [
        "stevenabc@163.com"
    ]

    @Published public private(set) var records: [PaidAlipayRecord] = []
    @Published public private(set) var activeAccount: PaidAlipayRecord?

    private let defaults: UserDefaults
    private let storageURL: URL
    private let defaultsKey = "com.allenit.macosinstaller.paidAlipayRecords.v1"
    private let activeKey = "com.allenit.macosinstaller.activeAlipayAccount.v1"

    public init(defaults: UserDefaults = .standard, storageURL: URL? = nil) {
        self.defaults = defaults
        if let storageURL {
            self.storageURL = storageURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.storageURL = appSupport
                .appendingPathComponent("ALlenit_macos安装器", isDirectory: true)
                .appendingPathComponent("alipay_records.json")
        }
        load()
    }

    public var isUnlocked: Bool {
        activeAccount != nil
    }

    public static func normalizeAccount(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func isWhitelisted(_ rawAccount: String) -> Bool {
        whitelistedAccounts.contains(normalizeAccount(rawAccount))
    }

    public func isAccountPaid(_ rawAccount: String) -> Bool {
        let norm = Self.normalizeAccount(rawAccount)
        guard !norm.isEmpty else { return false }
        if Self.whitelistedAccounts.contains(norm) { return true }
        return records.contains(where: { $0.normalizedAccount == norm })
    }

    /// Validates an Alipay account:
    /// - If whitelisted or previously paid, immediately unlocks for free without requiring another ¥5 payment.
    /// - Otherwise, records the ¥5 payment for this Alipay account and unlocks.
    @discardableResult
    public func submitAccount(_ rawAccount: String) -> PaymentSubmissionResult {
        let trimmed = rawAccount.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else {
            return .invalidAccount("请输入有效的支付宝账号（手机号、邮箱或支付宝账户名，至少 3 个字符）。")
        }
        let norm = trimmed.lowercased()

        if let idx = records.firstIndex(where: { $0.normalizedAccount == norm }) {
            records[idx].usageCount += 1
            let existing = records[idx]
            activeAccount = existing
            save()
            return .alreadyPaidFree(existing)
        } else if Self.whitelistedAccounts.contains(norm) {
            let vipRecord = PaidAlipayRecord(account: trimmed, paidAmountRMB: 0.0)
            records.insert(vipRecord, at: 0)
            activeAccount = vipRecord
            save()
            return .alreadyPaidFree(vipRecord)
        } else {
            let newRecord = PaidAlipayRecord(account: trimmed, paidAmountRMB: Self.priceRMB)
            records.insert(newRecord, at: 0)
            activeAccount = newRecord
            save()
            return .newlyPaid(newRecord)
        }
    }

    /// Called when an already-unlocked user starts another installation/download/USB task.
    public func recordFreeUsageIfUnlocked() {
        guard let current = activeAccount,
              let idx = records.firstIndex(where: { $0.normalizedAccount == current.normalizedAccount }) else {
            return
        }
        records[idx].usageCount += 1
        activeAccount = records[idx]
        save()
    }

    /// Switches out of the current session (keeps paid account history so re-entering it stays free).
    public func lockSessionForTestingOrSwitch() {
        activeAccount = nil
        defaults.removeObject(forKey: activeKey)
    }

    // MARK: - Persistence

    private func load() {
        // 1. Try Application Support JSON file first
        if let data = try? Data(contentsOf: storageURL),
           let decoded = try? JSONDecoder().decode([PaidAlipayRecord].self, from: data) {
            records = decoded
        } else if let data = defaults.data(forKey: defaultsKey),
                  let decoded = try? JSONDecoder().decode([PaidAlipayRecord].self, from: data) {
            records = decoded
        }

        if let savedActive = defaults.string(forKey: activeKey),
           let match = records.first(where: { $0.normalizedAccount == savedActive }) {
            activeAccount = match
        } else if let first = records.first {
            activeAccount = first
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(records) {
            defaults.set(data, forKey: defaultsKey)
            let dir = storageURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: storageURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageURL.path)
        }
        if let active = activeAccount {
            defaults.set(active.normalizedAccount, forKey: activeKey)
        }
    }

    /// Loads the cropped 300x300 Alipay QR image from `.app/Contents/Resources` or SwiftPM `Bundle.module`.
    public static func loadAlipayQRImage() -> NSImage? {
        if let url = Bundle.main.url(forResource: "alipay_qr", withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        if let url = Bundle.module.url(forResource: "alipay_qr", withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        return nil
    }
}
