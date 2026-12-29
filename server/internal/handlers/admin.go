package handlers

import (
	"fmt"
	"net/http"
	"strings"
	"time"
)

func (s *Server) HandleAdminOverview(w http.ResponseWriter, r *http.Request) {
	if s.RequireRole(w, r, "super_admin") == nil {
		return
	}
	ctx := r.Context()
	var totalTenants, proActive, totalOutlets, expiringSoon int
	_ = s.DB.QueryRow(ctx, `SELECT COUNT(*) FROM tenants`).Scan(&totalTenants)
	_ = s.DB.QueryRow(ctx, `SELECT COUNT(*) FROM tenants WHERE plan = 'pro' AND subscription_status = 'active'`).Scan(&proActive)
	_ = s.DB.QueryRow(ctx, `SELECT COUNT(*) FROM outlets WHERE is_active = TRUE`).Scan(&totalOutlets)
	_ = s.DB.QueryRow(ctx, `SELECT COUNT(*) FROM tenants WHERE plan = 'pro' AND expires_at BETWEEN NOW() AND NOW() + INTERVAL '7 days'`).Scan(&expiringSoon)

	WriteJSON(w, http.StatusOK, map[string]any{
		"total_tenants": totalTenants,
		"pro_active":    proActive,
		"total_outlets": totalOutlets,
		"expiring_soon": expiringSoon,
	})
}

func (s *Server) HandleAdminRevenue(w http.ResponseWriter, r *http.Request) {
	if s.RequireRole(w, r, "super_admin") == nil {
		return
	}
	ctx := r.Context()
	var totalPaid, thisMonth, pendingCount int
	_ = s.DB.QueryRow(ctx, `SELECT COALESCE(SUM(amount),0) FROM subscription_orders WHERE status = 'paid'`).Scan(&totalPaid)
	_ = s.DB.QueryRow(ctx, `SELECT COALESCE(SUM(amount),0) FROM subscription_orders WHERE status = 'paid' AND paid_at >= DATE_TRUNC('month', NOW())`).Scan(&thisMonth)
	_ = s.DB.QueryRow(ctx, `SELECT COUNT(*) FROM subscription_orders WHERE status = 'pending'`).Scan(&pendingCount)
	WriteJSON(w, http.StatusOK, map[string]any{
		"total_revenue":      totalPaid,
		"this_month_revenue": thisMonth,
		"pending_invoices":   pendingCount,
	})
}

func (s *Server) HandleAdminTenants(w http.ResponseWriter, r *http.Request) {
	if s.RequireRole(w, r, "super_admin") == nil {
		return
	}
	switch r.Method {
	case http.MethodGet:
		rows, err := s.DB.Query(r.Context(), `
			SELECT id, name, owner_name, owner_email, COALESCE(owner_phone,''), plan, max_outlets, subscription_status, expires_at, created_at
			FROM tenants ORDER BY created_at DESC LIMIT 200
		`)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca tenants"})
			return
		}
		defer rows.Close()
		list := make([]map[string]any, 0)
		for rows.Next() {
			var id int64
			var name, oname, email, phone, plan, status string
			var maxO int
			var exp *time.Time
			var cAt time.Time
			if rows.Scan(&id, &name, &oname, &email, &phone, &plan, &maxO, &status, &exp, &cAt) == nil {
				list = append(list, map[string]any{
					"id": id, "name": name, "owner_name": oname, "owner_email": email, "owner_phone": phone,
					"plan": plan, "max_outlets": maxO, "subscription_status": status, "expires_at": exp, "created_at": cAt,
				})
			}
		}
		WriteJSON(w, http.StatusOK, map[string]any{"tenants": list})

	case http.MethodPatch:
		var req struct {
			TenantID           int64  `json:"tenant_id"`
			Plan               string `json:"plan"`
			MaxOutlets         int    `json:"max_outlets"`
			SubscriptionStatus string `json:"subscription_status"`
			ExtendDays         int    `json:"extend_days"`
		}
		if err := ReadJSON(r, &req, 1<<20); err != nil || req.TenantID <= 0 {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "tenant_id wajib diisi"})
			return
		}
		if req.ExtendDays > 0 {
			_, _ = s.DB.Exec(r.Context(), `
				UPDATE tenants SET expires_at = GREATEST(COALESCE(expires_at, NOW()), NOW()) + ($1 || ' days')::INTERVAL, updated_at = NOW()
				WHERE id = $2
			`, fmt.Sprintf("%d", req.ExtendDays), req.TenantID)
		}
		if req.Plan != "" || req.SubscriptionStatus != "" || req.MaxOutlets > 0 {
			_, _ = s.DB.Exec(r.Context(), `
				UPDATE tenants SET
					plan = COALESCE(NULLIF($1,''), plan),
					subscription_status = COALESCE(NULLIF($2,''), subscription_status),
					max_outlets = CASE WHEN $3 > 0 THEN $3 ELSE max_outlets END,
					updated_at = NOW()
				WHERE id = $4
			`, req.Plan, req.SubscriptionStatus, req.MaxOutlets, req.TenantID)
		}
		WriteJSON(w, http.StatusOK, map[string]bool{"ok": true})

	default:
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
	}
}

func (s *Server) HandleAdminPurchases(w http.ResponseWriter, r *http.Request) {
	if s.RequireRole(w, r, "super_admin") == nil {
		return
	}
	rows, err := s.DB.Query(r.Context(), `
		SELECT so.id, so.invoice_no, t.name, so.plan_code, so.billing_cycle, so.amount, so.method, so.status, so.created_at, so.paid_at, so.email_sent_at
		FROM subscription_orders so
		JOIN tenants t ON t.id = so.tenant_id
		ORDER BY so.created_at DESC LIMIT 200
	`)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca daftar pembelian"})
		return
	}
	defer rows.Close()
	list := make([]map[string]any, 0)
	for rows.Next() {
		var id int64
		var inv, tname, plan, cycle, method, status string
		var amt int
		var cAt time.Time
		var pAt, eAt *time.Time
		if rows.Scan(&id, &inv, &tname, &plan, &cycle, &amt, &method, &status, &cAt, &pAt, &eAt) == nil {
			list = append(list, map[string]any{
				"id": id, "invoice_no": inv, "tenant_name": tname, "plan_code": plan,
				"billing_cycle": cycle, "amount": amt, "method": method, "status": status,
				"created_at": cAt, "paid_at": pAt, "email_sent_at": eAt,
			})
		}
	}
	WriteJSON(w, http.StatusOK, map[string]any{"purchases": list})
}

func (s *Server) HandleAdminConfirmPurchase(w http.ResponseWriter, r *http.Request) {
	if s.RequireRole(w, r, "super_admin") == nil {
		return
	}
	if r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	inv := strings.TrimPrefix(r.URL.Path, "/api/v1/admin/purchases/")
	inv = strings.TrimSuffix(inv, "/confirm")
	inv = strings.TrimSpace(inv)
	if inv == "" {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "invoice_no wajib diisi"})
		return
	}
	if err := s.ActivateSubscriptionPaid(r.Context(), inv); err != nil {
		WriteJSON(w, http.StatusNotFound, map[string]string{"error": "invoice tidak ditemukan atau gagal diproses"})
		return
	}
	WriteJSON(w, http.StatusOK, map[string]any{"ok": true, "invoice_no": inv})
}

func (s *Server) HandleAdminPlans(w http.ResponseWriter, r *http.Request) {
	if s.RequireRole(w, r, "super_admin") == nil {
		return
	}
	switch r.Method {
	case http.MethodGet:
		rows, err := s.DB.Query(r.Context(), `SELECT code, name, monthly_price, yearly_price, max_outlets, is_active FROM plans ORDER BY monthly_price ASC`)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca paket"})
			return
		}
		defer rows.Close()
		plans := make([]map[string]any, 0)
		for rows.Next() {
			var code, name string
			var mp, yp, mo int
			var active bool
			if rows.Scan(&code, &name, &mp, &yp, &mo, &active) == nil {
				plans = append(plans, map[string]any{
					"code": code, "name": name, "monthly_price": mp, "yearly_price": yp, "max_outlets": mo, "is_active": active,
				})
			}
		}
		WriteJSON(w, http.StatusOK, map[string]any{"plans": plans})
	case http.MethodPut:
		var req struct {
			Code         string `json:"code"`
			Name         string `json:"name"`
			MonthlyPrice int    `json:"monthly_price"`
			YearlyPrice  int    `json:"yearly_price"`
			MaxOutlets   int    `json:"max_outlets"`
			IsActive     bool   `json:"is_active"`
		}
		if err := ReadJSON(r, &req, 1<<20); err != nil || req.Code == "" {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "code paket wajib diisi"})
			return
		}
		_, err := s.DB.Exec(r.Context(), `
			INSERT INTO plans (code, name, monthly_price, yearly_price, max_outlets, is_active, updated_at)
			VALUES ($1,$2,$3,$4,$5,$6,NOW())
			ON CONFLICT (code) DO UPDATE SET
				name = EXCLUDED.name, monthly_price = EXCLUDED.monthly_price,
				yearly_price = EXCLUDED.yearly_price, max_outlets = EXCLUDED.max_outlets,
				is_active = EXCLUDED.is_active, updated_at = NOW()
		`, req.Code, req.Name, req.MonthlyPrice, req.YearlyPrice, req.MaxOutlets, req.IsActive)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal menyimpan paket"})
			return
		}
		WriteJSON(w, http.StatusOK, map[string]bool{"ok": true})
	default:
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
	}
}

func (s *Server) HandleAdminSettingsGateway(w http.ResponseWriter, r *http.Request) {
	if s.RequireRole(w, r, "super_admin") == nil {
		return
	}
	switch r.Method {
	case http.MethodGet:
		WriteJSON(w, http.StatusOK, map[string]any{
			"doit_base_url":      s.GetSetting(r.Context(), "doit_base_url", s.Cfg.DoitBaseURL),
			"has_api_key":        s.GetSetting(r.Context(), "doit_api_key", s.Cfg.DoitAPIKey) != "",
			"has_webhook_secret": s.GetSetting(r.Context(), "doit_webhook_secret", s.Cfg.DoitWebhookSecret) != "",
		})
	case http.MethodPut:
		var req map[string]string
		if err := ReadJSON(r, &req, 1<<20); err != nil {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
			return
		}
		for _, k := range []string{"doit_base_url", "doit_api_key", "doit_webhook_secret"} {
			if v := strings.TrimSpace(req[k]); v != "" {
				_, _ = s.DB.Exec(r.Context(), `
					INSERT INTO platform_settings (key, value, updated_at) VALUES ($1,$2,NOW())
					ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = NOW()
				`, k, v)
			}
		}
		WriteJSON(w, http.StatusOK, map[string]bool{"ok": true})
	default:
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
	}
}

func (s *Server) HandleAdminSettingsEmail(w http.ResponseWriter, r *http.Request) {
	if s.RequireRole(w, r, "super_admin") == nil {
		return
	}
	switch r.Method {
	case http.MethodGet:
		WriteJSON(w, http.StatusOK, map[string]any{
			"brevo_base_url":     s.GetSetting(r.Context(), "brevo_base_url", s.Cfg.BrevoBaseURL),
			"brevo_sender_email": s.GetSetting(r.Context(), "brevo_sender_email", s.Cfg.BrevoSenderEmail),
			"brevo_sender_name":  s.GetSetting(r.Context(), "brevo_sender_name", s.Cfg.BrevoSenderName),
			"apk_download_url":   s.GetSetting(r.Context(), "apk_download_url", s.Cfg.APKDownloadURL),
			"has_api_key":        s.GetSetting(r.Context(), "brevo_api_key", s.Cfg.BrevoAPIKey) != "",
		})
	case http.MethodPut:
		var req map[string]string
		if err := ReadJSON(r, &req, 1<<20); err != nil {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
			return
		}
		for _, k := range []string{"brevo_base_url", "brevo_api_key", "brevo_sender_email", "brevo_sender_name", "apk_download_url"} {
			if v := strings.TrimSpace(req[k]); v != "" {
				_, _ = s.DB.Exec(r.Context(), `
					INSERT INTO platform_settings (key, value, updated_at) VALUES ($1,$2,NOW())
					ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = NOW()
				`, k, v)
			}
		}
		WriteJSON(w, http.StatusOK, map[string]bool{"ok": true})
	default:
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
	}
}
