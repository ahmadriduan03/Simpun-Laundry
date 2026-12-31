/// Offline EMVCo QRIS helper for converting a static store QRIS string
/// into a dynamic QRIS payload with an embedded transaction amount.
/// Uses CRC-16/CCITT-FALSE as required by the Indonesian QRIS specification.
class QrisHelper {
  QrisHelper._();

  /// Validate basic QRIS format and CRC checksum
  static bool isValidQris(String payload) {
    final trimmed = payload.trim();
    if (trimmed.length < 20) return false;
    if (!trimmed.startsWith('000201')) return false;

    final crcIndex = trimmed.lastIndexOf('6304');
    if (crcIndex == -1 || crcIndex + 8 != trimmed.length) {
      return false;
    }

    final bodyWithTag = trimmed.substring(0, crcIndex + 4);
    final providedCrc = trimmed.substring(crcIndex + 4).toUpperCase();
    final computedCrc = _crc16CcittFalse(bodyWithTag);
    return providedCrc == computedCrc;
  }

  /// Convert static QRIS payload to dynamic QRIS with the given amount (IDR)
  static String generateDynamicQris({
    required String staticQris,
    required int amount,
  }) {
    final trimmed = staticQris.trim();
    if (!trimmed.startsWith('000201')) {
      throw Exception('Format QRIS tidak valid (harus diawali 000201).');
    }
    if (amount <= 0) {
      throw Exception('Nominal QRIS harus lebih dari 0.');
    }

    // Remove existing CRC tag (6304XXXX)
    final crcIndex = trimmed.lastIndexOf('6304');
    var body = crcIndex != -1 ? trimmed.substring(0, crcIndex) : trimmed;

    // Switch Point of Initiation Method from static (010211) to dynamic (010212) at exact EMVCo header position
    if (body.startsWith('000201010211')) {
      body = '000201010212${body.substring(12)}';
    }

    // Strip any existing Tag 54 (Transaction Amount) before inserting new one
    body = _removeTag(body, '54');

    // Insert Tag 54 right before Tag 58 (Country Code "ID")
    final amountStr = amount.toString();
    final lengthStr = amountStr.length.toString().padLeft(2, '0');
    final tag54 = '54$lengthStr$amountStr';

    final tag58Index = body.indexOf('5802ID');
    if (tag58Index != -1) {
      body = '${body.substring(0, tag58Index)}$tag54${body.substring(tag58Index)}';
    } else {
      body = '$body$tag54';
    }

    // Append CRC tag & recompute checksum
    final withCrcTag = '${body}6304';
    final crc = _crc16CcittFalse(withCrcTag);
    return '$withCrcTag$crc';
  }

  /// Remove a specific top-level EMVCo TLV tag from payload
  static String _removeTag(String payload, String targetTag) {
    final buffer = StringBuffer();
    var index = 0;

    while (index + 4 <= payload.length) {
      final tag = payload.substring(index, index + 2);
      final lenStr = payload.substring(index + 2, index + 4);
      final len = int.tryParse(lenStr);
      if (len == null || index + 4 + len > payload.length) {
        buffer.write(payload.substring(index));
        break;
      }

      if (tag != targetTag) {
        buffer.write(payload.substring(index, index + 4 + len));
      }
      index += 4 + len;
    }

    return buffer.toString();
  }

  /// CRC-16/CCITT-FALSE (polynomial 0x1021, initial value 0xFFFF)
  static String _crc16CcittFalse(String input) {
    var crc = 0xFFFF;
    for (final codeUnit in input.codeUnits) {
      crc ^= (codeUnit << 8);
      for (var i = 0; i < 8; i++) {
        if ((crc & 0x8000) != 0) {
          crc = ((crc << 1) ^ 0x1021) & 0xFFFF;
        } else {
          crc = (crc << 1) & 0xFFFF;
        }
      }
    }
    return crc.toRadixString(16).toUpperCase().padLeft(4, '0');
  }
}
