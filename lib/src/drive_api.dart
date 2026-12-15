import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'util.dart';

/// 로그인이 필요하거나 만료됨
class AuthException implements Exception {
  const AuthException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Drive가 오류를 돌려줌
class DriveException implements Exception {
  DriveException(this.status, this.message);
  final int status;
  final String message;
  @override
  String toString() => message;
}

/// 접근 토큰을 주는 쪽 (로그인 모듈)
abstract class TokenSource {
  Future<String> accessToken();
  Future<void> invalidate(String token);
}

class DriveFile {
  DriveFile(this.id, this.name, this.appProperties, {this.trashed = false});
  final String id;
  final String name;
  final Map<String, String> appProperties;
  final bool trashed;

  factory DriveFile.fromJson(Map<String, dynamic> j) => DriveFile(
        j['id'] as String,
        (j['name'] as String?) ?? '',
        ((j['appProperties'] as Map?) ?? const {}).map((k, v) => MapEntry('$k', '$v')),
        trashed: (j['trashed'] as bool?) ?? false,
      );
}

class DriveChange {
  DriveChange(this.fileId, {this.removed = false, this.file});
  final String fileId;
  final bool removed;
  final DriveFile? file;
}

class ChangesPage {
  ChangesPage(this.changes, this.newStartPageToken);
  final List<DriveChange> changes;
  final String? newStartPageToken;
}

/// Drive의 앱 전용 숨김 폴더(appDataFolder)만 다룹니다.
abstract class DriveApi {
  Future<List<DriveFile>> listFiles(String query);
  Future<String> getStartPageToken();
  Future<ChangesPage> listChanges(String pageToken);
  Future<Map<String, dynamic>> downloadJson(String fileId);
  Future<Stream<List<int>>> downloadStream(String fileId);
  Future<String> createJson(String name, Map<String, dynamic> obj, Map<String, String> appProperties);
  Future<void> updateJson(String fileId, Map<String, dynamic> obj, Map<String, String> appProperties);
  Future<String> uploadFile(String name, File file, String mimeType, Map<String, String> appProperties,
      {void Function(double progress)? onProgress});
  Future<void> deleteFile(String fileId);
}

class HttpDriveApi implements DriveApi {
  HttpDriveApi(this.tokens, {http.Client? client}) : _client = client ?? http.Client();

  final TokenSource tokens;
  final http.Client _client;

  static const _api = 'https://www.googleapis.com/drive/v3';
  static const _upload = 'https://www.googleapis.com/upload/drive/v3';
  static const _chunk = 8 * 1024 * 1024; // 256KB의 배수
  static const _simpleLimit = 5 * 1024 * 1024;
  static const _timeout = Duration(minutes: 2);

  Future<http.StreamedResponse> _send(
    String method,
    Uri url, {
    Map<String, String>? headers,
    List<int>? body,
    bool retried = false,
  }) async {
    final token = await tokens.accessToken();
    final req = http.Request(method, url)
      ..followRedirects = false
      ..headers.addAll(headers ?? const {})
      ..headers['Authorization'] = 'Bearer $token';
    if (body != null) req.bodyBytes = body;
    final res = await _client.send(req).timeout(_timeout);
    if (res.statusCode == 401) {
      await res.stream.drain<void>();
      await tokens.invalidate(token);
      if (!retried) return _send(method, url, headers: headers, body: body, retried: true);
      throw const AuthException('Google 연결이 만료되었습니다.');
    }
    if (res.statusCode >= 400) {
      final text = await res.stream.bytesToString();
      var detail = '';
      try {
        detail = ((jsonDecode(text) as Map)['error'] as Map)['message'] as String;
      } catch (_) {}
      throw DriveException(res.statusCode, 'Drive 오류 ${res.statusCode}${detail.isEmpty ? '' : ': $detail'}');
    }
    return res;
  }

  Future<Map<String, dynamic>> _json(String method, Uri url, {Map<String, String>? headers, List<int>? body}) async {
    final res = await _send(method, url, headers: headers, body: body);
    final text = await res.stream.bytesToString();
    return text.isEmpty ? <String, dynamic>{} : jsonDecode(text) as Map<String, dynamic>;
  }

  // ---- 목록과 변경 내역 ----

  @override
  Future<List<DriveFile>> listFiles(String query) async {
    final files = <DriveFile>[];
    String? pageToken;
    do {
      final url = Uri.parse('$_api/files').replace(queryParameters: {
        'spaces': 'appDataFolder',
        'q': query,
        'pageSize': '1000',
        'fields': 'nextPageToken, files(id, name, appProperties)',
        'pageToken': ?pageToken,
      });
      final data = await _json('GET', url);
      files.addAll(((data['files'] as List?) ?? const []).map((f) => DriveFile.fromJson(f as Map<String, dynamic>)));
      pageToken = data['nextPageToken'] as String?;
    } while (pageToken != null);
    return files;
  }

  @override
  Future<String> getStartPageToken() async {
    final data = await _json('GET', Uri.parse('$_api/changes/startPageToken'));
    return data['startPageToken'] as String;
  }

  @override
  Future<ChangesPage> listChanges(String pageToken) async {
    final changes = <DriveChange>[];
    String? token = pageToken;
    String? newStart;
    while (token != null) {
      final url = Uri.parse('$_api/changes').replace(queryParameters: {
        'pageToken': token,
        'spaces': 'appDataFolder',
        'pageSize': '1000',
        'fields': 'nextPageToken, newStartPageToken, changes(fileId, removed, file(id, name, trashed, appProperties))',
      });
      final data = await _json('GET', url);
      for (final c in (data['changes'] as List?) ?? const []) {
        final m = c as Map<String, dynamic>;
        final f = m['file'] as Map<String, dynamic>?;
        changes.add(DriveChange(m['fileId'] as String,
            removed: (m['removed'] as bool?) ?? false, file: f == null ? null : DriveFile.fromJson(f)));
      }
      newStart = (data['newStartPageToken'] as String?) ?? newStart;
      token = data['nextPageToken'] as String?;
    }
    return ChangesPage(changes, newStart);
  }

  // ---- 내려받기 ----

  @override
  Future<Map<String, dynamic>> downloadJson(String fileId) =>
      _json('GET', Uri.parse('$_api/files/$fileId?alt=media'));

  @override
  Future<Stream<List<int>>> downloadStream(String fileId) async {
    final res = await _send('GET', Uri.parse('$_api/files/$fileId?alt=media'));
    return res.stream;
  }

  // ---- 올리기 ----

  ({List<int> body, String type}) _multipart(Map<String, dynamic> metadata, List<int> content, String contentType) {
    final boundary = 'memo${randomToken(8)}';
    final b = BytesBuilder(copy: false)
      ..add(utf8.encode('--$boundary\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n'))
      ..add(utf8.encode(jsonEncode(metadata)))
      ..add(utf8.encode('\r\n--$boundary\r\nContent-Type: $contentType\r\n\r\n'))
      ..add(content)
      ..add(utf8.encode('\r\n--$boundary--'));
    return (body: b.takeBytes(), type: 'multipart/related; boundary=$boundary');
  }

  @override
  Future<String> createJson(String name, Map<String, dynamic> obj, Map<String, String> appProperties) async {
    final m = _multipart(
      {'name': name, 'parents': ['appDataFolder'], 'appProperties': appProperties, 'mimeType': 'application/json'},
      utf8.encode(jsonEncode(obj)),
      'application/json',
    );
    final data = await _json('POST', Uri.parse('$_upload/files?uploadType=multipart&fields=id'),
        headers: {'Content-Type': m.type}, body: m.body);
    return data['id'] as String;
  }

  @override
  Future<void> updateJson(String fileId, Map<String, dynamic> obj, Map<String, String> appProperties) async {
    final m = _multipart({'appProperties': appProperties}, utf8.encode(jsonEncode(obj)), 'application/json');
    await _json('PATCH', Uri.parse('$_upload/files/$fileId?uploadType=multipart&fields=id'),
        headers: {'Content-Type': m.type}, body: m.body);
  }

  @override
  Future<String> uploadFile(String name, File file, String mimeType, Map<String, String> appProperties,
      {void Function(double progress)? onProgress}) async {
    final metadata = {'name': name, 'parents': ['appDataFolder'], 'appProperties': appProperties};
    final size = await file.length();

    if (size <= _simpleLimit) {
      final m = _multipart(metadata, await file.readAsBytes(), mimeType);
      final data = await _json('POST', Uri.parse('$_upload/files?uploadType=multipart&fields=id'),
          headers: {'Content-Type': m.type}, body: m.body);
      onProgress?.call(1);
      return data['id'] as String;
    }

    // 큰 파일: 이어 올리기(resumable)로 조각씩 보냅니다.
    final init = await _send(
      'POST',
      Uri.parse('$_upload/files?uploadType=resumable&fields=id'),
      headers: {
        'Content-Type': 'application/json; charset=UTF-8',
        'X-Upload-Content-Type': mimeType,
        'X-Upload-Content-Length': '$size',
      },
      body: utf8.encode(jsonEncode(metadata)),
    );
    await init.stream.drain<void>();
    final session = init.headers['location'];
    if (session == null) throw DriveException(0, 'Drive 업로드를 시작하지 못했습니다.');

    final raf = await file.open();
    try {
      var start = 0;
      while (start < size) {
        final end = min(start + _chunk, size);
        await raf.setPosition(start);
        final bytes = await raf.read(end - start);
        final res = await _send('PUT', Uri.parse(session),
            headers: {'Content-Range': 'bytes $start-${end - 1}/$size'}, body: bytes);
        onProgress?.call(end / size);
        if (res.statusCode == 200 || res.statusCode == 201) {
          final data = jsonDecode(await res.stream.bytesToString()) as Map<String, dynamic>;
          return data['id'] as String;
        }
        await res.stream.drain<void>();
        // 308: 받은 위치(Range 헤더) 다음부터 이어서 보냄
        final range = res.headers['range'];
        start = range != null ? int.parse(range.split('-').last) + 1 : end;
      }
    } finally {
      await raf.close();
    }
    throw DriveException(0, 'Drive 업로드가 끝나지 않았습니다.');
  }

  @override
  Future<void> deleteFile(String fileId) async {
    try {
      final res = await _send('DELETE', Uri.parse('$_api/files/$fileId'));
      await res.stream.drain<void>();
    } on DriveException catch (e) {
      if (e.status != 404) rethrow;
    }
  }
}
