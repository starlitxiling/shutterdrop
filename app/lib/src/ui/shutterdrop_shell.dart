import 'package:flutter/material.dart';

import '../state/ble_gps_controller.dart';
import '../state/camera_session_controller.dart';
import '../state/filter_library_controller.dart';
import '../state/guest_drop_controller.dart';
import '../theme/shutterdrop_theme.dart';
import 'ble_gps_screen.dart';
import 'connect_screen.dart';
import 'gallery_screen.dart';
import 'guest_drop_screen.dart';
import 'transfers_screen.dart';

class ShutterDropShell extends StatefulWidget {
  const ShutterDropShell({
    super.key,
    required this.cameraController,
    required this.filterController,
    required this.guestDropController,
    required this.bleController,
  });

  final CameraSessionController cameraController;
  final FilterLibraryController filterController;
  final GuestDropController guestDropController;
  final BleGpsController bleController;

  @override
  State<ShutterDropShell> createState() => _ShutterDropShellState();
}

class _ShutterDropShellState extends State<ShutterDropShell> {
  int _tabIndex = 0;

  void _switchTab(int index) {
    setState(() => _tabIndex = index);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([
        widget.cameraController,
        widget.filterController,
        widget.guestDropController,
        widget.bleController,
      ]),
      builder: (context, _) {
        final cam = widget.cameraController;
        final activeCount = cam.activeTransferCount;
        final hasGuestDrop = widget.guestDropController.hasActiveSession;
        final brandColor = ShutterDropColors.forBrand(cam.activeBrand);

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 16,
            title: Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: ShutterDropColors.accent.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: ShutterDropColors.accent.withValues(alpha: 0.5),
                    ),
                  ),
                  child: const Icon(
                    Icons.camera_outlined,
                    color: ShutterDropColors.accent,
                    size: 18,
                  ),
                ),
                const SizedBox(width: 10),
                const Text('ShutterDrop'),
                const Spacer(),
                Flexible(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: cam.isConnected
                          ? brandColor.withValues(alpha: 0.16)
                          : ShutterDropColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: cam.isConnected
                            ? brandColor.withValues(alpha: 0.55)
                            : ShutterDropColors.border,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: cam.isConnected
                                ? brandColor
                                : ShutterDropColors.textSecondary,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            cam.isConnected ? cam.cameraModel : '未连接相机',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: cam.isConnected
                                  ? ShutterDropColors.textPrimary
                                  : ShutterDropColors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          body: IndexedStack(
            index: _tabIndex,
            children: [
              ConnectScreen(
                controller: cam,
                bleController: widget.bleController,
                onConnectedGoGallery: () => _switchTab(1),
                onConnectedGoTransfers: () => _switchTab(3),
              ),
              GalleryScreen(
                controller: cam,
                filterController: widget.filterController,
                guestDropController: widget.guestDropController,
                onGoConnect: () => _switchTab(0),
                onGoGuestDrop: () => _switchTab(2),
                onGoTransfers: () => _switchTab(3),
              ),
              GuestDropScreen(
                cameraController: cam,
                filterController: widget.filterController,
                guestDropController: widget.guestDropController,
                onGoConnect: () => _switchTab(0),
                onGoGallery: () => _switchTab(1),
              ),
              TransfersScreen(controller: cam),
              BleGpsScreen(controller: widget.bleController),
            ],
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _tabIndex,
            onDestinationSelected: _switchTab,
            destinations: [
              const NavigationDestination(
                icon: Icon(Icons.cable_outlined),
                selectedIcon: Icon(Icons.cable),
                label: '连接',
              ),
              const NavigationDestination(
                icon: Icon(Icons.photo_library_outlined),
                selectedIcon: Icon(Icons.photo_library),
                label: '相册',
              ),
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: hasGuestDrop,
                  backgroundColor: ShutterDropColors.success,
                  child: const Icon(Icons.qr_code_2_outlined),
                ),
                selectedIcon: const Icon(Icons.qr_code_2),
                label: '送图',
              ),
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: activeCount > 0,
                  label: Text('$activeCount'),
                  child: const Icon(Icons.bolt_outlined),
                ),
                selectedIcon: Badge(
                  isLabelVisible: activeCount > 0,
                  label: Text('$activeCount'),
                  child: const Icon(Icons.bolt),
                ),
                label: '传输',
              ),
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: widget.bleController.isConnected,
                  backgroundColor: ShutterDropColors.cyan,
                  child: const Icon(Icons.bluetooth_outlined),
                ),
                selectedIcon: const Icon(Icons.bluetooth_connected),
                label: '伴侣',
              ),
            ],
          ),
        );
      },
    );
  }
}
