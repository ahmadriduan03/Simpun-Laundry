package handlers

import (
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"simpun-laundry-api/internal/auth"
)

func (s *Server) HandleAdminOverview(w http.ResponseWriter, r *http.Request) {
	if s.RequireRole(w, r, "super_admin") == nil {
		return
	}
	ctx := r.Context()
	var totalTenants, proActive, totalOutlets, expiringSoon int
	_ = s.DB.QueryRow(ctx, `SELECT COUNT(*) FROM tenants`).Scan(&totalTenants)
	_ = s.DB.QueryRow(ctx, `SELECT COUNT(*) FROM tenants WHERE plan = 'pro' AND subscription_status = 'active' AND (expires_at IS NULL OR expires_at > NOW())`).Scan(&proActive)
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

	// Tren pendapatan real per bulan (maksimal 6 bulan terakhir yang memiliki transaksi lunas).
	monthNames := map[string]string{
		"01": "Jan", "02": "Feb", "03": "Mar", "04": "Apr",
		"05": "Mei", "06": "Jun", "07": "Jul", "08": "Agu",
		"09": "Sep", "10": "Okt", "11": "Nov", "12": "Des",
	}
	rows, err := s.DB.Query(ctx, `
		SELECT TO_CHAR(DATE_TRUNC('month', COALESCE(paid_at, created_at)), 'YYYY-MM') AS ym,
		       COALESCE(SUM(amount), 0) AS total
		FROM subscription_orders
		WHERE status = 'paid'
		  AND COALESCE(paid_at, created_at) >= DATE_TRUNC('month', NOW()) - INTERVAL '5 months'
		GROUP BY ym
		ORDER BY ym ASC
	`)
	monthly := make([]map[string]any, 0)
	if err == nil {
		defer rows.Close()
		for rows.Next() {
			var ym string
			var total int
			if rows.Scan(&ym, &total) == nil {
				label := ym
				if parts := strings.Split(ym, "-"); len(parts) == 2 {
					if m, ok := monthNames[parts[1]]; ok {
						label = m + " " + parts[0]
					}
				}
				monthly = append(monthly, map[string]any{
					"month":  ym,
					"label":  label,
					"amount": total,
				})
			}
		}
	}

	WriteJSON(w, http.StatusOK, map[string]any{
		"total_revenue":      totalPaid,
		"this_month_revenue": thisMonth,
		"pending_invoices":   pendingCount,
		"monthly_revenue":    monthly,
	})
}

func (s *Server) HandleAdminTenants(w http.ResponseWriter, r *http.Request) {
	if s.RequireRole(w, r, "super_admin") == nil {
		return
	}
	switch r.Method {
	case http.MethodGet:
		rows, err := s.DB.Query(r.Context(), `
			SELECT t.id, t.name, t.owner_name, t.owner_email, COALESCE(t.owner_phone,''), t.plan,
			       t.max_outlets,
			       (SELECT COUNT(*) FROM outlets o WHERE o.tenant_id = t.id AND o.is_active = TRUE) AS outlet_count,
			       t.subscription_status, COALESCE(t.registration_source, 'self'), t.expires_at, t.created_at
			FROM tenants t ORDER BY t.created_at DESC LIMIT 200
		`)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca tenants"})
			return
		}
		defer rows.Close()
		list := make([]map[string]any, 0)
		for rows.Next() {
			var id int64
			var name, oname, email, phone, plan, status, regSource string
			var maxO, outletCount int
			var exp *time.Time
			var cAt time.Time
			if rows.Scan(&id, &name, &oname, &email, &phone, &plan, &maxO, &outletCount, &status, &regSource, &exp, &cAt) == nil {
				list = append(list, map[string]any{
					"id": id, "name": name, "owner_name": oname, "owner_email": email, "owner_phone": phone,
					"plan": plan, "max_outlets": maxO, "outlet_count": outletCount, "subscription_status": status,
					"registration_source": regSource, "expires_at": exp, "created_at": cAt,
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
		req.Plan = strings.ToLower(strings.TrimSpace(req.Plan))
		req.SubscriptionStatus = strings.ToLower(strings.TrimSpace(req.SubscriptionStatus))
		if req.Plan != "" && req.Plan != "free" && req.Plan != "pro" {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "plan hanya boleh free atau pro"})
			return
		}
		if req.SubscriptionStatus != "" && req.SubscriptionStatus != "trial" && req.SubscriptionStatus != "active" && req.SubscriptionStatus != "pending_payment" && req.SubscriptionStatus != "suspended" {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "subscription_status tidak valid"})
			return
		}
		if req.ExtendDays < 0 || req.ExtendDays > 3650 {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "extend_days harus antara 0 sampai 3650 hari"})
			return
		}
		if req.MaxOutlets < 0 {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "max_outlets tidak boleh negatif"})
			return
		}
		if req.ExtendDays > 0 {
			if _, err := s.DB.Exec(r.Context(), `
				UPDATE tenants SET
					plan = 'pro',
					max_outlets = GREATEST(max_outlets, 5),
					subscription_status = 'active',
					expires_at = GREATEST(COALESCE(expires_at, NOW()), NOW()) + ($1 || ' days')::INTERVAL,
					updated_at = NOW()
				WHERE id = $2
			`, fmt.Sprintf("%d", req.ExtendDays), req.TenantID); err != nil {
				WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal memperpanjang masa aktif"})
				return
			}
		}
		if req.Plan != "" || req.SubscriptionStatus != "" || req.MaxOutlets > 0 {
			if _, err := s.DB.Exec(r.Context(), `
				UPDATE tenants SET
					plan = COALESCE(NULLIF($1,''), plan),
					subscription_status = COALESCE(NULLIF($2,''), subscription_status),
					max_outlets = CASE WHEN $3 > 0 THEN $3 ELSE max_outlets END,
					updated_at = NOW()
				WHERE id = $4
			`, req.Plan, req.SubscriptionStatus, req.MaxOutlets, req.TenantID); err != nil {
				WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal memperbarui data tenant"})
				return
			}
		}
		WriteJSON(w, http.StatusOK, map[string]bool{"ok": true})

	default:
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
	}
}

// HandleAdminCreateTenant registers a new owner directly from Super Admin (bypass self-register).
// Does NOT send email automatically; returns raw credentials, store_key, and invoice for .txt download.
func (s *Server) HandleAdminCreateTenant(w http.ResponseWriter, r *http.Request) {
	if s.RequireRole(w, r, "super_admin") == nil {
		return
	}
	if r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}

	var bizName, ownerName, email, phone, password, plan, cycle, proofURL, savedProofPath string
	var amount int
	var markPaid bool
	var txCommitted bool
	defer func() {
		if !txCommitted && savedProofPath != "" {
			_ = os.Remove(savedProofPath)
		}
	}()

	ct := strings.ToLower(r.Header.Get("Content-Type"))
	if strings.HasPrefix(ct, "multipart/form-data") {
		if err := r.ParseMultipartForm(2 << 20); err != nil {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "ukuran file bukti bayar maksimal 2 MB"})
			return
		}
		bizName = strings.TrimSpace(r.FormValue("business_name"))
		ownerName = strings.TrimSpace(r.FormValue("owner_name"))
		email = strings.ToLower(strings.TrimSpace(r.FormValue("email")))
		phone = strings.TrimSpace(r.FormValue("phone"))
		password = r.FormValue("password")
		plan = strings.TrimSpace(r.FormValue("plan"))
		cycle = strings.TrimSpace(r.FormValue("billing_cycle"))
		amount, _ = strconv.Atoi(strings.TrimSpace(r.FormValue("amount")))
		markPaid = r.FormValue("mark_paid") == "true" || r.FormValue("mark_paid") == "1"

		if file, _, err := r.FormFile("payment_proof"); err == nil {
			defer file.Close()
			data, err := io.ReadAll(io.LimitReader(file, (2<<20)+1))
			if err != nil || len(data) > 2<<20 {
				WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "ukuran bukti bayar maksimal 2 MB"})
				return
			}
			ext := ""
			switch http.DetectContentType(data) {
			case "image/png":
				ext = ".png"
			case "image/jpeg":
				ext = ".jpg"
			case "image/webp":
				ext = ".webp"
			case "application/pdf":
				ext = ".pdf"
			default:
				WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "bukti bayar harus PNG, JPG, WebP, atau PDF"})
				return
			}
			privateDir := filepath.Join(s.Cfg.UploadDir, "private")
			_ = os.MkdirAll(privateDir, 0700)
			randName, _ := auth.RandomHex(6)
			fname := fmt.Sprintf("payment-%s%s", randName, ext)
			fullProofPath := filepath.Join(privateDir, fname)
			if err := os.WriteFile(fullProofPath, data, 0600); err != nil {
				WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal menyimpan file bukti bayar"})
				return
			}
			savedProofPath = fullProofPath
			proofURL = "/api/v1/admin/uploads/" + fname
		}
	} else {
		var req struct {
			BusinessName string `json:"business_name"`
			OwnerName    string `json:"owner_name"`
			Email        string `json:"email"`
			Phone        string `json:"phone"`
			Password     string `json:"password"`
			Plan         string `json:"plan"`
			BillingCycle string `json:"billing_cycle"`
			Amount       int    `json:"amount"`
			MarkPaid     bool   `json:"mark_paid"`
		}
		if err := ReadJSON(r, &req, 1<<20); err != nil {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
			return
		}
		bizName = strings.TrimSpace(req.BusinessName)
		ownerName = strings.TrimSpace(req.OwnerName)
		email = strings.ToLower(strings.TrimSpace(req.Email))
		phone = strings.TrimSpace(req.Phone)
		password = req.Password
		plan = strings.TrimSpace(req.Plan)
		cycle = strings.TrimSpace(req.BillingCycle)
		amount = req.Amount
		markPaid = req.MarkPaid
	}

	if bizName == "" || ownerName == "" || email == "" {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "nama usaha, nama owner, dan email wajib diisi"})
		return
	}
	if password == "" {
		password, _ = auth.GenerateTempPassword(10)
	}
	if len(password) < 6 || len(password) > 128 {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "password harus 6-128 karakter"})
		return
	}
	if plan != "pro" {
		plan = "free"
	}
	if cycle != "yearly" {
		cycle = "monthly"
	}

	ctx := r.Context()
	passHash, err := auth.HashPassword(password)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal hash password"})
		return
	}
	storeKey, err := auth.GenerateStoreKey()
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal generate store_key"})
		return
	}

	maxOutlets := 1
	if plan == "pro" {
		var mp, yp int
		_ = s.DB.QueryRow(ctx, `SELECT monthly_price, yearly_price, max_outlets FROM plans WHERE code = 'pro'`).Scan(&mp, &yp, &maxOutlets)
		if maxOutlets < 1 {
			maxOutlets = 5
		}
		if amount <= 0 {
			if cycle == "yearly" {
				amount = yp
			} else {
				amount = mp
			}
		}
	}

	subStatus := "active"
	activePlan := "free"
	var expiresAt *time.Time
	invoiceStatus := "paid"
	if plan == "pro" {
		if markPaid {
			activePlan = "pro"
			subStatus = "active"
			days := 30
			if cycle == "yearly" {
				days = 365
			}
			exp := time.Now().Add(time.Duration(days) * 24 * time.Hour)
			expiresAt = &exp
			invoiceStatus = "paid"
		} else {
			activePlan = "free"
			subStatus = "pending_payment"
			invoiceStatus = "pending"
		}
	}

	suffix, _ := auth.RandomHex(2)
	invoiceNo := fmt.Sprintf("INV-ADM-%s-%s", time.Now().Format("20060102"), strings.ToUpper(suffix))

	tx, err := s.DB.BeginTx(ctx, pgx.TxOptions{})
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal memulai transaksi"})
		return
	}
	defer func() { _ = tx.Rollback(ctx) }()

	var tenantID, outletID int64
	err = tx.QueryRow(ctx, `
		INSERT INTO tenants (name, owner_name, owner_email, owner_phone, plan, max_outlets, subscription_status, registration_source, expires_at)
		VALUES ($1,$2,$3,$4,$5,$6,$7,'admin_bypass',$8)
		RETURNING id
	`, bizName, ownerName, email, phone, activePlan, maxOutlets, subStatus, expiresAt).Scan(&tenantID)
	if err != nil {
		WriteJSON(w, http.StatusConflict, map[string]string{"error": "email sudah terdaftar"})
		return
	}

	_, err = tx.Exec(ctx, `
		INSERT INTO owner_users (tenant_id, name, email, password_hash, role)
		VALUES ($1,$2,$3,$4,'owner')
	`, tenantID, ownerName, email, passHash)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membuat akun owner"})
		return
	}

	err = tx.QueryRow(ctx, `
		INSERT INTO outlets (tenant_id, code, name, phone, store_key_hash, store_key_plain, must_change_password)
		VALUES ($1,'MAIN','Cabang Utama',$2,$3,$4,TRUE)
		RETURNING id
	`, tenantID, phone, auth.SHA256Hex(storeKey), storeKey).Scan(&outletID)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membuat cabang utama"})
		return
	}

	var paidAt *time.Time
	if invoiceStatus == "paid" {
		now := time.Now()
		paidAt = &now
	}
	_, err = tx.Exec(ctx, `
		INSERT INTO subscription_orders (invoice_no, tenant_id, plan_code, billing_cycle, amount, method, status, payment_proof_url, paid_at)
		VALUES ($1,$2,$3,$4,$5,'manual',$6,$7,$8)
	`, invoiceNo, tenantID, plan, cycle, amount, invoiceStatus, proofURL, paidAt)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal mencatat invoice"})
		return
	}

	if err := tx.Commit(ctx); err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal menyimpan data pendaftaran"})
		return
	}
	txCommitted = true

	domain := s.ActiveDomain(r)
	WriteJSON(w, http.StatusCreated, map[string]any{
		"ok":                true,
		"tenant_id":         tenantID,
		"outlet_id":         outletID,
		"business_name":     bizName,
		"owner_name":        ownerName,
		"email":             email,
		"phone":             phone,
		"password":          password,
		"store_key":         storeKey,
		"plan":              plan,
		"active_plan":       activePlan,
		"billing_cycle":     cycle,
		"amount":            amount,
		"invoice_no":        invoiceNo,
		"invoice_status":    invoiceStatus,
		"payment_proof_url": proofURL,
		"expires_at":        expiresAt,
		"dashboard_url":     fmt.Sprintf("https://cabang.%s/login.html", domain),
		"pickup_all_url":    fmt.Sprintf("https://track.%s/jemput/?tenant=%d", domain, tenantID),
		"pickup_outlet_url": fmt.Sprintf("https://track.%s/jemput/?tenant=%d&outlet=%d", domain, tenantID, outletID),
		"email_sent":        false,
	})
}

func (s *Server) HandleAdminPurchases(w http.ResponseWriter, r *http.Request) {
	if s.RequireRole(w, r, "super_admin") == nil {
		return
	}
	rows, err := s.DB.Query(r.Context(), `
		SELECT so.id, so.invoice_no, t.name, so.plan_code, so.billing_cycle, so.amount, so.method, so.status, COALESCE(so.payment_proof_url,''), so.created_at, so.paid_at, so.email_sent_at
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
		var inv, tname, plan, cycle, method, status, proofURL string
		var amt int
		var cAt time.Time
		var pAt, eAt *time.Time
		if rows.Scan(&id, &inv, &tname, &plan, &cycle, &amt, &method, &status, &proofURL, &cAt, &pAt, &eAt) == nil {
			list = append(list, map[string]any{
				"id": id, "invoice_no": inv, "tenant_name": tname, "plan_code": plan,
				"billing_cycle": cycle, "amount": amt, "method": method, "status": status,
				"payment_proof_url": proofURL, "created_at": cAt, "paid_at": pAt, "email_sent_at": eAt,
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

// HandleAdminCancelPurchase menandai invoice 'pending' menjadi 'expired' tanpa menghapus riwayat.
// Invoice yang sudah 'paid' tidak boleh dibatalkan.
func (s *Server) HandleAdminCancelPurchase(w http.ResponseWriter, r *http.Request) {
	if s.RequireRole(w, r, "super_admin") == nil {
		return
	}
	if r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	inv := strings.TrimPrefix(r.URL.Path, "/api/v1/admin/purchases/")
	inv = strings.TrimSuffix(inv, "/cancel")
	inv = strings.TrimSpace(inv)
	if inv == "" || strings.Contains(inv, "/") {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "invoice_no tidak valid"})
		return
	}
	ctx := r.Context()
	tx, err := s.DB.BeginTx(ctx, pgx.TxOptions{})
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal memulai transaksi"})
		return
	}
	defer func() { _ = tx.Rollback(ctx) }()

	var status string
	var tenantID int64
	if err := tx.QueryRow(ctx, `SELECT status, tenant_id FROM subscription_orders WHERE invoice_no = $1 FOR UPDATE`, inv).Scan(&status, &tenantID); err != nil {
		WriteJSON(w, http.StatusNotFound, map[string]string{"error": "invoice tidak ditemukan"})
		return
	}
	if status != "pending" {
		WriteJSON(w, http.StatusConflict, map[string]string{"error": "hanya invoice berstatus pending yang dapat dibatalkan"})
		return
	}
	if _, err := tx.Exec(ctx, `UPDATE subscription_orders SET status = 'expired' WHERE invoice_no = $1 AND status = 'pending'`, inv); err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membatalkan invoice"})
		return
	}
	// Jika tenant masih 'free' & pending_payment tanpa tagihan pending lain, kembalikan ke 'active'.
	_, _ = tx.Exec(ctx, `
		UPDATE tenants SET subscription_status = 'active', updated_at = NOW()
		WHERE id = $1 AND plan = 'free' AND subscription_status = 'pending_payment'
		  AND NOT EXISTS (SELECT 1 FROM subscription_orders WHERE tenant_id = $1 AND status = 'pending')
	`, tenantID)
	if err := tx.Commit(ctx); err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal menyimpan pembatalan"})
		return
	}
	WriteJSON(w, http.StatusOK, map[string]any{"ok": true, "invoice_no": inv, "status": "expired"})
}

// HandleAdminDeletePurchase menghapus invoice non-lunas (pending/expired) beserta file bukti bayarnya.
// Invoice berstatus 'paid' selalu ditolak agar histori pendapatan tetap akurat.
func (s *Server) HandleAdminDeletePurchase(w http.ResponseWriter, r *http.Request) {
	if s.RequireRole(w, r, "super_admin") == nil {
		return
	}
	if r.Method != http.MethodDelete {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	inv := strings.TrimSpace(strings.TrimPrefix(r.URL.Path, "/api/v1/admin/purchases/"))
	if inv == "" || strings.Contains(inv, "/") {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "invoice_no tidak valid"})
		return
	}
	ctx := r.Context()
	tx, err := s.DB.BeginTx(ctx, pgx.TxOptions{})
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal memulai transaksi"})
		return
	}
	defer func() { _ = tx.Rollback(ctx) }()

	var status, proofURL string
	var tenantID int64
	if err := tx.QueryRow(ctx, `SELECT status, COALESCE(payment_proof_url,''), tenant_id FROM subscription_orders WHERE invoice_no = $1 FOR UPDATE`, inv).Scan(&status, &proofURL, &tenantID); err != nil {
		WriteJSON(w, http.StatusNotFound, map[string]string{"error": "invoice tidak ditemukan"})
		return
	}
	if status == "paid" {
		WriteJSON(w, http.StatusConflict, map[string]string{"error": "invoice yang sudah lunas tidak boleh dihapus"})
		return
	}
	if _, err := tx.Exec(ctx, `DELETE FROM subscription_orders WHERE invoice_no = $1 AND status <> 'paid'`, inv); err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal menghapus invoice"})
		return
	}
	_, _ = tx.Exec(ctx, `
		UPDATE tenants SET subscription_status = 'active', updated_at = NOW()
		WHERE id = $1 AND plan = 'free' AND subscription_status = 'pending_payment'
		  AND NOT EXISTS (SELECT 1 FROM subscription_orders WHERE tenant_id = $1 AND status = 'pending')
	`, tenantID)
	if err := tx.Commit(ctx); err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal menyelesaikan penghapusan"})
		return
	}
	// Hapus file bukti bayar privat jika valid & tidak dipakai lagi oleh invoice lain.
	if strings.HasPrefix(proofURL, "/api/v1/admin/uploads/") {
		fname := strings.TrimPrefix(proofURL, "/api/v1/admin/uploads/")
		if safePaymentProofRe.MatchString(fname) {
			_ = os.Remove(filepath.Join(s.Cfg.UploadDir, "private", fname))
		}
	}
	WriteJSON(w, http.StatusOK, map[string]any{"ok": true, "invoice_no": inv})
}

// HandleAdminResendPurchaseEmail mengirim ulang email aktivasi untuk invoice berstatus 'paid'.
func (s *Server) HandleAdminResendPurchaseEmail(w http.ResponseWriter, r *http.Request) {
	if s.RequireRole(w, r, "super_admin") == nil {
		return
	}
	if r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	inv := strings.TrimPrefix(r.URL.Path, "/api/v1/admin/purchases/")
	inv = strings.TrimSuffix(inv, "/resend-email")
	inv = strings.TrimSpace(inv)
	if inv == "" || strings.Contains(inv, "/") {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "invoice_no tidak valid"})
		return
	}
	ctx := r.Context()
	var orderID, tenantID int64
	var planCode, status, tenantName, ownerName, ownerEmail string
	var amount int
	var expiresAt *time.Time
	err := s.DB.QueryRow(ctx, `
		SELECT so.id, so.tenant_id, so.plan_code, so.amount, so.status,
		       t.name, t.owner_name, t.owner_email, t.expires_at
		FROM subscription_orders so
		JOIN tenants t ON t.id = so.tenant_id
		WHERE so.invoice_no = $1
	`, inv).Scan(&orderID, &tenantID, &planCode, &amount, &status, &tenantName, &ownerName, &ownerEmail, &expiresAt)
	if err != nil {
		WriteJSON(w, http.StatusNotFound, map[string]string{"error": "invoice tidak ditemukan"})
		return
	}
	if status != "paid" {
		WriteJSON(w, http.StatusConflict, map[string]string{"error": "email aktivasi hanya dapat dikirim untuk invoice berstatus lunas"})
		return
	}
	if err := s.sendSubscriptionEmail(ctx, orderID, tenantID, inv, planCode, amount, tenantName, ownerName, ownerEmail, expiresAt); err != nil {
		WriteJSON(w, http.StatusBadGateway, map[string]string{"error": "gagal mengirim email via Brevo: " + err.Error()})
		return
	}
	WriteJSON(w, http.StatusOK, map[string]any{"ok": true, "invoice_no": inv, "to_email": ownerEmail})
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
		if err := ReadJSON(r, &req, 1<<20); err != nil {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
			return
		}
		req.Code = strings.ToLower(strings.TrimSpace(req.Code))
		req.Name = strings.TrimSpace(req.Name)
		if req.Code == "" || req.Name == "" {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "code dan name paket wajib diisi"})
			return
		}
		if req.MonthlyPrice < 0 || req.YearlyPrice < 0 {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "harga paket tidak boleh negatif"})
			return
		}
		if req.MaxOutlets < 1 {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "max_outlets minimal 1"})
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
		provider := s.GetSetting(r.Context(), "doit_provider", "doit")
		if provider != "manual" {
			provider = "doit"
		}
		mode := s.GetSetting(r.Context(), "doit_mode", "sandbox")
		if mode != "production" {
			mode = "sandbox"
		}
		WriteJSON(w, http.StatusOK, map[string]any{
			"doit_provider":      provider,
			"doit_mode":          mode,
			"doit_base_url":      s.GetSetting(r.Context(), "doit_base_url", s.Cfg.DoitBaseURL),
			"has_api_key":        s.GetSetting(r.Context(), "doit_api_key", s.Cfg.DoitAPIKey) != "",
			"has_webhook_secret": s.GetSetting(r.Context(), "doit_webhook_secret", s.Cfg.DoitWebhookSecret) != "",
			"manual_bank_info":   s.GetSetting(r.Context(), "manual_bank_info", ""),
			"admin_whatsapp":     s.GetSetting(r.Context(), "admin_whatsapp", "6285248481527"),
		})
	case http.MethodPut:
		var req map[string]string
		if err := ReadJSON(r, &req, 1<<20); err != nil {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
			return
		}
		if v := strings.TrimSpace(req["doit_base_url"]); v != "" && !isSafeExternalHTTPSURL(v) {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "doit_base_url harus URL https:// publik yang valid"})
			return
		}
		if p := strings.ToLower(strings.TrimSpace(req["doit_provider"])); p == "doit" || p == "manual" {
			_, _ = s.DB.Exec(r.Context(), `
				INSERT INTO platform_settings (key, value, updated_at) VALUES ('doit_provider',$1,NOW())
				ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = NOW()
			`, p)
		}
		if m := strings.ToLower(strings.TrimSpace(req["doit_mode"])); m == "sandbox" || m == "production" {
			_, _ = s.DB.Exec(r.Context(), `
				INSERT INTO platform_settings (key, value, updated_at) VALUES ('doit_mode',$1,NOW())
				ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = NOW()
			`, m)
		}
		for _, k := range []string{"doit_base_url", "doit_api_key", "doit_webhook_secret"} {
			if v := strings.TrimSpace(req[k]); v != "" {
				_, _ = s.DB.Exec(r.Context(), `
					INSERT INTO platform_settings (key, value, updated_at) VALUES ($1,$2,NOW())
					ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = NOW()
				`, k, v)
			}
		}
		if rawBank, ok := req["manual_bank_info"]; ok {
			_, _ = s.DB.Exec(r.Context(), `
				INSERT INTO platform_settings (key, value, updated_at) VALUES ('manual_bank_info',$1,NOW())
				ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = NOW()
			`, strings.TrimSpace(rawBank))
		}
		if rawWA, ok := req["admin_whatsapp"]; ok {
			var digits strings.Builder
			for _, r := range rawWA {
				if r >= '0' && r <= '9' {
					digits.WriteRune(r)
				}
			}
			wa := digits.String()
			if strings.HasPrefix(wa, "0") {
				wa = "62" + wa[1:]
			}
			if wa != "" {
				_, _ = s.DB.Exec(r.Context(), `
					INSERT INTO platform_settings (key, value, updated_at) VALUES ('admin_whatsapp',$1,NOW())
					ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = NOW()
				`, wa)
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
		if v := strings.TrimSpace(req["brevo_base_url"]); v != "" && !isSafeExternalHTTPSURL(v) {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "brevo_base_url harus URL https:// publik yang valid"})
			return
		}
		if v := strings.TrimSpace(req["apk_download_url"]); v != "" && !strings.HasPrefix(v, "https://") && !strings.HasPrefix(v, "http://") {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "apk_download_url harus diawali https:// atau http://"})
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

// HandleAdminTestEmail sends a live test email using the configured Brevo API settings.
func (s *Server) HandleAdminTestEmail(w http.ResponseWriter, r *http.Request) {
	if s.RequireRole(w, r, "super_admin") == nil {
		return
	}
	if r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	var req struct {
		ToEmail string `json:"to_email"`
	}
	_ = ReadJSON(r, &req, 64<<10)
	toEmail := strings.TrimSpace(req.ToEmail)
	if toEmail == "" {
		toEmail = strings.TrimSpace(s.GetSetting(r.Context(), "brevo_sender_email", s.Cfg.BrevoSenderEmail))
	}
	if toEmail == "" || !strings.Contains(toEmail, "@") {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "alamat email tujuan tidak valid"})
		return
	}
	htmlBody := "<p>Halo Admin,</p><p>Ini adalah email uji coba dari <strong>Panel Super Admin Simpun</strong>. Konfigurasi Brevo API Anda aktif dan siap mengirim email transaksional.</p>"
	if err := s.SendBrevoEmail(r.Context(), toEmail, "Admin Simpun", "Test Koneksi Email Simpun (Brevo)", htmlBody); err != nil {
		WriteJSON(w, http.StatusBadGateway, map[string]string{"error": "gagal mengirim email via Brevo: " + err.Error()})
		return
	}
	WriteJSON(w, http.StatusOK, map[string]any{"ok": true, "to_email": toEmail})
}

// HandleAdminSettingsAppVersion manages APK release metadata stored in platform_settings.
func (s *Server) HandleAdminSettingsAppVersion(w http.ResponseWriter, r *http.Request) {
	if s.RequireRole(w, r, "super_admin") == nil {
		return
	}
	ctx := r.Context()
	switch r.Method {
	case http.MethodGet:
		buildNum, _ := strconv.Atoi(s.GetSetting(ctx, "app_build_number", "1"))
		if buildNum < 1 {
			buildNum = 1
		}
		WriteJSON(w, http.StatusOK, map[string]any{
			"latest_version": s.GetSetting(ctx, "app_latest_version", "1.0.0"),
			"build_number":   buildNum,
			"download_url":   s.GetSetting(ctx, "apk_download_url", s.Cfg.APKDownloadURL),
			"changelog":      s.GetSetting(ctx, "app_changelog", ""),
			"force_update":   s.GetSetting(ctx, "app_force_update", "false") == "true",
			"web_version":    s.GetSetting(ctx, "web_version", "1.0.0"),
			"web_changelog":  s.GetSetting(ctx, "web_changelog", ""),
		})
	case http.MethodPut:
		var req struct {
			LatestVersion string `json:"latest_version"`
			BuildNumber   int    `json:"build_number"`
			DownloadURL   string `json:"download_url"`
			Changelog     string `json:"changelog"`
			ForceUpdate   bool   `json:"force_update"`
			WebVersion    string `json:"web_version"`
			WebChangelog  string `json:"web_changelog"`
		}
		if err := ReadJSON(r, &req, 1<<20); err != nil {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
			return
		}
		if strings.TrimSpace(req.LatestVersion) == "" && strings.TrimSpace(req.WebVersion) == "" {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "latest_version atau web_version wajib diisi"})
			return
		}
		if req.BuildNumber < 1 {
			req.BuildNumber = 1
		}
		forceStr := "false"
		if req.ForceUpdate {
			forceStr = "true"
		}
		pairs := map[string]string{
			"app_changelog":    strings.TrimSpace(req.Changelog),
			"app_force_update": forceStr,
		}
		if v := strings.TrimSpace(req.LatestVersion); v != "" {
			pairs["app_latest_version"] = v
			pairs["app_build_number"] = strconv.Itoa(req.BuildNumber)
		}
		if wv := strings.TrimSpace(req.WebVersion); wv != "" {
			pairs["web_version"] = wv
			pairs["web_changelog"] = strings.TrimSpace(req.WebChangelog)
		}
		if u := strings.TrimSpace(req.DownloadURL); u != "" {
			parsed, err := url.Parse(u)
			if err != nil || (parsed.Scheme != "https" && parsed.Scheme != "http") || parsed.Host == "" {
				WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "download_url harus berupa URL https:// atau http:// yang valid"})
				return
			}
			pairs["apk_download_url"] = u
		}
		for k, v := range pairs {
			_, _ = s.DB.Exec(ctx, `
				INSERT INTO platform_settings (key, value, updated_at) VALUES ($1,$2,NOW())
				ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = NOW()
			`, k, v)
		}
		WriteJSON(w, http.StatusOK, map[string]bool{"ok": true})
	default:
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
	}
}

var safePaymentProofRe = regexp.MustCompile(`^payment-[a-f0-9]{12}\.(png|jpg|webp|pdf)$`)

// HandleAdminUploadFile serves private payment proof files exclusively to authenticated super_admin.
func (s *Server) HandleAdminUploadFile(w http.ResponseWriter, r *http.Request) {
	if s.RequireRole(w, r, "super_admin") == nil {
		return
	}
	if r.Method != http.MethodGet {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	fname := strings.TrimPrefix(r.URL.Path, "/api/v1/admin/uploads/")
	if !safePaymentProofRe.MatchString(fname) {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "nama file tidak valid"})
		return
	}
	fullPath := filepath.Join(s.Cfg.UploadDir, "private", fname)
	data, err := os.ReadFile(fullPath)
	if err != nil {
		WriteJSON(w, http.StatusNotFound, map[string]string{"error": "file bukti bayar tidak ditemukan"})
		return
	}
	ct := "application/octet-stream"
	switch strings.ToLower(filepath.Ext(fname)) {
	case ".png":
		ct = "image/png"
	case ".jpg":
		ct = "image/jpeg"
	case ".webp":
		ct = "image/webp"
	case ".pdf":
		ct = "application/pdf"
	}
	w.Header().Set("Content-Type", ct)
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Content-Disposition", fmt.Sprintf(`attachment; filename="%s"`, fname))
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(data)
}
