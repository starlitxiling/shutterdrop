import 'package:flutter/material.dart';

import '../state/ble_gps_controller.dart';
import '../state/camera_session_controller.dart';
import '../theme/zbridge_theme.dart';
import 'ble_gps_screen.dart';
import 'connect_screen.dart';
import 'gallery_screen.dart';
import 'transfers_screen.dart';

class ZBridgeShell extends StatefulWidget {
  const ZBridgeShell({
    super.key,
    required this.cameraController,
    required this.bleController,
  });

  final CameraSessionController cameraController;
  final BleGpsController bleController;

  @override
  State<ZBridgeShell> createState() => _ZBridgeShellState();
}

class _ZBridgeShellState extends State<ZBridgeShell> {
  int _tabIndex = 0;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.cameraController, widget.bleController]),
      builder: (context, _) {
        final cam = widget.cameraController;
        final activeTransfers = cam.activeTransferCount;

        final pages = [
          ConnectScreen(
            controller: cam,
            onConnectedNavigateToGallery: () {
              setState(() => _tabIndex = 1);
            },
          ),
          GalleryScreen(
            controller: cam,
            onOpenConnectTab: () => setState(() => _tabIndex = 0),
            onOpenTransfersTab: () => setState(() => _tabIndex = 2),
          ),
          TransfersScreen(controller: cam),
          BleGpsScreen(controller: widget.bleController),
        ];

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 16,
            title: Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: ZBridgeColors.accent,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(
                    Icons.camera_alt_rounded,
                    size: 18,
                    color: Color(0xFF141108),
                  ),
                ),
                const SizedBox(width: 10),
                const Text('Z-Bridge'),
                const Spacer(),
                _ConnectionStatusPill(controller: cam),
              ],
            ),
          ),
          body: IndexedStack(
            index: _tabIndex,
            children: pages,
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _tabIndex,
            onDestinationSelected: (idx) => setState(() => _tabIndex = idx),
            destinations: [
              const NavigationDestination(
                icon: Icon(Icons.link_outlined),
                selectedIcon: Icon(Icons.link_rounded),
                label: '连接',
              ),
              const NavigationDestination(
                icon: Icon(Icons.photo_library_outlined),
                selectedIcon: Icon(Icons.photo_library_rounded),
                label: '相册',
              ),
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: activeTransfers > 0,
                  label: Text('$activeTransfers'),
                  child: const Icon(Icons.bolt_outlined),
                ),
                selectedIcon: Badge(
                  isLabelVisible: activeTransfers > 0,
                  label: Text('$activeTransfers'),
                  child: const Icon(Icons.bolt_rounded),
                ),
                label: '传输',
              ),
              const NavigationDestination(
                icon: Icon(Icons.bluetooth_searching_outlined),
                selectedIcon: Icon(Icons.bluetooth_connected_rounded),
                label: '蓝牙&GPS',
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ConnectionStatusPill extends StatelessWidget {
  const _ConnectionStatusPill({required this.controller});
  final CameraSessionController controller;

  @override
  Widget build(BuildContext context) {
    final connected = controller.isConnected;
    final color = connected ? ZBridgeColors.cyan : ZBridgeColors.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            connected ? controller.transportBadge : '未连接',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
