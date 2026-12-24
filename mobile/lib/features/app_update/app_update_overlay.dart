import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../app/router/session_navigation_frame.dart';
import '../../app/theme/app_colors.dart';
import '../../core/config/supabase_config.dart';
import '../../core/services/app_build_info.dart';
import '../../core/services/app_version_gate.dart';
import 'required_update_page.dart';

/// Wraps the app (inside `MaterialApp.builder`, under the app lock) and
/// shows what [AppVersionGate] decides: a full page when this build must
/// update, or a one-line notice when a newer build exists.
///
/// It also asks the gate to read the policy at start-up, when the app comes
/// back to the screen and when a session appears; the gate itself decides
/// whether a read is due.
class AppUpdateOverlay extends StatefulWidget {
  const AppUpdateOverlay({
    super.key,
    required this.child,
    this.gate,
    this.openLink = openUpdateLink,
  });

  final Widget child;

  /// Test seam; the app-wide gate by default.
  final AppVersionGate? gate;

  final Future<bool> Function(Uri link) openLink;

  @override
  State<AppUpdateOverlay> createState() => _AppUpdateOverlayState();
}

class _AppUpdateOverlayState extends State<AppUpdateOverlay>
    with WidgetsBindingObserver {
  StreamSubscription<AuthState>? _sessions;

  AppVersionGate get _gate => widget.gate ?? AppVersionGate.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (SupabaseConfig.cloudReady) {
      // The saved session is restored after the first frame, and a sign-in
      // can follow much later; both are a first chance to ask.
      _sessions = Supabase.instance.client.auth.onAuthStateChange.listen((
        state,
      ) {
        if (state.session != null) _check();
      }, onError: (Object _) {});
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  void _check() => unawaited(_gate.refresh());

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sessions?.cancel();
    super.dispose();
  }

  Future<void> _openFromNotice(Uri link) async {
    // The notice stays when nothing could open the link, to try again.
    if (await widget.openLink(link)) await _gate.dismissUpdateNotice();
  }

  String? get _installedVersion {
    final build = _gate.currentBuild;
    if (build <= 0) return null;
    final name = AppBuildInfo.current.versionName;
    return name.isEmpty ? '$build' : '$name ($build)';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _gate,
    builder: (context, _) {
      final gate = _gate;
      final required = gate.showRequiredPage;
      final notice = !required && gate.showUpdateNotice;
      final link = gate.policy?.updateUri;
      return Stack(
        children: [
          // The app keeps its place in the tree whatever is shown over it.
          ExcludeSemantics(
            excluding: required,
            child: SessionNavigationFrame(
              showBanner: notice,
              banner: UpdateAvailableNotice(
                onUpdate: link == null ? null : () => _openFromNotice(link),
                onDismiss: gate.dismissUpdateNotice,
              ),
              // The notice already keeps clear of the status bar.
              child: MediaQuery.removePadding(
                context: context,
                removeTop: notice,
                child: widget.child,
              ),
            ),
          ),
          if (required)
            Positioned.fill(
              // Like the lock screen: a sibling of the app Navigator that
              // must never inherit its HeroControllerScope.
              child: HeroControllerScope.none(
                child: Navigator(
                  onGenerateRoute: (_) => MaterialPageRoute<void>(
                    builder: (_) => ListenableBuilder(
                      listenable: gate,
                      builder: (_, _) => RequiredUpdatePage(
                        message: gate.policy?.message,
                        updateLink: gate.policy?.updateUri,
                        installedVersion: _installedVersion,
                        onContinue: gate.continueWithoutSync,
                        openLink: widget.openLink,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}

/// One line above the app: a newer build exists. Closing it, or opening the
/// download, is remembered for that build.
class UpdateAvailableNotice extends StatelessWidget {
  const UpdateAvailableNotice({
    super.key,
    required this.onUpdate,
    required this.onDismiss,
  });

  /// Null when there is no link to open.
  final VoidCallback? onUpdate;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    // Dark status-bar icons over the light strip.
    value: SystemUiOverlayStyle.dark.copyWith(
      statusBarColor: AppColors.transparent,
    ),
    child: Material(
      color: Theme.of(context).colorScheme.secondaryContainer,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 12),
          child: Row(
            children: [
              const Expanded(child: Text('يتوفر إصدار أحدث من مُثبَت')),
              if (onUpdate != null)
                TextButton(onPressed: onUpdate, child: const Text('تحديث')),
              // No tooltip: nothing above the app's Navigator can show one.
              IconButton(
                onPressed: onDismiss,
                icon: const Icon(Icons.close_rounded, semanticLabel: 'إغلاق'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
