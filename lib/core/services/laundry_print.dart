import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import 'package:flutter_laundry_offline_app/data/models/order.dart';
import 'package:flutter_laundry_offline_app/data/repositories/settings_repository.dart';
import 'package:flutter_laundry_offline_app/core/utils/currency_formatter.dart';
import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/core/utils/quantity_formatter.dart';
import 'package:flutter_laundry_offline_app/core/utils/receipt_text.dart';
import 'package:flutter_laundry_offline_app/core/constants/app_constants.dart';

class LaundryPrint {
  LaundryPrint._init();

  static final LaundryPrint instance = LaundryPrint._init();

  final SettingsRepository _settingsRepository = SettingsRepository();

  Future<Map<String, String>> _getLaundryInfo() async {
    final settings = await _settingsRepository.getAllSettings();
    return {
      'name': ReceiptText.clean(settings[AppConstants.keyLaundryName] ??
          AppConstants.defaultLaundryName),
      'address': ReceiptText.clean(settings[AppConstants.keyLaundryAddress] ??
          AppConstants.defaultLaundryAddress),
      'phone': ReceiptText.clean(settings[AppConstants.keyLaundryPhone] ??
          AppConstants.defaultLaundryPhone),
    };
  }

  /// Print order receipt
  /// [order] - Order data to print
  /// [paperSize] - Paper size (PaperSize.mm58 or PaperSize.mm80)
  /// [paperSizeMm] - Paper size in mm ('58' or '80') for separator calculation
  Future<List<int>> printOrderReceipt(
    Order order, {
    PaperSize paperSize = PaperSize.mm58,
    String paperSizeMm = '58',
  }) async {
    List<int> bytes = [];

    final profile = await CapabilityProfile.load();
    final generator = Generator(paperSize, profile);

    // Get laundry info from settings
    final laundryInfo = await _getLaundryInfo();

    // Define separator based on paper size
    final String separator = paperSizeMm == '80'
        ? '------------------------------------------------'
        : '--------------------------------';

    bytes += generator.reset();

    // ========== HEADER ==========
    bytes += generator.text(
      laundryInfo['name'] ?? 'Laundry',
      styles: const PosStyles(
        bold: true,
        align: PosAlign.center,
        height: PosTextSize.size2,
        width: PosTextSize.size1,
      ),
    );

    bytes += generator.text(
      laundryInfo['address'] ?? '',
      styles: const PosStyles(
        bold: false,
        align: PosAlign.center,
      ),
    );

    bytes += generator.text(
      'Telp: ${laundryInfo['phone'] ?? '-'}',
      styles: const PosStyles(
        bold: false,
        align: PosAlign.center,
      ),
    );

    bytes += generator.text(
      separator,
      styles: const PosStyles(bold: false, align: PosAlign.center),
    );

    // ========== ORDER INFO ==========
    bytes += generator.text(
      'STRUK ORDER',
      styles: const PosStyles(
        bold: true,
        align: PosAlign.center,
        height: PosTextSize.size1,
        width: PosTextSize.size1,
      ),
    );

    bytes += generator.text(
      separator,
      styles: const PosStyles(bold: false, align: PosAlign.center),
    );

    // Invoice Number
    bytes += generator.row([
      PosColumn(
        text: 'No Invoice:',
        width: 4,
        styles: const PosStyles(align: PosAlign.left),
      ),
      PosColumn(
        text: order.invoiceNumber,
        width: 8,
        styles: const PosStyles(align: PosAlign.right, bold: true),
      ),
    ]);

    // Date
    bytes += generator.row([
      PosColumn(
        text: 'Tanggal:',
        width: 4,
        styles: const PosStyles(align: PosAlign.left),
      ),
      PosColumn(
        text: DateFormatter.formatDateTime(order.createdAt ?? DateTime.now()),
        width: 8,
        styles: const PosStyles(align: PosAlign.right),
      ),
    ]);

    // Customer
    bytes += generator.row([
      PosColumn(
        text: 'Pelanggan:',
        width: 4,
        styles: const PosStyles(align: PosAlign.left),
      ),
      PosColumn(
        text: ReceiptText.clean(order.customerName),
        width: 8,
        styles: const PosStyles(align: PosAlign.right, bold: true),
      ),
    ]);

    // Phone (if available)
    if (order.customerPhone != null && order.customerPhone!.isNotEmpty) {
      bytes += generator.row([
        PosColumn(
          text: 'HP:',
          width: 4,
          styles: const PosStyles(align: PosAlign.left),
        ),
        PosColumn(
          text: ReceiptText.clean(order.customerPhone!),
          width: 8,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);
    }

    // Status
    bytes += generator.row([
      PosColumn(
        text: 'Status:',
        width: 4,
        styles: const PosStyles(align: PosAlign.left),
      ),
      PosColumn(
        text: order.status.displayName,
        width: 8,
        styles: const PosStyles(align: PosAlign.right),
      ),
    ]);

    // Due Date
    if (order.dueDate != null) {
      bytes += generator.row([
        PosColumn(
          text: 'Ambil:',
          width: 4,
          styles: const PosStyles(align: PosAlign.left),
        ),
        PosColumn(
          text: DateFormatter.formatDate(order.dueDate!),
          width: 8,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);
    }

    bytes += generator.text(
      separator,
      styles: const PosStyles(bold: false, align: PosAlign.center),
    );

    // ========== ITEMS ==========
    bytes += generator.text(
      'DETAIL LAYANAN',
      styles: const PosStyles(
        bold: true,
        align: PosAlign.center,
      ),
    );

    bytes += generator.text(
      separator,
      styles: const PosStyles(bold: false, align: PosAlign.center),
    );

    for (final item in order.items ?? []) {
      // Service name
      bytes += generator.text(
        ReceiptText.clean(item.serviceName),
        styles: const PosStyles(align: PosAlign.left, bold: true),
      );

      // Quantity x Price = Subtotal
      bytes += generator.row([
        PosColumn(
          text: '${QuantityFormatter.withUnit(item.quantity, item.unit)} x ${CurrencyFormatter.formatNoSymbol(item.pricePerUnit)}',
          width: 8,
          styles: const PosStyles(align: PosAlign.left),
        ),
        PosColumn(
          text: CurrencyFormatter.formatNoSymbol(item.subtotal),
          width: 4,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);
    }

    bytes += generator.text(
      separator,
      styles: const PosStyles(bold: false, align: PosAlign.center),
    );

    // ========== SUBTOTAL, ONGKIR & DISKON ==========
    if (order.discount > 0 || order.deliveryFee > 0) {
      bytes += generator.row([
        PosColumn(
          text: 'Subtotal',
          width: 6,
          styles: const PosStyles(align: PosAlign.left),
        ),
        PosColumn(
          text: CurrencyFormatter.format(order.subtotal),
          width: 6,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);
      if (order.deliveryFee > 0) {
        bytes += generator.row([
          PosColumn(
            text: 'Ongkir Jemput',
            width: 6,
            styles: const PosStyles(align: PosAlign.left),
          ),
          PosColumn(
            text: CurrencyFormatter.format(order.deliveryFee),
            width: 6,
            styles: const PosStyles(align: PosAlign.right),
          ),
        ]);
      }
      if (order.discount > 0) {
        bytes += generator.row([
          PosColumn(
            text: 'Diskon',
            width: 6,
            styles: const PosStyles(align: PosAlign.left),
          ),
          PosColumn(
            text: '-${CurrencyFormatter.format(order.discount)}',
            width: 6,
            styles: const PosStyles(align: PosAlign.right),
          ),
        ]);
      }
    }

    // ========== TOTAL ==========
    bytes += generator.row([
      PosColumn(
        text: 'TOTAL',
        width: 6,
        styles: const PosStyles(align: PosAlign.left, bold: true),
      ),
      PosColumn(
        text: CurrencyFormatter.format(order.totalAmount),
        width: 6,
        styles: const PosStyles(align: PosAlign.right, bold: true),
      ),
    ]);

    // ========== PAYMENT INFO ==========
    // Uang diterima & kembalian diambil dari riwayat pembayaran
    // (order.paid dibatasi maksimal total sehingga tidak memuat kembalian).
    final payments = order.payments ?? const [];
    final cashIn = payments.fold<int>(0, (sum, p) => sum + p.amount);
    final totalChange = payments.fold<int>(0, (sum, p) => sum + p.change);

    if (order.paidAmount > 0) {
      bytes += generator.row([
        PosColumn(
          text: payments.isEmpty ? 'Dibayar' : 'Bayar',
          width: 6,
          styles: const PosStyles(align: PosAlign.left),
        ),
        PosColumn(
          text: CurrencyFormatter.format(payments.isEmpty ? order.paidAmount : cashIn),
          width: 6,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);

      final remaining = order.remainingPayment;
      if (remaining > 0) {
        // Belum lunas - tampilkan kurang
        bytes += generator.row([
          PosColumn(
            text: 'Kurang',
            width: 6,
            styles: const PosStyles(align: PosAlign.left, bold: true),
          ),
          PosColumn(
            text: CurrencyFormatter.format(remaining),
            width: 6,
            styles: const PosStyles(align: PosAlign.right, bold: true),
          ),
        ]);
      } else {
        // Lunas - cek apakah ada kembalian
        final change = totalChange;
        if (change > 0) {
          bytes += generator.row([
            PosColumn(
              text: 'Kembalian',
              width: 6,
              styles: const PosStyles(align: PosAlign.left, bold: true),
            ),
            PosColumn(
              text: CurrencyFormatter.format(change),
              width: 6,
              styles: const PosStyles(align: PosAlign.right, bold: true),
            ),
          ]);
        }
        bytes += generator.text(
          '*** LUNAS ***',
          styles: const PosStyles(
            bold: true,
            align: PosAlign.center,
            height: PosTextSize.size1,
            width: PosTextSize.size1,
          ),
        );
      }
    } else {
      bytes += generator.text(
        'Belum ada pembayaran',
        styles: const PosStyles(align: PosAlign.center),
      );
    }

    bytes += generator.text(
      separator,
      styles: const PosStyles(bold: false, align: PosAlign.center),
    );

    // ========== NOTES ==========
    if (order.notes != null && order.notes!.isNotEmpty) {
      bytes += generator.text(
        'Catatan:',
        styles: const PosStyles(align: PosAlign.left, bold: true),
      );
      bytes += generator.text(
        ReceiptText.clean(order.notes!),
        styles: const PosStyles(align: PosAlign.left),
      );
      bytes += generator.text(
        separator,
        styles: const PosStyles(bold: false, align: PosAlign.center),
      );
    }

    // ========== FOOTER ==========
    bytes += generator.text(
      'Terima kasih atas kepercayaan Anda',
      styles: const PosStyles(bold: false, align: PosAlign.center),
    );
    bytes += generator.text(
      'Simpan struk ini sebagai bukti',
      styles: const PosStyles(bold: false, align: PosAlign.center),
    );

    bytes += generator.feed(3);

    // Auto cut for 80mm paper
    if (paperSizeMm == '80') {
      bytes += generator.cut();
    }

    return bytes;
  }

  /// Print test receipt to verify printer connection
  Future<List<int>> printTest({
    PaperSize paperSize = PaperSize.mm58,
    String paperSizeMm = '58',
  }) async {
    List<int> bytes = [];

    final profile = await CapabilityProfile.load();
    final generator = Generator(paperSize, profile);

    // Get laundry info from settings
    final laundryInfo = await _getLaundryInfo();

    final String separator = paperSizeMm == '80'
        ? '------------------------------------------------'
        : '--------------------------------';

    bytes += generator.reset();

    // Header
    bytes += generator.text(
      laundryInfo['name'] ?? 'Laundry',
      styles: const PosStyles(
        bold: true,
        align: PosAlign.center,
        height: PosTextSize.size2,
        width: PosTextSize.size1,
      ),
    );

    bytes += generator.text(
      separator,
      styles: const PosStyles(bold: false, align: PosAlign.center),
    );

    bytes += generator.text(
      'TEST PRINT',
      styles: const PosStyles(
        bold: true,
        align: PosAlign.center,
        height: PosTextSize.size2,
        width: PosTextSize.size2,
      ),
    );

    bytes += generator.text(
      separator,
      styles: const PosStyles(bold: false, align: PosAlign.center),
    );

    bytes += generator.text(
      'Printer terhubung dengan baik!',
      styles: const PosStyles(align: PosAlign.center),
    );

    bytes += generator.text(
      'Ukuran kertas: ${paperSizeMm}mm',
      styles: const PosStyles(align: PosAlign.center),
    );

    bytes += generator.text(
      separator,
      styles: const PosStyles(bold: false, align: PosAlign.center),
    );

    bytes += generator.text(
      DateFormatter.formatDateTime(DateTime.now()),
      styles: const PosStyles(align: PosAlign.center),
    );

    bytes += generator.feed(3);

    if (paperSizeMm == '80') {
      bytes += generator.cut();
    }

    return bytes;
  }

  /// Cetak label / tag kantong pakaian pendek (58mm/80mm)
  Future<List<int>> printBagLabel(
    Order order, {
    PaperSize paperSize = PaperSize.mm58,
    String paperSizeMm = '58',
  }) async {
    final profile = await CapabilityProfile.load();
    final generator = Generator(paperSize, profile);
    final separator = paperSizeMm == '80' ? '------------------------------------------------' : '--------------------------------';
    List<int> bytes = [];

    bytes += generator.reset();
    bytes += generator.text(
      separator,
      styles: const PosStyles(align: PosAlign.center),
    );
    bytes += generator.text(
      ReceiptText.clean(order.invoiceNo),
      styles: const PosStyles(
        bold: true,
        align: PosAlign.center,
        height: PosTextSize.size2,
        width: PosTextSize.size2,
      ),
    );
    bytes += generator.text(
      ReceiptText.clean(order.customerName),
      styles: const PosStyles(
        bold: true,
        align: PosAlign.center,
        height: PosTextSize.size2,
      ),
    );
    if (order.rackLocation != null && order.rackLocation!.isNotEmpty) {
      bytes += generator.text(
        'RAK: ${ReceiptText.clean(order.rackLocation!)}',
        styles: const PosStyles(bold: true, align: PosAlign.center),
      );
    }
    bytes += generator.text(
      separator,
      styles: const PosStyles(align: PosAlign.center),
    );
    bytes += generator.text(
      'Item: ${order.totalItems} | Berat: ${QuantityFormatter.format(order.totalWeight)} kg',
      styles: const PosStyles(align: PosAlign.center),
    );
    if (order.dueDate != null) {
      bytes += generator.text(
        'Ambil: ${DateFormatter.formatDate(order.dueDate!)}',
        styles: const PosStyles(align: PosAlign.center),
      );
    }
    bytes += generator.text(
      order.isPaid ? 'STATUS: LUNAS' : 'SISA: ${CurrencyFormatter.format(order.remainingPayment)}',
      styles: const PosStyles(bold: true, align: PosAlign.center),
    );
    bytes += generator.text(
      separator,
      styles: const PosStyles(align: PosAlign.center),
    );
    bytes += generator.feed(2);
    if (paperSizeMm == '80') {
      bytes += generator.cut();
    }
    return bytes;
  }
}
