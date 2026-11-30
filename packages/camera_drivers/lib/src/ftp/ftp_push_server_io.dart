import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';

import 'ftp_push_session.dart';

/// Lightweight RFC 959 FTP server (`USER`, `PASS`, `SYST`, `TYPE I`, `PWD`,
/// `CWD`, `MKD`, `PASV`, `STOR`, `QUIT`) for high-speed camera push uploads.
class FtpPushReceiverServer {
  FtpPushReceiverServer({
    this.host = '0.0.0.0',
    this.port = CameraProtocolConstants.defaultFtpPort,
    this.advertisedHost,
    this.username = 'shutter',
    this.password = 'drop',
  });

  final String host;
  final int port;
  final String? advertisedHost;
  final String username;
  final String password;

  ServerSocket? _controlServer;
  late final FtpPushSession session = FtpPushSession(
    listenHost: advertisedHost ?? (host == '0.0.0.0' ? '127.0.0.1' : host),
    listenPort: port,
    username: username,
    password: password,
    onStopServer: stop,
  );

  int get boundPort => _controlServer?.port ?? port;

  Future<FtpPushSession> start() async {
    _controlServer = await ServerSocket.bind(host, port, shared: true);
    _controlServer!.listen(_handleClient);
    return session;
  }

  Future<void> stop() async {
    await _controlServer?.close();
    _controlServer = null;
  }

  void _handleClient(Socket control) {
    void sendLine(String line) {
      try {
        control.write('$line\r\n');
      } catch (_) {}
    }

    sendLine('220 ShutterDrop High-Speed FTP Receiver Ready');

    ServerSocket? pasvServer;
    Socket? pendingDataSocket;
    Completer<Socket>? dataReady;
    var cwd = '/';
    final buffer = StringBuffer();

    Future<void> closePasv() async {
      try {
        await pendingDataSocket?.close();
      } catch (_) {}
      pendingDataSocket = null;
      await pasvServer?.close();
      pasvServer = null;
      dataReady = null;
    }

    Future<void> processCommand(String rawLine) async {
      final line = rawLine.trim();
      if (line.isEmpty) return;
      final spaceIdx = line.indexOf(' ');
      final cmd =
          (spaceIdx >= 0 ? line.substring(0, spaceIdx) : line).toUpperCase();
      final arg = spaceIdx >= 0 ? line.substring(spaceIdx + 1).trim() : '';

      switch (cmd) {
        case 'USER':
          sendLine('331 Password required for $arg');
        case 'PASS':
          sendLine('230 Logged in to ShutterDrop');
        case 'SYST':
          sendLine('215 UNIX Type: L8');
        case 'FEAT':
          sendLine('211-Features:\r\n PASV\r\n SIZE\r\n211 End');
        case 'TYPE':
          sendLine('200 Switching to Binary mode.');
        case 'PWD' || 'XPWD':
          sendLine('257 "$cwd" is the current directory');
        case 'CWD':
          cwd = arg.isEmpty ? '/' : arg;
          sendLine('250 Directory changed to $cwd');
        case 'MKD' || 'XMKD':
          sendLine('257 "$arg" created');
        case 'NOOP':
          sendLine('200 NOOP ok');
        case 'PASV':
          await closePasv();
          final bindAddr =
              control.address.type == InternetAddressType.IPv4
                  ? control.address
                  : InternetAddress.loopbackIPv4;
          pasvServer = await ServerSocket.bind(bindAddr, 0);
          final ready = Completer<Socket>();
          dataReady = ready;
          pasvServer!.first.then((dataSock) {
            pendingDataSocket = dataSock;
            if (!ready.isCompleted) ready.complete(dataSock);
          });
          final ipStr = advertisedHost ??
              (control.address.address == '::1'
                  ? '127.0.0.1'
                  : control.address.address);
          final ipParts = ipStr.split('.');
          final p = pasvServer!.port;
          final p1 = (p >> 8) & 0xFF;
          final p2 = p & 0xFF;
          if (ipParts.length == 4) {
            sendLine(
              '227 Entering Passive Mode (${ipParts[0]},${ipParts[1]},${ipParts[2]},${ipParts[3]},$p1,$p2).',
            );
          } else {
            sendLine('227 Entering Passive Mode (127,0,0,1,$p1,$p2).');
          }
        case 'STOR':
          final ready = dataReady;
          if (ready == null) {
            sendLine('425 Use PASV first.');
            return;
          }
          sendLine('150 Ok to send data.');
          final dataSock = await ready.future.timeout(const Duration(seconds: 10));
          final builder = BytesBuilder(copy: false);
          await for (final chunk in dataSock) {
            builder.add(chunk);
          }
          await closePasv();
          final filename = arg.split('/').last.split('\\').last;
          await session.ingestUploadedBytes(
            filename: filename.isEmpty ? 'PUSH_IMAGE.JPG' : filename,
            bytes: builder.takeBytes(),
          );
          sendLine('226 Transfer complete.');
        case 'QUIT':
          sendLine('221 Goodbye.');
          await closePasv();
          await control.close();
        default:
          sendLine('502 Command not implemented: $cmd');
      }
    }

    var chain = Future<void>.value();
    control.listen(
      (chunk) {
        buffer.write(utf8.decode(chunk, allowMalformed: true));
        final content = buffer.toString();
        final lines = content.split('\n');
        buffer.clear();
        if (!content.endsWith('\n')) {
          buffer.write(lines.removeLast());
        } else if (lines.isNotEmpty && lines.last.isEmpty) {
          lines.removeLast();
        }
        for (final l in lines) {
          chain = chain.then((_) => processCommand(l));
        }
      },
      onError: (_) {},
      onDone: () {
        unawaited(closePasv());
      },
    );
  }
}
