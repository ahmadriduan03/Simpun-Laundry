package main

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

type Config struct {
	AppDomain         string
	Port              string
	DatabaseURL       string
	DoitBaseURL       string
	DoitAPIKey        string
	DoitWebhookSecret string
	BrevoBaseURL      string
	BrevoAPIKey       string
	BrevoSenderEmail  string
	BrevoSenderName   string
	APKDownloadURL    string
}

type Server struct {
	cfg Config
	db  *pgxpool.Pool
}

func loadConfig() Config {
	domain := strings.TrimSpace(os.Getenv("APP_DOMAIN"))
	domain = strings.TrimPrefix(domain, "https://")
	domain = strings.TrimPrefix(domain, "http://")
	domain = strings.TrimSuffix(domain, "/")

	port := strings.TrimSpace(os.Getenv("PORT"))
	if port == "" {
		port = "8080"
	}

	return Config{
		AppDomain:         domain,
		Port:              port,
		DatabaseURL:       strings.TrimSpace(os.Getenv("DATABASE_URL")),
		DoitBaseURL:       strings.TrimRight(envOrDefault("DOIT_BASE_URL", "https://pay.doit.id"), "/"),
		DoitAPIKey:        strings.TrimSpace(os.Getenv("DOIT_API_KEY")),
		DoitWebhookSecret: strings.TrimSpace(os.Getenv("DOIT_WEBHOOK_SECRET")),
		BrevoBaseURL:      strings.TrimRight(envOrDefault("BREVO_BASE_URL", "https://api.brevo.com/v3"), "/"),
		BrevoAPIKey:       strings.TrimSpace(os.Getenv("BREVO_API_KEY")),
		BrevoSenderEmail:  envOrDefault("BREVO_SENDER_EMAIL", "noreply@"+domain),
		BrevoSenderName:   envOrDefault("BREVO_SENDER_NAME", "Simpun Laundry"),
		APKDownloadURL:    strings.TrimSpace(os.Getenv("APK_DOWNLOAD_URL")),
	}
}

func envOrDefault(key, fallback string) string {
	if v := strings.TrimSpace(os.Getenv(key)); v != "" {
		return v
	}
	return fallback
}

// activeDomain mengutamakan APP_DOMAIN dari .env, fallback ke Host header request.
func (s *Server) activeDomain(r *http.Request) string {
	if s.cfg.AppDomain != "" {
		return s.cfg.AppDomain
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

func writeJSON(w http.ResponseWriter, status int, payload any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(payload)
}

func sha256Hex(raw string) string {
	sum := sha256.Sum256([]byte(raw))
	return hex.EncodeToString(sum[:])
}

// handleRobots merender /robots.txt dinamis mengikuti domain aktif.
func (s *Server) handleRobots(w http.ResponseWriter, r *http.Request) {
	domain := s.activeDomain(r)
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	fmt.Fprintf(w, "User-agent: *\nAllow: /\n\nSitemap: https://%s/sitemap.xml\n", domain)
}

// handleSitemap merender /sitemap.xml dinamis mengikuti domain aktif.
func (s *Server) handleSitemap(w http.ResponseWriter, r *http.Request) {
	domain := s.activeDomain(r)
	pages := []struct {
		path     string
		freq     string
		priority string
	}{
		{"/", "weekly", "1.0"},
		{"/tentang-kami.html", "monthly", "0.7"},
		{"/kontak.html", "monthly", "0.7"},
		{"/kebijakan-privasi.html", "yearly", "0.5"},
		{"/syarat-ketentuan.html", "yearly", "0.5"},
		{"/hapus-akun.html", "yearly", "0.4"},
	}

	var b strings.Builder
	b.WriteString(`<?xml version="1.0" encoding="UTF-8"?>` + "\n")
	b.WriteString(`<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">` + "\n")
	for _, p := range pages {
		fmt.Fprintf(&b, "  <url>\n    <loc>https://%s%s</loc>\n    <changefreq>%s</changefreq>\n    <priority>%s</priority>\n  </url>\n", domain, p.path, p.freq, p.priority)
	}
	b.WriteString("</urlset>\n")

	w.Header().Set("Content-Type", "application/xml; charset=utf-8")
	_, _ = w.Write([]byte(b.String()))
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	dbStatus := "disabled"
	if s.db != nil {
		ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
		defer cancel()
		if err := s.db.Ping(ctx); err != nil {
			writeJSON(w, http.StatusServiceUnavailable, map[string]any{"ok": false, "db": "error"})
			return
		}
		dbStatus = "ok"
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":     true,
		"db":     dbStatus,
		"domain": s.activeDomain(r),
	})
}

type OutletContext struct {
	TenantID           int64
	OutletID           int64
	TenantName         string
	OutletName         string
	Address            string
	Phone              string
	Plan               string
	SubscriptionStatus string
	ExpiresAt          *time.Time
}

func (s *Server) resolveStoreKey(ctx context.Context, rawKey string) (*OutletContext, error) {
	if s.db == nil {
		return nil, fmt.Errorf("database belum dikonfigurasi")
	}
	keyHash := sha256Hex(strings.TrimSpace(rawKey))
	var oc OutletContext
	err := s.db.QueryRow(ctx, `
		SELECT t.id, o.id, t.name, o.name, COALESCE(o.address, ''), COALESCE(o.phone, ''),
		       t.plan, t.subscription_status, t.expires_at
		FROM outlets o
		JOIN tenants t ON t.id = o.tenant_id
		WHERE o.store_key_hash = $1 AND o.is_active = TRUE
	`, keyHash).Scan(
		&oc.TenantID, &oc.OutletID, &oc.TenantName, &oc.OutletName,
		&oc.Address, &oc.Phone, &oc.Plan, &oc.SubscriptionStatus, &oc.ExpiresAt,
	)
	if err != nil {
		return nil, err
	}
	// Jika masa aktif Pro lewat, turunkan respons plan ke 'free' secara halus.
	if oc.Plan == "pro" && oc.ExpiresAt != nil && time.Now().After(*oc.ExpiresAt) {
		oc.Plan = "free"
	}
	return &oc, nil
}

// handleWhoAmI memvalidasi x-store-key dan mengembalikan identitas cabang + status paket.
func (s *Server) handleWhoAmI(w http.ResponseWriter, r *http.Request) {
	rawKey := r.Header.Get("x-store-key")
	if rawKey == "" {
		writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "x-store-key wajib diisi"})
		return
	}
	oc, err := s.resolveStoreKey(r.Context(), rawKey)
	if err != nil {
		writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "store_key tidak valid"})
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"tenant_name":         oc.TenantName,
		"outlet_name":         oc.OutletName,
		"address":             oc.Address,
		"phone":               oc.Phone,
		"plan":                oc.Plan,
		"subscription_status": oc.SubscriptionStatus,
		"expires_at":          oc.ExpiresAt,
	})
}

// handleTracking mengembalikan 1 status order publik berdasarkan tracking_token acak.
func (s *Server) handleTracking(w http.ResponseWriter, r *http.Request) {
	token := strings.TrimPrefix(r.URL.Path, "/api/v1/tracking/")
	token = strings.TrimSpace(token)
	if len(token) < 8 || s.db == nil {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "order tidak ditemukan"})
		return
	}

	var invoiceNo, customerName, status, rackLocation, tenantName, outletName, outletAddress, outletPhone, promoText, logoURL string
	var totalPrice, paid int
	var dueDate, updatedAt *time.Time

	err := s.db.QueryRow(r.Context(), `
		SELECT ord.invoice_no, ord.customer_name, ord.status, COALESCE(ord.rack_location, ''),
		       ord.total_price, ord.paid, ord.due_date, ord.updated_at,
		       t.name, o.name, COALESCE(o.address, ''), COALESCE(o.phone, ''),
		       COALESCE(t.tracking_promo_text, ''), COALESCE(t.branding_logo_url, '')
		FROM orders ord
		JOIN outlets o ON o.id = ord.outlet_id
		JOIN tenants t ON t.id = ord.tenant_id
		WHERE ord.tracking_token = $1 AND ord.deleted_at IS NULL
	`, token).Scan(
		&invoiceNo, &customerName, &status, &rackLocation,
		&totalPrice, &paid, &dueDate, &updatedAt,
		&tenantName, &outletName, &outletAddress, &outletPhone,
		&promoText, &logoURL,
	)
	if err != nil {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "order tidak ditemukan"})
		return
	}

	writeJSON(w, http.StatusOK, map[string]any{
		"invoice_no":     invoiceNo,
		"customer_name":  customerName,
		"status":         status,
		"rack_location":  rackLocation,
		"total_price":    totalPrice,
		"paid":           paid,
		"due_date":       dueDate,
		"updated_at":     updatedAt,
		"tenant_name":    tenantName,
		"outlet_name":    outletName,
		"outlet_address": outletAddress,
		"outlet_phone":   outletPhone,
		"promo_text":     promoText,
		"logo_url":       logoURL,
	})
}

// verifyDoitSignature memverifikasi header PayBridge-Signature: t=<ts>,v1=<hex>
// sesuai https://doit.id/docs/ (HMAC-SHA256 constant-time).
func verifyDoitSignature(rawBody []byte, header, secret string) bool {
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
	mac := hmac.New(sha256.New, []byte(secret))
	mac.Write([]byte(ts + "."))
	mac.Write(rawBody)
	expected := hex.EncodeToString(mac.Sum(nil))
	return hmac.Equal([]byte(strings.ToLower(sig)), []byte(strings.ToLower(expected)))
}

// handleDoitWebhook menerima event payment.paid & payment.expired dari doit.id.
func (s *Server) handleDoitWebhook(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	rawBody, err := io.ReadAll(io.LimitReader(r.Body, 1<<20))
	if err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "body tidak terbaca"})
		return
	}
	sigHeader := r.Header.Get("PayBridge-Signature")
	if !verifyDoitSignature(rawBody, sigHeader, s.cfg.DoitWebhookSecret) {
		writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "signature tidak valid"})
		return
	}

	var event map[string]any
	if err := json.Unmarshal(rawBody, &event); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
		return
	}
	log.Printf("doit.id webhook diterima: event=%v", event["event"])
	// Catatan: saat status terverifikasi 'paid', update subscription_orders + tenants
	// secara idempotent lalu panggil s.sendBrevoEmail(...) tepat satu kali.
	writeJSON(w, http.StatusOK, map[string]bool{"received": true})
}

// sendBrevoEmail mengirim email transaksional lewat Brevo HTTP API (header api-key).
// Dipanggil HANYA ketika pembayaran sudah terverifikasi paid.
func (s *Server) sendBrevoEmail(ctx context.Context, toEmail, toName, subject, htmlContent string) error {
	if s.cfg.BrevoAPIKey == "" {
		return fmt.Errorf("BREVO_API_KEY belum diisi")
	}
	body, err := json.Marshal(map[string]any{
		"sender":      map[string]string{"name": s.cfg.BrevoSenderName, "email": s.cfg.BrevoSenderEmail},
		"to":          []map[string]string{{"email": toEmail, "name": toName}},
		"subject":     subject,
		"htmlContent": htmlContent,
	})
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, s.cfg.BrevoBaseURL+"/smtp/email", bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("api-key", s.cfg.BrevoAPIKey)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json")

	client := &http.Client{Timeout: 10 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("brevo API status %d", resp.StatusCode)
	}
	return nil
}

func (s *Server) handleSyncPush(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	rawKey := r.Header.Get("x-store-key")
	oc, err := s.resolveStoreKey(r.Context(), rawKey)
	if err != nil {
		writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "store_key tidak valid"})
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":        true,
		"tenant_id": oc.TenantID,
		"outlet_id": oc.OutletID,
		"status":    "ready_for_batch_upsert",
	})
}

func (s *Server) handleSyncPull(w http.ResponseWriter, r *http.Request) {
	rawKey := r.Header.Get("x-store-key")
	oc, err := s.resolveStoreKey(r.Context(), rawKey)
	if err != nil {
		writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "store_key tidak valid"})
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"tenant_id": oc.TenantID,
		"outlet_id": oc.OutletID,
		"since":     r.URL.Query().Get("since"),
		"services":  []any{},
		"vouchers":  []any{},
	})
}

func main() {
	cfg := loadConfig()
	ctx := context.Background()

	var pool *pgxpool.Pool
	if cfg.DatabaseURL != "" {
		var err error
		pool, err = pgxpool.New(ctx, cfg.DatabaseURL)
		if err != nil {
			log.Fatalf("gagal koneksi PostgreSQL: %v", err)
		}
		defer pool.Close()
	}

	srv := &Server{cfg: cfg, db: pool}
	mux := http.NewServeMux()
	mux.HandleFunc("/robots.txt", srv.handleRobots)
	mux.HandleFunc("/sitemap.xml", srv.handleSitemap)
	mux.HandleFunc("/health", srv.handleHealth)
	mux.HandleFunc("/api/v1/tracking/", srv.handleTracking)
	mux.HandleFunc("/api/v1/sync/whoami", srv.handleWhoAmI)
	mux.HandleFunc("/api/v1/sync/push", srv.handleSyncPush)
	mux.HandleFunc("/api/v1/sync/pull", srv.handleSyncPull)
	mux.HandleFunc("/api/v1/sync/restore", srv.handleSyncPull)
	mux.HandleFunc("/api/v1/webhooks/doit", srv.handleDoitWebhook)

	httpServer := &http.Server{
		Addr:              ":" + cfg.Port,
		Handler:           mux,
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       15 * time.Second,
		WriteTimeout:      15 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	go func() {
		log.Printf("Simpun Laundry Go API aktif di :%s (domain=%s)", cfg.Port, cfg.AppDomain)
		if err := httpServer.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			log.Fatalf("server error: %v", err)
		}
	}()

	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGINT, syscall.SIGTERM)
	<-stop

	shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_ = httpServer.Shutdown(shutdownCtx)
}
