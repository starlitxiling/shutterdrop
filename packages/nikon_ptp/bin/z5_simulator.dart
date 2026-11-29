import 'dart:io';

import 'package:nikon_ptp/io.dart';

Future<void> main(List<String> args) async {
  var host = '0.0.0.0';
  var port = NikonConstants.defaultPtpIpPort;

  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--host' && i + 1 < args.length) {
      host = args[++i];
    } else if (args[i] == '--port' && i + 1 < args.length) {
      port = int.parse(args[++i]);
    }
  }

  final dataset = NikonZ5Dataset(compactPayloads: false);
  final server = NikonZ5PtpIpServer(
    dataset: dataset,
    host: host,
    port: port,
  );
  await server.start();
  stdout.writeln(
    'Nikon Z5 PTP/IP simulator listening on $host:${server.boundPort} '
    '(${dataset.storages.length} SD slots ready)',
  );

  await ProcessSignal.sigint.watch().first;
  await server.stop();
}
