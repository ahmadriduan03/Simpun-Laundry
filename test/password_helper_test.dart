import 'package:flutter_laundry_offline_app/core/utils/password_helper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('hash password bisa diverifikasi dan salah ditolak', () {
    final hash = PasswordHelper.hashPassword('rahasia123');
    expect(PasswordHelper.verifyPassword('rahasia123', hash), isTrue);
    expect(PasswordHelper.verifyPassword('salah', hash), isFalse);
  });
}
