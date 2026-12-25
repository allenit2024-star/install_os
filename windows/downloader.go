package main

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"
)

type DownloadItem struct {
	ID          string         `json:"id"`
	Release     WindowsRelease `json:"release"`
	Status      string         `json:"status"` // downloading, completed, failed, cancelled, opened_official
	Progress    float64        `json:"progress"`
	Written     int64          `json:"written"`
	Total       int64          `json:"total"`
	SpeedBPS    float64        `json:"speedBps"`
	Detail      string         `json:"detail"`
	OutputPath  string         `json:"outputPath"`
	StartedAt   time.Time      `json:"startedAt"`
	cancelFn    context.CancelFunc
}

type DownloadManager struct {
	mu          sync.RWMutex
	items       []*DownloadItem
	downloadDir string
}

func defaultDownloadDir() string {
	home, _ := os.UserHomeDir()
	return filepath.Join(home, "Downloads")
}

func NewDownloadManager() *DownloadManager {
	return &DownloadManager{
		downloadDir: defaultDownloadDir(),
	}
}

func (m *DownloadManager) GetDownloadDir() string {
	m.mu.RLock()
	defer m.mu.RUnlock()
	return m.downloadDir
}

func (m *DownloadManager) SetDownloadDir(dir string) {
	trimmed := strings.TrimSpace(dir)
	if trimmed == "" {
		return
	}
	m.mu.Lock()
	m.downloadDir = trimmed
	m.mu.Unlock()
}

func (m *DownloadManager) List() []DownloadItem {
	m.mu.RLock()
	defer m.mu.RUnlock()
	out := make([]DownloadItem, len(m.items))
	for i, it := range m.items {
		out[i] = *it
	}
	return out
}

func (m *DownloadManager) Start(rel WindowsRelease) DownloadItem {
	safeURL, ok := SanitizeHTTPSURL(rel.DownloadURL)
	if !ok {
		return DownloadItem{
			ID:      rel.ID,
			Release: rel,
			Status:  "failed",
			Detail:  "下载地址无效或非 HTTPS 协议",
		}
	}

	// If URL is a direct ISO/ESD file, stream-download natively; otherwise open official Microsoft download page
	lower := strings.ToLower(safeURL)
	isDirectFile := strings.HasSuffix(lower, ".iso") || strings.HasSuffix(lower, ".esd") || strings.HasSuffix(lower, ".img")

	m.mu.Lock()
	// Remove previous non-active item with same ID
	filtered := m.items[:0]
	for _, it := range m.items {
		if it.ID == rel.ID && it.Status == "downloading" {
			cp := *it
			m.mu.Unlock()
			return cp
		}
		if it.ID != rel.ID {
			filtered = append(filtered, it)
		}
	}
	m.items = filtered

	ctx, cancel := context.WithCancel(context.Background())
	item := &DownloadItem{
		ID:        rel.ID,
		Release:   rel,
		Status:    "downloading",
		Total:     rel.SizeBytes,
		Detail:    "正在连接下载服务器...",
		StartedAt: time.Now(),
		cancelFn:  cancel,
	}
	m.items = append([]*DownloadItem{item}, m.items...)
	destDir := m.downloadDir
	m.mu.Unlock()

	if !isDirectFile {
		OpenURLInBrowser(safeURL)
		m.mu.Lock()
		item.Status = "opened_official"
		item.Progress = 1.0
		item.Detail = "已在浏览器中打开微软官方下载页面，请在页面中选择简体中文 ISO 下载（下载完成后可在「本地镜像」中扫描使用）。"
		cp := *item
		m.mu.Unlock()
		return cp
	}

	go m.runDirectDownload(ctx, item, safeURL, destDir)
	return *item
}

func (m *DownloadManager) Cancel(id string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	for _, it := range m.items {
		if it.ID == id && it.Status == "downloading" {
			if it.cancelFn != nil {
				it.cancelFn()
			}
			it.Status = "cancelled"
			it.Detail = "已取消下载"
		}
	}
}

func (m *DownloadManager) Remove(id string) {
	m.Cancel(id)
	m.mu.Lock()
	defer m.mu.Unlock()
	out := m.items[:0]
	for _, it := range m.items {
		if it.ID != id {
			out = append(out, it)
		}
	}
	m.items = out
}

func (m *DownloadManager) runDirectDownload(ctx context.Context, item *DownloadItem, rawURL, destDir string) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		m.failItem(item, "构建下载请求失败: "+err.Error())
		return
	}
	req.Header.Set("User-Agent", "ALlenit-Windows-Installer/1.0")

	client := &http.Client{Timeout: 0}
	resp, err := client.Do(req)
	if err != nil {
		if ctx.Err() != nil {
			return
		}
		m.failItem(item, "连接下载服务器失败: "+err.Error())
		return
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		m.failItem(item, fmt.Sprintf("服务器返回 HTTP %d，下载失败。", resp.StatusCode))
		return
	}

	if err := os.MkdirAll(destDir, 0o755); err != nil {
		m.failItem(item, "无法创建下载目录: "+err.Error())
		return
	}

	safeName := strings.NewReplacer("/", "-", "\\", "-", ":", "-", " ", "_").Replace(
		fmt.Sprintf("%s_%s_%s.iso", item.Release.Family, item.Release.Version, item.Release.Arch),
	)
	finalPath := filepath.Join(destDir, safeName)
	tmpPath := finalPath + ".downloading"

	f, err := os.Create(tmpPath)
	if err != nil {
		m.failItem(item, "无法写入本地文件: "+err.Error())
		return
	}

	total := resp.ContentLength
	if total <= 0 {
		total = item.Release.SizeBytes
	}

	m.mu.Lock()
	item.Total = total
	item.Detail = "正在高速下载 Windows ISO 镜像..."
	m.mu.Unlock()

	buf := make([]byte, 256*1024)
	var written int64
	lastTick := time.Now()
	var lastBytes int64

	for {
		n, rerr := resp.Body.Read(buf)
		if n > 0 {
			if _, werr := f.Write(buf[:n]); werr != nil {
				f.Close()
				_ = os.Remove(tmpPath)
				m.failItem(item, "磁盘写入失败: "+werr.Error())
				return
			}
			written += int64(n)
			now := time.Now()
			if dt := now.Sub(lastTick).Seconds(); dt >= 0.4 {
				speed := float64(written-lastBytes) / dt
				m.mu.Lock()
				item.Written = written
				item.SpeedBPS = speed
				if item.Total > 0 {
					item.Progress = float64(written) / float64(item.Total)
					if item.Progress > 1 {
						item.Progress = 1
					}
				}
				m.mu.Unlock()
				lastTick = now
				lastBytes = written
			}
		}
		if rerr == io.EOF {
			break
		}
		if rerr != nil {
			f.Close()
			_ = os.Remove(tmpPath)
			if ctx.Err() != nil {
				return
			}
			m.failItem(item, "下载中断: "+rerr.Error())
			return
		}
	}

	_ = f.Close()
	if written < 1_000_000 {
		_ = os.Remove(tmpPath)
		m.failItem(item, fmt.Sprintf("下载的文件体积异常 (%d 字节)，已自动丢弃。", written))
		return
	}

	_ = os.Remove(finalPath)
	if err := os.Rename(tmpPath, finalPath); err != nil {
		m.failItem(item, "重命名文件失败: "+err.Error())
		return
	}

	m.mu.Lock()
	item.Written = written
	item.Progress = 1.0
	item.Status = "completed"
	item.OutputPath = finalPath
	item.Detail = "下载完成！可直接用于本机安装升级或制作启动 U 盘。"
	m.mu.Unlock()
}

func (m *DownloadManager) failItem(item *DownloadItem, msg string) {
	m.mu.Lock()
	item.Status = "failed"
	item.Detail = msg
	m.mu.Unlock()
}

func OpenURLInBrowser(rawURL string) {
	switch runtime.GOOS {
	case "windows":
		_ = exec.Command("rundll32", "url.dll,FileProtocolHandler", rawURL).Start()
	case "darwin":
		_ = exec.Command("open", rawURL).Start()
	default:
		_ = exec.Command("xdg-open", rawURL).Start()
	}
}

func RevealInFileManager(path string) {
	switch runtime.GOOS {
	case "windows":
		_ = exec.Command("explorer.exe", "/select,"+path).Start()
	case "darwin":
		_ = exec.Command("open", "-R", path).Start()
	}
}
