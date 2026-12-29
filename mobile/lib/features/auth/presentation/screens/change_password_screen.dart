import 'package:flutter/material.dart';

import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../../shared/widgets/offline_note.dart';
import '../../../../shared/widgets/top_notice.dart';
import '../../data/account_password_service.dart';
import '../validators/auth_validators.dart';
import '../widgets/auth_text_field.dart';

/// Changes the password of the signed-in account. The current password is
/// required and checked on the server; no recovery code is involved.
class ChangePasswordScreen extends StatefulWidget {
  const ChangePasswordScreen({super.key, this.service});

  final AccountPasswordService? service;

  @override
  State<ChangePasswordScreen> createState() => _ChangePasswordScreenState();
}

class _ChangePasswordScreenState extends State<ChangePasswordScreen> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _confirm = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _currentError, _nextError, _confirmError, _error;

  AccountPasswordService get _service =>
      widget.service ?? AccountPasswordService.instance;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final current = _current.text;
    final next = _next.text;
    setState(() {
      _error = null;
      _currentError = current.isEmpty ? 'أدخل كلمة المرور الحالية' : null;
      _nextError = AuthValidators.passwordError(next);
      if (_nextError == null && next == current) {
        _nextError = 'كلمة المرور الجديدة يجب أن تختلف عن الحالية';
      }
      _confirmError = _confirm.text != next
          ? 'كلمتا المرور غير متطابقتين'
          : null;
    });
    if (_currentError != null || _nextError != null || _confirmError != null) {
      return;
    }
    setState(() => _busy = true);
    final online = await requireInternet(context);
    if (!mounted) return;
    if (!online) {
      setState(() => _busy = false);
      return;
    }
    final result = await _service.change(
      currentPassword: current,
      newPassword: next,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (result == AccountPasswordResult.success) {
      TopNotice.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'تم تغيير كلمة المرور. سُجّل خروج الأجهزة الأخرى؛ هذا الجهاز يبقى متصلًا.',
          ),
          backgroundColor: AppColors.success,
        ),
      );
      Navigator.of(context).pop(true);
      return;
    }
    if (result == AccountPasswordResult.signInAgain) {
      TopNotice.of(context).showSnackBar(
        SnackBar(content: Text(AccountPasswordService.message(result))),
      );
      Navigator.of(context).pop(true);
      return;
    }
    if (result == AccountPasswordResult.offline) {
      showNeedsInternet(context);
      return;
    }
    setState(() {
      final message = AccountPasswordService.message(result);
      switch (result) {
        case AccountPasswordResult.wrongPassword:
          _currentError = message;
        case AccountPasswordResult.weakPassword:
        case AccountPasswordResult.samePassword:
          _nextError = message;
        default:
          _error = message;
      }
    });
  }

  Widget _eye() => IconButton(
    tooltip: _obscure ? 'إظهار' : 'إخفاء',
    icon: Icon(
      _obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
    ),
    onPressed: () => setState(() => _obscure = !_obscure),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.backgroundLight,
    appBar: AppBar(
      title: const Text('تغيير كلمة المرور'),
      backgroundColor: AppColors.backgroundLight,
      foregroundColor: AppColors.textPrimary,
      elevation: 0,
    ),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        children: [
          Text(
            'أدخل كلمة المرور الحالية ثم الجديدة. بعد التغيير يُسجَّل خروج حسابك من الأجهزة الأخرى.',
            style: AppTypography.bodySmall(color: AppColors.textSecondary),
          ),
          const SizedBox(height: 8),
          const OfflineNote('يحتاج إنترنت', padding: EdgeInsets.zero),
          const SizedBox(height: 20),
          AuthTextField(
            label: 'كلمة المرور الحالية',
            hintText: 'كلمة المرور الحالية',
            controller: _current,
            obscureText: _obscure,
            errorText: _currentError,
            suffixIcon: _eye(),
            textDirection: TextDirection.ltr,
          ),
          const SizedBox(height: 16),
          AuthTextField(
            label: 'كلمة المرور الجديدة',
            hintText: '8 أحرف أو أرقام على الأقل',
            controller: _next,
            obscureText: _obscure,
            errorText: _nextError,
            textDirection: TextDirection.ltr,
          ),
          const SizedBox(height: 16),
          AuthTextField(
            label: 'تأكيد كلمة المرور الجديدة',
            hintText: 'أعد كتابة كلمة المرور الجديدة',
            controller: _confirm,
            obscureText: _obscure,
            errorText: _confirmError,
            textDirection: TextDirection.ltr,
          ),
          if (_error != null) ...[
            const SizedBox(height: 16),
            Text(
              _error!,
              style: AppTypography.bodySmall(color: AppColors.error),
            ),
          ],
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _busy ? null : _submit,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
            child: _busy
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('حفظ كلمة المرور'),
          ),
        ],
      ),
    ),
  );
}
