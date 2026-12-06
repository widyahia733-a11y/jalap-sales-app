import 'dart:io';
import 'dart:typed_data';

Future<String?> saveOrDownloadExcelBytes(
  Uint8List bytes,
  String fileName,
) async {
  final String? homeDir =
      Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];
  Directory targetDir = Directory.systemTemp;
  if (homeDir != null && homeDir.isNotEmpty) {
    final downloadsDir = Directory('$homeDir${Platform.pathSeparator}Downloads');
    if (await downloadsDir.exists()) {
      targetDir = downloadsDir;
    }
  }
  final file = File('${targetDir.path}${Platform.pathSeparator}$fileName');
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}
