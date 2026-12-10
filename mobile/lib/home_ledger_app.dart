import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app_navigation.dart';
import 'app_config.dart';

const Color ink = Color(0xFF38251D);
const Color orange = Color(0xFFF3A153);
const Color cream = Color(0xFFFCF4E8);
const Color paper = Color(0xFFFFFCF7);
const Color muted = Color(0xFF85766C);
const Color border = Color(0xFFEADBCB);

class HomeLedgerApp extends StatefulWidget {
  const HomeLedgerApp({
    required this.firebaseAvailable,
    required this.supabaseConfigured,
    super.key,
  });

  final bool firebaseAvailable;
  final bool supabaseConfigured;

  @override
  State<HomeLedgerApp> createState() => _HomeLedgerAppState();
}

class _HomeLedgerAppState extends State<HomeLedgerApp> {
  SupabaseClient get _client => Supabase.instance.client;
  final AppNavigation _navigation = AppNavigation();
  BuildContext? get _routeContext => _navigation.routeContext;

  ThemeMode _themeMode = ThemeMode.light;
  Map<String, dynamic>? _workspace;
  Map<String, dynamic>? _notifications;
  RealtimeChannel? _channel;
  StreamSubscription<AuthState>? _authSubscription;
  StreamSubscription<RemoteMessage>? _foregroundPush;
  StreamSubscription<RemoteMessage>? _openedPush;
  StreamSubscription<String>? _tokenRefreshSubscription;
  Timer? _refreshTimer;
  final FlutterSecureStorage _pushTokenStorage = FlutterSecureStorage();
  bool _starting = true;
  bool _loading = false;
  bool _offline = false;
  bool _pushReady = false;
  static const _pushTokenStorageKey = 'homeledger-fcm-token';
  static const _notificationOnboardingPromptKey =
      'homeledger_notification_onboarding_prompted';
  String? _deviceToken;
  String? _channelTopic;
  String _loadError = '';
  int _tab = 0;
  String _month = DateFormat('yyyy-MM').format(DateTime.now());

  @override
  void initState() {
    super.initState();
    _restorePreferences();
    if (widget.supabaseConfigured) {
      _authSubscription = _client.auth.onAuthStateChange.listen((state) {
        if (state.event == AuthChangeEvent.signedOut && mounted) {
          _disconnectRealtime();
          setState(() {
            _workspace = null;
            _notifications = null;
            _offline = false;
          });
        }
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => _restoreSession());
    } else {
      _starting = false;
    }
  }

  Future<void> _restorePreferences() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _themeMode = prefs.getBool('homeledger_dark') == true
          ? ThemeMode.dark
          : ThemeMode.light;
    });
  }

  Future<void> _restoreSession() async {
    if (_client.auth.currentSession == null) {
      if (mounted) setState(() => _starting = false);
      return;
    }
    await _loadWorkspace();
  }

  Future<void> _setTheme(bool dark) async {
    setState(() => _themeMode = dark ? ThemeMode.dark : ThemeMode.light);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('homeledger_dark', dark);
  }

  Future<void> _loadWorkspace({bool silent = false}) async {
    if (!widget.supabaseConfigured || _client.auth.currentSession == null) {
      if (mounted) setState(() => _starting = false);
      return;
    }
    if (_loading) return;
    setState(() {
      _loading = true;
      _loadError = '';
      if (!silent && _workspace == null) _starting = true;
    });
    try {
      final result = _asMap(await _client
          .rpc('softhome_workspace')
          .timeout(const Duration(seconds: 20)));
      if (!mounted) return;
      setState(() {
        _workspace = result;
        _offline = false;
        _starting = false;
      });
      _connectRealtime();
      await _loadNotifications(silent: true);
      await _registerPushToken();
      _refreshTimer?.cancel();
      _refreshTimer = Timer.periodic(
        const Duration(seconds: 60),
        (_) => _refreshQuietly(),
      );
    } catch (error) {
      if (!mounted) return;
      final message = _friendly(error);
      setState(() {
        _offline = true;
        _loadError = message;
        _starting = false;
      });
      if (_workspace != null && !silent) _toast('Bağlantı yenilenemedi. Son bilgiler ekranda.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _refreshQuietly() async {
    await _loadWorkspace(silent: true);
  }

  void _connectRealtime() {
    final householdId = _asMap(_workspace?['household'])['id'];
    if (householdId == null) return;
    final topic = 'softhome:household:$householdId';
    if (_channel != null && _channelTopic == topic) return;
    _disconnectRealtime();
    _channelTopic = topic;
    _channel = _client
        .channel(topic,
            opts: const RealtimeChannelConfig(private: true))
        .onBroadcast(event: 'changed', callback: (_) => _refreshQuietly())
        .subscribe();
  }

  void _disconnectRealtime() {
    final channel = _channel;
    _channel = null;
    _channelTopic = null;
    if (channel != null) unawaited(_client.removeChannel(channel));
    _refreshTimer?.cancel();
    _refreshTimer = null;
  }

  Future<void> _registerPushToken({bool requestPermission = false}) async {
    if (!widget.firebaseAvailable ||
        _pushReady ||
        _client.auth.currentSession == null) {
      return;
    }
    try {
      final messaging = FirebaseMessaging.instance;
      var authorizationStatus =
          (await messaging.getNotificationSettings()).authorizationStatus;
      if (authorizationStatus == AuthorizationStatus.denied) {
        await _unregisterPushToken();
        return;
      }
      if (authorizationStatus != AuthorizationStatus.authorized &&
          authorizationStatus != AuthorizationStatus.provisional) {
        if (!requestPermission) {
          return;
        }
        authorizationStatus =
            (await messaging.requestPermission()).authorizationStatus;
      }
      if (authorizationStatus != AuthorizationStatus.authorized &&
          authorizationStatus != AuthorizationStatus.provisional) {
        return;
      }
      // Recover the registered device token after permission is available.
      // ignore: deprecated_member_use
      _deviceToken = await messaging.getToken() ??
          await _pushTokenStorage.read(key: _pushTokenStorageKey);
      if (_deviceToken != null) {
        await _pushTokenStorage.write(
          key: _pushTokenStorageKey,
          value: _deviceToken,
        );
      }
      if (_deviceToken == null) {
        // ignore: deprecated_member_use
        _deviceToken = await messaging.getToken();
        if (_deviceToken != null) {
          await _pushTokenStorage.write(
            key: _pushTokenStorageKey,
            value: _deviceToken,
          );
        }
      }
      // The Edge Function currently sends legacy FCM registration tokens via
      // Firebase HTTP v1 `message.token`; keep this API until that sender is
      // migrated to Firebase Installation IDs.
      if (_deviceToken != null) {
        await _client.rpc('softhome_register_push_token', params: {
          'device_token': _deviceToken,
        });
        _pushReady = true;
      }
      _foregroundPush ??= FirebaseMessaging.onMessage.listen((message) {
        _refreshQuietly();
        final title = message.notification?.title;
        if (title != null && mounted) _toast(title);
      });
      _openedPush ??= FirebaseMessaging.onMessageOpenedApp.listen((_) {
        _refreshQuietly();
        setState(() => _tab = 0);
      });
      final initial = await messaging.getInitialMessage();
      if (initial != null && mounted) setState(() => _tab = 0);
      // ignore: deprecated_member_use
      _tokenRefreshSubscription ??= messaging.onTokenRefresh.listen((token) async {
        _deviceToken = token;
        try {
          await _pushTokenStorage.write(
            key: _pushTokenStorageKey,
            value: token,
          );
          if (_client.auth.currentSession == null) return;
          await _client.rpc('softhome_register_push_token', params: {
            'device_token': token,
          });
        } catch (_) {
          _pushReady = false;
        }
      });
    } catch (_) {
      // The expense and account screens work without push setup.
    }
  }

  Future<void> _unregisterPushToken() async {
    await _tokenRefreshSubscription?.cancel();
    _tokenRefreshSubscription = null;
    String? token = _deviceToken;
    try {
      token ??= await _pushTokenStorage.read(key: _pushTokenStorageKey);
    } catch (_) {}
    if (token == null && widget.firebaseAvailable) {
      try {
        // ignore: deprecated_member_use
        token = await FirebaseMessaging.instance.getToken();
      } catch (_) {}
    }
    if (token != null) {
      try {
        await _client.rpc('softhome_unregister_push_token', params: {
          'device_token': token,
        });
        await _pushTokenStorage.delete(key: _pushTokenStorageKey);
        _deviceToken = null;
      } catch (_) {
        // Keep the token locally so a later signed-in session can retry cleanup.
        _deviceToken = token;
      }
    }
    _pushReady = false;
  }

  Future<void> _loadNotifications({bool silent = false}) async {
    try {
      final data = _asMap(await _client.rpc('softhome_notifications'));
      if (mounted) setState(() => _notifications = data);
    } catch (error) {
      if (!silent && mounted) _toast(_friendly(error));
    }
  }

  Future<void> _openNotifications() async {
    await _loadNotifications();
    final routeContext = _routeContext;
    if (!mounted || routeContext == null || !routeContext.mounted || _notifications == null) return;
    final items = _asList(_notifications!['items']).map(_asMap).toList();
    final throughId = _toInt(_notifications!['latestId']);
    await showModalBottomSheet<void>(
      context: routeContext,
      isScrollControlled: true,
      backgroundColor: _surface,
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * .72,
          child: Column(children: [
            const SizedBox(height: 12),
            const Text('Evden haberler', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
            const Padding(
              padding: EdgeInsets.fromLTRB(22, 6, 22, 8),
              child: Text('Ev arkadaşlarının son güncellemeleri.', textAlign: TextAlign.center),
            ),
            Expanded(
              child: items.isEmpty
                  ? const Center(child: Text('Henüz yeni bir bildirim yok.'))
                  : ListView.separated(
                      padding: const EdgeInsets.all(16),
                      itemCount: items.length,
          separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (_, index) {
                        final item = items[index];
                        return ListTile(
                          leading: Icon(item['unread'] == true ? Icons.circle : Icons.check_circle_outline,
                              color: orange, size: item['unread'] == true ? 12 : 22),
                          title: Text('${item['message'] ?? ''}'),
                          subtitle: Text(_dateTime(item['createdAt'])),
                        );
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: FilledButton(onPressed: () => Navigator.pop(sheetContext), child: const Text('Kapat')),
            ),
          ]),
        ),
      ),
    );
    try {
      await _client.rpc('softhome_mark_read', params: {'through_id': throughId});
      await _loadNotifications(silent: true);
    } catch (_) {}
  }

  Future<void> _saveExpense(ExpenseDraft draft) async {
    final payload = <String, dynamic>{
      'name': draft.name.trim(),
      'cents': draft.cents,
      'category': draft.category,
      'payerId': draft.payerId,
      'participantIds': draft.participantIds,
      'date': DateFormat('yyyy-MM-dd').format(draft.date),
    };
    try {
      if (draft.id != null) {
        await _client.rpc('softhome_update_expense', params: {
          'expense_id': draft.id,
          'payload': payload,
        });
        if (draft.receipt != null) {
          await _edge('PUT', expenseId: draft.id, receipt: draft.receipt);
        }
      } else if (draft.receipt != null) {
        await _edge('POST', payload: payload, receipt: draft.receipt);
      } else {
        final created = await _client.rpc('softhome_create_expense', params: {
          'payload': payload,
          'receipt_path': null,
          'receipt_mime': null,
        });
        final id = _asMap(created)['id'];
        if (id != null) {
          try {
            await _client.functions.invoke('softhome-push', body: {'expenseId': id});
          } catch (_) {}
        }
      }
      await _loadWorkspace(silent: true);
      if (mounted) _toast(draft.id == null ? 'Harcama kaydedildi.' : 'Harcama güncellendi.');
    } catch (error) {
      if (mounted) _toast(_friendly(error));
    } finally {
      await _deleteTemporaryReceipt(draft.receipt);
    }
  }

  Future<dynamic> _edge(
    String method, {
    int? expenseId,
    Map<String, dynamic>? payload,
    XFile? receipt,
  }) async {
    final session = _client.auth.currentSession;
    if (session == null) throw const AuthException('Giriş yapman gerekiyor.');
    final uri = Uri.parse('$supabaseUrl/functions/v1/softhome-receipts').replace(
      queryParameters: expenseId == null ? null : {'expenseId': '$expenseId'},
    );
    final headers = <String, String>{
      'apikey': supabasePublishableKey,
      'Authorization': 'Bearer ${session.accessToken}',
    };
    late http.Response response;
    if (receipt != null) {
      final request = http.MultipartRequest(method, uri)..headers.addAll(headers);
      if (payload != null) request.fields['payload'] = jsonEncode(payload);
      request.files.add(await http.MultipartFile.fromPath(
        'receipt',
        receipt.path,
        contentType: MediaType('image', 'jpeg'),
        filename: 'receipt.jpg',
      ));
      response = await http.Response.fromStream(await request.send().timeout(const Duration(seconds: 45)));
    } else {
      final request = http.Request(method, uri)..headers.addAll(headers);
      response = await http.Response.fromStream(await request.send().timeout(const Duration(seconds: 30)));
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      var message = 'İşlem tamamlanamadı. Tekrar dene.';
      try {
        final body = jsonDecode(response.body);
        if (body is Map && body['message'] != null) message = '${body['message']}';
      } catch (_) {}
      throw Exception(message);
    }
    if (response.body.trim().isEmpty) return null;
    return jsonDecode(response.body);
  }

  Future<void> _deleteExpense(Map<String, dynamic> expense) async {
    final approved = await _confirm(
      'Bu harcama silinsin mi?',
      'Silinen harcama evin ortak hesabından kaldırılır.',
      destructive: true,
    );
    if (!approved) return;
    try {
      await _edge('DELETE', expenseId: _toInt(expense['id']));
      await _loadWorkspace(silent: true);
      if (mounted) _toast('Harcama silindi.');
    } catch (error) {
      if (mounted) _toast(_friendly(error));
    }
  }

  Future<void> _deleteAccount() async {
    final approved = await _confirm(
      'HomeLedger hesabın silinsin mi?',
      'Bu işlem geri alınamaz. Evdeki geçmiş harcamalar diğer üyelerin ortak hesaplarında korunabilir.',
      destructive: true,
    );
    if (!approved) return;
    try {
      await _edge('DELETE');
      await _client.auth.signOut(scope: SignOutScope.local);
    } catch (error) {
      if (mounted) _toast(_friendly(error));
    }
  }

  Future<bool> _confirm(String title, String message, {bool destructive = false}) async {
    final routeContext = _routeContext;
    if (routeContext == null) return false;
    return await showDialog<bool>(
          context: routeContext,
          builder: (dialogContext) => AlertDialog(
            title: Text(title),
            content: Text(message),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Vazgeç')),
              FilledButton(
                style: destructive
                    ? FilledButton.styleFrom(backgroundColor: const Color(0xFFB43D2C))
                    : null,
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Onayla'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _logout() async {
    await _unregisterPushToken();
    await _client.auth.signOut(scope: SignOutScope.local);
  }

  void _toast(String message) {
    if (!mounted) return;
    final messenger = _navigation.messengerKey.currentState;
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(SnackBar(content: Text(message)));
  }

  String _friendly(Object error) {
    if (error is SocketException) {
      return 'İnternet bağlantısı yok. Bağlanınca yeniden dene.';
    }
    if (error is TimeoutException) {
      return 'Sunucudan zamanında yanıt alınamadı. Bağlantını kontrol edip yeniden dene.';
    }
    if (error is AuthException || error is PostgrestException || error is FunctionException) {
      return error is FunctionException
          ? (error.reasonPhrase ?? 'İşlem tamamlanamadı.')
          : (error as dynamic).message?.toString() ?? 'İşlem tamamlanamadı.';
    }
    final text = error.toString().replaceFirst('Exception: ', '').trim();
    return text.isEmpty ? 'İşlem tamamlanamadı. Biraz sonra tekrar dene.' : text;
  }

  @override
  void dispose() {
    _disconnectRealtime();
    _authSubscription?.cancel();
    _foregroundPush?.cancel();
    _openedPush?.cancel();
    _tokenRefreshSubscription?.cancel();
    super.dispose();
  }

  Color get _surface => _themeMode == ThemeMode.dark ? const Color(0xFF2B211B) : paper;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'HomeLedger',
      debugShowCheckedModeBanner: false,
      navigatorKey: _navigation.navigatorKey,
      scaffoldMessengerKey: _navigation.messengerKey,
      themeMode: _themeMode,
      theme: _theme(ColorScheme.fromSeed(seedColor: orange, brightness: Brightness.light, surface: cream, primary: ink, secondary: orange), false),
      darkTheme: _theme(ColorScheme.fromSeed(seedColor: orange, brightness: Brightness.dark, surface: const Color(0xFF211A16), primary: const Color(0xFFF4A454), secondary: orange), true),
      home: _buildHome(),
    );
  }

  ThemeData _theme(ColorScheme scheme, bool dark) => ThemeData(
        useMaterial3: true,
        colorScheme: scheme,
        scaffoldBackgroundColor: dark ? const Color(0xFF211A16) : cream,
        appBarTheme: AppBarTheme(
          backgroundColor: dark ? const Color(0xFF211A16) : cream,
          foregroundColor: dark ? cream : ink,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
        ),
        cardTheme: CardThemeData(
          color: dark ? const Color(0xFF30241D) : paper,
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
            side: BorderSide(color: dark ? const Color(0xFF4A392E) : border),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: dark ? const Color(0xFF352820) : paper,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: BorderSide(color: dark ? const Color(0xFF5C4535) : border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: BorderSide(color: dark ? const Color(0xFF5C4535) : border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: orange, width: 1.5),
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: orange,
            foregroundColor: ink,
            minimumSize: const Size(48, 50),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
          ),
        ),
        textTheme: ThemeData(brightness: dark ? Brightness.dark : Brightness.light)
            .textTheme
            .apply(bodyColor: dark ? cream : ink, displayColor: dark ? cream : ink),
      );

  Widget _buildHome() {
    if (!widget.supabaseConfigured) return const MissingConfigScreen();
    if (_starting) return const LoadingScreen();
    if (_client.auth.currentSession == null) {
      return AuthScreen(onAuthenticated: _loadWorkspace, onTheme: _setTheme, dark: _themeMode == ThemeMode.dark);
    }
    if (_workspace == null) {
      return OfflineScreen(
        message: _loadError,
        onRetry: _loadWorkspace,
        onLogout: _logout,
      );
    }
    final me = _asMap(_workspace!['me']);
    final household = _asMap(_workspace!['household']);
    if (household['setupComplete'] == false || household['name'] == null) {
      return SetupScreen(
        name: '${me['name'] ?? ''}',
        onCreate: (name, budget) async {
          await _runSetup(() => _client.rpc('softhome_setup_house', params: {
                'name': name,
                'budget_cents': budget,
              }));
        },
        onJoin: (code) async {
          await _runSetup(() => _client.rpc('softhome_join', params: {'code': code}));
        },
        onLogout: _logout,
      );
    }
    return _mainScaffold(me, household);
  }

  Future<void> _runSetup(Future<dynamic> Function() action) async {
    try {
      await action();
      await _loadWorkspace(silent: true);
    } catch (error) {
      if (mounted) _toast(_friendly(error));
      return;
    }

    final household = _asMap(_workspace?['household']);
    if (household['setupComplete'] != false && household['name'] != null) {
      await _promptForNotificationsAfterSetup();
    }
  }

  Future<void> _promptForNotificationsAfterSetup() async {
    if (!widget.firebaseAvailable || !mounted) {
      return;
    }

    try {
      final preferences = await SharedPreferences.getInstance();
      if (preferences.getBool(_notificationOnboardingPromptKey) == true) {
        return;
      }

      final messaging = FirebaseMessaging.instance;
      final authorizationStatus =
          (await messaging.getNotificationSettings()).authorizationStatus;
      if (authorizationStatus == AuthorizationStatus.authorized ||
          authorizationStatus == AuthorizationStatus.provisional) {
        await preferences.setBool(_notificationOnboardingPromptKey, true);
        return;
      }

      await WidgetsBinding.instance.endOfFrame;
      final routeContext = _routeContext;
      if (!mounted || routeContext == null || !routeContext.mounted) {
        return;
      }

      final enableNotifications = await showDialog<bool>(
        context: routeContext,
        builder: (dialogContext) => AlertDialog(
          icon: Container(
            width: 54,
            height: 54,
            decoration:
                const BoxDecoration(color: orange, shape: BoxShape.circle),
            child: const Icon(Icons.notifications_active_rounded, color: ink),
          ),
          title: const Text('Evinden haberdar ol'),
          content: const Text(
            'Ev arkadaşların ortak eve yeni bir harcama eklediğinde sana '
            'bildirim gönderelim. Devam edersen Android izin penceresi açılacak.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Şimdi değil'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(dialogContext, true),
              icon: const Icon(Icons.notifications_outlined),
              label: const Text('Bildirimleri aç'),
            ),
          ],
        ),
      );

      await preferences.setBool(_notificationOnboardingPromptKey, true);
      if (!mounted || enableNotifications != true) {
        return;
      }

      await _registerPushToken(requestPermission: true);
      final updatedStatus =
          (await messaging.getNotificationSettings()).authorizationStatus;
      if (updatedStatus == AuthorizationStatus.denied && mounted) {
        _toast(
          'İzin verilmedi. Bildirimleri daha sonra Android ayarlarından açabilirsin.',
        );
      }
    } catch (_) {
      // Notification setup is optional and must not undo successful onboarding.
    }
  }

  Widget _mainScaffold(Map<String, dynamic> me, Map<String, dynamic> household) {
    final pages = <Widget>[
      OverviewScreen(workspace: _workspace!, month: _month, onMonth: (v) => setState(() => _month = v), onRefresh: _loadWorkspace, onExpenses: () => setState(() => _tab = 1), onExpense: _showExpense),
      ExpensesScreen(workspace: _workspace!, month: _month, onMonth: (v) => setState(() => _month = v), onRefresh: _loadWorkspace, onExpense: _showExpense),
      BalancesScreen(workspace: _workspace!, month: _month, onMonth: (v) => setState(() => _month = v), onRefresh: _loadWorkspace, onPaid: _recordPayment),
      ProfileScreen(
        workspace: _workspace!,
        dark: _themeMode == ThemeMode.dark,
        onTheme: _setTheme,
        onName: _changeName,
        onEmail: _changeEmail,
        onHouse: _editHouse,
        onInvite: _createInvite,
        onLogout: _logout,
        onDelete: _deleteAccount,
      ),
    ];
    final unread = _toInt(_notifications?['unreadCount']);
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Row(children: [
          Container(
            width: 36,
            height: 36,
            decoration: const BoxDecoration(color: orange, shape: BoxShape.circle),
            child: const Icon(Icons.home_rounded, color: ink),
          ),
          const SizedBox(width: 10),
          const Text('HomeLedger', style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: -.6)),
        ]),
        actions: [
          IconButton(
            tooltip: _themeMode == ThemeMode.dark ? 'Aydınlık tema' : 'Koyu tema',
            onPressed: () => _setTheme(_themeMode != ThemeMode.dark),
            icon: Icon(_themeMode == ThemeMode.dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined),
          ),
          Stack(alignment: Alignment.topRight, children: [
            IconButton(onPressed: _openNotifications, tooltip: 'Bildirimler', icon: const Icon(Icons.notifications_none_rounded)),
            if (unread > 0)
              Positioned(
                right: 8,
                top: 8,
                child: Container(
                  width: 9,
                  height: 9,
                  decoration: const BoxDecoration(color: orange, shape: BoxShape.circle),
                ),
              ),
          ]),
          const SizedBox(width: 4),
        ],
        bottom: _offline
            ? PreferredSize(
                preferredSize: const Size.fromHeight(42),
                child: MaterialBanner(
                  content: const Text('Bağlantı yok. Son eşitlenen bilgiler görüntüleniyor.'),
                  leading: const Icon(Icons.wifi_off_rounded),
                  actions: [TextButton(onPressed: _loadWorkspace, child: const Text('Yenile'))],
                ),
              )
            : null,
      ),
      body: pages[_tab],
      floatingActionButton: _tab < 2
          ? FloatingActionButton(
              tooltip: 'Harcama ekle',
              backgroundColor: orange,
              foregroundColor: ink,
              onPressed: _openExpense,
              child: const Icon(Icons.add_rounded, size: 30),
            )
          : null,
      floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (index) => setState(() => _tab = index),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.grid_view_rounded), label: 'Ev özeti'),
          NavigationDestination(icon: Icon(Icons.receipt_long_rounded), label: 'Harcamalar'),
          NavigationDestination(icon: Icon(Icons.swap_horiz_rounded), label: 'Hesaplaşma'),
          NavigationDestination(icon: Icon(Icons.person_outline_rounded), label: 'Profil'),
        ],
      ),
    );
  }

  Future<void> _openExpense([Map<String, dynamic>? expense]) async {
    final routeContext = _routeContext;
    if (routeContext == null) return;
    final members = _members(_workspace!);
    final meId = _toInt(_asMap(_workspace!['me'])['id']);
    final result = await showDialog<ExpenseDraft>(
      context: routeContext,
      builder: (_) => ExpenseEditor(
        members: members,
        currentUserId: meId,
        expense: expense,
      ),
    );
    if (result != null) await _saveExpense(result);
  }

  Future<void> _showExpense(Map<String, dynamic> expense) async {
    final memberList = _members(_workspace!);
    final payerName = _memberName(memberList, expense['payer']);
    final canEdit = _canEdit(expense, _workspace!);
    final receiptPath = expense['receiptPath']?.toString();
    String? receiptUrl;
    if (receiptPath != null && receiptPath.isNotEmpty) {
      try {
        receiptUrl = await _client.storage.from('softhome-receipts').createSignedUrl(receiptPath, 300);
      } catch (_) {}
    }
    final routeContext = _routeContext;
    if (!mounted || routeContext == null || !routeContext.mounted) return;
    await showModalBottomSheet<void>(
      context: routeContext,
      isScrollControlled: true,
      backgroundColor: _surface,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${expense['name'] ?? 'Harcama'}', style: Theme.of(sheetContext).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            Text(_money(_toInt(expense['cents'])), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: orange)),
            const SizedBox(height: 12),
            Text('Ödeyen: $payerName'),
            Text('Tarih: ${_dateLabel(expense['date'])} · ${_categoryName('${expense['category']}')}'),
            Text('Paylaşanlar: ${_asList(expense['split']).map((id) => _memberName(memberList, id)).join(', ')}'),
            if (receiptUrl != null) ...[
              const SizedBox(height: 16),
              ClipRRect(borderRadius: BorderRadius.circular(16), child: Image.network(receiptUrl, height: 180, width: double.infinity, fit: BoxFit.cover)),
            ],
            const SizedBox(height: 20),
            Row(children: [
              if (canEdit) ...[
                Expanded(child: OutlinedButton(onPressed: () { Navigator.pop(sheetContext); _openExpense(expense); }, child: const Text('Düzenle'))),
                const SizedBox(width: 10),
                Expanded(child: OutlinedButton(onPressed: () { Navigator.pop(sheetContext); _deleteExpense(expense); }, child: const Text('Sil'))),
              ] else
                Expanded(child: FilledButton(onPressed: () => Navigator.pop(sheetContext), child: const Text('Kapat'))),
            ]),
          ]),
        ),
      ),
    );
  }

  Future<void> _recordPayment(Map<String, dynamic> transfer) async {
    final answer = await _confirm(
      'Ödeme yapıldı mı?',
      '${_memberName(_members(_workspace!), transfer['from'])}, ${_memberName(_members(_workspace!), transfer['to'])} kişisine ${_money(_toInt(transfer['cents']))} ödedi olarak kaydedilecek. Bu işlem para transferi yapmaz.',
    );
    if (!answer) return;
    try {
      await _client.rpc('softhome_payment', params: {
        'payload': {
          'fromUserId': _toInt(transfer['from']),
          'toUserId': _toInt(transfer['to']),
          'cents': _toInt(transfer['cents']),
          'month': transfer['month'],
          'requestId': _newUuid(),
        },
      });
      await _loadWorkspace(silent: true);
    } catch (error) {
      if (mounted) _toast(_friendly(error));
    }
  }

  Future<void> _changeName() async {
    final routeContext = _routeContext;
    if (routeContext == null) return;
    final current = '${_asMap(_workspace!['me'])['name'] ?? ''}';
    final controller = TextEditingController(text: current);
    final name = await showDialog<String>(
      context: routeContext,
      builder: (context) => AlertDialog(
        title: const Text('Adını düzenle'),
        content: TextField(controller: controller, maxLength: 80, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Ad soyad')),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Vazgeç')), FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Kaydet'))],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty || name == current) return;
    try {
      await _client.rpc('softhome_update_profile_name', params: {'profile_name': name});
      await _loadWorkspace(silent: true);
      if (mounted) _toast('Adın güncellendi.');
    } catch (error) {
      if (mounted) _toast(_friendly(error));
    }
  }

  Future<void> _changeEmail() async {
    final routeContext = _routeContext;
    if (routeContext == null) return;
    final current = _client.auth.currentUser?.email ?? '';
    final emailController = TextEditingController();
    final codeController = TextEditingController();
    var codeSent = false;
    var busy = false;
    var message = '';
    var messageIsError = false;
    final verified = await showDialog<bool>(
      context: routeContext,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          Future<void> sendCode() async {
            final email = emailController.text.trim().toLowerCase();
            if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
              setDialogState(() { message = 'Geçerli bir e-posta adresi gir.'; messageIsError = true; });
              return;
            }
            if (email == current.toLowerCase()) {
              setDialogState(() { message = 'Bu zaten mevcut e-posta adresin.'; messageIsError = true; });
              return;
            }
            setDialogState(() { busy = true; message = ''; });
            try {
              await _client.auth.updateUser(UserAttributes(email: email));
              if (!dialogContext.mounted) return;
              setDialogState(() {
                codeSent = true;
                message = '$email adresine gönderilen 6 haneli kodu gir.';
                messageIsError = false;
              });
            } catch (error) {
              if (dialogContext.mounted) {
                setDialogState(() { message = _friendly(error); messageIsError = true; });
              }
            } finally {
              if (dialogContext.mounted) setDialogState(() => busy = false);
            }
          }

          Future<void> verifyCode() async {
            final email = emailController.text.trim().toLowerCase();
            final code = codeController.text.trim();
            if (!RegExp(r'^\d{6}$').hasMatch(code)) {
              setDialogState(() { message = 'E-postana gelen 6 haneli kodu gir.'; messageIsError = true; });
              return;
            }
            setDialogState(() { busy = true; message = ''; });
            try {
              final result = await _client.auth.verifyOTP(
                email: email,
                token: code,
                type: OtpType.emailChange,
              );
              if (result.user?.email?.toLowerCase() != email) {
                throw Exception('E-posta değişikliği tamamlanamadı. Gelen kutundaki doğrulama iletilerini kontrol et.');
              }
              if (dialogContext.mounted) Navigator.pop(dialogContext, true);
            } catch (error) {
              if (dialogContext.mounted) {
                setDialogState(() { message = _friendly(error); messageIsError = true; });
              }
            } finally {
              if (dialogContext.mounted) setDialogState(() => busy = false);
            }
          }

          return AlertDialog(
            title: const Text('E-posta adresini değiştir'),
            content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(
                controller: emailController,
                enabled: !codeSent && !busy,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Yeni e-posta adresi'),
              ),
              if (codeSent) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: codeController,
                  enabled: !busy,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(labelText: '6 haneli doğrulama kodu', hintText: '000000'),
                ),
              ],
              if (message.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(message, style: TextStyle(color: messageIsError ? const Color(0xFF8B2D1E) : muted)),
              ],
            ]),
            actions: [
              TextButton(onPressed: busy ? null : () => Navigator.pop(dialogContext), child: const Text('Vazgeç')),
              FilledButton(
                onPressed: busy ? null : codeSent ? verifyCode : sendCode,
                child: busy
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(codeSent ? 'Doğrula' : 'Kod gönder'),
              ),
            ],
          );
        },
      ),
    );
    emailController.dispose();
    codeController.dispose();
    if (verified == true) {
      await _loadWorkspace(silent: true);
      if (mounted) _toast('E-posta adresin güncellendi.');
    }
  }

  Future<void> _editHouse() async {
    final routeContext = _routeContext;
    if (routeContext == null) return;
    final household = _asMap(_workspace!['household']);
    final nameController = TextEditingController(text: '${household['name'] ?? ''}');
    final budgetController = TextEditingController(text: (_toInt(household['budgetCents']) / 100).toStringAsFixed(0));
    final result = await showDialog<List<String>>(
      context: routeContext,
      builder: (context) => AlertDialog(
        title: const Text('Ev ayarları'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: nameController, maxLength: 80, decoration: const InputDecoration(labelText: 'Evin adı')),
          const SizedBox(height: 10),
          TextField(controller: budgetController, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Aylık bütçe (₺)')),
        ]),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Vazgeç')), FilledButton(onPressed: () => Navigator.pop(context, [nameController.text.trim(), budgetController.text.trim()]), child: const Text('Kaydet'))],
      ),
    );
    nameController.dispose();
    budgetController.dispose();
    if (result == null) return;
    final budget = _parseCents(result[1]);
    if (budget <= 0) { _toast('Geçerli bir aylık bütçe gir.'); return; }
    try {
      await _client.rpc('softhome_update_house', params: {'name': result[0], 'budget_cents': budget});
      await _loadWorkspace(silent: true);
    } catch (error) {
      if (mounted) _toast(_friendly(error));
    }
  }

  Future<void> _createInvite() async {
    final routeContext = _routeContext;
    if (routeContext == null) return;
    try {
      final invite = _asMap(await _client.rpc('softhome_invite'));
      if (!mounted || !routeContext.mounted) return;
      final code = '${invite['code'] ?? ''}';
      await showDialog<void>(
        context: routeContext,
        builder: (context) => AlertDialog(
          title: const Text('Ev davet kodu'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Arkadaşın hesabını açtıktan sonra bu kodla evinize katılabilir.'),
            const SizedBox(height: 16),
            SelectableText(code, textAlign: TextAlign.center, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, letterSpacing: 2)),
            const SizedBox(height: 8),
            Text('Son kullanma: ${_dateTime(invite['expiresAt'])}'),
          ]),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Kapat')), FilledButton.icon(onPressed: () async { await Clipboard.setData(ClipboardData(text: code)); if (context.mounted) { Navigator.pop(context); _toast('Davet kodu kopyalandı.'); } }, icon: const Icon(Icons.copy), label: const Text('Kopyala'))],
        ),
      );
    } catch (error) {
      if (mounted) _toast(_friendly(error));
    }
  }
}

int _toInt(dynamic value) => value is num ? value.toInt() : int.tryParse('$value') ?? 0;

Map<String, dynamic> _asMap(dynamic value) => value is Map
    ? Map<String, dynamic>.from(value)
    : <String, dynamic>{};

List<dynamic> _asList(dynamic value) => value is List ? value : const [];

String _money(int cents) => NumberFormat.currency(locale: 'tr_TR', name: 'TRY', symbol: '₺', decimalDigits: 2).format(cents / 100);

String _dateLabel(dynamic raw) {
  final date = DateTime.tryParse('${raw ?? ''}');
  return date == null ? '' : DateFormat('d MMM yyyy', 'tr_TR').format(date);
}

String _dateTime(dynamic raw) {
  final date = DateTime.tryParse('${raw ?? ''}')?.toLocal();
  return date == null ? '' : DateFormat('d MMM, HH:mm', 'tr_TR').format(date);
}

int _parseCents(String value) {
  var clean = value.trim().replaceAll(RegExp(r'[^0-9,.\-]'), '');
  if (clean.contains(',')) {
    clean = clean.replaceAll('.', '').replaceFirst(',', '.');
  } else if (RegExp(r'^-?\d{1,3}(\.\d{3})+$').hasMatch(clean)) {
    clean = clean.replaceAll('.', '');
  }
  return ((double.tryParse(clean) ?? 0) * 100).round();
}

List<Map<String, dynamic>> _members(Map<String, dynamic> workspace) {
  final active = _asList(workspace['members']).map((value) {
    final item = _asMap(value);
    return {...item, 'former': false};
  }).toList();
  final former = _asList(workspace['formerMembers']).map((value) {
    final item = _asMap(value);
    return {...item, 'name': 'Eski ev arkadaşı', 'former': true};
  });
  return [...active, ...former];
}

String _memberName(List<Map<String, dynamic>> members, dynamic id) {
  for (final member in members) {
    if ('${member['id']}' == '$id') return '${member['name'] ?? 'Ev arkadaşı'}';
  }
  return 'Eski ev arkadaşı';
}

Map<String, dynamic>? _memberById(List<Map<String, dynamic>> members, dynamic id) {
  for (final member in members) {
    if ('${member['id']}' == '$id') return member;
  }
  return null;
}

String _categoryName(String id) => const {
      'home': 'Kira',
      'market': 'Market',
      'bill': 'Faturalar',
      'food': 'Yeme içme',
      'internet': 'İnternet',
      'other': 'Diğer',
    }[id] ?? 'Diğer';

bool _canEdit(Map<String, dynamic> expense, Map<String, dynamic> workspace) {
  final meId = '${_asMap(workspace['me'])['id']}';
  final ownerId = '${_asMap(workspace['household'])['ownerId']}';
  return '${expense['createdBy']}' == meId || ownerId == meId;
}

String _newUuid() {
  final bytes = List<int>.generate(16, (_) => Random.secure().nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

class AuthScreen extends StatefulWidget {
  const AuthScreen({required this.onAuthenticated, required this.onTheme, required this.dark, super.key});
  final Future<void> Function() onAuthenticated;
  final ValueChanged<bool> onTheme;
  final bool dark;

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

enum _AuthMode { login, register, verify, forgot, reset }

class _AuthScreenState extends State<AuthScreen> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  final _code = TextEditingController();
  _AuthMode _mode = _AuthMode.login;
  bool _busy = false;
  bool _showPassword = false;
  String _message = '';
  bool _messageIsError = false;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    _confirm.dispose();
    _code.dispose();
    super.dispose();
  }

  String get _title => switch (_mode) {
        _AuthMode.login => 'Evine hoş geldin.',
        _AuthMode.register => 'Birlikte başlayalım.',
        _AuthMode.verify => 'E-postanı doğrula.',
        _AuthMode.forgot => 'Şifreni yenile.',
        _AuthMode.reset => 'Yeni şifreni belirle.',
      };

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() { _busy = true; _message = ''; });
    final client = Supabase.instance.client;
    try {
      switch (_mode) {
        case _AuthMode.login:
          await client.auth.signInWithPassword(email: _email.text.trim(), password: _password.text);
          await widget.onAuthenticated();
          break;
        case _AuthMode.register:
          final result = await client.auth.signUp(
            email: _email.text.trim(),
            password: _password.text,
            data: {'name': _name.text.trim()},
          );
          if (result.session != null) {
            await widget.onAuthenticated();
          } else {
            setState(() {
              _mode = _AuthMode.verify;
              _message = 'Yeni bir hesap oluşturulabiliyorsa 6 haneli kod gönderilir. '
                  'Bu adresle daha önce hesap açtıysan giriş ekranına dön veya '
                  '“Şifremi unuttum” seçeneğini kullan.';
            });
          }
          break;
        case _AuthMode.verify:
          final result = await client.auth.verifyOTP(
            email: _email.text.trim(),
            token: _code.text.trim(),
            type: OtpType.signup,
          );
          if (result.session == null) throw Exception('Kod doğrulanamadı. Yeni bir kod iste.');
          await widget.onAuthenticated();
          break;
        case _AuthMode.forgot:
          await client.auth.resetPasswordForEmail(_email.text.trim());
          setState(() {
            _mode = _AuthMode.reset;
            _message = 'E-postana gönderilen kodu ve yeni şifreni gir.';
          });
          break;
        case _AuthMode.reset:
          await client.auth.verifyOTP(
            email: _email.text.trim(),
            token: _code.text.trim(),
            type: OtpType.recovery,
          );
          await client.auth.updateUser(UserAttributes(password: _password.text));
          await client.auth.signOut(scope: SignOutScope.global);
          setState(() {
            _mode = _AuthMode.login;
            _password.clear();
            _confirm.clear();
            _code.clear();
            _message = 'Şifren yenilendi. Yeni şifrenle giriş yapabilirsin.';
          });
          break;
      }
    } catch (error) {
      final text = error is AuthException ? error.message : error.toString().replaceFirst('Exception: ', '');
      setState(() { _message = text; _messageIsError = true; });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resendCode() async {
    try {
      await Supabase.instance.client.auth.resend(type: OtpType.signup, email: _email.text.trim());
      setState(() { _message = 'Yeni kod gönderildi. Gelen kutunu ve spam klasörünü kontrol et.'; _messageIsError = false; });
    } catch (error) {
      setState(() { _message = error is AuthException ? error.message : 'Kod gönderilemedi. Biraz sonra tekrar dene.'; _messageIsError = true; });
    }
  }

  void _setMode(_AuthMode mode) => setState(() { _mode = mode; _message = ''; _messageIsError = false; _code.clear(); });

  @override
  Widget build(BuildContext context) {
    final codeMode = _mode == _AuthMode.verify || _mode == _AuthMode.reset;
    final needsPassword = _mode == _AuthMode.login || _mode == _AuthMode.register || _mode == _AuthMode.reset;
    final needsName = _mode == _AuthMode.register;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(padding: const EdgeInsets.fromLTRB(24, 20, 24, 36), children: [
              Row(children: [
                const BrandMark(),
                const SizedBox(width: 10),
                const Text('HomeLedger', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                const Spacer(),
                IconButton(onPressed: () => widget.onTheme(!widget.dark), tooltip: 'Tema değiştir', icon: Icon(widget.dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined)),
              ]),
              const SizedBox(height: 32),
              if (_mode == _AuthMode.login || _mode == _AuthMode.register) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: AspectRatio(
                    aspectRatio: 2.25,
                    child: Image.asset(
                      'assets/auth-living-room.webp',
                      fit: BoxFit.cover,
                      excludeFromSemantics: true,
                    ),
                  ),
                ),
                const SizedBox(height: 24),
              ],
              Text('ORTAK EV, ORTAK DÜZEN', style: TextStyle(color: orange.withValues(alpha: .95), letterSpacing: 2.5, fontWeight: FontWeight.w700)),
              const SizedBox(height: 10),
              Text(_title, style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontFamily: 'serif', fontWeight: FontWeight.w700, height: 1.1)),
              const SizedBox(height: 8),
              Text(
                codeMode ? 'Gelen kutunu kontrol et; kodu burada doğrulayabilirsin.' : 'Ev harcamaları ve aranızdaki hesap, tek bir yerde.',
                style: const TextStyle(color: muted, fontSize: 16, height: 1.5),
              ),
              const SizedBox(height: 24),
              if (_mode == _AuthMode.login || _mode == _AuthMode.register)
                SegmentedButton<_AuthMode>(
                  segments: const [
                    ButtonSegment(value: _AuthMode.login, label: Text('Giriş yap')),
                    ButtonSegment(value: _AuthMode.register, label: Text('Hesap oluştur')),
                  ],
                  selected: {_mode},
                  onSelectionChanged: (value) => _setMode(value.first),
                ),
              const SizedBox(height: 22),
              Form(
                key: _formKey,
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (needsName) ...[
                    TextFormField(controller: _name, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Ad soyad'), validator: (value) => (value?.trim().isEmpty ?? true) ? 'Adını yaz.' : null),
                    const SizedBox(height: 14),
                  ],
                  if (_mode != _AuthMode.reset) ...[
                    TextFormField(
                      controller: _email,
                      readOnly: codeMode,
                      keyboardType: TextInputType.emailAddress,
                      autocorrect: false,
                      decoration: const InputDecoration(labelText: 'E-posta adresi', hintText: 'E-posta adresi giriniz'),
                      validator: (value) => (value == null || !RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(value.trim())) ? 'Geçerli bir e-posta adresi gir.' : null,
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (codeMode) ...[
                    TextFormField(
                      controller: _code,
                      keyboardType: TextInputType.number,
                      maxLength: 6,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: const InputDecoration(labelText: '6 haneli doğrulama kodu', hintText: '000000', counterText: ''),
                      validator: (value) => (value == null || !RegExp(r'^\d{6}$').hasMatch(value.trim())) ? '6 haneli kodu gir.' : null,
                    ),
                    if (_mode == _AuthMode.verify)
                      Align(alignment: Alignment.centerRight, child: TextButton(onPressed: _busy ? null : _resendCode, child: const Text('Kodu yeniden gönder'))),
                    const SizedBox(height: 8),
                  ],
                  if (needsPassword) ...[
                    TextFormField(
                      controller: _password,
                      obscureText: !_showPassword,
                      autofillHints: _mode == _AuthMode.login ? const [AutofillHints.password] : const [AutofillHints.newPassword],
                      decoration: InputDecoration(
                        labelText: _mode == _AuthMode.login ? 'Şifre' : 'Şifre (en az 8 karakter)',
                        suffixIcon: IconButton(onPressed: () => setState(() => _showPassword = !_showPassword), icon: Icon(_showPassword ? Icons.visibility_off_outlined : Icons.visibility_outlined)),
                      ),
                      validator: (value) {
                        if (value == null || value.isEmpty) return 'Şifreni yaz.';
                        if (_mode != _AuthMode.login && value.length < 8) return 'Şifre en az 8 karakter olmalı.';
                        return null;
                      },
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (_mode == _AuthMode.register || _mode == _AuthMode.reset) ...[
                    TextFormField(
                      controller: _confirm,
                      obscureText: !_showPassword,
                      decoration: const InputDecoration(labelText: 'Şifreyi tekrar yaz'),
                      validator: (value) => value != _password.text ? 'Şifreler aynı değil.' : null,
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (_mode == _AuthMode.login)
                    Align(alignment: Alignment.centerRight, child: TextButton(onPressed: () => _setMode(_AuthMode.forgot), child: const Text('Şifremi unuttum'))),
                  if (_message.isNotEmpty)
                    Container(
                      margin: const EdgeInsets.only(bottom: 14),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: _messageIsError ? const Color(0xFFFFE5DF) : const Color(0xFFE9F1E4), borderRadius: BorderRadius.circular(14)),
                      child: Text(_message, style: TextStyle(color: _messageIsError ? const Color(0xFF8B2D1E) : const Color(0xFF3F6244))),
                    ),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: _busy
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: ink))
                        : Text(switch (_mode) {
                            _AuthMode.login => 'Giriş yap',
                            _AuthMode.register => 'Hesap oluştur',
                            _AuthMode.verify => 'Kodu doğrula',
                            _AuthMode.forgot => 'Kod gönder',
                            _AuthMode.reset => 'Şifremi yenile',
                          }),
                  ),
                  if (_mode == _AuthMode.forgot || _mode == _AuthMode.reset || _mode == _AuthMode.verify)
                    TextButton(onPressed: () => _setMode(_AuthMode.login), child: const Text('Giriş ekranına dön')),
                ]),
              ),
              const SizedBox(height: 22),
              const Text('Ev bilgilerin yalnızca ev arkadaşlarınla paylaşılır.', textAlign: TextAlign.center, style: TextStyle(color: muted)),
            ]),
          ),
        ),
      ),
    );
  }
}

class BrandMark extends StatelessWidget {
  const BrandMark({super.key});
  @override
  Widget build(BuildContext context) => Container(
        width: 42,
        height: 42,
        decoration: const BoxDecoration(color: orange, shape: BoxShape.circle),
        child: const Icon(Icons.home_rounded, color: ink, size: 24),
      );
}

class LoadingScreen extends StatelessWidget {
  const LoadingScreen({super.key});
  @override
  Widget build(BuildContext context) => const Scaffold(body: Center(child: CircularProgressIndicator(color: orange)));
}

class MissingConfigScreen extends StatelessWidget {
  const MissingConfigScreen({super.key});
  @override
  Widget build(BuildContext context) => const Scaffold(
        body: Center(
          child: Padding(
            padding: EdgeInsets.all(28),
            child: Text('HomeLedger açılmadan önce SUPABASE_URL ve SUPABASE_PUBLISHABLE_KEY değerleri build komutuna eklenmeli. Kurulum için README dosyasına bak.', textAlign: TextAlign.center),
          ),
        ),
      );
}

class OfflineScreen extends StatelessWidget {
  const OfflineScreen({required this.message, required this.onRetry, required this.onLogout, super.key});
  final String message;
  final Future<void> Function({bool silent}) onRetry;
  final Future<void> Function() onLogout;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.wifi_off_rounded, size: 56, color: orange),
                const SizedBox(height: 18),
                Text('Bağlantı kesildi', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                Text(message.isEmpty ? 'İnternet bağlantını kontrol et. HomeLedger tekrar bağlanınca kaldığın yerden devam eder.' : message, textAlign: TextAlign.center, style: const TextStyle(color: muted, height: 1.5)),
                const SizedBox(height: 20),
                FilledButton.icon(onPressed: () => onRetry(), icon: const Icon(Icons.refresh_rounded), label: const Text('Yeniden bağlan')),
                TextButton(onPressed: onLogout, child: const Text('Çıkış yap')),
              ]),
            ),
          ),
        ),
      );
}

class SetupScreen extends StatelessWidget {
  const SetupScreen({required this.name, required this.onCreate, required this.onJoin, required this.onLogout, super.key});
  final String name;
  final Future<void> Function(String name, int budget) onCreate;
  final Future<void> Function(String code) onJoin;
  final Future<void> Function() onLogout;

  Future<void> _create(BuildContext context) async {
    final nameController = TextEditingController();
    final budgetController = TextEditingController();
    final values = await showDialog<List<String>>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Yeni ev kur'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: nameController, maxLength: 80, decoration: const InputDecoration(labelText: 'Evin adı', hintText: 'Örn. Güneş Apartmanı')),
          const SizedBox(height: 8),
          TextField(controller: budgetController, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Aylık bütçe (₺)', hintText: '30000')),
        ]),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Vazgeç')), FilledButton(onPressed: () => Navigator.pop(context, [nameController.text.trim(), budgetController.text.trim()]), child: const Text('Evimi oluştur'))],
      ),
    );
    nameController.dispose();
    budgetController.dispose();
    if (values == null) return;
    final cents = _parseCents(values[1]);
    if (values[0].isEmpty || cents <= 0) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Ev adı ve geçerli bir bütçe gir.')));
      return;
    }
    await onCreate(values[0], cents);
  }

  Future<void> _join(BuildContext context) async {
    final codeController = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Davet koduyla katıl'),
        content: TextField(controller: codeController, textCapitalization: TextCapitalization.characters, decoration: const InputDecoration(labelText: 'Ev davet kodu', hintText: 'XXXX-XXXX-XXXX')),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Vazgeç')), FilledButton(onPressed: () => Navigator.pop(context, codeController.text.trim()), child: const Text('Eve katıl'))],
      ),
    );
    codeController.dispose();
    if (code != null && code.isNotEmpty) await onJoin(code);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Row(children: [BrandMark(), SizedBox(width: 10), Text('HomeLedger')]), actions: [TextButton(onPressed: onLogout, child: const Text('Çıkış yap'))]),
        body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(24), children: [
            const SizedBox(height: 24),
            const Text('HESABIN HAZIR', style: TextStyle(color: Color(0xFFBC5425), letterSpacing: 3, fontWeight: FontWeight.w700)),
            const SizedBox(height: 10),
            Text('Birlikte başlayalım.', style: Theme.of(context).textTheme.headlineLarge?.copyWith(fontFamily: 'serif', fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text('${name.isEmpty ? 'Merhaba' : name}, kendi evini kurabilir veya arkadaşının davet koduyla aynı eve katılabilirsin.', style: const TextStyle(color: muted, fontSize: 16, height: 1.5)),
            const SizedBox(height: 26),
            _ChoiceCard(icon: Icons.home_outlined, title: 'Yeni ev kur', description: 'Evine bir ad ver, arkadaşlarını davet et.', onTap: () => _create(context)),
            const SizedBox(height: 14),
            _ChoiceCard(icon: Icons.key_outlined, title: 'Davet koduyla katıl', description: 'Arkadaşının kurduğu eve kendi hesabınla katıl.', onTap: () => _join(context)),
          ]),
        ),
      );
}

class _ChoiceCard extends StatelessWidget {
  const _ChoiceCard({required this.icon, required this.title, required this.description, required this.onTap});
  final IconData icon;
  final String title;
  final String description;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Card(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(22),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Row(children: [
              Container(width: 52, height: 52, decoration: const BoxDecoration(color: orange, shape: BoxShape.circle), child: Icon(icon, color: ink, size: 28)),
              const SizedBox(width: 16),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)), const SizedBox(height: 4), Text(description, style: const TextStyle(color: muted, height: 1.35))])),
              const Icon(Icons.arrow_forward_rounded, color: Color(0xFFBC5425)),
            ]),
          ),
        ),
      );
}

typedef WorkspaceRefresh = Future<void> Function({bool silent});

List<Map<String, dynamic>> _expensesFor(Map<String, dynamic> workspace, String month) =>
    _asList(workspace['expenses'])
        .map(_asMap)
        .where((expense) => '${expense['date'] ?? ''}'.startsWith(month))
        .toList()
      ..sort((a, b) => '${b['date']}'.compareTo('${a['date']}'));

String _monthLabel(String month) {
  final date = DateTime.tryParse('$month-15');
  return date == null ? month : DateFormat('MMMM yyyy', 'tr_TR').format(date);
}

class MonthSelector extends StatelessWidget {
  const MonthSelector({required this.workspace, required this.month, required this.onChanged, super.key});
  final Map<String, dynamic> workspace;
  final String month;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final months = <String>{DateFormat('yyyy-MM').format(DateTime.now()), month};
    for (final expense in _asList(workspace['expenses'])) {
      final date = '${_asMap(expense)['date'] ?? ''}';
      if (date.length >= 7) months.add(date.substring(0, 7));
    }
    final sorted = months.toList()..sort((a, b) => b.compareTo(a));
    return DropdownButtonFormField<String>(
      key: ValueKey(month),
      initialValue: month,
      decoration: const InputDecoration(prefixIcon: Icon(Icons.calendar_month_outlined), contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 10)),
      items: sorted.map((value) => DropdownMenuItem(value: value, child: Text(_monthLabel(value)))).toList(),
      onChanged: (value) { if (value != null) onChanged(value); },
    );
  }
}

Map<String, Map<String, int>> _totalsFor(Map<String, dynamic> workspace, String month) {
  final totals = <String, Map<String, int>>{};
  for (final member in _members(workspace)) {
    totals['${member['id']}'] = {'paid': 0, 'share': 0, 'net': 0};
  }
  for (final expense in _expensesFor(workspace, month)) {
    final payer = '${expense['payer']}';
    if (totals[payer] == null) continue;
    final cents = _toInt(expense['cents']);
    totals[payer]!['paid'] = totals[payer]!['paid']! + cents;
    final split = _asList(expense['split']).map((id) => '$id').where(totals.containsKey).toList();
    if (split.isEmpty) continue;
    final base = cents ~/ split.length;
    final remainder = cents % split.length;
    for (var index = 0; index < split.length; index++) {
      totals[split[index]]!['share'] = totals[split[index]]!['share']! + base + (index < remainder ? 1 : 0);
    }
  }
  for (final entry in totals.entries) {
    entry.value['net'] = entry.value['paid']! - entry.value['share']!;
  }
  for (final payment in _asList(workspace['payments']).map(_asMap).where((p) => '${p['month']}' == month)) {
    final from = '${payment['from']}';
    final to = '${payment['to']}';
    if (totals[from] != null) totals[from]!['net'] = totals[from]!['net']! + _toInt(payment['cents']);
    if (totals[to] != null) totals[to]!['net'] = totals[to]!['net']! - _toInt(payment['cents']);
  }
  return totals;
}

List<Map<String, dynamic>> _transfersFor(Map<String, dynamic> workspace, String month) {
  final totals = _totalsFor(workspace, month);
  final owed = totals.entries.where((e) => e.value['net']! < 0).map((e) => {'id': e.key, 'cents': -e.value['net']!}).toList()
    ..sort((a, b) => _toInt(b['cents']).compareTo(_toInt(a['cents'])));
  final due = totals.entries.where((e) => e.value['net']! > 0).map((e) => {'id': e.key, 'cents': e.value['net']!}).toList()
    ..sort((a, b) => _toInt(b['cents']).compareTo(_toInt(a['cents'])));
  final transfers = <Map<String, dynamic>>[];
  var i = 0;
  var j = 0;
  while (i < owed.length && j < due.length) {
    final cents = min(_toInt(owed[i]['cents']), _toInt(due[j]['cents']));
    if (cents > 0) transfers.add({'from': owed[i]['id'], 'to': due[j]['id'], 'cents': cents, 'month': month});
    owed[i]['cents'] = _toInt(owed[i]['cents']) - cents;
    due[j]['cents'] = _toInt(due[j]['cents']) - cents;
    if (_toInt(owed[i]['cents']) == 0) i++;
    if (_toInt(due[j]['cents']) == 0) j++;
  }
  return transfers;
}

class OverviewScreen extends StatelessWidget {
  const OverviewScreen({required this.workspace, required this.month, required this.onMonth, required this.onRefresh, required this.onExpenses, required this.onExpense, super.key});
  final Map<String, dynamic> workspace;
  final String month;
  final ValueChanged<String> onMonth;
  final WorkspaceRefresh onRefresh;
  final VoidCallback onExpenses;
  final ValueChanged<Map<String, dynamic>> onExpense;

  @override
  Widget build(BuildContext context) {
    final me = _asMap(workspace['me']);
    final house = _asMap(workspace['household']);
    final expenses = _expensesFor(workspace, month);
    final total = expenses.fold<int>(0, (sum, expense) => sum + _toInt(expense['cents']));
    final budget = _toInt(house['budgetCents']);
    final progress = budget > 0 ? (total / budget).clamp(0.0, 1.0).toDouble() : 0.0;
    final totals = _totalsFor(workspace, month);
    final mine = totals['${me['id']}']?['net'] ?? 0;
    final members = _members(workspace);
    return RefreshIndicator(
      onRefresh: () => onRefresh(silent: false),
      color: orange,
      child: ListView(padding: const EdgeInsets.fromLTRB(18, 8, 18, 100), children: [
        Text('Merhaba ${me['name'] ?? ''}, evine hoş geldin.', style: const TextStyle(color: muted, fontSize: 15)),
        const SizedBox(height: 3),
        Text('Evde hesaplar net.', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontFamily: 'serif', fontWeight: FontWeight.w700)),
        const SizedBox(height: 16),
        MonthSelector(workspace: workspace, month: month, onChanged: onMonth),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(color: const Color(0xFF40291F), borderRadius: BorderRadius.circular(26)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [const Expanded(child: Text('Bu ay evin toplam gideri', style: TextStyle(color: cream, fontWeight: FontWeight.w600))), _Pill(text: _monthLabel(month))]),
            const SizedBox(height: 14),
            Text(_money(total), style: const TextStyle(color: cream, fontSize: 32, fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text('${expenses.length} harcama · ${members.where((m) => m['former'] != true).length} ev arkadaşı', style: const TextStyle(color: Color(0xFFE8D6C4))),
            const SizedBox(height: 16),
            ClipRRect(borderRadius: BorderRadius.circular(20), child: LinearProgressIndicator(value: progress, minHeight: 7, backgroundColor: Colors.white24, color: orange)),
            const SizedBox(height: 6),
            Text('Aylık bütçe ${_money(budget)}', style: const TextStyle(color: Color(0xFFE8D6C4), fontSize: 12)),
            const SizedBox(height: 15),
            const Divider(color: Color(0xFF6E5444)),
            Row(children: [const Icon(Icons.home_outlined, color: orange, size: 18), const SizedBox(width: 8), Expanded(child: Text('${house['name'] ?? 'Evimiz'} · ${members.length} kişi geçmiş kayıtlarda', style: const TextStyle(color: cream)))])
          ]),
        ),
        const SizedBox(height: 14),
        Card(child: Padding(padding: const EdgeInsets.all(18), child: Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [const Text('Senin bakiyen', style: TextStyle(color: muted)), const SizedBox(height: 7), Text(_money(mine.abs()), style: const TextStyle(fontSize: 25, fontWeight: FontWeight.w800)), Text(mine > 0 ? 'Evden alacağın var' : mine < 0 ? 'Ödemen gereken tutar' : 'Bu ay için hesaplar dengede', style: const TextStyle(color: muted))])),
          Icon(mine == 0 ? Icons.check_circle_outline : mine > 0 ? Icons.south_west_rounded : Icons.north_east_rounded, color: mine == 0 ? const Color(0xFF62805E) : orange, size: 30),
        ]))),
        const SizedBox(height: 22),
        _SectionHeading(title: 'Son harcamalar', action: 'Tümünü gör', onTap: onExpenses),
        const SizedBox(height: 10),
        if (expenses.isEmpty)
          _EmptyCard(title: 'Henüz harcama yok', text: 'Ortadaki + düğmesine dokunup ilk harcamayı ekleyebilirsin.', icon: Icons.receipt_long_outlined)
        else
          ...expenses.take(3).map((expense) => Padding(padding: const EdgeInsets.only(bottom: 8), child: ExpenseTile(expense: expense, members: members, onTap: () => onExpense(expense)))),
        const SizedBox(height: 16),
        _SectionHeading(title: 'Ev arkadaşların'),
        const SizedBox(height: 10),
        Card(child: Column(children: members.map((member) => ListTile(
          leading: CircleAvatar(backgroundColor: member['former'] == true ? const Color(0xFFE7DDCF) : const Color(0xFFF8E1C7), child: Text('${member['name']}'.isEmpty ? '?' : '${member['name']}'.substring(0, 1), style: const TextStyle(color: ink))),
          title: Text('${member['name']}'),
          subtitle: Text(member['former'] == true ? 'Geçmiş kayıtlar korunuyor' : '${member['id']}' == '${house['ownerId']}' ? 'Ev yöneticisi' : 'Ev arkadaşı'),
        )).toList())),
      ]),
    );
  }
}

class ExpensesScreen extends StatefulWidget {
  const ExpensesScreen({required this.workspace, required this.month, required this.onMonth, required this.onRefresh, required this.onExpense, super.key});
  final Map<String, dynamic> workspace;
  final String month;
  final ValueChanged<String> onMonth;
  final WorkspaceRefresh onRefresh;
  final ValueChanged<Map<String, dynamic>> onExpense;

  @override
  State<ExpensesScreen> createState() => _ExpensesScreenState();
}

class _ExpensesScreenState extends State<ExpensesScreen> {
  final _search = TextEditingController();
  String _category = 'all';
  @override
  void dispose() { _search.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    final members = _members(widget.workspace);
    const categoryOptions = <List<String>>[
      ['all', 'Tümü'], ['home', 'Kira'], ['market', 'Market'], ['bill', 'Faturalar'],
      ['food', 'Yeme içme'], ['internet', 'İnternet'], ['other', 'Diğer'],
    ];
    final expenses = _expensesFor(widget.workspace, widget.month).where((expense) {
      final matchesText = '${expense['name']}'.toLowerCase().contains(_search.text.trim().toLowerCase());
      final matchesCategory = _category == 'all' || '${expense['category']}' == _category;
      return matchesText && matchesCategory;
    }).toList();
    return RefreshIndicator(
      onRefresh: () => widget.onRefresh(silent: false),
      color: orange,
      child: ListView(padding: const EdgeInsets.fromLTRB(18, 10, 18, 100), children: [
        Text('Harcamalar', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontFamily: 'serif', fontWeight: FontWeight.w700)),
        const SizedBox(height: 14),
        MonthSelector(workspace: widget.workspace, month: widget.month, onChanged: widget.onMonth),
        const SizedBox(height: 12),
        TextField(controller: _search, onChanged: (_) => setState(() {}), decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Harcamalarda ara...')),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 6, children: categoryOptions.map((entry) {
          final selected = _category == entry[0];
          return ChoiceChip(
            label: Text(entry[1]),
            selected: selected,
            onSelected: (_) => setState(() => _category = entry[0]),
          );
        }).toList()),
        const SizedBox(height: 12),
        Text('${expenses.length} harcama · Toplam ${_money(expenses.fold<int>(0, (sum, item) => sum + _toInt(item['cents'])))}', style: const TextStyle(color: muted)),
        const SizedBox(height: 8),
        if (expenses.isEmpty)
          const _EmptyCard(title: 'Harcama bulunamadı', text: 'Aramanı veya kategori seçimini değiştirebilirsin.', icon: Icons.search_off_rounded)
        else
          ...expenses.map((expense) => Padding(padding: const EdgeInsets.only(bottom: 8), child: ExpenseTile(expense: expense, members: members, onTap: () => widget.onExpense(expense)))),
      ]),
    );
  }
}

class BalancesScreen extends StatelessWidget {
  const BalancesScreen({required this.workspace, required this.month, required this.onMonth, required this.onRefresh, required this.onPaid, super.key});
  final Map<String, dynamic> workspace;
  final String month;
  final ValueChanged<String> onMonth;
  final WorkspaceRefresh onRefresh;
  final ValueChanged<Map<String, dynamic>> onPaid;

  @override
  Widget build(BuildContext context) {
    final members = _members(workspace);
    final transfers = _transfersFor(workspace, month);
    final house = _asMap(workspace['household']);
    final meId = '${_asMap(workspace['me'])['id']}';
    final owner = '${house['ownerId']}' == meId;
    final totals = _totalsFor(workspace, month);
    return RefreshIndicator(
      onRefresh: () => onRefresh(silent: false),
      color: orange,
      child: ListView(padding: const EdgeInsets.fromLTRB(18, 10, 18, 100), children: [
        Text('Kim kime ödeyecek?', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontFamily: 'serif', fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        const Text('Harcamalarımız ve aramızdaki hesap tek bir yerde.', style: TextStyle(color: muted)),
        const SizedBox(height: 14),
        MonthSelector(workspace: workspace, month: month, onChanged: onMonth),
        const SizedBox(height: 14),
        if (transfers.isEmpty)
          const _EmptyCard(title: 'Hesaplar tamam.', text: 'Bu ay için açık ödeme bulunmuyor.', icon: Icons.check_circle_outline)
        else
          ...transfers.map((transfer) {
            final from = _memberById(members, transfer['from']);
            final to = _memberById(members, transfer['to']);
            final isFormer = from?['former'] == true || to?['former'] == true;
            final canRecord = !isFormer && (owner || '${transfer['from']}' == meId);
            return Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [Expanded(child: Text('${_memberName(members, transfer['from'])} → ${_memberName(members, transfer['to'])}', style: const TextStyle(fontWeight: FontWeight.w700))), Text(_money(_toInt(transfer['cents'])), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))]),
                  const SizedBox(height: 10),
                  if (canRecord)
                    Align(alignment: Alignment.centerRight, child: OutlinedButton.icon(onPressed: () => onPaid(transfer), icon: const Icon(Icons.check_rounded), label: const Text('Ödendi olarak kaydet')))
                  else if (isFormer)
                    const Text('Geçmiş ev arkadaşının eski hesabı korunuyor.', style: TextStyle(color: muted))
                  else
                    const Text('Ödeme kaydını borçlu kişi veya ev yöneticisi ekleyebilir.', style: TextStyle(color: muted)),
                ]),
              ),
            );
          }),
        const SizedBox(height: 12),
        Text('Kim ne harcadı?', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontFamily: 'serif', fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Text('${_monthLabel(month)} · Her kişinin ödediği harcamalar.', style: const TextStyle(color: muted)),
        const SizedBox(height: 10),
        ...members.map((member) {
          final sum = totals['${member['id']}'] ?? {'paid': 0, 'share': 0, 'net': 0};
          return Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [CircleAvatar(backgroundColor: const Color(0xFFF8E1C7), child: Text('${member['name']}'.substring(0, 1), style: const TextStyle(color: ink))), const SizedBox(width: 12), Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('${member['name']}', style: const TextStyle(fontWeight: FontWeight.w700)), Text(member['former'] == true ? 'Geçmiş ev arkadaşı' : '${member['id']}' == '${house['ownerId']}' ? 'Ev yöneticisi' : 'Ev arkadaşı', style: const TextStyle(color: muted, fontSize: 13))]))]),
                const SizedBox(height: 16),
                Row(children: [Expanded(child: _AmountLabel(label: 'Ödediği', amount: _toInt(sum['paid']))), Expanded(child: _AmountLabel(label: 'Payına düşen', amount: _toInt(sum['share']), alignEnd: true))]),
                const Divider(height: 24),
                Row(children: [Expanded(child: Text('Bakiye', style: TextStyle(color: muted))), Text(_money(_toInt(sum['net']).abs()), style: const TextStyle(fontWeight: FontWeight.w800)), const SizedBox(width: 8), Text(_toInt(sum['net']) > 0 ? 'Alacaklı' : _toInt(sum['net']) < 0 ? 'Borçlu' : 'Dengede', style: const TextStyle(color: muted))]),
              ]),
            ),
          );
        }),
      ]),
    );
  }
}

class _AmountLabel extends StatelessWidget {
  const _AmountLabel({required this.label, required this.amount, this.alignEnd = false});
  final String label;
  final int amount;
  final bool alignEnd;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start, children: [Text(label, style: const TextStyle(color: muted)), const SizedBox(height: 3), Text(_money(amount), style: const TextStyle(fontWeight: FontWeight.w700))]);
}

class ProfileScreen extends StatelessWidget {
  const ProfileScreen({required this.workspace, required this.dark, required this.onTheme, required this.onName, required this.onEmail, required this.onHouse, required this.onInvite, required this.onLogout, required this.onDelete, super.key});
  final Map<String, dynamic> workspace;
  final bool dark;
  final ValueChanged<bool> onTheme;
  final VoidCallback onName;
  final VoidCallback onEmail;
  final VoidCallback onHouse;
  final VoidCallback onInvite;
  final VoidCallback onLogout;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final me = _asMap(workspace['me']);
    final house = _asMap(workspace['household']);
    final isOwner = '${house['ownerId']}' == '${me['id']}';
    final email = Supabase.instance.client.auth.currentUser?.email ?? '${me['email'] ?? ''}';
    return ListView(padding: const EdgeInsets.fromLTRB(18, 12, 18, 32), children: [
      Text('Profilim', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontFamily: 'serif', fontWeight: FontWeight.w700)),
      const SizedBox(height: 14),
      Card(child: Padding(padding: const EdgeInsets.all(18), child: Row(children: [CircleAvatar(radius: 28, backgroundColor: orange, child: Text('${me['name']}'.isEmpty ? '?' : '${me['name']}'.substring(0, 1), style: const TextStyle(color: ink, fontSize: 22, fontWeight: FontWeight.w700))), const SizedBox(width: 14), Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('${me['name'] ?? 'HomeLedger kullanıcısı'}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)), Text(email, style: const TextStyle(color: muted))]))]))),
      const SizedBox(height: 12),
      Card(child: Column(children: [
        ListTile(leading: const Icon(Icons.badge_outlined), title: const Text('Ad soyad'), subtitle: Text('${me['name'] ?? ''}'), trailing: const Icon(Icons.edit_outlined), onTap: onName),
        const Divider(height: 1, indent: 16, endIndent: 16),
        ListTile(leading: const Icon(Icons.mail_outline_rounded), title: const Text('E-posta adresi'), subtitle: Text(email), trailing: const Icon(Icons.edit_outlined), onTap: onEmail),
      ])),
      const SizedBox(height: 12),
      Card(child: Column(children: [
        ListTile(leading: const Icon(Icons.home_outlined), title: Text('${house['name'] ?? 'Evimiz'}'), subtitle: Text(isOwner ? 'Ev yöneticisi' : 'Ev arkadaşı'), trailing: isOwner ? const Icon(Icons.edit_outlined) : null, onTap: isOwner ? onHouse : null),
        if (isOwner) const Divider(height: 1, indent: 16, endIndent: 16),
        if (isOwner) ListTile(leading: const Icon(Icons.person_add_alt_1_rounded), title: const Text('Ev arkadaşını davet et'), subtitle: const Text('Yeni bir katılım kodu oluştur'), trailing: const Icon(Icons.chevron_right_rounded), onTap: onInvite),
      ])),
      const SizedBox(height: 12),
      Card(child: Column(children: [
        SwitchListTile(value: dark, onChanged: onTheme, secondary: Icon(dark ? Icons.dark_mode_outlined : Icons.light_mode_outlined), title: const Text('Koyu tema'), subtitle: const Text('Görünümü bu cihazda değiştir')),
      ])),
      const SizedBox(height: 14),
      OutlinedButton.icon(onPressed: onLogout, icon: const Icon(Icons.logout_rounded), label: const Text('Çıkış yap')),
      const SizedBox(height: 6),
      TextButton.icon(onPressed: onDelete, icon: const Icon(Icons.delete_outline_rounded, color: Color(0xFFAA3A2A)), label: const Text('Hesabımı sil', style: TextStyle(color: Color(0xFFAA3A2A)))),
    ]);
  }
}

class ExpenseTile extends StatelessWidget {
  const ExpenseTile({required this.expense, required this.members, required this.onTap, super.key});
  final Map<String, dynamic> expense;
  final List<Map<String, dynamic>> members;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Card(
        child: ListTile(
          onTap: onTap,
          leading: CircleAvatar(backgroundColor: const Color(0xFFF7E7D4), foregroundColor: ink, child: Icon(switch ('${expense['category']}') {
            'home' => Icons.home_outlined,
            'market' => Icons.shopping_basket_outlined,
            'bill' => Icons.bolt_outlined,
            'food' => Icons.restaurant_outlined,
            'internet' => Icons.wifi_rounded,
            _ => Icons.spa_outlined,
          })),
          title: Text('${expense['name'] ?? 'Harcama'}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text('${_dateLabel(expense['date'])} · ${_memberName(members, expense['payer'])}', maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: Text(_money(_toInt(expense['cents'])), style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
      );
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading({required this.title, this.action, this.onTap});
  final String title;
  final String? action;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => Row(children: [Expanded(child: Text(title, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontFamily: 'serif', fontWeight: FontWeight.w700))), if (action != null) TextButton(onPressed: onTap, child: Text(action!))]);
}

class _Pill extends StatelessWidget {
  const _Pill({required this.text});
  final String text;
  @override
  Widget build(BuildContext context) => Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6), decoration: BoxDecoration(color: const Color(0xFF614534), borderRadius: BorderRadius.circular(30)), child: Text(text, style: const TextStyle(color: cream, fontSize: 12)));
}

class _EmptyCard extends StatelessWidget {
  const _EmptyCard({required this.title, required this.text, required this.icon});
  final String title;
  final String text;
  final IconData icon;
  @override
  Widget build(BuildContext context) => Card(child: Padding(padding: const EdgeInsets.all(22), child: Column(children: [Icon(icon, color: orange, size: 34), const SizedBox(height: 8), Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 17)), const SizedBox(height: 4), Text(text, textAlign: TextAlign.center, style: const TextStyle(color: muted))])));
}

class ExpenseDraft {
  const ExpenseDraft({this.id, required this.name, required this.cents, required this.category, required this.payerId, required this.participantIds, required this.date, this.receipt});
  final int? id;
  final String name;
  final int cents;
  final String category;
  final int payerId;
  final List<int> participantIds;
  final DateTime date;
  final XFile? receipt;
}

Future<void> _deleteTemporaryReceipt(XFile? receipt) async {
  if (receipt == null || !Platform.isAndroid) return;
  final temporaryDirectory = Directory.systemTemp.absolute.path;
  final file = File(receipt.path).absolute;
  if (!file.path.startsWith('$temporaryDirectory${Platform.pathSeparator}')) {
    return;
  }
  try {
    if (await file.exists()) await file.delete();
  } catch (_) {
    // Cleanup must not turn a successful expense save into a failure.
  }
}

class ExpenseEditor extends StatefulWidget {
  const ExpenseEditor({required this.members, required this.currentUserId, this.expense, super.key});
  final List<Map<String, dynamic>> members;
  final int currentUserId;
  final Map<String, dynamic>? expense;

  @override
  State<ExpenseEditor> createState() => _ExpenseEditorState();
}

class _ExpenseEditorState extends State<ExpenseEditor> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _amount = TextEditingController();
  final _picker = ImagePicker();
  String _category = 'market';
  int? _payerId;
  late DateTime _date;
  late Set<int> _participants;
  XFile? _receipt;
  bool _receiptHandedOff = false;
  bool get _editing => widget.expense != null;

  @override
  void initState() {
    super.initState();
    final expense = widget.expense;
    final active = widget.members.where((m) => m['former'] != true).map((m) => _toInt(m['id'])).toSet();
    _name.text = '${expense?['name'] ?? ''}';
    _amount.text = expense == null ? '' : (_toInt(expense['cents']) / 100).toStringAsFixed(2).replaceAll('.', ',');
    _category = '${expense?['category'] ?? 'market'}';
    _payerId = expense == null ? widget.currentUserId : _toInt(expense['payer']);
    _date = DateTime.tryParse('${expense?['date'] ?? ''}') ?? DateTime.now();
    final oldSplit = _asList(expense?['split']).map(_toInt).toSet();
    _participants = oldSplit.isNotEmpty ? oldSplit : active;
  }

  @override
  void dispose() {
    if (!_receiptHandedOff) unawaited(_deleteTemporaryReceipt(_receipt));
    _name.dispose();
    _amount.dispose();
    super.dispose();
  }

  Future<void> _chooseReceipt() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (context) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(leading: const Icon(Icons.camera_alt_outlined), title: const Text('Kamerayla çek'), onTap: () => Navigator.pop(context, ImageSource.camera)),
        ListTile(leading: const Icon(Icons.photo_library_outlined), title: const Text('Galeriden seç'), onTap: () => Navigator.pop(context, ImageSource.gallery)),
      ])),
    );
    if (source == null) return;
    XFile? image;
    try {
      image = await _picker.pickImage(source: source, imageQuality: 72, maxWidth: 1500, maxHeight: 1500);
      if (image == null) return;
      final pickedImage = image;
      final bytes = await pickedImage.length();
      if (bytes > 1024 * 1024) {
        await _deleteTemporaryReceipt(pickedImage);
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Fotoğraf 1 MB sınırını geçti. Daha küçük bir fotoğraf seç.')));
        return;
      }
      if (!mounted) {
        await _deleteTemporaryReceipt(pickedImage);
        return;
      }
      final previousReceipt = _receipt;
      setState(() => _receipt = pickedImage);
      await _deleteTemporaryReceipt(previousReceipt);
    } catch (_) {
      await _deleteTemporaryReceipt(image);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Fotoğraf seçilemedi. Galeri iznini kontrol et.')));
    }
  }

  Future<void> _chooseDate() async {
    final today = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(today.year - 10),
      lastDate: DateTime(today.year + 1, 12, 31),
    );
    if (date != null) setState(() => _date = date);
  }

  void _save() {
    if (!_formKey.currentState!.validate()) return;
    final cents = _parseCents(_amount.text);
    if (cents <= 0 || _payerId == null || _participants.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Tutarı, ödeyeni ve paylaşacak kişileri seç.')));
      return;
    }
    final draft = ExpenseDraft(
      id: _editing ? _toInt(widget.expense!['id']) : null,
      name: _name.text.trim(),
      cents: cents,
      category: _category,
      payerId: _payerId!,
      participantIds: _participants.toList()..sort(),
      date: _date,
      receipt: _receipt,
    );
    _receiptHandedOff = true;
    Navigator.pop(context, draft);
  }

  @override
  Widget build(BuildContext context) {
    final formerIds = widget.members.where((m) => m['former'] == true).map((m) => _toInt(m['id'])).toSet();
    final payerOptions = widget.members.where((m) => m['former'] != true || _toInt(m['id']) == _payerId).toList();
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text(_editing ? 'Harcamayı düzenle' : 'Harcama ekle'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextFormField(controller: _name, maxLength: 80, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(labelText: 'Harcama adı', hintText: 'Örn. Market alışverişi'), validator: (value) => value == null || value.trim().isEmpty ? 'Kısa bir açıklama yaz.' : null),
              const SizedBox(height: 12),
              TextFormField(controller: _amount, keyboardType: const TextInputType.numberWithOptions(decimal: true), inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9., ₺]'))], decoration: const InputDecoration(labelText: 'Tutar', hintText: '0,00 ₺'), validator: (value) => _parseCents(value ?? '') <= 0 ? 'Geçerli bir tutar gir.' : null),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _category,
                decoration: const InputDecoration(labelText: 'Kategori'),
                items: const [
                  DropdownMenuItem(value: 'home', child: Text('Kira')),
                  DropdownMenuItem(value: 'market', child: Text('Market')),
                  DropdownMenuItem(value: 'bill', child: Text('Faturalar')),
                  DropdownMenuItem(value: 'food', child: Text('Yeme içme')),
                  DropdownMenuItem(value: 'internet', child: Text('İnternet')),
                  DropdownMenuItem(value: 'other', child: Text('Diğer')),
                ],
                onChanged: (value) { if (value != null) setState(() => _category = value); },
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                initialValue: _payerId,
                decoration: const InputDecoration(labelText: 'Kim ödedi?'),
                items: payerOptions.map((member) => DropdownMenuItem(value: _toInt(member['id']), child: Text('${member['name']}'))).toList(),
                onChanged: (value) { if (value != null) setState(() => _payerId = value); },
              ),
              const SizedBox(height: 16),
              const Text('Kimler arasında eşit paylaşalım?', style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              ...widget.members.map((member) {
                final id = _toInt(member['id']);
                final former = formerIds.contains(id);
                final locked = former && _participants.contains(id);
                return CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: _participants.contains(id),
                  title: Text('${member['name']}'),
                  subtitle: former ? const Text('Geçmiş harcama payı korunuyor') : null,
                  activeColor: orange,
                  onChanged: locked ? null : (selected) => setState(() {
                    if (selected == true) {
                      _participants.add(id);
                    } else {
                      _participants.remove(id);
                    }
                  }),
                );
              }),
              OutlinedButton.icon(onPressed: _chooseDate, icon: const Icon(Icons.calendar_today_outlined), label: Text(_dateLabel(DateFormat('yyyy-MM-dd').format(_date)))),
              const SizedBox(height: 8),
              OutlinedButton.icon(onPressed: _chooseReceipt, icon: const Icon(Icons.add_a_photo_outlined), label: Text(_receipt == null ? (_editing && widget.expense?['hasReceipt'] == true ? 'Faturayı değiştir' : 'Fatura fotoğrafı ekle') : 'Fotoğraf seçildi')),
              if (_editing && widget.expense?['hasReceipt'] == true && _receipt == null)
                const Padding(padding: EdgeInsets.only(top: 6), child: Text('Mevcut fatura korunur. Yeni fotoğraf seçersen değiştirilir.', style: TextStyle(color: muted, fontSize: 12))),
            ]),
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Vazgeç')),
        FilledButton(onPressed: _save, child: Text(_editing ? 'Değişiklikleri kaydet' : 'Harcamayı kaydet')),
      ],
    );
  }
}
