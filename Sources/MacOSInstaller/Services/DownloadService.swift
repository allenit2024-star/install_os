import Foundation

public enum DownloadTaskStatus: Equatable, Sendable {
    case downloading
    case extractingPkg
    case completed(outputURL: URL)
    case failed(message: String)
    case cancelled
}

public struct ActiveDownload: Identifiable, Sendable {
    public let id: String
    public let release: MacOSRelease
    public var status: DownloadTaskStatus
    public var progress: Double // 0.0 ... 1.0
    public var bytesWritten: Int64
    public var totalBytes: Int64
    public var speedBytesPerSec: Double
    public var statusDetail: String
    public var useSoftwareUpdate: Bool
    public var downloadedPkgURL: URL?

    public var formattedSpeed: String {
        guard speedBytesPerSec > 0 else { return "计算中..." }
        let f = ByteCountFormatter()
        f.allowedUnits = [.useMB, .useKB]
        f.countStyle = .file
        return "\(f.string(fromByteCount: Int64(speedBytesPerSec)))/s"
    }

    public var formattedETA: String {
        guard speedBytesPerSec > 10_000, totalBytes > bytesWritten else { return "—" }
        let remaining = Double(totalBytes - bytesWritten) / speedBytesPerSec
        let mins = Int(remaining) / 60
        let secs = Int(remaining) % 60
        if mins >= 60 {
            return String(format: "%d小时%d分", mins / 60, mins % 60)
        } else if mins > 0 {
            return String(format: "%d分%02d秒", mins, secs)
        } else {
            return "\(secs)秒"
        }
    }

    public var formattedProgressBytes: String {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useGB, .useMB]
        f.countStyle = .file
        let writtenStr = f.string(fromByteCount: bytesWritten)
        let totalStr = totalBytes > 0 ? f.string(fromByteCount: totalBytes) : release.formattedSize
        return "\(writtenStr) / \(totalStr)"
    }
}

/// Handles downloading macOS full installers via:
/// 1. Direct Apple CDN `InstallAssistant.pkg` download (`URLSessionDownloadTask`) + optional extraction to `/Applications`
/// 2. `softwareupdate --fetch-full-installer --full-installer-version X.Y.Z` fallback
@MainActor
public final class DownloadManager: NSObject, ObservableObject {
    @Published public var downloads: [ActiveDownload] = []

    private var urlSession: URLSession!
    private var activeURLTasks: [String: URLSessionDownloadTask] = [:]
    private var activeSUProcesses: [String: Process] = [:]
    private var taskIDToDownloadID: [Int: String] = [:]
    private var lastSampleTime: [String: (Date, Int64)] = [:]
    private var destinationDirectories: [String: URL] = [:]

    public var onInstallerExtracted: (() -> Void)?

    public override init() {
        super.init()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 60 * 60 * 6 // up to 6 hours for slow networks
        self.urlSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    public func startDownload(
        release: MacOSRelease,
        destinationDirectory: URL,
        preferSoftwareUpdate: Bool = false
    ) {
        // Avoid duplicate active download for the same release
        if let idx = downloads.firstIndex(where: { $0.id == release.id }) {
            switch downloads[idx].status {
            case .downloading, .extractingPkg:
                return
            default:
                downloads.remove(at: idx)
            }
        }

        let useSU = (preferSoftwareUpdate && release.supportsSoftwareUpdateFetch) || release.pkgURL == nil

        let entry = ActiveDownload(
            id: release.id,
            release: release,
            status: .downloading,
            progress: 0,
            bytesWritten: 0,
            totalBytes: release.sizeBytes,
            speedBytesPerSec: 0,
            statusDetail: useSU ? "正在通过 softwareupdate 下载安装器..." : "正在连接 Apple CDN 服务器...",
            useSoftwareUpdate: useSU,
            downloadedPkgURL: nil
        )
        downloads.insert(entry, at: 0)
        destinationDirectories[release.id] = destinationDirectory

        if useSU {
            runSoftwareUpdateFetch(release: release)
        } else if let pkgURL = release.pkgURL {
            let task = urlSession.downloadTask(with: pkgURL)
            activeURLTasks[release.id] = task
            taskIDToDownloadID[task.taskIdentifier] = release.id
            lastSampleTime[release.id] = (Date(), 0)
            task.resume()
        }
    }

    public func cancelDownload(id: String) {
        if let task = activeURLTasks.removeValue(forKey: id) {
            taskIDToDownloadID.removeValue(forKey: task.taskIdentifier)
            task.cancel()
        }
        if let proc = activeSUProcesses.removeValue(forKey: id) {
            proc.terminate()
        }
        lastSampleTime.removeValue(forKey: id)
        destinationDirectories.removeValue(forKey: id)
        if let idx = downloads.firstIndex(where: { $0.id == id }) {
            downloads[idx].status = .cancelled
            downloads[idx].statusDetail = "已取消下载"
        }
    }

    public func removeDownload(id: String) {
        cancelDownload(id: id)
        downloads.removeAll { $0.id == id }
    }

    /// Installs a downloaded `InstallAssistant.pkg` into `/Applications/Install macOS <Name>.app`.
    public func extractPkgToApplications(downloadID: String) {
        guard let idx = downloads.firstIndex(where: { $0.id == downloadID }),
              let pkgURL = downloads[idx].downloadedPkgURL else {
            return
        }
        let pkgPath = pkgURL.standardizedFileURL.path
        guard pkgPath.hasSuffix(".pkg"),
              ShellHelper.validateSafeFilePath(pkgPath),
              FileManager.default.fileExists(atPath: pkgPath) else {
            downloads[idx].status = .failed(message: "安装包路径无效或文件已移动。")
            return
        }

        downloads[idx].status = .extractingPkg
        downloads[idx].statusDetail = "等待管理员授权，正在解包生成 /Applications 安装器..."

        Task {
            do {
                let cmd = "/usr/sbin/installer -pkg \(ShellHelper.singleQuote(pkgPath)) -target /"
                let code = try await ShellHelper.runPrivilegedCommand(shellCommand: cmd) { [weak self] chunk in
                    Task { @MainActor in
                        guard let self, let i = self.downloads.firstIndex(where: { $0.id == downloadID }) else { return }
                        let line = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !line.isEmpty {
                            self.downloads[i].statusDetail = line
                        }
                    }
                }
                if code == 0 {
                    if let i = downloads.firstIndex(where: { $0.id == downloadID }) {
                        downloads[i].status = .completed(outputURL: URL(fileURLWithPath: "/Applications"))
                        downloads[i].statusDetail = "已成功安装到 /Applications 应用程序目录！"
                    }
                    onInstallerExtracted?()
                } else {
                    if let i = downloads.firstIndex(where: { $0.id == downloadID }) {
                        downloads[i].status = .failed(message: "解包安装失败（退出码 \(code)），可双击 .pkg 手动安装。")
                    }
                }
            } catch {
                if let i = downloads.firstIndex(where: { $0.id == downloadID }) {
                    downloads[i].status = .failed(message: "解包失败：\(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - softwareupdate --fetch-full-installer

    private func runSoftwareUpdateFetch(release: MacOSRelease) {
        let id = release.id
        let version = release.version.raw

        guard version.range(of: #"^[0-9]+(\.[0-9]+){1,2}$"#, options: .regularExpression) != nil else {
            if let idx = downloads.firstIndex(where: { $0.id == id }) {
                downloads[idx].status = .failed(message: "版本号格式异常：\(version)")
            }
            return
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/softwareupdate")
        process.arguments = ["--fetch-full-installer", "--full-installer-version", version]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        activeSUProcesses[id] = process

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            let pct = Self.parseSoftwareUpdatePercent(text)
            let lastLine = text
                .components(separatedBy: CharacterSet.newlines.union(CharacterSet(charactersIn: "\r")))
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .last(where: { !$0.isEmpty }) ?? ""
            Task { @MainActor in
                guard let self, let idx = self.downloads.firstIndex(where: { $0.id == id }) else { return }
                if !lastLine.isEmpty {
                    self.downloads[idx].statusDetail = lastLine
                }
                if let pct {
                    self.downloads[idx].progress = pct / 100.0
                    self.downloads[idx].bytesWritten = Int64(Double(self.downloads[idx].totalBytes) * (pct / 100.0))
                }
            }
        }

        process.terminationHandler = { [weak self] proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor in
                guard let self else { return }
                self.activeSUProcesses.removeValue(forKey: id)
                guard let idx = self.downloads.firstIndex(where: { $0.id == id }) else { return }
                if self.downloads[idx].status == .cancelled { return }

                if proc.terminationStatus == 0 {
                    self.downloads[idx].progress = 1.0
                    self.downloads[idx].status = .completed(outputURL: URL(fileURLWithPath: "/Applications"))
                    self.downloads[idx].statusDetail = "已通过系统更新下载到 /Applications！"
                    self.onInstallerExtracted?()
                } else {
                    self.downloads[idx].status = .failed(message: "softwareupdate 下载失败（退出码 \(proc.terminationStatus)）")
                }
            }
        }

        do {
            try process.run()
        } catch {
            if let idx = downloads.firstIndex(where: { $0.id == id }) {
                downloads[idx].status = .failed(message: "无法启动 softwareupdate：\(error.localizedDescription)")
            }
        }
    }

    private nonisolated static func parseSoftwareUpdatePercent(_ text: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)%"#) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, range: range)
        guard let last = matches.last,
              let r = Range(last.range(at: 1), in: text) else { return nil }
        return Double(text[r])
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    public nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let taskID = downloadTask.taskIdentifier
        Task { @MainActor in
            guard let id = self.taskIDToDownloadID[taskID],
                  let idx = self.downloads.firstIndex(where: { $0.id == id }) else { return }

            let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : self.downloads[idx].totalBytes
            self.downloads[idx].bytesWritten = totalBytesWritten
            self.downloads[idx].totalBytes = total
            if total > 0 {
                self.downloads[idx].progress = min(Double(totalBytesWritten) / Double(total), 1.0)
            }

            let now = Date()
            if let (prevDate, prevBytes) = self.lastSampleTime[id] {
                let dt = now.timeIntervalSince(prevDate)
                if dt >= 0.5 {
                    let speed = Double(totalBytesWritten - prevBytes) / dt
                    self.downloads[idx].speedBytesPerSec = max(speed, 0)
                    self.lastSampleTime[id] = (now, totalBytesWritten)
                }
            }
            self.downloads[idx].statusDetail = "正在从 Apple CDN 下载 InstallAssistant.pkg..."
        }
    }

    public nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let taskID = downloadTask.taskIdentifier
        let statusCode = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        let downloadedSize = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? Int64) ?? 0

        // Reject HTTP error responses (e.g. 403/404/503) or obviously truncated error pages (< 1 MB)
        if statusCode != 200 || downloadedSize < 1_000_000 {
            try? FileManager.default.removeItem(at: location)
            Task { @MainActor in
                guard let id = self.taskIDToDownloadID.removeValue(forKey: taskID) else { return }
                self.activeURLTasks.removeValue(forKey: id)
                self.lastSampleTime.removeValue(forKey: id)
                self.destinationDirectories.removeValue(forKey: id)
                guard let idx = self.downloads.firstIndex(where: { $0.id == id }) else { return }
                if statusCode != 200 {
                    self.downloads[idx].status = .failed(message: "Apple 服务器返回 HTTP \(statusCode)，下载失败。")
                } else {
                    self.downloads[idx].status = .failed(message: "下载的文件体积异常（\(downloadedSize) 字节），已拒绝保存。")
                }
            }
            return
        }

        // Move synchronously before URLSession deletes `location`!
        let tempCopy = FileManager.default.temporaryDirectory
            .appendingPathComponent("InstallAssistant_\(UUID().uuidString).pkg")
        var moveError: Error?
        do {
            try FileManager.default.moveItem(at: location, to: tempCopy)
        } catch {
            moveError = error
        }

        Task { @MainActor in
            guard let id = self.taskIDToDownloadID.removeValue(forKey: taskID) else { return }
            self.activeURLTasks.removeValue(forKey: id)
            self.lastSampleTime.removeValue(forKey: id)
            let destDir = self.destinationDirectories.removeValue(forKey: id)
                ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
            guard let idx = self.downloads.firstIndex(where: { $0.id == id }) else { return }

            if let moveError {
                self.downloads[idx].status = .failed(message: "保存临时文件失败：\(moveError.localizedDescription)")
                return
            }

            let release = self.downloads[idx].release
            let safeName = release.familyDisplayName
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: " ", with: "_")
            let fileName = "\(safeName)_\(release.version.raw)_\(release.build)_InstallAssistant.pkg"
            let finalURL = destDir.appendingPathComponent(fileName)

            do {
                try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: finalURL.path) {
                    try FileManager.default.removeItem(at: finalURL)
                }
                try FileManager.default.moveItem(at: tempCopy, to: finalURL)

                self.downloads[idx].progress = 1.0
                self.downloads[idx].downloadedPkgURL = finalURL
                self.downloads[idx].status = .completed(outputURL: finalURL)
                self.downloads[idx].statusDetail = "下载完成！点击「提取到应用程序」即可生成安装器 .app。"
            } catch {
                try? FileManager.default.removeItem(at: tempCopy)
                self.downloads[idx].status = .failed(message: "写入下载目录失败：\(error.localizedDescription)")
            }
        }
    }

    public nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled { return }

        let taskID = task.taskIdentifier
        Task { @MainActor in
            guard let id = self.taskIDToDownloadID.removeValue(forKey: taskID) else { return }
            self.activeURLTasks.removeValue(forKey: id)
            self.lastSampleTime.removeValue(forKey: id)
            self.destinationDirectories.removeValue(forKey: id)
            guard let idx = self.downloads.firstIndex(where: { $0.id == id }) else { return }
            self.downloads[idx].status = .failed(message: "下载中断：\(error.localizedDescription)")
        }
    }
}
