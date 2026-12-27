import 'package:equatable/equatable.dart';

class InventoryItem extends Equatable {
  final int? id;
  final String name;
  final String unit;
  final double stock;
  final double minStock;
  final int costPerUnit;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  static const List<String> commonUnits = [
    'liter',
    'kg',
    'pcs',
    'pack',
    'botol',
    'roll',
  ];

  const InventoryItem({
    this.id,
    required this.name,
    required this.unit,
    this.stock = 0,
    this.minStock = 0,
    this.costPerUnit = 0,
    this.createdAt,
    this.updatedAt,
  });

  bool get isLowStock => stock <= minStock;

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'unit': unit,
      'stock': stock,
      'min_stock': minStock,
      'cost_per_unit': costPerUnit,
      'created_at': createdAt?.toIso8601String(),
      'updated_at': updatedAt?.toIso8601String(),
    };
  }

  factory InventoryItem.fromMap(Map<String, dynamic> map) {
    return InventoryItem(
      id: map['id'] as int?,
      name: map['name'] as String,
      unit: map['unit'] as String,
      stock: (map['stock'] as num?)?.toDouble() ?? 0,
      minStock: (map['min_stock'] as num?)?.toDouble() ?? 0,
      costPerUnit: (map['cost_per_unit'] as int?) ?? 0,
      createdAt: map['created_at'] != null
          ? DateTime.parse(map['created_at'] as String)
          : null,
      updatedAt: map['updated_at'] != null
          ? DateTime.parse(map['updated_at'] as String)
          : null,
    );
  }

  InventoryItem copyWith({
    int? id,
    String? name,
    String? unit,
    double? stock,
    double? minStock,
    int? costPerUnit,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return InventoryItem(
      id: id ?? this.id,
      name: name ?? this.name,
      unit: unit ?? this.unit,
      stock: stock ?? this.stock,
      minStock: minStock ?? this.minStock,
      costPerUnit: costPerUnit ?? this.costPerUnit,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  @override
  List<Object?> get props => [
        id,
        name,
        unit,
        stock,
        minStock,
        costPerUnit,
        createdAt,
        updatedAt,
      ];
}

class InventoryLog extends Equatable {
  final int? id;
  final int itemId;
  final double changeAmount;
  final String type; // 'in', 'out', 'adjustment'
  final String? notes;
  final int? createdBy;
  final DateTime? createdAt;

  const InventoryLog({
    this.id,
    required this.itemId,
    required this.changeAmount,
    required this.type,
    this.notes,
    this.createdBy,
    this.createdAt,
  });

  factory InventoryLog.fromMap(Map<String, dynamic> map) {
    return InventoryLog(
      id: map['id'] as int?,
      itemId: map['item_id'] as int,
      changeAmount: (map['change_amount'] as num?)?.toDouble() ?? 0,
      type: map['type'] as String,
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
        itemId,
        changeAmount,
        type,
        notes,
        createdBy,
        createdAt,
      ];
}
