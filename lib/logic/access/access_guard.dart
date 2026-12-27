import 'package:flutter_laundry_offline_app/data/models/user.dart';
import 'package:flutter_laundry_offline_app/data/repositories/auth_repository.dart';

/// Pemeriksaan hak akses di lapisan logika (bukan hanya menyembunyikan menu).
/// Dipanggil oleh cubit sebelum aksi khusus owner.
class AccessGuard {
  AccessGuard._();

  static const String ownerOnlyMessage =
      'Hanya owner yang boleh melakukan aksi ini';

  /// Lempar Exception bila user yang sedang login bukan owner aktif.
  static Future<User> requireOwner({AuthRepository? authRepository}) async {
    final user = await (authRepository ?? AuthRepository()).getCurrentUser();
    if (user == null || user.role != UserRole.owner || !user.isActive) {
      throw Exception(ownerOnlyMessage);
    }
    return user;
  }
}
