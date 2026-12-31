import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/machine.dart';
import 'package:flutter_laundry_offline_app/data/repositories/audit_repository.dart';

class MachineRepository {
  final DatabaseHelper _databaseHelper;
  final AuditRepository _auditRepository;

  MachineRepository({
    DatabaseHelper? databaseHelper,
    AuditRepository? auditRepository,
  })  : _databaseHelper = databaseHelper ?? DatabaseHelper.instance,
        _auditRepository = auditRepository ?? AuditRepository();

  Future<List<LaundryMachine>> getAllMachines() async {
    final db = await _databaseHelper.database;
    final result = await db.query('machines', orderBy: 'name ASC');
    return result.map((m) => LaundryMachine.fromMap(m)).toList();
  }

  Future<int> addMachine({
    required String name,
    required String type,
    DateTime? nextServiceDate,
    String? notes,
  }) async {
    if (name.trim().isEmpty) throw Exception('Nama mesin wajib diisi');
    final db = await _databaseHelper.database;
    final id = await db.insert('machines', {
      'name': name.trim(),
      'type': type,
      'status': 'active',
      'next_service_date': nextServiceDate?.toIso8601String(),
      'notes': notes?.trim(),
      'created_at': DateTime.now().toIso8601String(),
    });
    await _auditRepository.log(
      action: 'CREATE_MACHINE',
      entityType: 'machine',
      entityId: id.toString(),
      details: 'Tambah mesin: ${name.trim()} ($type)',
    );
    return id;
  }

  Future<void> recordService({
    required int machineId,
    required String description,
    required int cost,
    DateTime? nextServiceDate,
    String? notes,
  }) async {
    if (description.trim().isEmpty) {
      throw Exception('Deskripsi servis wajib diisi');
    }
    if (cost < 0) {
      throw Exception('Biaya servis tidak boleh negatif');
    }
    final db = await _databaseHelper.database;
    final now = DateTime.now();

    await db.transaction((txn) async {
      await txn.insert('machine_services', {
        'machine_id': machineId,
        'service_date': now.toIso8601String(),
        'description': description.trim(),
        'cost': cost,
        'notes': notes?.trim(),
        'created_at': now.toIso8601String(),
      });

      await txn.update(
        'machines',
        {
          'status': 'active',
          'last_service_date': now.toIso8601String(),
          if (nextServiceDate != null)
            'next_service_date': nextServiceDate.toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: [machineId],
      );
    });

    await _auditRepository.log(
      action: 'MACHINE_SERVICE',
      entityType: 'machine',
      entityId: machineId.toString(),
      details: 'Servis: $description (Rp $cost)',
    );
  }

  Future<List<MachineServiceLog>> getServiceLogs(int machineId) async {
    final db = await _databaseHelper.database;
    final result = await db.query(
      'machine_services',
      where: 'machine_id = ?',
      whereArgs: [machineId],
      orderBy: 'service_date DESC',
    );
    return result.map((m) => MachineServiceLog.fromMap(m)).toList();
  }
}
