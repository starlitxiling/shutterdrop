import 'dart:convert';

import 'package:camera_core/camera_core.dart';
import 'package:flutter/foundation.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

class _StoredLutRecord {
  const _StoredLutRecord({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.category,
    this.sourceBrand,
    this.cubeText,
    this.recipeJson,
  });

  final String id;
  final String name;
  final String subtitle;
  final String category;
  final CameraBrand? sourceBrand;
  final String? cubeText;
  final Map<String, Object?>? recipeJson;

  String toJsonString() => jsonEncode(<String, Object?>{
        'id': id,
        'name': name,
        'subtitle': subtitle,
        'category': category,
        if (sourceBrand != null) 'sourceBrand': sourceBrand!.name,
        if (recipeJson != null) 'recipeJson': recipeJson,
        if (cubeText != null && cubeText!.isNotEmpty) 'cubeText': cubeText,
      });

  static CameraBrand? _parseCameraBrand(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    for (final brand in CameraBrand.values) {
      if (brand.name == raw) return brand;
    }
    return null;
  }

  static _StoredLutRecord? tryParse(String raw) {
    try {
      final map = jsonDecode(raw);
      if (map is! Map) return null;
      final id = map['id']?.toString() ?? '';
      final name = map['name']?.toString() ?? '';
      final subtitle = map['subtitle']?.toString() ?? '';
      final rawCategory = map['category']?.toString().trim() ?? '';
      final category = rawCategory.isNotEmpty ? rawCategory : '自定义';
      final sourceBrand = _parseCameraBrand(map['sourceBrand']?.toString());
      final rawRecipe = map['recipeJson'];
      final recipeJson =
          rawRecipe is Map ? rawRecipe.cast<String, Object?>() : null;
      final cubeText = map['cubeText']?.toString();
      final hasCube = cubeText != null && cubeText.isNotEmpty;
      if (id.isEmpty || name.isEmpty || (recipeJson == null && !hasCube)) {
        return null;
      }
      return _StoredLutRecord(
        id: id,
        name: name,
        subtitle: subtitle,
        category: category,
        sourceBrand: sourceBrand,
        cubeText: hasCube ? cubeText : null,
        recipeJson: recipeJson,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Manages built-in photographic presets and user-imported `.cube`, `.NP3`, and `.xmp` presets.
class FilterLibraryController extends ChangeNotifier {
  FilterLibraryController({ShutterDropNative? native})
      : _native = native ?? ShutterDropNative.instance;

  static const _prefsKey = 'shutterdrop_custom_luts_v1';

  final ShutterDropNative _native;
  final List<ColorFilterPreset> _customPresets = <ColorFilterPreset>[];
  final List<_StoredLutRecord> _storedRecords = <_StoredLutRecord>[];
  final List<String> _preservedRawRecords = <String>[];

  String _activeId = BuiltInFilterPresets.original.id;
  String _selectedCategory = '全部';
  double _intensity = 1.0;
  bool _applyFilterOnExport = true;
  bool _crossBrandMatch = true;
  bool _loaded = false;
  Future<void>? _loadFuture;
  String? _lastError;

  List<ColorFilterPreset> get presets => <ColorFilterPreset>[
        ...BuiltInFilterPresets.all,
        ..._customPresets,
      ];

  List<ColorFilterPreset> get filteredPresets {
    if (_selectedCategory == '全部') return presets;
    final list = presets.where((p) {
      if (p.id == BuiltInFilterPresets.original.id) return true;
      if (_selectedCategory == '自定义') return p.isCustom;
      if (_selectedCategory == '大师·拍景') {
        return p.category == '大师·拍景' || p.id == 'nature_by_links';
      }
      if (_selectedCategory == '大师·拍人') {
        return p.category == '大师·拍人' ||
            p.id == 'canon_portrait_pink' ||
            p.id == 'hasselblad_portrait';
      }
      return p.category == _selectedCategory;
    }).toList(growable: false);
    return list;
  }

  List<ColorFilterPreset> get customPresets =>
      List<ColorFilterPreset>.unmodifiable(_customPresets);

  String get selectedCategory => _selectedCategory;

  ColorFilterPreset get activePreset {
    for (final p in presets) {
      if (p.id == _activeId) return p;
    }
    return BuiltInFilterPresets.original;
  }

  double get intensity => _intensity;
  bool get applyFilterOnExport => _applyFilterOnExport;
  bool get crossBrandMatch => _crossBrandMatch;
  bool get isLoaded => _loaded;
  String? get lastError => _lastError;

  ColorFilterPreset? get exportPreset =>
      _applyFilterOnExport ? activePreset : BuiltInFilterPresets.original;

  Future<void> init() {
    if (_loaded) return Future<void>.value();
    final inflight = _loadFuture;
    if (inflight != null) return inflight;
    final future = _loadInternal();
    _loadFuture = future;
    return future;
  }

  Future<void> _loadInternal() async {
    try {
      final rawList = await _native.getStringListStrict(_prefsKey);
      _customPresets.clear();
      _storedRecords.clear();
      _preservedRawRecords.clear();
      for (final raw in rawList) {
        final rec = _StoredLutRecord.tryParse(raw);
        if (rec == null) {
          _preservedRawRecords.add(raw);
          continue;
        }
        try {
          final resolvedSourceBrand = rec.sourceBrand ??
              ((rec.id.startsWith('np3_') || rec.category == '尼康云创 .NP3')
                  ? CameraBrand.nikon
                  : null);
          final accentHex = rec.category == '尼康云创 .NP3'
              ? 0xFFFFD100
              : (rec.id.startsWith('xmp_') ? 0xFF38BDF8 : 0xFFFF6B35);
          if (rec.recipeJson != null) {
            final recipe = NikonNp3Recipe.fromJson(rec.recipeJson!);
            _storedRecords.add(rec);
            _customPresets.add(
              ColorFilterPreset(
                id: rec.id,
                name: rec.name,
                subtitle: rec.subtitle,
                category: rec.category,
                sourceBrand: resolvedSourceBrand,
                isCustom: true,
                recipe: recipe,
                recipeLutSize: 33,
                accentHex: accentHex,
              ),
            );
          } else if (rec.cubeText != null) {
            final lut = CubeLut.parse(rec.cubeText!, fallbackTitle: rec.name);
            _storedRecords.add(rec);
            _customPresets.add(
              ColorFilterPreset(
                id: rec.id,
                name: rec.name,
                subtitle: rec.subtitle,
                category: rec.category,
                sourceBrand: resolvedSourceBrand,
                isCustom: true,
                lut: lut,
                accentHex: accentHex,
              ),
            );
          } else {
            _preservedRawRecords.add(raw);
          }
        } catch (e) {
          // Preserve unparseable or future-version stored records verbatim so
          // subsequent saves never drop user data.
          debugPrint('ShutterDrop preserved unreadable custom LUT record: $e');
          _preservedRawRecords.add(raw);
        }
      }
      _loaded = true;
      _lastError = null;
      if (_customPresets.isNotEmpty) {
        notifyListeners();
      }
    } catch (e) {
      // Leave `_loaded = false` so we never overwrite unread storage with a
      // partial in-memory list.
      _lastError = '读取自定义配方失败: $e';
      debugPrint('ShutterDrop load custom LUTs failed: $e');
      notifyListeners();
    } finally {
      _loadFuture = null;
    }
  }

  Future<bool> _ensureLoadedForWrite() async {
    if (!_loaded) {
      await init();
    }
    if (!_loaded) {
      _lastError ??= '读取自定义配方失败，已阻止覆盖存储';
      notifyListeners();
      return false;
    }
    return true;
  }

  void selectPreset(String id) {
    _activeId = id;
    _lastError = null;
    notifyListeners();
  }

  void setSelectedCategory(String category) {
    _selectedCategory = category;
    notifyListeners();
  }

  void setIntensity(double value) {
    _intensity = value.clamp(0.0, 1.0);
    notifyListeners();
  }

  void setApplyFilterOnExport(bool value) {
    _applyFilterOnExport = value;
    notifyListeners();
  }

  void setCrossBrandMatch(bool value) {
    _crossBrandMatch = value;
    notifyListeners();
  }

  Future<ColorFilterPreset?> importCubeText(
    String cubeText, {
    String? customName,
    String? filename,
  }) async {
    _lastError = null;
    if (!await _ensureLoadedForWrite()) {
      return null;
    }
    final ColorFilterPreset preset;
    final _StoredLutRecord record;
    final String id;
    try {
      final fallback = _stripCubeExt(filename ?? 'Custom LUT');
      final lut = CubeLut.parse(cubeText, fallbackTitle: fallback);
      final cleanName = (customName != null && customName.trim().isNotEmpty)
          ? customName.trim()
          : lut.title;
      id = 'lut_${DateTime.now().microsecondsSinceEpoch}';
      final subtitle =
          '${lut.is3d ? '3D' : '1D'} LUT · ${lut.size}${lut.is3d ? '³' : ''}';

      preset = ColorFilterPreset(
        id: id,
        name: cleanName,
        subtitle: subtitle,
        category: '自定义 LUT',
        isCustom: true,
        lut: lut,
        accentHex: 0xFFFF6B35,
      );
      record = _StoredLutRecord(
        id: id,
        name: cleanName,
        subtitle: subtitle,
        category: preset.category,
        cubeText: cubeText,
      );
    } catch (e) {
      _lastError = '解析 .cube 文件失败: $e';
      notifyListeners();
      return null;
    }

    final prevActiveId = _activeId;
    _customPresets.add(preset);
    _storedRecords.add(record);
    _activeId = id;
    try {
      await _persist();
    } catch (e) {
      _customPresets.removeWhere((p) => p.id == id);
      _storedRecords.removeWhere((r) => r.id == id);
      _activeId = prevActiveId;
      ColorFilterPreset.evictCachedLut(id);
      _lastError = '保存自定义配方失败: $e';
      notifyListeners();
      return null;
    }
    notifyListeners();
    return preset;
  }

  Future<ColorFilterPreset?> importCubeFromDevice() async {
    return importFilterFromDevice();
  }

  Future<ColorFilterPreset?> importFilterFromDevice() async {
    _lastError = null;
    final picked = await _native.pickBinaryFile(
      extensions: const ['np3', 'ncp', 'xmp', 'cube'],
    );
    if (picked == null) {
      return null;
    }
    if (NikonNp3Parser.looksLikeNp3(picked.bytes, filename: picked.filename)) {
      return importNp3Bytes(picked.bytes, filename: picked.filename);
    }
    if (XmpPresetParser.looksLikeXmp(picked.bytes, filename: picked.filename)) {
      try {
        final xmlText = utf8.decode(picked.bytes);
        return await importXmpText(xmlText, filename: picked.filename);
      } catch (e) {
        _lastError = '解析 Lightroom .xmp 失败: $e';
        notifyListeners();
        return null;
      }
    }
    try {
      final text = utf8.decode(picked.bytes);
      return await importCubeText(text, filename: picked.filename);
    } catch (e) {
      _lastError = '无法识别该滤镜文件（支持 .NP3 / .xmp / .cube）: $e';
      notifyListeners();
      return null;
    }
  }

  Future<ColorFilterPreset?> importXmpText(
    String xmlText, {
    String? customName,
    String? filename,
  }) async {
    _lastError = null;
    if (!await _ensureLoadedForWrite()) {
      return null;
    }
    final ColorFilterPreset preset;
    final _StoredLutRecord record;
    final String id;
    try {
      final recipe = XmpPresetParser.parse(xmlText, fallbackName: filename);
      final cleanName = (customName != null && customName.trim().isNotEmpty)
          ? customName.trim()
          : recipe.name;
      id = 'xmp_${DateTime.now().microsecondsSinceEpoch}';
      const subtitle = 'Lightroom .XMP · 全品牌通用';

      // Store compact recipe JSON (~400B) and compile lazily into a 33³ tetrahedral LUT!
      preset = ColorFilterPreset(
        id: id,
        name: cleanName,
        subtitle: subtitle,
        category: '自定义',
        isCustom: true,
        recipe: recipe,
        recipeLutSize: 33,
        accentHex: 0xFF38BDF8,
      );
      record = _StoredLutRecord(
        id: id,
        name: cleanName,
        subtitle: subtitle,
        category: preset.category,
        recipeJson: recipe.toJson(),
      );
    } catch (e) {
      _lastError = '解析 Lightroom .xmp 失败: $e';
      notifyListeners();
      return null;
    }

    final prevActiveId = _activeId;
    _customPresets.add(preset);
    _storedRecords.add(record);
    _activeId = id;
    try {
      await _persist();
    } catch (e) {
      _customPresets.removeWhere((p) => p.id == id);
      _storedRecords.removeWhere((r) => r.id == id);
      _activeId = prevActiveId;
      ColorFilterPreset.evictCachedLut(id);
      _lastError = '保存自定义配方失败: $e';
      notifyListeners();
      return null;
    }
    notifyListeners();
    return preset;
  }

  Future<ColorFilterPreset?> importSampleXmpCanonPortrait() {
    return importXmpText(
      XmpPresetParser.sampleCanonPortraitXmpText(),
      filename: 'Canon_Portrait.xmp',
    );
  }

  Future<ColorFilterPreset?> importNp3Bytes(
    Uint8List bytes, {
    String? customName,
    String? filename,
  }) async {
    _lastError = null;
    if (!await _ensureLoadedForWrite()) {
      return null;
    }
    final ColorFilterPreset preset;
    final _StoredLutRecord record;
    final String id;
    try {
      final recipe = NikonNp3Parser.parse(bytes, fallbackName: filename);
      final cleanName = (customName != null && customName.trim().isNotEmpty)
          ? customName.trim()
          : recipe.name;
      id = 'np3_${DateTime.now().microsecondsSinceEpoch}';
      const subtitle = '尼康云创 .NP3 · 灵活色彩';

      // Store compact recipe JSON (~400B) and compile lazily into a 33³ tetrahedral LUT!
      preset = ColorFilterPreset(
        id: id,
        name: cleanName,
        subtitle: subtitle,
        category: '尼康云创 .NP3',
        sourceBrand: CameraBrand.nikon,
        isCustom: true,
        recipe: recipe,
        recipeLutSize: 33,
        accentHex: 0xFFFFD100,
      );
      record = _StoredLutRecord(
        id: id,
        name: cleanName,
        subtitle: subtitle,
        category: preset.category,
        sourceBrand: CameraBrand.nikon,
        recipeJson: recipe.toJson(),
      );
    } catch (e) {
      _lastError = '解析尼康云创 .NP3 失败: $e';
      notifyListeners();
      return null;
    }

    final prevActiveId = _activeId;
    _customPresets.add(preset);
    _storedRecords.add(record);
    _activeId = id;
    try {
      await _persist();
    } catch (e) {
      _customPresets.removeWhere((p) => p.id == id);
      _storedRecords.removeWhere((r) => r.id == id);
      _activeId = prevActiveId;
      ColorFilterPreset.evictCachedLut(id);
      _lastError = '保存自定义配方失败: $e';
      notifyListeners();
      return null;
    }
    notifyListeners();
    return preset;
  }

  Future<ColorFilterPreset?> importSampleNp3Links() {
    return importNp3Bytes(
      BuiltInFilterPresets.sampleNatureByLinksNp3Bytes(),
      filename: 'Nature_by_Links.NP3',
    );
  }

  Future<ColorFilterPreset?> importSampleCube({bool warm = false}) {
    final text = warm
        ? BuiltInFilterPresets.sampleWarmFilmCubeText()
        : BuiltInFilterPresets.sampleTokyoCubeText();
    return importCubeText(
      text,
      customName: warm ? '京都暖调 3D' : '东京青橙 3D',
    );
  }

  Future<void> removeCustomPreset(String id) async {
    _lastError = null;
    if (!await _ensureLoadedForWrite()) {
      return;
    }
    final prevPresets = List<ColorFilterPreset>.from(_customPresets);
    final prevRecords = List<_StoredLutRecord>.from(_storedRecords);
    final prevActiveId = _activeId;
    _customPresets.removeWhere((p) => p.id == id);
    _storedRecords.removeWhere((r) => r.id == id);
    if (_activeId == id) {
      _activeId = BuiltInFilterPresets.original.id;
    }
    try {
      await _persist();
    } catch (e) {
      _customPresets
        ..clear()
        ..addAll(prevPresets);
      _storedRecords
        ..clear()
        ..addAll(prevRecords);
      _activeId = prevActiveId;
      _lastError = '删除自定义配方失败: $e';
      notifyListeners();
      return;
    }
    ColorFilterPreset.evictCachedLut(id);
    notifyListeners();
  }

  Future<void> _persist() async {
    if (!_loaded) {
      throw StateError('自定义配方尚未完成读取，已阻止覆盖存储');
    }
    final payload = <String>[
      ..._preservedRawRecords,
      ..._storedRecords.map((r) => r.toJsonString()),
    ];
    await _native.setStringListStrict(_prefsKey, payload);
  }

  static String _stripCubeExt(String name) {
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }
}
