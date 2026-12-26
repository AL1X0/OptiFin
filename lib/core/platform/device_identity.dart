import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../network/jellyfin_auth.dart';

Future<String> _keychainDeviceId(FlutterSecureStorage storage) async {
  const key = 'deviceId';
  var deviceId = await storage.read(key: key);
  if (deviceId == null || deviceId.isEmpty) {
    deviceId = const Uuid().v4();
    await storage.write(key: key, value: deviceId);
  }
  return deviceId;
}

/// Mac : simple fichier. Cet identifiant n'est pas un secret, et chaque élément du trousseau fait
/// redemander l'autorisation à macOS après une mise à jour (appli sans compte développeur Apple).
Future<String> _macDeviceId() async {
  final file = File('${(await getApplicationSupportDirectory()).path}/device-id');
  if (file.existsSync()) {
    final saved = (await file.readAsString()).trim();
    if (saved.isNotEmpty) return saved;
  }
  final deviceId = const Uuid().v4();
  await file.writeAsString(deviceId, flush: true);
  return deviceId;
}

/// Construit l'identité client : DeviceId stable (généré une fois, stocké
/// dans le trousseau, un fichier sur Mac), nom d'appareil lisible, version de l'app.
Future<ClientIdentity> loadClientIdentity({FlutterSecureStorage storage = const FlutterSecureStorage()}) async {
  final deviceId = Platform.isMacOS ? await _macDeviceId() : await _keychainDeviceId(storage);

  final info = DeviceInfoPlugin();
  String deviceName;
  try {
    if (Platform.isIOS) {
      final ios = await info.iosInfo;
      deviceName = ios.name.isNotEmpty ? ios.name : ios.model;
    } else if (Platform.isAndroid) {
      final android = await info.androidInfo;
      deviceName = '${android.manufacturer} ${android.model}'.trim();
    } else {
      deviceName = Platform.localHostname;
    }
  } catch (_) {
    deviceName = 'OptiFin';
  }

  final package = await PackageInfo.fromPlatform();
  return ClientIdentity(clientName: 'OptiFin', deviceName: deviceName, deviceId: deviceId, version: package.version);
}
