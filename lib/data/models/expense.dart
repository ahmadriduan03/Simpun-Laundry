import 'package:equatable/equatable.dart';

class Expense extends Equatable {
  final int? id;
  final String category;
  final String description;
  final int amount;
  final DateTime expenseDate;
  final String? notes;
  final int? createdBy;
  final DateTime? createdAt;

  static const List<String> categories = [
    'Listrik & Air',
    'Deterjen & Parfum',
    'Plastik & Kemasan',
    'Gaji Karyawan',
    'Sewa Tempat',
    'Perawatan Mesin',
    'Lainnya',
  ];

  const Expense({
    this.id,
    required this.category,
    required this.description,
    required this.amount,
    required this.expenseDate,
    this.notes,
    this.createdBy,
    this.createdAt,
  });

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'category': category,
      'description': description,
      'amount': amount,
      'expense_date': expenseDate.toIso8601String(),
      'notes': notes,
      'created_by': createdBy,
      'created_at': createdAt?.toIso8601String(),
    };
  }

  factory Expense.fromMap(Map<String, dynamic> map) {
    return Expense(
      id: map['id'] as int?,
      category: map['category'] as String,
      description: map['description'] as String,
      amount: map['amount'] as int,
      expenseDate: DateTime.parse(map['expense_date'] as String),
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
        category,
        description,
        amount,
        expenseDate,
        notes,
        createdBy,
        createdAt,
      ];
}
