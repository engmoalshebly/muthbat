import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_scale.dart';
import '../../../../core/database/app_database.dart';
import '../../../../core/config/legal_support_config.dart';
import '../../../../core/config/supabase_config.dart';
import '../../../../core/services/file_export_service.dart';
import '../../../../core/security/cloud_session.dart';
import 'package:muthbat/shared/widgets/top_notice.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_icons.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../../shared/widgets/brand_logo.dart';
import '../../../../shared/widgets/custom_button.dart';
import '../../../../core/finance/currency_info.dart';
import '../../data/models/business_customer_model.dart';
import '../../data/models/ledger_entry_item_model.dart';
import '../../data/models/statement_model.dart';
import '../../data/local_statement_pdf.dart';
import '../../data/statement_period.dart';

class StatementPreviewScreen extends StatelessWidget {
  final StatementModel statement;
  final BusinessCustomerModel customer;

  const StatementPreviewScreen({
    super.key,
    required this.statement,
    required this.customer,
  });

  String get _pdfFileName {
    final safeCustomer = customer.localDisplayName.trim().replaceAll(
      RegExp(r'[^\u0600-\u06FFa-zA-Z0-9_-]+'),
      '_',
    );
    final currencyLabel = statement.combinedStatements.length > 1
        ? statement.combinedStatements
              .map((item) => item.currencyCode)
              .join('_')
        : statement.currencyCode;
    return 'كشف_حساب_${safeCustomer}_$currencyLabel';
  }

  Future<Uint8List> _downloadPdfBytes() async {
    if (statement.id.startsWith('statement-local-')) {
      String? businessName;
      try {
        businessName = await AppDatabase.instance.getBusinessNameForCustomer(
          customer.id,
        );
      } catch (_) {
        businessName = null;
      }
      final statementsToLoad = statement.combinedStatements.isEmpty
          ? [statement]
          : statement.combinedStatements;
      final entryIds = <String>[
        for (final s in statementsToLoad)
          for (final e in s.localEntries)
            if (e['id'] != null) e['id'].toString(),
      ];
      final rawItems = await AppDatabase.instance.getLedgerEntryItemsForEntries(
        entryIds,
      );
      final itemsByEntryId = {
        for (final kv in rawItems.entries)
          kv.key: kv.value.map(LedgerEntryItemModel.fromMap).toList(),
      };
      return localStatementPdf(
        statement,
        customer.localDisplayName,
        businessName: businessName,
        itemsByEntryId: itemsByEntryId,
      );
    }
    requireCloudSession(
      Supabase.instance.client,
      AppDatabase.instance.accountId,
    );
    var url = statement.downloadUrl;
    if (statement.combinedStatements.length > 1) {
      final response = await Supabase.instance.client.functions.invoke(
        'combine-statements',
        body: {
          'statementIds': statement.combinedStatements
              .map((item) => item.id)
              .toList(),
        },
      );
      final data = response.data;
      if (data is! Map || data['signedUrl'] is! String) {
        throw const FormatException('invalid_combined_statement_url');
      }
      final signedUri = Uri.parse(data['signedUrl'] as String);
      final apiUri = Uri.parse(SupabaseConfig.effectiveUrl);
      url = signedUri
          .replace(
            scheme: apiUri.scheme,
            host: apiUri.host,
            port: apiUri.hasPort ? apiUri.port : null,
          )
          .toString();
    } else if (statement.pdfObjectPath != null) {
      url = await Supabase.instance.client.storage
          .from('statements')
          .createSignedUrl(statement.pdfObjectPath!, 300)
          .timeout(const Duration(seconds: 15));
    }
    if (url == null || url.isEmpty) {
      throw StateError('pdf_not_ready');
    }
    final response = await http
        .get(Uri.parse(url))
        .timeout(const Duration(seconds: 45));
    if (response.statusCode != 200) {
      throw HttpException('HTTP ${response.statusCode}');
    }
    final bytes = response.bodyBytes;
    if (bytes.length < 5 || String.fromCharCodes(bytes.take(5)) != '%PDF-') {
      throw const FormatException('invalid_pdf');
    }
    return bytes;
  }

  void _showWorking(BuildContext context, String message) {
    TopNotice.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: AppColors.white,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(child: Text(message)),
            ],
          ),
          duration: const Duration(minutes: 1),
        ),
      );
  }

  void _showPdfError(BuildContext context, Object error) {
    if (!context.mounted) return;
    TopNotice.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('تعذر تجهيز الملف. تحقق من الاتصال وحاول مجددًا.'),
          backgroundColor: AppColors.error,
        ),
      );
  }

  Future<void> _sharePdf(BuildContext context) async {
    _showWorking(context, 'جارٍ تجهيز الملف…');
    try {
      final bytes = await _downloadPdfBytes();
      final tempDir = await getTemporaryDirectory();
      final file = File(
        '${tempDir.path}${Platform.pathSeparator}$_pdfFileName.pdf',
      );
      await file.writeAsBytes(bytes, flush: true);
      if (!context.mounted) return;
      TopNotice.of(context).hideCurrentSnackBar();
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'application/pdf')],
          fileNameOverrides: ['$_pdfFileName.pdf'],
          title: 'مشاركة كشف الحساب',
          text: 'كشف حساب العميل ${customer.localDisplayName}',
          sharePositionOrigin:
              (context.findRenderObject() as RenderBox?) == null
              ? null
              : (context.findRenderObject() as RenderBox).localToGlobal(
                      Offset.zero,
                    ) &
                    (context.findRenderObject() as RenderBox).size,
        ),
      );
    } catch (error) {
      if (!context.mounted) return;
      _showPdfError(context, error);
    }
  }

  Future<void> _savePdf(BuildContext context) async {
    _showWorking(context, 'جارٍ تنزيل الكشف…');
    try {
      final bytes = await _downloadPdfBytes();
      if (!context.mounted) return;
      TopNotice.of(context).hideCurrentSnackBar();
      final saved = await FileExportService.saveToDevice(
        bytes: bytes,
        fileName: '$_pdfFileName.pdf',
        mimeType: 'application/pdf',
      );
      if (saved == null || !context.mounted) return;
      TopNotice.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('تم حفظ الكشف: $saved'),
            backgroundColor: AppColors.success,
          ),
        );
    } catch (error) {
      _showPdfError(context, error);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (statement.combinedStatements.length > 1) {
      return _buildCombinedPreview(context);
    }
    final isLocalPending = statement.downloadUrl == null;
    final currencyFormatter = NumberFormat('#,##0.##');
    final currencySymbol = CurrencyCatalog.forCode(
      statement.currencyCode,
    ).symbol;
    final dateFormat = DateFormat('yyyy/MM/dd');
    final from = dateFormat.format(
      StatementPeriod.firstDayOf(statement.periodFrom),
    );
    final to = dateFormat.format(StatementPeriod.lastDayOf(statement.periodTo));

    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(
        elevation: 0,
        title: Text(
          isLocalPending ? 'كشف حساب محلي' : 'كشف حساب موثق',
          style: AppTypography.titleMedium(),
        ),
        actions: [
          if (!isLocalPending)
            IconButton(
              tooltip: 'نسخ رمز التحقق',
              icon: const Icon(AppIcons.copy, color: AppColors.primary),
              onPressed: () {
                Clipboard.setData(
                  ClipboardData(text: statement.verificationCode),
                );
                TopNotice.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      'تم نسخ رمز التحقق: ${statement.verificationCode}',
                    ),
                    backgroundColor: AppColors.primaryDark,
                    behavior: SnackBarBehavior.floating,
                  ),
                );
              },
            ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpace.xl),
        child: Column(
          children: [
            // بطاقة شهادة كشف الحساب الرسمية
            Container(
              decoration: BoxDecoration(
                color: AppColors.white,
                borderRadius: BorderRadius.circular(AppDecorations.radiusLarge),
                border: Border.all(
                  color: AppColors.accentGold.withValues(alpha: 0.5),
                  width: 1.5,
                ),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.accentGold.withValues(alpha: 0.1),
                    blurRadius: 20,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: Column(
                children: [
                  // ترويسة الشهادة الذهبية
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 16,
                    ),
                    decoration: const BoxDecoration(
                      gradient: AppColors.cardGradient,
                      borderRadius: BorderRadius.vertical(
                        top: Radius.circular(22),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const BrandLogo.white(width: 110, height: 24),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.accentGold.withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(
                              AppDecorations.radiusControl,
                            ),
                            border: Border.all(
                              color: AppColors.accentGold.withValues(
                                alpha: 0.4,
                              ),
                            ),
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                AppIcons.shieldCheck,
                                size: 14,
                                color: AppColors.accentGold,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                isLocalPending
                                    ? 'محفوظ على الجهاز'
                                    : 'موثق رسمياً',
                                style: const TextStyle(
                                  color: AppColors.accentGold,
                                  fontSize: AppTypeSize.caption,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),

                  Padding(
                    padding: const EdgeInsets.all(AppSpace.xl),
                    child: Column(
                      children: [
                        // اسم العميل والفترة
                        Text(
                          customer.localDisplayName,
                          style: AppTypography.titleLarge(
                            color: AppColors.textPrimary,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'عن الفترة من $from إلى $to',
                          style: AppTypography.caption(
                            color: AppColors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 20),

                        if (isLocalPending)
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(AppSpace.md),
                            decoration: BoxDecoration(
                              color: AppColors.warning.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(
                                AppDecorations.radiusControl,
                              ),
                            ),
                            child: const Text(
                              'الكشف جاهز من بيانات الجهاز. تعمل مزامنة النسخة الموثقة في الخلفية.',
                              textAlign: TextAlign.center,
                            ),
                          ),
                        if (isLocalPending) const SizedBox(height: 16),

                        // رمز التحقق الرسمي
                        if (!isLocalPending)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 12,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.accentGoldContainer,
                              borderRadius: BorderRadius.circular(
                                AppDecorations.radiusMedium,
                              ),
                              border: Border.all(
                                color: AppColors.accentGold.withValues(
                                  alpha: 0.4,
                                ),
                              ),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'رمز التحقق الرقمي',
                                      style: AppTypography.caption(
                                        color: AppColors.accentGoldDark,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      statement.verificationCode,
                                      style: const TextStyle(
                                        fontFamily: 'monospace',
                                        fontSize: AppTypeSize.action,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 1.5,
                                        color: AppColors.primaryDark,
                                      ),
                                    ),
                                  ],
                                ),
                                IconButton(
                                  tooltip: 'نسخ رمز التحقق',
                                  icon: const Icon(
                                    AppIcons.copy,
                                    color: AppColors.accentGoldDark,
                                    size: 20,
                                  ),
                                  onPressed: () {
                                    Clipboard.setData(
                                      ClipboardData(
                                        text: statement.verificationCode,
                                      ),
                                    );
                                    TopNotice.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text('تم نسخ رمز التحقق'),
                                      ),
                                    );
                                  },
                                ),
                                IconButton(
                                  tooltip: 'فتح بوابة التحقق من الكشف',
                                  icon: const Icon(
                                    Icons.open_in_new_rounded,
                                    color: AppColors.accentGoldDark,
                                    size: 20,
                                  ),
                                  onPressed: () async {
                                    final code = Uri.encodeQueryComponent(
                                      statement.verificationCode.trim(),
                                    );
                                    final uri = Uri.parse(
                                      '${LegalSupportConfig.statementVerifyUrl}?code=$code',
                                    );
                                    await launchUrl(
                                      uri,
                                      mode: LaunchMode.externalApplication,
                                    );
                                  },
                                ),
                              ],
                            ),
                          ),
                        const SizedBox(height: 20),

                        // شبكة الملخص المالي
                        Container(
                          padding: const EdgeInsets.all(AppSpace.lg),
                          decoration: BoxDecoration(
                            color: AppColors.backgroundLight,
                            borderRadius: BorderRadius.circular(
                              AppDecorations.radiusMedium,
                            ),
                            border: Border.all(color: AppColors.borderLight),
                          ),
                          child: Column(
                            children: [
                              _buildMetricRow(
                                'الرصيد الافتتاحي',
                                statement.openingBalance,
                                AppColors.textPrimary,
                                currencyFormatter,
                                currencySymbol,
                              ),
                              const Divider(height: 16),
                              _buildMetricRow(
                                'إجمالي الديون (+)',
                                statement.totalDebits,
                                AppColors.debtRed,
                                currencyFormatter,
                                currencySymbol,
                              ),
                              const Divider(height: 16),
                              _buildMetricRow(
                                'إجمالي السدادات والخصم (-)',
                                statement.totalCredits,
                                AppColors.paymentGreen,
                                currencyFormatter,
                                currencySymbol,
                              ),
                              const Divider(height: 16, thickness: 1.5),
                              _buildMetricRow(
                                'الرصيد الختامي المستحق',
                                statement.closingBalance,
                                AppColors.primary,
                                currencyFormatter,
                                currencySymbol,
                                isBold: true,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 20),

                        // بصمة التشفير SHA-256
                        if (statement.snapshotSha256Hex != null) ...[
                          Row(
                            children: [
                              const Icon(
                                AppIcons.shieldCheck,
                                size: 14,
                                color: AppColors.textSecondary,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                'بصمة السلامة المالية (SHA-256):',
                                style: AppTypography.caption(
                                  color: AppColors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(AppSpace.sm),
                            decoration: BoxDecoration(
                              color: AppColors.backgroundLight,
                              borderRadius: BorderRadius.circular(
                                AppDecorations.radiusSmall,
                              ),
                            ),
                            child: Text(
                              statement.snapshotSha256Hex!,
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: AppTypeSize.caption,
                                color: AppColors.textSecondary,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(height: 20),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ).animate().scale(duration: 200.ms, curve: Curves.easeOut),

            const SizedBox(height: 24),

            // أزرار الإجراء
            if (statement.downloadUrl != null ||
                statement.id.startsWith('statement-local-')) ...[
              CustomButton(
                text: 'فتح / تحميل كشف PDF',
                variant: ButtonVariant.primary,
                onPressed: () async {
                  if (statement.downloadUrl == null) {
                    await _savePdf(context);
                    return;
                  }
                  try {
                    final uri = Uri.parse(statement.downloadUrl!);
                    // لا نستخدم canLaunchUrl كحارس؛ بعض إصدارات Android تعيد
                    // false رغم أن المتصفح قادر على فتح الرابط فعلياً.
                    final opened = await launchUrl(
                      uri,
                      mode: LaunchMode.externalApplication,
                    );
                    if (!opened && context.mounted) {
                      TopNotice.of(context).showSnackBar(
                        const SnackBar(
                          content: Text(
                            'تعذر فتح ملف PDF. تأكد من وجود متصفح أو قارئ PDF.',
                          ),
                          backgroundColor: AppColors.error,
                        ),
                      );
                    }
                  } catch (error) {
                    if (context.mounted) {
                      TopNotice.of(context).showSnackBar(
                        SnackBar(
                          content: Text('تعذر فتح ملف PDF: $error'),
                          backgroundColor: AppColors.error,
                        ),
                      );
                    }
                  }
                },
                icon: AppIcons.pdf,
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: CustomButton(
                      text: 'مشاركة PDF',
                      variant: ButtonVariant.primary,
                      onPressed: () => _sharePdf(context),
                      icon: AppIcons.share,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: CustomButton(
                      text: 'تنزيل PDF',
                      variant: ButtonVariant.secondary,
                      onPressed: () => _savePdf(context),
                      icon: Icons.download_rounded,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],

            CustomButton(
              text: isLocalPending
                  ? 'نسخ ملخص التقرير المحلي'
                  : 'مشاركة كود التحقق والملخص',
              variant: ButtonVariant.secondary,
              onPressed: () {
                final shareText =
                    '''
كشف حساب من تطبيق مُثبَت
العميل: ${customer.localDisplayName}
الفترة: من $from إلى $to
الرصيد الختامي: ${currencyFormatter.format(statement.closingBalance)} $currencySymbol
${isLocalPending ? 'الحالة: نسخة من بيانات الجهاز' : 'رمز التحقق الرسمي: ${statement.verificationCode}'}
''';
                Clipboard.setData(ClipboardData(text: shareText));
                TopNotice.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('تم نسخ نص كشف الحساب للمشاركة'),
                    backgroundColor: AppColors.success,
                    behavior: SnackBarBehavior.floating,
                  ),
                );
              },
              icon: AppIcons.share,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCombinedPreview(BuildContext context) {
    final dateFormat = DateFormat('yyyy/MM/dd');
    final items = statement.combinedStatements;
    final from = dateFormat.format(
      StatementPeriod.firstDayOf(statement.periodFrom),
    );
    final to = dateFormat.format(StatementPeriod.lastDayOf(statement.periodTo));
    Widget metric(String label, String value, {Color? color}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                fontSize: AppTypeSize.caption,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: AppTypeSize.label,
              fontWeight: FontWeight.w600,
              color: color ?? AppColors.textPrimary,
            ),
          ),
        ],
      ),
    );
    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(
        backgroundColor: AppColors.backgroundLight,
        elevation: 0,
        titleSpacing: 0,
        toolbarHeight: 62,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'كشف كل العملات',
              style: TextStyle(
                fontSize: AppTypeSize.body,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              customer.localDisplayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: AppTypeSize.caption,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          decoration: const BoxDecoration(
            color: AppColors.white,
            border: Border(top: BorderSide(color: AppColors.borderLight)),
          ),
          child: Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: () => _savePdf(context),
                  icon: const Icon(Icons.file_download_outlined, size: 19),
                  label: const Text('تنزيل PDF'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _sharePdf(context),
                  icon: const Icon(Icons.ios_share_rounded, size: 18),
                  label: const Text('مشاركة'),
                ),
              ),
            ],
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.primaryContainer,
              borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.date_range_rounded,
                  size: 20,
                  color: AppColors.primaryDark,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'من \u2066$from\u2069 إلى \u2066$to\u2069',
                        style: const TextStyle(
                          fontSize: AppTypeSize.label,
                          fontWeight: FontWeight.w600,
                          color: AppColors.primaryDark,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${items.length} عملات • كل عملة في صفحة مستقلة',
                        style: const TextStyle(
                          fontSize: AppTypeSize.caption,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          for (final item in items) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
              decoration: BoxDecoration(
                color: AppColors.white,
                borderRadius: BorderRadius.circular(
                  AppDecorations.radiusMedium,
                ),
                border: Border.all(color: AppColors.borderLight),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.primaryContainer,
                          borderRadius: BorderRadius.circular(
                            AppDecorations.radiusPill,
                          ),
                        ),
                        child: Text(
                          CurrencyCatalog.forCode(item.currencyCode).name,
                          style: const TextStyle(
                            fontSize: AppTypeSize.caption,
                            fontWeight: FontWeight.w600,
                            color: AppColors.primaryDark,
                          ),
                        ),
                      ),
                      const Spacer(),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            formatMoneyAmount(
                              item.closingBalance.abs(),
                              item.currencyCode,
                            ),
                            style: TextStyle(
                              fontSize: AppTypeSize.action,
                              fontWeight: FontWeight.w700,
                              color: item.closingBalance == 0
                                  ? AppColors.textMuted
                                  : AppColors.balanceColor(item.closingBalance),
                            ),
                          ),
                          Text(
                            item.closingBalance == 0
                                ? 'الرصيد الختامي • خالص'
                                : item.closingBalance > 0
                                ? 'الرصيد الختامي • عليه'
                                : 'الرصيد الختامي • له',
                            style: const TextStyle(
                              fontSize: AppTypeSize.caption - 1,
                              color: AppColors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const Divider(height: 18, color: AppColors.borderLight),
                  metric(
                    'الرصيد الافتتاحي',
                    formatMoneyAmount(item.openingBalance, item.currencyCode),
                  ),
                  metric(
                    'الديون',
                    formatMoneyAmount(item.totalDebits, item.currencyCode),
                    color: AppColors.debtRed,
                  ),
                  metric(
                    'السداد والخصومات',
                    formatMoneyAmount(item.totalCredits, item.currencyCode),
                    color: AppColors.paymentGreen,
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Icon(
                        item.id.startsWith('statement-local-')
                            ? Icons.phone_android_rounded
                            : Icons.verified_outlined,
                        size: 14,
                        color: AppColors.textMuted,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          item.id.startsWith('statement-local-')
                              ? 'من بيانات الجهاز'
                              : 'رمز التحقق: ${item.verificationCode}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: AppTypeSize.caption - 1,
                            color: AppColors.textMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMetricRow(
    String label,
    double amount,
    Color color,
    NumberFormat formatter,
    String symbol, {
    bool isBold = false,
  }) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: isBold ? 14 : 12,
            fontWeight: isBold ? FontWeight.bold : FontWeight.normal,
            color: isBold ? AppColors.textPrimary : AppColors.textSecondary,
          ),
        ),
        Text(
          '\u2066${formatter.format(amount)}\u2069 $symbol',
          style: TextStyle(
            fontSize: isBold ? 16 : 13,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ],
    );
  }
}
