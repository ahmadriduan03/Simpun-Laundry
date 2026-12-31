package handlers

import (
	"fmt"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"simpun-laundry-api/internal/auth"
)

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
		SELECT o.id, t.name, o.name, COALESCE(o.address,''), COALESCE(o.phone,''),
		       o.shipping_mode, o.shipping_flat_fee, o.shipping_per_km, o.shipping_min_fee, o.shipping_max_km,
		       COALESCE(o.lat, 0), COALESCE(o.lng, 0),
		       COALESCE((SELECT MIN(sv.price) FROM services sv WHERE sv.tenant_id = t.id AND sv.unit = 'kg' AND sv.is_active = TRUE AND sv.deleted_at IS NULL), 8000)
		FROM outlets o
		JOIN tenants t ON t.id = o.tenant_id
		WHERE o.tenant_id = $1 AND ($2 = 0 OR o.id = $2)
		  AND o.is_active = TRUE
		  AND t.plan = 'pro'
		  AND t.subscription_status <> 'suspended'
		  AND (t.expires_at IS NULL OR t.expires_at > NOW())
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
		var tname, oname, addr, phone, mode string
		var flatFee, perKm, minFee, basePriceKg int
		var maxKm, lat, lng float64
		if rows.Scan(&id, &tname, &oname, &addr, &phone, &mode, &flatFee, &perKm, &minFee, &maxKm, &lat, &lng, &basePriceKg) == nil {
			branches = append(branches, map[string]any{
				"id": id, "tenant_name": tname, "name": oname, "address": addr, "phone": phone,
				"shipping_mode": mode, "shipping_flat_fee": flatFee, "shipping_per_km": perKm,
				"shipping_min_fee": minFee, "shipping_max_km": maxKm,
				"lat": lat, "lng": lng, "base_price_per_kg": basePriceKg,
			})
		}
	}
	services := make([]map[string]any, 0)
	if len(branches) > 0 {
		sRows, err := s.DB.Query(r.Context(), `
			SELECT name, unit, price, duration_days
			FROM services
			WHERE tenant_id = $1 AND is_active = TRUE AND deleted_at IS NULL
			ORDER BY name ASC
			LIMIT 200
		`, tenantID)
		if err == nil {
			defer sRows.Close()
			for sRows.Next() {
				var sname, sunit string
				var sprice, sdur int
				if sRows.Scan(&sname, &sunit, &sprice, &sdur) == nil {
					services = append(services, map[string]any{
						"name": sname, "unit": sunit, "price": sprice, "duration_days": sdur,
					})
				}
			}
		}
	}

	WriteJSON(w, http.StatusOK, map[string]any{
		"branches": branches,
		"services": services,
	})
}

// HandlePickupRequests receives customer pickup requests from track.simpun.biz.id/jemput/.
func (s *Server) HandlePickupRequests(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	var req struct {
		OutletID             int64   `json:"outlet_id"`
		CustomerName         string  `json:"customer_name"`
		CustomerPhone        string  `json:"customer_phone"`
		PickupAddress        string  `json:"pickup_address"`
		MapsURL              string  `json:"maps_url"`
		PickupDate           string  `json:"pickup_date"`
		PickupSlot           string  `json:"pickup_slot"`
		EstimatedWeightKg    float64 `json:"estimated_weight_kg"`
		EstimatedDistanceKm  float64 `json:"estimated_distance_km"`
		EstimatedShippingFee int     `json:"estimated_shipping_fee"`
		EstimatedTotalPrice  int     `json:"estimated_total_price"`
		Notes                string  `json:"notes"`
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
	if req.EstimatedWeightKg < 0 || req.EstimatedDistanceKm < 0 || req.EstimatedShippingFee < 0 || req.EstimatedTotalPrice < 0 {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "nilai estimasi tidak boleh negatif"})
		return
	}
	req.MapsURL = strings.TrimSpace(req.MapsURL)
	if req.MapsURL != "" {
		u, err := url.Parse(req.MapsURL)
		if err != nil || len(req.MapsURL) > 500 || (u.Scheme != "https" && u.Scheme != "http") || u.Host == "" {
			WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "maps_url harus berupa tautan http:// atau https:// yang valid"})
			return
		}
	}
	req.Notes = strings.TrimSpace(req.Notes)
	if len(req.Notes) > 1000 {
		req.Notes = req.Notes[:1000]
	}

	var tenantID int64
	var outletName, outletPhone, shippingMode string
	var shippingMaxKm float64
	err := s.DB.QueryRow(r.Context(), `
		SELECT o.tenant_id, o.name, COALESCE(o.phone,''), COALESCE(o.shipping_mode,'free'), COALESCE(o.shipping_max_km, 10)
		FROM outlets o
		JOIN tenants t ON t.id = o.tenant_id
		WHERE o.id = $1 AND o.is_active = TRUE
		  AND t.plan = 'pro'
		  AND t.subscription_status <> 'suspended'
		  AND (t.expires_at IS NULL OR t.expires_at > NOW())
	`, req.OutletID).Scan(&tenantID, &outletName, &outletPhone, &shippingMode, &shippingMaxKm)
	if err != nil {
		WriteJSON(w, http.StatusNotFound, map[string]string{"error": "cabang tidak ditemukan atau layanan jemput belum aktif"})
		return
	}
	if shippingMode == "distance" && shippingMaxKm > 0 && req.EstimatedDistanceKm > shippingMaxKm {
		WriteJSON(w, http.StatusBadRequest, map[string]string{
			"error": fmt.Sprintf("jarak lokasi Anda (%.1f km) melebihi batas maksimal penjemputan cabang (%.1f km)", req.EstimatedDistanceKm, shippingMaxKm),
		})
		return
	}

	suffix, _ := auth.RandomHex(2)
	refCode := fmt.Sprintf("REQ-JMP-%s", strings.ToUpper(suffix))

	var id int64
	err = s.DB.QueryRow(r.Context(), `
		INSERT INTO pickup_requests (ref_code, tenant_id, outlet_id, customer_name, customer_phone, pickup_address, maps_url, pickup_date, pickup_slot, estimated_weight_kg, estimated_distance_km, estimated_shipping_fee, estimated_total_price, notes)
		VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14)
		RETURNING id
	`, refCode, tenantID, req.OutletID, req.CustomerName, req.CustomerPhone, req.PickupAddress, strings.TrimSpace(req.MapsURL), req.PickupDate, req.PickupSlot, req.EstimatedWeightKg, req.EstimatedDistanceKm, req.EstimatedShippingFee, req.EstimatedTotalPrice, strings.TrimSpace(req.Notes)).Scan(&id)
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
	if oc.Plan != "pro" {
		WriteJSON(w, http.StatusPaymentRequired, map[string]string{"error": "Antrean jemput hanya aktif pada paket Pro"})
		return
	}
	rows, err := s.DB.Query(r.Context(), `
		SELECT id, ref_code, customer_name, customer_phone, pickup_address, COALESCE(maps_url,''),
		       pickup_date::TEXT, pickup_slot,
		       COALESCE(estimated_weight_kg,0), COALESCE(estimated_distance_km,0),
		       COALESCE(estimated_shipping_fee,0), COALESCE(estimated_total_price,0),
		       COALESCE(notes,''), status, COALESCE(courier_name,''), created_at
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
		var estWeight, estDist float64
		var estShip, estTotal int
		var createdAt time.Time
		if rows.Scan(&id, &ref, &name, &phone, &addr, &maps, &pdate, &slot, &estWeight, &estDist, &estShip, &estTotal, &notes, &status, &courier, &createdAt) == nil {
			list = append(list, map[string]any{
				"id": id, "ref_code": ref, "customer_name": name, "customer_phone": phone,
				"pickup_address": addr, "maps_url": maps, "pickup_date": pdate, "pickup_slot": slot,
				"estimated_weight_kg": estWeight, "estimated_distance_km": estDist,
				"estimated_shipping_fee": estShip, "estimated_total_price": estTotal,
				"notes": notes, "status": status, "courier_name": courier, "created_at": createdAt,
			})
		}
	}
	WriteJSON(w, http.StatusOK, map[string]any{"pickup_requests": list})
}

// HandleSyncPickupRequestStatus updates a pickup request status from the cashier APK
// (e.g. 'completed' once converted into an Order, or 'cancelled').
func (s *Server) HandleSyncPickupRequestStatus(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		WriteJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method tidak diizinkan"})
		return
	}
	oc, err := s.ResolveStoreKey(r.Context(), r.Header.Get("x-store-key"))
	if err != nil {
		WriteJSON(w, http.StatusUnauthorized, map[string]string{"error": err.Error()})
		return
	}
	if oc.Plan != "pro" {
		WriteJSON(w, http.StatusPaymentRequired, map[string]string{"error": "Antrean jemput hanya aktif pada paket Pro"})
		return
	}
	var req struct {
		ID     int64  `json:"id"`
		Status string `json:"status"`
	}
	if err := ReadJSON(r, &req, 1<<16); err != nil {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "json tidak valid"})
		return
	}
	req.Status = strings.TrimSpace(req.Status)
	if req.ID <= 0 || (req.Status != "picked_up" && req.Status != "completed" && req.Status != "cancelled" && req.Status != "assigned") {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "id atau status tidak valid"})
		return
	}
	tag, err := s.DB.Exec(r.Context(), `
		UPDATE pickup_requests
		SET status = $1, updated_at = NOW()
		WHERE id = $2 AND tenant_id = $3 AND outlet_id = $4
	`, req.Status, req.ID, oc.TenantID, oc.OutletID)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal memperbarui status jemput"})
		return
	}
	if tag.RowsAffected() == 0 {
		WriteJSON(w, http.StatusNotFound, map[string]string{"error": "permintaan jemput tidak ditemukan"})
		return
	}
	WriteJSON(w, http.StatusOK, map[string]any{"ok": true, "id": req.ID, "status": req.Status})
}
