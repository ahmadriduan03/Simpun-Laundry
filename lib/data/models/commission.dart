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
  final String? entityUuid;
  final int employeeId;
  final int? userId;
  final String? username;
  final String? employeeName;
  final String? role;
  final int? orderId;
  final String? invoiceNo;
  final double quantity;
  final String rateType; // 'per_kg' | 'per_order'
  final int commissionRate;
  final int amount;
  final String? notes;
  final String status; // 'pending' | 'approved' | 'rejected'
  final DateTime commissionDate;

  const CommissionEntry({
    this.id,
    this.entityUuid,
    required this.employeeId,
    this.userId,
    this.username,
    this.employeeName,
    this.role,
    this.orderId,
    this.invoiceNo,
    this.quantity = 1,
    this.rateType = 'per_kg',
    this.commissionRate = 0,
    required this.amount,
    this.notes,
    this.status = 'approved',
    required this.commissionDate,
  });

  factory CommissionEntry.fromMap(Map<String, dynamic> map) {
    return CommissionEntry(
      id: map['id'] as int?,
      entityUuid: map['entity_uuid'] as String?,
      employeeId: (map['employee_id'] as int?) ?? 0,
      userId: map['user_id'] as int?,
      username: map['username'] as String?,
      employeeName: (map['employee_name'] ?? map['user_name']) as String?,
      role: (map['role'] ?? map['user_role']) as String?,
      orderId: map['order_id'] as int?,
      invoiceNo: map['invoice_no'] as String?,
      quantity: (map['quantity'] as num?)?.toDouble() ?? 1,
      rateType: (map['rate_type'] as String?) ?? 'per_kg',
      commissionRate: (map['commission_rate'] as num?)?.toInt() ?? 0,
      amount: (map['amount'] as int?) ?? 0,
      notes: map['notes'] as String?,
      status: (map['status'] as String?) ?? 'approved',
      commissionDate: DateTime.parse(map['commission_date'] as String),
    );
  }

  @override
  List<Object?> get props => [
        id,
        entityUuid,
        employeeId,
        userId,
        username,
        employeeName,
        role,
        orderId,
        invoiceNo,
        quantity,
        rateType,
        commissionRate,
        amount,
        notes,
        status,
        commissionDate,
      ];
}
