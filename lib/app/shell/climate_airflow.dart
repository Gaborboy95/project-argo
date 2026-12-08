import 'package:material_ui/material_ui.dart';

import '../../core/climate/climate_service.dart';

/// Side view of the cabin. Only confirmed outlet selections light up.
class ClimateAirflow extends CustomPainter {
  ClimateAirflow(ClimateSnapshot state, this.colors)
    : upper = state.modes[ClimateMode.upper]?.confirmed == true,
      face = state.modes[ClimateMode.face]?.confirmed == true,
      feet = state.modes[ClimateMode.feet]?.confirmed == true,
      stopped = state.fan.confirmed == 0;
  final ColorScheme colors;
  final bool upper, face, feet, stopped;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = (size.width / 360).clamp(0.0, size.height / 156);
    canvas.translate(
      (size.width - 360 * scale) / 2,
      (size.height - 156 * scale) / 2,
    );
    canvas.scale(scale);
    final ink = colors.onSurface;
    final blue = colors.brightness == Brightness.dark
        ? const Color(0xff70d6ff)
        : const Color(0xff0076bd);
    final pen = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    void stroke(Path path, double width, double opacity) {
      canvas.drawPath(
        path,
        pen
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..color = ink.withValues(alpha: opacity),
      );
    }

    // Windscreen, roof line, dashboard and footwell.
    stroke(
      Path()
        ..moveTo(13, 75)
        ..lineTo(110, 19)
        ..quadraticBezierTo(130, 7, 160, 7)
        ..lineTo(324, 7),
      2,
      .24,
    );
    stroke(
      Path()
        ..moveTo(12, 82)
        ..lineTo(94, 71)
        ..quadraticBezierTo(116, 70, 119, 81)
        ..lineTo(112, 98)
        ..lineTo(68, 108)
        ..lineTo(83, 144)
        ..lineTo(320, 144),
      3,
      .25,
    );
    stroke(
      Path()
        ..moveTo(81, 82)
        ..lineTo(110, 82),
      4,
      .5,
    );
    // Upholstery and the driver silhouette.
    stroke(
      Path()
        ..moveTo(208, 120)
        ..quadraticBezierTo(215, 116, 261, 120)
        ..quadraticBezierTo(283, 123, 287, 100)
        ..lineTo(304, 46),
      17,
      .16,
    );
    stroke(
      Path()
        ..moveTo(302, 32)
        ..lineTo(306, 19),
      16,
      .22,
    );
    stroke(
      Path()
        ..moveTo(244, 129)
        ..lineTo(244, 140),
      9,
      .18,
    );
    stroke(
      Path()
        ..moveTo(264, 63)
        ..lineTo(251, 99)
        ..quadraticBezierTo(249, 106, 237, 103)
        ..lineTo(197, 94)
        ..quadraticBezierTo(184, 92, 177, 104)
        ..lineTo(152, 134)
        ..lineTo(133, 134),
      15,
      .64,
    );
    stroke(
      Path()
        ..moveTo(262, 65)
        ..lineTo(225, 82)
        ..lineTo(182, 68),
      10,
      .64,
    );
    canvas.drawCircle(
      const Offset(271, 36),
      15,
      pen
        ..style = PaintingStyle.fill
        ..color = ink.withValues(alpha: .68),
    );
    stroke(
      Path()
        ..moveTo(188, 53)
        ..lineTo(165, 89),
      5,
      .38,
    );
    stroke(
      Path()
        ..moveTo(174, 74)
        ..lineTo(146, 85),
      4,
      .22,
    );

    void flow(bool selected, Offset origin, Offset c1, Offset c2, Offset end) {
      final active = selected && !stopped;
      final color = active ? blue : ink.withValues(alpha: .16);
      final path = Path()
        ..moveTo(origin.dx, origin.dy)
        ..cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, end.dx, end.dy);
      if (active) {
        canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 14
            ..color = blue.withValues(alpha: .28)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
        );
      }
      final flowPen = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = active ? 3 : 1.6
        ..color = color;
      canvas.drawPath(path, flowPen);
      final angle = (end - c2).direction;
      for (final delta in [-.58, .58]) {
        canvas.drawLine(
          end,
          end - Offset.fromDirection(angle + delta, 9),
          flowPen,
        );
      }
    }

    flow(
      upper,
      const Offset(68, 65),
      const Offset(86, 28),
      const Offset(144, 23),
      const Offset(211, 23),
    );
    flow(
      face,
      const Offset(123, 76),
      const Offset(166, 60),
      const Offset(181, 42),
      const Offset(242, 42),
    );
    flow(
      feet,
      const Offset(100, 105),
      const Offset(119, 103),
      const Offset(128, 112),
      const Offset(141, 120),
    );
  }

  @override
  bool shouldRepaint(ClimateAirflow old) =>
      upper != old.upper ||
      face != old.face ||
      feet != old.feet ||
      stopped != old.stopped ||
      colors != old.colors;
}
