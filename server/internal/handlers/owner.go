package handlers

import (
	"context"
	"fmt"
	"html"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"simpun-laundry-api/internal/auth"
)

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
	req.Email = strings.ToLower(strings.TrimSpace(req.Email))
	if req.BusinessName == "" || req.OwnerName == "" || req.Email == "" || len(req.Password) < 6 {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "nama usaha, nama owner, email, dan password (min 6) wajib diisi"})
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
		INSERT INTO outlets (tenant_id, code, name, phone, store_key_hash, must_change_password)
		VALUES ($1,'MAIN','Cabang Utama',$2,$3,TRUE)
		RETURNING id
	`, tenantID, req.Phone, auth.SHA256Hex(storeKey)).Scan(&outletID)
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
			`, html.EscapeString(toName), html.EscapeString(biz), tid, oid, domain, domain, html.EscapeString(toEmail), sk, apkURL, apkURL)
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

	WriteJSON(w, http.StatusCreated, map[string]any{
		"token":     token,
		"tenant_id": tenantID,
		"outlet_id": outletID,
		"store_key": storeKey,
		"plan":      "free",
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
	if err := ReadJSON(r, &req, 1<<20); err != nil || req.Token == "" || len(req.NewPassword) < 6 {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "token dan password baru (min 6) wajib diisi"})
		return
	}
	tokenHash := auth.SHA256Hex(req.Token)
	var userID int64
	err := s.DB.QueryRow(r.Context(), `
		UPDATE password_reset_tokens
		SET used_at = NOW()
		WHERE token_hash = $1 AND used_at IS NULL AND expires_at > NOW()
		RETURNING owner_user_id
	`, tokenHash).Scan(&userID)
	if err != nil {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "token reset tidak valid atau kedaluwarsa"})
		return
	}
	passHash, _ := auth.HashPassword(req.NewPassword)
	_, _ = s.DB.Exec(r.Context(), `UPDATE owner_users SET password_hash = $1 WHERE id = $2`, passHash, userID)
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
	if req.PlanCode == "" {
		req.PlanCode = "pro"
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
	if req.Method == "doit" {
		pay, err := s.CreateDoitPayment(r.Context(), invoiceNo, amount, req.Rail)
		if err != nil {
			WriteJSON(w, http.StatusBadGateway, map[string]string{"error": "gagal menghubungi doit.id: " + err.Error()})
			return
		}
		if extID, ok := pay["id"].(string); ok {
			_, _ = s.DB.Exec(r.Context(), `UPDATE subscription_orders SET external_id = $1 WHERE id = $2`, extID, orderID)
		}
		checkoutURL := ""
		for _, k := range []string{"checkout_url", "payment_url", "url"} {
			if v, ok := pay[k].(string); ok && strings.TrimSpace(v) != "" {
				checkoutURL = strings.TrimSpace(v)
				break
			}
		}
		if checkoutURL == "" {
			if nested, ok := pay["data"].(map[string]any); ok {
				for _, k := range []string{"checkout_url", "payment_url", "url"} {
					if v, ok := nested[k].(string); ok && strings.TrimSpace(v) != "" {
						checkoutURL = strings.TrimSpace(v)
						break
					}
				}
			}
		}
		if checkoutURL != "" {
			resp["checkout_url"] = checkoutURL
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
	var plan, status, regSource string
	var maxOutlets int
	var expiresAt *time.Time
	err := s.DB.QueryRow(r.Context(), `
		SELECT plan, max_outlets, subscription_status, COALESCE(registration_source, 'self'), expires_at FROM tenants WHERE id = $1
	`, claims.TenantID).Scan(&plan, &maxOutlets, &status, &regSource, &expiresAt)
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
	WriteJSON(w, http.StatusOK, map[string]any{
		"plan": plan, "max_outlets": maxOutlets, "subscription_status": status,
		"registration_source": regSource, "expires_at": expiresAt, "invoices": history,
	})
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
			query = `SELECT id, code, name, COALESCE(address,''), COALESCE(phone,''), is_active, last_sync_at FROM outlets WHERE tenant_id = $1 AND id = ANY($2) ORDER BY id ASC`
			args = []any{claims.TenantID, allowed}
		} else {
			query = `SELECT id, code, name, COALESCE(address,''), COALESCE(phone,''), is_active, last_sync_at FROM outlets WHERE tenant_id = $1 ORDER BY id ASC`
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
			var code, name, addr, phone string
			var active bool
			var lastSync *time.Time
			if rows.Scan(&id, &code, &name, &addr, &phone, &active, &lastSync) == nil {
				outlets = append(outlets, map[string]any{
					"id": id, "code": code, "name": name, "address": addr,
					"phone": phone, "is_active": active, "last_sync_at": lastSync,
				})
			}
		}
		WriteJSON(w, http.StatusOK, map[string]any{"outlets": outlets})

	case http.MethodPost:
		if claims.Role == "branch_manager" {
			WriteJSON(w, http.StatusForbidden, map[string]string{"error": "hanya owner yang boleh menambah cabang"})
			return
		}
		var req struct {
			Code    string `json:"code"`
			Name    string `json:"name"`
			Address string `json:"address"`
			Phone   string `json:"phone"`
		}
		if err := ReadJSON(r, &req, 1<<20); err != nil || req.Name == "" || req.Code == "" {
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
			INSERT INTO outlets (tenant_id, code, name, address, phone, store_key_hash)
			VALUES ($1,$2,$3,$4,$5,$6) RETURNING id
		`, claims.TenantID, strings.ToUpper(strings.TrimSpace(req.Code)), req.Name, req.Address, req.Phone, auth.SHA256Hex(storeKey)).Scan(&id); err != nil {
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
		UPDATE outlets SET store_key_hash = $1, updated_at = NOW()
		WHERE id = $2 AND tenant_id = $3
	`, auth.SHA256Hex(newKey), outletID, claims.TenantID)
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

	var revenue, paymentsIn, expenses, pendingOrders, lowStock, shiftAlerts int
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
		WHERE tenant_id = $1 AND expense_date BETWEEN $2 AND $3
		  AND ($4 = 0 OR outlet_id = $4)
	`, claims.TenantID, from, to, outletFilter).Scan(&expenses)
	_ = s.DB.QueryRow(ctx, `
		SELECT COUNT(*) FROM orders
		WHERE tenant_id = $1 AND deleted_at IS NULL AND status <> 'done'
		  AND ($2 = 0 OR outlet_id = $2)
	`, claims.TenantID, outletFilter).Scan(&pendingOrders)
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
		"low_stock":      lowStock,
		"shift_alerts":   shiftAlerts,
	})
}

func (s *Server) HandleOwnerAudit(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "super_admin")
	if claims == nil {
		return
	}
	outletFilter, _ := strconv.ParseInt(r.URL.Query().Get("outlet_id"), 10, 64)
	rows, err := s.DB.Query(r.Context(), `
		SELECT entity_uuid, outlet_id, COALESCE(username,''), action, entity_type, COALESCE(entity_id,''), COALESCE(details,''), created_at
		FROM audit_logs
		WHERE tenant_id = $1 AND ($2 = 0 OR outlet_id = $2)
		ORDER BY created_at DESC LIMIT 100
	`, claims.TenantID, outletFilter)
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
	WriteJSON(w, http.StatusOK, map[string]any{"logs": logs})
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
		WriteJSON(w, http.StatusOK, map[string]any{"services": list})
	case http.MethodPost, http.MethodPut:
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
			req.EntityUUID, _ = auth.RandomHex(12)
		}
		if req.DurationDays < 1 {
			req.DurationDays = 3
		}
		_, err := s.DB.Exec(r.Context(), `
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
		if err := ReadJSON(r, &req, 1<<20); err != nil || req.Code == "" || req.Value <= 0 {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "code dan value wajib diisi"})
			return
		}
		if req.EntityUUID == "" {
			req.EntityUUID, _ = auth.RandomHex(12)
		}
		if req.DiscountType != "percent" {
			req.DiscountType = "fixed"
		}
		_, err := s.DB.Exec(r.Context(), `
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
			       c.username, c.name, c.is_active, c.updated_at
			FROM cashier_users c
			LEFT JOIN outlets o ON o.id = c.outlet_id
			WHERE c.tenant_id = $1
			ORDER BY c.name ASC
		`, claims.TenantID)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca daftar kasir"})
			return
		}
		defer rows.Close()
		list := make([]map[string]any, 0)
		for rows.Next() {
			var uuid, oname, uname, name string
			var oid int64
			var active bool
			var uAt time.Time
			if rows.Scan(&uuid, &oid, &oname, &uname, &name, &active, &uAt) == nil {
				list = append(list, map[string]any{
					"entity_uuid": uuid, "outlet_id": oid, "outlet_name": oname,
					"username": uname, "name": name, "is_active": active, "updated_at": uAt,
				})
			}
		}
		WriteJSON(w, http.StatusOK, map[string]any{"cashiers": list})

	case http.MethodPost:
		var plan string
		_ = s.DB.QueryRow(ctx, `SELECT plan FROM tenants WHERE id = $1`, claims.TenantID).Scan(&plan)
		if plan != "pro" {
			WriteJSON(w, http.StatusPaymentRequired, map[string]string{"error": "Kelola Kasir lintas cabang hanya tersedia untuk paket Pro"})
			return
		}
		var req struct {
			EntityUUID string `json:"entity_uuid"`
			OutletID   int64  `json:"outlet_id"` // 0 = semua cabang
			Name       string `json:"name"`
			Username   string `json:"username"`
			Password   string `json:"password"`
			IsActive   *bool  `json:"is_active"`
		}
		if err := ReadJSON(r, &req, 1<<20); err != nil {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
			return
		}
		req.Name = strings.TrimSpace(req.Name)
		req.Username = strings.ToLower(strings.TrimSpace(req.Username))
		if req.Name == "" || len(req.Username) < 3 {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "nama dan username (min 3 karakter) wajib diisi"})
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
			if len(req.Password) < 6 {
				WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "password kasir minimal 6 karakter"})
				return
			}
			req.EntityUUID, _ = auth.RandomHex(12)
			hash, err := auth.HashPasswordForMobile(req.Password)
			if err != nil {
				WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal hash password"})
				return
			}
			if _, err := s.DB.Exec(ctx, `
				INSERT INTO cashier_users (entity_uuid, tenant_id, outlet_id, username, password_hash, name, is_active, updated_at)
				VALUES ($1,$2,$3,$4,$5,$6,$7,NOW())
			`, req.EntityUUID, claims.TenantID, outletPtr, req.Username, hash, req.Name, isActive); err != nil {
				WriteJSON(w, http.StatusConflict, map[string]string{"error": "username kasir sudah digunakan"})
				return
			}
			WriteJSON(w, http.StatusCreated, map[string]any{"ok": true, "entity_uuid": req.EntityUUID})
			return
		}
		// Update existing cashier
		if req.Password != "" {
			if len(req.Password) < 6 {
				WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "password baru minimal 6 karakter"})
				return
			}
			hash, _ := auth.HashPasswordForMobile(req.Password)
			_, err := s.DB.Exec(ctx, `
				UPDATE cashier_users SET outlet_id = $1, name = $2, password_hash = $3, is_active = $4, updated_at = NOW()
				WHERE entity_uuid = $5 AND tenant_id = $6
			`, outletPtr, req.Name, hash, isActive, req.EntityUUID, claims.TenantID)
			if err != nil {
				WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal memperbarui kasir"})
				return
			}
		} else {
			_, err := s.DB.Exec(ctx, `
				UPDATE cashier_users SET outlet_id = $1, name = $2, is_active = $3, updated_at = NOW()
				WHERE entity_uuid = $4 AND tenant_id = $5
			`, outletPtr, req.Name, isActive, req.EntityUUID, claims.TenantID)
			if err != nil {
				WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal memperbarui kasir"})
				return
			}
		}
		WriteJSON(w, http.StatusOK, map[string]any{"ok": true, "entity_uuid": req.EntityUUID})

	case http.MethodPatch:
		var req struct {
			EntityUUID string `json:"entity_uuid"`
			IsActive   bool   `json:"is_active"`
		}
		if err := ReadJSON(r, &req, 1<<16); err != nil || req.EntityUUID == "" {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "entity_uuid wajib diisi"})
			return
		}
		if req.IsActive {
			var plan string
			_ = s.DB.QueryRow(ctx, `SELECT plan FROM tenants WHERE id = $1`, claims.TenantID).Scan(&plan)
			if plan != "pro" {
				WriteJSON(w, http.StatusPaymentRequired, map[string]string{"error": "Mengaktifkan kembali kasir lintas cabang hanya tersedia untuk paket Pro"})
				return
			}
		}
		tag, err := s.DB.Exec(ctx, `
			UPDATE cashier_users SET is_active = $1, updated_at = NOW()
			WHERE entity_uuid = $2 AND tenant_id = $3
		`, req.IsActive, req.EntityUUID, claims.TenantID)
		if err != nil || tag.RowsAffected() == 0 {
			WriteJSON(w, http.StatusNotFound, map[string]string{"error": "kasir tidak ditemukan"})
			return
		}
		WriteJSON(w, http.StatusOK, map[string]any{"ok": true})

	default:
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
	}
}

func (s *Server) HandleOwnerBranding(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "super_admin")
	if claims == nil {
		return
	}
	if r.Method != http.MethodPut && r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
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
		_, _ = s.DB.Exec(r.Context(), `UPDATE tenants SET tracking_promo_text = $1, updated_at = NOW() WHERE id = $2`, req.PromoText, claims.TenantID)
		WriteJSON(w, http.StatusOK, map[string]bool{"ok": true})
		return
	}

	promo := strings.TrimSpace(r.FormValue("tracking_promo_text"))
	logoURL := ""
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
		_ = os.MkdirAll(s.Cfg.UploadDir, 0755)
		fname := fmt.Sprintf("tenant-%d-logo%s", claims.TenantID, ext)
		if err := os.WriteFile(filepath.Join(s.Cfg.UploadDir, fname), data, 0644); err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal menyimpan logo"})
			return
		}
		logoURL = "/uploads/" + fname
	}

	if logoURL != "" {
		_, _ = s.DB.Exec(r.Context(), `UPDATE tenants SET tracking_promo_text = $1, branding_logo_url = $2, updated_at = NOW() WHERE id = $3`, promo, logoURL, claims.TenantID)
	} else {
		_, _ = s.DB.Exec(r.Context(), `UPDATE tenants SET tracking_promo_text = $1, updated_at = NOW() WHERE id = $2`, promo, claims.TenantID)
	}
	WriteJSON(w, http.StatusOK, map[string]any{"ok": true, "logo_url": logoURL})
}
