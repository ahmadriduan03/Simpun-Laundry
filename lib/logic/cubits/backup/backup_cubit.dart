import 'dart:io';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_laundry_offline_app/core/services/backup_service.dart';
import 'package:flutter_laundry_offline_app/logic/access/access_guard.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/backup/backup_state.dart';

class BackupCubit extends Cubit<BackupState> {
  final BackupService _service;

  BackupCubit({BackupService? service})
      : _service = service ?? BackupService(),
        super(const BackupInitial());

  String _msg(Object e) => e.toString().replaceAll('Exception: ', '');

  Future<void> loadBackups() async {
    try {
      emit(BackupListLoaded(await _service.listBackups()));
    } catch (e) {
      emit(BackupFailure(_msg(e)));
    }
  }

  Future<void> createBackup() async {
    emit(const BackupBusy('Membuat backup...'));
    try {
      await AccessGuard.requireOwner();
      final info = await _service.createBackup();
      emit(BackupCreated(info));
      await loadBackups();
    } catch (e) {
      emit(BackupFailure(_msg(e)));
      await loadBackups();
    }
  }

  Future<void> share(File file) async {
    try {
      await _service.share(file);
    } catch (e) {
      emit(BackupFailure(_msg(e)));
    }
  }

  Future<BackupInfo?> inspect(File file) async {
    try {
      return await _service.inspect(file);
    } catch (e) {
      emit(BackupFailure(_msg(e)));
      await loadBackups();
      return null;
    }
  }

  Future<void> restore(File file) async {
    emit(const BackupBusy('Memulihkan data...'));
    try {
      await AccessGuard.requireOwner();
      final info = await _service.restore(file);
      emit(BackupRestored(info));
    } catch (e) {
      emit(BackupFailure(_msg(e)));
      await loadBackups();
    }
  }
}
