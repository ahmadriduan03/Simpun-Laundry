import 'package:equatable/equatable.dart';

class AuditLog extends Equatable {
  final int? id;
  final int? userId;
  final String? username;
  final String action;
  final String entityType;
  final String? entityId;
  final String? details;
  final DateTime? createdAt;

  const AuditLog({
    this.id,
    this.userId,
    this.username,
    required this.action,
    required this.entityType,
    this.entityId,
    this.details,
    this.createdAt,
  });

  factory AuditLog.fromMap(Map<String, dynamic> map) {
    return AuditLog(
      id: map['id'] as int?,
      userId: map['user_id'] as int?,
      username: map['username'] as String?,
      action: map['action'] as String,
      entityType: map['entity_type'] as String,
      entityId: map['entity_id'] as String?,
      details: map['details'] as String?,
      createdAt: map['created_at'] != null
          ? DateTime.parse(map['created_at'] as String)
          : null,
    );
  }

  @override
  List<Object?> get props => [
        id,
        userId,
        username,
        action,
        entityType,
        entityId,
        details,
        createdAt,
      ];
}
