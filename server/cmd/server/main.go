package main

import (
	"context"
	"log"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"simpun-laundry-api/internal/config"
	"simpun-laundry-api/internal/db"
	"simpun-laundry-api/internal/handlers"
	"simpun-laundry-api/internal/middleware"
)

func main() {
	cfg := config.Load()
	if cfg.DatabaseURL != "" && len(cfg.JWTSecret) < 32 {
		log.Fatalf("JWT_SECRET wajib diisi minimal 32 karakter saat DATABASE_URL aktif")
	}
	ctx := context.Background()

	pool, err := db.Connect(ctx, cfg.DatabaseURL)
	if err != nil {
		log.Fatalf("gagal koneksi PostgreSQL: %v", err)
	}
	if pool != nil {
		defer pool.Close()
	}

	srv := &handlers.Server{Cfg: cfg, DB: pool}
	authLimiter := middleware.NewRateLimiter(20)
	publicLimiter := middleware.NewRateLimiter(60)
	syncLimiter := middleware.NewRateLimiter(120)

	mux := http.NewServeMux()
	// SEO dinamis, health & info update APK
	mux.HandleFunc("/robots.txt", srv.HandleRobots)
	mux.HandleFunc("/sitemap.xml", srv.HandleSitemap)
	mux.HandleFunc("/health", srv.HandleHealth)
	mux.HandleFunc("/api/v1/app/version", publicLimiter.Wrap(srv.HandleAppVersion))

	// Tracking publik, daftar paket & Form Request Jemput
	mux.HandleFunc("/api/v1/tracking/", publicLimiter.Wrap(srv.HandleTracking))
	mux.HandleFunc("/api/v1/public/plans", publicLimiter.Wrap(srv.HandlePublicPlans))
	mux.HandleFunc("/api/v1/public/branches", publicLimiter.Wrap(srv.HandlePublicBranches))
	mux.HandleFunc("/api/v1/pickup-requests", publicLimiter.Wrap(srv.HandlePickupRequests))

	// Sync HP Cabang (x-store-key) — dilindungi rate limiter
	mux.HandleFunc("/api/v1/sync/whoami", syncLimiter.Wrap(srv.HandleWhoAmI))
	mux.HandleFunc("/api/v1/sync/push", syncLimiter.Wrap(srv.HandleSyncPush))
	mux.HandleFunc("/api/v1/sync/pull", syncLimiter.Wrap(srv.HandleSyncPull))
	mux.HandleFunc("/api/v1/sync/restore", syncLimiter.Wrap(srv.HandleSyncRestore))
	mux.HandleFunc("/api/v1/sync/pickup-requests", syncLimiter.Wrap(srv.HandleSyncPickupRequests))
	mux.HandleFunc("/api/v1/sync/pickup-requests/status", syncLimiter.Wrap(srv.HandleSyncPickupRequestStatus))

	// Webhook Payment Gateway doit.id
	mux.HandleFunc("/api/v1/webhooks/doit", publicLimiter.Wrap(srv.HandleDoitWebhook))

	// Dashboard Owner (cabang.)
	mux.HandleFunc("/api/v1/owner/register", authLimiter.Wrap(srv.HandleOwnerRegister))
	mux.HandleFunc("/api/v1/owner/login", authLimiter.Wrap(srv.HandleOwnerLogin))
	mux.HandleFunc("/api/v1/owner/forgot-password", authLimiter.Wrap(srv.HandleOwnerForgotPassword))
	mux.HandleFunc("/api/v1/owner/reset-password", authLimiter.Wrap(srv.HandleOwnerResetPassword))
	mux.HandleFunc("/api/v1/owner/subscribe", authLimiter.Wrap(srv.HandleOwnerSubscribe))
	mux.HandleFunc("/api/v1/owner/subscription", srv.HandleOwnerSubscription)
	mux.HandleFunc("/api/v1/owner/subscription/check", authLimiter.Wrap(srv.HandleOwnerCheckPayment))
	mux.HandleFunc("/api/v1/owner/outlets", srv.HandleOwnerOutlets)
	mux.HandleFunc("/api/v1/owner/outlets/shipping", srv.HandleOwnerOutletShipping)
	mux.HandleFunc("/api/v1/owner/outlets/", func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "/rotate-key") {
			srv.HandleOwnerOutletRotateKey(w, r)
			return
		}
		handlers.WriteJSON(w, http.StatusNotFound, map[string]string{"error": "endpoint tidak ditemukan"})
	})
	mux.HandleFunc("/api/v1/owner/summary", srv.HandleOwnerSummary)
	mux.HandleFunc("/api/v1/owner/orders", srv.HandleOwnerOrders)
	mux.HandleFunc("/api/v1/owner/finance", srv.HandleOwnerFinance)
	mux.HandleFunc("/api/v1/owner/customers", srv.HandleOwnerCustomers)
	mux.HandleFunc("/api/v1/owner/inventory", srv.HandleOwnerInventory)
	mux.HandleFunc("/api/v1/owner/audit", srv.HandleOwnerAudit)
	mux.HandleFunc("/api/v1/owner/services", srv.HandleOwnerServices)
	mux.HandleFunc("/api/v1/owner/vouchers", srv.HandleOwnerVouchers)
	mux.HandleFunc("/api/v1/owner/cashiers", srv.HandleOwnerCashiers)
	mux.HandleFunc("/api/v1/owner/commissions", srv.HandleOwnerCommissions)
	mux.HandleFunc("/api/v1/owner/branding", authLimiter.Wrap(srv.HandleOwnerBranding))
	mux.HandleFunc("/api/v1/owner/profile", srv.HandleOwnerProfile)
	mux.HandleFunc("/api/v1/owner/change-password", authLimiter.Wrap(srv.HandleOwnerChangePassword))

	// Panel Super Admin (admin.)
	mux.HandleFunc("/api/v1/admin/overview", srv.HandleAdminOverview)
	mux.HandleFunc("/api/v1/admin/revenue", srv.HandleAdminRevenue)
	mux.HandleFunc("/api/v1/admin/tenants", srv.HandleAdminTenants)
	mux.HandleFunc("/api/v1/admin/tenants/create", srv.HandleAdminCreateTenant)
	mux.HandleFunc("/api/v1/admin/purchases", srv.HandleAdminPurchases)
	mux.HandleFunc("/api/v1/admin/purchases/", func(w http.ResponseWriter, r *http.Request) {
		switch {
		case strings.HasSuffix(r.URL.Path, "/confirm"):
			srv.HandleAdminConfirmPurchase(w, r)
		case strings.HasSuffix(r.URL.Path, "/cancel"):
			srv.HandleAdminCancelPurchase(w, r)
		case strings.HasSuffix(r.URL.Path, "/resend-email"):
			srv.HandleAdminResendPurchaseEmail(w, r)
		case r.Method == http.MethodDelete:
			srv.HandleAdminDeletePurchase(w, r)
		default:
			handlers.WriteJSON(w, http.StatusNotFound, map[string]string{"error": "endpoint tidak ditemukan"})
		}
	})
	mux.HandleFunc("/api/v1/admin/plans", srv.HandleAdminPlans)
	mux.HandleFunc("/api/v1/admin/settings/gateway", srv.HandleAdminSettingsGateway)
	mux.HandleFunc("/api/v1/admin/settings/email", srv.HandleAdminSettingsEmail)
	mux.HandleFunc("/api/v1/admin/settings/email/test", authLimiter.Wrap(srv.HandleAdminTestEmail))
	mux.HandleFunc("/api/v1/admin/settings/app-version", srv.HandleAdminSettingsAppVersion)
	mux.HandleFunc("/api/v1/admin/uploads/", srv.HandleAdminUploadFile)
	mux.HandleFunc("/api/v1/admin/profile", srv.HandleAdminProfile)
	mux.HandleFunc("/api/v1/admin/change-password", authLimiter.Wrap(srv.HandleAdminChangePassword))

	listenAddr := cfg.BindAddr + ":" + cfg.Port
	httpServer := &http.Server{
		Addr:              listenAddr,
		Handler:           mux,
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       15 * time.Second,
		WriteTimeout:      15 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	go func() {
		log.Printf("Simpun Go API aktif di %s (domain=%s)", listenAddr, cfg.AppDomain)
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
