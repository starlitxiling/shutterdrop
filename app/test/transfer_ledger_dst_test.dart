import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterdrop_app/src/state/transfer_ledger.dart';

/// Pure-Dart deterministic virtual stepping clock (`ZoneSpecification` based,
/// zero external dependencies) that intercepts `Timer` / `Future.delayed` so
/// DST runs deterministically with zero wall-clock sleeps.
class _VirtualClock {
  int _nowMs = 0;
  int _nextSeq = 0;
  final List<_VirtualTimer> _timers = <_VirtualTimer>[];

  int get nowMs => _nowMs;
  bool get hasActiveTimers => _timers.any((t) => t.isActive);

  ZoneSpecification get zoneSpecification => ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          final delayMs = duration.inMilliseconds < 0 ? 0 : duration.inMilliseconds;
          final timer = _VirtualTimer(
            fireAtMs: _nowMs + delayMs,
            seq: _nextSeq++,
            periodMs: null,
            callback: (_) => zone.run(callback),
          );
          _timers.add(timer);
          return timer;
        },
        createPeriodicTimer: (self, parent, zone, period, callback) {
          final periodMs = period.inMilliseconds <= 0 ? 1 : period.inMilliseconds;
          late final _VirtualTimer timer;
          timer = _VirtualTimer(
            fireAtMs: _nowMs + periodMs,
            seq: _nextSeq++,
            periodMs: periodMs,
            callback: (t) => zone.runUnary(callback, t),
          );
          _timers.add(timer);
          return timer;
        },
      );

  bool stepNextTimer() {
    _timers.removeWhere((t) => !t.isActive);
    if (_timers.isEmpty) return false;
    _timers.sort((a, b) {
      final tCmp = a.fireAtMs.compareTo(b.fireAtMs);
      if (tCmp != 0) return tCmp;
      return a.seq.compareTo(b.seq);
    });
    final next = _timers.removeAt(0);
    if (!next.isActive) return true;
    if (next.fireAtMs > _nowMs) {
      _nowMs = next.fireAtMs;
    }
    next._tick++;
    if (next.periodMs != null) {
      next.fireAtMs = _nowMs + next.periodMs!;
      _timers.add(next);
    } else {
      next._active = false;
    }
    next.callback(next);
    return true;
  }

  Future<T> runToCompletion<T>(
    Future<T> future, {
    required int seed,
    required List<String> trace,
    int maxSteps = 50000,
  }) async {
    var done = false;
    late T result;
    Object? caughtError;
    StackTrace? caughtStack;

    future.then(
      (value) {
        result = value;
        done = true;
      },
      onError: (Object err, StackTrace st) {
        caughtError = err;
        caughtStack = st;
        done = true;
      },
    );

    var step = 0;
    while (!done) {
      // Drain deep async/await microtask chains (e.g. timer -> writeBucket ->
      // _mutateBucket -> _enqueueMutation -> Future.wait -> next wave -> timer)
      // before advancing virtual time.
      for (var i = 0; i < 64 && !done; i++) {
        await Future<void>.microtask(() {});
      }
      if (done) break;
      step++;
      if (step > maxSteps) {
        final recent = trace.length > 20 ? trace.sublist(trace.length - 20) : trace;
        fail(
          'DST virtual clock exceeded $maxSteps steps '
          '(seed=$seed, step=$step, nowMs=$_nowMs).\n'
          'Recent trace:\n${recent.join('\n')}',
        );
      }
      if (!stepNextTimer()) {
        // Give an additional microtask drain in case a deep chain is about to
        // either resolve `future` or schedule a new virtual timer.
        for (var i = 0; i < 128 && !done && !hasActiveTimers; i++) {
          await Future<void>.microtask(() {});
        }
        if (done) break;
        if (hasActiveTimers) continue;
        final recent = trace.length > 20 ? trace.sublist(trace.length - 20) : trace;
        fail(
          'DST deadlock: future unresolved with no pending virtual timers '
          '(seed=$seed, step=$step, nowMs=$_nowMs).\n'
          'Recent trace:\n${recent.join('\n')}',
        );
      }
    }

    if (caughtError != null) {
      Error.throwWithStackTrace(caughtError!, caughtStack ?? StackTrace.current);
    }
    return result;
  }
}

class _VirtualTimer implements Timer {
  _VirtualTimer({
    required this.fireAtMs,
    required this.seq,
    required this.periodMs,
    required this.callback,
  });

  int fireAtMs;
  final int seq;
  final int? periodMs;
  final void Function(Timer timer) callback;

  bool _active = true;
  int _tick = 0;

  @override
  bool get isActive => _active;

  @override
  int get tick => _tick;

  @override
  void cancel() {
    _active = false;
  }
}

/// Deterministic fault-injection storage bus backing [TransferLedger] in DST.
/// Survives simulated process crashes so cold-restart recovery can be asserted.
class _FaultBusStorage implements TransferLedgerStorage {
  _FaultBusStorage({
    required this.seed,
    required Random rng,
    required Map<String, List<String>> initialDisk,
    this.readFaultRate = 0.28,
    this.writeFaultRate = 0.25,
    this.maxDelayMs = 35,
  })  : _rng = rng,
        _disk = {
          for (final entry in initialDisk.entries)
            entry.key: List<String>.from(entry.value)..sort(),
        };

  final int seed;
  final Random _rng;
  final Map<String, List<String>> _disk;
  final double readFaultRate;
  final double writeFaultRate;
  final int maxDelayMs;

  bool faultsEnabled = true;
  int opCount = 0;
  int activeWriteCount = 0;
  int maxConcurrentWrites = 0;
  final List<String> trace = <String>[];
  final Map<String, int> readFaults = <String, int>{};
  final Map<String, int> writeFaults = <String, int>{};
  final Map<String, int> successfulWrites = <String, int>{};

  // Optional deterministic per-bucket override for targeted regression tests.
  bool Function(String key, int opIndex)? forceReadFault;
  bool Function(String key, int opIndex)? forceWriteFault;

  Set<String> diskSnapshot(String key) => Set<String>.from(_disk[key] ?? const []);

  String normalizedDiskDigestString() {
    final keys = <String>[
      TransferLedger.transferredStorageKey,
      TransferLedger.preview2kStorageKey,
      TransferLedger.pickedStorageKey,
    ];
    final buf = StringBuffer();
    for (final k in keys) {
      final sorted = List<String>.from(_disk[k] ?? const <String>[])..sort();
      buf.write('$k=[${sorted.join(',')}]|');
    }
    return buf.toString();
  }

  void _record(String entry) {
    trace.add(entry);
    if (trace.length > 200) {
      trace.removeAt(0);
    }
  }

  @override
  Future<List<String>> readBucket(String key) async {
    final opId = ++opCount;
    final delayMs = faultsEnabled && maxDelayMs > 0 ? 1 + _rng.nextInt(maxDelayMs) : 1;
    final shouldFail = faultsEnabled &&
        (forceReadFault != null
            ? forceReadFault!(key, opId)
            : _rng.nextDouble() < readFaultRate);
    await Future<void>.delayed(Duration(milliseconds: delayMs));
    if (shouldFail) {
      readFaults[key] = (readFaults[key] ?? 0) + 1;
      _record('#$opId READ($key, ${delayMs}ms) -> FAULT');
      throw PlatformException(
        code: 'IO_READ_FAULT',
        message: 'Simulated transient read failure (seed=$seed, op=$opId, key=$key)',
      );
    }
    final snapshot = List<String>.from(_disk[key] ?? const <String>[]);
    _record('#$opId READ($key, ${delayMs}ms) -> OK(${snapshot.length})');
    return snapshot;
  }

  @override
  Future<void> writeBucket(String key, List<String> values) async {
    final opId = ++opCount;
    activeWriteCount++;
    if (activeWriteCount > maxConcurrentWrites) {
      maxConcurrentWrites = activeWriteCount;
    }
    try {
      final delayMs =
          faultsEnabled && maxDelayMs > 0 ? 1 + _rng.nextInt(maxDelayMs) : 1;
      final shouldFail = faultsEnabled &&
          (forceWriteFault != null
              ? forceWriteFault!(key, opId)
              : _rng.nextDouble() < writeFaultRate);
      await Future<void>.delayed(Duration(milliseconds: delayMs));
      if (shouldFail) {
        writeFaults[key] = (writeFaults[key] ?? 0) + 1;
        _record('#$opId WRITE($key, len=${values.length}, ${delayMs}ms) -> FAULT');
        throw PlatformException(
          code: 'IO_WRITE_FAULT',
          message:
              'Simulated transient write failure (seed=$seed, op=$opId, key=$key)',
        );
      }
      _disk[key] = List<String>.from(values)..sort();
      successfulWrites[key] = (successfulWrites[key] ?? 0) + 1;
      _record('#$opId WRITE($key, len=${values.length}, ${delayMs}ms) -> OK');
    } finally {
      activeWriteCount--;
    }
  }
}

/// Deterministic FNV-1a 64-bit-like hash (two 32-bit lanes, safe on both VM & Web).
class _ReplayDigest {
  int _h1 = 0x811c9dc5;
  int _h2 = 0x01000193;

  void add(String s) {
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      _h1 = ((_h1 ^ c) * 0x01000193) & 0xFFFFFFFF;
      _h2 = ((_h2 ^ (c + i)) * 0x85EBCA6B) & 0xFFFFFFFF;
    }
  }

  String finish() =>
      '${_h1.toRadixString(16).padLeft(8, '0')}${_h2.toRadixString(16).padLeft(8, '0')}';
}

Future<String> _runSeedScenario(int seed) async {
  final clock = _VirtualClock();
  final rng = Random(seed);
  final digest = _ReplayDigest();

  final initialTransferred = <String>[
    'hist_orig_${seed}_a',
    'hist_orig_${seed}_b',
    'hist_orig_${seed}_c',
  ];
  final initialPreview2k = <String>[
    'hist_2k_${seed}_a',
    'hist_2k_${seed}_b',
  ];
  final initialPicked = <String>[
    'hist_pick_${seed}_a',
  ];

  final storage = _FaultBusStorage(
    seed: seed,
    rng: rng,
    initialDisk: {
      TransferLedger.transferredStorageKey: initialTransferred,
      TransferLedger.preview2kStorageKey: initialPreview2k,
      TransferLedger.pickedStorageKey: initialPicked,
    },
  );

  // Reference oracle of durable disk state that MUST never lose committed keys
  // unless an explicit `clear()` succeeds on that bucket.
  final expectedTransferred = Set<String>.from(initialTransferred);
  final expectedPreview2k = Set<String>.from(initialPreview2k);
  final expectedPicked = Set<String>.from(initialPicked);

  final origPool = <String>[
    for (var i = 0; i < 10; i++) 'orig_item_$i',
  ];
  final preview2kPool = <String>[
    for (var i = 0; i < 10; i++) 'fast2k_item_$i',
  ];
  final pickPool = <String>[
    for (var i = 0; i < 8; i++) 'pick_item_$i',
  ];

  Future<void> simulateBody() async {
    var ledger = TransferLedger(storage: storage);
    const totalWaves = 36;

    void assertGlobalInvariants(int wave, String phase) {
      final ctx = 'seed=$seed wave=$wave phase=$phase '
          'disk=${storage.normalizedDiskDigestString()} '
          'traceTail=${storage.trace.length > 10 ? storage.trace.sublist(storage.trace.length - 10) : storage.trace}';

      // Serialization invariant: writes must NEVER overlap concurrently.
      expect(
        storage.maxConcurrentWrites,
        lessThanOrEqualTo(1),
        reason: 'Concurrent overlapping writes detected! $ctx',
      );

      // Invariant 3a: Disk must contain every previously committed key in
      // transferred & preview2k buckets (never wiped by partial/failed loads).
      final diskTransferred =
          storage.diskSnapshot(TransferLedger.transferredStorageKey);
      final diskPreview2k =
          storage.diskSnapshot(TransferLedger.preview2kStorageKey);
      final diskPicked = storage.diskSnapshot(TransferLedger.pickedStorageKey);

      expect(
        diskTransferred,
        equals(expectedTransferred),
        reason: 'Transferred disk state diverged from committed oracle! $ctx',
      );
      expect(
        diskPreview2k,
        equals(expectedPreview2k),
        reason: 'Preview2K disk state diverged from committed oracle! $ctx',
      );
      expect(
        diskPicked,
        equals(expectedPicked),
        reason: 'Picked disk state diverged from committed oracle! $ctx',
      );

      // Invariant 3b: Loaded buckets in memory MUST equal committed disk state.
      if (ledger.isBucketLoaded(TransferLedger.transferredStorageKey)) {
        expect(
          ledger.keys,
          equals(diskTransferred),
          reason: 'In-memory transferred bucket diverged from disk! $ctx',
        );
      }
      if (ledger.isBucketLoaded(TransferLedger.preview2kStorageKey)) {
        expect(
          ledger.preview2kKeys,
          equals(diskPreview2k),
          reason: 'In-memory preview2k bucket diverged from disk! $ctx',
        );
      }
      if (ledger.isBucketLoaded(TransferLedger.pickedStorageKey)) {
        expect(
          ledger.pickedKeys,
          equals(diskPicked),
          reason: 'In-memory picked bucket diverged from disk! $ctx',
        );
      }

      // Invariant 3c: Strict isolation between original (`contains`),
      // fast2k (`containsPreview2k`), and picked (`isPicked`).
      for (final k in preview2kPool) {
        expect(
          ledger.contains(k),
          isFalse,
          reason: 'Fast-2K key $k leaked into original transferred set! $ctx',
        );
      }
      for (final k in origPool) {
        expect(
          ledger.containsPreview2k(k),
          isFalse,
          reason: 'Original key $k leaked into fast-2K set! $ctx',
        );
      }
    }

    for (var wave = 0; wave < totalWaves; wave++) {
      // Simulate occasional mid-run process crash & cold restart.
      if (wave == 12 || wave == 25) {
        ledger = TransferLedger(storage: storage);
        digest.add('crash@$wave:${storage.normalizedDiskDigestString()}');
        assertGlobalInvariants(wave, 'post_crash_fresh_instance');
      }

      // Launch a concurrent wave of 2..5 racing operations (load + mutations).
      final concurrency = 2 + rng.nextInt(4);
      final pendingOps = <Future<String>>[];

      for (var j = 0; j < concurrency; j++) {
        final actionRoll = rng.nextInt(100);
        if (actionRoll < 20) {
          pendingOps.add(
            ledger.load().then((_) => 'load:ok:${ledger.isLoaded}'),
          );
        } else if (actionRoll < 45) {
          final key = origPool[rng.nextInt(origPool.length)];
          pendingOps.add(
            ledger.markTransferred(key).then((ok) {
              if (ok) expectedTransferred.add(key);
              return 'markOrig($key):$ok';
            }),
          );
        } else if (actionRoll < 70) {
          final key = preview2kPool[rng.nextInt(preview2kPool.length)];
          pendingOps.add(
            ledger.markPreview2kTransferred(key).then((ok) {
              if (ok) expectedPreview2k.add(key);
              return 'mark2k($key):$ok';
            }),
          );
        } else if (actionRoll < 85) {
          final key = pickPool[rng.nextInt(pickPool.length)];
          final val = rng.nextBool();
          pendingOps.add(
            ledger.setPicked(key, val).then((ok) {
              if (ok) {
                if (val) {
                  expectedPicked.add(key);
                } else {
                  expectedPicked.remove(key);
                }
              }
              return 'setPick($key,$val):$ok';
            }),
          );
        } else {
          final key = pickPool[rng.nextInt(pickPool.length)];
          pendingOps.add(
            ledger.togglePicked(key).then((committed) {
              if (committed != null) {
                if (committed) {
                  expectedPicked.add(key);
                } else {
                  expectedPicked.remove(key);
                }
              }
              return 'togglePick($key):$committed';
            }),
          );
        }
      }

      final outcomes = await Future.wait(pendingOps);
      digest.add(
        'w$wave:${outcomes.join(';')}=>${storage.normalizedDiskDigestString()}'
        'mem=[${(ledger.keys.toList()..sort()).join(',')}]'
        '/[${(ledger.preview2kKeys.toList()..sort()).join(',')}]'
        '/[${(ledger.pickedKeys.toList()..sort()).join(',')}]',
      );
      assertGlobalInvariants(wave, 'post_wave');
    }

    // Final cold restart with healthy disk: verify 100% crash recovery.
    storage.faultsEnabled = false;
    final recovered = TransferLedger(storage: storage);
    await recovered.load();

    expect(
      recovered.isLoaded,
      isTrue,
      reason: 'Recovered ledger must load all 3 buckets (seed=$seed)',
    );
    expect(
      recovered.keys,
      equals(expectedTransferred),
      reason: 'Cold-restart transferred mismatch (seed=$seed)',
    );
    expect(
      recovered.preview2kKeys,
      equals(expectedPreview2k),
      reason: 'Cold-restart preview2k mismatch (seed=$seed)',
    );
    expect(
      recovered.pickedKeys,
      equals(expectedPicked),
      reason: 'Cold-restart picked mismatch (seed=$seed)',
    );

    digest.add('final:${storage.normalizedDiskDigestString()}');
  }

  await runZoned(
    () => clock.runToCompletion(
      simulateBody(),
      seed: seed,
      trace: storage.trace,
    ),
    zoneSpecification: clock.zoneSpecification,
  );

  return digest.finish();
}

void main() {
  group('TransferLedger Seed-Driven DST (TESTING.md §5.1 & §5.3)', () {
    test('64 deterministic seeds preserve disk history, mode isolation, and cold-restart recovery under fault injection', () async {
      final digests = <int, String>{};
      for (var seed = 0; seed < 64; seed++) {
        digests[seed] = await _runSeedScenario(seed);
      }
      expect(digests.length, 64);

      // Invariant 4: deterministic replay digest must match 100% on re-run.
      for (final checkSeed in const <int>[0, 7, 19, 42, 63]) {
        final replayDigest = await _runSeedScenario(checkSeed);
        expect(
          replayDigest,
          equals(digests[checkSeed]),
          reason:
              'Deterministic replay mismatch for seed=$checkSeed '
              '(expected=${digests[checkSeed]}, actual=$replayDigest)',
        );
      }
    });

    test('partial initial load failure never overwrites unread disk bucket on mutation (regression #147 P1)', () async {
      final clock = _VirtualClock();
      var failTransferredRead = true;
      final storage = _FaultBusStorage(
        seed: 9001,
        rng: Random(9001),
        initialDisk: {
          TransferLedger.transferredStorageKey: ['hist_1', 'hist_2'],
          TransferLedger.preview2kStorageKey: ['hist_2k_1'],
          TransferLedger.pickedStorageKey: ['hist_pick_1'],
        },
        readFaultRate: 0,
        writeFaultRate: 0,
        maxDelayMs: 5,
      )..forceReadFault = (key, _) =>
          failTransferredRead && key == TransferLedger.transferredStorageKey;

      await runZoned(
        () => clock.runToCompletion(
          () async {
            final ledger = TransferLedger(storage: storage);

            // Initial load fails ONLY on transferred bucket; other two succeed.
            await ledger.load();
            expect(
              ledger.isBucketLoaded(TransferLedger.transferredStorageKey),
              isFalse,
            );
            expect(
              ledger.isBucketLoaded(TransferLedger.preview2kStorageKey),
              isTrue,
            );
            expect(
              ledger.isBucketLoaded(TransferLedger.pickedStorageKey),
              isTrue,
            );
            expect(ledger.containsPreview2k('hist_2k_1'), isTrue);
            expect(ledger.isPicked('hist_pick_1'), isTrue);

            // While transferred read still fails, markTransferred MUST refuse to
            // overwrite disk and MUST NOT commit uncommitted state to memory.
            final failedMark = await ledger.markTransferred('new_orig_1');
            expect(failedMark, isFalse);
            expect(
              storage.successfulWrites[TransferLedger.transferredStorageKey],
              isNull,
            );
            expect(
              storage.diskSnapshot(TransferLedger.transferredStorageKey),
              equals({'hist_1', 'hist_2'}),
            );
            expect(ledger.contains('new_orig_1'), isFalse);

            // Meanwhile preview2k & picked remain fully operational & isolated.
            expect(await ledger.markPreview2kTransferred('new_2k_1'), isTrue);
            expect(ledger.containsPreview2k('new_2k_1'), isTrue);
            expect(ledger.contains('new_2k_1'), isFalse);

            // Once transferred read recovers, lazy load merges hist_1 & hist_2
            // BEFORE writing new_orig_1.
            failTransferredRead = false;
            expect(await ledger.markTransferred('new_orig_1'), isTrue);
            expect(
              storage.diskSnapshot(TransferLedger.transferredStorageKey),
              equals({'hist_1', 'hist_2', 'new_orig_1'}),
            );
            expect(ledger.keys, equals({'hist_1', 'hist_2', 'new_orig_1'}));
            expect(ledger.containsPreview2k('new_orig_1'), isFalse);
          }(),
          seed: 9001,
          trace: storage.trace,
        ),
        zoneSpecification: clock.zoneSpecification,
      );
    });

    test('concurrent load + markTransferred + rapid togglePicked serialize cleanly and roll back on write failure', () async {
      final clock = _VirtualClock();
      var failNextWrite = false;
      final storage = _FaultBusStorage(
        seed: 9002,
        rng: Random(9002),
        initialDisk: {
          TransferLedger.transferredStorageKey: ['disk_old_1'],
          TransferLedger.preview2kStorageKey: const [],
          TransferLedger.pickedStorageKey: const [],
        },
        readFaultRate: 0,
        writeFaultRate: 0,
        maxDelayMs: 12,
      )..forceWriteFault = (_, __) {
          if (failNextWrite) {
            failNextWrite = false;
            return true;
          }
          return false;
        };

      await runZoned(
        () => clock.runToCompletion(
          () async {
            final ledger = TransferLedger(storage: storage);

            // Fire load() and markTransferred() concurrently before load completes.
            final loadFuture = ledger.load();
            final markFuture = ledger.markTransferred('disk_new_2');
            // Rapidly toggle pick 9 times concurrently -> odd count => true.
            final toggleFutures = <Future<bool?>>[
              for (var i = 0; i < 9; i++) ledger.togglePicked('star_key'),
            ];

            await loadFuture;
            expect(await markFuture, isTrue);
            final toggleResults = await Future.wait(toggleFutures);

            expect(
              toggleResults,
              equals([true, false, true, false, true, false, true, false, true]),
            );
            expect(ledger.isPicked('star_key'), isTrue);
            expect(storage.maxConcurrentWrites, 1);
            expect(
              storage.diskSnapshot(TransferLedger.transferredStorageKey),
              equals({'disk_old_1', 'disk_new_2'}),
            );

            // Inject a single write failure -> persist-before-commit leaves memory intact.
            failNextWrite = true;
            expect(await ledger.markTransferred('uncommitted_key'), isFalse);
            expect(ledger.contains('uncommitted_key'), isFalse);
            expect(
              storage.diskSnapshot(TransferLedger.transferredStorageKey),
              equals({'disk_old_1', 'disk_new_2'}),
            );

            // Cold restart confirms exact durable snapshot.
            final restarted = TransferLedger(storage: storage);
            await restarted.load();
            expect(restarted.keys, equals({'disk_old_1', 'disk_new_2'}));
            expect(restarted.pickedKeys, equals({'star_key'}));
            expect(restarted.preview2kKeys, isEmpty);
          }(),
          seed: 9002,
          trace: storage.trace,
        ),
        zoneSpecification: clock.zoneSpecification,
      );
    });

    test('clear() racing with slow in-flight load() never resurrects cleared keys and preserves failed-clear buckets', () async {
      final clock = _VirtualClock();
      var failClearPreview2k = true;
      final storage = _FaultBusStorage(
        seed: 9003,
        rng: Random(9003),
        initialDisk: {
          TransferLedger.transferredStorageKey: ['old_orig'],
          TransferLedger.preview2kStorageKey: ['old_2k'],
          TransferLedger.pickedStorageKey: ['old_pick'],
        },
        readFaultRate: 0,
        writeFaultRate: 0,
        maxDelayMs: 20,
      )..forceWriteFault = (key, _) =>
          failClearPreview2k && key == TransferLedger.preview2kStorageKey;

      await runZoned(
        () => clock.runToCompletion(
          () async {
            final ledger = TransferLedger(storage: storage);
            final loadFuture = ledger.load();
            final clearFuture = ledger.clear();

            await loadFuture;
            final clearAllOk = await clearFuture;
            expect(clearAllOk, isFalse);

            // Cleared buckets stay empty (not resurrected by racing load).
            expect(ledger.keys, isEmpty);
            expect(ledger.pickedKeys, isEmpty);
            expect(
              storage.diskSnapshot(TransferLedger.transferredStorageKey),
              isEmpty,
            );
            expect(
              storage.diskSnapshot(TransferLedger.pickedStorageKey),
              isEmpty,
            );

            // Failed-clear bucket stays intact both on disk and in memory.
            expect(
              storage.diskSnapshot(TransferLedger.preview2kStorageKey),
              equals({'old_2k'}),
            );
            expect(ledger.preview2kKeys, equals({'old_2k'}));

            // Subsequent healthy clear empties the remaining bucket cleanly.
            failClearPreview2k = false;
            expect(await ledger.clear(), isTrue);
            expect(ledger.preview2kKeys, isEmpty);
            expect(
              storage.diskSnapshot(TransferLedger.preview2kStorageKey),
              isEmpty,
            );
          }(),
          seed: 9003,
          trace: storage.trace,
        ),
        zoneSpecification: clock.zoneSpecification,
      );
    });
  });
}
