package handlers

import (
	"context"
	"fmt"
	"html"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"simpun-laundry-api/internal/auth"
)

var validCashierUsernameRe = regexp.MustCompile(`^[a-z0-9_]{3,20}$`)

func (s *Server) HandleOwnerRegister(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	var req struct {
		BusinessName string `json:"business_name"`
		OwnerName    string `json:"owner_name"`
		Email        string `json:"email"`
		Phone        string `json:"phone"`
		Password     string `json:"password"`
		Plan         string `json:"plan"` // 'free' | 'pro'
	}
	if err := ReadJSON(r, &req, 1<<20); err != nil {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
		return
	}
	req.BusinessName = strings.TrimSpace(req.BusinessName)
	req.OwnerName = strings.TrimSpace(req.OwnerName)
	req.Phone = strings.TrimSpace(req.Phone)
	req.Email = strings.ToLower(strings.TrimSpace(req.Email))
	req.Plan = strings.ToLower(strings.TrimSpace(req.Plan))
	if req.BusinessName == "" || req.OwnerName == "" || req.Email == "" || len(req.Password) < 6 || len(req.Password) > 128 {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "nama usaha, nama owner, email, dan password (6-128 karakter) wajib diisi"})
		return
	}

	passHash, err := auth.HashPassword(req.Password)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal hash password"})
		return
	}
	storeKey, err := auth.GenerateStoreKey()
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membuat store_key"})
		return
	}
	subStatus := "active"
	if req.Plan == "pro" {
		subStatus = "pending_payment"
	}

	ctx := r.Context()
	tx, err := s.DB.BeginTx(ctx, pgx.TxOptions{})
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal memulai transaksi"})
		return
	}
	defer func() { _ = tx.Rollback(ctx) }()

	var tenantID, userID, outletID int64
	err = tx.QueryRow(ctx, `
		INSERT INTO tenants (name, owner_name, owner_email, owner_phone, plan, max_outlets, subscription_status)
		VALUES ($1,$2,$3,$4,'free',1,$5)
		RETURNING id
	`, req.BusinessName, req.OwnerName, req.Email, req.Phone, subStatus).Scan(&tenantID)
	if err != nil {
		WriteJSON(w, http.StatusConflict, map[string]string{"error": "email sudah terdaftar"})
		return
	}

	err = tx.QueryRow(ctx, `
		INSERT INTO owner_users (tenant_id, name, email, password_hash, role)
		VALUES ($1,$2,$3,$4,'owner')
		RETURNING id
	`, tenantID, req.OwnerName, req.Email, passHash).Scan(&userID)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membuat akun owner"})
		return
	}

	err = tx.QueryRow(ctx, `
		INSERT INTO outlets (tenant_id, code, name, phone, store_key_hash, store_key_plain, must_change_password)
		VALUES ($1,'MAIN','Cabang Utama',$2,$3,$4,TRUE)
		RETURNING id
	`, tenantID, req.Phone, auth.SHA256Hex(storeKey), storeKey).Scan(&outletID)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membuat cabang utama"})
		return
	}

	if err := tx.Commit(ctx); err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal simpan pendaftaran"})
		return
	}

	// Kirim email aktivasi khusus paket Free langsung saat pendaftaran web selesai.
	// Untuk paket Pro, email dikirim HANYA setelah pembayaran terverifikasi paid.
	if req.Plan != "pro" {
		domain := s.ActiveDomain(r)
		apkURL := s.GetSetting(ctx, "apk_download_url", s.Cfg.APKDownloadURL)
		go func(toEmail, toName, biz, sk string, tid, oid int64) {
			htmlBody := fmt.Sprintf(`
				<h2>Selamat Datang di Simpun (Paket Free)</h2>
				<p>Halo <b>%s</b>, akun Simpun untuk <b>%s</b> berhasil dibuat (Paket <b>Free — 100%% Offline</b>).</p>
				<ul>
					<li>Tenant ID: <b>%d</b> | Outlet ID (Cabang Utama): <b>%d</b></li>
					<li>Dashboard Owner: <a href="https://cabang.%s/login.html">https://cabang.%s/login.html</a> (login memakai email <b>%s</b> &amp; password yang Anda buat saat mendaftar)</li>
					<li>Store Key Cabang Utama: <code>%s</code></li>
					<li>Link Download APK: <a href="%s">%s</a></li>
				</ul>
				<p>Saat pertama kali membuka aplikasi HP, masukkan <b>Store Key</b> di atas pada layar onboarding lalu <b>buat sendiri Username &amp; Password Owner</b> untuk HP tersebut (tanpa password default). Nama Usaha, No. HP, Nama Owner, dan status paket (Free) otomatis terhubung.</p>
				<p>Seluruh fitur kasir offline dapat langsung digunakan gratis selamanya. Fitur cloud &amp; multi-cabang (Link Tracking, Form Jemput, Branding, Voucher Lintas Cabang, dan Tambah Cabang) akan aktif otomatis setelah Anda upgrade ke paket <b>Pro</b> melalui Dashboard Owner.</p>
			`, html.EscapeString(toName), html.EscapeString(biz), tid, oid, domain, domain, html.EscapeString(toEmail), sk, html.EscapeString(apkURL), html.EscapeString(apkURL))
			_ = s.SendBrevoEmail(context.Background(), toEmail, toName, "Selamat Datang di Simpun — Aktivasi Paket Free", htmlBody)
		}(req.Email, req.OwnerName, req.BusinessName, storeKey, tenantID, outletID)
	}

	token, err := auth.SignJWT(auth.Claims{
		UserID: userID, TenantID: tenantID, Email: req.Email, Role: "owner",
		Exp: time.Now().Add(7 * 24 * time.Hour).Unix(),
	}, s.Cfg.JWTSecret)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membuat token login: " + err.Error()})
		return
	}

	domain := s.ActiveDomain(r)
	apkURL := s.GetSetting(ctx, "apk_download_url", s.Cfg.APKDownloadURL)
	WriteJSON(w, http.StatusCreated, map[string]any{
		"token":             token,
		"tenant_id":         tenantID,
		"outlet_id":         outletID,
		"store_key":         storeKey,
		"plan":              "free",
		"business_name":     req.BusinessName,
		"owner_name":        req.OwnerName,
		"owner_email":       req.Email,
		"owner_phone":       req.Phone,
		"apk_download_url":  apkURL,
		"dashboard_url":     fmt.Sprintf("https://cabang.%s/login.html", domain),
		"pickup_all_url":    fmt.Sprintf("https://track.%s/jemput/?tenant=%d", domain, tenantID),
		"pickup_outlet_url": fmt.Sprintf("https://track.%s/jemput/?tenant=%d&outlet=%d", domain, tenantID, outletID),
	})
}

func (s *Server) HandleOwnerLogin(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	var req struct {
		Email    string `json:"email"`
		Password string `json:"password"`
	}
	if err := ReadJSON(r, &req, 1<<20); err != nil {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
		return
	}
	if len(req.Password) == 0 || len(req.Password) > 128 {
		WriteJSON(w, http.StatusUnauthorized, map[string]string{"error": "email atau password salah"})
		return
	}
	email := strings.ToLower(strings.TrimSpace(req.Email))
	var userID, tenantID int64
	var name, passHash, role, subStatus string
	var active bool
	err := s.DB.QueryRow(r.Context(), `
		SELECT u.id, u.tenant_id, u.name, u.password_hash, u.role, u.is_active, COALESCE(t.subscription_status, 'active')
		FROM owner_users u
		JOIN tenants t ON t.id = u.tenant_id
		WHERE u.email = $1
	`, email).Scan(&userID, &tenantID, &name, &passHash, &role, &active, &subStatus)
	if err != nil || !active || !auth.VerifyPassword(req.Password, passHash) {
		WriteJSON(w, http.StatusUnauthorized, map[string]string{"error": "email atau password salah"})
		return
	}
	if role != "super_admin" && subStatus == "suspended" {
		WriteJSON(w, http.StatusForbidden, map[string]string{"error": "akun usaha Anda sedang ditangguhkan (suspended). Silakan hubungi Admin Simpun."})
		return
	}

	token, err := auth.SignJWT(auth.Claims{
		UserID: userID, TenantID: tenantID, Email: email, Role: role,
		Exp: time.Now().Add(7 * 24 * time.Hour).Unix(),
	}, s.Cfg.JWTSecret)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	WriteJSON(w, http.StatusOK, map[string]any{
		"token":     token,
		"user":      map[string]any{"id": userID, "tenant_id": tenantID, "name": name, "email": email, "role": role},
	})
}

func (s *Server) HandleOwnerForgotPassword(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	var req struct {
		Email string `json:"email"`
	}
	if err := ReadJSON(r, &req, 1<<20); err != nil {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
		return
	}
	email := strings.ToLower(strings.TrimSpace(req.Email))
	var userID int64
	var name string
	if err := s.DB.QueryRow(r.Context(), `SELECT id, name FROM owner_users WHERE email = $1 AND is_active = TRUE`, email).Scan(&userID, &name); err == nil {
		rawToken, _ := auth.RandomHex(24)
		_, _ = s.DB.Exec(r.Context(), `
			INSERT INTO password_reset_tokens (token_hash, owner_user_id, expires_at)
			VALUES ($1,$2,$3)
		`, auth.SHA256Hex(rawToken), userID, time.Now().Add(30*time.Minute))

		resetURL := fmt.Sprintf("https://cabang.%s/login.html?reset_token=%s", s.ActiveDomain(r), rawToken)
		htmlBody := fmt.Sprintf(`<p>Halo <b>%s</b>,</p><p>Klik tautan berikut untuk mereset password Simpun (berlaku 30 menit):</p><p><a href="%s">%s</a></p>`, html.EscapeString(name), resetURL, resetURL)
		_ = s.SendBrevoEmail(r.Context(), email, name, "Reset Password Simpun", htmlBody)
	}
	// Selalu kembalikan sukses agar tidak membocorkan email mana yang terdaftar.
	WriteJSON(w, http.StatusOK, map[string]any{"ok": true, "message": "jika email terdaftar, tautan reset telah dikirim"})
}

func (s *Server) HandleOwnerResetPassword(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	var req struct {
		Token       string `json:"token"`
		NewPassword string `json:"new_password"`
	}
	if err := ReadJSON(r, &req, 1<<20); err != nil || req.Token == "" || len(req.NewPassword) < 6 || len(req.NewPassword) > 128 {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "token dan password baru (6-128 karakter) wajib diisi"})
		return
	}
	passHash, err := auth.HashPassword(req.NewPassword)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal memproses password baru"})
		return
	}
	ctx := r.Context()
	tx, err := s.DB.BeginTx(ctx, pgx.TxOptions{})
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal memulai transaksi"})
		return
	}
	defer func() { _ = tx.Rollback(ctx) }()

	tokenHash := auth.SHA256Hex(req.Token)
	var userID int64
	err = tx.QueryRow(ctx, `
		UPDATE password_reset_tokens
		SET used_at = NOW()
		WHERE token_hash = $1 AND used_at IS NULL AND expires_at > NOW()
		RETURNING owner_user_id
	`, tokenHash).Scan(&userID)
	if err != nil {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "token reset tidak valid atau kedaluwarsa"})
		return
	}
	if _, err := tx.Exec(ctx, `UPDATE owner_users SET password_hash = $1 WHERE id = $2`, passHash, userID); err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal menyimpan password baru"})
		return
	}
	if err := tx.Commit(ctx); err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal menyelesaikan reset password"})
		return
	}
	WriteJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) HandleOwnerSubscribe(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "super_admin")
	if claims == nil {
		return
	}
	if r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	var req struct {
		PlanCode     string `json:"plan_code"`     // 'pro'
		BillingCycle string `json:"billing_cycle"` // 'monthly' | 'yearly'
		Method       string `json:"method"`        // 'doit' | 'manual'
		Rail         string `json:"rail"`          // 'qris' | va
	}
	if err := ReadJSON(r, &req, 1<<20); err != nil {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
		return
	}
	req.PlanCode = strings.ToLower(strings.TrimSpace(req.PlanCode))
	if req.PlanCode == "" {
		req.PlanCode = "pro"
	}
	if req.PlanCode != "pro" {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "paket langganan yang dapat dibayar hanya paket pro"})
		return
	}
	if req.BillingCycle != "yearly" {
		req.BillingCycle = "monthly"
	}
	if req.Method != "manual" {
		req.Method = "doit"
	}

	var regSource string
	_ = s.DB.QueryRow(r.Context(), `SELECT COALESCE(registration_source, 'self') FROM tenants WHERE id = $1`, claims.TenantID).Scan(&regSource)
	if regSource == "admin_bypass" {
		WriteJSON(w, http.StatusForbidden, map[string]string{
			"error": "Perpanjangan akun ini dikelola oleh Admin Simpun. Silakan hubungi admin untuk memperpanjang layanan.",
		})
		return
	}

	var monthly, yearly int
	if err := s.DB.QueryRow(r.Context(), `SELECT monthly_price, yearly_price FROM plans WHERE code = $1 AND is_active = TRUE`, req.PlanCode).Scan(&monthly, &yearly); err != nil {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "paket tidak ditemukan"})
		return
	}
	amount := monthly
	if req.BillingCycle == "yearly" {
		amount = yearly
	}
	if amount <= 0 {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "nominal paket tidak valid"})
		return
	}
	suffix, _ := auth.RandomHex(3)
	invoiceNo := fmt.Sprintf("INV-%s-%s", time.Now().Format("20060102"), strings.ToUpper(suffix))

	var orderID int64
	if err := s.DB.QueryRow(r.Context(), `
		INSERT INTO subscription_orders (invoice_no, tenant_id, plan_code, billing_cycle, amount, method, status)
		VALUES ($1,$2,$3,$4,$5,$6,'pending')
		RETURNING id
	`, invoiceNo, claims.TenantID, req.PlanCode, req.BillingCycle, amount, req.Method).Scan(&orderID); err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membuat invoice"})
		return
	}

	resp := map[string]any{
		"id":            orderID,
		"invoice_no":    invoiceNo,
		"plan_code":     req.PlanCode,
		"billing_cycle": req.BillingCycle,
		"amount":        amount,
		"method":        req.Method,
		"status":        "pending",
	}
	if req.Method == "manual" {
		resp["manual_bank_info"] = s.GetSetting(r.Context(), "manual_bank_info", "")
		resp["admin_whatsapp"] = s.GetSetting(r.Context(), "admin_whatsapp", "6285248481527")
	} else if req.Method == "doit" {
		rail := strings.ToLower(strings.TrimSpace(req.Rail))
		if rail != "va" {
			rail = "qris"
		}
		returnURL := fmt.Sprintf("https://cabang.%s/index.html", s.ActiveDomain(r))
		pay, err := s.CreateDoitPayment(r.Context(), invoiceNo, amount, rail, returnURL)
		if err != nil {
			_, _ = s.DB.Exec(r.Context(), `DELETE FROM subscription_orders WHERE id = $1 AND status = 'pending'`, orderID)
			WriteJSON(w, http.StatusBadGateway, map[string]string{"error": "gagal menghubungi doit.id: " + err.Error()})
			return
		}
		if extID, ok := pay["id"].(string); ok {
			_, _ = s.DB.Exec(r.Context(), `UPDATE subscription_orders SET external_id = $1 WHERE id = $2`, extID, orderID)
		}
		// doit.id mengembalikan hosted_url (bukan checkout_url) sebagai halaman bayar resmi.
		checkoutURL := ""
		for _, k := range []string{"hosted_url", "checkout_url", "payment_url", "url"} {
			if v, ok := pay[k].(string); ok && strings.TrimSpace(v) != "" {
				checkoutURL = strings.TrimSpace(v)
				break
			}
		}
		if checkoutURL == "" {
			if nested, ok := pay["data"].(map[string]any); ok {
				for _, k := range []string{"hosted_url", "checkout_url", "payment_url", "url"} {
					if v, ok := nested[k].(string); ok && strings.TrimSpace(v) != "" {
						checkoutURL = strings.TrimSpace(v)
						break
					}
				}
			}
		}
		if checkoutURL != "" {
			resp["hosted_url"] = checkoutURL
			resp["checkout_url"] = checkoutURL
		}
		resp["rail"] = rail
		if vaNum, ok := pay["va_number"].(string); ok && strings.TrimSpace(vaNum) != "" {
			resp["va_number"] = strings.TrimSpace(vaNum)
		}
		if vaBank, ok := pay["va_bank"].(string); ok && strings.TrimSpace(vaBank) != "" {
			resp["va_bank"] = strings.TrimSpace(vaBank)
		}
		resp["payment"] = pay
	}
	WriteJSON(w, http.StatusCreated, resp)
}

func (s *Server) HandleOwnerSubscription(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "super_admin")
	if claims == nil {
		return
	}
	var bizName, ownerName, ownerEmail, ownerPhone, plan, status, regSource string
	var maxOutlets int
	var expiresAt *time.Time
	err := s.DB.QueryRow(r.Context(), `
		SELECT COALESCE(name,''), COALESCE(owner_name,''), COALESCE(owner_email,''), COALESCE(owner_phone,''),
		       plan, max_outlets, subscription_status, COALESCE(registration_source, 'self'), expires_at
		FROM tenants WHERE id = $1
	`, claims.TenantID).Scan(&bizName, &ownerName, &ownerEmail, &ownerPhone, &plan, &maxOutlets, &status, &regSource, &expiresAt)
	if err != nil {
		WriteJSON(w, http.StatusNotFound, map[string]string{"error": "tenant tidak ditemukan"})
		return
	}
	rows, _ := s.DB.Query(r.Context(), `
		SELECT invoice_no, plan_code, billing_cycle, amount, method, status, created_at, paid_at
		FROM subscription_orders WHERE tenant_id = $1 ORDER BY created_at DESC LIMIT 20
	`, claims.TenantID)
	history := make([]map[string]any, 0)
	if rows != nil {
		defer rows.Close()
		for rows.Next() {
			var inv, pc, bc, method, st string
			var amt int
			var cAt time.Time
			var pAt *time.Time
			if rows.Scan(&inv, &pc, &bc, &amt, &method, &st, &cAt, &pAt) == nil {
				history = append(history, map[string]any{
					"invoice_no": inv, "plan_code": pc, "billing_cycle": bc,
					"amount": amt, "method": method, "status": st, "created_at": cAt, "paid_at": pAt,
				})
			}
		}
	}
	// Samakan status efektif dengan ResolveStoreKey & isTenantProActive saat masa aktif Pro lewat.
	if plan == "pro" && expiresAt != nil && time.Now().After(*expiresAt) {
		plan = "free"
		if status == "active" {
			status = "expired"
		}
	}
	WriteJSON(w, http.StatusOK, map[string]any{
		"tenant_id":           claims.TenantID,
		"business_name":       bizName,
		"owner_name":          ownerName,
		"owner_email":         ownerEmail,
		"owner_phone":         ownerPhone,
		"plan":                plan,
		"max_outlets":         maxOutlets,
		"subscription_status": status,
		"registration_source": regSource,
		"expires_at":          expiresAt,
		"manual_bank_info":    s.GetSetting(r.Context(), "manual_bank_info", ""),
		"admin_whatsapp":      s.GetSetting(r.Context(), "admin_whatsapp", "6285248481527"),
		"doit_enabled":        s.GetSetting(r.Context(), "doit_api_key", s.Cfg.DoitAPIKey) != "",
		"invoices":            history,
	})
}

// HandleOwnerCheckPayment checks a pending doit.id invoice directly against doit.id
// and automatically activates Pro if paid or marks expired if kedaluwarsa.
func (s *Server) HandleOwnerCheckPayment(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "super_admin")
	if claims == nil {
		return
	}
	if r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	var req struct {
		InvoiceNo string `json:"invoice_no"`
	}
	if err := ReadJSON(r, &req, 1<<16); err != nil {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
		return
	}
	invoiceNo := strings.TrimSpace(req.InvoiceNo)
	if invoiceNo == "" {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "invoice_no wajib diisi"})
		return
	}

	ctx := r.Context()
	var method, status, externalID string
	var amount int
	err := s.DB.QueryRow(ctx, `
		SELECT method, status, amount, COALESCE(external_id, '')
		FROM subscription_orders
		WHERE invoice_no = $1 AND tenant_id = $2
	`, invoiceNo, claims.TenantID).Scan(&method, &status, &amount, &externalID)
	if err != nil {
		WriteJSON(w, http.StatusNotFound, map[string]string{"error": "invoice tidak ditemukan"})
		return
	}
	if status == "paid" {
		WriteJSON(w, http.StatusOK, map[string]any{
			"ok":           true,
			"invoice_no":   invoiceNo,
			"status":       "paid",
			"already_paid": true,
			"message":      "Invoice ini sudah berstatus Lunas dan paket Pro telah aktif.",
		})
		return
	}
	if method != "doit" {
		WriteJSON(w, http.StatusBadRequest, map[string]string{
			"error": "Hanya tagihan pembayaran otomatis (doit.id) yang bisa dicek otomatis. Untuk Transfer Manual, silakan konfirmasi ke Admin via WhatsApp.",
		})
		return
	}
	if status == "expired" {
		WriteJSON(w, http.StatusOK, map[string]any{
			"ok":         true,
			"invoice_no": invoiceNo,
			"status":     "expired",
			"message":    "Invoice ini sudah kedaluwarsa atau dibatalkan.",
		})
		return
	}

	pay, err := s.CheckDoitPayment(ctx, externalID, invoiceNo)
	if err != nil {
		WriteJSON(w, http.StatusBadGateway, map[string]string{"error": "gagal mengecek status ke doit.id: " + err.Error()})
		return
	}
	if foundID := extractDoitField(pay, "id"); externalID == "" && foundID != "" {
		_, _ = s.DB.Exec(ctx, `UPDATE subscription_orders SET external_id = $1 WHERE invoice_no = $2 AND tenant_id = $3 AND (external_id IS NULL OR external_id = '')`, foundID, invoiceNo, claims.TenantID)
	}
	if ref := extractDoitField(pay, "reference"); ref != "" && ref != invoiceNo {
		WriteJSON(w, http.StatusConflict, map[string]string{"error": "referensi pembayaran dari doit.id tidak cocok dengan invoice ini"})
		return
	}
	if remoteAmt := extractDoitAmount(pay); remoteAmt > 0 && amount > 0 && remoteAmt != amount {
		WriteJSON(w, http.StatusConflict, map[string]string{"error": "nominal pembayaran dari doit.id tidak sesuai dengan tagihan"})
		return
	}

	remoteStatus := strings.ToLower(extractDoitField(pay, "status"))
	switch remoteStatus {
	case "paid":
		if err := s.ActivateSubscriptionPaid(ctx, invoiceNo); err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "pembayaran terdeteksi lunas, tetapi gagal mengaktifkan paket: " + err.Error()})
			return
		}
		WriteJSON(w, http.StatusOK, map[string]any{
			"ok":         true,
			"invoice_no": invoiceNo,
			"status":     "paid",
			"message":    "Pembayaran LUNAS terverifikasi! Paket Pro sudah aktif otomatis.",
		})
	case "expired":
		_, _ = s.DB.Exec(ctx, `
			UPDATE subscription_orders SET status = 'expired'
			WHERE invoice_no = $1 AND tenant_id = $2 AND status = 'pending'
		`, invoiceNo, claims.TenantID)
		_, _ = s.DB.Exec(ctx, `
			UPDATE tenants SET subscription_status = 'active', updated_at = NOW()
			WHERE id = $1 AND plan = 'free' AND subscription_status = 'pending_payment'
			  AND NOT EXISTS (SELECT 1 FROM subscription_orders WHERE tenant_id = $1 AND status = 'pending')
		`, claims.TenantID)
		WriteJSON(w, http.StatusOK, map[string]any{
			"ok":         true,
			"invoice_no": invoiceNo,
			"status":     "expired",
			"message":    "Tagihan ini sudah kedaluwarsa di doit.id. Silakan buat tagihan baru jika ingin melanjutkan.",
		})
	default:
		if remoteStatus == "" {
			remoteStatus = "pending"
		}
		WriteJSON(w, http.StatusOK, map[string]any{
			"ok":         true,
			"invoice_no": invoiceNo,
			"status":     remoteStatus,
			"message":    "Pembayaran belum diterima di doit.id (masih menunggu). Jika Anda baru saja membayar, tunggu sebentar lalu cek kembali.",
		})
	}
}

func (s *Server) isTenantProActive(ctx context.Context, tenantID int64) bool {
	if s.DB == nil || tenantID <= 0 {
		return false
	}
	var active bool
	err := s.DB.QueryRow(ctx, `
		SELECT (
			plan = 'pro'
			AND subscription_status <> 'suspended'
			AND (expires_at IS NULL OR expires_at > NOW())
		)
		FROM tenants WHERE id = $1
	`, tenantID).Scan(&active)
	return err == nil && active
}

func (s *Server) allowedOutletIDs(ctx context.Context, claims *auth.Claims) ([]int64, error) {
	if claims.Role != "branch_manager" {
		return nil, nil // owner/super_admin boleh lihat semua cabang tenant
	}
	rows, err := s.DB.Query(ctx, `SELECT outlet_id FROM owner_user_outlets WHERE owner_user_id = $1`, claims.UserID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var ids []int64
	for rows.Next() {
		var id int64
		if rows.Scan(&id) == nil {
			ids = append(ids, id)
		}
	}
	return ids, nil
}

func (s *Server) HandleOwnerOutlets(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "super_admin")
	if claims == nil {
		return
	}
	ctx := r.Context()

	switch r.Method {
	case http.MethodGet:
		allowed, err := s.allowedOutletIDs(ctx, claims)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal cek akses cabang"})
			return
		}
		var query string
		var args []any
		if claims.Role == "branch_manager" {
			query = `SELECT id, code, name, COALESCE(address,''), COALESCE(phone,''), is_active, last_sync_at,
			                COALESCE(shipping_mode,'free'), shipping_flat_fee, shipping_per_km, shipping_min_fee,
			                shipping_max_km, COALESCE(lat, 0), COALESCE(lng, 0), ''
			         FROM outlets WHERE tenant_id = $1 AND id = ANY($2) ORDER BY id ASC`
			args = []any{claims.TenantID, allowed}
		} else {
			query = `SELECT id, code, name, COALESCE(address,''), COALESCE(phone,''), is_active, last_sync_at,
			                COALESCE(shipping_mode,'free'), shipping_flat_fee, shipping_per_km, shipping_min_fee,
			                shipping_max_km, COALESCE(lat, 0), COALESCE(lng, 0), COALESCE(store_key_plain,'')
			         FROM outlets WHERE tenant_id = $1 ORDER BY id ASC`
			args = []any{claims.TenantID}
		}
		rows, err := s.DB.Query(ctx, query, args...)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca cabang"})
			return
		}
		defer rows.Close()
		outlets := make([]map[string]any, 0)
		for rows.Next() {
			var id int64
			var code, name, addr, phone, shipMode, storeKeyPlain string
			var flatFee, perKm, minFee int
			var maxKm, lat, lng float64
			var active bool
			var lastSync *time.Time
			if rows.Scan(&id, &code, &name, &addr, &phone, &active, &lastSync,
				&shipMode, &flatFee, &perKm, &minFee, &maxKm, &lat, &lng, &storeKeyPlain) == nil {
				item := map[string]any{
					"id": id, "code": code, "name": name, "address": addr,
					"phone": phone, "is_active": active, "last_sync_at": lastSync,
					"shipping_mode": shipMode, "shipping_flat_fee": flatFee,
					"shipping_per_km": perKm, "shipping_min_fee": minFee,
					"shipping_max_km": maxKm, "lat": lat, "lng": lng,
				}
				if claims.Role != "branch_manager" {
					item["store_key"] = storeKeyPlain
				}
				outlets = append(outlets, item)
			}
		}
		WriteJSON(w, http.StatusOK, map[string]any{"outlets": outlets})

	case http.MethodPost:
		if claims.Role == "branch_manager" {
			WriteJSON(w, http.StatusForbidden, map[string]string{"error": "hanya owner yang boleh menambah cabang"})
			return
		}
		if !s.isTenantProActive(ctx, claims.TenantID) {
			WriteJSON(w, http.StatusPaymentRequired, map[string]string{"error": "tambah cabang hanya tersedia untuk paket Pro yang masih aktif"})
			return
		}
		var req struct {
			Code    string `json:"code"`
			Name    string `json:"name"`
			Address string `json:"address"`
			Phone   string `json:"phone"`
		}
		if err := ReadJSON(r, &req, 1<<20); err != nil {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
			return
		}
		req.Code = strings.ToUpper(strings.TrimSpace(req.Code))
		req.Name = strings.TrimSpace(req.Name)
		req.Address = strings.TrimSpace(req.Address)
		req.Phone = strings.TrimSpace(req.Phone)
		if req.Name == "" || req.Code == "" {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "code dan name wajib diisi"})
			return
		}
		var maxOutlets, current int
		_ = s.DB.QueryRow(ctx, `SELECT max_outlets FROM tenants WHERE id = $1`, claims.TenantID).Scan(&maxOutlets)
		_ = s.DB.QueryRow(ctx, `SELECT COUNT(*) FROM outlets WHERE tenant_id = $1 AND is_active = TRUE`, claims.TenantID).Scan(&current)
		if current >= maxOutlets {
			WriteJSON(w, http.StatusPaymentRequired, map[string]string{"error": "batas jumlah cabang paket tercapai"})
			return
		}
		storeKey, err := auth.GenerateStoreKey()
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal generate store_key"})
			return
		}
		var id int64
		if err := s.DB.QueryRow(ctx, `
			INSERT INTO outlets (tenant_id, code, name, address, phone, store_key_hash, store_key_plain)
			VALUES ($1,$2,$3,$4,$5,$6,$7) RETURNING id
		`, claims.TenantID, req.Code, req.Name, req.Address, req.Phone, auth.SHA256Hex(storeKey), storeKey).Scan(&id); err != nil {
			WriteJSON(w, http.StatusConflict, map[string]string{"error": "kode cabang sudah dipakai"})
			return
		}
		WriteJSON(w, http.StatusCreated, map[string]any{"id": id, "store_key": storeKey})

	default:
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
	}
}

func (s *Server) HandleOwnerOutletRotateKey(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "super_admin")
	if claims == nil {
		return
	}
	if r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	idStr := strings.TrimPrefix(r.URL.Path, "/api/v1/owner/outlets/")
	idStr = strings.TrimSuffix(idStr, "/rotate-key")
	outletID, err := strconv.ParseInt(strings.TrimSpace(idStr), 10, 64)
	if err != nil {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "outlet id tidak valid"})
		return
	}
	newKey, err := auth.GenerateStoreKey()
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal generate store_key"})
		return
	}
	tag, err := s.DB.Exec(r.Context(), `
		UPDATE outlets SET store_key_hash = $1, store_key_plain = $2, updated_at = NOW()
		WHERE id = $3 AND tenant_id = $4
	`, auth.SHA256Hex(newKey), newKey, outletID, claims.TenantID)
	if err != nil || tag.RowsAffected() == 0 {
		WriteJSON(w, http.StatusNotFound, map[string]string{"error": "cabang tidak ditemukan"})
		return
	}
	WriteJSON(w, http.StatusOK, map[string]any{"outlet_id": outletID, "store_key": newKey})
}

// HandleOwnerOutletShipping updates per-branch pickup/delivery shipping rules & GPS coordinates.
func (s *Server) HandleOwnerOutletShipping(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "super_admin")
	if claims == nil {
		return
	}
	if r.Method != http.MethodPut && r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	if !s.isTenantProActive(r.Context(), claims.TenantID) {
		WriteJSON(w, http.StatusPaymentRequired, map[string]string{"error": "pengaturan ongkir antar-jemput hanya tersedia untuk paket Pro yang masih aktif"})
		return
	}
	var req struct {
		OutletID int64   `json:"outlet_id"`
		Mode     string  `json:"shipping_mode"` // 'free' | 'flat' | 'distance'
		FlatFee  int     `json:"shipping_flat_fee"`
		PerKm    int     `json:"shipping_per_km"`
		MinFee   int     `json:"shipping_min_fee"`
		MaxKm    float64 `json:"shipping_max_km"`
		Lat      float64 `json:"lat"`
		Lng      float64 `json:"lng"`
	}
	if err := ReadJSON(r, &req, 1<<20); err != nil || req.OutletID <= 0 {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "outlet_id wajib diisi"})
		return
	}
	if req.Mode != "flat" && req.Mode != "distance" {
		req.Mode = "free"
	}
	if req.FlatFee < 0 || req.PerKm < 0 || req.MinFee < 0 {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "tarif ongkir tidak boleh negatif"})
		return
	}
	if req.Lat < -90 || req.Lat > 90 || req.Lng < -180 || req.Lng > 180 {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "koordinat latitude/longitude tidak valid"})
		return
	}
	if req.MaxKm <= 0 {
		req.MaxKm = 10
	}
	tag, err := s.DB.Exec(r.Context(), `
		UPDATE outlets SET
			shipping_mode = $1,
			shipping_flat_fee = $2,
			shipping_per_km = $3,
			shipping_min_fee = $4,
			shipping_max_km = $5,
			lat = NULLIF($6, 0),
			lng = NULLIF($7, 0),
			updated_at = NOW()
		WHERE id = $8 AND tenant_id = $9
	`, req.Mode, req.FlatFee, req.PerKm, req.MinFee, req.MaxKm, req.Lat, req.Lng, req.OutletID, claims.TenantID)
	if err != nil || tag.RowsAffected() == 0 {
		WriteJSON(w, http.StatusNotFound, map[string]string{"error": "cabang tidak ditemukan"})
		return
	}
	WriteJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) HandleOwnerSummary(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "super_admin")
	if claims == nil {
		return
	}
	ctx := r.Context()
	from := parseSince(r.URL.Query().Get("from"))
	to := time.Now().UTC()
	if raw := r.URL.Query().Get("to"); raw != "" {
		to = parseSince(raw)
	}
	outletFilter := int64(0)
	if raw := r.URL.Query().Get("outlet_id"); raw != "" {
		outletFilter, _ = strconv.ParseInt(raw, 10, 64)
	}

	var revenue, paymentsIn, expenses, pendingOrders, overdueOrders, lowStock, shiftAlerts int
	_ = s.DB.QueryRow(ctx, `
		SELECT COALESCE(SUM(total_price), 0) FROM orders
		WHERE tenant_id = $1 AND deleted_at IS NULL AND order_date BETWEEN $2 AND $3
		  AND ($4 = 0 OR outlet_id = $4)
	`, claims.TenantID, from, to, outletFilter).Scan(&revenue)
	_ = s.DB.QueryRow(ctx, `
		SELECT COALESCE(SUM(amount - change_amount), 0) FROM payments
		WHERE tenant_id = $1 AND payment_date BETWEEN $2 AND $3
		  AND ($4 = 0 OR outlet_id = $4)
	`, claims.TenantID, from, to, outletFilter).Scan(&paymentsIn)
	_ = s.DB.QueryRow(ctx, `
		SELECT COALESCE(SUM(amount), 0) FROM expenses
		WHERE tenant_id = $1 AND deleted_at IS NULL AND expense_date BETWEEN $2 AND $3
		  AND ($4 = 0 OR outlet_id = $4)
	`, claims.TenantID, from, to, outletFilter).Scan(&expenses)
	_ = s.DB.QueryRow(ctx, `
		SELECT COUNT(*) FROM orders
		WHERE tenant_id = $1 AND deleted_at IS NULL AND status <> 'done'
		  AND ($2 = 0 OR outlet_id = $2)
	`, claims.TenantID, outletFilter).Scan(&pendingOrders)
	_ = s.DB.QueryRow(ctx, `
		SELECT COUNT(*) FROM orders
		WHERE tenant_id = $1 AND deleted_at IS NULL AND status <> 'done'
		  AND due_date IS NOT NULL AND due_date < NOW()
		  AND ($2 = 0 OR outlet_id = $2)
	`, claims.TenantID, outletFilter).Scan(&overdueOrders)
	_ = s.DB.QueryRow(ctx, `
		SELECT COUNT(*) FROM inventory_items
		WHERE tenant_id = $1 AND deleted_at IS NULL AND stock <= min_stock
		  AND ($2 = 0 OR outlet_id = $2)
	`, claims.TenantID, outletFilter).Scan(&lowStock)
	_ = s.DB.QueryRow(ctx, `
		SELECT COUNT(*) FROM cashier_shifts
		WHERE tenant_id = $1 AND difference < 0 AND opened_at BETWEEN $2 AND $3
		  AND ($4 = 0 OR outlet_id = $4)
	`, claims.TenantID, from, to, outletFilter).Scan(&shiftAlerts)

	WriteJSON(w, http.StatusOK, map[string]any{
		"revenue":        revenue,
		"payments_in":    paymentsIn,
		"expenses":       expenses,
		"net_profit":     paymentsIn - expenses,
		"pending_orders": pendingOrders,
		"overdue_orders": overdueOrders,
		"low_stock":      lowStock,
		"shift_alerts":   shiftAlerts,
	})
}

func (s *Server) HandleOwnerOrders(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "super_admin")
	if claims == nil {
		return
	}
	if r.Method != http.MethodGet {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	outletFilter, _ := strconv.ParseInt(r.URL.Query().Get("outlet_id"), 10, 64)
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	qLike := "%" + q + "%"

	rows, err := s.DB.Query(r.Context(), `
		SELECT o.entity_uuid, o.outlet_id, o.invoice_no, o.customer_name, o.status,
		       COALESCE(o.rack_location,''), o.is_delivery, COALESCE(o.courier_name,''),
		       o.delivery_fee, o.discount, o.total_price, o.paid, o.order_date, o.due_date,
		       COALESCE((
		         SELECT string_agg(TRIM(TO_CHAR(oi.quantity, 'FM999999990.##')) || ' ' || oi.unit, ', ')
		         FROM order_items oi WHERE oi.order_uuid = o.entity_uuid AND oi.tenant_id = o.tenant_id
		       ), '-') AS qty_summary
		FROM orders o
		WHERE o.tenant_id = $1 AND o.deleted_at IS NULL
		  AND ($2 = 0 OR o.outlet_id = $2)
		  AND ($3 = '' OR o.invoice_no ILIKE $4 OR o.customer_name ILIKE $4)
		ORDER BY o.order_date DESC
		LIMIT 200
	`, claims.TenantID, outletFilter, q, qLike)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca daftar order"})
		return
	}
	defer rows.Close()
	now := time.Now().UTC()
	list := make([]map[string]any, 0)
	for rows.Next() {
		var uuid, inv, cname, status, rack, courier, qtySummary string
		var oid int64
		var isDel bool
		var delFee, disc, total, paid int
		var oDate time.Time
		var due *time.Time
		if rows.Scan(&uuid, &oid, &inv, &cname, &status, &rack, &isDel, &courier, &delFee, &disc, &total, &paid, &oDate, &due, &qtySummary) == nil {
			overdue := status != "done" && due != nil && due.Before(now)
			list = append(list, map[string]any{
				"entity_uuid": uuid, "outlet_id": oid, "invoice_no": inv,
				"customer_name": cname, "status": status, "rack_location": rack,
				"is_delivery": isDel, "courier_name": courier, "delivery_fee": delFee,
				"discount": disc, "total_price": total, "paid": paid,
				"order_date": oDate, "due_date": due, "qty_summary": qtySummary, "overdue": overdue,
			})
		}
	}
	WriteJSON(w, http.StatusOK, map[string]any{"orders": list})
}

func (s *Server) HandleOwnerFinance(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "super_admin")
	if claims == nil {
		return
	}
	if r.Method != http.MethodGet {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	ctx := r.Context()
	from := parseSince(r.URL.Query().Get("from"))
	to := time.Now().UTC()
	if raw := r.URL.Query().Get("to"); raw != "" {
		to = parseSince(raw)
	}
	outletFilter, _ := strconv.ParseInt(r.URL.Query().Get("outlet_id"), 10, 64)

	methods := map[string]int{"Cash": 0, "Transfer": 0, "QRIS": 0, "Deposit": 0}
	var totalPaid int
	pRows, err := s.DB.Query(ctx, `
		SELECT LOWER(COALESCE(payment_method,'cash')), COALESCE(SUM(amount - change_amount), 0)
		FROM payments
		WHERE tenant_id = $1 AND payment_date BETWEEN $2 AND $3
		  AND ($4 = 0 OR outlet_id = $4)
		GROUP BY LOWER(COALESCE(payment_method,'cash'))
	`, claims.TenantID, from, to, outletFilter)
	if err == nil {
		defer pRows.Close()
		for pRows.Next() {
			var m string
			var amt int
			if pRows.Scan(&m, &amt) == nil {
				totalPaid += amt
				switch m {
				case "transfer":
					methods["Transfer"] += amt
				case "qris", "ewallet":
					methods["QRIS"] += amt
				case "deposit":
					methods["Deposit"] += amt
				default:
					methods["Cash"] += amt
				}
			}
		}
	}

	var totalExpenses int
	_ = s.DB.QueryRow(ctx, `
		SELECT COALESCE(SUM(amount), 0) FROM expenses
		WHERE tenant_id = $1 AND deleted_at IS NULL AND expense_date BETWEEN $2 AND $3
		  AND ($4 = 0 OR outlet_id = $4)
	`, claims.TenantID, from, to, outletFilter).Scan(&totalExpenses)

	expRows, err := s.DB.Query(ctx, `
		SELECT entity_uuid, outlet_id, category, description, amount, expense_date
		FROM expenses
		WHERE tenant_id = $1 AND deleted_at IS NULL AND expense_date BETWEEN $2 AND $3
		  AND ($4 = 0 OR outlet_id = $4)
		ORDER BY expense_date DESC LIMIT 100
	`, claims.TenantID, from, to, outletFilter)
	expenseList := make([]map[string]any, 0)
	if err == nil {
		defer expRows.Close()
		for expRows.Next() {
			var uuid, cat, desc string
			var oid int64
			var amt int
			var eDate time.Time
			if expRows.Scan(&uuid, &oid, &cat, &desc, &amt, &eDate) == nil {
				expenseList = append(expenseList, map[string]any{
					"entity_uuid": uuid, "outlet_id": oid, "category": cat,
					"description": desc, "amount": amt, "expense_date": eDate,
				})
			}
		}
	}

	WriteJSON(w, http.StatusOK, map[string]any{
		"paid":       totalPaid,
		"expenses":   totalExpenses,
		"net_profit": totalPaid - totalExpenses,
		"methods":    methods,
		"items":      expenseList,
	})
}

func (s *Server) HandleOwnerCustomers(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "super_admin")
	if claims == nil {
		return
	}
	if r.Method != http.MethodGet {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	outletFilter, _ := strconv.ParseInt(r.URL.Query().Get("outlet_id"), 10, 64)
	rows, err := s.DB.Query(r.Context(), `
		SELECT entity_uuid, outlet_id, name, COALESCE(phone,''), total_orders, total_spent,
		       deposit_balance, loyalty_points, COALESCE(preferences,'')
		FROM customers
		WHERE tenant_id = $1 AND deleted_at IS NULL
		  AND ($2 = 0 OR outlet_id = $2)
		ORDER BY total_spent DESC, name ASC
		LIMIT 200
	`, claims.TenantID, outletFilter)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca daftar pelanggan"})
		return
	}
	defer rows.Close()
	list := make([]map[string]any, 0)
	for rows.Next() {
		var uuid, name, phone, prefs string
		var oid int64
		var orders, spent, dep, pts int
		if rows.Scan(&uuid, &oid, &name, &phone, &orders, &spent, &dep, &pts, &prefs) == nil {
			list = append(list, map[string]any{
				"entity_uuid": uuid, "outlet_id": oid, "name": name, "phone": phone,
				"total_orders": orders, "total_spent": spent, "deposit_balance": dep,
				"loyalty_points": pts, "preferences": prefs,
			})
		}
	}
	WriteJSON(w, http.StatusOK, map[string]any{"customers": list})
}

func (s *Server) HandleOwnerInventory(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "super_admin")
	if claims == nil {
		return
	}
	if r.Method != http.MethodGet {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	outletFilter, _ := strconv.ParseInt(r.URL.Query().Get("outlet_id"), 10, 64)
	rows, err := s.DB.Query(r.Context(), `
		SELECT entity_uuid, outlet_id, name, unit, stock, min_stock, cost_price, updated_at
		FROM inventory_items
		WHERE tenant_id = $1 AND deleted_at IS NULL
		  AND ($2 = 0 OR outlet_id = $2)
		ORDER BY (stock <= min_stock) DESC, name ASC
		LIMIT 200
	`, claims.TenantID, outletFilter)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca stok bahan baku"})
		return
	}
	defer rows.Close()
	list := make([]map[string]any, 0)
	for rows.Next() {
		var uuid, name, unit string
		var oid int64
		var stock, minStock float64
		var cost int
		var uAt time.Time
		if rows.Scan(&uuid, &oid, &name, &unit, &stock, &minStock, &cost, &uAt) == nil {
			list = append(list, map[string]any{
				"entity_uuid": uuid, "outlet_id": oid, "name": name, "unit": unit,
				"stock": stock, "min_stock": minStock, "cost_price": cost, "updated_at": uAt,
			})
		}
	}
	WriteJSON(w, http.StatusOK, map[string]any{"items": list})
}

func (s *Server) HandleOwnerAudit(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "super_admin")
	if claims == nil {
		return
	}
	ctx := r.Context()
	q := r.URL.Query()
	outletFilter, _ := strconv.ParseInt(q.Get("outlet_id"), 10, 64)
	actionFilter := strings.ToUpper(strings.TrimSpace(q.Get("action")))
	userFilter := strings.ToLower(strings.TrimSpace(q.Get("username")))
	riskFilter := strings.ToLower(strings.TrimSpace(q.Get("risk")))
	search := strings.TrimSpace(q.Get("q"))
	limit, _ := strconv.Atoi(q.Get("limit"))
	if limit <= 0 {
		limit = 200
	} else if limit > 500 {
		limit = 500
	}
	offset, _ := strconv.Atoi(q.Get("offset"))
	if offset < 0 {
		offset = 0
	}

	var fromTime, toTime time.Time
	if raw := strings.TrimSpace(q.Get("from")); raw != "" {
		if t, err := time.Parse(time.RFC3339, raw); err == nil {
			fromTime = t
		} else if t, err := time.Parse("2006-01-02", raw); err == nil {
			fromTime = t
		}
	}
	if raw := strings.TrimSpace(q.Get("to")); raw != "" {
		if t, err := time.Parse(time.RFC3339, raw); err == nil {
			toTime = t
		} else if t, err := time.Parse("2006-01-02", raw); err == nil {
			toTime = t.AddDate(0, 0, 1)
		}
	}

	// Base filter untuk ringkasan KPI (tenant + cabang + rentang tanggal).
	baseWhere := []string{"tenant_id = $1", "($2 = 0 OR outlet_id = $2)"}
	baseArgs := []any{claims.TenantID, outletFilter}
	if !fromTime.IsZero() {
		baseArgs = append(baseArgs, fromTime)
		baseWhere = append(baseWhere, "created_at >= $"+strconv.Itoa(len(baseArgs)))
	}
	if !toTime.IsZero() {
		baseArgs = append(baseArgs, toTime)
		baseWhere = append(baseWhere, "created_at < $"+strconv.Itoa(len(baseArgs)))
	}
	baseSQL := strings.Join(baseWhere, " AND ")

	highActions := []string{"DELETE_ORDER", "DELETE_EXPENSE", "DELETE_CUSTOMER", "DELETE_INVENTORY_ITEM", "RESET_PASSWORD", "DEACTIVATE_USER"}
	medActions := []string{"CLOSE_SHIFT", "DEPOSIT_USAGE", "UPDATE_ORDER_LOGISTICS", "ADD_COMMISSION"}

	var totalAll, highCount, deleteCount, resetPwCount int
	sumArgs := append(append([]any{}, baseArgs...), highActions)
	highPlaceholder := "$" + strconv.Itoa(len(sumArgs))
	_ = s.DB.QueryRow(ctx, `
		SELECT
			COUNT(*),
			COUNT(*) FILTER (WHERE UPPER(action) = ANY(`+highPlaceholder+`)),
			COUNT(*) FILTER (WHERE UPPER(action) LIKE 'DELETE_%'),
			COUNT(*) FILTER (WHERE UPPER(action) IN ('RESET_PASSWORD','DEACTIVATE_USER'))
		FROM audit_logs
		WHERE `+baseSQL, sumArgs...).Scan(&totalAll, &highCount, &deleteCount, &resetPwCount)

	// Filter lanjutan untuk daftar log.
	where := append([]string{}, baseWhere...)
	args := append([]any{}, baseArgs...)
	if actionFilter != "" && actionFilter != "ALL" {
		args = append(args, actionFilter)
		where = append(where, "UPPER(action) = $"+strconv.Itoa(len(args)))
	}
	if userFilter != "" && userFilter != "all" {
		args = append(args, userFilter)
		where = append(where, "LOWER(COALESCE(username,'')) = $"+strconv.Itoa(len(args)))
	}
	switch riskFilter {
	case "high":
		args = append(args, highActions)
		where = append(where, "UPPER(action) = ANY($"+strconv.Itoa(len(args))+")")
	case "medium":
		args = append(args, medActions)
		where = append(where, "UPPER(action) = ANY($"+strconv.Itoa(len(args))+")")
	case "low":
		nonLow := append(append([]string{}, highActions...), medActions...)
		args = append(args, nonLow)
		where = append(where, "NOT (UPPER(action) = ANY($"+strconv.Itoa(len(args))+"))")
	}
	if search != "" {
		args = append(args, "%"+search+"%")
		ph := "$" + strconv.Itoa(len(args))
		where = append(where, "(COALESCE(details,'') ILIKE "+ph+" OR COALESCE(entity_id,'') ILIKE "+ph+" OR COALESCE(username,'') ILIKE "+ph+" OR COALESCE(action,'') ILIKE "+ph+")")
	}
	whereSQL := strings.Join(where, " AND ")

	var filteredTotal int
	_ = s.DB.QueryRow(ctx, `SELECT COUNT(*) FROM audit_logs WHERE `+whereSQL, args...).Scan(&filteredTotal)

	listArgs := append(append([]any{}, args...), limit, offset)
	limPh := "$" + strconv.Itoa(len(listArgs)-1)
	offPh := "$" + strconv.Itoa(len(listArgs))
	rows, err := s.DB.Query(ctx, `
		SELECT entity_uuid, outlet_id, COALESCE(username,''), action, entity_type, COALESCE(entity_id,''), COALESCE(details,''), created_at
		FROM audit_logs
		WHERE `+whereSQL+`
		ORDER BY created_at DESC
		LIMIT `+limPh+` OFFSET `+offPh, listArgs...)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca audit log"})
		return
	}
	defer rows.Close()
	logs := make([]map[string]any, 0)
	for rows.Next() {
		var uuid, user, action, etype, eid, details string
		var oid int64
		var cAt time.Time
		if rows.Scan(&uuid, &oid, &user, &action, &etype, &eid, &details, &cAt) == nil {
			logs = append(logs, map[string]any{
				"entity_uuid": uuid, "outlet_id": oid, "username": user, "action": action,
				"entity_type": etype, "entity_id": eid, "details": details, "created_at": cAt,
			})
		}
	}

	users := make([]string, 0)
	if uRows, errU := s.DB.Query(ctx, `
		SELECT DISTINCT LOWER(COALESCE(username,'')) FROM audit_logs
		WHERE tenant_id = $1 AND ($2 = 0 OR outlet_id = $2) AND COALESCE(username,'') <> ''
		ORDER BY 1 ASC LIMIT 100
	`, claims.TenantID, outletFilter); errU == nil {
		for uRows.Next() {
			var u string
			if uRows.Scan(&u) == nil && u != "" {
				users = append(users, u)
			}
		}
		uRows.Close()
	}

	actions := make([]string, 0)
	if aRows, errA := s.DB.Query(ctx, `
		SELECT DISTINCT UPPER(action) FROM audit_logs
		WHERE tenant_id = $1 AND ($2 = 0 OR outlet_id = $2) AND COALESCE(action,'') <> ''
		ORDER BY 1 ASC LIMIT 100
	`, claims.TenantID, outletFilter); errA == nil {
		for aRows.Next() {
			var a string
			if aRows.Scan(&a) == nil && a != "" {
				actions = append(actions, a)
			}
		}
		aRows.Close()
	}

	WriteJSON(w, http.StatusOK, map[string]any{
		"logs":     logs,
		"total":    filteredTotal,
		"limit":    limit,
		"offset":   offset,
		"has_more": offset+len(logs) < filteredTotal,
		"summary": map[string]any{
			"total_count":     totalAll,
			"high_risk_count": highCount,
			"delete_count":    deleteCount,
			"reset_pw_count":  resetPwCount,
		},
		"users":   users,
		"actions": actions,
	})
}

func (s *Server) HandleOwnerServices(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "super_admin")
	if claims == nil {
		return
	}
	switch r.Method {
	case http.MethodGet:
		list, err := s.queryServices(r.Context(), claims.TenantID, time.Unix(0, 0).UTC())
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca services"})
			return
		}
		active := make([]map[string]any, 0, len(list))
		for _, item := range list {
			if dt, ok := item["deleted_at"].(*time.Time); ok && dt != nil {
				continue
			}
			active = append(active, item)
		}
		WriteJSON(w, http.StatusOK, map[string]any{"services": active})
	case http.MethodPost, http.MethodPut:
		if !s.isTenantProActive(r.Context(), claims.TenantID) {
			WriteJSON(w, http.StatusPaymentRequired, map[string]string{"error": "sinkronisasi layanan terpusat hanya tersedia untuk paket Pro yang masih aktif"})
			return
		}
		var req struct {
			EntityUUID   string `json:"entity_uuid"`
			Name         string `json:"name"`
			Unit         string `json:"unit"`
			Price        int    `json:"price"`
			DurationDays int    `json:"duration_days"`
			IsActive     bool   `json:"is_active"`
		}
		if err := ReadJSON(r, &req, 1<<20); err != nil || req.Name == "" || req.Unit == "" {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "name dan unit wajib diisi"})
			return
		}
		req.Name = strings.TrimSpace(req.Name)
		req.Unit = strings.ToLower(strings.TrimSpace(req.Unit))
		if req.Unit != "kg" && req.Unit != "pcs" && req.Unit != "m2" {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "satuan layanan hanya boleh kg, pcs, atau m2"})
			return
		}
		if req.Price < 0 {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "harga layanan tidak boleh negatif"})
			return
		}
		if req.EntityUUID == "" {
			// Cek layanan aktif dengan nama & satuan sama agar tidak menciptakan duplikat dari Web Owner.
			var existingUUID string
			if errMatch := s.DB.QueryRow(r.Context(), `
				SELECT entity_uuid FROM services
				WHERE tenant_id = $1 AND LOWER(TRIM(name)) = LOWER($2) AND LOWER(TRIM(unit)) = LOWER($3) AND deleted_at IS NULL
				ORDER BY updated_at DESC LIMIT 1
			`, claims.TenantID, req.Name, req.Unit).Scan(&existingUUID); errMatch == nil && existingUUID != "" {
				req.EntityUUID = existingUUID
			} else {
				req.EntityUUID, _ = auth.RandomHex(12)
			}
		}
		if req.DurationDays < 1 {
			req.DurationDays = 3
		}
		tag, err := s.DB.Exec(r.Context(), `
			INSERT INTO services (entity_uuid, tenant_id, name, unit, price, duration_days, is_active, updated_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,NOW())
			ON CONFLICT (entity_uuid) DO UPDATE SET
				name = EXCLUDED.name, unit = EXCLUDED.unit, price = EXCLUDED.price,
				duration_days = EXCLUDED.duration_days, is_active = EXCLUDED.is_active, updated_at = NOW()
			WHERE services.tenant_id = EXCLUDED.tenant_id
		`, req.EntityUUID, claims.TenantID, req.Name, req.Unit, req.Price, req.DurationDays, req.IsActive)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal menyimpan layanan"})
			return
		}
		if tag.RowsAffected() == 0 {
			WriteJSON(w, http.StatusNotFound, map[string]string{"error": "layanan tidak ditemukan atau bukan milik usaha Anda"})
			return
		}
		WriteJSON(w, http.StatusOK, map[string]any{"ok": true, "entity_uuid": req.EntityUUID})
	default:
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
	}
}

func (s *Server) HandleOwnerVouchers(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "super_admin")
	if claims == nil {
		return
	}
	switch r.Method {
	case http.MethodGet:
		list, err := s.queryVouchers(r.Context(), claims.TenantID, time.Unix(0, 0).UTC())
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca vouchers"})
			return
		}
		WriteJSON(w, http.StatusOK, map[string]any{"vouchers": list})
	case http.MethodPost, http.MethodPut:
		if !s.isTenantProActive(r.Context(), claims.TenantID) {
			WriteJSON(w, http.StatusPaymentRequired, map[string]string{"error": "voucher lintas cabang hanya tersedia untuk paket Pro yang masih aktif"})
			return
		}
		var req struct {
			EntityUUID   string     `json:"entity_uuid"`
			Code         string     `json:"code"`
			DiscountType string     `json:"discount_type"` // 'fixed' | 'percent'
			Value        int        `json:"value"`
			MinOrder     int        `json:"min_order"`
			MaxDiscount  *int       `json:"max_discount"`
			UsageLimit   *int       `json:"usage_limit"`
			ValidUntil   *time.Time `json:"valid_until"`
			IsActive     bool       `json:"is_active"`
		}
		if err := ReadJSON(r, &req, 1<<20); err != nil || strings.TrimSpace(req.Code) == "" || req.Value <= 0 {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "code dan value (> 0) wajib diisi"})
			return
		}
		if req.EntityUUID == "" {
			req.EntityUUID, _ = auth.RandomHex(12)
		}
		req.DiscountType = strings.ToLower(strings.TrimSpace(req.DiscountType))
		if req.DiscountType == "" {
			req.DiscountType = "fixed"
		}
		if req.DiscountType != "fixed" && req.DiscountType != "percent" {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "discount_type hanya boleh fixed atau percent"})
			return
		}
		if req.DiscountType == "percent" && req.Value > 100 {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "diskon persen maksimal 100%"})
			return
		}
		if req.MinOrder < 0 {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "min_order tidak boleh negatif"})
			return
		}
		if req.MaxDiscount != nil && *req.MaxDiscount < 0 {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "max_discount tidak boleh negatif"})
			return
		}
		if req.UsageLimit != nil && *req.UsageLimit <= 0 {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "usage_limit harus lebih dari 0"})
			return
		}
		tag, err := s.DB.Exec(r.Context(), `
			INSERT INTO vouchers (entity_uuid, tenant_id, code, discount_type, value, min_order, max_discount, usage_limit, valid_until, is_active, updated_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,NOW())
			ON CONFLICT (entity_uuid) DO UPDATE SET
				code = EXCLUDED.code, discount_type = EXCLUDED.discount_type, value = EXCLUDED.value,
				min_order = EXCLUDED.min_order, max_discount = EXCLUDED.max_discount, usage_limit = EXCLUDED.usage_limit,
				valid_until = EXCLUDED.valid_until, is_active = EXCLUDED.is_active, updated_at = NOW()
			WHERE vouchers.tenant_id = EXCLUDED.tenant_id
		`, req.EntityUUID, claims.TenantID, strings.ToUpper(strings.TrimSpace(req.Code)), req.DiscountType, req.Value, req.MinOrder, req.MaxDiscount, req.UsageLimit, req.ValidUntil, req.IsActive)
		if err != nil {
			WriteJSON(w, http.StatusConflict, map[string]string{"error": "kode voucher gagal disimpan / duplikat"})
			return
		}
		if tag.RowsAffected() == 0 {
			WriteJSON(w, http.StatusNotFound, map[string]string{"error": "voucher tidak ditemukan atau bukan milik usaha Anda"})
			return
		}
		WriteJSON(w, http.StatusOK, map[string]any{"ok": true, "entity_uuid": req.EntityUUID})
	default:
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
	}
}

// HandleOwnerCashiers manages Pro-only cloud-synced cashier accounts per branch (or all branches).
func (s *Server) HandleOwnerCashiers(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "super_admin")
	if claims == nil {
		return
	}
	ctx := r.Context()
	switch r.Method {
	case http.MethodGet:
		rows, err := s.DB.Query(ctx, `
			SELECT c.entity_uuid, COALESCE(c.outlet_id, 0), COALESCE(o.name, 'Semua Cabang'),
			       c.username, c.name, COALESCE(c.role,'kasir'),
			       COALESCE(c.commission_rate,0), COALESCE(c.commission_type,'per_order'),
			       c.is_active, c.updated_at
			FROM cashier_users c
			LEFT JOIN outlets o ON o.id = c.outlet_id
			WHERE c.tenant_id = $1
			ORDER BY c.role ASC, c.name ASC
		`, claims.TenantID)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca daftar karyawan"})
			return
		}
		defer rows.Close()
		list := make([]map[string]any, 0)
		for rows.Next() {
			var uuid, oname, uname, name, role, ctype string
			var oid int64
			var rate int
			var active bool
			var uAt time.Time
			if rows.Scan(&uuid, &oid, &oname, &uname, &name, &role, &rate, &ctype, &active, &uAt) == nil {
				list = append(list, map[string]any{
					"entity_uuid": uuid, "outlet_id": oid, "outlet_name": oname,
					"username": uname, "name": name, "role": normalizeStaffRole(role),
					"commission_rate": rate, "commission_type": normalizeCommissionType(ctype, role),
					"is_active": active, "updated_at": uAt,
				})
			}
		}
		WriteJSON(w, http.StatusOK, map[string]any{"cashiers": list})

	case http.MethodPost:
		if !s.isTenantProActive(ctx, claims.TenantID) {
			WriteJSON(w, http.StatusPaymentRequired, map[string]string{"error": "Kelola Karyawan lintas cabang hanya tersedia untuk paket Pro yang masih aktif"})
			return
		}
		var req struct {
			EntityUUID     string `json:"entity_uuid"`
			OutletID       int64  `json:"outlet_id"` // 0 = semua cabang
			Name           string `json:"name"`
			Username       string `json:"username"`
			Password       string `json:"password"`
			Role           string `json:"role"`
			CommissionRate int    `json:"commission_rate"`
			CommissionType string `json:"commission_type"`
			IsActive       *bool  `json:"is_active"`
		}
		if err := ReadJSON(r, &req, 1<<20); err != nil {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
			return
		}
		req.Name = strings.TrimSpace(req.Name)
		req.Username = strings.ToLower(strings.TrimSpace(req.Username))
		req.Role = normalizeStaffRole(req.Role)
		req.CommissionType = normalizeCommissionType(req.CommissionType, req.Role)
		if req.CommissionRate < 0 {
			req.CommissionRate = 0
		}
		if req.Name == "" || !validCashierUsernameRe.MatchString(req.Username) {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "nama wajib diisi dan username harus 3-20 karakter (huruf, angka, underscore)"})
			return
		}
		var outletPtr *int64
		if req.OutletID > 0 {
			var exists int
			_ = s.DB.QueryRow(ctx, `SELECT COUNT(*) FROM outlets WHERE id = $1 AND tenant_id = $2`, req.OutletID, claims.TenantID).Scan(&exists)
			if exists == 0 {
				WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "cabang tidak ditemukan"})
				return
			}
			v := req.OutletID
			outletPtr = &v
		}
		isActive := true
		if req.IsActive != nil {
			isActive = *req.IsActive
		}
		if req.EntityUUID == "" {
			if len(req.Password) < 6 || len(req.Password) > 128 {
				WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "password karyawan harus 6-128 karakter"})
				return
			}
			req.EntityUUID, _ = auth.RandomHex(12)
			hash, err := auth.HashPasswordForMobile(req.Password)
			if err != nil {
				WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal hash password"})
				return
			}
			if _, err := s.DB.Exec(ctx, `
				INSERT INTO cashier_users (entity_uuid, tenant_id, outlet_id, username, password_hash, name, role, commission_rate, commission_type, is_active, updated_at)
				VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,NOW())
			`, req.EntityUUID, claims.TenantID, outletPtr, req.Username, hash, req.Name, req.Role, req.CommissionRate, req.CommissionType, isActive); err != nil {
				WriteJSON(w, http.StatusConflict, map[string]string{"error": "username karyawan sudah digunakan"})
				return
			}
			WriteJSON(w, http.StatusCreated, map[string]any{"ok": true, "entity_uuid": req.EntityUUID})
			return
		}
		// Update existing staff
		if req.Password != "" {
			if len(req.Password) < 6 || len(req.Password) > 128 {
				WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "password baru harus 6-128 karakter"})
				return
			}
			hash, err := auth.HashPasswordForMobile(req.Password)
			if err != nil {
				WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal hash password"})
				return
			}
			tag, err := s.DB.Exec(ctx, `
				UPDATE cashier_users SET outlet_id = $1, name = $2, password_hash = $3, role = $4, commission_rate = $5, commission_type = $6, is_active = $7, updated_at = NOW()
				WHERE entity_uuid = $8 AND tenant_id = $9
			`, outletPtr, req.Name, hash, req.Role, req.CommissionRate, req.CommissionType, isActive, req.EntityUUID, claims.TenantID)
			if err != nil {
				WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal memperbarui karyawan"})
				return
			}
			if tag.RowsAffected() == 0 {
				WriteJSON(w, http.StatusNotFound, map[string]string{"error": "karyawan tidak ditemukan"})
				return
			}
		} else {
			tag, err := s.DB.Exec(ctx, `
				UPDATE cashier_users SET outlet_id = $1, name = $2, role = $3, commission_rate = $4, commission_type = $5, is_active = $6, updated_at = NOW()
				WHERE entity_uuid = $7 AND tenant_id = $8
			`, outletPtr, req.Name, req.Role, req.CommissionRate, req.CommissionType, isActive, req.EntityUUID, claims.TenantID)
			if err != nil {
				WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal memperbarui karyawan"})
				return
			}
			if tag.RowsAffected() == 0 {
				WriteJSON(w, http.StatusNotFound, map[string]string{"error": "karyawan tidak ditemukan"})
				return
			}
		}
		WriteJSON(w, http.StatusOK, map[string]any{"ok": true, "entity_uuid": req.EntityUUID})

	case http.MethodPatch:
		var req struct {
			EntityUUID     string  `json:"entity_uuid"`
			IsActive       *bool   `json:"is_active"`
			OutletID       *int64  `json:"outlet_id"` // 0 = semua cabang
			Role           *string `json:"role"`
			CommissionRate *int    `json:"commission_rate"`
			CommissionType *string `json:"commission_type"`
		}
		if err := ReadJSON(r, &req, 1<<16); err != nil || req.EntityUUID == "" {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "entity_uuid wajib diisi"})
			return
		}
		needsPro := (req.IsActive != nil && *req.IsActive) || req.OutletID != nil || req.Role != nil || req.CommissionRate != nil || req.CommissionType != nil
		if needsPro && !s.isTenantProActive(ctx, claims.TenantID) {
			WriteJSON(w, http.StatusPaymentRequired, map[string]string{"error": "Pengelolaan karyawan lintas cabang hanya tersedia untuk paket Pro yang masih aktif"})
			return
		}
		if req.OutletID != nil {
			var outletPtr *int64
			if *req.OutletID > 0 {
				var exists int
				_ = s.DB.QueryRow(ctx, `SELECT COUNT(*) FROM outlets WHERE id = $1 AND tenant_id = $2`, *req.OutletID, claims.TenantID).Scan(&exists)
				if exists == 0 {
					WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "cabang tidak ditemukan"})
					return
				}
				v := *req.OutletID
				outletPtr = &v
			}
			tag, err := s.DB.Exec(ctx, `
				UPDATE cashier_users SET outlet_id = $1, updated_at = NOW()
				WHERE entity_uuid = $2 AND tenant_id = $3
			`, outletPtr, req.EntityUUID, claims.TenantID)
			if err != nil || tag.RowsAffected() == 0 {
				WriteJSON(w, http.StatusNotFound, map[string]string{"error": "karyawan tidak ditemukan"})
				return
			}
		}
		if req.Role != nil {
			rVal := normalizeStaffRole(*req.Role)
			_, _ = s.DB.Exec(ctx, `UPDATE cashier_users SET role = $1, updated_at = NOW() WHERE entity_uuid = $2 AND tenant_id = $3`, rVal, req.EntityUUID, claims.TenantID)
		}
		if req.CommissionRate != nil {
			rate := *req.CommissionRate
			if rate < 0 {
				rate = 0
			}
			_, _ = s.DB.Exec(ctx, `UPDATE cashier_users SET commission_rate = $1, updated_at = NOW() WHERE entity_uuid = $2 AND tenant_id = $3`, rate, req.EntityUUID, claims.TenantID)
		}
		if req.CommissionType != nil {
			ct := normalizeCommissionType(*req.CommissionType, "kasir")
			_, _ = s.DB.Exec(ctx, `UPDATE cashier_users SET commission_type = $1, updated_at = NOW() WHERE entity_uuid = $2 AND tenant_id = $3`, ct, req.EntityUUID, claims.TenantID)
		}
		if req.IsActive != nil {
			tag, err := s.DB.Exec(ctx, `
				UPDATE cashier_users SET is_active = $1, updated_at = NOW()
				WHERE entity_uuid = $2 AND tenant_id = $3
			`, *req.IsActive, req.EntityUUID, claims.TenantID)
			if err != nil || tag.RowsAffected() == 0 {
				WriteJSON(w, http.StatusNotFound, map[string]string{"error": "karyawan tidak ditemukan"})
				return
			}
		}
		WriteJSON(w, http.StatusOK, map[string]any{"ok": true})

	default:
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
	}
}

// HandleOwnerCommissions lists & approves/rejects employee commission reports for Owner Web Dashboard.
func (s *Server) HandleOwnerCommissions(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "super_admin")
	if claims == nil {
		return
	}
	ctx := r.Context()
	switch r.Method {
	case http.MethodGet:
		outletID, _ := strconv.ParseInt(strings.TrimSpace(r.URL.Query().Get("outlet_id")), 10, 64)
		statusFilter := strings.ToLower(strings.TrimSpace(r.URL.Query().Get("status")))
		monthStr := strings.TrimSpace(r.URL.Query().Get("month")) // YYYY-MM

		var fromTime, toTime time.Time
		if fromStr := strings.TrimSpace(r.URL.Query().Get("from")); fromStr != "" {
			if t, err := time.Parse(time.RFC3339, fromStr); err == nil {
				fromTime = t
			}
		}
		if toStr := strings.TrimSpace(r.URL.Query().Get("to")); toStr != "" {
			if t, err := time.Parse(time.RFC3339, toStr); err == nil {
				toTime = t
			}
		}
		if fromTime.IsZero() && len(monthStr) == 7 {
			if t, err := time.Parse("2006-01", monthStr); err == nil {
				fromTime = t
				toTime = t.AddDate(0, 1, 0)
			}
		}
		if fromTime.IsZero() {
			now := time.Now()
			fromTime = time.Date(now.Year(), now.Month(), 1, 0, 0, 0, 0, now.Location())
			toTime = fromTime.AddDate(0, 1, 0)
		}
		if toTime.IsZero() {
			toTime = fromTime.AddDate(0, 1, 0)
		}

		rows, err := s.DB.Query(ctx, `
			SELECT c.entity_uuid, c.outlet_id, COALESCE(o.name, '-'), c.username,
			       COALESCE(c.employee_name, c.username), COALESCE(c.role,'kasir'),
			       c.quantity, COALESCE(c.rate_type,'per_kg'), c.commission_rate, c.amount,
			       COALESCE(c.invoice_no,''), COALESCE(c.notes,''), c.status, c.report_date
			FROM commission_reports c
			LEFT JOIN outlets o ON o.id = c.outlet_id
			WHERE c.tenant_id = $1
			  AND c.report_date >= $2 AND c.report_date < $3
			  AND ($4 = 0 OR c.outlet_id = $4)
			  AND ($5 = '' OR $5 = 'all' OR c.status = $5)
			ORDER BY c.report_date DESC
			LIMIT 500
		`, claims.TenantID, fromTime, toTime, outletID, statusFilter)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca laporan komisi"})
			return
		}
		defer rows.Close()

		// Ambil semua pasangan (invoice_no, role) aktif yang terduplikasi di seluruh tenant
		// agar filter status (pending/approved) tetap mendeteksi tabrakan antar-status.
		dupKeys := map[string]bool{}
		dupRows, errDup := s.DB.Query(ctx, `
			SELECT LOWER(TRIM(COALESCE(invoice_no,''))), LOWER(COALESCE(role,''))
			FROM commission_reports
			WHERE tenant_id = $1
			  AND status IN ('pending','approved')
			  AND TRIM(COALESCE(invoice_no,'')) <> ''
			GROUP BY LOWER(TRIM(COALESCE(invoice_no,''))), LOWER(COALESCE(role,''))
			HAVING COUNT(*) > 1
		`, claims.TenantID)
		if errDup == nil {
			for dupRows.Next() {
				var invK, roleK string
				if dupRows.Scan(&invK, &roleK) == nil {
					dupKeys[invK+"|"+roleK] = true
				}
			}
			dupRows.Close()
		}

		// Hitung total klaim aktif per role untuk periode & cabang yang sama (tidak terpotong filter status).
		claimedQtyByRole := map[string]float64{"kasir": 0, "cuci": 0, "setrika": 0, "kurir": 0}
		clRows, errCl := s.DB.Query(ctx, `
			SELECT LOWER(COALESCE(role,'kasir')), COALESCE(SUM(quantity), 0)
			FROM commission_reports
			WHERE tenant_id = $1
			  AND status IN ('pending','approved')
			  AND report_date >= $2 AND report_date < $3
			  AND ($4 = 0 OR outlet_id = $4)
			GROUP BY LOWER(COALESCE(role,'kasir'))
		`, claims.TenantID, fromTime, toTime, outletID)
		if errCl == nil {
			for clRows.Next() {
				var rk string
				var q float64
				if clRows.Scan(&rk, &q) == nil {
					claimedQtyByRole[rk] = q
				}
			}
			clRows.Close()
		}

		reports := make([]map[string]any, 0)
		pendingCount := 0
		approvedTotal := 0
		duplicateCount := 0
		for rows.Next() {
			var uuid, oname, uname, ename, role, rtype, inv, notes, st string
			var oid int64
			var qty float64
			var rate, amt int
			var rAt time.Time
			if rows.Scan(&uuid, &oid, &oname, &uname, &ename, &role, &qty, &rtype, &rate, &amt, &inv, &notes, &st, &rAt) == nil {
				if st == "pending" {
					pendingCount++
				} else if st == "approved" {
					approvedTotal += amt
				}
				isDup := false
				if st != "rejected" {
					if cleanInv := strings.ToLower(strings.TrimSpace(inv)); cleanInv != "" {
						if dupKeys[cleanInv+"|"+strings.ToLower(role)] {
							isDup = true
							duplicateCount++
						}
					}
				}
				reports = append(reports, map[string]any{
					"entity_uuid": uuid, "outlet_id": oid, "outlet_name": oname,
					"username": uname, "employee_name": ename, "role": role,
					"quantity": qty, "rate_type": rtype, "commission_rate": rate, "amount": amt,
					"invoice_no": inv, "notes": notes, "status": st, "report_date": rAt,
					"is_duplicate_invoice": isDup,
				})
			}
		}

		// Pembanding otomatis dari data order asli periode & cabang yang sama.
		var totalOrders, deliveryOrders int
		var totalKg float64
		_ = s.DB.QueryRow(ctx, `
			SELECT COUNT(*), COUNT(*) FILTER (WHERE is_delivery = TRUE)
			FROM orders
			WHERE tenant_id = $1 AND deleted_at IS NULL
			  AND order_date >= $2 AND order_date < $3
			  AND ($4 = 0 OR outlet_id = $4)
		`, claims.TenantID, fromTime, toTime, outletID).Scan(&totalOrders, &deliveryOrders)
		_ = s.DB.QueryRow(ctx, `
			SELECT COALESCE(SUM(oi.quantity), 0)
			FROM order_items oi
			JOIN orders o ON o.entity_uuid = oi.order_uuid AND o.tenant_id = oi.tenant_id
			WHERE oi.tenant_id = $1 AND LOWER(COALESCE(oi.unit,'')) = 'kg'
			  AND o.deleted_at IS NULL
			  AND o.order_date >= $2 AND o.order_date < $3
			  AND ($4 = 0 OR o.outlet_id = $4)
		`, claims.TenantID, fromTime, toTime, outletID).Scan(&totalKg)

		WriteJSON(w, http.StatusOK, map[string]any{
			"reports": reports,
			"summary": map[string]any{
				"pending_count":   pendingCount,
				"approved_total":  approvedTotal,
				"total_count":     len(reports),
				"duplicate_count": duplicateCount,
			},
			"comparison": map[string]any{
				"total_orders":     totalOrders,
				"delivery_orders":  deliveryOrders,
				"total_kg":         totalKg,
				"claimed_by_role":  claimedQtyByRole,
			},
		})

	case http.MethodPatch:
		if !s.isTenantProActive(ctx, claims.TenantID) {
			WriteJSON(w, http.StatusPaymentRequired, map[string]string{"error": "Verifikasi komisi lintas cabang hanya tersedia untuk paket Pro yang masih aktif"})
			return
		}
		var req struct {
			EntityUUID string `json:"entity_uuid"`
			Status     string `json:"status"` // 'approved' | 'rejected'
		}
		if err := ReadJSON(r, &req, 1<<16); err != nil || strings.TrimSpace(req.EntityUUID) == "" {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "entity_uuid wajib diisi"})
			return
		}
		st := strings.ToLower(strings.TrimSpace(req.Status))
		if st != "approved" && st != "rejected" {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "status harus approved atau rejected"})
			return
		}
		var approvedAt *time.Time
		if st == "approved" {
			now := time.Now().UTC()
			approvedAt = &now
		}
		tag, err := s.DB.Exec(ctx, `
			UPDATE commission_reports
			SET status = $1, approved_at = $2, updated_at = NOW()
			WHERE entity_uuid = $3 AND tenant_id = $4
		`, st, approvedAt, strings.TrimSpace(req.EntityUUID), claims.TenantID)
		if err != nil || tag.RowsAffected() == 0 {
			WriteJSON(w, http.StatusNotFound, map[string]string{"error": "laporan komisi tidak ditemukan"})
			return
		}
		WriteJSON(w, http.StatusOK, map[string]any{"ok": true, "status": st})

	default:
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
	}
}

func (s *Server) HandleOwnerBranding(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "super_admin")
	if claims == nil {
		return
	}
	if r.Method == http.MethodGet {
		var logoURL, promoText string
		_ = s.DB.QueryRow(r.Context(), `
			SELECT COALESCE(branding_logo_url,''), COALESCE(tracking_promo_text,'')
			FROM tenants WHERE id = $1
		`, claims.TenantID).Scan(&logoURL, &promoText)
		WriteJSON(w, http.StatusOK, map[string]any{
			"logo_url":            logoURL,
			"tracking_promo_text": promoText,
		})
		return
	}
	if r.Method != http.MethodPut && r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	if !s.isTenantProActive(r.Context(), claims.TenantID) {
		WriteJSON(w, http.StatusPaymentRequired, map[string]string{"error": "custom branding & banner promo hanya tersedia untuk paket Pro yang masih aktif"})
		return
	}
	if err := r.ParseMultipartForm(2 << 20); err != nil {
		// Fallback JSON (text promo saja)
		var req struct {
			PromoText string `json:"tracking_promo_text"`
		}
		if err2 := ReadJSON(r, &req, 1<<20); err2 != nil {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "maksimal ukuran file 2 MB"})
			return
		}
		if _, err := s.DB.Exec(r.Context(), `UPDATE tenants SET tracking_promo_text = $1, updated_at = NOW() WHERE id = $2`, strings.TrimSpace(req.PromoText), claims.TenantID); err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal menyimpan teks promo"})
			return
		}
		WriteJSON(w, http.StatusOK, map[string]bool{"ok": true})
		return
	}

	promo := strings.TrimSpace(r.FormValue("tracking_promo_text"))
	logoURL := ""
	newLogoPath := ""
	file, _, err := r.FormFile("logo")
	if err == nil {
		defer file.Close()
		data, err := io.ReadAll(io.LimitReader(file, (2<<20)+1))
		if err != nil || len(data) > 2<<20 {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "ukuran logo maksimal 2 MB"})
			return
		}
		mime := http.DetectContentType(data)
		ext := ""
		switch mime {
		case "image/png":
			ext = ".png"
		case "image/jpeg":
			ext = ".jpg"
		case "image/webp":
			ext = ".webp"
		default:
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "hanya PNG, JPG, atau WebP yang diizinkan"})
			return
		}
		if err := os.MkdirAll(s.Cfg.UploadDir, 0755); err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal menyiapkan folder logo"})
			return
		}
		randSuffix, _ := auth.RandomHex(4)
		fname := fmt.Sprintf("tenant-%d-logo-%s%s", claims.TenantID, randSuffix, ext)
		newLogoPath = filepath.Join(s.Cfg.UploadDir, fname)
		if err := os.WriteFile(newLogoPath, data, 0644); err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal menyimpan logo"})
			return
		}
		logoURL = "/uploads/" + fname
	}

	if logoURL != "" {
		if _, err := s.DB.Exec(r.Context(), `UPDATE tenants SET tracking_promo_text = $1, branding_logo_url = $2, updated_at = NOW() WHERE id = $3`, promo, logoURL, claims.TenantID); err != nil {
			_ = os.Remove(newLogoPath)
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal memperbarui logo di database"})
			return
		}
		// Hapus file logo lama milik tenant ini agar tidak menumpuk di disk.
		if oldFiles, err := filepath.Glob(filepath.Join(s.Cfg.UploadDir, fmt.Sprintf("tenant-%d-logo*", claims.TenantID))); err == nil {
			for _, old := range oldFiles {
				if filepath.Clean(old) != filepath.Clean(newLogoPath) {
					_ = os.Remove(old)
				}
			}
		}
	} else {
		if _, err := s.DB.Exec(r.Context(), `UPDATE tenants SET tracking_promo_text = $1, updated_at = NOW() WHERE id = $2`, promo, claims.TenantID); err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal memperbarui teks promo di database"})
			return
		}
	}
	WriteJSON(w, http.StatusOK, map[string]any{"ok": true, "logo_url": logoURL})
}
