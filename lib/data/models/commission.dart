import 'package:equatable/equatable.dart';

class Employee extends Equatable {
  final int? id;
  final String name;
  final String role; // 'cuci', 'setrika', 'kurir', 'kasir'
  final int commissionRate;
  final String rateType; // 'per_kg' | 'per_order'
  final bool isActive;

  static const List<String> roles = ['cuci', 'setrika', 'kurir', 'kasir'];

  const Employee({
    this.id,
    required this.name,
    required this.role,
    required this.commissionRate,
    this.rateType = 'per_kg',
    this.isActive = true,
  });

  factory Employee.fromMap(Map<String, dynamic> map) {
    return Employee(
      id: map['id'] as int?,
      name: map['name'] as String,
      role: map['role'] as String,
      commissionRate: (map['commission_rate'] as int?) ?? 0,
      rateType: (map['rate_type'] as String?) ?? 'per_kg',
      isActive: (map['is_active'] as int?) == 1,
    );
  }

  @override
  List<Object?> get props =>
      [id, name, role, commissionRate, rateType, isActive];
}

class CommissionEntry extends Equatable {
  final int? id;
  final int employeeId;
  final String? employeeName;
  final int? orderId;
  final String? invoiceNo;
  final double quantity;
  final int amount;
  final String? notes;
  final DateTime commissionDate;

  const CommissionEntry({
    this.id,
    required this.employeeId,
    this.employeeName,
    this.orderId,
    this.invoiceNo,
    this.quantity = 1,
    required this.amount,
    this.notes,
    required this.commissionDate,
  });

  factory CommissionEntry.fromMap(Map<String, dynamic> map) {
    return CommissionEntry(
      id: map['id'] as int?,
      employeeId: map['employee_id'] as int,
      employeeName: map['employee_name'] as String?,
      orderId: map['order_id'] as int?,
      invoiceNo: map['invoice_no'] as String?,
      quantity: (map['quantity'] as num?)?.toDouble() ?? 1,
      amount: (map['amount'] as int?) ?? 0,
      notes: map['notes'] as String?,
      commissionDate: DateTime.parse(map['commission_date'] as String),
    );
  }

  @override
  List<Object?> get props => [
        id,
        employeeId,
        employeeName,
        orderId,
        invoiceNo,
        quantity,
        amount,
        notes,
        commissionDate,
      ];
}
