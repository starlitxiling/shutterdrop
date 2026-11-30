import 'dart:convert';
import 'dart:typed_data';

import 'nikon_np3_parser.dart';

/// Pure-Dart parser for Adobe Lightroom / Camera Raw `.xmp` preset files.
/// Extracts core tone sliders, 8-channel HSL, and Split Toning / Color Grading
/// into a unified [NikonNp3Recipe] so it compiles straight into a 3D `CubeLut`.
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
    final vibrance = numAttr('Vibrance', scale: 0.45);
    final saturation = (numAttr('Saturation') + vibrance).clamp(-100.0, 100.0);
    final clarity = numAttr('Clarity2012');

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

    final midHue = _extractNumericAttr(xmlText, 'crs:ColorGradeMidtoneHue') ?? 0.0;
    final midSat = (_extractNumericAttr(xmlText, 'crs:ColorGradeMidtoneSat') ?? 0.0)
        .round()
        .clamp(0, 100);

    final hiHue = _extractNumericAttr(xmlText, 'crs:ColorGradeHighlightHue') ??
        _extractNumericAttr(xmlText, 'crs:SplitToningHighlightHue') ??
        0.0;
    final hiSat = (_extractNumericAttr(xmlText, 'crs:ColorGradeHighlightSat') ??
            _extractNumericAttr(xmlText, 'crs:SplitToningHighlightSaturation') ??
            0.0)
        .round()
        .clamp(0, 100);

    final blending = (_extractNumericAttr(xmlText, 'crs:ColorGradeBlending') ?? 50.0)
        .clamp(0.0, 100.0);
    final balance = (_extractNumericAttr(xmlText, 'crs:SplitToningBalance') ??
            _extractNumericAttr(xmlText, 'crs:ColorGradeBalance') ??
            0.0)
        .clamp(-100.0, 100.0);

    return NikonNp3Recipe(
      name: extractedName,
      description: 'Lightroom / ACR .XMP Preset',
      contrast: contrast,
      brightness: exposure,
      saturation: saturation,
      clarity: clarity,
      highlights: highlights,
      shadows: shadows,
      colorBlender: blender,
      shadowsWheel: Np3ColorWheel(hueDegrees: shHue % 360, chroma: shSat),
      midtonesWheel: Np3ColorWheel(hueDegrees: midHue % 360, chroma: midSat),
      highlightsWheel: Np3ColorWheel(hueDegrees: hiHue % 360, chroma: hiSat),
      gradingBlending: blending,
      gradingBalance: balance,
    );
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

  /// Built-in sample Adobe Lightroom `.xmp` preset (`Canon 粉嫩日系人像`).
  static String sampleCanonPortraitXmpText() => '''
<x:xmpmeta xmlns:x="adobe:ns:meta/">
 <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
  <rdf:Description rdf:about=""
    xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
    crs:Exposure2012="+0.25"
    crs:Contrast2012="-8"
    crs:Highlights2012="-18"
    crs:Shadows2012="+22"
    crs:Vibrance="+14"
    crs:Saturation="+4"
    crs:HueAdjustmentRed="+4"
    crs:HueAdjustmentOrange="+6"
    crs:SaturationAdjustmentOrange="+10"
    crs:LuminanceAdjustmentOrange="+18"
    crs:LuminanceAdjustmentRed="+10"
    crs:HueAdjustmentBlue="-8"
    crs:SaturationAdjustmentAqua="+12"
    crs:ColorGradeShadowHue="195"
    crs:ColorGradeShadowSat="10"
    crs:ColorGradeHighlightHue="34"
    crs:ColorGradeHighlightSat="12"
    crs:ColorGradeBlending="52">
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
