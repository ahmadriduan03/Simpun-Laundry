import 'package:equatable/equatable.dart';

class LaundryMachine extends Equatable {
  final int? id;
  final String name;
  final String type; // 'Mesin Cuci', 'Pengering', 'Setrika Uap'
  final String status; // 'active', 'maintenance', 'broken'
  final DateTime? lastServiceDate;
  final DateTime? nextServiceDate;
  final String? notes;

  static const List<String> types = [
    'Mesin Cuci',
    'Pengering',
    'Setrika Uap',
    'Lainnya',
  ];

  const LaundryMachine({
    this.id,
    required this.name,
    required this.type,
    this.status = 'active',
    this.lastServiceDate,
    this.nextServiceDate,
    this.notes,
  });

  bool get isServiceDue =>
      nextServiceDate != null && !nextServiceDate!.isAfter(DateTime.now());

  factory LaundryMachine.fromMap(Map<String, dynamic> map) {
    return LaundryMachine(
      id: map['id'] as int?,
      name: map['name'] as String,
      type: map['type'] as String,
      status: (map['status'] as String?) ?? 'active',
      lastServiceDate: map['last_service_date'] != null
          ? DateTime.parse(map['last_service_date'] as String)
          : null,
      nextServiceDate: map['next_service_date'] != null
          ? DateTime.parse(map['next_service_date'] as String)
          : null,
      notes: map['notes'] as String?,
    );
  }

  @override
  List<Object?> get props =>
      [id, name, type, status, lastServiceDate, nextServiceDate, notes];
}

class MachineServiceLog extends Equatable {
  final int? id;
  final int machineId;
  final DateTime serviceDate;
  final String description;
  final int cost;
  final String? notes;

  const MachineServiceLog({
    this.id,
    required this.machineId,
    required this.serviceDate,
    required this.description,
    this.cost = 0,
    this.notes,
  });

  factory MachineServiceLog.fromMap(Map<String, dynamic> map) {
    return MachineServiceLog(
      id: map['id'] as int?,
      machineId: map['machine_id'] as int,
      serviceDate: DateTime.parse(map['service_date'] as String),
      description: map['description'] as String,
      cost: (map['cost'] as int?) ?? 0,
      notes: map['notes'] as String?,
    );
  }

  @override
  List<Object?> get props => [id, machineId, serviceDate, description, cost, notes];
}
