package handlers

import (
	"context"
	"encoding/json"
	"fmt"
	"html"
	"io"
	"log"
	"net/http"
	"time"

	"github.com/jackc/pgx/v5"
)

// ActivateSubscriptionPaid marks a subscription order paid idempotently,
// activates the tenant's Pro plan, and sends the Brevo email exactly once.
func (s *Server) ActivateSubscriptionPaid(ctx context.Context, invoiceNo string) error {
	tx, err := s.DB.BeginTx(ctx, pgx.TxOptions{})
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback(ctx) }()

	var orderID, tenantID int64
	var planCode, billingCycle, status string
	var amount int
	var emailSentAt *time.Time
	err = tx.QueryRow(ctx, `
		SELECT id, tenant_id, plan_code, billing_cycle, amount, status, email_sent_at
		FROM subscription_orders
		WHERE invoice_no = $1
		FOR UPDATE
	`, invoiceNo).Scan(&orderID, &tenantID, &planCode, &billingCycle, &amount, &status, &emailSentAt)
	if err != nil {
		return err
	}

	days := 30
	if billingCycle == "yearly" {
		days = 365
	}

	var ownerName, ownerEmail, tenantName string
	var expiresAt *time.Time
	if status != "paid" {
		_, err = tx.Exec(ctx, `
			UPDATE subscription_orders SET status = 'paid', paid_at = NOW() WHERE id = $1
		`, orderID)
		if err != nil {
			return err
		}

		var maxOutlets int
		_ = tx.QueryRow(ctx, `SELECT max_outlets FROM plans WHERE code = $1`, planCode).Scan(&maxOutlets)
		if maxOutlets < 1 {
			maxOutlets = 5
		}

		err = tx.QueryRow(ctx, `
			UPDATE tenants SET
				plan = $1,
				max_outlets = GREATEST(max_outlets, $2),
				subscription_status = 'active',
				expires_at = GREATEST(COALESCE(expires_at, NOW()), NOW()) + ($3 || ' days')::INTERVAL,
				updated_at = NOW()
			WHERE id = $4
			RETURNING name, owner_name, owner_email, expires_at
		`, planCode, maxOutlets, fmt.Sprintf("%d", days), tenantID).Scan(&tenantName, &ownerName, &ownerEmail, &expiresAt)
		if err != nil {
			return err
		}
	} else {
		_ = tx.QueryRow(ctx, `SELECT name, owner_name, owner_email, expires_at FROM tenants WHERE id = $1`, tenantID).
			Scan(&tenantName, &ownerName, &ownerEmail, &expiresAt)
	}

	if err := tx.Commit(ctx); err != nil {
		return err
	}

	// Kirim email Brevo HANYA saat email_sent_at masih NULL (idempotent).
	if emailSentAt == nil && ownerEmail != "" {
		if err := s.sendSubscriptionEmail(ctx, orderID, tenantID, invoiceNo, planCode, amount, tenantName, ownerName, ownerEmail, expiresAt); err != nil {
			log.Printf("gagal kirim email Brevo untuk %s: %v", invoiceNo, err)
			return nil // pembayaran tetap sah meskipun email gagal sementara
		}
	}
	return nil
}

// sendSubscriptionEmail mengirim email aktivasi/sambutan sesuai paket invoice dan mencatat email_sent_at.
func (s *Server) sendSubscriptionEmail(ctx context.Context, orderID, tenantID int64, invoiceNo, planCode string, amount int, tenantName, ownerName, ownerEmail string, expiresAt *time.Time) error {
	if ownerEmail == "" {
		return fmt.Errorf("email owner kosong")
	}
	apkURL := s.GetSetting(ctx, "apk_download_url", s.Cfg.APKDownloadURL)
	domain := s.Cfg.AppDomain
	if domain == "" {
		domain = "simpun.biz.id"
	}
	var mainOutletID int64
	var storeKeyPlain string
	_ = s.DB.QueryRow(ctx, `SELECT id, COALESCE(store_key_plain, '') FROM outlets WHERE tenant_id = $1 ORDER BY id ASC LIMIT 1`, tenantID).Scan(&mainOutletID, &storeKeyPlain)
	if mainOutletID < 1 {
		mainOutletID = 1
	}
	storeKeyLi := ""
	storeKeyHint := "Ambil <b>Store Key</b> Cabang Utama Anda di Dashboard Owner &rarr; Kelola Cabang (jika belum tampil, klik <b>Rotasi Key</b> sekali)."
	if storeKeyPlain != "" {
		storeKeyLi = fmt.Sprintf(`<li>Store Key Cabang Utama: <code>%s</code></li>`, html.EscapeString(storeKeyPlain))
		storeKeyHint = "Anda juga dapat melihat &amp; menyalin kembali <b>Store Key</b> kapan saja di Dashboard Owner &rarr; Kelola Cabang."
	}
	var subject, htmlBody string
	if planCode == "free" {
		subject = "Selamat Datang di Simpun — Aktivasi Paket Free (" + invoiceNo + ")"
		htmlBody = fmt.Sprintf(`
			<h2>Selamat Datang di Simpun (Paket Free)</h2>
			<p>Halo <b>%s</b>, akun Simpun untuk <b>%s</b> aktif (Paket <b>Free — 100%% Offline</b>).</p>
			<ul>
				<li>Invoice: <b>%s</b></li>
				<li>Tenant ID: <b>%d</b> | Outlet ID (Cabang Utama): <b>%d</b></li>
				%s
				<li>Dashboard Owner: <a href="https://cabang.%s/login.html">https://cabang.%s/login.html</a> (login memakai email <b>%s</b> &amp; password Anda)</li>
				<li>Link Download APK: <a href="%s">%s</a></li>
			</ul>
			<p>%s Saat pertama kali membuka aplikasi HP, masukkan <b>Store Key</b> tersebut lalu buat sendiri Username &amp; Password Owner untuk HP Anda (tanpa password default).</p>
		`, html.EscapeString(ownerName), html.EscapeString(tenantName), html.EscapeString(invoiceNo), tenantID, mainOutletID, storeKeyLi, domain, domain, html.EscapeString(ownerEmail), html.EscapeString(apkURL), html.EscapeString(apkURL), storeKeyHint)
	} else {
		pickupAllURL := fmt.Sprintf("https://track.%s/jemput/?tenant=%d", domain, tenantID)
		pickupMainURL := fmt.Sprintf("https://track.%s/jemput/?tenant=%d&outlet=%d", domain, tenantID, mainOutletID)
		expText := "-"
		if expiresAt != nil {
			expText = expiresAt.Format("02 Jan 2006")
		}
		subject = "Aktivasi Simpun Pro - " + invoiceNo
		htmlBody = fmt.Sprintf(`
			<h2>Pembayaran Simpun Terverifikasi</h2>
			<p>Halo <b>%s</b>, paket <b>%s</b> untuk <b>%s</b> telah aktif.</p>
			<ul>
				<li>Invoice: <b>%s</b></li>
				<li>Nominal: <b>Rp %d</b></li>
				<li>Aktif sampai: <b>%s</b></li>
				<li>Tenant ID: <b>%d</b> | Outlet ID (Cabang Utama): <b>%d</b></li>
				%s
				<li>Dashboard Owner: <a href="https://cabang.%s/login.html">https://cabang.%s/login.html</a> (login memakai email <b>%s</b> &amp; password yang Anda buat saat mendaftar)</li>
				<li>Link Download APK: <a href="%s">%s</a></li>
			</ul>
			<h3>URL Form Jemput Pelanggan</h3>
			<ul>
				<li>Form Jemput Usaha (Semua Cabang Anda): <a href="%s">%s</a></li>
				<li>Form Jemput Cabang Utama (Bio IG / WA Cabang): <a href="%s">%s</a></li>
			</ul>
			<p>%s Saat pertama kali membuka aplikasi HP, masukkan <b>Store Key</b> tersebut pada layar onboarding lalu <b>buat sendiri Username &amp; Password Owner</b> untuk HP itu (tanpa password default). Semua fitur <b>Pro</b> otomatis terbuka di cabang utama maupun cabang tambahan.</p>
		`, html.EscapeString(ownerName), html.EscapeString(planCode), html.EscapeString(tenantName), html.EscapeString(invoiceNo), amount, expText, tenantID, mainOutletID, storeKeyLi, domain, domain, html.EscapeString(ownerEmail), html.EscapeString(apkURL), html.EscapeString(apkURL), pickupAllURL, pickupAllURL, pickupMainURL, pickupMainURL, storeKeyHint)
	}
	if err := s.SendBrevoEmail(ctx, ownerEmail, ownerName, subject, htmlBody); err != nil {
		return err
	}
	_, _ = s.DB.Exec(ctx, `UPDATE subscription_orders SET email_sent_at = NOW() WHERE id = $1`, orderID)
	return nil
}

// HandleDoitWebhook handles payment.paid & payment.expired from doit.id.
func (s *Server) HandleDoitWebhook(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	rawBody, err := io.ReadAll(io.LimitReader(r.Body, 1<<20))
	if err != nil {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "body tidak terbaca"})
		return
	}
	secret := s.GetSetting(r.Context(), "doit_webhook_secret", s.Cfg.DoitWebhookSecret)
	if !VerifyDoitSignature(rawBody, r.Header.Get("PayBridge-Signature"), secret) {
		WriteJSON(w, http.StatusUnauthorized, map[string]string{"error": "signature tidak valid"})
		return
	}

	var event struct {
		Event string `json:"event"`
		Data  struct {
			Reference string `json:"reference"`
		} `json:"data"`
	}
	if err := json.Unmarshal(rawBody, &event); err != nil {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
		return
	}

	switch event.Event {
	case "payment.paid":
		if event.Data.Reference != "" {
			if err := s.ActivateSubscriptionPaid(r.Context(), event.Data.Reference); err != nil {
				log.Printf("gagal aktivasi webhook %s: %v", event.Data.Reference, err)
				WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal memproses pembayaran"})
				return
			}
		}
	case "payment.expired":
		if event.Data.Reference != "" {
			_, _ = s.DB.Exec(r.Context(), `
				UPDATE subscription_orders SET status = 'expired'
				WHERE invoice_no = $1 AND status = 'pending'
			`, event.Data.Reference)
		}
	}

	WriteJSON(w, http.StatusOK, map[string]bool{"received": true})
}
