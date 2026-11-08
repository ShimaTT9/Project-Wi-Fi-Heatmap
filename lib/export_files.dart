import 'package:archive/archive.dart';
import 'package:flutter/services.dart';

// Native handler in MainActivity.kt
const _channel = MethodChannel('com.example.my_first_app/files');

/// The PNG as a JPEG, encoded by Android, which is far faster than Dart.
Future<Uint8List> pngToJpeg(Uint8List png, {int quality = 92}) async =>
    (await _channel.invokeMethod<Uint8List>('pngToJpeg', {'png': png, 'quality': quality}))!;

/// Saves a file to Download/SignalScout and returns where it went, e.g.
/// "Download/SignalScout/report.csv". Android renames the file if the name is
/// taken. Needs Android 10 or later.
Future<String> saveToDownloads(String name, String mimeType, Uint8List bytes) async =>
    (await _channel.invokeMethod<String>(
      'saveToDownloads',
      {'name': name, 'mime': mimeType, 'bytes': bytes},
    ))!;

/// One ZIP holding every file of a report. Images and PDFs are compressed
/// already, so they are stored as they are; text is deflated.
Uint8List exportZip(Map<String, Uint8List> files, {String? comment}) {
  final archive = Archive()..comment = comment;
  for (final MapEntry(key: name, value: bytes) in files.entries) {
    archive.addFile(name.endsWith('.csv')
        ? ArchiveFile.bytes(name, bytes)
        : ArchiveFile.noCompress(name, bytes.length, bytes));
  }
  return ZipEncoder().encodeBytes(archive);
}
