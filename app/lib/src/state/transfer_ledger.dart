import 'package:shutterdrop_native/shutterdrop_native.dart';

/// Persists transferred and star-picked (`精选`) `dedupKey`s across reconnects.
class TransferLedger {
  TransferLedger({ShutterDropNative? native})
      : _native = native ?? ShutterDropNative.instance;

  static const _transferredKey = 'shutterdrop_transferred_keys_v1';
  static const _preview2kKey = 'shutterdrop_preview2k_keys_v1';
  static const _pickedKey = 'shutterdrop_picked_keys_v1';

  final ShutterDropNative _native;
  final Set<String> _transferred = <String>{};
  final Set<String> _preview2k = <String>{};
  final Set<String> _picked = <String>{};
  bool _loaded = false;

  Set<String> get keys => Set.unmodifiable(_transferred);
  Set<String> get preview2kKeys => Set.unmodifiable(_preview2k);
  Set<String> get pickedKeys => Set.unmodifiable(_picked);

  bool contains(String dedupKey) => _transferred.contains(dedupKey);
  bool containsPreview2k(String dedupKey) => _preview2k.contains(dedupKey);
  bool isPicked(String dedupKey) => _picked.contains(dedupKey);

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      _transferred.addAll(await _native.getStringList(_transferredKey));
      _preview2k.addAll(await _native.getStringList(_preview2kKey));
      _picked.addAll(await _native.getStringList(_pickedKey));
    } catch (_) {
      // Safe no-op on Web/tests without native plugin channel.
    }
  }

  Future<void> markTransferred(String dedupKey) async {
    _transferred.add(dedupKey);
    try {
      await _native.setStringList(
        _transferredKey,
        _transferred.toList(growable: false),
      );
    } catch (_) {}
  }

  Future<void> markPreview2kTransferred(String dedupKey) async {
    _preview2k.add(dedupKey);
    try {
      await _native.setStringList(
        _preview2kKey,
        _preview2k.toList(growable: false),
      );
    } catch (_) {}
  }

  Future<void> setPicked(String dedupKey, bool picked) async {
    if (picked) {
      _picked.add(dedupKey);
    } else {
      _picked.remove(dedupKey);
    }
    try {
      await _native.setStringList(
        _pickedKey,
        _picked.toList(growable: false),
      );
    } catch (_) {}
  }

  Future<void> clear() async {
    _transferred.clear();
    _preview2k.clear();
    _picked.clear();
    try {
      await _native.setStringList(_transferredKey, const []);
      await _native.setStringList(_preview2kKey, const []);
      await _native.setStringList(_pickedKey, const []);
    } catch (_) {}
  }
}
