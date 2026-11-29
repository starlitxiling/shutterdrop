import 'package:zbridge_native/zbridge_native.dart';

/// Persists transferred `dedupKey`s so already-imported shots on SD cards
/// are highlighted and skipped during one-tap "全选未传".
class TransferLedger {
  static const _storageKey = 'zbridge_transferred_keys_v1';

  final Set<String> _keys = <String>{};
  bool _loaded = false;

  Set<String> get keys => Set<String>.unmodifiable(_keys);

  bool contains(String dedupKey) => _keys.contains(dedupKey);

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final list = await ZBridgeNative.instance.getStringList(_storageKey);
      _keys.addAll(list);
    } catch (_) {
      // Safe no-op on Web/tests without native plugin channel.
    }
  }

  Future<void> markTransferred(String dedupKey) async {
    _keys.add(dedupKey);
    try {
      await ZBridgeNative.instance.setStringList(
        _storageKey,
        _keys.toList(growable: false),
      );
    } catch (_) {}
  }

  Future<void> clear() async {
    _keys.clear();
    try {
      await ZBridgeNative.instance.setStringList(_storageKey, const []);
    } catch (_) {}
  }
}
