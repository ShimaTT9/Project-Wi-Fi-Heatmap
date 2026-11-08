import 'dart:typed_data';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'map_report.dart';
import 'signal_point.dart';

/// PDF report: the report image on the first page, then every measurement in
/// a table. The survey location is printed on the table pages and stored in
/// the document properties (subject and keywords).
Future<Uint8List> renderPdfReport({
  required Uint8List reportJpeg,
  required List<SignalPoint> points,
  required double aspect,
  required String title,
  required DateTime createdAt,
  double? widthMeters,
  String? network,
}) {
  final where = surveyLocation(points);
  final fix = where.fix;
  final gps = surveyLocationLabel(where);
  final doc = pw.Document(
    title: 'SignalScout · $title',
    author: 'SignalScout',
    creator: 'SignalScout',
    subject: 'Wi-Fi survey, ${formatTimestamp(createdAt)}. $gps',
    keywords: [
      'Wi-Fi',
      'heatmap',
      if (fix != null) 'GPS ${fix.latitude.toStringAsFixed(6)} ${fix.longitude.toStringAsFixed(6)}',
    ].join(', '),
  );

  doc.addPage(pw.Page(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(24),
    build: (_) => pw.Center(
      child: pw.Image(pw.MemoryImage(reportJpeg), fit: pw.BoxFit.contain),
    ),
  ));

  final table = signalTable(points, aspect, widthMeters: widthMeters);
  final info = [
    formatTimestamp(createdAt),
    if (network != null) 'Network: $network',
    '${points.length} points',
    if (widthMeters != null) 'Floor width: ${widthMeters.toStringAsFixed(1)} m',
    gps,
  ].join('   ·   ');
  const small = pw.TextStyle(fontSize: 8, color: PdfColors.grey700);

  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4.landscape,
    margin: const pw.EdgeInsets.all(28),
    footer: (context) => pw.Align(
      alignment: pw.Alignment.centerRight,
      child: pw.Text('Page ${context.pageNumber} of ${context.pagesCount}', style: small),
    ),
    build: (_) => [
      pw.Text(
        'SignalScout · $title: measured points',
        style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold),
      ),
      pw.SizedBox(height: 4),
      pw.Text(_latin1(info), style: small),
      pw.SizedBox(height: 10),
      pw.TableHelper.fromTextArray(
        headers: table.first,
        data: [
          for (final row in table.skip(1)) [for (final cell in row) _latin1(cell)],
        ],
        headerStyle: pw.TextStyle(fontSize: 6.5, fontWeight: pw.FontWeight.bold),
        cellStyle: const pw.TextStyle(fontSize: 6.5),
        cellPadding: const pw.EdgeInsets.symmetric(horizontal: 2, vertical: 1.5),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
        border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
      ),
    ],
  ));
  return doc.save();
}

// The built-in PDF fonts cover Latin-1 only; other characters, such as a Thai
// SSID, become "?" (the report image on page 1 shows them)
String _latin1(String s) => String.fromCharCodes([for (final r in s.runes) r <= 0xFF ? r : 0x3F]);
