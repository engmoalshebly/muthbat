import 'package:muthbat/app/theme/app_scale.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/env.dart';
import '../../core/config/supabase_config.dart';
import '../../core/database/app_database.dart';
import '../../features/auth/presentation/controllers/auth_controller.dart';
import '../../features/merchant/data/models/business_customer_model.dart';
import '../../features/merchant/data/models/dispute_model.dart';
import 'app_routes.dart';
import 'back_to_notebook.dart';

/// Reactive UI gate. It supplements repository checks and server RLS.
class AuthRouteGuard extends ConsumerStatefulWidget {
  const AuthRouteGuard({
    super.key,
    required this.settings,
    required this.builder,
  });
  final RouteSettings settings;
  final WidgetBuilder builder;

  /// A business created offline carries a provisional `biz-` id until sync
  /// returns its server id. Only that one-way change can be the same business.
  @visibleForTesting
  static bool isProvisionalPromotion(String from, String to) =>
      from.startsWith('biz-') && !to.startsWith('biz-');

  /// Whether the guard knows [route]; any other route shows "unavailable".
  static bool isKnownRoute(String? route) =>
      _AuthRouteGuardState.publicRoutes.contains(route) ||
      _AuthRouteGuardState.accountRoutes.contains(route) ||
      _AuthRouteGuardState.businessRoutes.contains(route) ||
      {
        AppRoutes.recovery,
        AppRoutes.otp,
        AppRoutes.resetPassword,
      }.contains(route);

  @override
  ConsumerState<AuthRouteGuard> createState() => _AuthRouteGuardState();
}

class _AuthRouteGuardState extends ConsumerState<AuthRouteGuard> {
  String? _account;
  String? _business;
  bool _redirecting = false;
  bool _invalidated = false;
  String? _role;

  static const publicRoutes = {
    AppRoutes.splash,
    AppRoutes.welcome,
    AppRoutes.localLedger,
    AppRoutes.expenses,
    AppRoutes.workspaces,
    AppRoutes.login,
    AppRoutes.register,
    AppRoutes.appLockSettings,
  };
  static const businessRoutes = {
    AppRoutes.merchantHome,
    AppRoutes.customerLedger,
    AppRoutes.disputesList,
    AppRoutes.disputeDetail,
    AppRoutes.statementPreview,
    AppRoutes.merchantProfile,
    AppRoutes.currencySettings,
    AppRoutes.businessProfileEdit,
    AppRoutes.rejectedOperations,
    // These screens check the member's role themselves.
    AppRoutes.automationSettings,
    AppRoutes.advancedAccounting,
    AppRoutes.storeCash,
  };

  /// Store details: the owner, and an admin as the server allows.
  static const managerRoutes = {
    AppRoutes.currencySettings,
    AppRoutes.businessProfileEdit,
  };
  static const accountRoutes = {
    AppRoutes.notifications,
    AppRoutes.customerHome,
    AppRoutes.assistant,
    AppRoutes.businessSetup,
    AppRoutes.changePassword,
    '/account-screen',
  };

  bool _opened = false;

  /// A code or new-password screen was opened with a valid request.
  bool _verifying = false;
  bool _renewing = false;
  String? _promoting;

  /// Another id of the open store, confirmed by the device's id map.
  String? _sameStore;
  String? _notSameStore;
  String? _comparing;

  /// Whether [other] may be the open store under its other id: one of the two
  /// was given by this phone and the other by the server.
  bool _mayBeSameStore(String other) =>
      _notSameStore != other &&
      (AuthRouteGuard.isProvisionalPromotion(_business!, other) ||
          AuthRouteGuard.isProvisionalPromotion(other, _business!));

  void _compareStore(String other, String account) {
    if (_comparing == other) return;
    _comparing = other;
    final open = _business!;
    final otherIsLocal = AuthRouteGuard.isProvisionalPromotion(other, open);
    final db = AppDatabase.instance;
    void answer(bool same) {
      if (!mounted || _comparing != other) return;
      setState(() {
        _comparing = null;
        if (same) {
          _sameStore = other;
        } else {
          _notSameStore = other;
        }
      });
    }

    db
        .getServerId(otherIsLocal ? other : open)
        .then(
          (mapped) => answer(
            mapped == (otherIsLocal ? open : other) && db.accountId == account,
          ),
          onError: (Object _) => answer(false),
        );
  }

  void _confirmPromotion(String localId, String serverId, String account) {
    if (_promoting == serverId) return;
    _promoting = serverId;
    final db = AppDatabase.instance;
    db
        .getServerId(localId)
        .then(
          (mapped) {
            if (!mounted || _promoting != serverId) return;
            setState(() {
              _promoting = null;
              if (mapped == serverId && db.accountId == account) {
                _business = serverId;
                // What the screen was opened with still carries this one.
                _sameStore = localId;
              } else {
                _invalidated = true;
              }
            });
          },
          onError: (Object _) {
            if (!mounted || _promoting != serverId) return;
            setState(() {
              _promoting = null;
              _invalidated = true;
            });
          },
        );
  }

  Widget _blocked(String message, {bool login = false, bool setup = false}) =>
      BackToNotebook(
        child: Scaffold(
          appBar: AppBar(title: const Text('الوصول للحساب')),
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(AppSpace.xxl),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(message, textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: () => Navigator.pushNamedAndRemoveUntil(
                      context,
                      login
                          ? AppRoutes.login
                          : setup
                          ? AppRoutes.businessSetup
                          : AppRoutes.localLedger,
                      (_) => false,
                    ),
                    child: Text(
                      login
                          ? 'تسجيل الدخول'
                          : setup
                          ? 'إكمال النشاط'
                          : 'دفتر الجهاز',
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

  /// The screen itself, or a cover over it while the account reconnects. The
  /// covered screen stays mounted, so typed text is still there afterwards.
  Widget _screen({bool waiting = false}) {
    if (!waiting) _opened = true;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_opened)
          Offstage(
            key: const ValueKey('screen'),
            offstage: waiting,
            child: ExcludeFocus(
              excluding: waiting,
              child: widget.builder(context),
            ),
          ),
        if (waiting) KeyedSubtree(key: const ValueKey('wait'), child: _wait()),
      ],
    );
  }

  Widget _wait() => Scaffold(
    appBar: AppBar(title: const Text('استعادة الاتصال')),
    body: Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'ما زلت مسجّل الدخول. تحتاج هذه الشاشة إلى إنترنت لتحديث '
              'الاتصال بحسابك، وستعود تلقائيًا بعده.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _renewing ? null : _renew,
              child: Text(_renewing ? 'جارٍ الاتصال…' : 'إعادة المحاولة'),
            ),
          ],
        ),
      ),
    ),
  );

  Future<void> _renew() async {
    setState(() => _renewing = true);
    await ref.read(authControllerProvider.notifier).renewSession();
    if (mounted) setState(() => _renewing = false);
  }

  @override
  Widget build(BuildContext context) {
    final route = widget.settings.name;
    if (publicRoutes.contains(route)) return widget.builder(context);
    if (!AuthRouteGuard.isKnownRoute(route)) {
      return _blocked('المسار المطلوب غير متاح.');
    }
    if (!SupabaseConfig.cloudReady) {
      return _blocked('الحساب السحابي غير متاح. يمكنك فتح دفتر الجهاز.');
    }
    final auth = ref.watch(authControllerProvider);
    // Sign-in is offered only when no session is left to renew.
    bool canRenew() =>
        ref.read(authControllerProvider.notifier).canRenewSession;
    if (route == AppRoutes.recovery ||
        route == AppRoutes.otp ||
        route == AppRoutes.resetPassword) {
      if (!EnvConfig.phoneVerificationEnabled) {
        return _blocked(
          'التحقق واسترداد الحساب غير متاحين حاليًا.',
          login: true,
        );
      }
      // Checked once, on opening. The request's own steps (sending, refused,
      // done) change the state, and closing the screen on them would drop the
      // answer it is waiting for. The server checks the code either way.
      if (_verifying) return widget.builder(context);
      if ((route == AppRoutes.otp &&
              (auth.status != AuthStatus.otpSent ||
                  auth.challengeId == null ||
                  auth.pendingAction == null)) ||
          (route == AppRoutes.resetPassword &&
              (auth.pendingAction != AuthPendingAction.recovery ||
                  auth.recoveryOtpCode == null ||
                  auth.recoveryOtpCode!.isEmpty))) {
        return _blocked('ابدأ طلب التحقق أولًا.', login: true);
      }
      _verifying = true;
      return widget.builder(context);
    }
    if (auth.status == AuthStatus.initial ||
        auth.status == AuthStatus.loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (!auth.hasLocalAccess || auth.userId == null) {
      if (_account != null) _invalidated = true;
      return _blocked('سجّل الدخول لفتح حسابك.', login: true);
    }
    if (_invalidated) {
      return _blocked(
        'انتهى الوصول إلى هذه الشاشة. افتحها من حسابك مجددًا.',
        login: true,
      );
    }
    _account ??= auth.userId;
    if (_account != auth.userId) {
      _invalidated = true;
      return _blocked('تغير الحساب. افتح الشاشة من حسابك الحالي.', login: true);
    }
    if (route == AppRoutes.businessSetup) {
      if (auth.activeBusinessId != null && !auth.requiresBusinessSetup) {
        if (!_redirecting) {
          _redirecting = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              Navigator.pushReplacementNamed(context, AppRoutes.merchantHome);
            }
          });
        }
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      if (auth.status != AuthStatus.authenticated) {
        if (canRenew()) return _screen(waiting: true);
        return _blocked('سجّل الدخول لإكمال إعداد النشاط.', login: true);
      }
      if (!auth.businessAccessChecked ||
          auth.userType != 'merchant' ||
          !auth.requiresBusinessSetup ||
          auth.activeBusinessId != null) {
        return _blocked('إعداد نشاط جديد غير متاح من هذا المسار.');
      }
    }
    if (businessRoutes.contains(route)) {
      if (auth.requiresBusinessSetup) {
        return _blocked('أكمل إعداد نشاطك أولًا.', setup: true);
      }
      if (!auth.businessAccessChecked ||
          auth.activeBusinessId == null ||
          auth.businessRole == null) {
        // Not checked is not the same as refused: the lookup may have failed.
        if (!auth.businessAccessChecked && canRenew()) {
          return _screen(waiting: true);
        }
        if (_business != null) _invalidated = true;
        return _blocked(
          'تعذر تأكيد عضوية نشاط نشط. أعد الدخول لتحديث الوصول.',
          login: true,
        );
      }
      _business ??= auth.activeBusinessId;
      if (_business != auth.activeBusinessId) {
        final next = auth.activeBusinessId!;
        if (!AuthRouteGuard.isProvisionalPromotion(_business!, next)) {
          _invalidated = true;
          return _blocked('تغير النشاط. أعد فتح الشاشة.');
        }
        // The same business got its server id after sync. Keep the screen
        // while the device's id map confirms it; any mismatch closes it.
        _confirmPromotion(_business!, next, auth.userId!);
      }
      if (auth.businessRole != 'owner' &&
          auth.status != AuthStatus.authenticated) {
        if (canRenew()) return _screen(waiting: true);
        return _blocked('يلزم الدخول للتحقق من عضوية النشاط.', login: true);
      }
      _role ??= auth.businessRole;
      if (_role != auth.businessRole) {
        _invalidated = true;
        return _blocked(
          'تغير دورك في النشاط. أعد فتح الشاشة لتحديث الصلاحيات.',
        );
      }
      if (managerRoutes.contains(route) &&
          !const {'owner', 'admin'}.contains(auth.businessRole)) {
        return _blocked('هذه الشاشة متاحة لمالك النشاط ومديره فقط.');
      }
      final args = widget.settings.arguments;
      final customer = args is BusinessCustomerModel
          ? args
          : args is Map
          ? args['customer']
          : null;
      final store = customer is BusinessCustomerModel
          ? customer.businessId
          : args is DisputeModel
          ? args.businessId
          : null;
      if (store != null && store != _business && store != _sameStore) {
        if (_mayBeSameStore(store)) {
          _compareStore(store, auth.userId!);
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        return _blocked('هذه البيانات لا تخص النشاط المفتوح.');
      }
    }
    return _screen();
  }
}
