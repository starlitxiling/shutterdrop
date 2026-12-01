import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

import '../theme/shutterdrop_theme.dart';

/// Crisp module-aligned ISO 18004 QR Code card with a pure-white 4-module
/// quiet zone and high-contrast charcoal modules for instant camera scanning.
class QrCodeView extends StatelessWidget {
  const QrCodeView({
    super.key,
    required this.payload,
    this.size = 200,
  });

  final String payload;
  final double size;

  @override
  Widget build(BuildContext context) {
    final matrix = QrCodeMatrix.encode(payload);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: ShutterDropColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ShutterDropColors.border, width: 1),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A1E1D1B),
            blurRadius: 14,
            offset: Offset(0, 4),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: CustomPaint(
        size: Size(size, size),
        painter: _QrMatrixPainter(matrix),
      ),
    );
  }
}

class _QrMatrixPainter extends CustomPainter {
  const _QrMatrixPainter(this.matrix);

  final QrCodeMatrix matrix;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = ShutterDropColors.surface,
    );

    const quiet = 4;
    final totalModules = matrix.size + quiet * 2;
    final cell = size.width / totalModules;
    final darkPaint = Paint()
      ..color = ShutterDropColors.ink
      ..isAntiAlias = false;

    for (var y = 0; y < matrix.size; y++) {
      for (var x = 0; x < matrix.size; x++) {
        if (!matrix.isDark(x, y)) continue;
        final left = (x + quiet) * cell;
        final top = (y + quiet) * cell;
        // Tiny sub-pixel overlap prevents hairline seams at non-integer DPR.
        canvas.drawRect(
          Rect.fromLTWH(left, top, cell + 0.35, cell + 0.35),
          darkPaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrMatrixPainter oldDelegate) {
    return oldDelegate.matrix.modules != matrix.modules;
  }
}
