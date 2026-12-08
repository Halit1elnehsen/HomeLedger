import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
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
  runApp(HomeLedgerApp(
    firebaseAvailable: firebaseAvailable,
    supabaseConfigured: supabaseUrl.isNotEmpty &&
        supabasePublishableKey.isNotEmpty,
  ));
}
