import 'dart:io';

import 'package:equatable/equatable.dart';
import 'package:flutter_laundry_offline_app/core/services/backup_service.dart';

abstract class BackupState extends Equatable {
  const BackupState();

  @override
  List<Object?> get props => [];
}

class BackupInitial extends BackupState {
  const BackupInitial();
}

class BackupBusy extends BackupState {
  final String message;
  const BackupBusy(this.message);

  @override
  List<Object?> get props => [message];
}

class BackupListLoaded extends BackupState {
  final List<File> files;
  const BackupListLoaded(this.files);

  @override
  List<Object?> get props => [files.map((f) => f.path).join('|')];
}

class BackupCreated extends BackupState {
  final BackupInfo info;
  const BackupCreated(this.info);

  @override
  List<Object?> get props => [info.file.path];
}

class BackupRestored extends BackupState {
  final BackupInfo info;
  const BackupRestored(this.info);

  @override
  List<Object?> get props => [info.file.path];
}

class BackupFailure extends BackupState {
  final String message;
  const BackupFailure(this.message);

  @override
  List<Object?> get props => [message];
}
