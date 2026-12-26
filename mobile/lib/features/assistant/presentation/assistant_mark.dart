import 'package:flutter/material.dart';

import '../../../app/theme/app_colors.dart';

/// The assistant's symbol: a network of thought in which one path lights up,
/// draws the Muthbat check mark and ends in the answer.
class AssistantMark extends StatelessWidget {
  const AssistantMark({super.key, this.size = 40});

  final double size;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: CustomPaint(size: Size.square(size), painter: const _MarkPainter()),
  );
}

class _MarkPainter extends CustomPainter {
  const _MarkPainter();

  // On a disc of 100 by 100.
  static const _start = Offset(26, 51);
  static const _turn = Offset(43, 69);
  static const _answer = Offset(73, 34);
  static const _above = Offset(45, 26);
  static const _below = Offset(74, 66);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 100);
    const disc = Rect.fromLTWH(0, 0, 100, 100);
    canvas.drawOval(
      disc,
      Paint()..shader = AppColors.brandGradient.createShader(disc),
    );

    void path(List<Offset> points, double width, Color color) =>
        canvas.drawPath(
          Path()..addPolygon(points, false),
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = width
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
    void node(Offset centre, double radius, Color color) =>
        canvas.drawCircle(centre, radius, Paint()..color = color);

    final quiet = Color.lerp(AppColors.primary, AppColors.white, .55)!;
    path(const [_start, _above, _answer, _below, _turn], 2.8, quiet);
    node(_above, 4.8, quiet);
    node(_below, 4.8, quiet);

    const gold = AppColors.illustrationGold;
    final glow = Rect.fromCircle(center: _answer, radius: 22);
    canvas.drawOval(
      glow,
      Paint()
        ..shader = RadialGradient(
          colors: [gold.withValues(alpha: .5), gold.withValues(alpha: 0)],
        ).createShader(glow),
    );
    path(const [_start, _turn, _answer], 7, AppColors.white);
    node(_start, 7, AppColors.white);
    node(_turn, 7, AppColors.white);
    node(_answer, 9.5, gold);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MarkPainter oldDelegate) => false;
}
