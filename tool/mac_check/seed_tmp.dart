import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:optifin/core/storage/app_database.dart';
import 'package:optifin/core/storage/token_vault.dart';
import 'package:optifin/features/auth/data/account_store.dart';
import 'package:optifin/features/auth/domain/entities.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final db = AppDatabase.open();
  await AccountStore(db, SecureTokenVault(const FlutterSecureStorage(mOptions: MacOsOptions(usesDataProtectionKeychain: false)))).saveSession(
    ActiveSession(
      server: JellyfinServer(id: 's', name: 'Test', baseUrl: Uri.parse('http://127.0.0.1:9'), version: '10.10.0'),
      account: const Account(serverId: 's', userId: 'u', userName: 'Test'),
      token: 'secret',
    ),
  );
  await db.close();
  File('/tmp/seme').writeAsStringSync('ok');
  exit(0);
}
