import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../app/theme/app_document_colors.dart';
import '../constants/asset_paths.dart';
import '../finance/money.dart';
import 'pdf_text.dart';

/// The one house style for every PDF Muthbat issues: statements, ledgers
/// and reports share the same letterhead, info panel, figures, tables,
/// closing balance box and footer, so a reader recognises a Muthbat
/// document whatever screen produced it.
///
/// Usage: `final doc = await OfficialDocument.create(...)`, then
/// [addPage] once per section with a body built from the component
/// helpers ([figures], [section], [table], [balance], [note]), then [save].
class OfficialDocument {
  OfficialDocument._(
    this._pdf,
    this._regular,
    this._medium,
    this._bold,
    this._logo,
    this._mark,
  );

  final pw.Document _pdf;
  final pw.Font _regular;
  final pw.Font _medium;
  final pw.Font _bold;
  final pw.MemoryImage _logo;
  final pw.MemoryImage _mark;

  static final _assetCache = <String, Future<ByteData>>{};
  static Future<ByteData> _asset(String path) =>
      _assetCache.putIfAbsent(path, () => rootBundle.load(path));

  /// Dates in every document: 2026/12/19.
  static final dateFormat = DateFormat('yyyy/MM/dd');
  static final dateTimeFormat = DateFormat('yyyy/MM/dd  HH:mm');

  static Uint8List _bytes(ByteData data) =>
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);

  static Future<OfficialDocument> create({
    required String title,
    String? author,
  }) async {
    final assets = <ByteData>[
      for (final path in const [
        AssetPaths.fontRegular,
        AssetPaths.fontMedium,
        AssetPaths.fontBold,
        AssetPaths.horizontalArabic,
        AssetPaths.mark,
      ])
        await _asset(path),
    ];
    final pdf = pw.Document(
      title: pdfSafe(title),
      author: pdfSafe(author ?? 'مُثبَت'),
      creator: 'مُثبَت',
      producer: 'مُثبَت',
    );
    final fonts = [for (final data in assets.take(3)) _ArabicTtfFont(data)];
    return OfficialDocument._(
      pdf,
      fonts[0],
      fonts[1],
      fonts[2],
      pw.MemoryImage(_bytes(assets[3])),
      pw.MemoryImage(_bytes(assets[4])),
    );
  }

  // ---------------------------------------------------------------------
  // Palette and type scale.

  static final PdfColor brand = AppDocumentColors.primary;
  static final PdfColor brandDark = AppDocumentColors.primaryDark;
  static final PdfColor brandSoft = AppDocumentColors.primarySoft;
  static final PdfColor gold = AppDocumentColors.accent;
  static final PdfColor ink = AppDocumentColors.ink;
  static final PdfColor muted = AppDocumentColors.muted;
  static final PdfColor line = AppDocumentColors.border;
  static final PdfColor zebra = AppDocumentColors.background;
  static final PdfColor debtColor = AppDocumentColors.debt;
  static final PdfColor creditColor = AppDocumentColors.credit;

  /// Arabic in this PDF engine has no kerning, so the tails of ر ز و run
  /// into the following word; a wider space keeps words apart.
  static const _wordSpacing = 1.8;

  pw.TextStyle _style(
    double size, {
    pw.Font? font,
    PdfColor? color,
    double? height,
  }) => pw.TextStyle(
    font: font ?? _regular,
    fontSize: size,
    color: color ?? ink,
    wordSpacing: _wordSpacing,
    lineSpacing: height ?? 1.5,
  );

  /// Left-to-right only for text with no Arabic letters (amounts, dates,
  /// phone numbers). Arabic is only shaped in right-to-left text, and an
  /// unshaped letter next to its shaped forms corrupts the embedded font.
  static final _arabic = RegExp('[\u0600-\u06FF]');
  static pw.TextDirection _direction(String text) =>
      _arabic.hasMatch(text) ? pw.TextDirection.rtl : pw.TextDirection.ltr;

  PdfColor toneColor(DocumentTone tone) => switch (tone) {
    DocumentTone.neutral => ink,
    DocumentTone.brand => brand,
    DocumentTone.debt => debtColor,
    DocumentTone.credit => creditColor,
    DocumentTone.muted => muted,
  };

  // ---------------------------------------------------------------------
  // Page frame.

  /// Adds one section of the document, which flows over as many pages as
  /// its [body] needs. The first page carries the full letterhead; later
  /// pages repeat a slim running header so a loose page still says whose
  /// document it is.
  void addPage({
    required String issuer,
    String? issuerDetail,
    required String title,
    String? subtitle,
    List<DocumentInfo> info = const [],
    required String notice,
    required DateTime issuedAt,
    required String runningTitle,
    required List<pw.Widget> body,
    int maxPages = 200,
  }) {
    issuer = pdfSafe(issuer);
    runningTitle = pdfSafe(runningTitle);
    _pdf.addPage(
      pw.MultiPage(
        maxPages: maxPages,
        pageTheme: pw.PageTheme(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.fromLTRB(34, 30, 34, 26),
          textDirection: pw.TextDirection.rtl,
          theme: pw.ThemeData.withFont(
            base: _regular,
            bold: _bold,
          ).copyWith(defaultTextStyle: _style(9)),
          buildBackground: (context) => pw.FullPage(
            ignoreMargins: true,
            child: pw.Stack(
              children: [
                pw.Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  child: pw.Column(
                    children: [
                      pw.Container(height: 5, color: brand),
                      pw.Container(height: 1.4, color: gold),
                    ],
                  ),
                ),
                pw.Center(
                  child: pw.Opacity(
                    opacity: .035,
                    child: pw.Image(_mark, width: 230),
                  ),
                ),
              ],
            ),
          ),
        ),
        header: (context) => context.pageNumber == 1
            ? _letterhead(
                issuer: issuer,
                issuerDetail: issuerDetail,
                title: title,
                subtitle: subtitle,
                info: info,
                issuedAt: issuedAt,
              )
            : _runningHeader(issuer, runningTitle, title),
        footer: (context) => _footer(context, notice, issuedAt),
        build: (_) => body,
      ),
    );
  }

  pw.Widget _letterhead({
    required String issuer,
    String? issuerDetail,
    required String title,
    String? subtitle,
    required List<DocumentInfo> info,
    required DateTime issuedAt,
  }) => pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [
      pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          pw.Expanded(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  issuer,
                  style: _style(16, font: _bold, color: brandDark, height: 1),
                ),
                if (issuerDetail != null && issuerDetail.trim().isNotEmpty)
                  pw.Padding(
                    padding: const pw.EdgeInsets.only(top: 3),
                    child: pw.Text(
                      pdfSafe(issuerDetail),
                      style: _style(8.5, color: muted),
                    ),
                  ),
              ],
            ),
          ),
          pw.Image(_logo, height: 38),
        ],
      ),
      pw.SizedBox(height: 10),
      pw.Container(height: 1.2, color: brand),
      pw.SizedBox(height: 14),
      pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.end,
        children: [
          pw.Expanded(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  pdfSafe(title),
                  style: _style(19, font: _bold, color: ink, height: 1),
                ),
                if (subtitle != null && subtitle.isNotEmpty)
                  pw.Padding(
                    padding: const pw.EdgeInsets.only(top: 4),
                    child: pw.Text(
                      pdfSafe(subtitle),
                      style: _style(9, color: muted),
                    ),
                  ),
              ],
            ),
          ),
          pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.end,
            children: [
              pw.Text('تاريخ الإصدار', style: _style(7.5, color: muted)),
              pw.Text(
                dateTimeFormat.format(issuedAt),
                textDirection: _direction(dateTimeFormat.format(issuedAt)),
                style: _style(9, font: _medium),
              ),
            ],
          ),
        ],
      ),
      if (info.isNotEmpty) ...[pw.SizedBox(height: 10), _infoPanel(info)],
      pw.SizedBox(height: 14),
    ],
  );

  pw.Widget _infoPanel(List<DocumentInfo> info) {
    final cells = <pw.Widget>[];
    for (var i = 0; i < info.length; i++) {
      final item = info[i];
      cells.add(
        pw.Expanded(
          flex: item.flex,
          child: pw.Container(
            padding: const pw.EdgeInsets.symmetric(horizontal: 9, vertical: 7),
            decoration: i == 0
                ? null
                : pw.BoxDecoration(
                    border: pw.Border(
                      right: pw.BorderSide(color: line, width: .8),
                    ),
                  ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(item.label, style: _style(7.5, color: muted)),
                pw.SizedBox(height: 2),
                pw.Text(
                  pdfSafe(item.value),
                  textDirection: item.ltr ? _direction(item.value) : null,
                  style: _style(9.5, font: _bold),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return pw.Container(
      decoration: pw.BoxDecoration(
        color: PdfColors.white,
        border: pw.Border.all(color: line, width: .8),
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(5)),
      ),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: cells,
      ),
    );
  }

  pw.Widget _runningHeader(String issuer, String runningTitle, String title) =>
      pw.Container(
        margin: const pw.EdgeInsets.only(bottom: 10),
        padding: const pw.EdgeInsets.only(bottom: 6),
        decoration: pw.BoxDecoration(
          border: pw.Border(bottom: pw.BorderSide(color: brand, width: .8)),
        ),
        child: pw.Row(
          children: [
            pw.Expanded(
              child: pw.Text(
                '$issuer  •  ${pdfSafe(title)}',
                style: _style(9, font: _bold, color: brandDark),
              ),
            ),
            pw.Text(runningTitle, style: _style(8, color: muted)),
            pw.SizedBox(width: 10),
            pw.Image(_mark, height: 16),
          ],
        ),
      );

  pw.Widget _footer(pw.Context context, String notice, DateTime issuedAt) =>
      pw.Container(
        margin: const pw.EdgeInsets.only(top: 10),
        padding: const pw.EdgeInsets.only(top: 6),
        decoration: pw.BoxDecoration(
          border: pw.Border(top: pw.BorderSide(color: line, width: .8)),
        ),
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.center,
          children: [
            pw.Expanded(
              flex: 5,
              child: pw.Text(
                pdfSafe(notice),
                style: _style(7, color: muted, height: 1.2),
              ),
            ),
            pw.Expanded(
              flex: 2,
              child: pw.Center(
                child: pw.Text(
                  'صفحة ${context.pageNumber} من ${context.pagesCount}',
                  style: _style(7.5, font: _medium),
                ),
              ),
            ),
            pw.Expanded(
              flex: 3,
              child: pw.Align(
                alignment: pw.Alignment.centerLeft,
                child: pw.Text(
                  'صدر عبر تطبيق مُثبَت',
                  style: _style(7, color: brand, font: _medium),
                ),
              ),
            ),
          ],
        ),
      );

  // ---------------------------------------------------------------------
  // Body components.

  /// A row of headline figures, each a white card with a coloured top edge.
  pw.Widget figures(List<DocumentFigure> items) => pw.Row(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      for (var i = 0; i < items.length; i++) ...[
        if (i > 0) pw.SizedBox(width: 7),
        pw.Expanded(child: _figure(items[i])),
      ],
    ],
  );

  /// Figures laid out [perRow] to a line.
  pw.Widget figureGrid(List<DocumentFigure> items, {int perRow = 3}) =>
      pw.Column(
        children: [
          for (var i = 0; i < items.length; i += perRow) ...[
            if (i > 0) pw.SizedBox(height: 7),
            figures([
              ...items.skip(i).take(perRow),
              for (var k = items.length - i; k < perRow; k++)
                const DocumentFigure.blank(),
            ]),
          ],
        ],
      );

  pw.Widget _figure(DocumentFigure item) {
    if (item.blank) return pw.SizedBox();
    final color = toneColor(item.tone);
    return pw.Container(
      decoration: pw.BoxDecoration(
        color: PdfColors.white,
        border: pw.Border.all(color: line, width: .8),
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(5)),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Container(
            height: 2.4,
            decoration: pw.BoxDecoration(
              color: item.tone == DocumentTone.neutral ? brand : color,
              borderRadius: const pw.BorderRadius.vertical(
                top: pw.Radius.circular(5),
              ),
            ),
          ),
          pw.Padding(
            padding: const pw.EdgeInsets.fromLTRB(9, 6, 9, 8),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(item.label, style: _style(7.5, color: muted)),
                pw.SizedBox(height: 3),
                pw.Text(
                  item.value,
                  textDirection: _direction(item.value),
                  style: _style(12, font: _bold, color: color, height: 1),
                ),
                if (item.caption != null)
                  pw.Padding(
                    padding: const pw.EdgeInsets.only(top: 3),
                    child: pw.Text(
                      item.caption!,
                      style: _style(6.8, color: muted),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// A section heading: brand bar, title and an optional note at the end.
  pw.Widget section(String title, {String? trailing}) => pw.Padding(
    padding: const pw.EdgeInsets.only(top: 16, bottom: 7),
    child: pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.center,
      children: [
        pw.Container(width: 3, height: 13, color: gold),
        pw.SizedBox(width: 6),
        pw.Expanded(
          child: pw.Text(
            pdfSafe(title),
            style: _style(11.5, font: _bold, color: brandDark, height: 1),
          ),
        ),
        if (trailing != null)
          pw.Text(pdfSafe(trailing), style: _style(8, color: muted)),
      ],
    ),
  );

  /// A data table. [columns] are given in reading order (right to left);
  /// numeric columns are set left-to-right and aligned on their left edge.
  /// [total] adds a highlighted closing row in the same column order.
  pw.Widget table({
    required List<DocumentColumn> columns,
    required List<List<DocumentCell>> rows,
    List<DocumentCell>? total,
    String emptyText = 'لا توجد بيانات لهذه الفترة.',
  }) {
    if (rows.isEmpty) return empty(emptyText);
    // pw.Table lays columns out left to right; flip them for Arabic.
    final order = [for (var i = columns.length - 1; i >= 0; i--) i];
    final widths = {
      for (var v = 0; v < order.length; v++)
        v: pw.FlexColumnWidth(columns[order[v]].flex),
    };

    pw.Widget cell(
      DocumentColumn column,
      DocumentCell value, {
      required pw.TextStyle style,
      PdfColor? color,
    }) {
      final alignment = column.numeric
          ? pw.Alignment.centerLeft
          : column.center
          ? pw.Alignment.center
          : pw.Alignment.centerRight;
      final textAlign = column.numeric
          ? pw.TextAlign.left
          : column.center
          ? pw.TextAlign.center
          : pw.TextAlign.right;
      final main = pw.Text(
        pdfSafe(value.text),
        textAlign: textAlign,
        textDirection: column.numeric ? _direction(value.text) : null,
        style: style.copyWith(
          color: color ?? toneColor(value.tone),
          font: value.bold ? _bold : style.font,
        ),
      );
      final content = value.detail == null || value.detail!.isEmpty
          ? main
          : pw.Column(
              crossAxisAlignment: column.numeric
                  ? pw.CrossAxisAlignment.end
                  : pw.CrossAxisAlignment.start,
              children: [
                main,
                pw.SizedBox(height: 2),
                pw.Text(
                  pdfSafe(value.detail!),
                  textAlign: textAlign,
                  style: _style(7, color: muted, height: 1.35),
                ),
              ],
            );
      return pw.Container(
        alignment: alignment,
        padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 5),
        child: content,
      );
    }

    final headerStyle = _style(8.2, font: _bold, color: PdfColors.white);
    final bodyStyle = _style(8.4);
    return pw.Table(
      columnWidths: widths,
      border: pw.TableBorder(
        horizontalInside: pw.BorderSide(color: line, width: .6),
        bottom: pw.BorderSide(color: line, width: .6),
      ),
      children: [
        pw.TableRow(
          repeat: true,
          decoration: pw.BoxDecoration(color: brand),
          children: [
            for (final i in order)
              cell(
                columns[i],
                DocumentCell(columns[i].title),
                style: headerStyle,
                color: PdfColors.white,
              ),
          ],
        ),
        for (var r = 0; r < rows.length; r++)
          pw.TableRow(
            decoration: r.isOdd ? pw.BoxDecoration(color: zebra) : null,
            verticalAlignment: pw.TableCellVerticalAlignment.middle,
            children: [
              for (final i in order)
                cell(
                  columns[i],
                  i < rows[r].length ? rows[r][i] : const DocumentCell(''),
                  style: bodyStyle,
                ),
            ],
          ),
        if (total != null)
          pw.TableRow(
            decoration: pw.BoxDecoration(
              color: brandSoft,
              border: pw.Border(top: pw.BorderSide(color: brand, width: 1)),
            ),
            verticalAlignment: pw.TableCellVerticalAlignment.middle,
            children: [
              for (final i in order)
                cell(
                  columns[i],
                  i < total.length ? total[i] : const DocumentCell(''),
                  style: _style(8.6, font: _bold),
                ),
            ],
          ),
      ],
    );
  }

  /// The closing figure of a statement: a framed band with the label on
  /// the right and the amount on the left.
  pw.Widget balance({
    required String label,
    required String value,
    String? unit,
    DocumentTone tone = DocumentTone.brand,
    String? caption,
  }) {
    final color = toneColor(tone);
    return pw.Container(
      margin: const pw.EdgeInsets.only(top: 12),
      decoration: pw.BoxDecoration(
        color: PdfColors.white,
        border: pw.Border.all(color: color, width: 1),
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(5)),
      ),
      child: pw.Row(
        children: [
          pw.Container(width: 5, height: 46, color: color),
          pw.Expanded(
            child: pw.Padding(
              padding: const pw.EdgeInsets.symmetric(horizontal: 12),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    pdfSafe(label),
                    style: _style(10.5, font: _bold, color: ink, height: 1),
                  ),
                  if (caption != null)
                    pw.Padding(
                      padding: const pw.EdgeInsets.only(top: 3),
                      child: pw.Text(
                        pdfSafe(caption),
                        style: _style(7.5, color: muted),
                      ),
                    ),
                ],
              ),
            ),
          ),
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(horizontal: 14),
            // Amount first, then its currency, in Arabic reading order.
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.end,
              children: [
                pw.Text(
                  value,
                  textDirection: _direction(value),
                  style: _style(16, font: _bold, color: color, height: 1),
                ),
                if (unit != null) ...[
                  pw.SizedBox(width: 5),
                  pw.Text(
                    pdfSafe(unit),
                    style: _style(10, font: _medium, color: color, height: 1),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Small print under a table or figure row.
  pw.Widget note(String text, {DocumentTone tone = DocumentTone.muted}) =>
      pw.Padding(
        padding: const pw.EdgeInsets.only(top: 6),
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Container(
              margin: const pw.EdgeInsets.only(top: 3, left: 5),
              width: 3,
              height: 3,
              decoration: pw.BoxDecoration(
                color: toneColor(tone),
                shape: pw.BoxShape.circle,
              ),
            ),
            pw.Expanded(
              child: pw.Text(
                pdfSafe(text),
                style: _style(7.5, color: toneColor(tone), height: 1.35),
              ),
            ),
          ],
        ),
      );

  /// A framed message for a section with nothing to list.
  pw.Widget empty(String text) => pw.Container(
    padding: const pw.EdgeInsets.symmetric(vertical: 14),
    alignment: pw.Alignment.center,
    decoration: pw.BoxDecoration(
      color: zebra,
      border: pw.Border.all(color: line, width: .6),
      borderRadius: const pw.BorderRadius.all(pw.Radius.circular(5)),
    ),
    child: pw.Text(pdfSafe(text), style: _style(8.5, color: muted)),
  );

  Future<Uint8List> save() => _pdf.save();
}

/// What a value means, which sets its colour.
enum DocumentTone { neutral, brand, debt, credit, muted }

/// One label/value pair of the info panel under the title.
class DocumentInfo {
  const DocumentInfo(this.label, this.value, {this.ltr = false, this.flex = 1});
  final String label;
  final String value;

  /// Set for phone numbers and other left-to-right values.
  final bool ltr;
  final int flex;
}

/// One headline figure.
class DocumentFigure {
  const DocumentFigure(
    this.label,
    this.value, {
    this.tone = DocumentTone.neutral,
    this.caption,
  }) : blank = false;
  const DocumentFigure.blank()
    : label = '',
      value = '',
      tone = DocumentTone.neutral,
      caption = null,
      blank = true;
  final String label;
  final String value;
  final DocumentTone tone;
  final String? caption;
  final bool blank;
}

class DocumentColumn {
  const DocumentColumn(
    this.title, {
    this.flex = 1,
    this.numeric = false,
    this.center = false,
  });
  final String title;
  final double flex;
  final bool numeric;
  final bool center;
}

class DocumentCell {
  const DocumentCell(
    this.text, {
    this.tone = DocumentTone.neutral,
    this.bold = false,
    this.detail,
  });
  final String text;
  final DocumentTone tone;
  final bool bold;

  /// A smaller second line, e.g. item lines or a status note.
  final String? detail;
}

/// The one way amounts are written in documents: grouped digits, at least
/// two decimals, and never a stored non-zero digit dropped.
String documentAmount(Money value, {int minDecimals = 2}) {
  final text = value.toDecimalString();
  final negative = text.startsWith('-');
  final parts = (negative ? text.substring(1) : text).split('.');
  var fraction = parts.length > 1 ? parts[1] : '';
  while (fraction.length > minDecimals && fraction.endsWith('0')) {
    fraction = fraction.substring(0, fraction.length - 1);
  }
  while (fraction.length < minDecimals) {
    fraction += '0';
  }
  final whole = parts.first.replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+(?!\d))'),
    (_) => ',',
  );
  return '${negative ? '-' : ''}$whole${fraction.isEmpty ? '' : '.$fraction'}';
}

/// [documentAmount] for a plain number.
String documentAmountOf(num value) => documentAmount(Money.fromNum(value));

/// Tajawal with a fix for the PDF library's isolated ي.
///
/// The library shapes an isolated ي (as in «نقدي» or «شاي») to U+FEF1 but
/// aliases the base letter to U+FEEF instead, so with a font that lacks the
/// presentation forms the letter prints with no width over its neighbour,
/// and an isolated ى takes the dotted ي glyph. Point both forms at the
/// right base glyphs whenever the font is built into a document.
class _ArabicTtfFont extends pw.TtfFont {
  _ArabicTtfFont(super.data);

  @override
  PdfFont buildFont(PdfDocument pdfDocument) {
    final font = super.buildFont(pdfDocument);
    if (font is PdfTtfFont) {
      final map = font.font.charToGlyphIndexMap;
      void alias(int form, int base) {
        final glyph = map[base];
        if (glyph != null && glyph != 0) map[form] = glyph;
      }

      alias(0xFEF1, 0x064A); // ي isolated
      alias(0xFEEF, 0x0649); // ى isolated
    }
    return font;
  }
}
