import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart' show getCrc32;
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';

// ── Where a survey was made ──────────────────────────────────────────────────
// Indoors, satellite signals barely reach the phone, so the fused provider
// locates it mostly from Wi-Fi and cell towers. That is accurate to tens of
// metres: enough to show which building a survey was made in, not where in
// the room. The position on the floor plan still comes from the user's tap or
// from counted steps.

/// One location fix.
@immutable
class GeoFix {
  final double latitude;
  final double longitude;
  final double accuracyM; // radius in metres, 68% confidence
  final DateTime time; // when the fix was taken
  final bool mocked; // came from a mock-location app

  const GeoFix({
    required this.latitude,
    required this.longitude,
    required this.accuracyM,
    required this.time,
    this.mocked = false,
  });

  GeoFix.fromPosition(Position p)
      : this(
          latitude: p.latitude,
          longitude: p.longitude,
          accuracyM: p.accuracy,
          time: p.timestamp,
          mocked: p.isMocked,
        );

  /// e.g. "7.893612, 98.352249 ±12 m"
  String get label =>
      '${latitude.toStringAsFixed(6)}, ${longitude.toStringAsFixed(6)} ±${accuracyM.round()} m';

  @override
  bool operator ==(Object other) =>
      other is GeoFix &&
      other.latitude == latitude &&
      other.longitude == longitude &&
      other.accuracyM == accuracyM &&
      other.time == time &&
      other.mocked == mocked;

  @override
  int get hashCode => Object.hash(latitude, longitude, accuracyM, time, mocked);
}

/// The most accurate fix (the latest of equals), which stands for the whole
/// survey in exported files; null when there is none.
GeoFix? bestFix(Iterable<GeoFix?> fixes) {
  GeoFix? best;
  for (final f in fixes) {
    if (f == null) continue;
    if (best == null ||
        f.accuracyM < best.accuracyM ||
        (f.accuracyM == best.accuracyM && f.time.isAfter(best.time))) {
      best = f;
    }
  }
  return best;
}

enum GeoProblem {
  off('Location is off'),
  noPermission('No location permission'),
  unavailable('Location unavailable');

  const GeoProblem(this.label);
  final String label;
}

/// Follows the phone's location while the Mapper or Tracker is in use, so
/// every point can store where it was measured.
class GeoTracker {
  GeoTracker(this._onChanged);

  final VoidCallback _onChanged;

  // An older fix may be from somewhere else
  static const _maxAge = Duration(minutes: 2);

  GeoFix? _latest;
  GeoProblem? problem; // why there is no fix
  StreamSubscription<Position>? _sub;
  int _session = 0; // a later start() or stop() makes an earlier start() give up

  /// The latest fix, unless it is too old to tell where the phone is now.
  GeoFix? get current {
    final fix = _latest;
    return fix != null && DateTime.now().difference(fix.time) < _maxAge ? fix : null;
  }

  // Listeners are told only after an await, never during a build
  Future<void> start() async {
    stop();
    problem = null;
    final session = _session;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        _fail(session, GeoProblem.off);
        return;
      }
      final permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        _fail(session, GeoProblem.noPermission);
        return;
      }
      final last = await Geolocator.getLastKnownPosition();
      if (session != _session) return;
      if (last != null) _set(GeoFix.fromPosition(last)); // [current] skips it if old
      _sub = Geolocator.getPositionStream(
        locationSettings: AndroidSettings(
          accuracy: LocationAccuracy.high,
          intervalDuration: const Duration(seconds: 5),
        ),
      ).listen(
        (p) => _set(GeoFix.fromPosition(p)),
        onError: (Object e) => _fail(
          session,
          e is LocationServiceDisabledException ? GeoProblem.off : GeoProblem.unavailable,
        ),
      );
    } catch (_) {
      _fail(session, GeoProblem.unavailable);
    }
  }

  void stop() {
    _session++;
    _sub?.cancel();
    _sub = null;
  }

  /// Opens what keeps the location away. Coming back from the system settings
  /// resumes the app, which starts the tracker again.
  Future<void> resolve() async {
    if (problem == GeoProblem.off) {
      await Geolocator.openLocationSettings();
      return;
    }
    final permission = await Geolocator.requestPermission();
    if (permission == LocationPermission.deniedForever) {
      await Geolocator.openAppSettings();
      return;
    }
    await start();
  }

  void _set(GeoFix fix) {
    _latest = fix;
    problem = null;
    _onChanged();
  }

  void _fail(int session, GeoProblem reason) {
    if (session != _session) return;
    problem = reason;
    _onChanged();
  }
}

/// Shows whether new points get a location; tapping it fixes what is missing.
class GpsChip extends StatelessWidget {
  final GeoTracker geo;
  const GpsChip({super.key, required this.geo});

  @override
  Widget build(BuildContext context) {
    final problem = geo.problem;
    final fix = geo.current;
    final (IconData icon, Color color, String label) = switch ((problem, fix)) {
      (final GeoProblem p, _) => (Icons.location_off, Colors.red, p.label),
      (_, null) => (Icons.location_searching, Colors.grey, 'Finding GPS…'),
      (_, final GeoFix f) when f.mocked => (Icons.wrong_location, Colors.orange, 'GPS may be fake'),
      (_, final GeoFix f) => (Icons.location_on, Colors.green, 'GPS ±${f.accuracyM.round()} m'),
    };
    return ActionChip(
      avatar: Icon(icon, size: 16, color: color),
      label: Text(label),
      onPressed: () {
        if (problem != null) {
          geo.resolve();
          return;
        }
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(fix == null
              ? 'Waiting for a location fix'
              : 'GPS ${fix.label}, saved with every point'
                  '${fix.mocked ? '. A mock-location app may be supplying it.' : ''}'),
          duration: const Duration(seconds: 3),
        ));
      },
    );
  }
}

// ── EXIF ─────────────────────────────────────────────────────────────────────
// Exported images carry a standard EXIF block (a small TIFF structure): the
// app, the time and, when known, the GPS position in a GPS IFD. Photo apps
// such as Google Photos read it from the JPEG and pin the image on a map.

const _typeByte = 1;
const _typeAscii = 2;
const _typeLong = 4;
const _typeRational = 5;

class _Tag {
  final int id;
  final int type;
  final int count;
  final Uint8List value; // big-endian

  _Tag(this.id, this.type, this.count, this.value);

  // EXIF text is 7-bit ASCII ending in NUL
  factory _Tag.ascii(int id, String text) {
    final bytes = [for (final c in text.codeUnits) c < 0x20 || c > 0x7E ? 0x3F : c, 0];
    return _Tag(id, _typeAscii, bytes.length, Uint8List.fromList(bytes));
  }

  _Tag.bytes(int id, List<int> bytes)
      : this(id, _typeByte, bytes.length, Uint8List.fromList(bytes));

  _Tag.long(int id, int value) : this(id, _typeLong, 1, _u32(value));

  _Tag.rationals(int id, List<(int, int)> values)
      : this(id, _typeRational, values.length, Uint8List.fromList([
          for (final (n, d) in values) ...[..._u32(n), ..._u32(d)],
        ]));
}

Uint8List _u16(int v) => Uint8List(2)..buffer.asByteData().setUint16(0, v);
Uint8List _u32(int v) => Uint8List(4)..buffer.asByteData().setUint32(0, v);

String _two(int n) => n.toString().padLeft(2, '0');

/// EXIF data for an exported report, as a big-endian TIFF structure.
Uint8List exifTiff({required DateTime created, String? description, GeoFix? location}) {
  final t = created;
  final ifd0 = [
    if (description != null) _Tag.ascii(0x010E, description), // ImageDescription
    _Tag.ascii(0x0131, 'SignalScout'), // Software
    _Tag.ascii(0x0132, // DateTime, local time
        '${t.year}:${_two(t.month)}:${_two(t.day)} ${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}'),
  ];
  if (location == null) return _tiff(ifd0, null);

  final utc = location.time.toUtc();
  final gps = [
    _Tag.bytes(0x0000, [2, 3, 0, 0]), // GPSVersionID
    _Tag.ascii(0x0001, location.latitude < 0 ? 'S' : 'N'),
    _Tag.rationals(0x0002, _dms(location.latitude)),
    _Tag.ascii(0x0003, location.longitude < 0 ? 'W' : 'E'),
    _Tag.rationals(0x0004, _dms(location.longitude)),
    _Tag.rationals(0x0007, [(utc.hour, 1), (utc.minute, 1), (utc.second, 1)]), // GPSTimeStamp
    _Tag.ascii(0x0012, 'WGS-84'), // GPSMapDatum
    _Tag.ascii(0x001D, '${utc.year}:${_two(utc.month)}:${_two(utc.day)}'), // GPSDateStamp
    _Tag.rationals(0x001F, [((location.accuracyM * 100).round(), 100)]), // GPSHPositioningError
  ];
  return _tiff(ifd0, gps);
}

// Degrees, minutes and seconds; seconds to 1/1000 (about 3 cm), counted in
// whole units so rounding can never give 60 seconds
List<(int, int)> _dms(double degrees) {
  final units = (degrees.abs() * 3600000).round();
  return [(units ~/ 3600000, 1), (units ~/ 60000 % 60, 1), (units % 60000, 1000)];
}

Uint8List _tiff(List<_Tag> ifd0, List<_Tag>? gps) {
  const header = [0x4D, 0x4D, 0x00, 0x2A, 0x00, 0x00, 0x00, 0x08]; // "MM", 42, IFD0 at 8
  if (gps == null) return Uint8List.fromList([...header, ..._ifd(ifd0, 8)]);
  // The GPS IFD follows IFD0. Tags are in ascending order, so the pointer
  // (0x8825) goes last; its value doesn't change IFD0's size.
  final tags = [...ifd0, _Tag.long(0x8825, 0)];
  final gpsAt = 8 + _ifd(tags, 8).length;
  tags.last = _Tag.long(0x8825, gpsAt);
  return Uint8List.fromList([...header, ..._ifd(tags, 8), ..._ifd(gps, gpsAt)]);
}

// One IFD that starts `at` bytes into the TIFF: entry count, 12-byte entries,
// the next-IFD offset (none), then the values longer than 4 bytes, each at an
// even offset
Uint8List _ifd(List<_Tag> tags, int at) {
  final out = BytesBuilder();
  final values = BytesBuilder();
  final valuesAt = at + 2 + 12 * tags.length + 4;
  out.add(_u16(tags.length));
  for (final tag in tags) {
    out
      ..add(_u16(tag.id))
      ..add(_u16(tag.type))
      ..add(_u32(tag.count));
    if (tag.value.length <= 4) {
      out
        ..add(tag.value)
        ..add(Uint8List(4 - tag.value.length));
    } else {
      out.add(_u32(valuesAt + values.length));
      values.add(tag.value);
      if (values.length.isOdd) values.addByte(0);
    }
  }
  out
    ..add(_u32(0))
    ..add(values.takeBytes());
  return out.takeBytes();
}

bool _bytesAt(Uint8List data, int at, List<int> expected) {
  if (at + expected.length > data.length) return false;
  for (var i = 0; i < expected.length; i++) {
    if (data[at + i] != expected[i]) return false;
  }
  return true;
}

final _exifHeader = ascii.encode('Exif\x00\x00');

/// The JPEG with [tiff] as its EXIF segment, right after the start marker as
/// cameras write it. A JFIF header or older EXIF segment there is replaced.
Uint8List jpegWithExif(Uint8List jpeg, Uint8List tiff) {
  if (!_bytesAt(jpeg, 0, const [0xFF, 0xD8])) throw const FormatException('Not a JPEG');
  final kept = BytesBuilder(copy: false);
  var pos = 2;
  // The application segments (APP0–APP15) at the start
  while (pos + 4 <= jpeg.length && jpeg[pos] == 0xFF && jpeg[pos + 1] >= 0xE0 && jpeg[pos + 1] <= 0xEF) {
    final end = pos + 2 + (jpeg[pos + 2] << 8 | jpeg[pos + 3]);
    if (end > jpeg.length) throw const FormatException('Truncated JPEG');
    final jfif = jpeg[pos + 1] == 0xE0 && _bytesAt(jpeg, pos + 4, ascii.encode('JFIF\x00'));
    final exif = jpeg[pos + 1] == 0xE1 && _bytesAt(jpeg, pos + 4, _exifHeader);
    if (!jfif && !exif) kept.add(Uint8List.sublistView(jpeg, pos, end));
    pos = end;
  }
  final length = 2 + _exifHeader.length + tiff.length;
  if (length > 0xFFFF) throw ArgumentError('EXIF block too large');
  return (BytesBuilder(copy: false)
        ..add(const [0xFF, 0xD8, 0xFF, 0xE1])
        ..add(_u16(length))
        ..add(_exifHeader)
        ..add(tiff)
        ..add(kept.takeBytes())
        ..add(Uint8List.sublistView(jpeg, pos)))
      .takeBytes();
}

/// The PNG with [tiff] in an eXIf chunk, which has to come before the image
/// data (IDAT).
Uint8List pngWithExif(Uint8List png, Uint8List tiff) {
  const signature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  if (!_bytesAt(png, 0, signature)) throw const FormatException('Not a PNG');
  var pos = signature.length;
  while (pos + 8 <= png.length) {
    final length = ByteData.sublistView(png, pos, pos + 4).getUint32(0);
    if (_bytesAt(png, pos + 4, ascii.encode('IDAT'))) {
      final typed = Uint8List.fromList([...ascii.encode('eXIf'), ...tiff]);
      return (BytesBuilder(copy: false)
            ..add(Uint8List.sublistView(png, 0, pos))
            ..add(_u32(tiff.length))
            ..add(typed)
            ..add(_u32(getCrc32(typed)))
            ..add(Uint8List.sublistView(png, pos)))
          .takeBytes();
    }
    pos += 12 + length; // length, type, data, CRC
  }
  throw const FormatException('PNG has no image data');
}
