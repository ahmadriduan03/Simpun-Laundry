package handlers

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"simpun-laundry-api/internal/auth"
	"simpun-laundry-api/internal/config"
)

type Server struct {
	Cfg config.Config
	DB  *pgxpool.Pool
}

type OutletContext struct {
	TenantID           int64
	OutletID           int64
	TenantName         string
	OwnerName          string
	OutletName         string
	Address            string
	Phone              string
	Plan               string
	SubscriptionStatus string
	ExpiresAt          *time.Time
	MustChangePassword bool
}

func (s *Server) ActiveDomain(r *http.Request) string {
	if s.Cfg.AppDomain != "" {
		return s.Cfg.AppDomain
	}
	host := r.Host
	if idx := strings.Index(host, ":"); idx != -1 {
		host = host[:idx]
	}
	if host == "" {
		return "localhost"
	}
	return host
}

func WriteJSON(w http.ResponseWriter, status int, payload any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(payload)
}

func ReadJSON(r *http.Request, dst any, maxBytes int64) error {
	if maxBytes <= 0 {
		maxBytes = 2 << 20
	}
	body, err := io.ReadAll(io.LimitReader(r.Body, maxBytes))
	if err != nil {
		return err
	}
	return json.Unmarshal(body, dst)
}

func (s *Server) ResolveStoreKey(ctx context.Context, rawKey string) (*OutletContext, error) {
	if s.DB == nil {
		return nil, errors.New("database belum dikonfigurasi")
	}
	rawKey = strings.TrimSpace(rawKey)
	if rawKey == "" {
		return nil, errors.New("x-store-key wajib diisi")
	}
	keyHash := auth.SHA256Hex(rawKey)
	var oc OutletContext
	err := s.DB.QueryRow(ctx, `
		SELECT t.id, o.id, t.name, COALESCE(t.owner_name, ''), o.name, COALESCE(o.address, ''), COALESCE(o.phone, ''),
		       t.plan, t.subscription_status, t.expires_at, o.must_change_password
		FROM outlets o
		JOIN tenants t ON t.id = o.tenant_id
		WHERE o.store_key_hash = $1 AND o.is_active = TRUE
	`, keyHash).Scan(
		&oc.TenantID, &oc.OutletID, &oc.TenantName, &oc.OwnerName, &oc.OutletName,
		&oc.Address, &oc.Phone, &oc.Plan, &oc.SubscriptionStatus, &oc.ExpiresAt,
		&oc.MustChangePassword,
	)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, errors.New("Store Key tidak ditemukan atau cabang tidak aktif")
		}
		return nil, errors.New("gagal memverifikasi Store Key")
	}
	// Jika masa aktif Pro lewat, turunkan respons plan ke 'free' secara halus.
	if oc.Plan == "pro" && oc.ExpiresAt != nil && time.Now().After(*oc.ExpiresAt) {
		oc.Plan = "free"
	}
	if oc.SubscriptionStatus == "suspended" {
		return nil, errors.New("akun ditangguhkan")
	}
	return &oc, nil
}

func (s *Server) AuthenticateJWT(r *http.Request) (*auth.Claims, error) {
	h := strings.TrimSpace(r.Header.Get("Authorization"))
	if !strings.HasPrefix(strings.ToLower(h), "bearer ") {
		return nil, errors.New("token bearer tidak ditemukan")
	}
	token := strings.TrimSpace(h[7:])
	return auth.VerifyJWT(token, s.Cfg.JWTSecret)
}

func (s *Server) RequireRole(w http.ResponseWriter, r *http.Request, allowed ...string) *auth.Claims {
	claims, err := s.AuthenticateJWT(r)
	if err != nil {
		WriteJSON(w, http.StatusUnauthorized, map[string]string{"error": err.Error()})
		return nil
	}
	for _, role := range allowed {
		if claims.Role == role {
			if s.DB != nil && claims.UserID > 0 {
				var userActive bool
				var subStatus string
				err := s.DB.QueryRow(r.Context(), `
					SELECT u.is_active, COALESCE(t.subscription_status, 'active')
					FROM owner_users u
					JOIN tenants t ON t.id = u.tenant_id
					WHERE u.id = $1 AND u.tenant_id = $2
				`, claims.UserID, claims.TenantID).Scan(&userActive, &subStatus)
				if err != nil || !userActive {
					WriteJSON(w, http.StatusUnauthorized, map[string]string{"error": "akun tidak aktif atau sesi tidak valid"})
					return nil
				}
				if claims.Role != "super_admin" && subStatus == "suspended" {
					WriteJSON(w, http.StatusForbidden, map[string]string{"error": "akun usaha Anda sedang ditangguhkan (suspended). Hubungi Admin Simpun."})
					return nil
				}
			}
			return claims
		}
	}
	WriteJSON(w, http.StatusForbidden, map[string]string{"error": "akses ditolak"})
	return nil
}

// isSafeExternalHTTPSURL prevents SSRF by requiring HTTPS and rejecting loopback/private/local hosts.
func isSafeExternalHTTPSURL(raw string) bool {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || u.Scheme != "https" {
		return false
	}
	host := strings.ToLower(strings.TrimSpace(u.Hostname()))
	if host == "" || host == "localhost" || strings.HasSuffix(host, ".local") || strings.HasSuffix(host, ".internal") {
		return false
	}
	if ip := net.ParseIP(host); ip != nil {
		if ip.IsLoopback() || ip.IsPrivate() || ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() || ip.IsUnspecified() || ip.IsMulticast() {
			return false
		}
	}
	return true
}

// VerifyDoitSignature memverifikasi PayBridge-Signature: t=<ts>,v1=<hex>
// sesuai dokumentasi https://doit.id/docs/ (HMAC-SHA256 constant-time + replay window 5 menit).
func VerifyDoitSignature(rawBody []byte, header, secret string) bool {
	if secret == "" || header == "" {
		return false
	}
	var ts, sig string
	for _, part := range strings.Split(header, ",") {
		kv := strings.SplitN(strings.TrimSpace(part), "=", 2)
		if len(kv) != 2 {
			continue
		}
		switch kv[0] {
		case "t":
			ts = kv[1]
		case "v1":
			sig = kv[1]
		}
	}
	if ts == "" || sig == "" {
		return false
	}
	tsInt, err := strconv.ParseInt(ts, 10, 64)
	if err != nil {
		return false
	}
	diff := time.Now().Unix() - tsInt
	if diff < -300 || diff > 300 {
		return false
	}
	mac := hmac.New(sha256.New, []byte(secret))
	mac.Write([]byte(ts + "."))
	mac.Write(rawBody)
	expected := hex.EncodeToString(mac.Sum(nil))
	return hmac.Equal([]byte(strings.ToLower(sig)), []byte(strings.ToLower(expected)))
}

// GetSetting reads a runtime setting from platform_settings table with env fallback.
func (s *Server) GetSetting(ctx context.Context, key, fallback string) string {
	if s.DB == nil {
		return fallback
	}
	var val string
	if err := s.DB.QueryRow(ctx, `SELECT value FROM platform_settings WHERE key = $1`, key).Scan(&val); err == nil && strings.TrimSpace(val) != "" {
		return strings.TrimSpace(val)
	}
	return fallback
}

// SendBrevoEmail sends transactional email via Brevo HTTP API (api-key header).
// Dipanggil HANYA saat status pembayaran sudah terverifikasi paid atau untuk reset password.
func (s *Server) SendBrevoEmail(ctx context.Context, toEmail, toName, subject, htmlContent string) error {
	apiKey := s.GetSetting(ctx, "brevo_api_key", s.Cfg.BrevoAPIKey)
	baseURL := strings.TrimRight(s.GetSetting(ctx, "brevo_base_url", s.Cfg.BrevoBaseURL), "/")
	senderEmail := s.GetSetting(ctx, "brevo_sender_email", s.Cfg.BrevoSenderEmail)
	senderName := s.GetSetting(ctx, "brevo_sender_name", s.Cfg.BrevoSenderName)
	if apiKey == "" {
		return errors.New("BREVO_API_KEY belum dikonfigurasi")
	}

	body, err := json.Marshal(map[string]any{
		"sender":      map[string]string{"name": senderName, "email": senderEmail},
		"to":          []map[string]string{{"email": toEmail, "name": toName}},
		"subject":     subject,
		"htmlContent": htmlContent,
	})
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, baseURL+"/smtp/email", bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("api-key", apiKey)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json")

	client := &http.Client{Timeout: 10 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		errBody, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		var parsed struct {
			Code    string `json:"code"`
			Message string `json:"message"`
		}
		if json.Unmarshal(errBody, &parsed) == nil && (parsed.Message != "" || parsed.Code != "") {
			if parsed.Code != "" {
				return fmt.Errorf("brevo API status %d (%s): %s", resp.StatusCode, parsed.Code, parsed.Message)
			}
			return fmt.Errorf("brevo API status %d: %s", resp.StatusCode, parsed.Message)
		}
		msg := strings.TrimSpace(string(errBody))
		if msg != "" {
			return fmt.Errorf("brevo API status %d: %s", resp.StatusCode, msg)
		}
		return fmt.Errorf("brevo API status %d", resp.StatusCode)
	}
	return nil
}

// CreateDoitPayment creates a payment request on doit.id (POST /v1/payments with Idempotency-Key).
func (s *Server) CreateDoitPayment(ctx context.Context, invoiceNo string, amount int, rail, returnURL string) (map[string]any, error) {
	apiKey := s.GetSetting(ctx, "doit_api_key", s.Cfg.DoitAPIKey)
	baseURL := strings.TrimRight(s.GetSetting(ctx, "doit_base_url", s.Cfg.DoitBaseURL), "/")
	if apiKey == "" {
		return nil, errors.New("DOIT_API_KEY belum dikonfigurasi")
	}
	rail = strings.ToLower(strings.TrimSpace(rail))
	if rail != "va" {
		rail = "qris"
	}
	payload := map[string]any{
		"amount":    amount,
		"rail":      rail,
		"reference": invoiceNo,
	}
	if strings.TrimSpace(returnURL) != "" {
		payload["return_url"] = strings.TrimSpace(returnURL)
	}
	body, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, baseURL+"/v1/payments", bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+apiKey)
	req.Header.Set("Idempotency-Key", invoiceNo)
	req.Header.Set("Content-Type", "application/json")

	client := &http.Client{Timeout: 15 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	var out map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		return nil, err
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, fmt.Errorf("doit.id status %d: %v", resp.StatusCode, out)
	}
	return out, nil
}

func extractDoitField(pay map[string]any, keys ...string) string {
	for _, k := range keys {
		if v, ok := pay[k].(string); ok && strings.TrimSpace(v) != "" {
			return strings.TrimSpace(v)
		}
	}
	if nested, ok := pay["data"].(map[string]any); ok {
		for _, k := range keys {
			if v, ok := nested[k].(string); ok && strings.TrimSpace(v) != "" {
				return strings.TrimSpace(v)
			}
		}
	}
	return ""
}

func extractDoitAmount(pay map[string]any) int {
	readNum := func(m map[string]any) int {
		if v, ok := m["amount"].(float64); ok && v > 0 {
			return int(v)
		}
		return 0
	}
	if amt := readNum(pay); amt > 0 {
		return amt
	}
	if nested, ok := pay["data"].(map[string]any); ok {
		return readNum(nested)
	}
	return 0
}

func (s *Server) doitJSONRequest(ctx context.Context, method, fullURL, apiKey string) (int, []byte, error) {
	req, err := http.NewRequestWithContext(ctx, method, fullURL, nil)
	if err != nil {
		return 0, nil, err
	}
	req.Header.Set("Authorization", "Bearer "+apiKey)
	req.Header.Set("Accept", "application/json")
	if method == http.MethodPost {
		req.Header.Set("Content-Type", "application/json")
	}

	client := &http.Client{Timeout: 15 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return 0, nil, err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return resp.StatusCode, nil, err
	}
	return resp.StatusCode, body, nil
}

// CheckDoitPayment checks payment status on doit.id using POST /v1/payments/{id}/recheck
// (falling back to GET /v1/payments/{id} or GET /v1/payments?reference=...).
func (s *Server) CheckDoitPayment(ctx context.Context, externalID, invoiceNo string) (map[string]any, error) {
	apiKey := s.GetSetting(ctx, "doit_api_key", s.Cfg.DoitAPIKey)
	baseURL := strings.TrimRight(s.GetSetting(ctx, "doit_base_url", s.Cfg.DoitBaseURL), "/")
	if apiKey == "" {
		return nil, errors.New("DOIT_API_KEY belum dikonfigurasi")
	}
	if !isSafeExternalHTTPSURL(baseURL) {
		return nil, errors.New("DOIT_BASE_URL tidak valid")
	}

	externalID = strings.TrimSpace(externalID)
	invoiceNo = strings.TrimSpace(invoiceNo)
	if externalID != "" {
		escapedID := url.PathEscape(externalID)
		// Coba recheck aktif terlebih dahulu; jika tidak mengembalikan status atau ditolak sementara,
		// lanjut baca status terbaru lewat GET /v1/payments/{id}.
		if code, body, err := s.doitJSONRequest(ctx, http.MethodPost, baseURL+"/v1/payments/"+escapedID+"/recheck", apiKey); err == nil && code >= 200 && code < 300 {
			var out map[string]any
			if json.Unmarshal(body, &out) == nil && extractDoitField(out, "status") != "" {
				return out, nil
			}
		}

		code, body, err := s.doitJSONRequest(ctx, http.MethodGet, baseURL+"/v1/payments/"+escapedID, apiKey)
		if err != nil {
			return nil, err
		}
		var out map[string]any
		if err := json.Unmarshal(body, &out); err != nil {
			return nil, fmt.Errorf("respons doit.id tidak valid (HTTP %d)", code)
		}
		if code < 200 || code >= 300 {
			return nil, fmt.Errorf("doit.id status %d: %v", code, out)
		}
		return out, nil
	}

	if invoiceNo == "" {
		return nil, errors.New("id maupun nomor invoice kosong")
	}
	// Fallback pencarian berdasarkan reference jika external_id belum tersimpan di DB.
	lookupURL := baseURL + "/v1/payments?reference=" + url.QueryEscape(invoiceNo)
	code, body, err := s.doitJSONRequest(ctx, http.MethodGet, lookupURL, apiKey)
	if err != nil {
		return nil, err
	}
	if code < 200 || code >= 300 {
		return nil, fmt.Errorf("doit.id status %d", code)
	}

	matchItem := func(items []any) map[string]any {
		for _, raw := range items {
			m, ok := raw.(map[string]any)
			if !ok {
				continue
			}
			ref := extractDoitField(m, "reference")
			if ref == invoiceNo {
				return m
			}
		}
		return nil
	}

	var list []any
	if json.Unmarshal(body, &list) == nil {
		if found := matchItem(list); found != nil {
			return found, nil
		}
		return nil, errors.New("pembayaran tidak ditemukan di doit.id")
	}
	var obj map[string]any
	if err := json.Unmarshal(body, &obj); err != nil {
		return nil, fmt.Errorf("respons doit.id tidak valid (HTTP %d)", code)
	}
	for _, k := range []string{"data", "payments", "items"} {
		if arr, ok := obj[k].([]any); ok {
			if found := matchItem(arr); found != nil {
				return found, nil
			}
		}
	}
	if extractDoitField(obj, "status") != "" {
		ref := extractDoitField(obj, "reference")
		if ref == "" || ref == invoiceNo {
			return obj, nil
		}
	}
	return nil, errors.New("pembayaran tidak ditemukan di doit.id")
}
