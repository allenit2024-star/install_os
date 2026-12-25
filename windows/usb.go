package main

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
)

type LocalISO struct {
	Name      string `json:"name"`
	Path      string `json:"path"`
	SizeBytes int64  `json:"sizeBytes"`
}

type USBDrive struct {
	DiskNumber   int    `json:"diskNumber"`
	FriendlyName string `json:"friendlyName"`
	SizeBytes    int64  `json:"sizeBytes"`
	DriveLetter  string `json:"driveLetter"`
	BusType      string `json:"busType"`
	LargeEnough  bool   `json:"largeEnough"`
}

type USBJobState struct {
	Running  bool    `json:"running"`
	Progress float64 `json:"progress"`
	Stage    string  `json:"stage"`
	Log      string  `json:"log"`
	Error    string  `json:"error"`
	Success  string  `json:"success"`
}

type SystemService struct {
	mu       sync.RWMutex
	usbState USBJobState
}

func NewSystemService() *SystemService {
	return &SystemService{}
}

func (s *SystemService) ScanLocalISOs(dirs []string) []LocalISO {
	seen := map[string]bool{}
	var out []LocalISO
	for _, d := range dirs {
		entries, err := os.ReadDir(d)
		if err != nil {
			continue
		}
		for _, e := range entries {
			if e.IsDir() {
				continue
			}
			if !strings.HasSuffix(strings.ToLower(e.Name()), ".iso") {
				continue
			}
			full := filepath.Join(d, e.Name())
			if seen[full] {
				continue
			}
			seen[full] = true
			info, err := e.Info()
			if err != nil {
				continue
			}
			out = append(out, LocalISO{
				Name:      e.Name(),
				Path:      full,
				SizeBytes: info.Size(),
			})
		}
	}
	return out
}

// ListUSBDrives enumerates only external USB disks (never internal/system/boot disks).
func (s *SystemService) ListUSBDrives() []USBDrive {
	if runtime.GOOS != "windows" {
		return []USBDrive{}
	}
	ps := `
$disks = Get-Disk | Where-Object { $_.BusType -eq 'USB' -and $_.IsSystem -eq $false -and $_.IsBoot -eq $false -and $_.OperationalStatus -eq 'Online' }
$res = @()
foreach ($d in $disks) {
  $part = Get-Partition -DiskNumber $d.Number -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter } | Select-Object -First 1
  $dl = if ($part) { "$($part.DriveLetter):" } else { "未分配盘符" }
  $res += [PSCustomObject]@{
    diskNumber = [int]$d.Number
    friendlyName = [string]$d.FriendlyName
    sizeBytes = [int64]$d.Size
    driveLetter = $dl
    busType = [string]$d.BusType
    largeEnough = ($d.Size -ge 8000000000)
  }
}
$res | ConvertTo-Json -Compress
`
	out, err := exec.Command("powershell.exe", "-NoProfile", "-NonInteractive", "-Command", ps).Output()
	if err != nil {
		return []USBDrive{}
	}
	trimmed := strings.TrimSpace(string(out))
	if trimmed == "" || trimmed == "null" {
		return []USBDrive{}
	}
	if strings.HasPrefix(trimmed, "{") {
		var single USBDrive
		if json.Unmarshal([]byte(trimmed), &single) == nil {
			return []USBDrive{single}
		}
		return []USBDrive{}
	}
	var list []USBDrive
	_ = json.Unmarshal([]byte(trimmed), &list)
	return list
}

func (s *SystemService) GetUSBState() USBJobState {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.usbState
}

// MountAndLaunchSetup mounts a local Windows ISO and starts setup.exe for in-place install/upgrade.
func (s *SystemService) MountAndLaunchSetup(isoPath string) error {
	if runtime.GOOS != "windows" {
		return fmt.Errorf("本机挂载安装仅在 Windows 系统上可用")
	}
	if !strings.HasSuffix(strings.ToLower(isoPath), ".iso") {
		return fmt.Errorf("无效的 ISO 文件路径")
	}
	if _, err := os.Stat(isoPath); err != nil {
		return fmt.Errorf("未找到 ISO 文件: %w", err)
	}
	escaped := strings.ReplaceAll(isoPath, "'", "''")
	ps := fmt.Sprintf(`
$img = Mount-DiskImage -ImagePath '%s' -PassThru
$vol = $img | Get-Volume | Select-Object -First 1
if (-not $vol -or -not $vol.DriveLetter) { throw "无法获取挂载盘符" }
$setup = "$($vol.DriveLetter):\setup.exe"
if (-not (Test-Path $setup)) { throw "镜像中未找到 setup.exe" }
Start-Process -FilePath $setup -Verb RunAs
`, escaped)
	return exec.Command("powershell.exe", "-NoProfile", "-Command", ps).Run()
}

// StartUSBCreation formats a verified external USB disk and copies the Windows ISO contents
// (auto-splitting install.wim > 4GB for UEFI FAT32 compatibility).
func (s *SystemService) StartUSBCreation(isoPath string, diskNumber int) error {
	if runtime.GOOS != "windows" {
		return fmt.Errorf("制作 Windows 启动 U 盘仅在 Windows 系统上可用")
	}
	if diskNumber <= 0 {
		return fmt.Errorf("安全拦截：禁止对 Disk 0（系统盘）执行写盘操作")
	}
	if !strings.HasSuffix(strings.ToLower(isoPath), ".iso") {
		return fmt.Errorf("请选择有效的 .iso 镜像文件")
	}
	if _, err := os.Stat(isoPath); err != nil {
		return fmt.Errorf("ISO 文件不存在")
	}

	s.mu.Lock()
	if s.usbState.Running {
		s.mu.Unlock()
		return fmt.Errorf("已有正在进行的启动盘制作任务")
	}
	s.usbState = USBJobState{
		Running:  true,
		Progress: 0.05,
		Stage:    "正在校验 U 盘并请求管理员权限...",
		Log:      fmt.Sprintf("目标磁盘: Disk %d\n镜像文件: %s\n", diskNumber, isoPath),
	}
	s.mu.Unlock()

	go s.runUSBJob(isoPath, diskNumber)
	return nil
}

func (s *SystemService) runUSBJob(isoPath string, diskNumber int) {
	escaped := strings.ReplaceAll(isoPath, "'", "''")
	script := fmt.Sprintf(`
$ErrorActionPreference = 'Stop'
$disk = Get-Disk -Number %d
if ($disk.BusType -ne 'USB' -or $disk.IsSystem -or $disk.IsBoot) {
  throw "安全拦截：Disk %d 不是可安全擦除的外部 USB 设备"
}
Write-Output "[1/4] 正在清空并格式化 U 盘 (GPT + FAT32)..."
Clear-Disk -Number %d -RemoveData -Confirm:$false
Initialize-Disk -Number %d -PartitionStyle GPT
$part = New-Partition -DiskNumber %d -UseMaximumSize -AssignDriveLetter
Format-Volume -Partition $part -FileSystem FAT32 -NewFileSystemLabel "WIN_INSTALL" -Confirm:$false | Out-Null
$dst = "$($part.DriveLetter):\"

Write-Output "[2/4] 正在挂载 Windows ISO 镜像..."
$img = Mount-DiskImage -ImagePath '%s' -PassThru
$srcVol = $img | Get-Volume | Select-Object -First 1
$src = "$($srcVol.DriveLetter):\"

Write-Output "[3/4] 正在复制系统安装文件到 U 盘..."
robocopy $src $dst /E /XF install.wim /NFL /NDL /NJH /NJS | Out-Null

$wim = Join-Path $src "sources\install.wim"
if (Test-Path $wim) {
  $len = (Get-Item $wim).Length
  if ($len -gt 4000000000) {
    Write-Output "[4/4] 检测到 install.wim 大于 4GB，正在使用 DISM 拆分以兼容 UEFI 启动..."
    dism /Split-Image /ImageFile:$wim /SWMFile:"$dst\sources\install.swm" /FileSize:3800
  } else {
    Write-Output "[4/4] 正在复制 install.wim..."
    Copy-Item $wim "$dst\sources\install.wim" -Force
  }
}
Dismount-DiskImage -ImagePath '%s' | Out-Null
Write-Output "DONE: Windows 可启动 U 盘制作完成！"
`, diskNumber, diskNumber, diskNumber, diskNumber, diskNumber, escaped, escaped)

	s.updateUSB(0.25, "正在执行格式化与镜像写入（需管理员权限）...", "")
	cmd := exec.Command("powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", script)
	out, err := cmd.CombinedOutput()

	s.mu.Lock()
	defer s.mu.Unlock()
	s.usbState.Log += string(out) + "\n"
	s.usbState.Running = false
	if err != nil {
		s.usbState.Error = "制作失败（请确保以管理员身份运行本程序）: " + err.Error()
		s.usbState.Stage = "制作失败"
	} else {
		s.usbState.Progress = 1.0
		s.usbState.Stage = "制作完成！"
		s.usbState.Success = "Windows 可启动 U 盘制作完成！重启电脑按 F12/F2/Esc 选择 UEFI USB 启动即可安装。"
	}
}

func (s *SystemService) updateUSB(progress float64, stage, logLine string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.usbState.Progress = progress
	s.usbState.Stage = stage
	if logLine != "" {
		s.usbState.Log += logLine + "\n"
	}
}
