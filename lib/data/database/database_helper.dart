import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';
import 'package:flutter_laundry_offline_app/core/constants/app_constants.dart';
import 'package:flutter_laundry_offline_app/core/utils/password_helper.dart';

class DatabaseHelper {
  static final DatabaseHelper instance = DatabaseHelper._init();
  static Database? _database;
  static Future<Database>? _opening;

  /// Nama file database. Test mengganti nilai ini supaya tiap file test
  /// memakai database sendiri.
  static String databaseName = AppConstants.databaseName;

  DatabaseHelper._init();

  Future<Database> get database async {
    if (_database != null) return _database!;
    // Cegah dua pemanggil membuka database bersamaan (onCreate jalan dua kali).
    _opening ??= _initDB(databaseName);
    try {
      _database = await _opening!;
    } finally {
      _opening = null;
    }
    return _database!;
  }

  /// Path lengkap file database yang dipakai.
  Future<String> get databasePath async =>
      join(await getDatabasesPath(), databaseName);

  Future<Database> _initDB(String filePath) async {
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, filePath);

    return await openDatabase(
      path,
      version: AppConstants.databaseVersion,
      onCreate: _createDB,
      onUpgrade: _upgradeDB,
      onConfigure: _configureDB,
    );
  }

  Future<void> _configureDB(Database db) async {
    // Enable foreign keys
    await db.execute('PRAGMA foreign_keys = ON');
  }

  Future<void> _createDB(Database db, int version) async {
    // Create Users table
    await db.execute('''
      CREATE TABLE users (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        username TEXT UNIQUE NOT NULL,
        password_hash TEXT NOT NULL,
        name TEXT NOT NULL,
        role TEXT NOT NULL,
        is_active INTEGER DEFAULT 1,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    // Create Customers table
    await db.execute('''
      CREATE TABLE customers (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        phone TEXT UNIQUE,
        address TEXT,
        notes TEXT,
        total_orders INTEGER DEFAULT 0,
        total_spent INTEGER DEFAULT 0,
        deposit_balance INTEGER DEFAULT 0,
        quota_kg REAL DEFAULT 0,
        loyalty_points INTEGER DEFAULT 0,
        preferences TEXT,
        last_order_date TEXT,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    // Create Services table
    await db.execute('''
      CREATE TABLE services (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        unit TEXT NOT NULL,
        price INTEGER NOT NULL,
        duration_days INTEGER DEFAULT 3,
        is_active INTEGER DEFAULT 1,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    // Create Orders table
    await db.execute('''
      CREATE TABLE orders (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoice_no TEXT UNIQUE NOT NULL,
        customer_id INTEGER,
        customer_name TEXT NOT NULL,
        customer_phone TEXT,
        order_date TEXT NOT NULL,
        due_date TEXT,
        status TEXT NOT NULL,
        total_items INTEGER DEFAULT 0,
        total_weight REAL DEFAULT 0,
        total_price INTEGER NOT NULL,
        discount INTEGER DEFAULT 0,
        delivery_fee INTEGER DEFAULT 0,
        is_delivery INTEGER DEFAULT 0,
        pickup_address TEXT,
        courier_name TEXT,
        rack_location TEXT,
        paid INTEGER DEFAULT 0,
        notes TEXT,
        created_by INTEGER,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (customer_id) REFERENCES customers(id) ON DELETE SET NULL,
        FOREIGN KEY (created_by) REFERENCES users(id) ON DELETE SET NULL
      )
    ''');

    // Create Order Items table
    await db.execute('''
      CREATE TABLE order_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        order_id INTEGER NOT NULL,
        service_id INTEGER,
        service_name TEXT NOT NULL,
        quantity REAL NOT NULL,
        unit TEXT NOT NULL,
        price_per_unit INTEGER NOT NULL,
        subtotal INTEGER NOT NULL,
        FOREIGN KEY (order_id) REFERENCES orders(id) ON DELETE CASCADE,
        FOREIGN KEY (service_id) REFERENCES services(id) ON DELETE SET NULL
      )
    ''');

    // Create Payments table
    await db.execute('''
      CREATE TABLE payments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        order_id INTEGER NOT NULL,
        amount INTEGER NOT NULL,
        change INTEGER DEFAULT 0,
        payment_date TEXT NOT NULL,
        payment_method TEXT NOT NULL,
        notes TEXT,
        received_by INTEGER,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (order_id) REFERENCES orders(id) ON DELETE CASCADE,
        FOREIGN KEY (received_by) REFERENCES users(id) ON DELETE SET NULL
      )
    ''');

    // Create App Settings table
    await db.execute('''
      CREATE TABLE app_settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');

    // Create Phase A v4 tables
    await _createV4Tables(db);

    // Create Phase A+ v5 tables (shift, komisi, mesin, B2B)
    await _createV5Tables(db);

    // Create Phase B v6 sync columns & tables (entity_uuid, tracking_token, vouchers, sync_queue)
    await _createV6Schema(db);

    // Create v8 schema (multi-role user commissions & approval status)
    await _createV8Schema(db);

    // Create indexes
    await _createIndexes(db);

    // Seed default data
    await _seedData(db);
  }

  Future<void> _createV4Tables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS deposit_transactions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        customer_id INTEGER NOT NULL,
        type TEXT NOT NULL,
        amount INTEGER DEFAULT 0,
        quota_kg REAL DEFAULT 0,
        order_id INTEGER,
        notes TEXT,
        created_by INTEGER,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (customer_id) REFERENCES customers(id) ON DELETE CASCADE,
        FOREIGN KEY (order_id) REFERENCES orders(id) ON DELETE SET NULL,
        FOREIGN KEY (created_by) REFERENCES users(id) ON DELETE SET NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS expenses (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        category TEXT NOT NULL,
        description TEXT NOT NULL,
        amount INTEGER NOT NULL,
        expense_date TEXT NOT NULL,
        notes TEXT,
        created_by INTEGER,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (created_by) REFERENCES users(id) ON DELETE SET NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS inventory_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        unit TEXT NOT NULL,
        stock REAL DEFAULT 0,
        min_stock REAL DEFAULT 0,
        cost_per_unit INTEGER DEFAULT 0,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS inventory_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        item_id INTEGER NOT NULL,
        change_amount REAL NOT NULL,
        type TEXT NOT NULL,
        notes TEXT,
        created_by INTEGER,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (item_id) REFERENCES inventory_items(id) ON DELETE CASCADE,
        FOREIGN KEY (created_by) REFERENCES users(id) ON DELETE SET NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS audit_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER,
        username TEXT,
        action TEXT NOT NULL,
        entity_type TEXT NOT NULL,
        entity_id TEXT,
        details TEXT,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    await db.execute('CREATE INDEX IF NOT EXISTS idx_deposit_customer ON deposit_transactions(customer_id)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_expenses_date ON expenses(expense_date)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_inventory_logs_item ON inventory_logs(item_id)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_audit_logs_created ON audit_logs(created_at)');
  }

  Future<void> _seedDefaultInventory(Database db) async {
    final countResult = await db.rawQuery('SELECT COUNT(*) as count FROM inventory_items');
    final count = (countResult.first['count'] as int?) ?? 0;
    if (count > 0) return;

    final defaults = [
      {'name': 'Deterjen Cair', 'unit': 'liter', 'stock': 10.0, 'min_stock': 2.0, 'cost_per_unit': 18000},
      {'name': 'Pewangi / Parfum', 'unit': 'liter', 'stock': 5.0, 'min_stock': 1.0, 'cost_per_unit': 35000},
      {'name': 'Pelembut Pakaian', 'unit': 'liter', 'stock': 5.0, 'min_stock': 1.0, 'cost_per_unit': 20000},
      {'name': 'Plastik Packing', 'unit': 'pack', 'stock': 10.0, 'min_stock': 2.0, 'cost_per_unit': 12000},
    ];

    for (final item in defaults) {
      await db.insert('inventory_items', item);
    }
  }

  Future<void> _createIndexes(Database db) async {
    // Users indexes
    await db.execute('CREATE INDEX idx_users_username ON users(username)');
    await db.execute('CREATE INDEX idx_users_role ON users(role)');

    // Customers indexes
    await db.execute('CREATE INDEX idx_customers_phone ON customers(phone)');
    await db.execute('CREATE INDEX idx_customers_name ON customers(name)');

    // Orders indexes
    await db.execute('CREATE INDEX idx_orders_status ON orders(status)');
    await db.execute('CREATE INDEX idx_orders_date ON orders(order_date)');
    await db.execute('CREATE INDEX idx_orders_invoice ON orders(invoice_no)');
    await db.execute('CREATE INDEX idx_orders_customer ON orders(customer_id)');

    // Order Items indexes
    await db.execute('CREATE INDEX idx_order_items_order ON order_items(order_id)');

    // Payments indexes
    await db.execute('CREATE INDEX idx_payments_order ON payments(order_id)');
    await db.execute('CREATE INDEX idx_payments_date ON payments(payment_date)');
  }

  Future<void> _seedData(Database db) async {
    // Seed default owner
    final passwordHash = PasswordHelper.hashPassword(AppConstants.defaultOwnerPassword);
    await db.insert('users', {
      'username': AppConstants.defaultOwnerUsername,
      'password_hash': passwordHash,
      'name': AppConstants.defaultOwnerName,
      'role': 'owner',
      'is_active': 1,
    });

    // Seed default services
    final services = [
      {'name': 'Cuci Kering', 'unit': 'kg', 'price': 8000, 'duration_days': 3},
      {'name': 'Cuci Setrika', 'unit': 'kg', 'price': 10000, 'duration_days': 3},
      {'name': 'Setrika Saja', 'unit': 'kg', 'price': 5000, 'duration_days': 2},
      {'name': 'Cuci Bed Cover', 'unit': 'pcs', 'price': 25000, 'duration_days': 4},
      {'name': 'Cuci Karpet', 'unit': 'pcs', 'price': 35000, 'duration_days': 5},
      {'name': 'Cuci Boneka', 'unit': 'pcs', 'price': 15000, 'duration_days': 3},
    ];

    for (final service in services) {
      await db.insert('services', {
        ...service,
        'is_active': 1,
      });
    }

    // Seed default settings
    final settings = {
      AppConstants.keyLaundryName: AppConstants.defaultLaundryName,
      AppConstants.keyLaundryAddress: AppConstants.defaultLaundryAddress,
      AppConstants.keyLaundryPhone: AppConstants.defaultLaundryPhone,
      AppConstants.keyInvoicePrefix: AppConstants.defaultInvoicePrefix,
      AppConstants.keyPrinterAddress: '',
      AppConstants.keyLastInvoiceDate: '',
      AppConstants.keyLastInvoiceNumber: '0',
      AppConstants.keyQrisPayload: '',
    };

    for (final entry in settings.entries) {
      await db.insert('app_settings', {
        'key': entry.key,
        'value': entry.value,
      });
    }

    await _seedDefaultInventory(db);
  }

  /// Migrasi hanya MENAMBAH kolom; data lama tidak pernah dihapus.
  /// Setiap langkah dicek dulu supaya aman bila dijalankan ulang.
  Future<void> _upgradeDB(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      // Add change column to payments table
      await _addColumnIfMissing(db, 'payments', 'change', 'INTEGER DEFAULT 0');
    }
    if (oldVersion < 3) {
      // Diskon per order (rupiah) - versi resmi Des 2026
      await _addColumnIfMissing(db, 'orders', 'discount', 'INTEGER DEFAULT 0');
    }
    if (oldVersion < 4) {
      // Customers v4 columns (deposit, kuota kg, loyalitas, preferensi)
      await _addColumnIfMissing(db, 'customers', 'deposit_balance', 'INTEGER DEFAULT 0');
      await _addColumnIfMissing(db, 'customers', 'quota_kg', 'REAL DEFAULT 0');
      await _addColumnIfMissing(db, 'customers', 'loyalty_points', 'INTEGER DEFAULT 0');
      await _addColumnIfMissing(db, 'customers', 'preferences', 'TEXT');

      // Orders v4 columns (antar-jemput & nomor rak)
      await _addColumnIfMissing(db, 'orders', 'delivery_fee', 'INTEGER DEFAULT 0');
      await _addColumnIfMissing(db, 'orders', 'is_delivery', 'INTEGER DEFAULT 0');
      await _addColumnIfMissing(db, 'orders', 'pickup_address', 'TEXT');
      await _addColumnIfMissing(db, 'orders', 'courier_name', 'TEXT');
      await _addColumnIfMissing(db, 'orders', 'rack_location', 'TEXT');

      // New v4 tables & defaults
      await _createV4Tables(db);
      await _seedDefaultInventory(db);
      await db.rawInsert(
        'INSERT OR IGNORE INTO app_settings (key, value) VALUES (?, ?)',
        [AppConstants.keyQrisPayload, ''],
      );
    }
    if (oldVersion < 5) {
      await _createV5Tables(db);
    }
    if (oldVersion < 6) {
      await _createV6Schema(db);
    }
    if (oldVersion < 7) {
      await _addColumnIfMissing(db, 'users', 'last_synced_at', 'TEXT');
    }
    if (oldVersion < 8) {
      await _createV8Schema(db);
    }
  }

  Future<void> _createV8Schema(Database db) async {
    await _addColumnIfMissing(db, 'users', 'commission_rate', 'INTEGER DEFAULT 0');
    await _addColumnIfMissing(db, 'users', 'commission_type', "TEXT DEFAULT 'per_order'");

    await _addColumnIfMissing(db, 'commissions', 'entity_uuid', 'TEXT');
    await _addColumnIfMissing(db, 'commissions', 'user_id', 'INTEGER');
    await _addColumnIfMissing(db, 'commissions', 'username', 'TEXT');
    await _addColumnIfMissing(db, 'commissions', 'employee_name', 'TEXT');
    await _addColumnIfMissing(db, 'commissions', 'role', 'TEXT');
    await _addColumnIfMissing(db, 'commissions', 'rate_type', "TEXT DEFAULT 'per_kg'");
    await _addColumnIfMissing(db, 'commissions', 'commission_rate', 'INTEGER DEFAULT 0');
    await _addColumnIfMissing(db, 'commissions', 'status', "TEXT DEFAULT 'approved'");
    await _addColumnIfMissing(db, 'commissions', 'updated_at', 'TEXT');
    await _addColumnIfMissing(db, 'commissions', 'last_synced_at', 'TEXT');
  }

  Future<void> _createV6Schema(Database db) async {
    // Kolom sync pada tabel eksisting (aman jika dipanggil ulang)
    await _addColumnIfMissing(db, 'users', 'last_synced_at', 'TEXT');
    await _addColumnIfMissing(db, 'orders', 'entity_uuid', 'TEXT');
    await _addColumnIfMissing(db, 'orders', 'tracking_token', 'TEXT');
    await _addColumnIfMissing(db, 'orders', 'last_synced_at', 'TEXT');
    await _addColumnIfMissing(db, 'orders', 'deleted_at', 'TEXT');

    await _addColumnIfMissing(db, 'order_items', 'entity_uuid', 'TEXT');
    await _addColumnIfMissing(db, 'order_items', 'last_synced_at', 'TEXT');
    await _addColumnIfMissing(db, 'order_items', 'deleted_at', 'TEXT');

    await _addColumnIfMissing(db, 'payments', 'entity_uuid', 'TEXT');
    await _addColumnIfMissing(db, 'payments', 'last_synced_at', 'TEXT');

    await _addColumnIfMissing(db, 'expenses', 'entity_uuid', 'TEXT');
    await _addColumnIfMissing(db, 'expenses', 'last_synced_at', 'TEXT');
    await _addColumnIfMissing(db, 'expenses', 'deleted_at', 'TEXT');

    await _addColumnIfMissing(db, 'cashier_shifts', 'entity_uuid', 'TEXT');
    await _addColumnIfMissing(db, 'cashier_shifts', 'last_synced_at', 'TEXT');

    await _addColumnIfMissing(db, 'inventory_items', 'entity_uuid', 'TEXT');
    await _addColumnIfMissing(db, 'inventory_items', 'last_synced_at', 'TEXT');
    await _addColumnIfMissing(db, 'inventory_items', 'deleted_at', 'TEXT');

    await _addColumnIfMissing(db, 'inventory_logs', 'entity_uuid', 'TEXT');
    await _addColumnIfMissing(db, 'inventory_logs', 'last_synced_at', 'TEXT');

    await _addColumnIfMissing(db, 'audit_logs', 'entity_uuid', 'TEXT');
    await _addColumnIfMissing(db, 'audit_logs', 'last_synced_at', 'TEXT');

    await _addColumnIfMissing(db, 'customers', 'entity_uuid', 'TEXT');
    await _addColumnIfMissing(db, 'customers', 'last_synced_at', 'TEXT');
    await _addColumnIfMissing(db, 'customers', 'deleted_at', 'TEXT');

    await _addColumnIfMissing(db, 'deposit_transactions', 'entity_uuid', 'TEXT');
    await _addColumnIfMissing(db, 'deposit_transactions', 'last_synced_at', 'TEXT');

    await _addColumnIfMissing(db, 'services', 'entity_uuid', 'TEXT');
    await _addColumnIfMissing(db, 'services', 'last_synced_at', 'TEXT');
    await _addColumnIfMissing(db, 'services', 'deleted_at', 'TEXT');

    // Tabel voucher & antrean sinkronisasi lokal
    await db.execute('''
      CREATE TABLE IF NOT EXISTS vouchers (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        entity_uuid TEXT UNIQUE,
        code TEXT UNIQUE NOT NULL,
        discount_type TEXT NOT NULL DEFAULT 'fixed',
        value INTEGER NOT NULL DEFAULT 0,
        min_order INTEGER NOT NULL DEFAULT 0,
        max_discount INTEGER,
        usage_limit INTEGER,
        used_count INTEGER NOT NULL DEFAULT 0,
        valid_until TEXT,
        is_active INTEGER NOT NULL DEFAULT 1,
        updated_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS voucher_usages (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        entity_uuid TEXT UNIQUE,
        voucher_uuid TEXT NOT NULL,
        order_uuid TEXT,
        discount_amount INTEGER NOT NULL DEFAULT 0,
        used_at TEXT NOT NULL,
        last_synced_at TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS sync_queue (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        entity_type TEXT NOT NULL,
        entity_uuid TEXT NOT NULL,
        op TEXT NOT NULL DEFAULT 'upsert',
        payload_json TEXT NOT NULL,
        retry_count INTEGER NOT NULL DEFAULT 0,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    await db.execute('CREATE INDEX IF NOT EXISTS idx_orders_entity_uuid ON orders(entity_uuid)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_orders_tracking_token ON orders(tracking_token)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_vouchers_code ON vouchers(code)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_queue_created ON sync_queue(created_at)');

    // Backfill entity_uuid & tracking_token untuk data order lama (tanpa menghapus data)
    await db.execute('''
      UPDATE orders
      SET entity_uuid = lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' || substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(2))) || '-' || lower(hex(randomblob(6)))
      WHERE entity_uuid IS NULL OR entity_uuid = ''
    ''');
    await db.execute('''
      UPDATE orders
      SET tracking_token = lower(hex(randomblob(10)))
      WHERE tracking_token IS NULL OR tracking_token = ''
    ''');

    // Seed default setting cloud (kosong / offline murni)
    final defaults = {
      AppConstants.keyApiBaseUrl: '',
      AppConstants.keyTrackBaseUrl: '',
      AppConstants.keyStoreKey: '',
      AppConstants.keyCloudPlan: 'free',
      AppConstants.keyCloudStatus: 'offline',
      AppConstants.keyCloudExpiresAt: '',
      AppConstants.keyLastSyncedAt: '',
      AppConstants.keySyncEnabled: '0',
    };
    for (final entry in defaults.entries) {
      await db.rawInsert(
        'INSERT OR IGNORE INTO app_settings (key, value) VALUES (?, ?)',
        [entry.key, entry.value],
      );
    }
  }

  Future<void> _createV5Tables(Database db) async {
    // 1. Shift Kasir & Tutup Buku
    await db.execute('''
      CREATE TABLE IF NOT EXISTS cashier_shifts (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER,
        username TEXT NOT NULL,
        opening_cash INTEGER NOT NULL DEFAULT 0,
        expected_cash INTEGER NOT NULL DEFAULT 0,
        closing_cash INTEGER,
        difference INTEGER,
        status TEXT NOT NULL DEFAULT 'open',
        opened_at TEXT NOT NULL,
        closed_at TEXT,
        notes TEXT,
        FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE SET NULL
      )
    ''');

    // 4. Komisi Karyawan / Borongan
    await db.execute('''
      CREATE TABLE IF NOT EXISTS employees (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        role TEXT NOT NULL,
        commission_rate INTEGER NOT NULL DEFAULT 0,
        rate_type TEXT NOT NULL DEFAULT 'per_kg',
        is_active INTEGER DEFAULT 1,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS commissions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        employee_id INTEGER NOT NULL,
        order_id INTEGER,
        invoice_no TEXT,
        quantity REAL NOT NULL DEFAULT 1,
        amount INTEGER NOT NULL,
        notes TEXT,
        commission_date TEXT NOT NULL,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (employee_id) REFERENCES employees(id) ON DELETE CASCADE,
        FOREIGN KEY (order_id) REFERENCES orders(id) ON DELETE SET NULL
      )
    ''');

    // 6. Manajemen Aset & Jadwal Servis Mesin
    await db.execute('''
      CREATE TABLE IF NOT EXISTS machines (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        type TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'active',
        last_service_date TEXT,
        next_service_date TEXT,
        notes TEXT,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS machine_services (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        machine_id INTEGER NOT NULL,
        service_date TEXT NOT NULL,
        description TEXT NOT NULL,
        cost INTEGER NOT NULL DEFAULT 0,
        notes TEXT,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (machine_id) REFERENCES machines(id) ON DELETE CASCADE
      )
    ''');

    // 7. Tagihan Gabungan B2B (Tempo / Bulanan)
    await db.execute('''
      CREATE TABLE IF NOT EXISTS b2b_invoices (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoice_no TEXT UNIQUE NOT NULL,
        customer_id INTEGER,
        customer_name TEXT NOT NULL,
        customer_phone TEXT,
        period_label TEXT NOT NULL,
        order_count INTEGER NOT NULL DEFAULT 0,
        total_amount INTEGER NOT NULL DEFAULT 0,
        paid_amount INTEGER NOT NULL DEFAULT 0,
        due_date TEXT,
        status TEXT NOT NULL DEFAULT 'unpaid',
        notes TEXT,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (customer_id) REFERENCES customers(id) ON DELETE SET NULL
      )
    ''');

    await db.execute('CREATE INDEX IF NOT EXISTS idx_shifts_status ON cashier_shifts(status)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_commissions_emp ON commissions(employee_id)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_commissions_date ON commissions(commission_date)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_machine_services_mid ON machine_services(machine_id)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_b2b_status ON b2b_invoices(status)');
  }

  Future<void> _addColumnIfMissing(
    Database db,
    String table,
    String column,
    String definition,
  ) async {
    final info = await db.rawQuery('PRAGMA table_info($table)');
    final exists = info.any((c) => c['name'] == column);
    if (!exists) {
      await db.execute('ALTER TABLE $table ADD COLUMN "$column" $definition');
    }
  }

  // Utility methods
  Future<void> close() async {
    final db = _database;
    _database = null;
    if (db != null && db.isOpen) await db.close();
  }

  Future<void> deleteDatabase() async {
    await close();
    await databaseFactory.deleteDatabase(await databasePath);
  }

  Future<void> resetDatabase() async {
    await deleteDatabase();
    await database; // This will recreate the database
  }
}
