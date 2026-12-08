import 'package:flutter/material.dart';

import 'src/state/ble_gps_controller.dart';
import 'src/state/camera_session_controller.dart';
import 'src/state/filter_library_controller.dart';
import 'src/state/guest_drop_controller.dart';
import 'src/state/theme_mode_controller.dart';
import 'src/theme/shutterdrop_theme.dart';
import 'src/ui/shutterdrop_shell.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ShutterDropApp());
}

class ShutterDropApp extends StatefulWidget {
  const ShutterDropApp({
    super.key,
    this.cameraController,
    this.filterController,
    this.guestDropController,
    this.bleController,
    this.themeModeController,
    this.enableDeveloperTools,
  });

  final CameraSessionController? cameraController;
  final FilterLibraryController? filterController;
  final GuestDropController? guestDropController;
  final BleGpsController? bleController;
  final ThemeModeController? themeModeController;
  final bool? enableDeveloperTools;

  @override
  State<ShutterDropApp> createState() => _ShutterDropAppState();
}

class _ShutterDropAppState extends State<ShutterDropApp> {
  late final CameraSessionController _cameraController;
  late final FilterLibraryController _filterController;
  late final GuestDropController _guestDropController;
  late final BleGpsController _bleController;
  late final ThemeModeController _themeModeController;
  late final bool _ownsCamera;
  late final bool _ownsFilters;
  late final bool _ownsGuestDrop;
  late final bool _ownsBle;
  late final bool _ownsThemeMode;

  @override
  void initState() {
    super.initState();
    _ownsCamera = widget.cameraController == null;
    _ownsFilters = widget.filterController == null;
    _ownsGuestDrop = widget.guestDropController == null;
    _ownsBle = widget.bleController == null;
    _ownsThemeMode = widget.themeModeController == null;

    _cameraController = widget.cameraController ?? CameraSessionController();
    _filterController = widget.filterController ?? FilterLibraryController();
    _guestDropController =
        widget.guestDropController ?? GuestDropController();
    _bleController = widget.bleController ?? BleGpsController();
    _themeModeController =
        widget.themeModeController ?? ThemeModeController();

    _cameraController.init();
    _filterController.init();
    _guestDropController.init();
    _bleController.attachSavedCameras(_cameraController.savedCameras);
    _bleController.init();
    _themeModeController.init();
  }

  @override
  void dispose() {
    if (_ownsCamera) _cameraController.dispose();
    if (_ownsFilters) _filterController.dispose();
    if (_ownsGuestDrop) _guestDropController.dispose();
    if (_ownsBle) _bleController.dispose();
    if (_ownsThemeMode) _themeModeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _themeModeController,
      builder: (context, _) {
        return MaterialApp(
          title: 'ShutterDrop',
          debugShowCheckedModeBanner: false,
          theme: buildShutterDropLightTheme(),
          darkTheme: buildShutterDropDarkTheme(),
          themeMode: _themeModeController.themeMode,
          home: ShutterDropShell(
            cameraController: _cameraController,
            filterController: _filterController,
            guestDropController: _guestDropController,
            bleController: _bleController,
            themeModeController: _themeModeController,
            enableDeveloperTools: widget.enableDeveloperTools,
          ),
        );
      },
    );
  }
}
