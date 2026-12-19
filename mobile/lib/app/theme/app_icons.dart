import 'package:flutter/material.dart';
import 'app_colors.dart';

/// نظام الأيقونات المالي المركزي الموحد لمنصة «مُثبَت | MUTHBAT»
/// يعتمد على أيقونات Material المدمجة لدعم التصفية التلقائية (tree-shaking).
class AppIcons {
  AppIcons._();

  static IconData transaction(String type) => switch (type) {
    'debt' => debt,
    'payment' => receivePayment,
    'discount' => discount,
    'reversal' => reversal,
    _ => receipt,
  };

  // ==================== 1. التنقل والأقسام الرئيسية ====================
  static const IconData home = Icons.home_rounded;
  static const IconData customers = Icons.people_alt_outlined;
  static const IconData singleCustomer = Icons.person_outline_rounded;
  static const IconData reports = Icons.bar_chart_rounded;
  static const IconData profile = Icons.manage_accounts_outlined;
  static const IconData settings = Icons.settings_outlined;
  static const IconData store = Icons.storefront_outlined;
  static const IconData team = Icons.groups_outlined;

  // ==================== 2. العمليات المالية والقيود ====================
  static const IconData wallet = Icons.account_balance_wallet_outlined;
  static const IconData balance = Icons.paid_outlined;
  static const IconData cash = Icons.payments_outlined;
  static const IconData creditCard = Icons.credit_card_rounded;

  /// دين جديد (حركة مدينة - أحمر)
  static const IconData debt = Icons.north_east_rounded;
  static const IconData addDebt = Icons.add_circle_outline_rounded;

  /// سداد وقبض (حركة دائنة - أخضر)
  static const IconData payment = Icons.south_west_rounded;
  static const IconData receivePayment = Icons.check_circle_outline_rounded;

  /// خصم تجاري
  static const IconData discount = Icons.percent_rounded;

  /// عكس قيد
  static const IconData reversal = Icons.replay_rounded;

  /// كشف حساب وسندات
  static const IconData statement = Icons.description_outlined;
  static const IconData receipt = Icons.receipt_long_outlined;
  static const IconData pdf = Icons.picture_as_pdf_outlined;
  static const IconData qrCode = Icons.qr_code_2_rounded;

  // ==================== 3. الأمان، الاعتراضات، والمزامنة ====================
  static const IconData shieldCheck = Icons.verified_user_outlined;
  static const IconData lock = Icons.lock_outline_rounded;
  static const IconData key = Icons.vpn_key_outlined;
  static const IconData dispute = Icons.report_gmailerrorred_rounded;
  static const IconData warning = Icons.warning_amber_rounded;
  static const IconData notifications = Icons.notifications_none_rounded;

  /// المزامنة والحفظ السحابي
  static const IconData sync = Icons.sync_rounded;
  static const IconData synced = Icons.cloud_done_outlined;
  static const IconData offline = Icons.cloud_off_rounded;
  static const IconData pendingUpload = Icons.cloud_upload_outlined;

  // ==================== 4. الأدوات والتواصل ====================
  static const IconData search = Icons.search_rounded;
  static const IconData filter = Icons.tune_rounded;
  static const IconData calendar = Icons.calendar_today_outlined;
  static const IconData share = Icons.share_outlined;
  static const IconData whatsapp = Icons.chat_bubble_outline_rounded;
  static const IconData phone = Icons.phone_outlined;
  static const IconData copy = Icons.content_copy_rounded;
  static const IconData check = Icons.check_rounded;
  static const IconData close = Icons.close_rounded;
  static const IconData info = Icons.info_outline_rounded;
  static const IconData help = Icons.help_outline_rounded;

  // ==================== 5. الأسهم والتوجيه (متوافقة مع RTL) ====================
  static const IconData chevronStart = Icons.chevron_left_rounded; // RTL back (mirrored: points right)
  static const IconData chevronEnd = Icons.chevron_right_rounded; // RTL forward (mirrored: points left)
  static const IconData chevronDown = Icons.keyboard_arrow_down_rounded;
  static const IconData chevronUp = Icons.keyboard_arrow_up_rounded;
  static const IconData arrowStart = Icons.arrow_forward_rounded;
  static const IconData arrowEnd = Icons.arrow_back_rounded;
}

/// ويدجت صندوق الأيقونة المالي بتصميم FinTech عصري مع خلفية ناعمة
class AppIconBox extends StatelessWidget {
  final IconData icon;
  final Color? color;
  final Color? backgroundColor;
  final double size;
  final double padding;
  final double borderRadius;
  final VoidCallback? onTap;

  const AppIconBox({
    super.key,
    required this.icon,
    this.color,
    this.backgroundColor,
    this.size = 20,
    this.padding = 10,
    this.borderRadius = 12,
    this.onTap,
  });

  /// نمط مالي: دين جديد (أحمر)
  factory AppIconBox.debt({
    double size = 20,
    double padding = 10,
    VoidCallback? onTap,
  }) {
    return AppIconBox(
      icon: AppIcons.debt,
      color: AppColors.debtRed,
      backgroundColor: AppColors.debtRed.withValues(alpha: 0.12),
      size: size,
      padding: padding,
      onTap: onTap,
    );
  }

  /// نمط مالي: سداد وقبض (أخضر)
  factory AppIconBox.payment({
    double size = 20,
    double padding = 10,
    VoidCallback? onTap,
  }) {
    return AppIconBox(
      icon: AppIcons.payment,
      color: AppColors.paymentGreen,
      backgroundColor: AppColors.paymentGreen.withValues(alpha: 0.12),
      size: size,
      padding: padding,
      onTap: onTap,
    );
  }

  /// نمط مالي: محفظة ورصيد (كحلي بترولي)
  factory AppIconBox.primary({
    required IconData icon,
    double size = 20,
    double padding = 10,
    VoidCallback? onTap,
  }) {
    return AppIconBox(
      icon: icon,
      color: AppColors.primary,
      backgroundColor: AppColors.primary.withValues(alpha: 0.10),
      size: size,
      padding: padding,
      onTap: onTap,
    );
  }

  /// نمط مالي: توثيق وذهب (ذهبي معتمد)
  factory AppIconBox.gold({
    required IconData icon,
    double size = 20,
    double padding = 10,
    VoidCallback? onTap,
  }) {
    return AppIconBox(
      icon: icon,
      color: AppColors.accentGoldDark,
      backgroundColor: AppColors.accentGold.withValues(alpha: 0.14),
      size: size,
      padding: padding,
      onTap: onTap,
    );
  }

  @override
  Widget build(BuildContext context) {
    final effectiveColor = color ?? AppColors.primary;
    final effectiveBg =
        backgroundColor ?? effectiveColor.withValues(alpha: 0.10);

    Widget box = Container(
      padding: EdgeInsets.all(padding),
      decoration: BoxDecoration(
        color: effectiveBg,
        borderRadius: BorderRadius.circular(borderRadius),
      ),
      child: Icon(icon, size: size, color: effectiveColor),
    );

    if (onTap != null) {
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(borderRadius),
        child: box,
      );
    }

    return box;
  }
}
