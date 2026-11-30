import 'dart:io';

import 'package:camera_core/camera_core.dart';
import 'package:camera_drivers/io.dart';

Future<void> main(List<String> args) async {
  var brandName = 'hasselblad';
  var host = '0.0.0.0';
  int? port;

  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    if (a.startsWith('--brand=')) {
      brandName = a.substring('--brand='.length);
    } else if (a == '--brand' && i + 1 < args.length) {
      brandName = args[++i];
    } else if (a == '--host' && i + 1 < args.length) {
      host = args[++i];
    } else if (a == '--port' && i + 1 < args.length) {
      port = int.parse(args[++i]);
    }
  }

  switch (brandName.toLowerCase()) {
    case 'nikon':
      final server = NikonZ5PtpIpServer(
        host: host,
        port: port ?? CameraProtocolConstants.defaultPtpIpPort,
        compactPayloads: true,
      );
      await server.start();
      stdout.writeln(
        'ShutterDrop Nikon Z5 PTP/IP simulator listening on $host:${server.boundPort}',
      );
    case 'hasselblad':
      final server = VirtualPtpIpServer(
        catalog: buildHasselbladX2DCatalog(compactPayloads: true),
        host: host,
        port: port ?? CameraProtocolConstants.defaultPtpIpPort,
      );
      await server.start();
      stdout.writeln(
        'ShutterDrop Hasselblad X2D 100C MTP simulator listening on $host:${server.boundPort}',
      );
    case 'sony':
      final server = SonyHttpSimulatorServer(
        host: host,
        port: port ?? CameraProtocolConstants.defaultSonyHttpPort,
      );
      await server.start();
      stdout.writeln(
        'ShutterDrop Sony a7R V HTTP simulator listening on $host:${server.boundPort}',
      );
    case 'canon':
      final server = CanonCcapiSimulatorServer(
        host: host,
        port: port ?? CameraProtocolConstants.defaultCcapiPort,
      );
      await server.start();
      stdout.writeln(
        'ShutterDrop Canon EOS R5 CCAPI simulator listening on $host:${server.boundPort}',
      );
    case 'fujifilm':
      final server = Fujifilm55740SimulatorServer(
        host: host,
        port: port ?? CameraProtocolConstants.fujifilmPtpIpPort,
      );
      await server.start();
      stdout.writeln(
        'ShutterDrop Fujifilm X-T5 (55740) simulator listening on $host:${server.boundPort}',
      );
    case 'ftp':
      final ftp = FtpPushReceiverServer(
        host: host,
        port: port ?? CameraProtocolConstants.defaultFtpPort,
      );
      await ftp.start();
      stdout.writeln(
        'ShutterDrop FTP Push receiver listening on $host:${ftp.boundPort}',
      );
    default:
      stderr.writeln('Unknown --brand=$brandName');
      exit(2);
  }

  await ProcessSignal.sigint.watch().first;
}
