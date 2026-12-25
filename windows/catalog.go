package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

// WindowsRelease represents a downloadable Windows 7+ OS image (x64 / ARM64 / x86).
type WindowsRelease struct {
	ID            string `json:"id"`
	Title         string `json:"title"`
	Family        string `json:"family"`       // e.g. "Windows 11", "Windows 10", "Windows 8.1", "Windows 7", "Windows 12"
	MajorVersion  int    `json:"majorVersion"` // 7, 8, 10, 11, 12...
	Version       string `json:"version"`      // e.g. "25H2", "24H2", "22H2", "SP1"
	Build         string `json:"build"`
	Arch          string `json:"arch"` // "x64", "arm64", "x86"
	Language      string `json:"language"`
	SizeBytes     int64  `json:"sizeBytes"`
	ReleaseDate   string `json:"releaseDate"`
	DownloadURL   string `json:"downloadUrl"`
	OfficialPage  string `json:"officialPage,omitempty"` // fallback official Microsoft download page if token-gated
	Source        string `json:"source"`
	IsFutureMajor bool   `json:"isFutureMajor"`
}

type CatalogResponse struct {
	Releases       []WindowsRelease `json:"releases"`
	ActiveFeedURL  string           `json:"activeFeedUrl"`
	ProbedMaxMajor int              `json:"probedMaxMajor"`
	LastRefreshed  string           `json:"lastRefreshed"`
	Warnings       []string         `json:"warnings"`
}

type RemoteCatalogFeed struct {
	Releases []WindowsRelease `json:"releases"`
}

type CatalogService struct {
	mu            sync.RWMutex
	client        *http.Client
	customFeedURL string
	lastResponse  *CatalogResponse
}

func NewCatalogService() *CatalogService {
	return &CatalogService{
		client: &http.Client{
			Timeout: 8 * time.Second,
		},
	}
}

func SanitizeHTTPSURL(raw string) (string, bool) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return "", false
	}
	u, err := url.Parse(trimmed)
	if err != nil || u.Host == "" {
		return "", false
	}
	scheme := strings.ToLower(u.Scheme)
	if scheme == "https" {
		return u.String(), true
	}
	return "", false
}

func (s *CatalogService) SetCustomFeedURL(raw string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.customFeedURL = strings.TrimSpace(raw)
}

func (s *CatalogService) GetCustomFeedURL() string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.customFeedURL
}

// Discover fetches Windows 7+ releases (x64 & ARM64) combining:
// 1. Built-in official catalog (Windows 7 SP1, Windows 8.1, Windows 10, Windows 11 x64 & ARM64)
// 2. Dynamic remote catalog feed (https://allenit.top/win-catalog.json or custom HTTPS feed)
//    so future Windows 12 / 26H2 / 27H2+ releases (x64 & ARM64) are recognized automatically!
func (s *CatalogService) Discover(ctx context.Context) CatalogResponse {
	base := builtinWindowsReleases()
	warnings := []string{}

	feedURL := "https://allenit.top/win-catalog.json"
	custom := s.GetCustomFeedURL()
	if custom != "" {
		if safe, ok := SanitizeHTTPSURL(custom); ok {
			feedURL = safe
		} else {
			warnings = append(warnings, "自定义目录 URL 必须为有效的 HTTPS 地址，已自动回退到默认目录。")
		}
	}

	remote, err := s.fetchRemoteFeed(ctx, feedURL)
	activeFeed := "内置官方目录 (Win 7 – Win 11 x64/ARM64)"
	if err == nil && len(remote) > 0 {
		activeFeed = feedURL
	}

	merged := MergeWindowsReleases(base, remote)
	probedMax := 12
	for _, r := range merged {
		if r.MajorVersion > probedMax {
			probedMax = r.MajorVersion
		}
	}

	resp := CatalogResponse{
		Releases:       merged,
		ActiveFeedURL:  activeFeed,
		ProbedMaxMajor: probedMax,
		LastRefreshed:  time.Now().Format("2006-01-02 15:04:05"),
		Warnings:       warnings,
	}

	s.mu.Lock()
	s.lastResponse = &resp
	s.mu.Unlock()
	return resp
}

func (s *CatalogService) fetchRemoteFeed(ctx context.Context, feedURL string) ([]WindowsRelease, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, feedURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "ALlenit-Windows-Installer/1.0")
	resp, err := s.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("status %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, 4*1024*1024))
	if err != nil {
		return nil, err
	}
	var feed RemoteCatalogFeed
	if err := json.Unmarshal(body, &feed); err != nil {
		return nil, err
	}
	var valid []WindowsRelease
	for _, r := range feed.Releases {
		if r.MajorVersion < 7 {
			continue
		}
		if r.DownloadURL != "" {
			safe, ok := SanitizeHTTPSURL(r.DownloadURL)
			if !ok {
				continue
			}
			r.DownloadURL = safe
		}
		if r.MajorVersion >= 12 {
			r.IsFutureMajor = true
		}
		if r.Source == "" {
			r.Source = "云端动态目录"
		}
		valid = append(valid, r)
	}
	return valid, nil
}

func MergeWindowsReleases(base, remote []WindowsRelease) []WindowsRelease {
	byKey := make(map[string]WindowsRelease, len(base)+len(remote))
	keyOf := func(r WindowsRelease) string {
		return fmt.Sprintf("%d|%s|%s|%s", r.MajorVersion, strings.ToLower(r.Version), strings.ToLower(r.Arch), strings.ToLower(r.Build))
	}
	for _, r := range base {
		byKey[keyOf(r)] = r
	}
	for _, r := range remote {
		byKey[keyOf(r)] = r
	}

	out := make([]WindowsRelease, 0, len(byKey))
	for _, r := range byKey {
		out = append(out, r)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].MajorVersion != out[j].MajorVersion {
			return out[i].MajorVersion > out[j].MajorVersion
		}
		if out[i].Build != out[j].Build {
			bi, _ := strconv.Atoi(strings.Split(out[i].Build, ".")[0])
			bj, _ := strconv.Atoi(strings.Split(out[j].Build, ".")[0])
			if bi != bj {
				return bi > bj
			}
			return out[i].Build > out[j].Build
		}
		// Prefer x64 before arm64 before x86 within same build
		rank := func(a string) int {
			switch strings.ToLower(a) {
			case "x64":
				return 3
			case "arm64":
				return 2
			default:
				return 1
			}
		}
		return rank(out[i].Arch) > rank(out[j].Arch)
	})
	return out
}

func builtinWindowsReleases() []WindowsRelease {
	return []WindowsRelease{
		// Windows 11 (x64 & ARM64)
		{
			ID:           "win11-25h2-x64-zhcn",
			Title:        "Windows 11 专业版 / 家庭版 (25H2)",
			Family:       "Windows 11",
			MajorVersion: 11,
			Version:      "25H2",
			Build:        "26200.2894",
			Arch:         "x64",
			Language:     "简体中文 (zh-CN)",
			SizeBytes:    5_820_000_000,
			ReleaseDate:  "2025-10-14",
			DownloadURL:  "https://www.microsoft.com/zh-cn/software-download/windows11",
			OfficialPage: "https://www.microsoft.com/zh-cn/software-download/windows11",
			Source:       "Microsoft 官方",
		},
		{
			ID:           "win11-25h2-arm64-zhcn",
			Title:        "Windows 11 ARM64 原生版 (25H2)",
			Family:       "Windows 11",
			MajorVersion: 11,
			Version:      "25H2",
			Build:        "26200.2894",
			Arch:         "arm64",
			Language:     "简体中文 (zh-CN)",
			SizeBytes:    5_390_000_000,
			ReleaseDate:  "2025-10-14",
			DownloadURL:  "https://www.microsoft.com/zh-cn/software-download/windows11arm64",
			OfficialPage: "https://www.microsoft.com/zh-cn/software-download/windows11arm64",
			Source:       "Microsoft 官方 ARM64",
		},
		{
			ID:           "win11-24h2-x64-zhcn",
			Title:        "Windows 11 专业版 / 家庭版 (24H2)",
			Family:       "Windows 11",
			MajorVersion: 11,
			Version:      "24H2",
			Build:        "26100.1742",
			Arch:         "x64",
			Language:     "简体中文 (zh-CN)",
			SizeBytes:    5_760_000_000,
			ReleaseDate:  "2024-10-01",
			DownloadURL:  "https://www.microsoft.com/zh-cn/software-download/windows11",
			OfficialPage: "https://www.microsoft.com/zh-cn/software-download/windows11",
			Source:       "Microsoft 官方",
		},
		{
			ID:           "win11-24h2-arm64-zhcn",
			Title:        "Windows 11 ARM64 原生版 (24H2)",
			Family:       "Windows 11",
			MajorVersion: 11,
			Version:      "24H2",
			Build:        "26100.1742",
			Arch:         "arm64",
			Language:     "简体中文 (zh-CN)",
			SizeBytes:    5_310_000_000,
			ReleaseDate:  "2024-10-01",
			DownloadURL:  "https://www.microsoft.com/zh-cn/software-download/windows11arm64",
			OfficialPage: "https://www.microsoft.com/zh-cn/software-download/windows11arm64",
			Source:       "Microsoft 官方 ARM64",
		},
		// Windows 10 (x64 & ARM64)
		{
			ID:           "win10-22h2-x64-zhcn",
			Title:        "Windows 10 专业版 / 家庭版 (22H2 最终版)",
			Family:       "Windows 10",
			MajorVersion: 10,
			Version:      "22H2",
			Build:        "19045.5131",
			Arch:         "x64",
			Language:     "简体中文 (zh-CN)",
			SizeBytes:    6_120_000_000,
			ReleaseDate:  "2024-11-12",
			DownloadURL:  "https://www.microsoft.com/zh-cn/software-download/windows10ISO",
			OfficialPage: "https://www.microsoft.com/zh-cn/software-download/windows10ISO",
			Source:       "Microsoft 官方",
		},
		{
			ID:           "win10-22h2-arm64-zhcn",
			Title:        "Windows 10 ARM64 版 (22H2)",
			Family:       "Windows 10",
			MajorVersion: 10,
			Version:      "22H2",
			Build:        "19045.3803",
			Arch:         "arm64",
			Language:     "简体中文 (zh-CN)",
			SizeBytes:    4_850_000_000,
			ReleaseDate:  "2023-12-12",
			DownloadURL:  "https://uupdump.net/known.php?q=19045+arm64",
			OfficialPage: "https://uupdump.net/known.php?q=19045+arm64",
			Source:       "UUP 官方镜像源 (ARM64)",
		},
		{
			ID:           "win10-ltsc-2021-x64-zhcn",
			Title:        "Windows 10 企业版 LTSC 2021",
			Family:       "Windows 10",
			MajorVersion: 10,
			Version:      "21H2 LTSC",
			Build:        "19044.1288",
			Arch:         "x64",
			Language:     "简体中文 (zh-CN)",
			SizeBytes:    4_710_000_000,
			ReleaseDate:  "2021-11-16",
			DownloadURL:  "https://www.microsoft.com/zh-cn/evalcenter/evaluate-windows-10-enterprise",
			OfficialPage: "https://www.microsoft.com/zh-cn/evalcenter/evaluate-windows-10-enterprise",
			Source:       "Microsoft 评估中心",
		},
		// Windows 8.1
		{
			ID:           "win81-x64-zhcn",
			Title:        "Windows 8.1 专业版 / 核心版 (Update 3)",
			Family:       "Windows 8.1",
			MajorVersion: 8,
			Version:      "8.1 Update 3",
			Build:        "9600.17415",
			Arch:         "x64",
			Language:     "简体中文 (zh-CN)",
			SizeBytes:    4_240_000_000,
			ReleaseDate:  "2014-11-21",
			DownloadURL:  "https://www.microsoft.com/zh-cn/software-download/windows8ISO",
			OfficialPage: "https://www.microsoft.com/zh-cn/software-download/windows8ISO",
			Source:       "Microsoft 官方归档",
		},
		// Windows 7 SP1
		{
			ID:           "win7-sp1-x64-zhcn",
			Title:        "Windows 7 旗舰版 / 专业版 SP1 (64位)",
			Family:       "Windows 7",
			MajorVersion: 7,
			Version:      "SP1",
			Build:        "7601.17514",
			Arch:         "x64",
			Language:     "简体中文 (zh-CN)",
			SizeBytes:    3_380_000_000,
			ReleaseDate:  "2011-05-12",
			DownloadURL:  "https://archive.org/download/zh-cn_windows_7_ultimate_with_sp1_x64_dvd_u_677408/cn_windows_7_ultimate_with_sp1_x64_dvd_u_677408.iso",
			OfficialPage: "https://archive.org/details/zh-cn_windows_7_ultimate_with_sp1_x64_dvd_u_677408",
			Source:       "MSDN 官方原版归档",
		},
		{
			ID:           "win7-sp1-x86-zhcn",
			Title:        "Windows 7 旗舰版 SP1 (32位 x86)",
			Family:       "Windows 7",
			MajorVersion: 7,
			Version:      "SP1",
			Build:        "7601.17514",
			Arch:         "x86",
			Language:     "简体中文 (zh-CN)",
			SizeBytes:    2_650_000_000,
			ReleaseDate:  "2011-05-12",
			DownloadURL:  "https://archive.org/download/zh-cn_windows_7_ultimate_with_sp1_x86_dvd_u_677486/cn_windows_7_ultimate_with_sp1_x86_dvd_u_677486.iso",
			OfficialPage: "https://archive.org/details/zh-cn_windows_7_ultimate_with_sp1_x86_dvd_u_677486",
			Source:       "MSDN 官方原版归档",
		},
	}
}
