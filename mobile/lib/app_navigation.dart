import 'package:flutter/material.dart';

class AppNavigation {
  final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
  final GlobalKey<ScaffoldMessengerState> messengerKey =
      GlobalKey<ScaffoldMessengerState>();

  BuildContext? get routeContext =>
      navigatorKey.currentState?.overlay?.context;
}
