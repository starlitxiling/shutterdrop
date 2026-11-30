import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nikon_ptp/nikon_ptp.dart';
import 'package:zbridge_app/main.dart';
import 'package:zbridge_app/src/state/ble_gps_controller.dart';
import 'package:zbridge_app/src/state/camera_session_controller.dart';
import 'package:zbridge_app/src/state/platform_bridge.dart';

void main() {
  test('CameraSessionController connects to real TCP Z5 simulator and transfers NEF',
      () async {
    final cam = CameraSessionController();
    await cam.init();
    final ok = await cam.connectSimulator();
    expect(ok, isTrue);
    expect(cam.isConnected, isTrue);
    expect(cam.storages.length, 2);
    expect(cam.filteredMedia.length, 14);

    final nef = cam.filteredMedia.firstWhere((m) => m.filename.endsWith('.NEF'));
    cam.enqueueItems([nef]);
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(cam.completedTransferCount, 1);
    expect(cam.isTransferred(nef), isTrue);

    await cam.disconnect();
    cam.dispose();
  });

  testWidgets('Z-Bridge full virtual Z5 workflow across all 4 tabs',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    final cam = CameraSessionController(
      simulatorStarter: () async => SimulatorHandle(
        transport: InMemoryNikonZ5Transport(
          dataset: NikonZ5Dataset(compactPayloads: true),
          simulatedChunkDelay: Duration.zero,
        ),
        stop: () async {},
      ),
    );
    final ble = BleGpsController();

    await tester.pumpWidget(
      ZBridgeApp(
        cameraController: cam,
        bleController: ble,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Z-Bridge'), findsOneWidget);
    expect(find.text('Nikon Z5 虚拟相机联调'), findsOneWidget);

    // 1. Start Nikon Z5 simulator and auto-navigate to Gallery.
    await tester.tap(find.byKey(const ValueKey('btn_connect_simulator')));
    await tester.pumpAndSettle();

    expect(find.text('全部卡槽'), findsOneWidget);
    expect(find.text('DSC_0406_BKP.JPG'), findsOneWidget);

    // 2. Filter to Slot 1 and NEF RAW.
    await tester.tap(find.text('卡槽 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('NEF RAW'));
    await tester.pumpAndSettle();
    expect(find.text('DSC_0405.NEF'), findsOneWidget);

    // 3. Open preview dialog and trigger download.
    await tester.tap(find.text('DSC_0405.NEF'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('btn_single_download')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('btn_single_download')));
    await tester.pumpAndSettle();

    // Should navigate to Transfers tab and complete transfer.
    expect(find.text('传输队列 (1)'), findsOneWidget);
    expect(find.text('已完成'), findsOneWidget);

    // 4. Switch to BLE & GPS tab and test simulated pairing + GPS push.
    await tester.tap(find.text('蓝牙&GPS'));
    await tester.pumpAndSettle();
    expect(find.text('扫描 Z5 蓝牙'), findsOneWidget);
    expect(find.byKey(const ValueKey('btn_sim_ble')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('btn_sim_ble')));
    await tester.pumpAndSettle();
    expect(find.text('扫描 Z5 蓝牙'), findsNothing);
    expect(find.byKey(const ValueKey('btn_sim_ble')), findsNothing);
    expect(find.byKey(const ValueKey('btn_ble_disconnect')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('btn_sync_time')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('btn_push_gps')));
    await tester.pumpAndSettle();

    expect(ble.logs.any((l) => l.note.contains('Simulated GEO push')), isTrue);

    await tester.tap(find.byKey(const ValueKey('btn_ble_disconnect')));
    await tester.pumpAndSettle();
    expect(find.text('扫描 Z5 蓝牙'), findsOneWidget);
    expect(find.byKey(const ValueKey('btn_sim_ble')), findsOneWidget);

    await cam.disconnect();
    await tester.pumpAndSettle();
  });
}
