import 'package:equatable/equatable.dart';

class CashierShift extends Equatable {
  final int? id;
  final int? userId;
  final String username;
  final int openingCash;
  final int expectedCash;
  final int? closingCash;
  final int? difference;
  final String status; // 'open' | 'closed'
  final DateTime openedAt;
  final DateTime? closedAt;
  final String? notes;

  const CashierShift({
    this.id,
    this.userId,
    required this.username,
    required this.openingCash,
    this.expectedCash = 0,
    this.closingCash,
    this.difference,
    this.status = 'open',
    required this.openedAt,
    this.closedAt,
    this.notes,
  });

  bool get isOpen => status == 'open';

  factory CashierShift.fromMap(Map<String, dynamic> map) {
    return CashierShift(
      id: map['id'] as int?,
      userId: map['user_id'] as int?,
      username: map['username'] as String,
      openingCash: (map['opening_cash'] as int?) ?? 0,
      expectedCash: (map['expected_cash'] as int?) ?? 0,
      closingCash: map['closing_cash'] as int?,
      difference: map['difference'] as int?,
      status: (map['status'] as String?) ?? 'open',
      openedAt: DateTime.parse(map['opened_at'] as String),
      closedAt: map['closed_at'] != null
          ? DateTime.parse(map['closed_at'] as String)
          : null,
      notes: map['notes'] as String?,
    );
  }

  @override
  List<Object?> get props => [
        id,
        userId,
        username,
        openingCash,
        expectedCash,
        closingCash,
        difference,
        status,
        openedAt,
        closedAt,
        notes,
      ];
}
