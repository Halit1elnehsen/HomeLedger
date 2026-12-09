import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app_config.dart';
import 'home_ledger_app.dart';

@pragma('vm:entry-point')
Future<void> homeLedgerFirebaseBackgroundHandler(RemoteMessage message) async {
  try {
    await Firebase.initializeApp();
  } catch (_) {
    // The app remains usable when Firebase has not been configured locally.
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting('tr_TR');
  Intl.defaultLocale = 'tr_TR';
  var firebaseAvailable = false;
  if (supabaseUrl.isNotEmpty && supabasePublishableKey.isNotEmpty) {
    await Supabase.initialize(
      url: supabaseUrl,
      publishableKey: supabasePublishableKey,
      authOptions: FlutterAuthClientOptions(
        localStorage: SecureSupabaseLocalStorage(supabaseUrl),
      ),
    );
    try {
      await Firebase.initializeApp();
      FirebaseMessaging.onBackgroundMessage(
        homeLedgerFirebaseBackgroundHandler,
      );
      firebaseAvailable = true;
    } catch (_) {
      // Firebase is optional for debug builds; in-app notifications still work.
    }
  }
  runApp(
    HomeLedgerApp(
      firebaseAvailable: firebaseAvailable,
      supabaseConfigured:
          supabaseUrl.isNotEmpty && supabasePublishableKey.isNotEmpty,
    ),
  );
}

class SecureSupabaseLocalStorage extends LocalStorage {
  SecureSupabaseLocalStorage(String supabaseUrl)
    : _key = 'sb-${Uri.parse(supabaseUrl).host.split('.').first}-auth-token';

  final String _key;
  final FlutterSecureStorage _storage = FlutterSecureStorage();

  @override
  Future<void> initialize() async {
    final preferences = await SharedPreferences.getInstance();
    final oldSession = preferences.getString(_key);
    final secureSession = await _storage.read(key: _key);

    if (secureSession == null && oldSession != null) {
      await _storage.write(key: _key, value: oldSession);
      if (await _storage.read(key: _key) != oldSession) {
        await _storage.delete(key: _key);
        throw StateError('Kayıtlı oturum güvenli depoya taşınamadı.');
      }
    }
    if (oldSession != null) await preferences.remove(_key);
  }

  @override
  Future<bool> hasAccessToken() async => await _storage.read(key: _key) != null;

  @override
  Future<String?> accessToken() => _storage.read(key: _key);

  @override
  Future<void> persistSession(String persistSessionString) =>
      _storage.write(key: _key, value: persistSessionString);

  @override
  Future<void> removePersistedSession() async {
    await _storage.delete(key: _key);
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove(_key);
  }
}
