import 'package:camera_core/camera_core.dart';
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

  void _openTransfersSheet() {
    _openUtilitySheet(
      title: '传输队列',
      body: AnimatedBuilder(
        animation: widget.cameraController,
        builder: (context, _) =>
            TransfersScreen(controller: widget.cameraController),
      ),
    );
  }

  void _openBleGpsSheet() {
    _openUtilitySheet(
      title: '蓝牙伴侣',
      body: AnimatedBuilder(
        animation: widget.bleController,
        builder: (context, _) => BleGpsScreen(controller: widget.bleController),
      ),
    );
  }

  void _openUtilitySheet({
    required String title,
    required Widget body,
  }) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: ShutterDropColors.canvas,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        return FractionallySizedBox(
          heightFactor: 0.88,
          child: Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: ShutterDropColors.borderStrong,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 10, 10),
                child: Row(
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: ShutterDropColors.textPrimary,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.of(sheetContext).pop(),
                      icon: const Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: ShutterDropColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(child: body),
            ],
          ),
        );
      },
    );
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
        final activeTransfers = cam.activeTransferCount > 0 ||
            cam.connectionKind == CameraConnectionKind.ftpReceiver;
        final bleConnected = widget.bleController.isConnected;
        final hasGuestDrop = widget.guestDropController.hasActiveSession;

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 16,
            title: Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: ShutterDropColors.ink,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(
                    Icons.camera_outlined,
                    color: ShutterDropColors.canvas,
                    size: 16,
                  ),
                ),
                const SizedBox(width: 8),
                const Text('ShutterDrop'),
                const SizedBox(width: 10),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: cam.isConnected
                            ? ShutterDropColors.surface
                            : ShutterDropColors.surfaceElevated,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: ShutterDropColors.border,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: cam.isConnected
                                  ? ShutterDropColors.success
                                  : ShutterDropColors.textMuted,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              cam.isConnected ? cam.cameraModel : '未连接相机',
                              maxLines: 1,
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
                ),
              ],
            ),
            actions: [
              _UtilityIconButton(
                key: const Key('btn_open_transfers'),
                tooltip: '传输队列',
                icon: Icons.swap_vert_rounded,
                hasStatusDot: activeTransfers,
                dotColor: ShutterDropColors.accent,
                onPressed: _openTransfersSheet,
              ),
              _UtilityIconButton(
                key: const Key('btn_open_ble_gps'),
                tooltip: '蓝牙伴侣',
                icon: bleConnected
                    ? Icons.bluetooth_connected_rounded
                    : Icons.bluetooth_rounded,
                hasStatusDot: bleConnected,
                dotColor: ShutterDropColors.success,
                onPressed: _openBleGpsSheet,
              ),
              const SizedBox(width: 6),
            ],
            bottom: const PreferredSize(
              preferredSize: Size.fromHeight(1),
              child: Divider(height: 1),
            ),
          ),
          body: IndexedStack(
            index: _tabIndex,
            children: [
              ConnectScreen(
                controller: cam,
                bleController: widget.bleController,
                onConnectedGoGallery: () => _switchTab(1),
                onConnectedGoTransfers: _openTransfersSheet,
                onOpenBleCompanion: _openBleGpsSheet,
              ),
              GalleryScreen(
                controller: cam,
                filterController: widget.filterController,
                guestDropController: widget.guestDropController,
                onGoConnect: () => _switchTab(0),
                onGoGuestDrop: () => _switchTab(2),
                onGoTransfers: _openTransfersSheet,
                isActive: _tabIndex == 1,
              ),
              GuestDropScreen(
                cameraController: cam,
                filterController: widget.filterController,
                guestDropController: widget.guestDropController,
                onGoConnect: () => _switchTab(0),
                onGoGallery: () => _switchTab(1),
              ),
            ],
          ),
          bottomNavigationBar: Container(
            decoration: const BoxDecoration(
              border: Border(
                top: BorderSide(color: ShutterDropColors.border, width: 1),
              ),
            ),
            child: NavigationBar(
              selectedIndex: _tabIndex,
              onDestinationSelected: _switchTab,
              destinations: [
                const NavigationDestination(
                  icon: Icon(Icons.link_rounded),
                  selectedIcon: Icon(Icons.link_rounded),
                  label: '连接',
                ),
                const NavigationDestination(
                  icon: Icon(Icons.photo_library_outlined),
                  selectedIcon: Icon(Icons.photo_library_rounded),
                  label: '相册',
                ),
                NavigationDestination(
                  icon: _DotIcon(
                    icon: Icons.qr_code_2_outlined,
                    showDot: hasGuestDrop,
                    dotColor: ShutterDropColors.success,
                  ),
                  selectedIcon: _DotIcon(
                    icon: Icons.qr_code_2_rounded,
                    showDot: hasGuestDrop,
                    dotColor: ShutterDropColors.success,
                  ),
                  label: '送图',
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _UtilityIconButton extends StatelessWidget {
  const _UtilityIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.hasStatusDot,
    required this.dotColor,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final bool hasStatusDot;
  final Color dotColor;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      visualDensity: VisualDensity.compact,
      icon: _DotIcon(
        icon: icon,
        showDot: hasStatusDot,
        dotColor: dotColor,
        size: 21,
      ),
    );
  }
}

class _DotIcon extends StatelessWidget {
  const _DotIcon({
    required this.icon,
    required this.showDot,
    required this.dotColor,
    this.size = 22,
  });

  final IconData icon;
  final bool showDot;
  final Color dotColor;
  final double size;

  @override
  Widget build(BuildContext context) {
    if (!showDot) {
      return Icon(icon, size: size);
    }
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Icon(icon, size: size),
        Positioned(
          right: -2,
          top: -2,
          child: Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: dotColor,
              shape: BoxShape.circle,
            ),
          ),
        ),
      ],
    );
  }
}
