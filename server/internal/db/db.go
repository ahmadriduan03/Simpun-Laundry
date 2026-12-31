package db

import (
	"context"
	"fmt"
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
	return pool, nil
}
