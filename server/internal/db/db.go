package db

import (
	"context"
	"fmt"
	"log"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

func Connect(ctx context.Context, databaseURL string) (*pgxpool.Pool, error) {
	if databaseURL == "" {
		return nil, nil
	}
	cfg, err := pgxpool.ParseConfig(databaseURL)
	if err != nil {
		return nil, fmt.Errorf("parse DATABASE_URL: %w", err)
	}
	// Sesuai tuning hemat RAM VPS 1 GB (max_connections = 30).
	cfg.MaxConns = 12
	cfg.MinConns = 1
	cfg.MaxConnLifetime = 30 * time.Minute

	pool, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		return nil, fmt.Errorf("connect PostgreSQL: %w", err)
	}
	pingCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	if err := pool.Ping(pingCtx); err != nil {
		pool.Close()
		return nil, fmt.Errorf("ping PostgreSQL: %w", err)
	}
	// Migrasi kolom ringan & idempotent untuk VPS yang sudah jalan sebelumnya.
	_, _ = pool.Exec(pingCtx, `ALTER TABLE expenses ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ`)
	_, _ = pool.Exec(pingCtx, `ALTER TABLE tenants ADD COLUMN IF NOT EXISTS registration_source TEXT NOT NULL DEFAULT 'self'`)
	_, _ = pool.Exec(pingCtx, `ALTER TABLE outlets ADD COLUMN IF NOT EXISTS store_key_plain TEXT`)
	_, _ = pool.Exec(pingCtx, `ALTER TABLE cashier_users ADD COLUMN IF NOT EXISTS role TEXT NOT NULL DEFAULT 'kasir'`)
	_, _ = pool.Exec(pingCtx, `ALTER TABLE cashier_users ADD COLUMN IF NOT EXISTS commission_rate INTEGER NOT NULL DEFAULT 0`)
	_, _ = pool.Exec(pingCtx, `ALTER TABLE cashier_users ADD COLUMN IF NOT EXISTS commission_type TEXT NOT NULL DEFAULT 'per_order'`)
	_, _ = pool.Exec(pingCtx, `
		CREATE TABLE IF NOT EXISTS commission_reports (
			id BIGSERIAL PRIMARY KEY,
			entity_uuid TEXT UNIQUE NOT NULL,
			tenant_id BIGINT NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
			outlet_id BIGINT NOT NULL REFERENCES outlets(id) ON DELETE CASCADE,
			username TEXT NOT NULL,
			employee_name TEXT NOT NULL DEFAULT '',
			role TEXT NOT NULL DEFAULT 'kasir',
			quantity DOUBLE PRECISION NOT NULL DEFAULT 1,
			rate_type TEXT NOT NULL DEFAULT 'per_kg',
			commission_rate INTEGER NOT NULL DEFAULT 0,
			amount INTEGER NOT NULL DEFAULT 0,
			invoice_no TEXT,
			notes TEXT,
			status TEXT NOT NULL DEFAULT 'pending',
			report_date TIMESTAMPTZ NOT NULL DEFAULT NOW(),
			updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
			approved_at TIMESTAMPTZ
		)
	`)
	_, _ = pool.Exec(pingCtx, `CREATE INDEX IF NOT EXISTS idx_commission_reports_tenant ON commission_reports(tenant_id, report_date DESC)`)
	// Bersihkan duplikat services & inventory_items akibat seed lokal multi-cabang (idempotent, soft-delete baris lama).
	// Catatan: kedua tabel memakai PRIMARY KEY `entity_uuid` (tidak ada kolom `id`).
	if _, err := pool.Exec(pingCtx, `
		WITH ranked AS (
			SELECT entity_uuid, ROW_NUMBER() OVER (
				PARTITION BY tenant_id, LOWER(TRIM(name)), LOWER(TRIM(unit))
				ORDER BY updated_at DESC, entity_uuid DESC
			) AS rn
			FROM services
			WHERE deleted_at IS NULL
		)
		UPDATE services SET deleted_at = NOW(), is_active = FALSE, updated_at = NOW()
		WHERE entity_uuid IN (SELECT entity_uuid FROM ranked WHERE rn > 1)
	`); err != nil {
		log.Printf("db dedup services warning: %v", err)
	}
	if _, err := pool.Exec(pingCtx, `
		WITH ranked AS (
			SELECT entity_uuid, ROW_NUMBER() OVER (
				PARTITION BY tenant_id, outlet_id, LOWER(TRIM(name)), LOWER(TRIM(unit))
				ORDER BY updated_at DESC, entity_uuid DESC
			) AS rn
			FROM inventory_items
			WHERE deleted_at IS NULL
		)
		UPDATE inventory_items SET deleted_at = NOW(), updated_at = NOW()
		WHERE entity_uuid IN (SELECT entity_uuid FROM ranked WHERE rn > 1)
	`); err != nil {
		log.Printf("db dedup inventory_items warning: %v", err)
	}
	return pool, nil
}
