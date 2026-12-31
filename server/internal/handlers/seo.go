package handlers

import (
	"context"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"
)

func (s *Server) HandleRobots(w http.ResponseWriter, r *http.Request) {
	domain := s.ActiveDomain(r)
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	fmt.Fprintf(w, "User-agent: *\nAllow: /\n\nSitemap: https://%s/sitemap.xml\n", domain)
}

func (s *Server) HandleSitemap(w http.ResponseWriter, r *http.Request) {
	domain := s.ActiveDomain(r)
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

func (s *Server) HandleHealth(w http.ResponseWriter, r *http.Request) {
	dbStatus := "disabled"
	if s.DB != nil {
		ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
		defer cancel()
		if err := s.DB.Ping(ctx); err != nil {
			WriteJSON(w, http.StatusServiceUnavailable, map[string]any{"ok": false, "db": "error"})
			return
		}
		dbStatus = "ok"
	}
	WriteJSON(w, http.StatusOK, map[string]any{
		"ok":     true,
		"db":     dbStatus,
		"domain": s.ActiveDomain(r),
	})
}

// HandleAppVersion returns the latest APK version info for in-app update notifications.
func (s *Server) HandleAppVersion(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	buildNum, _ := strconv.Atoi(s.GetSetting(ctx, "app_build_number", "1"))
	if buildNum < 1 {
		buildNum = 1
	}
	force := s.GetSetting(ctx, "app_force_update", "false") == "true"
	WriteJSON(w, http.StatusOK, map[string]any{
		"latest_version": s.GetSetting(ctx, "app_latest_version", "1.0.0"),
		"build_number":   buildNum,
		"download_url":   s.GetSetting(ctx, "apk_download_url", s.Cfg.APKDownloadURL),
		"changelog":      s.GetSetting(ctx, "app_changelog", ""),
		"force_update":   force,
		"web_version":    s.GetSetting(ctx, "web_version", "1.0.0"),
		"web_changelog":  s.GetSetting(ctx, "web_changelog", ""),
	})
}

// HandlePublicPlans returns active subscription plans for Landing Page & Owner Dashboard pricing.
func (s *Server) HandlePublicPlans(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	if s.DB == nil {
		WriteJSON(w, http.StatusOK, map[string]any{
			"plans": []map[string]any{
				{"code": "free", "name": "Free (Offline)", "monthly_price": 0, "yearly_price": 0, "max_outlets": 1},
				{"code": "pro", "name": "Pro (Cloud & Multi-Cabang)", "monthly_price": 89000, "yearly_price": 979000, "max_outlets": 5},
			},
			"doit_enabled":     false,
			"manual_bank_info": "",
			"admin_whatsapp":   "6285248481527",
		})
		return
	}
	rows, err := s.DB.Query(r.Context(), `
		SELECT code, name, monthly_price, yearly_price, max_outlets
		FROM plans
		WHERE is_active = TRUE
		ORDER BY monthly_price ASC, code ASC
	`)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca daftar paket"})
		return
	}
	defer rows.Close()
	plans := make([]map[string]any, 0)
	for rows.Next() {
		var code, name string
		var monthlyPrice, yearlyPrice, maxOutlets int
		if rows.Scan(&code, &name, &monthlyPrice, &yearlyPrice, &maxOutlets) == nil {
			plans = append(plans, map[string]any{
				"code":          code,
				"name":          name,
				"monthly_price": monthlyPrice,
				"yearly_price":  yearlyPrice,
				"max_outlets":   maxOutlets,
			})
		}
	}
	WriteJSON(w, http.StatusOK, map[string]any{
		"plans":            plans,
		"doit_enabled":     s.GetSetting(r.Context(), "doit_api_key", s.Cfg.DoitAPIKey) != "",
		"manual_bank_info": s.GetSetting(r.Context(), "manual_bank_info", ""),
		"admin_whatsapp":   s.GetSetting(r.Context(), "admin_whatsapp", "6285248481527"),
	})
}

// HandleTracking mengembalikan 1 status order publik berdasarkan tracking_token acak.
func (s *Server) HandleTracking(w http.ResponseWriter, r *http.Request) {
	token := strings.TrimSpace(strings.TrimPrefix(r.URL.Path, "/api/v1/tracking/"))
	if len(token) < 8 || s.DB == nil {
		WriteJSON(w, http.StatusNotFound, map[string]string{"error": "order tidak ditemukan"})
		return
	}

	var invoiceNo, customerName, status, rackLocation, tenantName, outletName, outletAddress, outletPhone, promoText, logoURL string
	var deliveryFee, discount, totalPrice, paid int
	var dueDate, updatedAt *time.Time

	err := s.DB.QueryRow(r.Context(), `
		SELECT ord.invoice_no, ord.customer_name, ord.status, COALESCE(ord.rack_location, ''),
		       ord.delivery_fee, ord.discount, ord.total_price, ord.paid, ord.due_date, ord.updated_at,
		       t.name, o.name, COALESCE(o.address, ''), COALESCE(o.phone, ''),
		       COALESCE(t.tracking_promo_text, ''), COALESCE(t.branding_logo_url, '')
		FROM orders ord
		JOIN outlets o ON o.id = ord.outlet_id
		JOIN tenants t ON t.id = ord.tenant_id
		WHERE ord.tracking_token = $1
		  AND ord.deleted_at IS NULL
		  AND o.is_active = TRUE
		  AND t.plan = 'pro'
		  AND t.subscription_status <> 'suspended'
		  AND (t.expires_at IS NULL OR t.expires_at > NOW())
	`, token).Scan(
		&invoiceNo, &customerName, &status, &rackLocation,
		&deliveryFee, &discount, &totalPrice, &paid, &dueDate, &updatedAt,
		&tenantName, &outletName, &outletAddress, &outletPhone,
		&promoText, &logoURL,
	)
	if err != nil {
		WriteJSON(w, http.StatusNotFound, map[string]string{"error": "order tidak ditemukan"})
		return
	}

	WriteJSON(w, http.StatusOK, map[string]any{
		"invoice_no":     invoiceNo,
		"customer_name":  maskPublicCustomerName(customerName),
		"status":         status,
		"rack_location":  rackLocation,
		"delivery_fee":   deliveryFee,
		"discount":       discount,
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

// maskPublicCustomerName menampilkan nama depan + inisial belakang (mis. "Budi Santoso" -> "Budi S.")
// agar privasi pelanggan terjaga di halaman tracking publik sesuai Kebijakan Privasi.
func maskPublicCustomerName(fullName string) string {
	parts := strings.Fields(strings.TrimSpace(fullName))
	if len(parts) == 0 {
		return "-"
	}
	if len(parts) == 1 {
		return parts[0]
	}
	second := []rune(parts[1])
	if len(second) == 0 {
		return parts[0]
	}
	return fmt.Sprintf("%s %s.", parts[0], strings.ToUpper(string(second[0])))
}
