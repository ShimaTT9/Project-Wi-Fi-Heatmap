import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart' show getCrc32;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:my_first_app/geotag.dart';

void main() {
  // PSU Phuket, at 10:31:15 local time (03:31:15 UTC)
  final fix = GeoFix(
    latitude: 7.8936123,
    longitude: 98.3522494,
    accuracyM: 12.5,
    time: DateTime.utc(2026, 11, 8, 3, 31, 15),
  );
  final created = DateTime(2026, 11, 8, 10, 35, 11);

  // Reads EXIF back with the image package, an independent parser
  img.ExifData readExif(Uint8List tiff) {
    final jpeg = jpegWithExif(img.encodeJpg(img.Image(width: 8, height: 8)), tiff);
    return img.decodeJpgExif(jpeg)!;
  }

  double degrees(img.IfdValue v) => v.toDouble(0) + v.toDouble(1) / 60 + v.toDouble(2) / 3600;

  group('exifTiff', () {
    test('GPS position, time and accuracy as photo apps read them', () {
      final exif = readExif(exifTiff(created: created, location: fix));
      final gps = exif.gpsIfd;
      expect(gps.gpsLatitudeRef, 'N');
      expect(degrees(gps.data[0x0002]!), closeTo(7.8936123, 1e-6));
      expect(gps.gpsLongitudeRef, 'E');
      expect(degrees(gps.data[0x0004]!), closeTo(98.3522494, 1e-6));
      expect([for (var i = 0; i < 3; i++) gps.data[0x0007]!.toDouble(i)], [3, 31, 15]);
      expect(gps.data[0x001D].toString(), '2026:11:08');
      expect(gps.data[0x001F]!.toDouble(), 12.5);
      expect(gps.data[0x0012].toString(), 'WGS-84');
    });

    test('south and west are written as references, not signs', () {
      final gps = readExif(exifTiff(
        created: created,
        location: GeoFix(latitude: -33.8688, longitude: -70.6693, accuracyM: 3, time: fix.time),
      )).gpsIfd;
      expect(gps.gpsLatitudeRef, 'S');
      expect(degrees(gps.data[0x0002]!), closeTo(33.8688, 1e-6));
      expect(gps.gpsLongitudeRef, 'W');
      expect(degrees(gps.data[0x0004]!), closeTo(70.6693, 1e-6));
    });

    test('seconds that round up carry into the minutes', () {
      // 0.9999999° is 59′ 59.99964″, which rounds to 60″ at 1/1000″
      final gps = readExif(exifTiff(
        created: created,
        location: GeoFix(latitude: 0.9999999, longitude: 1, accuracyM: 1, time: fix.time),
      )).gpsIfd;
      final lat = gps.data[0x0002]!;
      expect([lat.toDouble(0), lat.toDouble(1), lat.toDouble(2)], [1, 0, 0]);
    });

    test('app, time and description in the main IFD', () {
      final ifd0 = readExif(exifTiff(
        created: created,
        description: 'SignalScout Wi-Fi Mapper report',
        location: fix,
      )).imageIfd;
      expect(ifd0.software, 'SignalScout');
      expect(ifd0.imageDescription, 'SignalScout Wi-Fi Mapper report');
      expect(ifd0.data[0x0132].toString(), '2026:11:08 10:35:11');
    });

    test('without a fix there is no GPS IFD', () {
      final exif = readExif(exifTiff(created: created));
      expect(exif.imageIfd.software, 'SignalScout');
      expect(exif.imageIfd.sub.containsKey('gps'), isFalse);
    });
  });

  group('jpegWithExif', () {
    final jpeg = img.encodeJpg(img.Image(width: 8, height: 8));
    final tiff = exifTiff(created: created, location: fix);

    test('EXIF goes right after the start marker, in place of JFIF', () {
      expect(jpeg.sublist(0, 4), [0xFF, 0xD8, 0xFF, 0xE0]); // JFIF first
      final tagged = jpegWithExif(jpeg, tiff);
      expect(tagged.sublist(0, 4), [0xFF, 0xD8, 0xFF, 0xE1]);
      expect(ascii.decode(tagged.sublist(6, 10)), 'Exif');
      expect(ascii.decode(tagged, allowInvalid: true).contains('JFIF'), isFalse);
      expect(img.decodeJpg(tagged)?.width, 8); // still a valid image
    });

    test('tagging twice keeps one EXIF segment', () {
      final twice = jpegWithExif(jpegWithExif(jpeg, tiff), tiff);
      expect(twice.length, jpegWithExif(jpeg, tiff).length);
    });

    test('rejects other data', () {
      expect(() => jpegWithExif(Uint8List.fromList([1, 2, 3, 4]), tiff), throwsFormatException);
    });
  });

  group('pngWithExif', () {
    final png = img.encodePng(img.Image(width: 4, height: 4));
    final tiff = exifTiff(created: created, location: fix);

    // Chunks in order as (type, data), checking each CRC
    List<(String, Uint8List)> chunks(Uint8List data) {
      final found = <(String, Uint8List)>[];
      var pos = 8;
      while (pos + 8 <= data.length) {
        final length = ByteData.sublistView(data, pos, pos + 4).getUint32(0);
        final typed = data.sublist(pos + 4, pos + 8 + length);
        final type = ascii.decode(typed.sublist(0, 4));
        final crc = ByteData.sublistView(data, pos + 8 + length, pos + 12 + length).getUint32(0);
        expect(crc, getCrc32(typed), reason: 'CRC of $type');
        found.add((type, typed.sublist(4)));
        pos += 12 + length;
      }
      return found;
    }

    test('an eXIf chunk with the EXIF data comes before the image data', () {
      final tagged = pngWithExif(png, tiff);
      final found = chunks(tagged);
      final types = [for (final (type, _) in found) type];
      expect(types.first, 'IHDR');
      expect(types.where((t) => t == 'eXIf'), hasLength(1));
      expect(types.indexOf('eXIf'), lessThan(types.indexOf('IDAT')));
      expect(types.last, 'IEND');
      expect(found.firstWhere((c) => c.$1 == 'eXIf').$2, tiff);
      expect(img.decodePng(tagged)?.width, 4); // still a valid image
    });

    test('rejects other data', () {
      expect(() => pngWithExif(Uint8List.fromList(List.filled(16, 0)), tiff), throwsFormatException);
    });
  });

  test('label shows six decimals and whole metres', () {
    expect(fix.label, '7.893612, 98.352249 ±13 m');
  });
}
