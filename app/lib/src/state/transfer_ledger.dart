import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

/// Storage backend contract for [TransferLedger], enabling deterministic
/// fault-injection adapters in DST while defaulting to
/// [ShutterDropNative.getStringListStrict] / [ShutterDropNative.setStringListStrict].
abstract interface class TransferLedgerStorage {
  Future<List<String>> readBucket(String key);
  Future<void> writeBucket(String key, List<String> values);
}

class _NativeTransferLedgerStorage implements TransferLedgerStorage {
  const _NativeTransferLedgerStorage(this._native);

  final ShutterDropNative _native;

  @override
  Future<List<String>> readBucket(String key) =>
      _native.getStringListStrict(key);

  @override
  Future<void> writeBucket(String key, List<String> values) =>
      _native.setStringListStrict(key, values);
}

/// Persists transferred, fast-2K, and star-picked (`精选`) `dedupKey`s across
/// reconnects with per-bucket lazy load merging, serialized async mutations,
/// and persist-before-commit crash safety.
class TransferLedger {
  TransferLedger({
    ShutterDropNative? native,
    TransferLedgerStorage? storage,
  }) : _storage = storage ??
            _NativeTransferLedgerStorage(native ?? ShutterDropNative.instance);

  static const String transferredStorageKey = 'shutterdrop_transferred_keys_v1';
  static const String preview2kStorageKey = 'shutterdrop_preview2k_keys_v1';
  static const String pickedStorageKey = 'shutterdrop_picked_keys_v1';

  static const List<String> _allKeys = <String>[
    transferredStorageKey,
    preview2kStorageKey,
    pickedStorageKey,
  ];

  final TransferLedgerStorage _storage;
  final Set<String> _transferred = <String>{};
  final Set<String> _preview2k = <String>{};
  final Set<String> _picked = <String>{};
  final Set<String> _loadedBuckets = <String>{};
  final Map<String, Future<void>> _inflightBucketLoads =
      <String, Future<void>>{};
  final Map<String, int> _bucketGen = <String, int>{};

  Future<void> _mutationQueue = Future<void>.value();
  String? _lastPersistenceError;

  Set<String> get keys => Set.unmodifiable(_transferred);
  Set<String> get preview2kKeys => Set.unmodifiable(_preview2k);
  Set<String> get pickedKeys => Set.unmodifiable(_picked);
  bool get isLoaded => _loadedBuckets.length == _allKeys.length;
  bool isBucketLoaded(String key) => _loadedBuckets.contains(key);
  String? get lastPersistenceError => _lastPersistenceError;

  bool contains(String dedupKey) => _transferred.contains(dedupKey);
  bool containsPreview2k(String dedupKey) => _preview2k.contains(dedupKey);
  bool isPicked(String dedupKey) => _picked.contains(dedupKey);

  Set<String> _setForBucket(String key) => switch (key) {
        transferredStorageKey => _transferred,
        preview2kStorageKey => _preview2k,
        pickedStorageKey => _picked,
        _ => throw ArgumentError.value(
            key,
            'key',
            'Unknown TransferLedger bucket',
          ),
      };

  Future<void> _ensureBucketLoaded(String key) {
    if (_loadedBuckets.contains(key)) {
      return Future<void>.value();
    }
    final inflight = _inflightBucketLoads[key];
    if (inflight != null) {
      return inflight;
    }
    final expectedGen = _bucketGen[key] ?? 0;
    final future = () async {
      try {
        final diskValues = await _storage.readBucket(key);
        if ((_bucketGen[key] ?? 0) != expectedGen ||
            _loadedBuckets.contains(key)) {
          return;
        }
        _setForBucket(key).addAll(diskValues);
        _loadedBuckets.add(key);
        _lastPersistenceError = null;
      } catch (e) {
        _lastPersistenceError = 'TransferLedger load($key) failed: $e';
        rethrow;
      } finally {
        _inflightBucketLoads.remove(key);
      }
    }();
    _inflightBucketLoads[key] = future;
    return future;
  }

  Future<T> _enqueueMutation<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _mutationQueue = _mutationQueue.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  /// Loads all unloaded buckets from disk, coalescing concurrent callers.
  /// Any bucket whose read fails stays unloaded so subsequent mutations retry
  /// reading before writing and can never overwrite unread disk history.
  Future<void> load() async {
    await Future.wait(
      _allKeys.map((key) async {
        try {
          await _ensureBucketLoaded(key);
        } catch (e) {
          debugPrint('TransferLedger.load($key) deferred after error: $e');
        }
      }),
    );
  }

  Future<bool> _mutateBucket({
    required String key,
    required String dedupKey,
    required bool add,
  }) {
    return _enqueueMutation(() async {
      try {
        await _ensureBucketLoaded(key);
      } catch (e) {
        debugPrint('TransferLedger abort write($key) before unread load: $e');
        return false;
      }
      final bucket = _setForBucket(key);
      final present = bucket.contains(dedupKey);
      if (add && present) return true;
      if (!add && !present) return true;

      final candidate = Set<String>.from(bucket);
      if (add) {
        candidate.add(dedupKey);
      } else {
        candidate.remove(dedupKey);
      }
      final serialized = candidate.toList(growable: false)..sort();
      try {
        await _storage.writeBucket(key, serialized);
      } catch (e) {
        _lastPersistenceError = 'TransferLedger write($key) failed: $e';
        debugPrint(_lastPersistenceError);
        return false;
      }
      // Persist succeeded -> commit atomically into memory.
      if (add) {
        bucket.add(dedupKey);
      } else {
        bucket.remove(dedupKey);
      }
      _lastPersistenceError = null;
      return true;
    });
  }

  Future<bool> markTransferred(String dedupKey) => _mutateBucket(
        key: transferredStorageKey,
        dedupKey: dedupKey,
        add: true,
      );

  Future<bool> markPreview2kTransferred(String dedupKey) => _mutateBucket(
        key: preview2kStorageKey,
        dedupKey: dedupKey,
        add: true,
      );

  Future<bool> setPicked(String dedupKey, bool picked) => _mutateBucket(
        key: pickedStorageKey,
        dedupKey: dedupKey,
        add: picked,
      );

  /// Atomically toggles `dedupKey` inside the serialized mutation queue after
  /// ensuring the picked bucket is loaded from disk. Returns the committed new
  /// state, or `null` if reading or persisting failed (leaving state intact).
  Future<bool?> togglePicked(String dedupKey) {
    return _enqueueMutation(() async {
      try {
        await _ensureBucketLoaded(pickedStorageKey);
      } catch (e) {
        debugPrint(
          'TransferLedger abort togglePicked($dedupKey) before unread load: $e',
        );
        return null;
      }
      final next = !_picked.contains(dedupKey);
      final candidate = Set<String>.from(_picked);
      if (next) {
        candidate.add(dedupKey);
      } else {
        candidate.remove(dedupKey);
      }
      final serialized = candidate.toList(growable: false)..sort();
      try {
        await _storage.writeBucket(pickedStorageKey, serialized);
      } catch (e) {
        _lastPersistenceError =
            'TransferLedger write($pickedStorageKey) failed: $e';
        debugPrint(_lastPersistenceError);
        return null;
      }
      if (next) {
        _picked.add(dedupKey);
      } else {
        _picked.remove(dedupKey);
      }
      _lastPersistenceError = null;
      return next;
    });
  }

  Future<bool> clear() {
    return _enqueueMutation(() async {
      var allOk = true;
      for (final key in _allKeys) {
        final inflight = _inflightBucketLoads[key];
        if (inflight != null) {
          try {
            await inflight;
          } catch (_) {
            // Safe to ignore: clear explicitly resets this bucket to empty.
          }
        }
        try {
          await _storage.writeBucket(key, const <String>[]);
          _bucketGen[key] = (_bucketGen[key] ?? 0) + 1;
          _setForBucket(key).clear();
          _loadedBuckets.add(key);
        } catch (e) {
          allOk = false;
          _lastPersistenceError = 'TransferLedger clear($key) failed: $e';
          debugPrint(_lastPersistenceError);
        }
      }
      if (allOk) {
        _lastPersistenceError = null;
      }
      return allOk;
    });
  }
}
