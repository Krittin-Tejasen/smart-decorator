import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';

import 'api_service.dart';

class DebugService {
  final Dio _dio = ApiService().dio;

  /// Downloads the sizing debug zip from the backend and saves it to the
  /// app's Documents folder (visible in Files app on iOS).
  /// Returns the saved file path on success, throws on failure.
  Future<String> saveSizingLog() async {
    final response = await _dio.get<List<int>>(
      '/debug/sizing-log',
      options: Options(responseType: ResponseType.bytes),
    );

    final bytes = response.data;
    if (bytes == null || bytes.isEmpty) {
      throw Exception('Backend returned an empty file');
    }

    final dir = await getApplicationDocumentsDirectory();
    final ts = DateTime.now().millisecondsSinceEpoch;
    final file = File('${dir.path}/sizing_debug_$ts.zip');
    await file.writeAsBytes(bytes);
    return file.path;
  }

  /// Fetches the per-item debug JSON files produced by the last run.
  /// Returns an empty list when DEBUG_SIZING is not set on the backend.
  /// Each entry is {"filename": "...", "content": {...}}.
  Future<List<Map<String, dynamic>>> fetchSizingLogJson() async {
    final response =
        await _dio.get<Map<String, dynamic>>('/debug/sizing-log/json');
    final files = response.data?['files'] as List? ?? [];
    return files.cast<Map<String, dynamic>>();
  }

  /// Tells the backend to delete all files in debug_sizing/ so the next
  /// run starts fresh.
  Future<int> clearSizingLog() async {
    final response = await _dio.delete<Map<String, dynamic>>('/debug/sizing-log');
    return (response.data?['deleted'] as num?)?.toInt() ?? 0;
  }
}
