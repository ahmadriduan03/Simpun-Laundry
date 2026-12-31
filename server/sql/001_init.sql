-- Simpun Laundry Multi-Tenant Schema (PostgreSQL 16/17)
-- Dirancang untuk 1 APK + 1 VPS kecil (tanpa Docker) melayani banyak pengusaha & banyak cabang.

CREATE TABLE IF NOT EXISTS plans (
    code          TEXT PRIMARY KEY,              -- 'free' | 'pro'
    name          TEXT NOT NULL,
    monthly_price INTEGER NOT NULL DEFAULT 0,
    yearly_price  INTEGER NOT NULL DEFAULT 0,
    max_outlets   INTEGER NOT NULL DEFAULT 1,
    is_active     BOOLEAN NOT NULL DEFAULT TRUE,
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

INSERT INTO plans (code, name, monthly_price, yearly_price, max_outlets)
VALUES
  ('free', 'Free (Offline)', 0, 0, 1),
  ('pro', 'Pro (Cloud & Multi-Cabang)', 89000, 979000, 5)
ON CONFLICT (code) DO NOTHING;

CREATE TABLE IF NOT EXISTS tenants (
    id                  BIGSERIAL PRIMARY KEY,
    name                TEXT NOT NULL,
    owner_name          TEXT NOT NULL,
    owner_email         TEXT UNIQUE NOT NULL,
    owner_phone         TEXT,
    plan                TEXT NOT NULL DEFAULT 'free' REFERENCES plans(code),
    max_outlets         INTEGER NOT NULL DEFAULT 1,
    subscription_status TEXT NOT NULL DEFAULT 'trial', -- 'trial' | 'active' | 'pending_payment' | 'suspended'
    registration_source TEXT NOT NULL DEFAULT 'self',  -- 'self' | 'admin_bypass'
    expires_at          TIMESTAMPTZ,
    branding_logo_url   TEXT,
    tracking_promo_text TEXT,
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS owner_users (
    id            BIGSERIAL PRIMARY KEY,
    tenant_id     BIGINT NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
    name          TEXT NOT NULL,
    email         TEXT UNIQUE NOT NULL,
    password_hash TEXT NOT NULL,
    role          TEXT NOT NULL DEFAULT 'owner', -- 'super_admin' | 'owner' | 'branch_manager'
    is_active     BOOLEAN NOT NULL DEFAULT TRUE,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS outlets (
    id             BIGSERIAL PRIMARY KEY,
    tenant_id      BIGINT NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
    code           TEXT NOT NULL,
    name           TEXT NOT NULL,
    address        TEXT,
    phone          TEXT,                -- Nomor WA masing-masing cabang
    shipping_mode  TEXT NOT NULL DEFAULT 'free', -- 'free' | 'flat' | 'distance'
    shipping_flat_fee INTEGER NOT NULL DEFAULT 0,
    shipping_per_km   INTEGER NOT NULL DEFAULT 2000,
    shipping_min_fee  INTEGER NOT NULL DEFAULT 0,
    shipping_max_km   NUMERIC(6,2) NOT NULL DEFAULT 10,
    lat            DOUBLE PRECISION,
    lng            DOUBLE PRECISION,
    store_key_hash TEXT UNIQUE NOT NULL, -- SHA-256 dari store_key tetap cabang
    must_change_password BOOLEAN NOT NULL DEFAULT TRUE,
    is_active      BOOLEAN NOT NULL DEFAULT TRUE,
    last_sync_at   TIMESTAMPTZ,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (tenant_id, code)
);

-- Relasi pembatasan akses cabang untuk akun role 'branch_manager'
CREATE TABLE IF NOT EXISTS owner_user_outlets (
    owner_user_id BIGINT NOT NULL REFERENCES owner_users(id) ON DELETE CASCADE,
    outlet_id     BIGINT NOT NULL REFERENCES outlets(id) ON DELETE CASCADE,
    PRIMARY KEY (owner_user_id, outlet_id)
);

-- Token reset password owner (sekali pakai, dikirim via Brevo API)
CREATE TABLE IF NOT EXISTS password_reset_tokens (
    token_hash    TEXT PRIMARY KEY,
    owner_user_id BIGINT NOT NULL REFERENCES owner_users(id) ON DELETE CASCADE,
    expires_at    TIMESTAMPTZ NOT NULL,
    used_at       TIMESTAMPTZ,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS subscription_orders (
    id            BIGSERIAL PRIMARY KEY,
    invoice_no    TEXT UNIQUE NOT NULL,
    tenant_id     BIGINT NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
    plan_code     TEXT NOT NULL REFERENCES plans(code),
    billing_cycle TEXT NOT NULL DEFAULT 'monthly', -- 'monthly' | 'yearly'
    amount        INTEGER NOT NULL,
    method        TEXT NOT NULL DEFAULT 'doit',    -- 'doit' | 'manual'
    external_id   TEXT,
    status        TEXT NOT NULL DEFAULT 'pending', -- 'pending' | 'paid' | 'expired'
    payment_proof_url TEXT,
    paid_at       TIMESTAMPTZ,
    email_sent_at TIMESTAMPTZ,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS platform_settings (
    key        TEXT PRIMARY KEY,
    value      TEXT NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Tabel Operasional Sync (semua membawa tenant_id + outlet_id + entity_uuid)

CREATE TABLE IF NOT EXISTS customers (
    entity_uuid     TEXT PRIMARY KEY,
    tenant_id       BIGINT NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
    outlet_id       BIGINT NOT NULL REFERENCES outlets(id) ON DELETE CASCADE,
    name            TEXT NOT NULL,
    phone           TEXT,
    address         TEXT,
    deposit_balance INTEGER NOT NULL DEFAULT 0,
    quota_kg        NUMERIC(10,2) NOT NULL DEFAULT 0,
    loyalty_points  INTEGER NOT NULL DEFAULT 0,
    preferences     TEXT,
    total_orders    INTEGER NOT NULL DEFAULT 0,
    total_spent     INTEGER NOT NULL DEFAULT 0,
    last_order_date TIMESTAMPTZ,
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    deleted_at      TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS services (
    entity_uuid   TEXT PRIMARY KEY,
    tenant_id     BIGINT NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
    name          TEXT NOT NULL,
    unit          TEXT NOT NULL, -- 'kg' | 'pcs' | 'm2'
    price         INTEGER NOT NULL,
    duration_days INTEGER NOT NULL DEFAULT 3,
    is_active     BOOLEAN NOT NULL DEFAULT TRUE,
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    deleted_at    TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS vouchers (
    entity_uuid   TEXT PRIMARY KEY,
    tenant_id     BIGINT NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
    code          TEXT NOT NULL,
    discount_type TEXT NOT NULL, -- 'fixed' | 'percent'
    value         INTEGER NOT NULL,
    min_order     INTEGER NOT NULL DEFAULT 0,
    max_discount  INTEGER,
    usage_limit   INTEGER,
    used_count    INTEGER NOT NULL DEFAULT 0,
    valid_until   TIMESTAMPTZ,
    is_active     BOOLEAN NOT NULL DEFAULT TRUE,
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (tenant_id, code)
);

CREATE TABLE IF NOT EXISTS orders (
    entity_uuid    TEXT PRIMARY KEY,
    tenant_id      BIGINT NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
    outlet_id      BIGINT NOT NULL REFERENCES outlets(id) ON DELETE CASCADE,
    tracking_token TEXT UNIQUE NOT NULL,
    invoice_no     TEXT NOT NULL,
    customer_uuid  TEXT,
    customer_name  TEXT NOT NULL,
    status         TEXT NOT NULL, -- 'pending' | 'process' | 'ready' | 'done'
    rack_location  TEXT,
    is_delivery    BOOLEAN NOT NULL DEFAULT FALSE,
    courier_name   TEXT,
    delivery_fee   INTEGER NOT NULL DEFAULT 0,
    delivery_status TEXT NOT NULL DEFAULT 'none', -- 'none' | 'pickup_requested' | 'picked_up' | 'out_for_delivery' | 'delivered'
    pickup_address TEXT,
    delivery_maps_url TEXT,
    delivery_proof_url TEXT,
    delivered_at   TIMESTAMPTZ,
    discount       INTEGER NOT NULL DEFAULT 0,
    voucher_code   TEXT,
    total_price    INTEGER NOT NULL DEFAULT 0,
    paid           INTEGER NOT NULL DEFAULT 0,
    order_date     TIMESTAMPTZ NOT NULL,
    due_date       TIMESTAMPTZ,
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    deleted_at     TIMESTAMPTZ
);

-- Detail item order (kg / pcs / m2) untuk menu Order & Logistik serta Layanan Terlaris
CREATE TABLE IF NOT EXISTS order_items (
    entity_uuid  TEXT PRIMARY KEY,
    tenant_id    BIGINT NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
    outlet_id    BIGINT NOT NULL REFERENCES outlets(id) ON DELETE CASCADE,
    order_uuid   TEXT NOT NULL REFERENCES orders(entity_uuid) ON DELETE CASCADE,
    service_name TEXT NOT NULL,
    unit         TEXT NOT NULL, -- 'kg' | 'pcs' | 'm2'
    quantity     NUMERIC(10,2) NOT NULL DEFAULT 1,
    unit_price   INTEGER NOT NULL DEFAULT 0,
    subtotal     INTEGER NOT NULL DEFAULT 0,
    notes        TEXT,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Event pemakaian kode promo/voucher dari HP -> Server (increment atomik vouchers.used_count)
CREATE TABLE IF NOT EXISTS voucher_usages (
    entity_uuid     TEXT PRIMARY KEY,
    tenant_id       BIGINT NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
    outlet_id       BIGINT NOT NULL REFERENCES outlets(id) ON DELETE CASCADE,
    voucher_uuid    TEXT NOT NULL REFERENCES vouchers(entity_uuid) ON DELETE CASCADE,
    order_uuid      TEXT,
    discount_amount INTEGER NOT NULL DEFAULT 0,
    used_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS payments (
    entity_uuid    TEXT PRIMARY KEY,
    tenant_id      BIGINT NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
    outlet_id      BIGINT NOT NULL REFERENCES outlets(id) ON DELETE CASCADE,
    order_uuid     TEXT,
    amount         INTEGER NOT NULL,
    change_amount  INTEGER NOT NULL DEFAULT 0,
    payment_method TEXT NOT NULL,
    payment_date   TIMESTAMPTZ NOT NULL
);

CREATE TABLE IF NOT EXISTS deposit_transactions (
    entity_uuid   TEXT PRIMARY KEY,
    tenant_id     BIGINT NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
    outlet_id     BIGINT NOT NULL REFERENCES outlets(id) ON DELETE CASCADE,
    customer_uuid TEXT,
    tx_type       TEXT NOT NULL,
    amount        INTEGER NOT NULL DEFAULT 0,
    quota_kg      NUMERIC(10,2) NOT NULL DEFAULT 0,
    notes         TEXT,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS expenses (
    entity_uuid  TEXT PRIMARY KEY,
    tenant_id    BIGINT NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
    outlet_id    BIGINT NOT NULL REFERENCES outlets(id) ON DELETE CASCADE,
    category     TEXT NOT NULL,
    description  TEXT NOT NULL,
    amount       INTEGER NOT NULL,
    expense_date TIMESTAMPTZ NOT NULL,
    deleted_at   TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS cashier_shifts (
    entity_uuid   TEXT PRIMARY KEY,
    tenant_id     BIGINT NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
    outlet_id     BIGINT NOT NULL REFERENCES outlets(id) ON DELETE CASCADE,
    username      TEXT NOT NULL,
    opening_cash  INTEGER NOT NULL DEFAULT 0,
    expected_cash INTEGER NOT NULL DEFAULT 0,
    closing_cash  INTEGER,
    difference    INTEGER,
    status        TEXT NOT NULL,
    opened_at     TIMESTAMPTZ NOT NULL,
    closed_at     TIMESTAMPTZ
);

-- Daftar bahan baku per cabang untuk alert stock <= min_stock
CREATE TABLE IF NOT EXISTS inventory_items (
    entity_uuid TEXT PRIMARY KEY,
    tenant_id   BIGINT NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
    outlet_id   BIGINT NOT NULL REFERENCES outlets(id) ON DELETE CASCADE,
    name        TEXT NOT NULL,
    unit        TEXT NOT NULL, -- 'ml' | 'liter' | 'gram' | 'kg' | 'pcs'
    stock       NUMERIC(10,2) NOT NULL DEFAULT 0,
    min_stock   NUMERIC(10,2) NOT NULL DEFAULT 0,
    cost_price  INTEGER NOT NULL DEFAULT 0,
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    deleted_at  TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS inventory_logs (
    entity_uuid   TEXT PRIMARY KEY,
    tenant_id     BIGINT NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
    outlet_id     BIGINT NOT NULL REFERENCES outlets(id) ON DELETE CASCADE,
    item_name     TEXT NOT NULL,
    unit          TEXT NOT NULL,
    change_amount NUMERIC(10,2) NOT NULL,
    log_type      TEXT NOT NULL,
    notes         TEXT,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS audit_logs (
    entity_uuid TEXT PRIMARY KEY,
    tenant_id   BIGINT NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
    outlet_id   BIGINT NOT NULL REFERENCES outlets(id) ON DELETE CASCADE,
    username    TEXT,
    action      TEXT NOT NULL,
    entity_type TEXT NOT NULL,
    entity_id   TEXT,
    details     TEXT,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Antrean Request Jemput Pelanggan (dari track.domainmu.id/jemput/)
CREATE TABLE IF NOT EXISTS cashier_users (
    entity_uuid   TEXT PRIMARY KEY,
    tenant_id     BIGINT NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
    outlet_id     BIGINT REFERENCES outlets(id) ON DELETE CASCADE, -- NULL = berlaku semua cabang
    username      TEXT NOT NULL,
    password_hash TEXT NOT NULL, -- format PBKDF2 kompatibel mobile offline
    name          TEXT NOT NULL,
    is_active     BOOLEAN NOT NULL DEFAULT TRUE,
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (tenant_id, username)
);

CREATE TABLE IF NOT EXISTS pickup_requests (
    id             BIGSERIAL PRIMARY KEY,
    ref_code       TEXT UNIQUE NOT NULL,
    tenant_id      BIGINT NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
    outlet_id      BIGINT NOT NULL REFERENCES outlets(id) ON DELETE CASCADE,
    customer_name  TEXT NOT NULL,
    customer_phone TEXT NOT NULL,
    pickup_address TEXT NOT NULL,
    maps_url       TEXT,
    pickup_date    DATE NOT NULL,
    pickup_slot    TEXT NOT NULL,
    estimated_weight_kg    NUMERIC(6,2) NOT NULL DEFAULT 0,
    estimated_distance_km  NUMERIC(6,2) NOT NULL DEFAULT 0,
    estimated_shipping_fee INTEGER NOT NULL DEFAULT 0,
    estimated_total_price  INTEGER NOT NULL DEFAULT 0,
    notes          TEXT,
    status         TEXT NOT NULL DEFAULT 'requested', -- 'requested' | 'assigned' | 'picked_up' | 'cancelled'
    courier_name   TEXT,
    proof_url      TEXT,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Indexes gabungan multi-tenant untuk performa cepat
CREATE INDEX IF NOT EXISTS idx_orders_tenant_outlet_updated ON orders(tenant_id, outlet_id, updated_at);
CREATE INDEX IF NOT EXISTS idx_pickup_requests_outlet_status ON pickup_requests(tenant_id, outlet_id, status, pickup_date);
CREATE INDEX IF NOT EXISTS idx_order_items_tenant_order ON order_items(tenant_id, order_uuid);
CREATE INDEX IF NOT EXISTS idx_payments_tenant_date ON payments(tenant_id, payment_date);
CREATE INDEX IF NOT EXISTS idx_expenses_tenant_date ON expenses(tenant_id, expense_date);
CREATE INDEX IF NOT EXISTS idx_shifts_tenant_opened ON cashier_shifts(tenant_id, opened_at);
CREATE INDEX IF NOT EXISTS idx_inventory_items_tenant_outlet ON inventory_items(tenant_id, outlet_id);
CREATE INDEX IF NOT EXISTS idx_voucher_usages_tenant_voucher ON voucher_usages(tenant_id, voucher_uuid);
CREATE INDEX IF NOT EXISTS idx_deposit_tx_tenant_customer ON deposit_transactions(tenant_id, customer_uuid);
CREATE INDEX IF NOT EXISTS idx_audit_tenant_created ON audit_logs(tenant_id, created_at);
CREATE INDEX IF NOT EXISTS idx_customers_tenant_updated ON customers(tenant_id, updated_at);
