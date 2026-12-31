/// Teks aman untuk printer thermal ESC/POS.
///
/// Generator ESC/POS meng-encode teks dengan latin1 sehingga emoji atau huruf
/// di luar Latin-1 membuat proses cetak gagal (exception). Printer murah juga
/// hanya punya code page ASCII, jadi huruf beraksen diganti huruf dasarnya.
class ReceiptText {
  ReceiptText._();

  static const Map<String, String> _map = {
    'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'ā': 'a',
    'À': 'A', 'Á': 'A', 'Â': 'A', 'Ã': 'A', 'Ä': 'A', 'Å': 'A',
    'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', 'ē': 'e',
    'È': 'E', 'É': 'E', 'Ê': 'E', 'Ë': 'E',
    'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'Ì': 'I', 'Í': 'I', 'Î': 'I', 'Ï': 'I',
    'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o',
    'Ò': 'O', 'Ó': 'O', 'Ô': 'O', 'Õ': 'O', 'Ö': 'O', 'Ø': 'O',
    'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'Ù': 'U', 'Ú': 'U', 'Û': 'U', 'Ü': 'U',
    'ñ': 'n', 'Ñ': 'N', 'ń': 'n', 'Ń': 'N', 'ç': 'c', 'Ç': 'C',
    'ý': 'y', 'ÿ': 'y', 'Ý': 'Y', 'ß': 'ss',
    '–': '-', '—': '-', '‘': "'", '’': "'", '“': '"', '”': '"', '…': '...',
    '•': '-', '×': 'x', '²': '2', '³': '3',
  };

  /// Ganti karakter yang tidak bisa dicetak; emoji dibuang.
  static String clean(String input) {
    final out = StringBuffer();
    for (final rune in input.runes) {
      final ch = String.fromCharCode(rune);
      if (rune >= 32 && rune < 127) {
        out.write(ch);
      } else if (rune == 10) {
        out.write(' ');
      } else if (_map.containsKey(ch)) {
        out.write(_map[ch]);
      }
      // lainnya (emoji, aksara non-Latin) dibuang
    }
    return out.toString().replaceAll(RegExp(r' {2,}'), ' ').trim();
  }
}
