import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_laundry_offline_app/data/models/order.dart';
import 'package:flutter_laundry_offline_app/data/repositories/settings_repository.dart';
import 'package:flutter_laundry_offline_app/core/utils/currency_formatter.dart';
import 'package:flutter_laundry_offline_app/core/utils/quantity_formatter.dart';
import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/core/constants/app_constants.dart';
import 'package:flutter_laundry_offline_app/core/services/tracking_sync_service.dart';

class WhatsAppService {
  static final WhatsAppService _instance = WhatsAppService._internal();
  factory WhatsAppService() => _instance;
  WhatsAppService._internal();

  final SettingsRepository _settingsRepository = SettingsRepository();
  final TrackingSyncService _trackingSyncService = TrackingSyncService();

  Future<Map<String, String>> _getLaundryInfo() async {
    final settings = await _settingsRepository.getAllSettings();
    return {
      'name': settings[AppConstants.keyLaundryName] ?? AppConstants.defaultLaundryName,
      'address': settings[AppConstants.keyLaundryAddress] ?? AppConstants.defaultLaundryAddress,
      'phone': settings[AppConstants.keyLaundryPhone] ?? AppConstants.defaultLaundryPhone,
    };
  }

  /// Send order receipt via WhatsApp
  Future<bool> shareOrderReceipt(Order order) async {
    if (order.customerPhone == null || order.customerPhone!.isEmpty) {
      throw Exception('Nomor HP pelanggan tidak tersedia');
    }

    final laundryInfo = await _getLaundryInfo();
    await _trackingSyncService.pushOrderBestEffort(order);
    final trackingUrl = await _trackingSyncService.buildTrackingUrl(order);
    final message = _buildReceiptMessage(order, laundryInfo, trackingUrl: trackingUrl);
    final phoneNumber = order.whatsappNumber;

    if (phoneNumber.isEmpty) {
      throw Exception('Format nomor HP tidak valid');
    }

    final url = Uri.parse('https://wa.me/$phoneNumber?text=${Uri.encodeComponent(message)}');

    try {
      if (await canLaunchUrl(url)) {
        await launchUrl(url, mode: LaunchMode.externalApplication);
        return true;
      } else {
        throw Exception('Tidak dapat membuka WhatsApp');
      }
    } catch (e) {
      throw Exception('Gagal membuka WhatsApp: ${e.toString()}');
    }
  }

  /// Send order notification to customer
  Future<bool> sendOrderNotification(Order order, String notificationType) async {
    if (order.customerPhone == null || order.customerPhone!.isEmpty) {
      throw Exception('Nomor HP pelanggan tidak tersedia');
    }

    final laundryInfo = await _getLaundryInfo();
    await _trackingSyncService.pushOrderBestEffort(order);
    final trackingUrl = await _trackingSyncService.buildTrackingUrl(order);
    final message = _buildNotificationMessage(order, notificationType, laundryInfo, trackingUrl: trackingUrl);
    final phoneNumber = order.whatsappNumber;

    if (phoneNumber.isEmpty) {
      throw Exception('Format nomor HP tidak valid');
    }

    final url = Uri.parse('https://wa.me/$phoneNumber?text=${Uri.encodeComponent(message)}');

    try {
      if (await canLaunchUrl(url)) {
        await launchUrl(url, mode: LaunchMode.externalApplication);
        return true;
      } else {
        throw Exception('Tidak dapat membuka WhatsApp');
      }
    } catch (e) {
      throw Exception('Gagal membuka WhatsApp: ${e.toString()}');
    }
  }

  String _buildReceiptMessage(Order order, Map<String, String> laundryInfo, {String? trackingUrl}) {
    final buffer = StringBuffer();

    // Header
    buffer.writeln('*${laundryInfo['name']}*');
    buffer.writeln(laundryInfo['address']);
    buffer.writeln('Telp: ${laundryInfo['phone']}');
    buffer.writeln('================================');
    buffer.writeln();

    // Invoice info
    buffer.writeln('*STRUK ORDER*');
    buffer.writeln('No: ${order.invoiceNumber}');
    buffer.writeln('Tgl: ${DateFormatter.formatDateTime(order.createdAt ?? DateTime.now())}');
    buffer.writeln('Pelanggan: ${order.customerName}');
    buffer.writeln('Status: ${order.status.displayName}');
    buffer.writeln();

    // Items
    buffer.writeln('*Detail Layanan:*');
    buffer.writeln('--------------------------------');
    for (final item in order.items ?? []) {
      buffer.writeln('• ${item.serviceName}');
      buffer.writeln('  ${QuantityFormatter.withUnit(item.quantity, item.unit)} x ${CurrencyFormatter.format(item.pricePerUnit)}');
      buffer.writeln('  = ${CurrencyFormatter.format(item.subtotal)}');
    }
    buffer.writeln('--------------------------------');
    buffer.writeln();

    // Total
    if (order.discount > 0 || order.deliveryFee > 0) {
      buffer.writeln('Subtotal: ${CurrencyFormatter.format(order.subtotal)}');
      if (order.deliveryFee > 0) {
        buffer.writeln('Ongkir Jemput: ${CurrencyFormatter.format(order.deliveryFee)}');
      }
      if (order.discount > 0) {
        buffer.writeln('Diskon: -${CurrencyFormatter.format(order.discount)}');
      }
    }
    buffer.writeln('*TOTAL: ${CurrencyFormatter.format(order.totalAmount)}*');

    // Payment info
    if (order.paidAmount > 0) {
      buffer.writeln('Dibayar: ${CurrencyFormatter.format(order.paidAmount)}');
      final remaining = order.remainingPayment;
      if (remaining > 0) {
        buffer.writeln('*Sisa: ${CurrencyFormatter.format(remaining)}*');
      } else {
        buffer.writeln('✅ LUNAS');
      }
    } else {
      buffer.writeln('Belum ada pembayaran');
    }

    buffer.writeln();

    // Due date
    if (order.dueDate != null) {
      buffer.writeln('📅 Ambil: ${DateFormatter.formatDate(order.dueDate!)}');
    }

    // Notes
    if (order.notes != null && order.notes!.isNotEmpty) {
      buffer.writeln();
      buffer.writeln('Catatan: ${order.notes}');
    }

    buffer.writeln();
    if (trackingUrl != null && trackingUrl.isNotEmpty) {
      buffer.writeln('Cek status laundry Anda:');
      buffer.writeln(trackingUrl);
      buffer.writeln();
    }
    buffer.writeln('================================');
    buffer.writeln('Terima kasih atas kepercayaan Anda!');

    return buffer.toString();
  }

  String _buildNotificationMessage(Order order, String notificationType, Map<String, String> laundryInfo, {String? trackingUrl}) {
    final buffer = StringBuffer();

    buffer.writeln('Halo ${order.customerName},');
    buffer.writeln();

    switch (notificationType) {
      case 'ready':
        buffer.writeln('🎉 *Laundry Anda sudah siap diambil!*');
        buffer.writeln();
        buffer.writeln('No. Order: ${order.invoiceNumber}');
        buffer.writeln();
        buffer.writeln('Silakan ambil laundry Anda di:');
        buffer.writeln('📍 ${laundryInfo['address']}');
        if (order.remainingPayment > 0) {
          buffer.writeln();
          buffer.writeln('*Sisa pembayaran: ${CurrencyFormatter.format(order.remainingPayment)}*');
        }
        break;

      case 'process':
        buffer.writeln('⏳ *Laundry Anda sedang diproses*');
        buffer.writeln();
        buffer.writeln('No. Order: ${order.invoiceNumber}');
        if (order.dueDate != null) {
          buffer.writeln('Estimasi selesai: ${DateFormatter.formatDate(order.dueDate!)}');
        }
        break;

      case 'done':
        buffer.writeln('✅ *Terima kasih!*');
        buffer.writeln();
        buffer.writeln('Order ${order.invoiceNumber} telah selesai.');
        buffer.writeln('Terima kasih telah menggunakan jasa kami.');
        buffer.writeln();
        buffer.writeln('Sampai jumpa di kunjungan berikutnya! 🙏');
        break;

      default:
        buffer.writeln('No. Order: ${order.invoiceNumber}');
        buffer.writeln('Status: ${order.status.displayName}');
    }

    if (trackingUrl != null && trackingUrl.isNotEmpty && notificationType != 'done') {
      buffer.writeln();
      buffer.writeln('Cek status laundry Anda:');
      buffer.writeln(trackingUrl);
    }

    buffer.writeln();
    buffer.writeln('---');
    buffer.writeln('${laundryInfo['name']}');
    buffer.writeln('Telp: ${laundryInfo['phone']}');

    return buffer.toString();
  }

  /// Kirim pengingat WhatsApp untuk cucian mengendap (belum diambil)
  Future<bool> sendUnclaimedReminder(Order order, int daysWaiting) async {
    if (order.customerPhone == null || order.customerPhone!.isEmpty) {
      throw Exception('Nomor HP pelanggan tidak tersedia');
    }

    final laundryInfo = await _getLaundryInfo();
    final phoneNumber = order.whatsappNumber;
    if (phoneNumber.isEmpty) {
      throw Exception('Format nomor HP tidak valid');
    }

    final buffer = StringBuffer();
    buffer.writeln('Halo ${order.customerName},');
    buffer.writeln();
    buffer.writeln(
      'Pengingat ramah: laundry Anda (*${order.invoiceNumber}*) sudah siap diambil sejak *$daysWaiting hari lalu*.',
    );
    if (order.rackLocation != null && order.rackLocation!.isNotEmpty) {
      buffer.writeln('Lokasi rak: *${order.rackLocation}*');
    }
    if (order.remainingPayment > 0) {
      buffer.writeln(
        'Sisa pembayaran: *${CurrencyFormatter.format(order.remainingPayment)}*',
      );
    } else {
      buffer.writeln('Status pembayaran: *LUNAS*');
    }
    buffer.writeln();
    buffer.writeln('Silakan diambil di: ${laundryInfo['address']}');
    buffer.writeln('Terima kasih 🙏');
    buffer.writeln('${laundryInfo['name']}');

    final url = Uri.parse(
      'https://wa.me/$phoneNumber?text=${Uri.encodeComponent(buffer.toString())}',
    );
    if (await canLaunchUrl(url)) {
      await launchUrl(url, mode: LaunchMode.externalApplication);
      return true;
    }
    throw Exception('Tidak dapat membuka WhatsApp');
  }

  /// Kirim tagihan gabungan B2B lewat WhatsApp
  Future<bool> sendB2bInvoice({
    required String customerName,
    required String phone,
    required String invoiceNo,
    required String periodLabel,
    required int orderCount,
    required int totalAmount,
    required int paidAmount,
    DateTime? dueDate,
  }) async {
    var cleaned = phone.replaceAll(RegExp(r'[^0-9]'), '');
    if (cleaned.startsWith('0')) cleaned = '62${cleaned.substring(1)}';
    if (cleaned.isEmpty) throw Exception('Nomor HP tidak valid');

    final laundryInfo = await _getLaundryInfo();
    final remaining = (totalAmount - paidAmount).clamp(0, totalAmount);

    final buffer = StringBuffer();
    buffer.writeln('*TAGIHAN GABUNGAN (B2B)*');
    buffer.writeln('${laundryInfo['name']}');
    buffer.writeln('--------------------------------');
    buffer.writeln('No: $invoiceNo');
    buffer.writeln('Mitra: $customerName');
    buffer.writeln('Periode: $periodLabel');
    buffer.writeln('Jumlah Order: $orderCount');
    buffer.writeln('Total: *${CurrencyFormatter.format(totalAmount)}*');
    buffer.writeln('Dibayar: ${CurrencyFormatter.format(paidAmount)}');
    buffer.writeln(
      remaining == 0
          ? 'Status: *LUNAS*'
          : 'Sisa: *${CurrencyFormatter.format(remaining)}*',
    );
    if (dueDate != null) {
      buffer.writeln('Jatuh Tempo: ${DateFormatter.formatDate(dueDate)}');
    }
    buffer.writeln('--------------------------------');
    buffer.writeln('Terima kasih atas kerja samanya 🙏');

    final url = Uri.parse(
      'https://wa.me/$cleaned?text=${Uri.encodeComponent(buffer.toString())}',
    );
    if (await canLaunchUrl(url)) {
      await launchUrl(url, mode: LaunchMode.externalApplication);
      return true;
    }
    throw Exception('Tidak dapat membuka WhatsApp');
  }
}
