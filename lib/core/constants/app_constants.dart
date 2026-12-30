class AppConstants {
  AppConstants._();

  // App Info
  static const String appName = 'Simpun';
  static const String appVersion = '1.0.0';
  static const int appBuildNumber = 1;
  static const String appDescription = 'Aplikasi Kasir Laundry UMKM Indonesia - Full Offline, Jalan Tanpa Internet!';

  // Database
  static const String databaseName = 'laundryfull.db';
  static const int databaseVersion = 6;

  // Invoice
  static const String defaultInvoicePrefix = 'LNDR';
  static const int invoiceNumberLength = 4;

  // Default Values
  static const int defaultServiceDuration = 3; // days
  static const String defaultPaymentMethod = 'cash';

  // Pagination
  static const int defaultPageSize = 20;
  static const int recentOrdersLimit = 5;

  // Date Formats
  static const String dateFormat = 'dd MMM yyyy';
  static const String dateTimeFormat = 'dd MMM yyyy HH:mm';
  static const String dateFormatShort = 'dd/MM/yy';
  static const String timeFormat = 'HH:mm';
  static const String invoiceDateFormat = 'yyMMdd';

  // Printer
  static const int printerPaperWidth = 58; // mm
  static const int printerCharPerLine = 32;

  // Validation
  static const int minPasswordLength = 6;
  static const int maxPasswordLength = 20;
  static const int minUsernameLength = 3;
  static const int maxUsernameLength = 20;

  // Default Admin Credentials
  static const String defaultOwnerUsername = 'owner';
  static const String defaultOwnerPassword = 'admin123';
  static const String defaultOwnerName = 'Owner Laundry';

  // Settings Keys
  static const String keyLaundryName = 'laundry_name';
  static const String keyLaundryAddress = 'laundry_address';
  static const String keyLaundryPhone = 'laundry_phone';
  static const String keyInvoicePrefix = 'invoice_prefix';
  static const String keyPrinterAddress = 'printer_address';
  static const String keyLastInvoiceDate = 'last_invoice_date';
  static const String keyLastInvoiceNumber = 'last_invoice_number';
  static const String keyQrisPayload = 'qris_payload';

  // Cloud / Hybrid Sync Keys (Fase B Tahap 1)
  static const String defaultApiBaseUrl = 'https://api.simpun.biz.id';
  static const String defaultTrackBaseUrl = 'https://track.simpun.biz.id';
  static const String keyApiBaseUrl = 'api_base_url';
  static const String keyTrackBaseUrl = 'track_base_url';
  static const String keyStoreKey = 'store_key';
  static const String keyCloudPlan = 'cloud_plan';
  static const String keyCloudStatus = 'cloud_status';
  static const String keyCloudExpiresAt = 'cloud_expires_at';
  static const String keyCloudOwnerName = 'cloud_owner_name';
  static const String keyCloudTenantName = 'cloud_tenant_name';
  static const String keyLastSyncedAt = 'last_synced_at';
  static const String keySyncEnabled = 'sync_enabled';

  // Default Laundry Info
  static const String defaultLaundryName = 'Simpun';
  static const String defaultLaundryAddress = 'Jalan Palagan Jago Flutter, Sleman, DIY';
  static const String defaultLaundryPhone = '6285640899224';
}
