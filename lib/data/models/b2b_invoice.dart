import 'package:equatable/equatable.dart';

class B2bInvoice extends Equatable {
  final int? id;
  final String invoiceNo;
  final int? customerId;
  final String customerName;
  final String? customerPhone;
  final String periodLabel;
  final int orderCount;
  final int totalAmount;
  final int paidAmount;
  final DateTime? dueDate;
  final String status; // 'unpaid' | 'partial' | 'paid'
  final String? notes;
  final DateTime? createdAt;

  const B2bInvoice({
    this.id,
    required this.invoiceNo,
    this.customerId,
    required this.customerName,
    this.customerPhone,
    required this.periodLabel,
    this.orderCount = 0,
    this.totalAmount = 0,
    this.paidAmount = 0,
    this.dueDate,
    this.status = 'unpaid',
    this.notes,
    this.createdAt,
  });

  int get remaining => (totalAmount - paidAmount).clamp(0, totalAmount);
  bool get isPaid => remaining == 0 && totalAmount > 0;

  factory B2bInvoice.fromMap(Map<String, dynamic> map) {
    return B2bInvoice(
      id: map['id'] as int?,
      invoiceNo: map['invoice_no'] as String,
      customerId: map['customer_id'] as int?,
      customerName: map['customer_name'] as String,
      customerPhone: map['customer_phone'] as String?,
      periodLabel: map['period_label'] as String,
      orderCount: (map['order_count'] as int?) ?? 0,
      totalAmount: (map['total_amount'] as int?) ?? 0,
      paidAmount: (map['paid_amount'] as int?) ?? 0,
      dueDate: map['due_date'] != null
          ? DateTime.parse(map['due_date'] as String)
          : null,
      status: (map['status'] as String?) ?? 'unpaid',
      notes: map['notes'] as String?,
      createdAt: map['created_at'] != null
          ? DateTime.parse(map['created_at'] as String)
          : null,
    );
  }

  @override
  List<Object?> get props => [
        id,
        invoiceNo,
        customerId,
        customerName,
        customerPhone,
        periodLabel,
        orderCount,
        totalAmount,
        paidAmount,
        dueDate,
        status,
        notes,
        createdAt,
      ];
}
