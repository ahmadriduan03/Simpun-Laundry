package handlers

import (
	"context"
	"net/http"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"simpun-laundry-api/internal/auth"
)

func (s *Server) HandleWhoAmI(w http.ResponseWriter, r *http.Request) {
	oc, err := s.ResolveStoreKey(r.Context(), r.Header.Get("x-store-key"))
	if err != nil {
		WriteJSON(w, http.StatusUnauthorized, map[string]string{"error": err.Error()})
		return
	}
	WriteJSON(w, http.StatusOK, map[string]any{
		"tenant_name":          oc.TenantName,
		"owner_name":           oc.OwnerName,
		"outlet_name":          oc.OutletName,
		"address":              oc.Address,
		"phone":                oc.Phone,
		"plan":                 oc.Plan,
		"subscription_status":  oc.SubscriptionStatus,
		"expires_at":           oc.ExpiresAt,
		"must_change_password": oc.MustChangePassword,
	})
}

type SyncPushRequest struct {
	Services            []ServicePayload      `json:"services"`
	Cashiers            []CashierPayload          `json:"cashiers"`
	CommissionReports   []CommissionReportPayload `json:"commission_reports"`
	Orders              []OrderPayload            `json:"orders"`
	OrderItems          []OrderItemPayload    `json:"order_items"`
	Payments            []PaymentPayload      `json:"payments"`
	Expenses            []ExpensePayload      `json:"expenses"`
	CashierShifts       []ShiftPayload        `json:"cashier_shifts"`
	InventoryItems      []InventoryItemDTO    `json:"inventory_items"`
	InventoryLogs       []InventoryLogDTO     `json:"inventory_logs"`
	Customers           []CustomerDTO         `json:"customers"`
	DepositTransactions []DepositTxDTO        `json:"deposit_transactions"`
	VoucherUsages       []VoucherUsageDTO     `json:"voucher_usages"`
	AuditLogs           []AuditLogDTO         `json:"audit_logs"`
}

type ServicePayload struct {
	EntityUUID   string     `json:"entity_uuid"`
	Name         string     `json:"name"`
	Unit         string     `json:"unit"`
	Price        int        `json:"price"`
	DurationDays int        `json:"duration_days"`
	IsActive     bool       `json:"is_active"`
	UpdatedAt    time.Time  `json:"updated_at"`
	DeletedAt    *time.Time `json:"deleted_at"`
}

type CashierPayload struct {
	EntityUUID     string    `json:"entity_uuid"`
	Username       string    `json:"username"`
	PasswordHash   string    `json:"password_hash"`
	Name           string    `json:"name"`
	Role           string    `json:"role"`
	CommissionRate int       `json:"commission_rate"`
	CommissionType string    `json:"commission_type"`
	IsActive       bool      `json:"is_active"`
	UpdatedAt      time.Time `json:"updated_at"`
}

type CommissionReportPayload struct {
	EntityUUID     string    `json:"entity_uuid"`
	Username       string    `json:"username"`
	EmployeeName   string    `json:"employee_name"`
	Role           string    `json:"role"`
	Quantity       float64   `json:"quantity"`
	RateType       string    `json:"rate_type"`
	CommissionRate int       `json:"commission_rate"`
	Amount         int       `json:"amount"`
	InvoiceNo      string    `json:"invoice_no"`
	Notes          string    `json:"notes"`
	Status         string    `json:"status"`
	ReportDate     time.Time `json:"report_date"`
	UpdatedAt      time.Time `json:"updated_at"`
}

func normalizeStaffRole(raw string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "cuci", "setrika", "kurir", "kasir":
		return strings.ToLower(strings.TrimSpace(raw))
	default:
		return "kasir"
	}
}

func normalizeCommissionType(raw, role string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "per_kg", "per_order":
		return strings.ToLower(strings.TrimSpace(raw))
	default:
		if role == "cuci" || role == "setrika" {
			return "per_kg"
		}
		return "per_order"
	}
}

type OrderPayload struct {
	EntityUUID    string     `json:"entity_uuid"`
	TrackingToken string     `json:"tracking_token"`
	InvoiceNo     string     `json:"invoice_no"`
	CustomerUUID  *string    `json:"customer_uuid"`
	CustomerName  string     `json:"customer_name"`
	Status        string     `json:"status"`
	RackLocation  string     `json:"rack_location"`
	IsDelivery    bool       `json:"is_delivery"`
	CourierName   string     `json:"courier_name"`
	DeliveryFee   int        `json:"delivery_fee"`
	Discount      int        `json:"discount"`
	VoucherCode   string     `json:"voucher_code"`
	TotalPrice    int        `json:"total_price"`
	Paid          int        `json:"paid"`
	OrderDate     time.Time  `json:"order_date"`
	DueDate       *time.Time `json:"due_date"`
	UpdatedAt     time.Time  `json:"updated_at"`
	DeletedAt     *time.Time `json:"deleted_at"`
}

type OrderItemPayload struct {
	EntityUUID  string  `json:"entity_uuid"`
	OrderUUID   string  `json:"order_uuid"`
	ServiceName string  `json:"service_name"`
	Unit        string  `json:"unit"`
	Quantity    float64 `json:"quantity"`
	UnitPrice   int     `json:"unit_price"`
	Subtotal    int     `json:"subtotal"`
	Notes       string  `json:"notes"`
}

type PaymentPayload struct {
	EntityUUID    string    `json:"entity_uuid"`
	OrderUUID     *string   `json:"order_uuid"`
	Amount        int       `json:"amount"`
	ChangeAmount  int       `json:"change_amount"`
	PaymentMethod string    `json:"payment_method"`
	PaymentDate   time.Time `json:"payment_date"`
}

type ExpensePayload struct {
	EntityUUID  string     `json:"entity_uuid"`
	Category    string     `json:"category"`
	Description string     `json:"description"`
	Amount      int        `json:"amount"`
	ExpenseDate time.Time  `json:"expense_date"`
	DeletedAt   *time.Time `json:"deleted_at"`
}

type ShiftPayload struct {
	EntityUUID   string     `json:"entity_uuid"`
	Username     string     `json:"username"`
	OpeningCash  int        `json:"opening_cash"`
	ExpectedCash int        `json:"expected_cash"`
	ClosingCash  *int       `json:"closing_cash"`
	Difference   *int       `json:"difference"`
	Status       string     `json:"status"`
	OpenedAt     time.Time  `json:"opened_at"`
	ClosedAt     *time.Time `json:"closed_at"`
}

type InventoryItemDTO struct {
	EntityUUID string     `json:"entity_uuid"`
	Name       string     `json:"name"`
	Unit       string     `json:"unit"`
	Stock      float64    `json:"stock"`
	MinStock   float64    `json:"min_stock"`
	CostPrice  int        `json:"cost_price"`
	UpdatedAt  time.Time  `json:"updated_at"`
	DeletedAt  *time.Time `json:"deleted_at"`
}

type InventoryLogDTO struct {
	EntityUUID   string    `json:"entity_uuid"`
	ItemName     string    `json:"item_name"`
	Unit         string    `json:"unit"`
	ChangeAmount float64   `json:"change_amount"`
	LogType      string    `json:"log_type"`
	Notes        string    `json:"notes"`
	CreatedAt    time.Time `json:"created_at"`
}

type CustomerDTO struct {
	EntityUUID    string     `json:"entity_uuid"`
	Name          string     `json:"name"`
	Phone         string     `json:"phone"`
	Address       string     `json:"address"`
	LoyaltyPoints int        `json:"loyalty_points"`
	Preferences   string     `json:"preferences"`
	TotalOrders   int        `json:"total_orders"`
	TotalSpent    int        `json:"total_spent"`
	LastOrderDate *time.Time `json:"last_order_date"`
	UpdatedAt     time.Time  `json:"updated_at"`
	DeletedAt     *time.Time `json:"deleted_at"`
}

type DepositTxDTO struct {
	EntityUUID   string    `json:"entity_uuid"`
	CustomerUUID string    `json:"customer_uuid"`
	TxType       string    `json:"tx_type"` // 'topup' | 'usage' | 'refund' | 'quota_add' | 'quota_use'
	Amount       int       `json:"amount"`
	QuotaKg      float64   `json:"quota_kg"`
	Notes        string    `json:"notes"`
	CreatedAt    time.Time `json:"created_at"`
}

type VoucherUsageDTO struct {
	EntityUUID     string    `json:"entity_uuid"`
	VoucherUUID    string    `json:"voucher_uuid"`
	OrderUUID      *string   `json:"order_uuid"`
	DiscountAmount int       `json:"discount_amount"`
	UsedAt         time.Time `json:"used_at"`
}

type AuditLogDTO struct {
	EntityUUID string    `json:"entity_uuid"`
	Username   string    `json:"username"`
	Action     string    `json:"action"`
	EntityType string    `json:"entity_type"`
	EntityID   string    `json:"entity_id"`
	Details    string    `json:"details"`
	CreatedAt  time.Time `json:"created_at"`
}

// HandleSyncPush performs idempotent batch upsert in one transaction.
func (s *Server) HandleSyncPush(w http.ResponseWriter, r *http.Request) {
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
		WriteJSON(w, http.StatusPaymentRequired, map[string]string{"error": "sinkronisasi cloud hanya aktif pada paket Pro"})
		return
	}

	var req SyncPushRequest
	if err := ReadJSON(r, &req, 8<<20); err != nil {
		WriteJSON(w, http.StatusBadRequest, map[string]string{"error": "payload JSON tidak valid"})
		return
	}

	ctx := r.Context()
	tx, err := s.DB.BeginTx(ctx, pgx.TxOptions{})
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal memulai transaksi"})
		return
	}
	defer func() { _ = tx.Rollback(ctx) }()

	// 0. Services (2-arah Last-Write-Wins + cegah duplikat berdasarkan tenant_id + nama + satuan)
	for _, sv := range req.Services {
		sv.Name = strings.TrimSpace(sv.Name)
		if sv.EntityUUID == "" || sv.Name == "" || sv.Price < 0 {
			continue
		}
		if sv.Unit != "kg" && sv.Unit != "pcs" && sv.Unit != "m2" {
			continue
		}
		if sv.UpdatedAt.IsZero() {
			sv.UpdatedAt = time.Now().UTC()
		}
		// Cek apakah layanan aktif dengan nama & satuan yang sama sudah ada (mis. hasil seed default HP cabang lain).
		var existingUUID string
		if errMatch := tx.QueryRow(ctx, `
			SELECT entity_uuid FROM services
			WHERE tenant_id = $1 AND LOWER(TRIM(name)) = LOWER($2) AND LOWER(TRIM(unit)) = LOWER($3) AND deleted_at IS NULL
			ORDER BY updated_at DESC LIMIT 1
		`, oc.TenantID, sv.Name, sv.Unit).Scan(&existingUUID); errMatch == nil && existingUUID != "" {
			sv.EntityUUID = existingUUID
		}
		_, err = tx.Exec(ctx, `
			INSERT INTO services (entity_uuid, tenant_id, name, unit, price, duration_days, is_active, updated_at, deleted_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,NOW(),$8)
			ON CONFLICT (entity_uuid) DO UPDATE SET
				name = EXCLUDED.name,
				unit = EXCLUDED.unit,
				price = EXCLUDED.price,
				duration_days = EXCLUDED.duration_days,
				is_active = EXCLUDED.is_active,
				updated_at = NOW(),
				deleted_at = EXCLUDED.deleted_at
			WHERE services.tenant_id = EXCLUDED.tenant_id
		`, sv.EntityUUID, oc.TenantID, sv.Name, sv.Unit, sv.Price, sv.DurationDays, sv.IsActive, sv.DeletedAt)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal sync services"})
			return
		}
	}

	// 0b. Staff / Karyawan (2-arah Last-Write-Wins — mendukung kasir, cuci, setrika, kurir)
	for _, cs := range req.Cashiers {
		uname := strings.ToLower(strings.TrimSpace(cs.Username))
		cname := strings.TrimSpace(cs.Name)
		if uname == "" || len(uname) < 3 || cname == "" || cs.PasswordHash == "" {
			continue
		}
		role := normalizeStaffRole(cs.Role)
		ctype := normalizeCommissionType(cs.CommissionType, role)
		rate := cs.CommissionRate
		if rate < 0 {
			rate = 0
		}
		if cs.EntityUUID == "" {
			cs.EntityUUID, _ = auth.RandomHex(12)
		}
		if cs.UpdatedAt.IsZero() {
			cs.UpdatedAt = time.Now().UTC()
		}
		_, err = tx.Exec(ctx, `
			INSERT INTO cashier_users (entity_uuid, tenant_id, outlet_id, username, password_hash, name, role, commission_rate, commission_type, is_active, updated_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,NOW())
			ON CONFLICT (tenant_id, username) DO UPDATE SET
				name = EXCLUDED.name,
				password_hash = EXCLUDED.password_hash,
				role = EXCLUDED.role,
				commission_rate = EXCLUDED.commission_rate,
				commission_type = EXCLUDED.commission_type,
				is_active = EXCLUDED.is_active,
				updated_at = NOW()
			WHERE (cashier_users.outlet_id IS NULL OR cashier_users.outlet_id = $3)
		`, cs.EntityUUID, oc.TenantID, oc.OutletID, uname, cs.PasswordHash, cname, role, rate, ctype, cs.IsActive)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal sync cashiers"})
			return
		}
	}

	// 0c. Commission Reports (anti-fraud: tarif diverifikasi dari server & status approved/rejected tidak bisa diturunkan oleh HP)
	skippedDupComm := make([]string, 0)
	for _, cr := range req.CommissionReports {
		if strings.TrimSpace(cr.EntityUUID) == "" || strings.TrimSpace(cr.Username) == "" || cr.Quantity <= 0 {
			continue
		}
		uname := strings.ToLower(strings.TrimSpace(cr.Username))
		role := normalizeStaffRole(cr.Role)
		rateType := normalizeCommissionType(cr.RateType, role)
		rate := cr.CommissionRate
		if rate < 0 {
			rate = 0
		}
		// Ambil tarif resmi dari cashier_users jika tersedia agar karyawan tidak bisa memanipulasi tarif.
		var srvRole, srvType string
		var srvRate int
		if err := tx.QueryRow(ctx, `
			SELECT COALESCE(role,'kasir'), COALESCE(commission_type,'per_order'), COALESCE(commission_rate,0)
			FROM cashier_users WHERE tenant_id = $1 AND username = $2
		`, oc.TenantID, uname).Scan(&srvRole, &srvType, &srvRate); err == nil {
			role = normalizeStaffRole(srvRole)
			rateType = normalizeCommissionType(srvType, role)
			rate = srvRate
		}
		amount := int(float64(rate)*cr.Quantity + 0.5)
		invNo := strings.TrimSpace(cr.InvoiceNo)
		st := strings.ToLower(strings.TrimSpace(cr.Status))
		if st != "approved" && st != "rejected" {
			st = "pending"
		}
		// Anti-klaim ganda per (tenant_id, invoice_no, role) untuk laporan aktif (pending/approved).
		if invNo != "" && st != "rejected" {
			var dupUUID string
			if errDup := tx.QueryRow(ctx, `
				SELECT entity_uuid FROM commission_reports
				WHERE tenant_id = $1
				  AND LOWER(TRIM(COALESCE(invoice_no,''))) = LOWER($2)
				  AND LOWER(role) = LOWER($3)
				  AND status IN ('pending','approved')
				  AND entity_uuid <> $4
				LIMIT 1
			`, oc.TenantID, invNo, role, cr.EntityUUID).Scan(&dupUUID); errDup == nil && dupUUID != "" {
				skippedDupComm = append(skippedDupComm, cr.EntityUUID)
				continue
			}
		}
		var approvedAt *time.Time
		if st == "approved" {
			now := time.Now().UTC()
			approvedAt = &now
		}
		repDate := cr.ReportDate
		if repDate.IsZero() {
			repDate = time.Now().UTC()
		}
		_, err = tx.Exec(ctx, `
			INSERT INTO commission_reports (entity_uuid, tenant_id, outlet_id, username, employee_name, role, quantity, rate_type, commission_rate, amount, invoice_no, notes, status, report_date, updated_at, approved_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,NULLIF($11,''),NULLIF($12,''),$13,$14,NOW(),$15)
			ON CONFLICT (entity_uuid) DO UPDATE SET
				quantity = EXCLUDED.quantity,
				amount = EXCLUDED.amount,
				invoice_no = EXCLUDED.invoice_no,
				notes = EXCLUDED.notes,
				status = CASE
					WHEN commission_reports.status IN ('approved','rejected') THEN commission_reports.status
					ELSE EXCLUDED.status
				END,
				approved_at = CASE
					WHEN commission_reports.status IN ('approved','rejected') THEN commission_reports.approved_at
					ELSE EXCLUDED.approved_at
				END,
				updated_at = NOW()
			WHERE commission_reports.tenant_id = EXCLUDED.tenant_id AND commission_reports.outlet_id = EXCLUDED.outlet_id
		`, cr.EntityUUID, oc.TenantID, oc.OutletID, uname, strings.TrimSpace(cr.EmployeeName), role, cr.Quantity, rateType, rate, amount, invNo, strings.TrimSpace(cr.Notes), st, repDate, approvedAt)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal sync commission_reports"})
			return
		}
	}

	// 1. Customers (Last-Write-Wins, TIDAK menimpa deposit_balance / quota_kg langsung!)
	for _, c := range req.Customers {
		if c.EntityUUID == "" {
			continue
		}
		_, err = tx.Exec(ctx, `
			INSERT INTO customers (entity_uuid, tenant_id, outlet_id, name, phone, address, loyalty_points, preferences, total_orders, total_spent, last_order_date, updated_at, deleted_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,NOW(),$12)
			ON CONFLICT (entity_uuid) DO UPDATE SET
				name = EXCLUDED.name,
				phone = EXCLUDED.phone,
				address = EXCLUDED.address,
				loyalty_points = EXCLUDED.loyalty_points,
				preferences = EXCLUDED.preferences,
				total_orders = EXCLUDED.total_orders,
				total_spent = EXCLUDED.total_spent,
				last_order_date = EXCLUDED.last_order_date,
				updated_at = NOW(),
				deleted_at = EXCLUDED.deleted_at
			WHERE customers.tenant_id = EXCLUDED.tenant_id
		`, c.EntityUUID, oc.TenantID, oc.OutletID, c.Name, c.Phone, c.Address, c.LoyaltyPoints, c.Preferences, c.TotalOrders, c.TotalSpent, c.LastOrderDate, c.DeletedAt)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal sync customers"})
			return
		}
	}

	// 2. Deposit Transactions (Append-only) + hitung ulang saldo & kuota dari SUM transaksi.
	touchedCustomers := make(map[string]struct{})
	for _, d := range req.DepositTransactions {
		if d.EntityUUID == "" || d.CustomerUUID == "" {
			continue
		}
		tag, err := tx.Exec(ctx, `
			INSERT INTO deposit_transactions (entity_uuid, tenant_id, outlet_id, customer_uuid, tx_type, amount, quota_kg, notes, created_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)
			ON CONFLICT (entity_uuid) DO NOTHING
		`, d.EntityUUID, oc.TenantID, oc.OutletID, d.CustomerUUID, d.TxType, d.Amount, d.QuotaKg, d.Notes, d.CreatedAt)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal sync deposit_transactions"})
			return
		}
		if tag.RowsAffected() > 0 {
			touchedCustomers[d.CustomerUUID] = struct{}{}
		}
	}
	for customerUUID := range touchedCustomers {
		if _, err = tx.Exec(ctx, `
			UPDATE customers c SET
				deposit_balance = COALESCE((
					SELECT SUM(
						CASE
							WHEN dt.tx_type IN ('usage','quota_usage','quota_use','deduct') THEN -ABS(dt.amount)
							ELSE ABS(dt.amount)
						END
					)
					FROM deposit_transactions dt
					WHERE dt.tenant_id = $1 AND dt.customer_uuid = $2
				), 0),
				quota_kg = COALESCE((
					SELECT SUM(
						CASE
							WHEN dt.tx_type IN ('usage','quota_usage','quota_use','deduct') THEN -ABS(dt.quota_kg)
							ELSE ABS(dt.quota_kg)
						END
					)
					FROM deposit_transactions dt
					WHERE dt.tenant_id = $1 AND dt.customer_uuid = $2
				), 0),
				updated_at = NOW()
			WHERE c.tenant_id = $1 AND c.entity_uuid = $2
		`, oc.TenantID, customerUUID); err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal rekalkulasi saldo deposit"})
			return
		}
	}

	// 3. Orders (Last-Write-Wins)
	for _, o := range req.Orders {
		if o.EntityUUID == "" || o.TrackingToken == "" {
			continue
		}
		if o.TotalPrice < 0 || o.Paid < 0 || o.DeliveryFee < 0 || o.Discount < 0 {
			continue
		}
		_, err = tx.Exec(ctx, `
			INSERT INTO orders (entity_uuid, tenant_id, outlet_id, tracking_token, invoice_no, customer_uuid, customer_name, status, rack_location, is_delivery, courier_name, delivery_fee, discount, voucher_code, total_price, paid, order_date, due_date, updated_at, deleted_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17,$18,$19,$20)
			ON CONFLICT (entity_uuid) DO UPDATE SET
				customer_uuid = EXCLUDED.customer_uuid,
				customer_name = EXCLUDED.customer_name,
				status = EXCLUDED.status,
				rack_location = EXCLUDED.rack_location,
				is_delivery = EXCLUDED.is_delivery,
				courier_name = EXCLUDED.courier_name,
				delivery_fee = EXCLUDED.delivery_fee,
				discount = EXCLUDED.discount,
				voucher_code = EXCLUDED.voucher_code,
				total_price = EXCLUDED.total_price,
				paid = EXCLUDED.paid,
				due_date = EXCLUDED.due_date,
				updated_at = EXCLUDED.updated_at,
				deleted_at = EXCLUDED.deleted_at
			WHERE orders.tenant_id = EXCLUDED.tenant_id AND orders.outlet_id = EXCLUDED.outlet_id AND EXCLUDED.updated_at >= orders.updated_at
		`, o.EntityUUID, oc.TenantID, oc.OutletID, o.TrackingToken, o.InvoiceNo, o.CustomerUUID, o.CustomerName, o.Status, o.RackLocation, o.IsDelivery, o.CourierName, o.DeliveryFee, o.Discount, o.VoucherCode, o.TotalPrice, o.Paid, o.OrderDate, o.DueDate, o.UpdatedAt, o.DeletedAt)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal sync orders"})
			return
		}
	}

	// 4. Order Items (Replace/Upsert by entity_uuid, strictly scoped to tenant+outlet parent order)
	for _, it := range req.OrderItems {
		if it.EntityUUID == "" || it.OrderUUID == "" || it.Quantity <= 0 || it.UnitPrice < 0 || it.Subtotal < 0 {
			continue
		}
		_, err = tx.Exec(ctx, `
			INSERT INTO order_items (entity_uuid, tenant_id, outlet_id, order_uuid, service_name, unit, quantity, unit_price, subtotal, notes)
			SELECT $1,$2,$3,$4,$5,$6,$7,$8,$9,$10
			FROM orders o
			WHERE o.entity_uuid = $4 AND o.tenant_id = $2 AND o.outlet_id = $3
			ON CONFLICT (entity_uuid) DO UPDATE SET
				service_name = EXCLUDED.service_name,
				unit = EXCLUDED.unit,
				quantity = EXCLUDED.quantity,
				unit_price = EXCLUDED.unit_price,
				subtotal = EXCLUDED.subtotal,
				notes = EXCLUDED.notes
			WHERE order_items.tenant_id = EXCLUDED.tenant_id AND order_items.outlet_id = EXCLUDED.outlet_id
		`, it.EntityUUID, oc.TenantID, oc.OutletID, it.OrderUUID, it.ServiceName, it.Unit, it.Quantity, it.UnitPrice, it.Subtotal, it.Notes)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal sync order_items"})
			return
		}
	}

	// 5. Payments (Append-only)
	for _, p := range req.Payments {
		if p.EntityUUID == "" || p.Amount < 0 || p.ChangeAmount < 0 {
			continue
		}
		_, err = tx.Exec(ctx, `
			INSERT INTO payments (entity_uuid, tenant_id, outlet_id, order_uuid, amount, change_amount, payment_method, payment_date)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8)
			ON CONFLICT (entity_uuid) DO NOTHING
		`, p.EntityUUID, oc.TenantID, oc.OutletID, p.OrderUUID, p.Amount, p.ChangeAmount, p.PaymentMethod, p.PaymentDate)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal sync payments"})
			return
		}
	}

	// 6. Expenses (Upsert + support soft-delete sync)
	for _, e := range req.Expenses {
		if e.EntityUUID == "" || e.Amount < 0 {
			continue
		}
		_, err = tx.Exec(ctx, `
			INSERT INTO expenses (entity_uuid, tenant_id, outlet_id, category, description, amount, expense_date, deleted_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8)
			ON CONFLICT (entity_uuid) DO UPDATE SET
				deleted_at = COALESCE(EXCLUDED.deleted_at, expenses.deleted_at)
			WHERE expenses.tenant_id = EXCLUDED.tenant_id AND expenses.outlet_id = EXCLUDED.outlet_id
		`, e.EntityUUID, oc.TenantID, oc.OutletID, e.Category, e.Description, e.Amount, e.ExpenseDate, e.DeletedAt)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal sync expenses"})
			return
		}
	}

	// 7. Cashier Shifts (Last-Write-Wins)
	for _, sh := range req.CashierShifts {
		if sh.EntityUUID == "" {
			continue
		}
		_, err = tx.Exec(ctx, `
			INSERT INTO cashier_shifts (entity_uuid, tenant_id, outlet_id, username, opening_cash, expected_cash, closing_cash, difference, status, opened_at, closed_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)
			ON CONFLICT (entity_uuid) DO UPDATE SET
				expected_cash = EXCLUDED.expected_cash,
				closing_cash = EXCLUDED.closing_cash,
				difference = EXCLUDED.difference,
				status = EXCLUDED.status,
				closed_at = EXCLUDED.closed_at
			WHERE cashier_shifts.tenant_id = EXCLUDED.tenant_id AND cashier_shifts.outlet_id = EXCLUDED.outlet_id
		`, sh.EntityUUID, oc.TenantID, oc.OutletID, sh.Username, sh.OpeningCash, sh.ExpectedCash, sh.ClosingCash, sh.Difference, sh.Status, sh.OpenedAt, sh.ClosedAt)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal sync cashier_shifts"})
			return
		}
	}

	// 8. Inventory Items (Last-Write-Wins + cegah duplikat nama+satuan per cabang)
	for _, inv := range req.InventoryItems {
		inv.Name = strings.TrimSpace(inv.Name)
		if inv.EntityUUID == "" || inv.Name == "" {
			continue
		}
		var existingUUID string
		if errMatch := tx.QueryRow(ctx, `
			SELECT entity_uuid FROM inventory_items
			WHERE tenant_id = $1 AND outlet_id = $2 AND LOWER(TRIM(name)) = LOWER($3) AND LOWER(TRIM(unit)) = LOWER($4) AND deleted_at IS NULL
			ORDER BY updated_at DESC LIMIT 1
		`, oc.TenantID, oc.OutletID, inv.Name, inv.Unit).Scan(&existingUUID); errMatch == nil && existingUUID != "" {
			inv.EntityUUID = existingUUID
		}
		_, err = tx.Exec(ctx, `
			INSERT INTO inventory_items (entity_uuid, tenant_id, outlet_id, name, unit, stock, min_stock, cost_price, updated_at, deleted_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)
			ON CONFLICT (entity_uuid) DO UPDATE SET
				name = EXCLUDED.name,
				unit = EXCLUDED.unit,
				stock = EXCLUDED.stock,
				min_stock = EXCLUDED.min_stock,
				cost_price = EXCLUDED.cost_price,
				updated_at = EXCLUDED.updated_at,
				deleted_at = EXCLUDED.deleted_at
			WHERE inventory_items.tenant_id = EXCLUDED.tenant_id AND inventory_items.outlet_id = EXCLUDED.outlet_id AND EXCLUDED.updated_at >= inventory_items.updated_at
		`, inv.EntityUUID, oc.TenantID, oc.OutletID, inv.Name, inv.Unit, inv.Stock, inv.MinStock, inv.CostPrice, inv.UpdatedAt, inv.DeletedAt)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal sync inventory_items"})
			return
		}
	}

	// 9. Inventory Logs (Append-only delta)
	for _, l := range req.InventoryLogs {
		if l.EntityUUID == "" {
			continue
		}
		_, err = tx.Exec(ctx, `
			INSERT INTO inventory_logs (entity_uuid, tenant_id, outlet_id, item_name, unit, change_amount, log_type, notes, created_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)
			ON CONFLICT (entity_uuid) DO NOTHING
		`, l.EntityUUID, oc.TenantID, oc.OutletID, l.ItemName, l.Unit, l.ChangeAmount, l.LogType, l.Notes, l.CreatedAt)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal sync inventory_logs"})
			return
		}
	}

	// 10. Voucher Usages (Append-only + atomic increment used_count, strictly scoped to tenant voucher)
	for _, vu := range req.VoucherUsages {
		if vu.EntityUUID == "" || vu.VoucherUUID == "" || vu.DiscountAmount < 0 {
			continue
		}
		tag, err := tx.Exec(ctx, `
			INSERT INTO voucher_usages (entity_uuid, tenant_id, outlet_id, voucher_uuid, order_uuid, discount_amount, used_at)
			SELECT $1,$2,$3,$4,$5,$6,$7
			FROM vouchers v
			WHERE v.entity_uuid = $4 AND v.tenant_id = $2
			ON CONFLICT (entity_uuid) DO NOTHING
		`, vu.EntityUUID, oc.TenantID, oc.OutletID, vu.VoucherUUID, vu.OrderUUID, vu.DiscountAmount, vu.UsedAt)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal sync voucher_usages"})
			return
		}
		if tag.RowsAffected() > 0 {
			if _, err = tx.Exec(ctx, `
				UPDATE vouchers SET used_count = used_count + 1, updated_at = NOW()
				WHERE tenant_id = $1 AND entity_uuid = $2
			`, oc.TenantID, vu.VoucherUUID); err != nil {
				WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal update vouchers.used_count"})
				return
			}
		}
	}

	// 11. Audit Logs (Append-only)
	for _, a := range req.AuditLogs {
		if a.EntityUUID == "" {
			continue
		}
		_, err = tx.Exec(ctx, `
			INSERT INTO audit_logs (entity_uuid, tenant_id, outlet_id, username, action, entity_type, entity_id, details, created_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)
			ON CONFLICT (entity_uuid) DO NOTHING
		`, a.EntityUUID, oc.TenantID, oc.OutletID, a.Username, a.Action, a.EntityType, a.EntityID, a.Details, a.CreatedAt)
		if err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal sync audit_logs"})
			return
		}
	}

	// Update outlets.last_sync_at
	_, _ = tx.Exec(ctx, `UPDATE outlets SET last_sync_at = NOW(), updated_at = NOW() WHERE id = $1`, oc.OutletID)

	if err := tx.Commit(ctx); err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal commit transaksi sync"})
		return
	}

	resp := map[string]any{
		"ok":        true,
		"synced_at": time.Now().UTC(),
		"tenant_id": oc.TenantID,
		"outlet_id": oc.OutletID,
	}
	if len(skippedDupComm) > 0 {
		resp["skipped_commission_uuids"] = skippedDupComm
	}
	WriteJSON(w, http.StatusOK, resp)
}

func parseSince(raw string) time.Time {
	if raw == "" {
		return time.Unix(0, 0).UTC()
	}
	if t, err := time.Parse(time.RFC3339Nano, raw); err == nil {
		return t.UTC()
	}
	if t, err := time.Parse(time.RFC3339, raw); err == nil {
		return t.UTC()
	}
	return time.Unix(0, 0).UTC()
}

func (s *Server) queryServices(ctx context.Context, tenantID int64, since time.Time) ([]map[string]any, error) {
	rows, err := s.DB.Query(ctx, `
		SELECT entity_uuid, name, unit, price, duration_days, is_active, updated_at, deleted_at
		FROM services
		WHERE tenant_id = $1 AND updated_at >= $2
		ORDER BY updated_at ASC
	`, tenantID, since)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make([]map[string]any, 0)
	for rows.Next() {
		var uuid, name, unit string
		var price, dur int
		var active bool
		var updatedAt time.Time
		var deletedAt *time.Time
		if err := rows.Scan(&uuid, &name, &unit, &price, &dur, &active, &updatedAt, &deletedAt); err != nil {
			return nil, err
		}
		out = append(out, map[string]any{
			"entity_uuid": uuid, "name": name, "unit": unit, "price": price,
			"duration_days": dur, "is_active": active, "updated_at": updatedAt, "deleted_at": deletedAt,
		})
	}
	return out, nil
}

func (s *Server) queryVouchers(ctx context.Context, tenantID int64, since time.Time) ([]map[string]any, error) {
	rows, err := s.DB.Query(ctx, `
		SELECT entity_uuid, code, discount_type, value, min_order, max_discount, usage_limit, used_count, valid_until, is_active, updated_at
		FROM vouchers
		WHERE tenant_id = $1 AND updated_at >= $2
		ORDER BY updated_at ASC
	`, tenantID, since)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make([]map[string]any, 0)
	for rows.Next() {
		var uuid, code, dtype string
		var value, minOrder, used int
		var maxDisc, limit *int
		var validUntil *time.Time
		var active bool
		var updatedAt time.Time
		if err := rows.Scan(&uuid, &code, &dtype, &value, &minOrder, &maxDisc, &limit, &used, &validUntil, &active, &updatedAt); err != nil {
			return nil, err
		}
		out = append(out, map[string]any{
			"entity_uuid": uuid, "code": code, "discount_type": dtype, "value": value,
			"min_order": minOrder, "max_discount": maxDisc, "usage_limit": limit,
			"used_count": used, "valid_until": validUntil, "is_active": active, "updated_at": updatedAt,
		})
	}
	return out, nil
}

// HandleSyncPull returns delta updates from server -> phone (services, vouchers, customers, deposit_transactions).
func (s *Server) HandleSyncPull(w http.ResponseWriter, r *http.Request) {
	oc, err := s.ResolveStoreKey(r.Context(), r.Header.Get("x-store-key"))
	if err != nil {
		WriteJSON(w, http.StatusUnauthorized, map[string]string{"error": err.Error()})
		return
	}
	if oc.Plan != "pro" {
		WriteJSON(w, http.StatusPaymentRequired, map[string]string{"error": "sinkronisasi cloud hanya aktif pada paket Pro"})
		return
	}
	since := parseSince(r.URL.Query().Get("since"))
	ctx := r.Context()

	services, err := s.queryServices(ctx, oc.TenantID, since)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca services"})
		return
	}
	vouchers, err := s.queryVouchers(ctx, oc.TenantID, since)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca vouchers"})
		return
	}

	cRows, err := s.DB.Query(ctx, `
		SELECT entity_uuid, name, COALESCE(phone,''), COALESCE(address,''), deposit_balance, quota_kg, loyalty_points, COALESCE(preferences,''), total_orders, total_spent, updated_at, deleted_at
		FROM customers
		WHERE tenant_id = $1 AND updated_at >= $2
		ORDER BY updated_at ASC
	`, oc.TenantID, since)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca customers"})
		return
	}
	defer cRows.Close()
	customers := make([]map[string]any, 0)
	for cRows.Next() {
		var uuid, name, phone, addr, prefs string
		var dep, pts, totalOrders, totalSpent int
		var quota float64
		var updatedAt time.Time
		var deletedAt *time.Time
		if err := cRows.Scan(&uuid, &name, &phone, &addr, &dep, &quota, &pts, &prefs, &totalOrders, &totalSpent, &updatedAt, &deletedAt); err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "scan customers gagal"})
			return
		}
		customers = append(customers, map[string]any{
			"entity_uuid": uuid, "name": name, "phone": phone, "address": addr,
			"deposit_balance": dep, "quota_kg": quota, "loyalty_points": pts,
			"preferences": prefs, "total_orders": totalOrders, "total_spent": totalSpent,
			"updated_at": updatedAt, "deleted_at": deletedAt,
		})
	}

	dtRows, err := s.DB.Query(ctx, `
		SELECT entity_uuid, COALESCE(customer_uuid,''), tx_type, amount, quota_kg, COALESCE(notes,''), created_at
		FROM deposit_transactions
		WHERE tenant_id = $1 AND created_at >= $2
		ORDER BY created_at ASC
	`, oc.TenantID, since)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal membaca deposit_transactions"})
		return
	}
	defer dtRows.Close()
	deposits := make([]map[string]any, 0)
	for dtRows.Next() {
		var uuid, cuuid, txType, notes string
		var amount int
		var quota float64
		var createdAt time.Time
		if err := dtRows.Scan(&uuid, &cuuid, &txType, &amount, &quota, &notes, &createdAt); err != nil {
			WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "scan deposit_transactions gagal"})
			return
		}
		deposits = append(deposits, map[string]any{
			"entity_uuid": uuid, "customer_uuid": cuuid, "tx_type": txType,
			"amount": amount, "quota_kg": quota, "notes": notes, "created_at": createdAt,
		})
	}

	// Selalu kirim daftar lengkap staff/karyawan (jumlah kecil per tenant) agar perubahan role,
	// tarif komisi, atau upgrade dari APK versi lama langsung tersinkron penuh tanpa terhalang delta timestamp.
	cashiers, _ := s.queryCashiers(ctx, oc.TenantID, oc.OutletID, time.Unix(0, 0).UTC())
	commReports, _ := s.queryCommissionReports(ctx, oc.TenantID, oc.OutletID, since)

	WriteJSON(w, http.StatusOK, map[string]any{
		"server_time":          time.Now().UTC(),
		"services":             services,
		"vouchers":             vouchers,
		"customers":            customers,
		"deposit_transactions": deposits,
		"cashiers":             cashiers,
		"commission_reports":   commReports,
	})
}

func (s *Server) queryCashiers(ctx context.Context, tenantID, outletID int64, since time.Time) ([]map[string]any, error) {
	rows, err := s.DB.Query(ctx, `
		SELECT entity_uuid, username, password_hash, name,
		       COALESCE(role,'kasir'), COALESCE(commission_rate,0), COALESCE(commission_type,'per_order'),
		       (is_active AND (outlet_id IS NULL OR outlet_id = $2)) AS active_for_outlet,
		       updated_at
		FROM cashier_users
		WHERE tenant_id = $1 AND updated_at >= $3
		ORDER BY name ASC
	`, tenantID, outletID, since)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	list := make([]map[string]any, 0)
	for rows.Next() {
		var uuid, uname, phash, name, role, ctype string
		var rate int
		var activeForOutlet bool
		var uAt time.Time
		if rows.Scan(&uuid, &uname, &phash, &name, &role, &rate, &ctype, &activeForOutlet, &uAt) == nil {
			list = append(list, map[string]any{
				"entity_uuid": uuid, "username": uname, "password_hash": phash,
				"name": name, "role": normalizeStaffRole(role),
				"commission_rate": rate, "commission_type": normalizeCommissionType(ctype, role),
				"is_active": activeForOutlet, "updated_at": uAt,
			})
		}
	}
	return list, nil
}

func (s *Server) queryCommissionReports(ctx context.Context, tenantID, outletID int64, since time.Time) ([]map[string]any, error) {
	rows, err := s.DB.Query(ctx, `
		SELECT entity_uuid, username, COALESCE(employee_name,''), COALESCE(role,'kasir'),
		       quantity, COALESCE(rate_type,'per_kg'), commission_rate, amount,
		       COALESCE(invoice_no,''), COALESCE(notes,''), status, report_date, updated_at
		FROM commission_reports
		WHERE tenant_id = $1 AND outlet_id = $2 AND updated_at >= $3
		ORDER BY report_date DESC
		LIMIT 500
	`, tenantID, outletID, since)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	list := make([]map[string]any, 0)
	for rows.Next() {
		var uuid, uname, ename, role, rtype, inv, notes, st string
		var qty float64
		var rate, amt int
		var rAt, uAt time.Time
		if rows.Scan(&uuid, &uname, &ename, &role, &qty, &rtype, &rate, &amt, &inv, &notes, &st, &rAt, &uAt) == nil {
			list = append(list, map[string]any{
				"entity_uuid": uuid, "username": uname, "employee_name": ename, "role": role,
				"quantity": qty, "rate_type": rtype, "commission_rate": rate, "amount": amt,
				"invoice_no": inv, "notes": notes, "status": st, "report_date": rAt, "updated_at": uAt,
			})
		}
	}
	return list, nil
}

// HandleSyncRestore returns full outlet snapshot for Cloud Restore on a new phone.
func (s *Server) HandleSyncRestore(w http.ResponseWriter, r *http.Request) {
	oc, err := s.ResolveStoreKey(r.Context(), r.Header.Get("x-store-key"))
	if err != nil {
		WriteJSON(w, http.StatusUnauthorized, map[string]string{"error": err.Error()})
		return
	}
	if oc.Plan != "pro" {
		WriteJSON(w, http.StatusPaymentRequired, map[string]string{"error": "Cloud Restore hanya tersedia untuk paket Pro"})
		return
	}
	ctx := r.Context()
	epoch := time.Unix(0, 0).UTC()

	services, _ := s.queryServices(ctx, oc.TenantID, epoch)
	vouchers, _ := s.queryVouchers(ctx, oc.TenantID, epoch)
	cashiers, _ := s.queryCashiers(ctx, oc.TenantID, oc.OutletID, epoch)
	commReports, _ := s.queryCommissionReports(ctx, oc.TenantID, oc.OutletID, epoch)

	// Customers milik owner ini (lintas cabang agar saldo deposit & kuota ikut terpulihkan)
	cRows, err := s.DB.Query(ctx, `
		SELECT entity_uuid, name, COALESCE(phone,''), COALESCE(address,''),
		       deposit_balance, quota_kg, loyalty_points, COALESCE(preferences,''),
		       total_orders, total_spent, last_order_date, updated_at, deleted_at
		FROM customers
		WHERE tenant_id = $1 AND deleted_at IS NULL
		ORDER BY name ASC
	`, oc.TenantID)
	customers := make([]map[string]any, 0)
	if err == nil {
		defer cRows.Close()
		for cRows.Next() {
			var uuid, name, phone, addr, prefs string
			var dep, points, tOrders, tSpent int
			var quota float64
			var lastOrder, delAt *time.Time
			var uAt time.Time
			if cRows.Scan(&uuid, &name, &phone, &addr, &dep, &quota, &points, &prefs, &tOrders, &tSpent, &lastOrder, &uAt, &delAt) == nil {
				customers = append(customers, map[string]any{
					"entity_uuid": uuid, "name": name, "phone": phone, "address": addr,
					"deposit_balance": dep, "quota_kg": quota, "loyalty_points": points,
					"preferences": prefs, "total_orders": tOrders, "total_spent": tSpent,
					"last_order_date": lastOrder, "updated_at": uAt, "deleted_at": delAt,
				})
			}
		}
	}

	// Orders milik cabang ini (hanya yang aktif / belum dihapus)
	oRows, err := s.DB.Query(ctx, `
		SELECT o.entity_uuid, o.tracking_token, o.invoice_no, COALESCE(o.customer_uuid,''), o.customer_name,
		       COALESCE(c.phone, ''), o.status,
		       COALESCE(o.rack_location,''), o.is_delivery, COALESCE(o.courier_name,''), o.delivery_fee, o.discount,
		       COALESCE(o.voucher_code,''), o.total_price, o.paid, o.order_date, o.due_date, o.updated_at, o.deleted_at
		FROM orders o
		LEFT JOIN customers c ON c.entity_uuid = o.customer_uuid AND c.tenant_id = o.tenant_id
		WHERE o.tenant_id = $1 AND o.outlet_id = $2 AND o.deleted_at IS NULL
		ORDER BY o.order_date DESC
	`, oc.TenantID, oc.OutletID)
	if err != nil {
		WriteJSON(w, http.StatusInternalServerError, map[string]string{"error": "gagal restore orders"})
		return
	}
	defer oRows.Close()
	orders := make([]map[string]any, 0)
	for oRows.Next() {
		var uuid, tok, inv, cuuid, cname, cphone, status, rack, courier, vcode string
		var isDel bool
		var delFee, disc, total, paid int
		var oDate, uDate time.Time
		var due, deleted *time.Time
		if err := oRows.Scan(&uuid, &tok, &inv, &cuuid, &cname, &cphone, &status, &rack, &isDel, &courier, &delFee, &disc, &vcode, &total, &paid, &oDate, &due, &uDate, &deleted); err != nil {
			continue
		}
		orders = append(orders, map[string]any{
			"entity_uuid": uuid, "tracking_token": tok, "invoice_no": inv, "customer_uuid": cuuid,
			"customer_name": cname, "customer_phone": cphone, "status": status, "rack_location": rack,
			"is_delivery": isDel, "courier_name": courier, "delivery_fee": delFee, "discount": disc,
			"voucher_code": vcode, "total_price": total, "paid": paid, "order_date": oDate,
			"due_date": due, "updated_at": uDate, "deleted_at": deleted,
		})
	}

	// Order items milik cabang ini
	oiRows, err := s.DB.Query(ctx, `
		SELECT oi.entity_uuid, oi.order_uuid, oi.service_name, oi.unit, oi.quantity, oi.unit_price, oi.subtotal, COALESCE(oi.notes,'')
		FROM order_items oi
		JOIN orders o ON o.entity_uuid = oi.order_uuid AND o.tenant_id = oi.tenant_id
		WHERE oi.tenant_id = $1 AND oi.outlet_id = $2 AND o.deleted_at IS NULL
	`, oc.TenantID, oc.OutletID)
	orderItems := make([]map[string]any, 0)
	if err == nil {
		defer oiRows.Close()
		for oiRows.Next() {
			var uuid, ouuid, sname, unit, notes string
			var qty float64
			var uprice, sub int
			if oiRows.Scan(&uuid, &ouuid, &sname, &unit, &qty, &uprice, &sub, &notes) == nil {
				orderItems = append(orderItems, map[string]any{
					"entity_uuid": uuid, "order_uuid": ouuid, "service_name": sname,
					"unit": unit, "quantity": qty, "unit_price": uprice, "subtotal": sub, "notes": notes,
				})
			}
		}
	}

	// Payments milik cabang ini (agar Tab Laporan & omzet uang masuk utuh setelah ganti HP)
	pRows, err := s.DB.Query(ctx, `
		SELECT entity_uuid, COALESCE(order_uuid,''), amount, change_amount, payment_method, payment_date
		FROM payments
		WHERE tenant_id = $1 AND outlet_id = $2
		ORDER BY payment_date DESC
	`, oc.TenantID, oc.OutletID)
	payments := make([]map[string]any, 0)
	if err == nil {
		defer pRows.Close()
		for pRows.Next() {
			var uuid, ouuid, method string
			var amt, chg int
			var pDate time.Time
			if pRows.Scan(&uuid, &ouuid, &amt, &chg, &method, &pDate) == nil {
				payments = append(payments, map[string]any{
					"entity_uuid": uuid, "order_uuid": ouuid, "amount": amt,
					"change_amount": chg, "payment_method": method, "payment_date": pDate,
				})
			}
		}
	}

	// Expenses milik cabang ini (aktif / belum dihapus)
	eRows, err := s.DB.Query(ctx, `
		SELECT entity_uuid, category, description, amount, expense_date
		FROM expenses
		WHERE tenant_id = $1 AND outlet_id = $2 AND deleted_at IS NULL
		ORDER BY expense_date DESC
	`, oc.TenantID, oc.OutletID)
	expenses := make([]map[string]any, 0)
	if err == nil {
		defer eRows.Close()
		for eRows.Next() {
			var uuid, cat, desc string
			var amt int
			var eDate time.Time
			if eRows.Scan(&uuid, &cat, &desc, &amt, &eDate) == nil {
				expenses = append(expenses, map[string]any{
					"entity_uuid": uuid, "category": cat, "description": desc,
					"amount": amt, "expense_date": eDate,
				})
			}
		}
	}

	// Inventory items milik cabang ini (aktif / belum dihapus)
	iiRows, err := s.DB.Query(ctx, `
		SELECT entity_uuid, name, unit, stock, min_stock, cost_price, updated_at, deleted_at
		FROM inventory_items
		WHERE tenant_id = $1 AND outlet_id = $2 AND deleted_at IS NULL
	`, oc.TenantID, oc.OutletID)
	invItems := make([]map[string]any, 0)
	if err == nil {
		defer iiRows.Close()
		for iiRows.Next() {
			var uuid, name, unit string
			var stock, minStock float64
			var cost int
			var uAt time.Time
			var delAt *time.Time
			if iiRows.Scan(&uuid, &name, &unit, &stock, &minStock, &cost, &uAt, &delAt) == nil {
				invItems = append(invItems, map[string]any{
					"entity_uuid": uuid, "name": name, "unit": unit, "stock": stock,
					"min_stock": minStock, "cost_price": cost, "updated_at": uAt, "deleted_at": delAt,
				})
			}
		}
	}

	WriteJSON(w, http.StatusOK, map[string]any{
		"server_time":     time.Now().UTC(),
		"tenant_name":     oc.TenantName,
		"outlet_name":     oc.OutletName,
		"services":        services,
		"vouchers":           vouchers,
		"cashiers":           cashiers,
		"commission_reports": commReports,
		"customers":          customers,
		"orders":          orders,
		"order_items":     orderItems,
		"payments":        payments,
		"expenses":        expenses,
		"inventory_items": invItems,
	})
}
