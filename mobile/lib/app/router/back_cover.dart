import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// A page shown over the whole app, beside its Navigator: the lock screen and
/// the required-update page. While one is up, [BackCoverGuard] gives it the
/// system back button.
class BackCover extends StatefulWidget {
  const BackCover({super.key, required this.level, required this.builder});

  /// The cover with the highest level is the one the person sees.
  final int level;
  final WidgetBuilder builder;

  static const requiredUpdate = 0;
  static const appLock = 1;

  static final _shown = <_BackCoverState>[];

  @override
  State<BackCover> createState() => _BackCoverState();
}

class _BackCoverState extends State<BackCover> {
  final _navigator = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    BackCover._shown.add(this);
  }

  @override
  void dispose() {
    BackCover._shown.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HeroControllerScope.none(
    // This sibling of the app Navigator must never inherit its
    // HeroControllerScope from MaterialApp.
    child: Navigator(
      key: _navigator,
      onGenerateRoute: (_) => MaterialPageRoute<void>(builder: widget.builder),
    ),
  );
}

/// Wraps [MaterialApp]. The system back button always goes to the app's own
/// Navigator, so a [PopScope] in a cover beside it is never asked, and back
/// closed the page hidden under the lock. Being above MaterialApp, this hears
/// the button first.
class BackCoverGuard extends StatefulWidget {
  const BackCoverGuard({
    super.key,
    required this.navigatorKey,
    required this.child,
  });

  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  @override
  State<BackCoverGuard> createState() => _BackCoverGuardState();
}

class _BackCoverGuardState extends State<BackCoverGuard>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Future<bool> didPopRoute() async {
    final shown = BackCover._shown;
    if (shown.isEmpty) return false;
    final top = shown.reduce((a, b) => b.widget.level > a.widget.level ? b : a);
    // Closes a dialog of the cover; the cover itself refuses.
    await top._navigator.currentState?.maybePop();
    return true;
  }

  /// Android's back swipe asks each page directly, after this. The hidden
  /// page refuses while it is asked, and the swipe then ends in [didPopRoute].
  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (BackCover._shown.isEmpty) return false;
    Route<dynamic>? hidden;
    widget.navigatorKey.currentState?.popUntil((route) {
      hidden = route;
      return true;
    });
    final page = hidden;
    if (page is ModalRoute<dynamic> && !page.isFirst) {
      final refusal = _Refusal();
      page.registerPopEntry(refusal);
      scheduleMicrotask(() {
        page.unregisterPopEntry(refusal);
        refusal.canPopNotifier.dispose();
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _Refusal extends PopEntry<Object?> {
  @override
  final ValueNotifier<bool> canPopNotifier = ValueNotifier(false);

  @override
  void onPopInvokedWithResult(bool didPop, Object? result) {}
}
