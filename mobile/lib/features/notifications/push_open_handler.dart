import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/router/app_routes.dart';
import '../../core/config/supabase_config.dart';
import '../../core/services/push_notification_service.dart';
import '../auth/presentation/controllers/auth_controller.dart';
import 'notification_repository.dart';

class NotificationRouteObserver extends NavigatorObserver {
  String? current;
  final _open = <Route<dynamic>>[];

  /// Whether any screen was shown yet.
  bool get started => _open.isNotEmpty;

  /// Whether [name] is open, on top or under another screen.
  bool isOpen(String name) => _open.any((r) => r.settings.name == name);

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _open.add(route);
    current = route.settings.name;
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _open.remove(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _open.remove(route);
    current = previousRoute?.settings.name;
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    _open.remove(oldRoute);
    if (newRoute != null) _open.add(newRoute);
    current = newRoute?.settings.name;
  }
}

class PushOpenHandler extends ConsumerStatefulWidget {
  const PushOpenHandler({
    super.key,
    required this.navigatorKey,
    required this.observer,
    required this.child,
  });
  final GlobalKey<NavigatorState> navigatorKey;
  final NotificationRouteObserver observer;
  final Widget child;
  @override
  ConsumerState<PushOpenHandler> createState() => _PushOpenHandlerState();
}

class _PushOpenHandlerState extends ConsumerState<PushOpenHandler> {
  Timer? _timer, _expensesTimer;
  @override
  void initState() {
    super.initState();
    PushNotificationService.instance.opened.addListener(_schedule);
    PushNotificationService.instance.expensesOpened.addListener(
      _scheduleExpenses,
    );
    _schedule();
    _scheduleExpenses();
  }

  void _scheduleExpenses() {
    _expensesTimer?.cancel();
    if (PushNotificationService.instance.expensesOpened.value) {
      _expensesTimer = Timer(const Duration(milliseconds: 500), _openExpenses);
    }
  }

  /// The person's own expenses need no account and no connection, only the
  /// first screen after the splash. The app lock covers whatever is open.
  void _openExpenses() {
    if (!mounted) return;
    final navigator = widget.navigatorKey.currentState;
    if (navigator == null ||
        !widget.observer.started ||
        widget.observer.isOpen(AppRoutes.splash)) {
      _scheduleExpenses();
      return;
    }
    PushNotificationService.instance.expensesOpened.value = false;
    if (widget.observer.isOpen(AppRoutes.expenses)) return;
    navigator.pushNamed(AppRoutes.expenses);
  }

  void _schedule() {
    _timer?.cancel();
    if (PushNotificationService.instance.opened.value != null) {
      _timer = Timer(const Duration(milliseconds: 500), _drain);
    }
  }

  Future<void> _drain() async {
    if (!mounted || !SupabaseConfig.cloudReady) return;
    final push = PushNotificationService.instance;
    final data = push.opened.value;
    if (data == null) return;
    final auth = ref.read(authControllerProvider);
    if (auth.userId != null && auth.userId != data['user_id']) {
      push.opened.value = null;
      return;
    }
    final navigator = widget.navigatorKey.currentState;
    if (!auth.hasLocalAccess ||
        auth.userId == null ||
        navigator == null ||
        [
          null,
          AppRoutes.splash,
          AppRoutes.welcome,
          AppRoutes.login,
        ].contains(widget.observer.current)) {
      _schedule();
      return;
    }
    push.opened.value = null;
    try {
      await NotificationRepository().cachePush(auth.userId!, data);
    } catch (_) {
      /* The server copy can be loaded when connectivity returns. */
    }
    if (!mounted || ref.read(authControllerProvider).userId != auth.userId) {
      return;
    }
    navigator.pushNamed(
      AppRoutes.notifications,
      arguments: data['notification_id'],
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _expensesTimer?.cancel();
    PushNotificationService.instance.opened.removeListener(_schedule);
    PushNotificationService.instance.expensesOpened.removeListener(
      _scheduleExpenses,
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
