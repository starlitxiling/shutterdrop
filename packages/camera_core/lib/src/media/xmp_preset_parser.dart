import 'dart:convert';
import 'dart:typed_data';

import 'nikon_np3_parser.dart';

/// Pure-Dart parser for Adobe Lightroom / Camera Raw `.xmp` preset files.
/// Extracts tone sliders (exposure, contrast, highlights, shadows, whites, blacks),
/// white balance (temperature / tint), monochrome grayscale mode + channel mixers,
/// 8-channel HSL, RGB & master point curves, and 3-way Color Grading into a
/// unified [NikonNp3Recipe] compiled lazily into a 33³ tetrahedral 3D `CubeLut`.
abstract final class XmpPresetParser {
  static bool looksLikeXmp(Uint8List bytes, {String? filename}) {
    if (filename != null && filename.toLowerCase().endsWith('.xmp')) {
      return bytes.length >= 20;
    }
    if (bytes.length < 24) return false;
    final headLen = bytes.length > 512 ? 512 : bytes.length;
    final head = utf8.decode(bytes.sublist(0, headLen), allowMalformed: true);
    return head.contains('<x:xmpmeta') || head.contains('crs:');
  }

  static NikonNp3Recipe parse(String xmlText, {String? fallbackName}) {
    if (!xmlText.contains('crs:') && !xmlText.contains('xmpmeta')) {
      throw const FormatException('Not a valid Lightroom / Camera Raw .xmp preset');
    }

    final cleanFallback = _stripExtension(fallbackName ?? 'Lightroom .XMP');
    final extractedName = _extractPresetTitle(xmlText) ?? cleanFallback;

    double numAttr(String name, {double scale = 1.0, double maxAbs = 100.0}) {
      final v = _extractNumericAttr(xmlText, 'crs:$name');
      if (v == null) return 0.0;
      return (v * scale).clamp(-maxAbs, maxAbs);
    }

    final exposure = numAttr('Exposure2012', scale: 28.0);
    final contrast = numAttr('Contrast2012');
    final highlights = numAttr('Highlights2012');
    final shadows = numAttr('Shadows2012');
    final whites = numAttr('Whites2012');
    final blacks = numAttr('Blacks2012');
    final vibrance = numAttr('Vibrance', scale: 0.45);
    final saturation = (numAttr('Saturation') + vibrance).clamp(-100.0, 100.0);
    final clarity = numAttr('Clarity2012');

    // Relative White Balance: prefer IncrementalTemperature/Tint (-100..100),
    // fallback to absolute Kelvin Temperature (baseline 5500K) & Tint.
    final incTemp = _extractNumericAttr(xmlText, 'crs:IncrementalTemperature');
    final absTemp = _extractNumericAttr(xmlText, 'crs:Temperature');
    final temperature = (incTemp ??
            (absTemp != null ? ((absTemp - 5500.0) / 45.0) : 0.0))
        .clamp(-100.0, 100.0);

    final incTint = _extractNumericAttr(xmlText, 'crs:IncrementalTint');
    final absTint = _extractNumericAttr(xmlText, 'crs:Tint');
    final tint = (incTint ?? absTint ?? 0.0).clamp(-100.0, 100.0);

    // Grayscale mode (`crs:ConvertToGrayscale="True"`) + GrayMixer channel weights.
    final convertGray = _extractBoolAttr(xmlText, 'crs:ConvertToGrayscale');
    (double, double, double)? monoWeights;
    if (convertGray) {
      final gmR = numAttr('GrayMixerRed', scale: 0.0025);
      final gmO = numAttr('GrayMixerOrange', scale: 0.0018);
      final gmY = numAttr('GrayMixerYellow', scale: 0.0018);
      final gmG = numAttr('GrayMixerGreen', scale: 0.0028);
      final gmA = numAttr('GrayMixerAqua', scale: 0.0015);
      final gmB = numAttr('GrayMixerBlue', scale: 0.0022);
      final wR = (0.2126 + gmR + gmO * 0.7 + gmY * 0.3).clamp(0.05, 0.80);
      final wG = (0.7152 + gmG + gmY * 0.5 + gmO * 0.3 + gmA * 0.4)
          .clamp(0.10, 0.85);
      final wB = (0.0722 + gmB + gmA * 0.5).clamp(0.02, 0.55);
      final sum = wR + wG + wB;
      monoWeights = (wR / sum, wG / sum, wB / sum);
    }

    const channelMap = <String, String>{
      'red': 'Red',
      'orange': 'Orange',
      'yellow': 'Yellow',
      'green': 'Green',
      'cyan': 'Aqua',
      'blue': 'Blue',
      'purple': 'Purple',
      'magenta': 'Magenta',
    };

    final blender = <String, Np3ColorChannelAdj>{};
    for (final entry in channelMap.entries) {
      final xmpCh = entry.value;
      final hue = (_extractNumericAttr(xmlText, 'crs:HueAdjustment$xmpCh') ?? 0)
          .round()
          .clamp(-100, 100);
      final sat =
          (_extractNumericAttr(xmlText, 'crs:SaturationAdjustment$xmpCh') ?? 0)
              .round()
              .clamp(-100, 100);
      final lum =
          (_extractNumericAttr(xmlText, 'crs:LuminanceAdjustment$xmpCh') ?? 0)
              .round()
              .clamp(-100, 100);
      final adj = Np3ColorChannelAdj(hue: hue, chroma: sat, brightness: lum);
      if (!adj.isNeutral) {
        blender[entry.key] = adj;
      }
    }

    final shHue = _extractNumericAttr(xmlText, 'crs:ColorGradeShadowHue') ??
        _extractNumericAttr(xmlText, 'crs:SplitToningShadowHue') ??
        0.0;
    final shSat = (_extractNumericAttr(xmlText, 'crs:ColorGradeShadowSat') ??
            _extractNumericAttr(xmlText, 'crs:SplitToningShadowSaturation') ??
            0.0)
        .round()
        .clamp(0, 100);
    final shLum = (_extractNumericAttr(xmlText, 'crs:ColorGradeShadowLum') ?? 0.0)
        .round()
        .clamp(-100, 100);

    final midHue = _extractNumericAttr(xmlText, 'crs:ColorGradeMidtoneHue') ?? 0.0;
    final midSat = (_extractNumericAttr(xmlText, 'crs:ColorGradeMidtoneSat') ?? 0.0)
        .round()
        .clamp(0, 100);
    final midLum = (_extractNumericAttr(xmlText, 'crs:ColorGradeMidtoneLum') ?? 0.0)
        .round()
        .clamp(-100, 100);

    final hiHue = _extractNumericAttr(xmlText, 'crs:ColorGradeHighlightHue') ??
        _extractNumericAttr(xmlText, 'crs:SplitToningHighlightHue') ??
        0.0;
    final hiSat = (_extractNumericAttr(xmlText, 'crs:ColorGradeHighlightSat') ??
            _extractNumericAttr(xmlText, 'crs:SplitToningHighlightSaturation') ??
            0.0)
        .round()
        .clamp(0, 100);
    final hiLum =
        (_extractNumericAttr(xmlText, 'crs:ColorGradeHighlightLum') ?? 0.0)
            .round()
            .clamp(-100, 100);

    final blending = (_extractNumericAttr(xmlText, 'crs:ColorGradeBlending') ?? 50.0)
        .clamp(0.0, 100.0);
    final balance = (_extractNumericAttr(xmlText, 'crs:SplitToningBalance') ??
            _extractNumericAttr(xmlText, 'crs:ColorGradeBalance') ??
            0.0)
        .clamp(-100.0, 100.0);

    final masterCurve = _extractCurvePoints(xmlText, 'crs:ToneCurvePV2012');
    final redCurve = _extractCurvePoints(xmlText, 'crs:ToneCurvePV2012Red');
    final greenCurve = _extractCurvePoints(xmlText, 'crs:ToneCurvePV2012Green');
    final blueCurve = _extractCurvePoints(xmlText, 'crs:ToneCurvePV2012Blue');

    return NikonNp3Recipe(
      name: extractedName,
      description: 'Lightroom / ACR .XMP Preset',
      contrast: contrast,
      brightness: exposure,
      saturation: convertGray ? -100.0 : saturation,
      clarity: clarity,
      highlights: highlights,
      shadows: shadows,
      whites: whites,
      blacks: blacks,
      temperature: temperature,
      tint: tint,
      isMonochrome: convertGray,
      monochromeWeights: monoWeights,
      colorBlender: blender,
      shadowsWheel: Np3ColorWheel(
        hueDegrees: shHue % 360,
        chroma: shSat,
        brightness: shLum,
      ),
      midtonesWheel: Np3ColorWheel(
        hueDegrees: midHue % 360,
        chroma: midSat,
        brightness: midLum,
      ),
      highlightsWheel: Np3ColorWheel(
        hueDegrees: hiHue % 360,
        chroma: hiSat,
        brightness: hiLum,
      ),
      gradingBlending: blending,
      gradingBalance: balance,
      toneCurvePoints: masterCurve,
      redCurvePoints: redCurve,
      greenCurvePoints: greenCurve,
      blueCurvePoints: blueCurve,
    );
  }

  static List<(double, double)> _extractCurvePoints(String xml, String tag) {
    final escaped = RegExp.escape(tag);
    final block = RegExp(
      '<$escaped[^>]*>(.*?)</$escaped>',
      dotAll: true,
    ).firstMatch(xml);
    if (block == null) return const <(double, double)>[];
    final body = block.group(1) ?? '';
    final pts = <(double, double)>[];
    for (final m in RegExp(r'<rdf:li[^>]*>\s*([0-9.]+)\s*,\s*([0-9.]+)\s*</rdf:li>')
        .allMatches(body)) {
      final x = double.tryParse(m.group(1)!);
      final y = double.tryParse(m.group(2)!);
      if (x != null && y != null) {
        pts.add(((x / 255.0).clamp(0.0, 1.0), (y / 255.0).clamp(0.0, 1.0)));
      }
    }
    return pts.length >= 2 ? pts : const <(double, double)>[];
  }

  static bool _extractBoolAttr(String xml, String attr) {
    final escaped = RegExp.escape(attr);
    final match = RegExp('$escaped="([^"]+)"', caseSensitive: false)
        .firstMatch(xml);
    if (match != null) {
      return match.group(1)?.trim().toLowerCase() == 'true';
    }
    final tagMatch = RegExp('<$escaped>([^<]+)</$escaped>', caseSensitive: false)
        .firstMatch(xml);
    if (tagMatch != null) {
      return tagMatch.group(1)?.trim().toLowerCase() == 'true';
    }
    return false;
  }

  static String? _extractPresetTitle(String xml) {
    final nameBlock = RegExp(
      r'<crs:Name[^>]*>.*?<rdf:li[^>]*>([^<]+)</rdf:li>',
      dotAll: true,
    ).firstMatch(xml);
    if (nameBlock != null) {
      final text = nameBlock.group(1)?.trim();
      if (text != null && text.isNotEmpty) return text;
    }
    final attrMatch = RegExp(r'crs:PresetName="([^"]+)"').firstMatch(xml);
    if (attrMatch != null) {
      final text = attrMatch.group(1)?.trim();
      if (text != null && text.isNotEmpty) return text;
    }
    return null;
  }

  static double? _extractNumericAttr(String xml, String attr) {
    final escaped = RegExp.escape(attr);
    final match = RegExp('$escaped="([+-]?[0-9]+(?:\\.[0-9]+)?)"').firstMatch(xml);
    if (match != null) {
      return double.tryParse(match.group(1)!);
    }
    final tagMatch = RegExp('<$escaped>([+-]?[0-9]+(?:\\.[0-9]+)?)</$escaped>').firstMatch(xml);
    if (tagMatch != null) {
      return double.tryParse(tagMatch.group(1)!);
    }
    return null;
  }

  static String _stripExtension(String name) {
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  /// Built-in sample Adobe Lightroom `.xmp` preset (`Canon 日系粉嫩人像`).
  /// Uses negative Orange hue (`-4`) + negative Yellow chroma (`-12`) for true
  /// rosy-peach Asian skin tones without yellowing.
  static String sampleCanonPortraitXmpText() => '''
<x:xmpmeta xmlns:x="adobe:ns:meta/">
 <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
  <rdf:Description rdf:about=""
    xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
    crs:Exposure2012="+0.20"
    crs:Contrast2012="-6"
    crs:Highlights2012="-16"
    crs:Shadows2012="+18"
    crs:Vibrance="+10"
    crs:Saturation="+2"
    crs:HueAdjustmentRed="+2"
    crs:HueAdjustmentOrange="-4"
    crs:SaturationAdjustmentOrange="-2"
    crs:LuminanceAdjustmentOrange="+18"
    crs:HueAdjustmentYellow="-6"
    crs:SaturationAdjustmentYellow="-12"
    crs:LuminanceAdjustmentYellow="+8"
    crs:LuminanceAdjustmentRed="+8"
    crs:HueAdjustmentBlue="-8"
    crs:SaturationAdjustmentAqua="+10"
    crs:ColorGradeHighlightHue="12"
    crs:ColorGradeHighlightSat="6"
    crs:ColorGradeBlending="48">
   <crs:Name>
    <rdf:Alt>
     <rdf:li xml:lang="x-default">Canon 日系粉嫩人像</rdf:li>
    </rdf:Alt>
   </crs:Name>
  </rdf:Description>
 </rdf:RDF>
</x:xmpmeta>
''';
}
