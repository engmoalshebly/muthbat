import 'package:flutter/material.dart';

import 'app_routes.dart';

/// For a screen that is not a home page but can be the only one open, such as
/// sign-in after a sign-out. There the system back button opens the device
/// notebook, which needs no account, instead of closing the app. With a page
/// under it, back returns to that page as usual.
class BackToNotebook extends StatelessWidget {
  const BackToNotebook({super.key, this.busy = false, required this.child});

  /// Work that must not be left half way; back waits for it to end.
  final bool busy;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final alone = !(ModalRoute.of(context)?.canPop ?? true);
    return PopScope(
      canPop: !alone,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || busy || !context.mounted) return;
        Navigator.pushReplacementNamed(context, AppRoutes.localLedger);
      },
      child: child,
    );
  }
}
