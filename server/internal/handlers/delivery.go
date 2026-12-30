package handlers

import (
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"simpun-laundry-api/internal/auth"
)

const maxCourierProofBytes = 300 * 1024 // 300 KB sesuai rancangan hemat storage VPS

// HandlePublicBranches returns active branches strictly scoped to a tenant_id (and optional outlet_id)
// so customers never see branches from other laundry owners.
func (s *Server) HandlePublicBranches(w http.ResponseWriter, r *http.Request) {
	if s.DB == nil {
		WriteJSON(w, http.StatusOK, map[string]any{"branches": []any{}})
		return
	}
	tenantID, _ := strconv.ParseInt(strings.TrimSpace(r.URL.Query().Get("tenant")), 10, 64)
	outletID, _ := strconv.ParseInt(strings.TrimSpace(r.URL.Query().Get("outlet")), 10, 64)
	if tenantID <= 0 {
		WriteJSON(w, http.StatusBadRequest, map[string]any{
			"error":    "parameter tenant wajib diisi",
			"branches": []any{},
		})
		return
	}
	rows, err := s.DB.Query(r.Context(), `
		SELECT o.id, t.name, o.name, COALESCE(o.address,''), COALESCE(o.phone,'')
		FROM outlets o
		JOIN tenants t ON t.id = o.tenant_id
		WHERE o.tenant_id = $1 AND ($2 = 0 OR o.id = $2)
		  AND o.is_active = TRUE AND t.subscription_status <> 'suspended'
		ORDER BY o.id ASC
		LIMIT 100
	`, tenantID, outletID)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca daftar cabang"})
		return
	}
	defer rows.Close()

	branches := make([]map[string]any, 0)
	for rows.Next() {
		var id int64
		var tname, oname, addr, phone string
		if rows.Scan(&id, &tname, &oname, &addr, &phone) == nil {
			branches = append(branches, map[string]any{
				"id": id, "tenant_name": tname, "name": oname, "address": addr, "phone": phone,
			})
		}
	}
	WriteJSON(w, http.StatusOK, map[string]any{"branches": branches})
}

// HandlePickupRequests receives customer pickup requests from track.domainmu.id/jemput/.
func (s *Server) HandlePickupRequests(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	var req struct {
		OutletID      int64  `json:"outlet_id"`
		CustomerName  string `json:"customer_name"`
		CustomerPhone string `json:"customer_phone"`
		PickupAddress string `json:"pickup_address"`
		MapsURL       string `json:"maps_url"`
		PickupDate    string `json:"pickup_date"`
		PickupSlot    string `json:"pickup_slot"`
		Notes         string `json:"notes"`
	}
	if err := ReadJSON(r, &req, 1<<20); err != nil {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
		return
	}
	req.CustomerName = strings.TrimSpace(req.CustomerName)
	req.CustomerPhone = strings.TrimSpace(req.CustomerPhone)
	req.PickupAddress = strings.TrimSpace(req.PickupAddress)
	if req.OutletID <= 0 || req.CustomerName == "" || req.CustomerPhone == "" || req.PickupAddress == "" {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "cabang, nama, No. WA, dan alamat wajib diisi"})
		return
	}
	if req.PickupDate == "" {
		req.PickupDate = time.Now().Format("2006-01-02")
	}
	if req.PickupSlot == "" {
		req.PickupSlot = "16:00 - 18:00"
	}

	var tenantID int64
	var outletName, outletPhone string
	err := s.DB.QueryRow(r.Context(), `
		SELECT o.tenant_id, o.name, COALESCE(o.phone,'')
		FROM outlets o
		JOIN tenants t ON t.id = o.tenant_id
		WHERE o.id = $1 AND o.is_active = TRUE AND t.subscription_status <> 'suspended'
	`, req.OutletID).Scan(&tenantID, &outletName, &outletPhone)
	if err != nil {
		WriteJSON(w, http.StatusNotFound, map[string]string{"error": "cabang tidak ditemukan atau tidak aktif"})
		return
	}

	suffix, _ := auth.RandomHex(2)
	refCode := fmt.Sprintf("REQ-JMP-%s", strings.ToUpper(suffix))

	var id int64
	err = s.DB.QueryRow(r.Context(), `
		INSERT INTO pickup_requests (ref_code, tenant_id, outlet_id, customer_name, customer_phone, pickup_address, maps_url, pickup_date, pickup_slot, notes)
		VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)
		RETURNING id
	`, refCode, tenantID, req.OutletID, req.CustomerName, req.CustomerPhone, req.PickupAddress, strings.TrimSpace(req.MapsURL), req.PickupDate, req.PickupSlot, strings.TrimSpace(req.Notes)).Scan(&id)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal menyimpan permintaan jemput"})
		return
	}

	WriteJSON(w, http.StatusCreated, map[string]any{
		"ok":           true,
		"id":           id,
		"ref_code":     refCode,
		"outlet_name":  outletName,
		"outlet_phone": outletPhone,
		"status":       "requested",
	})
}

// HandleSyncPickupRequests lets the cashier APK pull pending pickup requests when online.
func (s *Server) HandleSyncPickupRequests(w http.ResponseWriter, r *http.Request) {
	oc, err := s.ResolveStoreKey(r.Context(), r.Header.Get("x-store-key"))
	if err != nil {
		WriteJSON(w, http.StatusUnauthorized, map[string]string{"error": err.Error()})
		return
	}
	rows, err := s.DB.Query(r.Context(), `
		SELECT id, ref_code, customer_name, customer_phone, pickup_address, COALESCE(maps_url,''),
		       pickup_date::TEXT, pickup_slot, COALESCE(notes,''), status, COALESCE(courier_name,''), created_at
		FROM pickup_requests
		WHERE tenant_id = $1 AND outlet_id = $2 AND status IN ('requested','assigned')
		ORDER BY created_at DESC LIMIT 100
	`, oc.TenantID, oc.OutletID)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca antrean jemput"})
		return
	}
	defer rows.Close()

	list := make([]map[string]any, 0)
	for rows.Next() {
		var id int64
		var ref, name, phone, addr, maps, pdate, slot, notes, status, courier string
		var createdAt time.Time
		if rows.Scan(&id, &ref, &name, &phone, &addr, &maps, &pdate, &slot, &notes, &status, &courier, &createdAt) == nil {
			list = append(list, map[string]any{
				"id": id, "ref_code": ref, "customer_name": name, "customer_phone": phone,
				"pickup_address": addr, "maps_url": maps, "pickup_date": pdate, "pickup_slot": slot,
				"notes": notes, "status": status, "courier_name": courier, "created_at": createdAt,
			})
		}
	}
	WriteJSON(w, http.StatusOK, map[string]any{"pickup_requests": list})
}

// HandleCourierTasks returns combined active pickup requests + delivery orders for an outlet.
func (s *Server) HandleCourierTasks(w http.ResponseWriter, r *http.Request) {
	oc, err := s.ResolveStoreKey(r.Context(), r.Header.Get("x-store-key"))
	if err != nil {
		WriteJSON(w, http.StatusUnauthorized, map[string]string{"error": err.Error()})
		return
	}
	ctx := r.Context()
	tasks := make([]map[string]any, 0)

	// 1. Antrean jemput pelanggan
	pRows, err := s.DB.Query(ctx, `
		SELECT id, ref_code, customer_name, customer_phone, pickup_address, COALESCE(maps_url,''),
		       pickup_date::TEXT, pickup_slot, COALESCE(notes,''), status, COALESCE(proof_url,'')
		FROM pickup_requests
		WHERE tenant_id = $1 AND outlet_id = $2 AND status <> 'cancelled'
		ORDER BY created_at DESC LIMIT 50
	`, oc.TenantID, oc.OutletID)
	if err == nil {
		defer pRows.Close()
		for pRows.Next() {
			var id int64
			var ref, name, phone, addr, maps, pdate, slot, notes, status, proof string
			if pRows.Scan(&id, &ref, &name, &phone, &addr, &maps, &pdate, &slot, &notes, &status, &proof) == nil {
				mappedStatus := status
				if status == "requested" || status == "assigned" {
					mappedStatus = "pickup_requested"
				}
				tasks = append(tasks, map[string]any{
					"id":       fmt.Sprintf("pickup-%d", id),
					"invoice":  ref,
					"type":     "pickup",
					"status":   mappedStatus,
					"customer": name,
					"phone":    phone,
					"address":  addr,
					"maps":     maps,
					"schedule": fmt.Sprintf("%s • %s", pdate, slot),
					"note":     notes,
					"fee":      0,
					"cod":      0,
					"proof":    proof,
				})
			}
		}
	}

	// 2. Order antar dari kasir
	oRows, err := s.DB.Query(ctx, `
		SELECT entity_uuid, invoice_no, customer_name, COALESCE(pickup_address,''), COALESCE(delivery_maps_url,''),
		       COALESCE(rack_location,''), delivery_fee, total_price, paid, delivery_status, COALESCE(delivery_proof_url,'')
		FROM orders
		WHERE tenant_id = $1 AND outlet_id = $2 AND is_delivery = TRUE AND deleted_at IS NULL
		ORDER BY updated_at DESC LIMIT 50
	`, oc.TenantID, oc.OutletID)
	if err == nil {
		defer oRows.Close()
		for oRows.Next() {
			var uuid, inv, name, addr, maps, rack, dstatus, proof string
			var fee, total, paid int
			if oRows.Scan(&uuid, &inv, &name, &addr, &maps, &rack, &fee, &total, &paid, &dstatus, &proof) == nil {
				cod := total - paid
				if cod < 0 {
					cod = 0
				}
				if dstatus == "" || dstatus == "none" {
					dstatus = "ready"
				}
				tasks = append(tasks, map[string]any{
					"id":       "order-" + uuid,
					"invoice":  inv,
					"type":     "delivery",
					"status":   dstatus,
					"customer": name,
					"phone":    "",
					"address":  addr,
					"maps":     maps,
					"schedule": "Rak: " + rack,
					"note":     fmt.Sprintf("Total Rp %d", total),
					"fee":      fee,
					"cod":      cod,
					"proof":    proof,
				})
			}
		}
	}

	WriteJSON(w, http.StatusOK, map[string]any{
		"tenant_name": oc.TenantName,
		"outlet_name": oc.OutletName,
		"tasks":       tasks,
	})
}

func (s *Server) saveCourierProof(r *http.Request, tenantID int64, taskID string) (string, error) {
	file, _, err := r.FormFile("proof")
	if err != nil {
		return "", nil // foto bersifat opsional
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, maxCourierProofBytes+1))
	if err != nil || len(data) > maxCourierProofBytes {
		return "", fmt.Errorf("ukuran foto bukti maksimal 300 KB")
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
		return "", fmt.Errorf("hanya format PNG, JPG, atau WebP yang diizinkan")
	}
	_ = os.MkdirAll(s.Cfg.UploadDir, 0755)
	safeID := strings.Map(func(c rune) rune {
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' {
			return c
		}
		return '_'
	}, taskID)
	fname := fmt.Sprintf("proof-%d-%s-%d%s", tenantID, safeID, time.Now().Unix(), ext)
	if err := os.WriteFile(filepath.Join(s.Cfg.UploadDir, fname), data, 0644); err != nil {
		return "", fmt.Errorf("gagal menyimpan foto bukti")
	}
	return "/uploads/" + fname, nil
}

// HandleCourierTaskStatus updates delivery or pickup status + optional proof photo (<= 300 KB).
func (s *Server) HandleCourierTaskStatus(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPatch && r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	oc, err := s.ResolveStoreKey(r.Context(), r.Header.Get("x-store-key"))
	if err != nil {
		WriteJSON(w, http.StatusUnauthorized, map[string]string{"error": err.Error()})
		return
	}

	taskID := strings.TrimPrefix(r.URL.Path, "/api/v1/courier/tasks/")
	taskID = strings.TrimSuffix(taskID, "/status")
	taskID = strings.TrimSpace(taskID)
	if taskID == "" {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "task id tidak valid"})
		return
	}

	var status, proofURL string
	ct := strings.ToLower(r.Header.Get("Content-Type"))
	if strings.HasPrefix(ct, "multipart/form-data") {
		if err := r.ParseMultipartForm(maxCourierProofBytes + 64*1024); err != nil {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "ukuran foto maksimal 300 KB"})
			return
		}
		status = strings.TrimSpace(r.FormValue("status"))
		proofURL, err = s.saveCourierProof(r, oc.TenantID, taskID)
		if err != nil {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
	} else {
		var req struct {
			Status string `json:"status"`
		}
		if err := ReadJSON(r, &req, 64*1024); err != nil {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
			return
		}
		status = strings.TrimSpace(req.Status)
	}

	if strings.HasPrefix(taskID, "pickup-") {
		pid, err := strconv.ParseInt(strings.TrimPrefix(taskID, "pickup-"), 10, 64)
		if err != nil {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "id jemput tidak valid"})
			return
		}
		if status != "assigned" && status != "picked_up" && status != "cancelled" {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "status jemput tidak valid"})
			return
		}
		if proofURL != "" {
			_, err = s.DB.Exec(r.Context(), `
				UPDATE pickup_requests SET status = $1, proof_url = $2, updated_at = NOW()
				WHERE id = $3 AND tenant_id = $4 AND outlet_id = $5
			`, status, proofURL, pid, oc.TenantID, oc.OutletID)
		} else {
			_, err = s.DB.Exec(r.Context(), `
				UPDATE pickup_requests SET status = $1, updated_at = NOW()
				WHERE id = $2 AND tenant_id = $3 AND outlet_id = $4
			`, status, pid, oc.TenantID, oc.OutletID)
		}
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal update status jemput"})
			return
		}
		WriteJSON(w, http.StatusOK, map[string]any{"ok": true, "id": taskID, "status": status, "proof_url": proofURL})
		return
	}

	if strings.HasPrefix(taskID, "order-") {
		orderUUID := strings.TrimPrefix(taskID, "order-")
		if status != "out_for_delivery" && status != "delivered" {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "status antar tidak valid"})
			return
		}
		if status == "delivered" {
			if proofURL != "" {
				_, err = s.DB.Exec(r.Context(), `
					UPDATE orders SET delivery_status = 'delivered', delivery_proof_url = $1, delivered_at = NOW(), updated_at = NOW()
					WHERE entity_uuid = $2 AND tenant_id = $3 AND outlet_id = $4
				`, proofURL, orderUUID, oc.TenantID, oc.OutletID)
			} else {
				_, err = s.DB.Exec(r.Context(), `
					UPDATE orders SET delivery_status = 'delivered', delivered_at = NOW(), updated_at = NOW()
					WHERE entity_uuid = $1 AND tenant_id = $2 AND outlet_id = $3
				`, orderUUID, oc.TenantID, oc.OutletID)
			}
		} else {
			_, err = s.DB.Exec(r.Context(), `
				UPDATE orders SET delivery_status = $1, updated_at = NOW()
				WHERE entity_uuid = $2 AND tenant_id = $3 AND outlet_id = $4
			`, status, orderUUID, oc.TenantID, oc.OutletID)
		}
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal update status antar"})
			return
		}
		WriteJSON(w, http.StatusOK, map[string]any{"ok": true, "id": taskID, "status": status, "proof_url": proofURL})
		return
	}

	WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "prefix task id harus pickup- atau order-"})
}
