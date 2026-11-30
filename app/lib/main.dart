import 'package:flutter/material.dart';

import 'src/state/ble_gps_controller.dart';
import 'src/state/camera_session_controller.dart';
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
    this.bleController,
  });

  final CameraSessionController? cameraController;
  final BleGpsController? bleController;

  @override
  State<ShutterDropApp> createState() => _ShutterDropAppState();
}

class _ShutterDropAppState extends State<ShutterDropApp> {
  late final CameraSessionController _cameraController;
  late final BleGpsController _bleController;
  late final bool _ownsControllers;

  @override
  void initState() {
    super.initState();
    _ownsControllers = widget.cameraController == null;
    _cameraController = widget.cameraController ?? CameraSessionController();
    _bleController = widget.bleController ?? BleGpsController();
    _cameraController.init();
    _bleController.init();
  }

  @override
  void dispose() {
    if (_ownsControllers) {
      _cameraController.dispose();
      _bleController.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ShutterDrop',
      debugShowCheckedModeBanner: false,
      theme: buildShutterDropTheme(),
      home: ShutterDropShell(
        cameraController: _cameraController,
        bleController: _bleController,
      ),
    );
  }
}
