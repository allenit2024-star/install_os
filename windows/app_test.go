package main

import (
	"path/filepath"
	"testing"
)

func TestCatalogIncludesWin7ThroughWin11AndARM64AndFutureWin12(t *testing.T) {
	base := builtinWindowsReleases()
	var hasWin7, hasARM64 bool
	for _, r := range base {
		if r.MajorVersion == 7 {
			hasWin7 = true
		}
		if r.Arch == "arm64" {
			hasARM64 = true
		}
	}
	if !hasWin7 {
		t.Fatal("expected Windows 7 in built-in catalog")
	}
	if !hasARM64 {
		t.Fatal("expected ARM64 release in built-in catalog")
	}

	future := []WindowsRelease{{
		ID:            "win12-26h2-arm64",
		Title:         "Windows 12 ARM64",
		Family:        "Windows 12",
		MajorVersion:  12,
		Version:       "26H2",
		Build:         "28000.1",
		Arch:          "arm64",
		DownloadURL:   "https://allenit.top/win12.iso",
		IsFutureMajor: true,
	}}
	merged := MergeWindowsReleases(base, future)
	if merged[0].MajorVersion != 12 {
		t.Fatalf("expected Windows 12 sorted first, got %d", merged[0].MajorVersion)
	}
}

func TestSanitizeHTTPSURL(t *testing.T) {
	if _, ok := SanitizeHTTPSURL("file:///C:/Windows/System32"); ok {
		t.Fatal("file:// URL should be rejected")
	}
	if _, ok := SanitizeHTTPSURL("http://example.com/a.iso"); ok {
		t.Fatal("http:// URL should be rejected")
	}
	if u, ok := SanitizeHTTPSURL("https://allenit.top/win-catalog.json"); !ok || u == "" {
		t.Fatal("valid https:// URL should be accepted")
	}
}

func TestPaymentWhitelistAndFreeReuse(t *testing.T) {
	tmp := filepath.Join(t.TempDir(), "alipay.json")
	store := NewPaymentStore(tmp)
	if store.IsUnlocked() {
		t.Fatal("new store should start locked")
	}

	// Whitelist stevenabc@163.com unlocks free immediately
	if !store.IsAccountPaid("StevenABC@163.com") {
		t.Fatal("expected stevenabc@163.com to be whitelisted")
	}
	wRes := store.SubmitAccount("StevenABC@163.com")
	if !wRes.OK || !wRes.AlreadyFree || wRes.Record == nil || wRes.Record.PaidAmountRMB != 0 {
		t.Fatalf("unexpected whitelist result: %+v", wRes)
	}

	// Switch & test regular ¥5 user then free reuse
	store.SwitchAccount()
	if store.IsUnlocked() {
		t.Fatal("expected locked after switch")
	}
	first := store.SubmitAccount("user@example.com")
	if !first.OK || first.AlreadyFree || first.Record.PaidAmountRMB != 5.0 {
		t.Fatalf("expected ¥5 first payment, got %+v", first)
	}
	store.SwitchAccount()
	second := store.SubmitAccount("  USER@example.com ")
	if !second.OK || !second.AlreadyFree || second.Record.UsageCount != 2 {
		t.Fatalf("expected free reuse on second submit, got %+v", second)
	}

	// Reload from disk preserves unlocked state
	reloaded := NewPaymentStore(tmp)
	if !reloaded.IsUnlocked() {
		t.Fatal("reloaded store should remain unlocked")
	}
}
