package handlers

import (
	"net/http"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"simpun-laundry-api/internal/auth"
)

// HandleOwnerProfile returns or updates the authenticated owner/branch_manager profile.
func (s *Server) HandleOwnerProfile(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "branch_manager", "super_admin")
	if claims == nil {
		return
	}
	s.handleUserProfile(w, r, claims)
}

// HandleAdminProfile returns or updates the authenticated super_admin profile.
func (s *Server) HandleAdminProfile(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "super_admin")
	if claims == nil {
		return
	}
	s.handleUserProfile(w, r, claims)
}

func (s *Server) handleUserProfile(w http.ResponseWriter, r *http.Request, claims *auth.Claims) {
	ctx := r.Context()
	switch r.Method {
	case http.MethodGet:
		var name, email, role, bizName, ownerPhone string
		err := s.DB.QueryRow(ctx, `
			SELECT COALESCE(u.name,''), COALESCE(u.email,''), COALESCE(u.role,''),
			       COALESCE(t.name,''), COALESCE(t.owner_phone,'')
			FROM owner_users u
			JOIN tenants t ON t.id = u.tenant_id
			WHERE u.id = $1 AND u.tenant_id = $2
		`, claims.UserID, claims.TenantID).Scan(&name, &email, &role, &bizName, &ownerPhone)
		if err != nil {
			WriteJSON(w, http.StatusNotFound, map[string]string{"error": "profil tidak ditemukan"})
			return
		}
		WriteJSON(w, http.StatusOK, map[string]any{
			"user_id":       claims.UserID,
			"tenant_id":     claims.TenantID,
			"name":          name,
			"email":         email,
			"role":          role,
			"business_name": bizName,
			"owner_phone":   ownerPhone,
		})

	case http.MethodPut:
		var req struct {
			Name         string `json:"name"`
			Email        string `json:"email"`
			BusinessName string `json:"business_name"`
			OwnerPhone   string `json:"owner_phone"`
		}
		if err := ReadJSON(r, &req, 1<<16); err != nil {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
			return
		}
		req.Name = strings.TrimSpace(req.Name)
		req.Email = strings.ToLower(strings.TrimSpace(req.Email))
		req.BusinessName = strings.TrimSpace(req.BusinessName)
		req.OwnerPhone = strings.TrimSpace(req.OwnerPhone)
		if req.Name == "" || req.Email == "" || !strings.Contains(req.Email, "@") || len(req.Email) > 160 {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "nama dan email yang valid wajib diisi"})
			return
		}

		tx, err := s.DB.BeginTx(ctx, pgx.TxOptions{})
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal memulai transaksi"})
			return
		}
		defer func() { _ = tx.Rollback(ctx) }()

		var currentEmail, role string
		if err := tx.QueryRow(ctx, `
			SELECT email, role FROM owner_users WHERE id = $1 AND tenant_id = $2 FOR UPDATE
		`, claims.UserID, claims.TenantID).Scan(&currentEmail, &role); err != nil {
			WriteJSON(w, http.StatusNotFound, map[string]string{"error": "akun tidak ditemukan"})
			return
		}

		if req.Email != currentEmail {
			var conflictID int64
			if err := tx.QueryRow(ctx, `SELECT id FROM owner_users WHERE email = $1 AND id <> $2`, req.Email, claims.UserID).Scan(&conflictID); err == nil {
				WriteJSON(w, http.StatusConflict, map[string]string{"error": "email tersebut sudah digunakan akun lain"})
				return
			}
		}

		if _, err := tx.Exec(ctx, `
			UPDATE owner_users SET name = $1, email = $2 WHERE id = $3 AND tenant_id = $4
		`, req.Name, req.Email, claims.UserID, claims.TenantID); err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal menyimpan profil pengguna"})
			return
		}

		var bizName, ownerPhone string
		if role == "owner" {
			if err := tx.QueryRow(ctx, `
				UPDATE tenants SET
					owner_name = $1,
					owner_email = $2,
					name = COALESCE(NULLIF($3,''), name),
					owner_phone = $4,
					updated_at = NOW()
				WHERE id = $5
				RETURNING COALESCE(name,''), COALESCE(owner_phone,'')
			`, req.Name, req.Email, req.BusinessName, req.OwnerPhone, claims.TenantID).Scan(&bizName, &ownerPhone); err != nil {
				WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal menyimpan profil usaha"})
				return
			}
		} else {
			_ = tx.QueryRow(ctx, `SELECT COALESCE(name,''), COALESCE(owner_phone,'') FROM tenants WHERE id = $1`, claims.TenantID).Scan(&bizName, &ownerPhone)
		}

		if err := tx.Commit(ctx); err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal menyelesaikan pembaruan profil"})
			return
		}

		token, err := auth.SignJWT(auth.Claims{
			UserID: claims.UserID, TenantID: claims.TenantID, Email: req.Email, Role: role,
			Exp: time.Now().Add(7 * 24 * time.Hour).Unix(),
		}, s.Cfg.JWTSecret)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "profil tersimpan, tetapi gagal memperbarui token sesi"})
			return
		}

		WriteJSON(w, http.StatusOK, map[string]any{
			"ok":            true,
			"token":         token,
			"name":          req.Name,
			"email":         req.Email,
			"role":          role,
			"business_name": bizName,
			"owner_phone":   ownerPhone,
		})

	default:
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
	}
}

// HandleOwnerChangePassword changes the authenticated owner/branch_manager password.
func (s *Server) HandleOwnerChangePassword(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "owner", "branch_manager", "super_admin")
	if claims == nil {
		return
	}
	s.handleUserChangePassword(w, r, claims)
}

// HandleAdminChangePassword changes the authenticated super_admin password.
func (s *Server) HandleAdminChangePassword(w http.ResponseWriter, r *http.Request) {
	claims := s.RequireRole(w, r, "super_admin")
	if claims == nil {
		return
	}
	s.handleUserChangePassword(w, r, claims)
}

func (s *Server) handleUserChangePassword(w http.ResponseWriter, r *http.Request, claims *auth.Claims) {
	if r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	var req struct {
		CurrentPassword string `json:"current_password"`
		NewPassword     string `json:"new_password"`
		ConfirmPassword string `json:"confirm_password"`
	}
	if err := ReadJSON(r, &req, 1<<16); err != nil {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
		return
	}
	if req.CurrentPassword == "" || len(req.CurrentPassword) > 128 {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "password saat ini wajib diisi"})
		return
	}
	if len(req.NewPassword) < 6 || len(req.NewPassword) > 128 {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "password baru harus 6-128 karakter"})
		return
	}
	if req.ConfirmPassword != "" && req.NewPassword != req.ConfirmPassword {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "konfirmasi password baru tidak cocok"})
		return
	}
	if req.NewPassword == req.CurrentPassword {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "password baru tidak boleh sama dengan password saat ini"})
		return
	}

	ctx := r.Context()
	var passHash string
	if err := s.DB.QueryRow(ctx, `
		SELECT password_hash FROM owner_users
		WHERE id = $1 AND tenant_id = $2 AND is_active = TRUE
	`, claims.UserID, claims.TenantID).Scan(&passHash); err != nil {
		WriteJSON(w, http.StatusNotFound, map[string]string{"error": "akun tidak ditemukan"})
		return
	}
	if !auth.VerifyPassword(req.CurrentPassword, passHash) {
		WriteJSON(w, http.StatusUnauthorized, map[string]string{"error": "password saat ini salah"})
		return
	}

	newHash, err := auth.HashPassword(req.NewPassword)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal memproses password baru"})
		return
	}
	if _, err := s.DB.Exec(ctx, `
		UPDATE owner_users SET password_hash = $1 WHERE id = $2 AND tenant_id = $3
	`, newHash, claims.UserID, claims.TenantID); err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal menyimpan password baru"})
		return
	}
	WriteJSON(w, http.StatusOK, map[string]any{"ok": true, "message": "Password berhasil diperbarui."})
}
