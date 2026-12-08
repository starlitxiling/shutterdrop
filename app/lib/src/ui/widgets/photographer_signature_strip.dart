import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

import '../../theme/shutterdrop_theme.dart';

/// Shared 56dp Wildlight photo-paper signature strip (Opus v0.5.1 §4.2 & §5.1).
/// Used both as the live preview header inside the Photographer Card editor
/// sheet (`路人会看到`) and as the footer strip of the QR photo-paper card.
class PhotographerSignatureStrip extends StatelessWidget {
  const PhotographerSignatureStrip({
    super.key,
    required this.card,
    this.rightTop = '',
    this.rightBottom = '',
    this.showPaperBackground = false,
  });

  final PhotographerCard card;
  final String rightTop;
  final String rightBottom;
  final bool showPaperBackground;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final hasCustomCard = card.hasVisibleContent;
    final leftTitle = hasCustomCard
        ? (card.displayName.trim().isNotEmpty
            ? card.displayName.trim()
            : 'ShutterDrop')
        : 'ShutterDrop';
    final leftSubtitle = hasCustomCard
        ? [
            if (card.platform.trim().isNotEmpty) card.platform.trim(),
            if (card.formattedHandle.isNotEmpty) card.formattedHandle,
          ].join(' ')
        : '扫码保存照片';

    final content = SizedBox(
      height: 56,
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  leftTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    fontFamilyFallback: ShutterDropPalette.serifFontFallback,
                    color: Color(0xFF1A1A1A),
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  leftSubtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w500,
                    fontFamily: 'monospace',
                    color: Color(0xFF767676),
                  ),
                ),
              ],
            ),
          ),
          if (rightTop.isNotEmpty || rightBottom.isNotEmpty) ...[
            Container(
              width: 1,
              height: 30,
              margin: const EdgeInsets.symmetric(horizontal: 10),
              color: const Color(0xFFDDDDDD),
            ),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (rightTop.isNotEmpty)
                    Text(
                      rightTop,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        fontFamily: 'monospace',
                        color: Color(0xFF1A1A1A),
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  if (rightBottom.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      rightBottom,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 9.5,
                        color: Color(0xFF767676),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );

    if (!showPaperBackground) {
      return content;
    }

    final paperColor =
        c.isDark ? const Color(0xFFF3EDE0) : const Color(0xFFFFFDF8);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: paperColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: c.isDark
              ? ShutterDropPalette.ember.withValues(alpha: 0.28)
              : const Color(0x1818211A),
        ),
      ),
      child: content,
    );
  }
}
