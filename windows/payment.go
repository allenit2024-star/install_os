package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

const PaymentPriceRMB = 5.0

var WhitelistedAccounts = map[string]bool{
	"stevenabc@163.com": true,
}

type PaidAlipayRecord struct {
	NormalizedAccount string    `json:"normalizedAccount"`
	DisplayAccount    string    `json:"displayAccount"`
	PaidAmountRMB     float64   `json:"paidAmountRmb"`
	FirstPaidAt       time.Time `json:"firstPaidAt"`
	UsageCount        int       `json:"usageCount"`
}

type PaymentStatus struct {
	Unlocked      bool               `json:"unlocked"`
	ActiveAccount *PaidAlipayRecord  `json:"activeAccount,omitempty"`
	Records       []PaidAlipayRecord `json:"records"`
}

type PaymentSubmitResponse struct {
	OK          bool              `json:"ok"`
	AlreadyFree bool              `json:"alreadyFree"`
	Message     string            `json:"message"`
	Record      *PaidAlipayRecord `json:"record,omitempty"`
}

type PaymentStore struct {
	mu          sync.RWMutex
	storagePath string
	records     []PaidAlipayRecord
	activeNorm  string
}

func defaultPaymentStoragePath() string {
	if appData := os.Getenv("APPDATA"); appData != "" {
		return filepath.Join(appData, "ALlenit_windows安装器", "alipay_records.json")
	}
	home, _ := os.UserHomeDir()
	return filepath.Join(home, ".config", "ALlenit_windows安装器", "alipay_records.json")
}

func NewPaymentStore(customPath string) *PaymentStore {
	path := customPath
	if path == "" {
		path = defaultPaymentStoragePath()
	}
	s := &PaymentStore{storagePath: path}
	s.load()
	return s
}

func NormalizeAccount(raw string) string {
	return strings.ToLower(strings.TrimSpace(raw))
}

func IsWhitelisted(raw string) bool {
	return WhitelistedAccounts[NormalizeAccount(raw)]
}

func (s *PaymentStore) IsAccountPaid(raw string) bool {
	norm := NormalizeAccount(raw)
	if norm == "" {
		return false
	}
	if WhitelistedAccounts[norm] {
		return true
	}
	s.mu.RLock()
	defer s.mu.RUnlock()
	for _, r := range s.records {
		if r.NormalizedAccount == norm {
			return true
		}
	}
	return false
}

func (s *PaymentStore) IsUnlocked() bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.activeNorm != ""
}

func (s *PaymentStore) Status() PaymentStatus {
	s.mu.RLock()
	defer s.mu.RUnlock()
	recs := make([]PaidAlipayRecord, len(s.records))
	copy(recs, s.records)
	var active *PaidAlipayRecord
	for i := range recs {
		if recs[i].NormalizedAccount == s.activeNorm {
			cp := recs[i]
			active = &cp
			break
		}
	}
	return PaymentStatus{
		Unlocked:      active != nil,
		ActiveAccount: active,
		Records:       recs,
	}
}

func (s *PaymentStore) SubmitAccount(raw string) PaymentSubmitResponse {
	trimmed := strings.TrimSpace(raw)
	if len([]rune(trimmed)) < 3 {
		return PaymentSubmitResponse{
			OK:      false,
			Message: "请输入有效的支付宝账号（手机号、邮箱或支付宝账户名，至少 3 个字符）。",
		}
	}
	norm := strings.ToLower(trimmed)

	s.mu.Lock()
	defer s.mu.Unlock()

	for i := range s.records {
		if s.records[i].NormalizedAccount == norm {
			s.records[i].UsageCount++
			s.activeNorm = norm
			cp := s.records[i]
			s.saveLocked()
			return PaymentSubmitResponse{
				OK:          true,
				AlreadyFree: true,
				Message:     "已识别到该支付宝账号的付费记录，本次免费使用！",
				Record:      &cp,
			}
		}
	}

	if WhitelistedAccounts[norm] {
		rec := PaidAlipayRecord{
			NormalizedAccount: norm,
			DisplayAccount:    trimmed,
			PaidAmountRMB:     0,
			FirstPaidAt:       time.Now(),
			UsageCount:        1,
		}
		s.records = append([]PaidAlipayRecord{rec}, s.records...)
		s.activeNorm = norm
		s.saveLocked()
		return PaymentSubmitResponse{
			OK:          true,
			AlreadyFree: true,
			Message:     "白名单账号验证通过，免费下载已解锁！",
			Record:      &rec,
		}
	}

	rec := PaidAlipayRecord{
		NormalizedAccount: norm,
		DisplayAccount:    trimmed,
		PaidAmountRMB:     PaymentPriceRMB,
		FirstPaidAt:       time.Now(),
		UsageCount:        1,
	}
	s.records = append([]PaidAlipayRecord{rec}, s.records...)
	s.activeNorm = norm
	s.saveLocked()
	return PaymentSubmitResponse{
		OK:          true,
		AlreadyFree: false,
		Message:     "感谢支持！已记录您的支付宝账号，第二次及以后使用永久免费。",
		Record:      &rec,
	}
}

func (s *PaymentStore) RecordFreeUsageIfUnlocked() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.activeNorm == "" {
		return
	}
	for i := range s.records {
		if s.records[i].NormalizedAccount == s.activeNorm {
			s.records[i].UsageCount++
			s.saveLocked()
			return
		}
	}
}

func (s *PaymentStore) SwitchAccount() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.activeNorm = ""
	s.saveLocked()
}

type persistedPaymentFile struct {
	ActiveNorm string             `json:"activeNorm"`
	Records    []PaidAlipayRecord `json:"records"`
}

func (s *PaymentStore) load() {
	data, err := os.ReadFile(s.storagePath)
	if err != nil {
		return
	}
	var pf persistedPaymentFile
	if err := json.Unmarshal(data, &pf); err != nil {
		return
	}
	s.records = pf.Records
	s.activeNorm = pf.ActiveNorm
}

func (s *PaymentStore) saveLocked() {
	dir := filepath.Dir(s.storagePath)
	_ = os.MkdirAll(dir, 0o700)
	pf := persistedPaymentFile{
		ActiveNorm: s.activeNorm,
		Records:    s.records,
	}
	if data, err := json.MarshalIndent(pf, "", "  "); err == nil {
		_ = os.WriteFile(s.storagePath, data, 0o600)
	}
}
