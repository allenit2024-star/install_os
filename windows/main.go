package main

import (
	"context"
	"embed"
	"encoding/json"
	"fmt"
	"io/fs"
	"net"
	"net/http"
	"os"
	"os/exec"
	"runtime"
	"strings"
	"time"
)

//go:embed web/* assets/*
var embeddedFS embed.FS

type AppServer struct {
	catalog    *CatalogService
	payment    *PaymentStore
	downloader *DownloadManager
	system     *SystemService
}

func NewAppServer() *AppServer {
	return &AppServer{
		catalog:    NewCatalogService(),
		payment:    NewPaymentStore(""),
		downloader: NewDownloadManager(),
		system:     NewSystemService(),
	}
}

func (a *AppServer) routes() http.Handler {
	mux := http.NewServeMux()

	// Static embedded assets & UI
	webSub, _ := fs.Sub(embeddedFS, "web")
	assetsSub, _ := fs.Sub(embeddedFS, "assets")
	mux.Handle("/assets/", http.StripPrefix("/assets/", http.FileServer(http.FS(assetsSub))))
	mux.Handle("/", http.FileServer(http.FS(webSub)))

	// System info
	mux.HandleFunc("/api/host", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, map[string]any{
			"os":          runtime.GOOS,
			"arch":        runtime.GOARCH,
			"downloadDir": a.downloader.GetDownloadDir(),
			"customFeed":  a.catalog.GetCustomFeedURL(),
		})
	})

	// Catalog discovery
	mux.HandleFunc("/api/catalog", func(w http.ResponseWriter, r *http.Request) {
		ctx, cancel := context.WithTimeout(r.Context(), 12*time.Second)
		defer cancel()
		writeJSON(w, a.catalog.Discover(ctx))
	})

	// Settings update
	mux.HandleFunc("/api/settings", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		var req struct {
			DownloadDir string `json:"downloadDir"`
			CustomFeed  string `json:"customFeed"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		if req.DownloadDir != "" {
			a.downloader.SetDownloadDir(req.DownloadDir)
		}
		a.catalog.SetCustomFeedURL(req.CustomFeed)
		writeJSON(w, map[string]any{"ok": true})
	})

	// Payment status & submission
	mux.HandleFunc("/api/payment/status", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, a.payment.Status())
	})
	mux.HandleFunc("/api/payment/check", func(w http.ResponseWriter, r *http.Request) {
		acc := r.URL.Query().Get("account")
		writeJSON(w, map[string]any{
			"paid":        a.payment.IsAccountPaid(acc),
			"whitelisted": IsWhitelisted(acc),
		})
	})
	mux.HandleFunc("/api/payment/submit", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		var req struct {
			Account string `json:"account"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, a.payment.SubmitAccount(req.Account))
	})
	mux.HandleFunc("/api/payment/switch", func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodPost {
			a.payment.SwitchAccount()
		}
		writeJSON(w, a.payment.Status())
	})

	// Downloads (requires unlocked payment!)
	mux.HandleFunc("/api/downloads", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, a.downloader.List())
	})
	mux.HandleFunc("/api/downloads/start", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		if !a.payment.IsUnlocked() {
			w.WriteHeader(http.StatusPaymentRequired)
			writeJSON(w, map[string]any{"error": "payment_required"})
			return
		}
		var rel WindowsRelease
		if err := json.NewDecoder(r.Body).Decode(&rel); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		a.payment.RecordFreeUsageIfUnlocked()
		item := a.downloader.Start(rel)
		writeJSON(w, item)
	})
	mux.HandleFunc("/api/downloads/cancel", func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodPost {
			var req struct{ ID string `json:"id"` }
			_ = json.NewDecoder(r.Body).Decode(&req)
			a.downloader.Cancel(req.ID)
		}
		writeJSON(w, map[string]any{"ok": true})
	})
	mux.HandleFunc("/api/downloads/remove", func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodPost {
			var req struct{ ID string `json:"id"` }
			_ = json.NewDecoder(r.Body).Decode(&req)
			a.downloader.Remove(req.ID)
		}
		writeJSON(w, map[string]any{"ok": true})
	})
	mux.HandleFunc("/api/reveal", func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodPost {
			var req struct{ Path string `json:"path"` }
			_ = json.NewDecoder(r.Body).Decode(&req)
			if req.Path != "" {
				RevealInFileManager(req.Path)
			}
		}
		writeJSON(w, map[string]any{"ok": true})
	})

	// Local ISOs & USB Creator (requires unlocked payment for execution!)
	mux.HandleFunc("/api/local-isos", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, a.system.ScanLocalISOs([]string{a.downloader.GetDownloadDir()}))
	})
	mux.HandleFunc("/api/local-isos/launch", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		if !a.payment.IsUnlocked() {
			w.WriteHeader(http.StatusPaymentRequired)
			writeJSON(w, map[string]any{"error": "payment_required"})
			return
		}
		var req struct{ Path string `json:"path"` }
		_ = json.NewDecoder(r.Body).Decode(&req)
		a.payment.RecordFreeUsageIfUnlocked()
		if err := a.system.MountAndLaunchSetup(req.Path); err != nil {
			w.WriteHeader(http.StatusBadRequest)
			writeJSON(w, map[string]any{"error": err.Error()})
			return
		}
		writeJSON(w, map[string]any{"ok": true})
	})
	mux.HandleFunc("/api/usb/drives", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, a.system.ListUSBDrives())
	})
	mux.HandleFunc("/api/usb/state", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, a.system.GetUSBState())
	})
	mux.HandleFunc("/api/usb/create", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		if !a.payment.IsUnlocked() {
			w.WriteHeader(http.StatusPaymentRequired)
			writeJSON(w, map[string]any{"error": "payment_required"})
			return
		}
		var req struct {
			ISOPath    string `json:"isoPath"`
			DiskNumber int    `json:"diskNumber"`
		}
		_ = json.NewDecoder(r.Body).Decode(&req)
		a.payment.RecordFreeUsageIfUnlocked()
		if err := a.system.StartUSBCreation(req.ISOPath, req.DiskNumber); err != nil {
			w.WriteHeader(http.StatusBadRequest)
			writeJSON(w, map[string]any{"error": err.Error()})
			return
		}
		writeJSON(w, map[string]any{"ok": true})
	})

	return mux
}

func writeJSON(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	_ = json.NewEncoder(w).Encode(v)
}

func launchAppWindow(url string) {
	if runtime.GOOS == "windows" {
		// Try native Edge or Chrome app-mode window for a clean frameless desktop app experience!
		candidates := []string{
			os.Getenv("ProgramFiles(x86)") + `\Microsoft\Edge\Application\msedge.exe`,
			os.Getenv("ProgramFiles") + `\Microsoft\Edge\Application\msedge.exe`,
			os.Getenv("ProgramFiles") + `\Google\Chrome\Application\chrome.exe`,
			os.Getenv("ProgramFiles(x86)") + `\Google\Chrome\Application\chrome.exe`,
		}
		for _, bin := range candidates {
			if strings.TrimSpace(bin) == "" {
				continue
			}
			if _, err := os.Stat(bin); err == nil {
				cmd := exec.Command(bin, "--app="+url, "--window-size=1140,780")
				if err := cmd.Start(); err == nil {
					return
				}
			}
		}
	}
	OpenURLInBrowser(url)
}

func main() {
	app := NewAppServer()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		fmt.Fprintf(os.Stderr, "启动本地服务失败: %v\n", err)
		os.Exit(1)
	}
	url := fmt.Sprintf("http://%s", ln.Addr().String())
	fmt.Printf("ALlenit_windows安装器 已启动: %s\n", url)

	go func() {
		time.Sleep(250 * time.Millisecond)
		launchAppWindow(url)
	}()

	srv := &http.Server{Handler: app.routes()}
	if err := srv.Serve(ln); err != nil {
		fmt.Fprintf(os.Stderr, "服务异常退出: %v\n", err)
	}
}
