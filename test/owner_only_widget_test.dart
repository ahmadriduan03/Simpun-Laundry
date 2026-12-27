import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_laundry_offline_app/data/models/user.dart';
import 'package:flutter_laundry_offline_app/data/repositories/user_repository.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/auth/auth_cubit.dart';
import 'package:flutter_laundry_offline_app/presentation/widgets/owner_only.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_db.dart';

void main() {
  Future<AuthCubit> loginSebagai(WidgetTester tester, String u, String p) async {
    final cubit = AuthCubit();
    await tester.runAsync(() async {
      await setUpTestDb('owner_only');
      await UserRepository().createUser(
          username: 'kasir1', password: 'kasir123', name: 'Kasir', role: UserRole.kasir);
      await cubit.login(u, p);
    });
    return cubit;
  }

  Widget app(AuthCubit cubit) => BlocProvider.value(
        value: cubit,
        child: const MaterialApp(
          home: OwnerOnly(child: Scaffold(body: Text('RAHASIA OWNER'))),
        ),
      );

  testWidgets('kasir melihat layar terkunci, bukan isi layar owner',
      (tester) async {
    final cubit = await loginSebagai(tester, 'kasir1', 'kasir123');
    await tester.pumpWidget(app(cubit));
    expect(find.text('RAHASIA OWNER'), findsNothing);
    expect(find.text('Khusus Owner'), findsOneWidget);
  });

  testWidgets('owner melihat isi layar', (tester) async {
    final cubit = await loginSebagai(tester, 'owner', 'admin123');
    await tester.pumpWidget(app(cubit));
    expect(find.text('RAHASIA OWNER'), findsOneWidget);
  });
}
