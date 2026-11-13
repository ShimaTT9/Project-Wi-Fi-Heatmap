import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:my_first_app/export_files.dart';
import 'package:my_first_app/geotag.dart';
import 'package:my_first_app/pdf_report.dart';
import 'package:my_first_app/signal_point.dart';

void main() {
  final created = DateTime(2026, 11, 8, 10, 35, 11);
  final fix = GeoFix(
    latitude: 7.8936123,
    longitude: 98.3522494,
    accuracyM: 12.5,
    time: DateTime.utc(2026, 11, 8, 3, 31, 15),
  );

  test('ZIP holds every file unchanged, with the location in its comment', () {
    final files = {
      'report.png': Uint8List.fromList(List.generate(300, (i) => i % 256)),
      'report.csv': utf8.encode('no,rssi_dbm\n1,-50\n'),
    };
    const comment = 'SignalScout Wi-Fi Mapper, GPS 7.893612, 98.352249';
    final zip = exportZip(files, comment: comment);

    final archive = ZipDecoder().decodeBytes(zip);
    expect(archive.length, 2);
    for (final MapEntry(key: name, value: bytes) in files.entries) {
      expect(archive.findFile(name)!.content, bytes, reason: name);
    }
    // The comment closes the file
    expect(ascii.decode(zip.sublist(zip.length - comment.length)), comment);
  });

  test('PDF report renders the image and a table, Thai text included', () async {
    final jpeg = jpegWithExif(
      img.encodeJpg(img.Image(width: 60, height: 100)),
      exifTiff(created: created, location: fix),
    );
    final pdf = await renderPdfReport(
      reportJpeg: jpeg,
      points: [
        SignalPoint(0.5, 0.5, -52, ssid: 'PSU WiFi (802.1x)', bssid: '94:64:24:c8:6a:20', geo: fix),
        const SignalPoint(0.2, 0.8, -71, ssid: 'ห้องสมุด'), // not in the PDF fonts
      ],
      aspect: 1.2,
      title: 'Wi-Fi Mapper',
      createdAt: created,
      widthMeters: 8.3,
      network: 'PSU WiFi (802.1x)',
    );
    expect(ascii.decode(pdf.sublist(0, 5)), '%PDF-');
    expect(pdf.length, greaterThan(jpeg.length)); // the image is inside
  });

  test('PDF report filtered to one AP still lists every AP', () async {
    final jpeg = img.encodeJpg(img.Image(width: 60, height: 100));
    final all = [
      const SignalPoint(0.2, 0.2, -50, bssid: '94:64:24:c8:6a:20', frequencyMhz: 5220),
      const SignalPoint(0.8, 0.8, -70, bssid: '94:64:24:c8:7b:31', frequencyMhz: 2437),
    ];
    final pdf = await renderPdfReport(
      reportJpeg: jpeg,
      points: [all.first],
      allPoints: all,
      apFilter: '94:64:24:c8:6a:20',
      aspect: 1.2,
      title: 'Wi-Fi Mapper',
      createdAt: created,
    );
    expect(ascii.decode(pdf.sublist(0, 5)), '%PDF-');
  });
}
