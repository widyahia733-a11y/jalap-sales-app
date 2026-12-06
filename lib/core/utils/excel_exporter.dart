import 'dart:convert';
import 'dart:typed_data';

import 'excel_download_stub.dart'
    if (dart.library.html) 'excel_download_web.dart'
    if (dart.library.io) 'excel_download_io.dart';

/// خلية بيانات لملف Excel (`.xlsx`)
class ExcelCellValue {
  final Object? value;
  final bool isNumeric;
  final int styleIndex;

  const ExcelCellValue.text(String text, {this.styleIndex = 0})
      : value = text,
        isNumeric = false;

  const ExcelCellValue.number(num number, {this.styleIndex = 0})
      : value = number,
        isNumeric = true;
}

/// مولّد ومحمّل ملفات Excel (`.xlsx` - Office Open XML) بترميز UTF-8 واتجاه عربي (RTL)
/// دون الحاجة لأي مكتبات خارجية، مع دعم التنزيل المباشر في المتصفح وحفظ الملف محلياً على سطح المكتب.
class ExcelExporter {
  ExcelExporter._();

  static Future<String?> exportAndDownloadXlsx({
    required String fileName,
    required String sheetName,
    required List<List<ExcelCellValue>> rows,
    List<double>? columnWidths,
  }) async {
    final bytes = buildXlsxBytes(
      sheetName: sheetName,
      rows: rows,
      columnWidths: columnWidths,
    );
    return saveOrDownloadExcelBytes(bytes, fileName);
  }

  static Uint8List buildXlsxBytes({
    required String sheetName,
    required List<List<ExcelCellValue>> rows,
    List<double>? columnWidths,
  }) {
    final safeSheetName = _escapeXml(_sanitizeXmlText(sheetName));

    const contentTypesXml = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
  <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
  <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
</Types>''';

    const rootRelsXml = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
</Relationships>''';

    const workbookRelsXml = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
</Relationships>''';

    final workbookXml = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <sheets>
    <sheet name="$safeSheetName" sheetId="1" r:id="rId1"/>
  </sheets>
</workbook>''';

    const stylesXml = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <fonts count="3">
    <font><sz val="11"/><color rgb="FF0A1931"/><name val="Calibri"/></font>
    <font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Calibri"/></font>
    <font><b/><sz val="11"/><color rgb="FF0A1931"/><name val="Calibri"/></font>
  </fonts>
  <fills count="4">
    <fill><patternFill patternType="none"/></fill>
    <fill><patternFill patternType="gray125"/></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FF0A1931"/></patternFill></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FFFDF7E2"/></patternFill></fill>
  </fills>
  <borders count="2">
    <border><left/><right/><top/><bottom/><diagonal/></border>
    <border>
      <left style="thin"><color rgb="FFD0D7DE"/></left>
      <right style="thin"><color rgb="FFD0D7DE"/></right>
      <top style="thin"><color rgb="FFD0D7DE"/></top>
      <bottom style="thin"><color rgb="FFD0D7DE"/></bottom>
      <diagonal/>
    </border>
  </borders>
  <cellStyleXfs count="1">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
  </cellStyleXfs>
  <cellXfs count="3">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="1" xfId="0" applyBorder="1" applyAlignment="1"><alignment horizontal="right" vertical="center"/></xf>
    <xf numFmtId="0" fontId="1" fillId="2" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="0" fontId="2" fillId="3" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="right" vertical="center"/></xf>
  </cellXfs>
</styleSheet>''';

    final sheetBuffer = StringBuffer();
    sheetBuffer.write(
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
      '<sheetViews><sheetView workbookViewId="0" rightToLeft="1"/></sheetViews>',
    );

    if (columnWidths != null && columnWidths.isNotEmpty) {
      sheetBuffer.write('<cols>');
      for (int i = 0; i < columnWidths.length; i++) {
        final colIndex = i + 1;
        sheetBuffer.write(
          '<col min="$colIndex" max="$colIndex" width="${columnWidths[i]}" customWidth="1"/>',
        );
      }
      sheetBuffer.write('</cols>');
    }

    sheetBuffer.write('<sheetData>');
    for (int r = 0; r < rows.length; r++) {
      final rowIndex = r + 1;
      sheetBuffer.write('<row r="$rowIndex">');
      final rowCells = rows[r];
      for (int c = 0; c < rowCells.length; c++) {
        final cell = rowCells[c];
        final ref = '${_columnLetters(c)}$rowIndex';
        if (cell.isNumeric && cell.value is num) {
          sheetBuffer.write(
            '<c r="$ref" s="${cell.styleIndex}" t="n"><v>${cell.value}</v></c>',
          );
        } else {
          final text = _escapeXml(_sanitizeXmlText(cell.value?.toString() ?? ''));
          sheetBuffer.write(
            '<c r="$ref" s="${cell.styleIndex}" t="inlineStr"><is><t xml:space="preserve">$text</t></is></c>',
          );
        }
      }
      sheetBuffer.write('</row>');
    }
    sheetBuffer.write('</sheetData></worksheet>');

    final files = <String, Uint8List>{
      '[Content_Types].xml': Uint8List.fromList(utf8.encode(contentTypesXml)),
      '_rels/.rels': Uint8List.fromList(utf8.encode(rootRelsXml)),
      'xl/_rels/workbook.xml.rels':
          Uint8List.fromList(utf8.encode(workbookRelsXml)),
      'xl/workbook.xml': Uint8List.fromList(utf8.encode(workbookXml)),
      'xl/styles.xml': Uint8List.fromList(utf8.encode(stylesXml)),
      'xl/worksheets/sheet1.xml':
          Uint8List.fromList(utf8.encode(sheetBuffer.toString())),
    };

    return _buildZipStore(files);
  }

  static String _columnLetters(int zeroBasedCol) {
    int n = zeroBasedCol + 1;
    final buffer = StringBuffer();
    while (n > 0) {
      final rem = (n - 1) % 26;
      buffer.write(String.fromCharCode(65 + rem));
      n = (n - 1) ~/ 26;
    }
    return buffer.toString().split('').reversed.join();
  }

  static String _sanitizeXmlText(String input) {
    final buffer = StringBuffer();
    for (final rune in input.runes) {
      if (rune == 0x09 ||
          rune == 0x0A ||
          rune == 0x0D ||
          (rune >= 0x20 && rune <= 0xD7FF) ||
          (rune >= 0xE000 && rune <= 0xFFFD)) {
        buffer.writeCharCode(rune);
      }
    }
    return buffer.toString();
  }

  static String _escapeXml(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }

  static final List<int> _crc32Table = List<int>.generate(256, (i) {
    int c = i;
    for (int k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
    return c;
  });

  static int _crc32(Uint8List data) {
    int crc = 0xFFFFFFFF;
    for (final b in data) {
      crc = _crc32Table[(crc ^ b) & 0xFF] ^ (crc >>> 8);
    }
    return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }

  static Uint8List _buildZipStore(Map<String, Uint8List> entries) {
    final out = BytesBuilder(copy: false);
    final centralDir = BytesBuilder(copy: false);
    int offset = 0;

    entries.forEach((name, data) {
      final nameBytes = Uint8List.fromList(utf8.encode(name));
      final crc = _crc32(data);
      final size = data.length;

      final localHeader = ByteData(30);
      localHeader.setUint32(0, 0x04034B50, Endian.little);
      localHeader.setUint16(4, 20, Endian.little); // version needed
      localHeader.setUint16(6, 0x0800, Endian.little); // UTF-8 flag
      localHeader.setUint16(8, 0, Endian.little); // STORE
      localHeader.setUint16(10, 0, Endian.little); // mod time
      localHeader.setUint16(12, 0x5421, Endian.little); // mod date
      localHeader.setUint32(14, crc, Endian.little);
      localHeader.setUint32(18, size, Endian.little);
      localHeader.setUint32(22, size, Endian.little);
      localHeader.setUint16(26, nameBytes.length, Endian.little);
      localHeader.setUint16(28, 0, Endian.little);

      out.add(localHeader.buffer.asUint8List());
      out.add(nameBytes);
      out.add(data);

      final cdHeader = ByteData(46);
      cdHeader.setUint32(0, 0x02014B50, Endian.little);
      cdHeader.setUint16(4, 20, Endian.little);
      cdHeader.setUint16(6, 20, Endian.little);
      cdHeader.setUint16(8, 0x0800, Endian.little);
      cdHeader.setUint16(10, 0, Endian.little);
      cdHeader.setUint16(12, 0, Endian.little);
      cdHeader.setUint16(14, 0x5421, Endian.little);
      cdHeader.setUint32(16, crc, Endian.little);
      cdHeader.setUint32(20, size, Endian.little);
      cdHeader.setUint32(24, size, Endian.little);
      cdHeader.setUint16(28, nameBytes.length, Endian.little);
      cdHeader.setUint16(30, 0, Endian.little);
      cdHeader.setUint16(32, 0, Endian.little);
      cdHeader.setUint16(34, 0, Endian.little);
      cdHeader.setUint16(36, 0, Endian.little);
      cdHeader.setUint32(38, 0, Endian.little);
      cdHeader.setUint32(42, offset, Endian.little);

      centralDir.add(cdHeader.buffer.asUint8List());
      centralDir.add(nameBytes);

      offset += 30 + nameBytes.length + size;
    });

    final cdBytes = centralDir.toBytes();
    final eocd = ByteData(22);
    eocd.setUint32(0, 0x06054B50, Endian.little);
    eocd.setUint16(4, 0, Endian.little);
    eocd.setUint16(6, 0, Endian.little);
    eocd.setUint16(8, entries.length, Endian.little);
    eocd.setUint16(10, entries.length, Endian.little);
    eocd.setUint32(12, cdBytes.length, Endian.little);
    eocd.setUint32(16, offset, Endian.little);
    eocd.setUint16(20, 0, Endian.little);

    out.add(cdBytes);
    out.add(eocd.buffer.asUint8List());
    return out.toBytes();
  }
}
