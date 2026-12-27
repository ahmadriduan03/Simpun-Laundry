import 'package:equatable/equatable.dart';

class DepositTransaction extends Equatable {
  final int? id;
  final int customerId;
  final String type; // 'topup', 'usage', 'quota_topup', 'quota_usage'
  final int amount;
  final double quotaKg;
  final int? orderId;
  final String? notes;
  final int? createdBy;
  final DateTime? createdAt;

  const DepositTransaction({
    this.id,
    required this.customerId,
    required this.type,
    this.amount = 0,
    this.quotaKg = 0,
    this.orderId,
    this.notes,
    this.createdBy,
    this.createdAt,
  });

  String get displayType {
    switch (type) {
      case 'topup':
        return 'Top-up Saldo';
      case 'usage':
        return 'Pakai Saldo';
      case 'quota_topup':
        return 'Top-up Kuota (kg)';
      case 'quota_usage':
        return 'Pakai Kuota (kg)';
      default:
        return type;
    }
  }

  bool get isCredit => type == 'topup' || type == 'quota_topup';

  factory DepositTransaction.fromMap(Map<String, dynamic> map) {
    return DepositTransaction(
      id: map['id'] as int?,
      customerId: map['customer_id'] as int,
      type: map['type'] as String,
      amount: (map['amount'] as int?) ?? 0,
      quotaKg: (map['quota_kg'] as num?)?.toDouble() ?? 0,
      orderId: map['order_id'] as int?,
      notes: map['notes'] as String?,
      createdBy: map['created_by'] as int?,
      createdAt: map['created_at'] != null
          ? DateTime.parse(map['created_at'] as String)
          : null,
    );
  }

  @override
  List<Object?> get props => [
        id,
        customerId,
        type,
        amount,
        quotaKg,
        orderId,
        notes,
        createdBy,
        createdAt,
      ];
}
