import Foundation

/// Safe shell quoting and privileged execution helper for `osascript` / `do shell script`.
public enum ShellHelper {
    public static func singleQuote(_ str: String) -> String {
        "'" + str.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func appleScriptEscape(_ str: String) -> String {
        str.replacingOccurrences(of: "\\", with: "\\\\")
           .replacingOccurrences(of: "\"", with: "\\\"")
           .replacingOccurrences(of: "\n", with: "\\n")
           .replacingOccurrences(of: "\r", with: "\\r")
           .replacingOccurrences(of: "\t", with: "\\t")
    }

    /// Rejects paths containing NUL or newline/control characters before passing to privileged tools.
    public static func validateSafeFilePath(_ path: String) -> Bool {
        guard !path.isEmpty, path.hasPrefix("/") else { return false }
        for scalar in path.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return false
            }
        }
        return true
    }

    /// Runs a privileged shell command using macOS native administrator authorization dialog,
    /// streaming live stdout/stderr via a 0600 temporary log file.
    public static func runPrivilegedCommand(
        shellCommand: String,
        onOutput: @escaping @Sendable (String) -> Void
    ) async throws -> Int32 {
        let logURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("macos_installer_\(UUID().uuidString).log")
        let created = FileManager.default.createFile(
            atPath: logURL.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600]
        )
        guard created, validateSafeFilePath(logURL.path) else {
            throw NSError(domain: "ShellHelper", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "无法创建安全临时日志文件。"
            ])
        }
        defer { try? FileManager.default.removeItem(at: logURL) }

        let wrapped = "\(shellCommand) > \(singleQuote(logURL.path)) 2>&1"
        let appleScript = "do shell script \"\(appleScriptEscape(wrapped))\" with administrator privileges"

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", appleScript]

                let errPipe = Pipe()
                process.standardError = errPipe

                var lastOffset: UInt64 = 0
                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                timer.schedule(deadline: .now() + 0.3, repeating: 0.4)
                timer.setEventHandler {
                    if let handle = try? FileHandle(forReadingFrom: logURL) {
                        defer { try? handle.close() }
                        try? handle.seek(toOffset: lastOffset)
                        if let data = try? handle.readToEnd(), !data.isEmpty {
                            lastOffset += UInt64(data.count)
                            if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                                onOutput(text)
                            }
                        }
                    }
                }

                do {
                    try process.run()
                    timer.resume()
                    process.waitUntilExit()
                    timer.cancel()

                    // Flush remaining log output
                    if let handle = try? FileHandle(forReadingFrom: logURL) {
                        defer { try? handle.close() }
                        try? handle.seek(toOffset: lastOffset)
                        if let data = try? handle.readToEnd(), !data.isEmpty,
                           let text = String(data: data, encoding: .utf8), !text.isEmpty {
                            onOutput(text)
                        }
                    }

                    let status = process.terminationStatus
                    if status != 0 {
                        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                        let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        if !errText.isEmpty {
                            onOutput("\n[错误] \(errText)\n")
                        }
                    }
                    continuation.resume(returning: status)
                } catch {
                    timer.cancel()
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

/// Enumerates safe external/removable volumes (both traditional HFS+/ExFAT/FAT32 and APFS synthesized containers,
/// while strictly excluding internal system disks and mounted virtual `.dmg` disk images) and creates bootable
/// macOS USB installers via Apple's official `createinstallmedia` tool.
public final class DiskService: @unchecked Sendable {
    public init() {}

    /// Lists mounted external physical/APFS volumes (never returns internal boot volumes or virtual `.dmg` images).
    public func listExternalVolumes() async -> [ExternalVolume] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let volumes = Self.fetchExternalVolumesSync()
                continuation.resume(returning: volumes)
            }
        }
    }

    private static func fetchExternalVolumesSync() -> [ExternalVolume] {
        // Query `external` (not `external physical`) so APFS-formatted USB drives (whose volumes live on
        // synthesized containers) are included, then strictly filter out virtual Disk Images and internal disks.
        guard let listData = runDiskutil(["list", "-plist", "external"]),
              let plist = try? PropertyListSerialization.propertyList(from: listData, format: nil) as? [String: Any],
              let disks = plist["AllDisksAndPartitions"] as? [[String: Any]] else {
            return []
        }

        var deviceIDs: [String] = []
        for disk in disks {
            guard let wholeID = disk["DeviceIdentifier"] as? String else { continue }
            guard isSafeExternalBackingDisk(diskID: wholeID) else { continue }

            if let partitions = disk["Partitions"] as? [[String: Any]] {
                for p in partitions {
                    if let id = p["DeviceIdentifier"] as? String {
                        deviceIDs.append(id)
                    }
                }
            }
            if let apfsVolumes = disk["APFSVolumes"] as? [[String: Any]] {
                for v in apfsVolumes {
                    if let id = v["DeviceIdentifier"] as? String {
                        deviceIDs.append(id)
                    }
                }
            }
        }

        var results: [ExternalVolume] = []
        var seenMounts = Set<String>()

        for id in deviceIDs {
            guard let info = diskInfo(for: id) else { continue }

            let isInternal = (info["Internal"] as? Bool) ?? true
            if isInternal { continue }

            let busProtocol = (info["BusProtocol"] as? String) ?? ""
            let virtualOrPhysical = (info["VirtualOrPhysical"] as? String) ?? ""
            if busProtocol.localizedCaseInsensitiveContains("Disk Image")
                || virtualOrPhysical.localizedCaseInsensitiveCompare("Virtual") == .orderedSame {
                continue
            }

            let writable = (info["WritableVolume"] as? Bool) ?? (info["Writable"] as? Bool) ?? false
            if !writable { continue }

            guard let mountPath = info["MountPoint"] as? String,
                  !mountPath.isEmpty,
                  mountPath != "/",
                  mountPath.hasPrefix("/Volumes/"),
                  ShellHelper.validateSafeFilePath(mountPath),
                  !seenMounts.contains(mountPath) else {
                continue
            }
            seenMounts.insert(mountPath)

            let volName = (info["VolumeName"] as? String) ?? URL(fileURLWithPath: mountPath).lastPathComponent
            let totalSize = (info["TotalSize"] as? NSNumber)?.int64Value
                ?? (info["Size"] as? NSNumber)?.int64Value ?? 0
            let freeSpace = (info["FreeSpace"] as? NSNumber)?.int64Value
                ?? (info["APFSContainerFree"] as? NSNumber)?.int64Value ?? 0
            let fs = (info["FilesystemName"] as? String) ?? (info["FilesystemType"] as? String) ?? "Unknown"
            let node = (info["DeviceNode"] as? String) ?? "/dev/\(id)"

            results.append(ExternalVolume(
                id: id,
                volumeName: volName,
                mountPoint: URL(fileURLWithPath: mountPath),
                deviceNode: node,
                totalBytes: totalSize,
                freeBytes: freeSpace,
                fileSystem: fs,
                isExternal: !isInternal
            ))
        }

        return results.sorted { $0.volumeName.localizedStandardCompare($1.volumeName) == .orderedAscending }
    }

    /// Verifies that a whole disk (physical or synthesized APFS container) is genuinely backed by an
    /// external physical device and NOT an internal disk or a mounted `.dmg` disk image.
    private static func isSafeExternalBackingDisk(diskID: String) -> Bool {
        guard let info = diskInfo(for: diskID) else { return false }
        let isInternal = (info["Internal"] as? Bool) ?? true
        if isInternal { return false }

        let busProtocol = (info["BusProtocol"] as? String) ?? ""
        if busProtocol.localizedCaseInsensitiveContains("Disk Image") {
            return false
        }

        let vop = (info["VirtualOrPhysical"] as? String) ?? ""
        if vop.localizedCaseInsensitiveCompare("Virtual") == .orderedSame {
            // Virtual disks are mounted .dmg images; synthesized APFS containers have `APFSPhysicalStores`.
            if let stores = info["APFSPhysicalStores"] as? [[String: Any]], !stores.isEmpty {
                return stores.allSatisfy { store in
                    guard let storeID = store["DeviceIdentifier"] as? String,
                          let storeInfo = diskInfo(for: storeID) else { return false }
                    let storeInternal = (storeInfo["Internal"] as? Bool) ?? true
                    let storeBus = (storeInfo["BusProtocol"] as? String) ?? ""
                    let storeVop = (storeInfo["VirtualOrPhysical"] as? String) ?? ""
                    return !storeInternal
                        && !storeBus.localizedCaseInsensitiveContains("Disk Image")
                        && storeVop.localizedCaseInsensitiveCompare("Virtual") != .orderedSame
                }
            }
            return false
        }

        return true
    }

    private static func diskInfo(for diskID: String) -> [String: Any]? {
        guard let data = runDiskutil(["info", "-plist", diskID]) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    private static func runDiskutil(_ args: [String]) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do {
            try p.run()
            p.waitUntilExit()
            return pipe.fileHandleForReading.readDataToEndOfFile()
        } catch {
            return nil
        }
    }

    /// Creates a bootable USB installer on `volume` using `installer.createInstallMediaURL`.
    /// Safety checks:
    /// - Refuses any mount point not under `/Volumes/` or not marked external
    /// - Re-verifies via `diskutil` at execution time that the target is still external and not a disk image
    /// - Validates paths have no control characters and `createinstallmedia` exists & is executable
    public func createBootableUSB(
        installer: LocalInstaller,
        volume: ExternalVolume,
        onLog: @escaping @Sendable (String) -> Void,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        let cimPath = installer.createInstallMediaURL.standardizedFileURL.path
        let mountPath = volume.mountPoint.standardizedFileURL.path

        guard volume.isExternal,
              mountPath.hasPrefix("/Volumes/"),
              mountPath != "/Volumes/",
              ShellHelper.validateSafeFilePath(mountPath),
              ShellHelper.validateSafeFilePath(cimPath) else {
            throw NSError(domain: "DiskService", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "安全拦截：目标磁盘路径或安装器路径未通过安全校验。"
            ])
        }
        guard cimPath.hasSuffix(".app/Contents/Resources/createinstallmedia"),
              FileManager.default.isExecutableFile(atPath: cimPath) else {
            throw NSError(domain: "DiskService", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "所选安装器缺少有效的 createinstallmedia 可执行工具。"
            ])
        }
        guard Self.isSafeExternalBackingDisk(diskID: volume.id) else {
            throw NSError(domain: "DiskService", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "安全拦截：目标磁盘不再是有效的外部可写物理磁盘，已中止操作。"
            ])
        }

        let cmd = "\(ShellHelper.singleQuote(cimPath)) --volume \(ShellHelper.singleQuote(mountPath)) --nointeraction"

        onProgress(0.05, "等待管理员授权并准备抹掉目标磁盘...")
        onLog("$ sudo \(installer.createInstallMediaURL.lastPathComponent) --volume \"\(mountPath)\" --nointeraction\n")

        let exitCode = try await ShellHelper.runPrivilegedCommand(shellCommand: cmd) { chunk in
            onLog(chunk)
            let lower = chunk.lowercased()
            if lower.contains("erasing disk") {
                onProgress(0.15, "正在抹掉并格式化 U 盘...")
            } else if lower.contains("copying essential files") {
                onProgress(0.30, "正在复制核心系统文件...")
            } else if lower.contains("copying the macos recoveryos") {
                onProgress(0.45, "正在复制恢复系统 (RecoveryOS)...")
            } else if lower.contains("making disk bootable") {
                onProgress(0.55, "正在写入启动引导信息...")
            } else if lower.contains("copying to disk") {
                if let pct = Self.extractLastPercent(from: chunk) {
                    let mapped = 0.55 + (pct / 100.0) * 0.42
                    onProgress(min(mapped, 0.98), String(format: "正在写入系统镜像 (%.0f%%)...", pct))
                } else {
                    onProgress(0.70, "正在写入 macOS 安装镜像（耗时约 10-20 分钟）...")
                }
            } else if lower.contains("install media now available") {
                onProgress(1.0, "可启动 U 盘制作完成！")
            }
        }

        if exitCode != 0 {
            throw NSError(domain: "DiskService", code: Int(exitCode), userInfo: [
                NSLocalizedDescriptionKey: "制作启动盘失败或已取消（退出码 \(exitCode)）。请查看下方日志。"
            ])
        }
        onProgress(1.0, "可启动 U 盘制作完成！")
    }

    private static func extractLastPercent(from text: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: #"(\d{1,3})%"#) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, range: range)
        guard let last = matches.last,
              let r = Range(last.range(at: 1), in: text) else { return nil }
        return Double(text[r])
    }
}
