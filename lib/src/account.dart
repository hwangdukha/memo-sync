import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'remote.dart';

/// 자주 쓰는 WebDAV 서비스
class DavPreset {
  const DavPreset(this.name, this.url, this.userHint, this.help);
  final String name;
  final String url;
  final String userHint;
  final String help;
}

const davPresets = [
  DavPreset('Koofr', 'https://app.koofr.net/dav/Koofr', '가입한 이메일',
      'Koofr 웹 → 오른쪽 위 계정 → 환경설정 → 비밀번호 → 앱 비밀번호에서 만듭니다.'),
  DavPreset('InfiniCLOUD', 'https://', '마이페이지의 접속 ID',
      'InfiniCLOUD 마이페이지 → 앱 연결(Apps Connection)에서 WebDAV를 켜면 접속 URL·ID·앱 비밀번호가 나옵니다.'),
  DavPreset('직접 입력', 'https://', '아이디', 'Nextcloud 등 WebDAV를 지원하는 곳이면 됩니다.'),
];

/// 서버 연결 정보. 이 기기의 앱 전용 폴더(account.json)에 저장합니다.
class Account extends ChangeNotifier {
  Account(this._dir);

  final Directory _dir;
  Credentials? _cred;

  File get _file => File(p.join(_dir.path, 'account.json'));

  Credentials? get credentials => _cred;
  bool get connected => _cred != null;

  /// 화면에 보일 이름 (예: me@example.com · app.koofr.net)
  String? get label {
    final c = _cred;
    if (c == null) return null;
    final host = Uri.tryParse(c.url)?.host ?? c.url;
    return '${c.user} · $host';
  }

  Future<void> init() async {
    try {
      final j = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
      _cred = Credentials(j['url'] as String, j['user'] as String, j['password'] as String);
    } catch (_) {
      _cred = null;
    }
  }

  /// 접속을 확인하고(폴더도 만듦) 저장합니다. 실패하면 예외를 던지고 기존 정보는 그대로 둡니다.
  Future<void> connect(String url, String user, String password, {RemoteStore Function(Credentials)? probe}) async {
    url = normalizeUrl(url);
    final c = Credentials(url, user.trim(), password);
    final remote = probe?.call(c) ?? WebDavStore(() => c);
    await remote.prepare();
    _cred = c;
    await _save();
    notifyListeners();
  }

  Future<void> disconnect() async {
    _cred = null;
    await _save();
    notifyListeners();
  }

  /// 같은 서버·같은 아이디인지 (다르면 처음부터 다시 맞춰야 함)
  bool sameTarget(String url, String user) {
    final c = _cred;
    return c != null && c.url == normalizeUrl(url) && c.user == user.trim();
  }

  Future<void> _save() async {
    await _dir.create(recursive: true);
    final c = _cred;
    final tmp = File('${_file.path}.tmp');
    await tmp.writeAsString(c == null ? '{}' : jsonEncode({'url': c.url, 'user': c.user, 'password': c.password}));
    await tmp.rename(_file.path);
  }

  /// 앞뒤 공백·끝의 / 를 정리하고 https 주소인지 확인합니다.
  static String normalizeUrl(String url) {
    var u = url.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    final uri = Uri.tryParse(u);
    if (uri == null || uri.host.isEmpty) throw const FormatException('WebDAV 주소를 확인하세요. (예: https://app.koofr.net/dav/Koofr)');
    if (uri.scheme != 'https') throw const FormatException('비밀번호가 그대로 전송되지 않도록 https:// 주소만 쓸 수 있습니다.');
    return u;
  }
}

/// 연결 실패를 사용자에게 보여 줄 문장으로 바꿉니다.
String describeConnectError(Object e) => switch (e) {
      FormatException(:final message) => message,
      AuthException(:final message) => message,
      RemoteException(:final message) => message,
      HandshakeException() => '보안 연결(https)에 실패했습니다. 주소를 확인하세요.',
      SocketException() => '서버에 접속할 수 없습니다. 주소와 인터넷 연결을 확인하세요.',
      _ => '연결하지 못했습니다: $e',
    };
