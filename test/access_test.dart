import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_laundry_offline_app/core/constants/app_constants.dart';
import 'package:flutter_laundry_offline_app/core/utils/password_helper.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/service.dart';
import 'package:flutter_laundry_offline_app/data/models/user.dart';
import 'package:flutter_laundry_offline_app/data/repositories/auth_repository.dart';
import 'package:flutter_laundry_offline_app/data/repositories/user_repository.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/service/service_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/service/service_state.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/user/user_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/user/user_state.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_db.dart';

void main() {
  setUp(() async {
    await setUpTestDb('access');
    AuthRepository.clock = DateTime.now;
  });

  group('password', () {
    test('hash baru memakai PBKDF2 dengan salt acak', () {
      final a = PasswordHelper.hashPassword('rahasia123');
      final b = PasswordHelper.hashPassword('rahasia123');
      expect(a, startsWith('pbkdf2\$'));
      expect(a, isNot(b));
      expect(PasswordHelper.verifyPassword('rahasia123', a), isTrue);
    });

    test('hash lama (versi kelas) tetap bisa login lalu di-upgrade', () async {
      final db = await DatabaseHelper.instance.database;
      // format lama: salt:sha256(salt+password)
      final legacyReal = _legacyHash('admin123');
      expect(PasswordHelper.verifyPassword('admin123', legacyReal), isTrue);
      await db.update('users', {'password_hash': legacyReal},
          where: 'username = ?', whereArgs: ['owner']);

      await AuthRepository().login('owner', 'admin123');
      final row = (await db.query('users',
              where: 'username = ?', whereArgs: ['owner']))
          .single;
      expect(row['password_hash'] as String, startsWith('pbkdf2\$'));
    });
  });

  group('login', () {
    test('pesan sama untuk username tidak ada dan password salah', () async {
      Future<String> err(String u, String p) async {
        try {
          await AuthRepository().login(u, p);
          return '';
        } catch (e) {
          return e.toString();
        }
      }

      expect(await err('tidakada', 'apa'), await err('owner', 'salah'));
    });

    test('5x salah password -> dikunci sementara walau password benar',
        () async {
      for (var i = 0; i < AuthRepository.maxFailedAttempts; i++) {
        await expectLater(
            AuthRepository().login('owner', 'salah$i'), throwsException);
      }
      await expectLater(
        AuthRepository().login('owner', AppConstants.defaultOwnerPassword),
        throwsA(predicate((e) => e.toString().contains('Terlalu banyak'))),
      );

      // Setelah waktu kunci lewat, password benar diterima lagi.
      AuthRepository.clock =
          () => DateTime.now().add(const Duration(minutes: 1));
      final user = await AuthRepository()
          .login('owner', AppConstants.defaultOwnerPassword);
      expect(user.role, UserRole.owner);
    });

    test('petunjuk password bawaan hanya selama password belum diganti',
        () async {
      final auth = AuthRepository();
      expect(await auth.isDefaultOwnerPasswordActive(), isTrue);
      final owner =
          await auth.login('owner', AppConstants.defaultOwnerPassword);
      await auth.changePassword(
        userId: owner.id!,
        currentPassword: AppConstants.defaultOwnerPassword,
        newPassword: 'baru12345',
      );
      expect(await auth.isDefaultOwnerPasswordActive(), isFalse);
    });
  });

  group('owner terakhir', () {
    test('owner aktif terakhir tidak bisa dinonaktifkan atau diturunkan',
        () async {
      final repo = UserRepository();
      final owner = (await repo.getUserByUsername('owner'))!;
      await expectLater(repo.toggleUserStatus(owner.id!), throwsException);
      await expectLater(
        repo.updateUser(id: owner.id!, name: 'Owner', role: UserRole.kasir),
        throwsException,
      );
      final again = (await repo.getUserByUsername('owner'))!;
      expect(again.isActive, isTrue);
      expect(again.role, UserRole.owner);
    });
  });

  group('kasir tidak bisa aksi owner (lapisan cubit)', () {
    setUp(() async {
      await UserRepository().createUser(
        username: 'kasir1',
        password: 'kasir123',
        name: 'Kasir Satu',
        role: UserRole.kasir,
      );
      await AuthRepository().login('kasir1', 'kasir123');
    });

    test('kasir tidak bisa mengubah harga layanan', () async {
      final cubit = ServiceCubit();
      await cubit.loadServices();
      final s = cubit.services.first;
      final states = <ServiceState>[];
      final sub = cubit.stream.listen(states.add);
      await cubit.updateService(s.copyWith(price: 1));
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(states.whereType<ServiceError>(), isNotEmpty);
      final db = await DatabaseHelper.instance.database;
      final row = (await db.query('services',
              where: 'id = ?', whereArgs: [s.id]))
          .single;
      expect(row['price'], s.price);
      await cubit.close();
    });

    test('kasir tidak bisa membuat user owner', () async {
      final cubit = UserCubit();
      final states = <UserState>[];
      final sub = cubit.stream.listen(states.add);
      await cubit.createUser(
        username: 'bos2',
        password: 'bos12345',
        name: 'Bos',
        role: UserRole.owner,
      );
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(states.whereType<UserError>(), isNotEmpty);
      expect(await UserRepository().getUserByUsername('bos2'), isNull);
      await cubit.close();
    });

    test('kasir tidak bisa menambah layanan', () async {
      final cubit = ServiceCubit();
      await cubit.addService(const Service(
        name: 'Gratisan',
        unit: ServiceUnit.kg,
        price: 1,
      ));
      final db = await DatabaseHelper.instance.database;
      expect(
          await db.query('services', where: 'name = ?', whereArgs: ['Gratisan']),
          isEmpty);
      await cubit.close();
    });
  });
}

/// Sama dengan PasswordHelper.hashPassword versi kelas (894898b).
String _legacyHash(String password) {
  const salt = 'a1b2c3d4e5f60718';
  return '$salt:${sha256.convert(utf8.encode('$salt$password'))}';
}
