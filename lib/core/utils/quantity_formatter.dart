/// Format jumlah item: kiloan boleh desimal (koma), satuan bulat.
/// 3.5 -> "3,5", 1.0 -> "1", 2.25 -> "2,25"
class QuantityFormatter {
  QuantityFormatter._();

  static String format(double quantity) {
    if (quantity == quantity.roundToDouble()) {
      return quantity.toInt().toString();
    }
    var text = quantity.toStringAsFixed(2);
    text = text.replaceFirst(RegExp(r'0+$'), '');
    return text.replaceAll('.', ',');
  }

  /// "3,5 kg"
  static String withUnit(double quantity, String unit) => '${format(quantity)} $unit';
}
