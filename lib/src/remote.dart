import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

/// 아이디·앱 비밀번호가 틀렸거나 연결 정보가 없음
class AuthException implements Exception {
  const AuthException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 서버가 오류를 돌려줌
class RemoteException implements Exception {
  RemoteException(this.status, this.message);
  final int status;
  final String message;
  @override
  String toString() => message;
}

/// 서버에 접속할 정보
class Credentials {
  const Credentials(this.url, this.user, this.password);
  final String url;
  final String user;
  final String password;
}

/// 서버의 메모 저장 공간.
///
/// 구성 (`<주소>/memo-sync/` 아래):
///   notes/<메모id>.json   메모 하나당 파일 하나
///   media/<첨부id>        첨부 원본
abstract class RemoteStore {
  /// 폴더를 만들고 접속을 확인합니다.
  Future<void> prepare();

  /// 서버에 있는 메모 목록: 메모 id → 버전(파일이 바뀌면 달라지는 값)
  Future<Map<String, String>> listNotes();

  /// 없으면 null
  Future<Map<String, dynamic>?> readNote(String noteId);

  /// 올리고 새 버전을 돌려줍니다(모르면 null).
  Future<String?> writeNote(String noteId, Map<String, dynamic> obj);

  Future<Stream<List<int>>> downloadMedia(String attId);
  Future<void> uploadMedia(String attId, File file, {void Function(double progress)? onProgress});
  Future<void> deleteMedia(String attId);
}

/// WebDAV 서버(Koofr, InfiniCLOUD, Nextcloud 등)
class WebDavStore implements RemoteStore {
  WebDavStore(this.credentials, {http.Client? client}) : _client = client ?? http.Client();

  /// 요청할 때마다 부르므로 연결 정보를 바꾸면 바로 반영됩니다.
  final Credentials? Function() credentials;
  final http.Client _client;

  static const appFolder = 'memo-sync';
  static const _timeout = Duration(minutes: 2);

  static const _propfindBody = '<?xml version="1.0" encoding="utf-8"?>'
      '<d:propfind xmlns:d="DAV:"><d:prop><d:getetag/><d:getlastmodified/><d:getcontentlength/>'
      '<d:resourcetype/></d:prop></d:propfind>';

  Credentials get _cred {
    final c = credentials();
    if (c == null) throw const AuthException('서버 연결이 필요합니다.');
    return c;
  }

  /// `<주소>/memo-sync/<parts...>` (폴더면 끝에 /)
  Uri _uri(List<String> parts, {bool folder = false}) {
    final base = Uri.parse(_cred.url.trim());
    final segs = [...base.pathSegments.where((s) => s.isNotEmpty), appFolder, ...parts];
    return base.replace(pathSegments: [...segs, if (folder) '']);
  }

  Future<http.StreamedResponse> _send(
    String method,
    Uri url, {
    Map<String, String>? headers,
    List<int>? body,
    Set<int> allow = const {},
  }) async {
    final c = _cred;
    final req = http.Request(method, url)
      ..headers.addAll(headers ?? const {})
      ..headers['Authorization'] = 'Basic ${base64.encode(utf8.encode('${c.user}:${c.password}'))}';
    if (body != null) req.bodyBytes = body;
    return _check(await _client.send(req).timeout(_timeout), allow);
  }

  Future<http.StreamedResponse> _check(http.StreamedResponse res, Set<int> allow) async {
    final code = res.statusCode;
    if (code < 400 || allow.contains(code)) return res;
    await res.stream.drain<void>();
    if (code == 401) throw const AuthException('아이디 또는 앱 비밀번호가 맞지 않습니다.');
    throw RemoteException(code, switch (code) {
      403 => '서버가 접근을 거부했습니다(403). 앱 비밀번호의 권한을 확인하세요.',
      404 => '서버에서 찾을 수 없습니다(404). WebDAV 주소를 확인하세요.',
      405 => '서버가 이 요청을 받지 않습니다(405). WebDAV 주소가 맞는지 확인하세요.',
      507 => '서버 저장 공간이 부족합니다.',
      _ => '서버 오류 $code',
    });
  }

  // ---- 폴더 ----

  @override
  Future<void> prepare() async {
    // 주소와 아이디·비밀번호가 맞는지 먼저 확인
    final base = Uri.parse(_cred.url.trim());
    final root = base.replace(pathSegments: [...base.pathSegments.where((s) => s.isNotEmpty), '']);
    final res = await _send('PROPFIND', root,
        headers: {'Depth': '0', 'Content-Type': 'application/xml; charset=utf-8'}, body: utf8.encode(_propfindBody));
    await res.stream.drain<void>();
    if (res.statusCode != 207 && res.statusCode != 200) {
      throw RemoteException(res.statusCode, 'WebDAV 서버가 아닌 것 같습니다(${res.statusCode}). 주소를 확인하세요.');
    }
    for (final parts in [<String>[], ['notes'], ['media']]) {
      await _mkcol(_uri(parts, folder: true));
    }
  }

  Future<void> _mkcol(Uri url) async {
    // 이미 있으면 405 (서버에 따라 301·409)
    final res = await _send('MKCOL', url, allow: {405, 409});
    await res.stream.drain<void>();
  }

  // ---- 메모 ----

  @override
  Future<Map<String, String>> listNotes() async {
    final res = await _send('PROPFIND', _uri(['notes'], folder: true),
        headers: {'Depth': '1', 'Content-Type': 'application/xml; charset=utf-8'}, body: utf8.encode(_propfindBody));
    final entries = parseMultistatus(await res.stream.bytesToString());
    return {
      for (final e in entries)
        if (!e.isFolder && e.name.endsWith('.json')) e.name.substring(0, e.name.length - 5): e.version,
    };
  }

  @override
  Future<Map<String, dynamic>?> readNote(String noteId) async {
    final res = await _send('GET', _uri(['notes', '$noteId.json']), allow: {404});
    if (res.statusCode == 404) {
      await res.stream.drain<void>();
      return null;
    }
    return jsonDecode(utf8.decode(await res.stream.toBytes())) as Map<String, dynamic>;
  }

  @override
  Future<String?> writeNote(String noteId, Map<String, dynamic> obj) async {
    final url = _uri(['notes', '$noteId.json']);
    final res = await _send('PUT', url,
        headers: {'Content-Type': 'application/json; charset=utf-8'}, body: utf8.encode(jsonEncode(obj)));
    await res.stream.drain<void>();
    // 목록에서 보이는 값과 같은 형태로 버전을 다시 읽습니다.
    try {
      final p = await _send('PROPFIND', url,
          headers: {'Depth': '0', 'Content-Type': 'application/xml; charset=utf-8'}, body: utf8.encode(_propfindBody));
      final entries = parseMultistatus(await p.stream.bytesToString());
      return entries.isEmpty ? null : entries.first.version;
    } on RemoteException {
      return null;
    }
  }

  // ---- 첨부 ----

  @override
  Future<Stream<List<int>>> downloadMedia(String attId) async {
    try {
      final res = await _send('GET', _uri(['media', attId]));
      return res.stream;
    } on RemoteException catch (e) {
      if (e.status == 404) throw RemoteException(404, '서버에 원본이 없습니다. 다른 기기에서 아직 올리지 않았을 수 있습니다.');
      rethrow;
    }
  }

  @override
  Future<void> uploadMedia(String attId, File file, {void Function(double progress)? onProgress}) async {
    final c = _cred;
    final size = await file.length();
    final req = http.StreamedRequest('PUT', _uri(['media', attId]))
      ..contentLength = size
      ..headers['Content-Type'] = 'application/octet-stream'
      ..headers['Authorization'] = 'Basic ${base64.encode(utf8.encode('${c.user}:${c.password}'))}';
    final responseFuture = _client.send(req);
    // 보내는 도중 서버가 먼저 끊어도 "처리 안 된 오류"로 튀지 않게 받아 둡니다(아래에서 다시 기다림).
    unawaited(responseFuture.then((_) {}, onError: (_) {}));
    var sent = 0;
    var lastReport = 0.0;
    try {
      await for (final chunk in file.openRead()) {
        req.sink.add(chunk);
        sent += chunk.length;
        final v = size == 0 ? 1.0 : sent / size;
        if (v - lastReport >= 0.01 || v == 1) {
          lastReport = v;
          onProgress?.call(v);
        }
      }
    } finally {
      await req.sink.close();
    }
    // 큰 영상도 올릴 수 있도록 넉넉하게 기다립니다.
    final res = await _check(await responseFuture.timeout(const Duration(hours: 1)), const {});
    await res.stream.drain<void>();
    onProgress?.call(1);
  }

  @override
  Future<void> deleteMedia(String attId) async {
    final res = await _send('DELETE', _uri(['media', attId]), allow: {404});
    await res.stream.drain<void>();
  }
}

/// PROPFIND 응답의 항목 하나
class DavEntry {
  DavEntry(this.name, this.version, {required this.isFolder});
  final String name;
  final String version;
  final bool isFolder;
}

/// PROPFIND 응답(207 Multi-Status)을 읽습니다. 서버마다 접두어(d:, D:, 없음)가 달라 이름공간으로 찾습니다.
List<DavEntry> parseMultistatus(String xmlText) {
  const dav = 'DAV:';
  final doc = XmlDocument.parse(xmlText);
  final out = <DavEntry>[];
  for (final r in doc.findAllElements('response', namespaceUri: dav)) {
    final href = r.findElements('href', namespaceUri: dav).firstOrNull?.innerText.trim() ?? '';
    final segs = Uri.parse(href).pathSegments.where((s) => s.isNotEmpty).toList();
    if (segs.isEmpty) continue;
    final name = segs.last; // pathSegments가 %인코딩을 이미 풀어 줌

    XmlElement? prop;
    for (final ps in r.findElements('propstat', namespaceUri: dav)) {
      final status = ps.findElements('status', namespaceUri: dav).firstOrNull?.innerText ?? '';
      if (status.contains(' 200')) prop = ps.findElements('prop', namespaceUri: dav).firstOrNull;
    }
    String val(String tag) => prop?.findElements(tag, namespaceUri: dav).firstOrNull?.innerText.trim() ?? '';
    final isFolder =
        prop?.findElements('resourcetype', namespaceUri: dav).firstOrNull?.findElements('collection', namespaceUri: dav).isNotEmpty ??
            href.endsWith('/');
    final etag = val('getetag').replaceFirst('W/', '').replaceAll('"', '');
    final version = etag.isNotEmpty ? etag : '${val('getlastmodified')}|${val('getcontentlength')}';
    out.add(DavEntry(name, version, isFolder: isFolder));
  }
  return out;
}
