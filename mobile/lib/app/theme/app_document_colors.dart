import 'package:pdf/pdf.dart';
import 'app_colors.dart';

/// Central palette for exported documents.
class AppDocumentColors {
  AppDocumentColors._();

  static PdfColor _pdf(int argb) => PdfColor.fromInt(argb);

  static PdfColor get primary => _pdf(AppColors.primary.toARGB32());
  static PdfColor get primaryDark => _pdf(AppColors.primaryDark.toARGB32());
  static PdfColor get primarySoft =>
      _pdf(AppColors.primaryContainer.toARGB32());
  static PdfColor get accent => _pdf(AppColors.accentGold.toARGB32());
  static PdfColor get ink => _pdf(AppColors.textPrimary.toARGB32());
  static PdfColor get muted => _pdf(AppColors.textSecondary.toARGB32());
  static PdfColor get background => _pdf(AppColors.backgroundLight.toARGB32());
  static PdfColor get border => _pdf(AppColors.borderLight.toARGB32());

  /// What the customer owes (عليه / مدين).
  static PdfColor get debt => _pdf(AppColors.debt.toARGB32());

  /// Payments and credit (له / دائن).
  static PdfColor get credit => _pdf(AppColors.payment.toARGB32());
  static PdfColor get tableHeader => primary;
}
