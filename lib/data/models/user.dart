import 'package:equatable/equatable.dart';

enum UserRole { owner, kasir, cuci, setrika, kurir }

extension UserRoleExtension on UserRole {
  String get value {
    switch (this) {
      case UserRole.owner:
        return 'owner';
      case UserRole.kasir:
        return 'kasir';
      case UserRole.cuci:
        return 'cuci';
      case UserRole.setrika:
        return 'setrika';
      case UserRole.kurir:
        return 'kurir';
    }
  }

  String get displayName {
    switch (this) {
      case UserRole.owner:
        return 'Owner';
      case UserRole.kasir:
        return 'Kasir';
      case UserRole.cuci:
        return 'Cuci';
      case UserRole.setrika:
        return 'Setrika';
      case UserRole.kurir:
        return 'Kurir';
    }
  }

  bool get isEmployee => this != UserRole.owner;

  String get defaultCommissionType {
    switch (this) {
      case UserRole.cuci:
      case UserRole.setrika:
        return 'per_kg';
      case UserRole.owner:
      case UserRole.kasir:
      case UserRole.kurir:
        return 'per_order';
    }
  }

  static UserRole fromString(String value) {
    switch (value.toLowerCase()) {
      case 'owner':
        return UserRole.owner;
      case 'cuci':
        return UserRole.cuci;
      case 'setrika':
        return UserRole.setrika;
      case 'kurir':
        return UserRole.kurir;
      case 'kasir':
      default:
        return UserRole.kasir;
    }
  }
}

class User extends Equatable {
  final int? id;
  final String username;
  final String passwordHash;
  final String name;
  final UserRole role;
  final int commissionRate;
  final String commissionType; // 'per_kg' | 'per_order'
  final bool isActive;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const User({
    this.id,
    required this.username,
    required this.passwordHash,
    required this.name,
    required this.role,
    this.commissionRate = 0,
    this.commissionType = 'per_order',
    this.isActive = true,
    this.createdAt,
    this.updatedAt,
  });

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'username': username,
      'password_hash': passwordHash,
      'name': name,
      'role': role.value,
      'commission_rate': commissionRate,
      'commission_type': commissionType,
      'is_active': isActive ? 1 : 0,
      'created_at': createdAt?.toIso8601String(),
      'updated_at': updatedAt?.toIso8601String(),
    };
  }

  factory User.fromMap(Map<String, dynamic> map) {
    final role = UserRoleExtension.fromString(map['role'] as String);
    final rawType = (map['commission_type'] as String?)?.toLowerCase() ?? '';
    final commType = (rawType == 'per_kg' || rawType == 'per_order')
        ? rawType
        : role.defaultCommissionType;
    return User(
      id: map['id'] as int?,
      username: map['username'] as String,
      passwordHash: map['password_hash'] as String,
      name: map['name'] as String,
      role: role,
      commissionRate: (map['commission_rate'] as num?)?.toInt() ?? 0,
      commissionType: commType,
      isActive: (map['is_active'] as int?) == 1,
      createdAt: map['created_at'] != null
          ? DateTime.parse(map['created_at'] as String)
          : null,
      updatedAt: map['updated_at'] != null
          ? DateTime.parse(map['updated_at'] as String)
          : null,
    );
  }

  User copyWith({
    int? id,
    String? username,
    String? passwordHash,
    String? name,
    UserRole? role,
    int? commissionRate,
    String? commissionType,
    bool? isActive,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return User(
      id: id ?? this.id,
      username: username ?? this.username,
      passwordHash: passwordHash ?? this.passwordHash,
      name: name ?? this.name,
      role: role ?? this.role,
      commissionRate: commissionRate ?? this.commissionRate,
      commissionType: commissionType ?? this.commissionType,
      isActive: isActive ?? this.isActive,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  // Permission checks
  bool get canManageUsers => role == UserRole.owner;
  bool get canManageServices => role == UserRole.owner;
  bool get canAccessReports => role == UserRole.owner;
  bool get canAccessSettings => role == UserRole.owner;
  bool get canDeleteOrders => role == UserRole.owner;
  bool get canExportData => role == UserRole.owner;

  @override
  List<Object?> get props => [
        id,
        username,
        passwordHash,
        name,
        role,
        commissionRate,
        commissionType,
        isActive,
        createdAt,
        updatedAt,
      ];
}
