/// Pure-Dart Nikon PTP/IP protocol engine, BLE codecs, and Z5 virtual catalog.
///
/// This entrypoint deliberately avoids `dart:io` so it compiles cleanly on
/// Android, iOS, desktop, and Flutter Web. For TCP socket transport and the
/// TCP simulator server, import `package:nikon_ptp/io.dart`.
library;

export 'src/ble/nikon_ble_protocol.dart';
export 'src/ptp_buffer.dart';
export 'src/ptp_constants.dart';
export 'src/ptp_engine.dart';
export 'src/ptp_models.dart';
export 'src/ptp_transport.dart';
export 'src/ptpip_packets.dart';
export 'src/simulator/in_memory_ptp_transport.dart';
export 'src/simulator/jpeg_fixture_generator.dart';
export 'src/simulator/nikon_z5_dataset.dart';
