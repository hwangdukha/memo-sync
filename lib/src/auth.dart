import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import 'config.dart';
import 'drive_api.dart';
import 'util.dart';

const driveScope = 'https://www.googleapis.com/auth/drive.appdata';

/// Google 연결. 안드로이드와 Windows가 방식이 달라서 둘로 나눕니다.
abstract class Auth extends ChangeNotifier implements TokenSource {
  /// Google 클라이언트 ID가 빌드에 들어 있음
  bool get configured;

  /// 연결된 상태 (토큰을 받을 수 있음)
  bool get connected;

  /// 연결된 계정 메일
  String? get email;

  Future<void> init();

  /// 사용자가 버튼을 눌렀을 때 부릅니다. 로그인 화면이 뜹니다.
  Future<void> signIn();

  Future<void> signOut();

  static Auth create(Directory dataDir) => Platform.isAndroid ? AndroidAuth(dataDir) : DesktopAuth(dataDir);
}

/// 로그인 실패를 사용자에게 보여 줄 문장으로 바꿉니다.
String describeSignInError(Object e) {
  if (e is GoogleSignInException) {
    switch (e.code) {
      case GoogleSignInExceptionCode.canceled:
        return '로그인을 취소했습니다. 설정이 잘못되어도 이렇게 나올 수 있습니다(README의 "막히면" 참고).';
      case GoogleSignInExceptionCode.clientConfigurationError:
        return 'Google 클라이언트 설정 오류입니다. Android 클라이언트(패키지 이름·SHA-1)와 웹 클라이언트 ID를 확인하세요.';
      default:
        return '로그인 실패: ${e.description ?? e.code.name}';
    }
  }
  return '$e';
}

// ======================================================================
// 안드로이드: 폰에 로그인된 Google 계정 사용
// ======================================================================

class AndroidAuth extends Auth {
  AndroidAuth(this._dataDir);

  final Directory _dataDir;
  bool _connected = false;
  String? _email;
  bool _initialized = false;

  static const _scopes = [driveScope];

  File get _stateFile => File(p.join(_dataDir.path, 'auth.json'));

  @override
  bool get configured => AppConfig.webClientId.isNotEmpty;

  @override
  bool get connected => _connected;

  @override
  String? get email => _email;

  @override
  Future<void> init() async {
    try {
      final j = jsonDecode(await _stateFile.readAsString()) as Map<String, dynamic>;
      _connected = (j['connected'] as bool?) ?? false;
      _email = j['email'] as String?;
    } catch (_) {}
    await _ensureInitialized();
  }

  Future<void> _ensureInitialized() async {
    if (_initialized || !configured) return;
    await GoogleSignIn.instance.initialize(serverClientId: AppConfig.webClientId);
    _initialized = true;
  }

  Future<void> _save() async {
    await _dataDir.create(recursive: true);
    await _stateFile.writeAsString(jsonEncode({'connected': _connected, 'email': _email}));
  }

  @override
  Future<void> signIn() async {
    if (!configured) throw const AuthException('Google 클라이언트 ID가 빌드에 없습니다. README를 참고하세요.');
    await _ensureInitialized();
    final account = await GoogleSignIn.instance.authenticate(scopeHint: _scopes);
    await account.authorizationClient.authorizeScopes(_scopes);
    _email = account.email;
    _connected = true;
    await _save();
    notifyListeners();
  }

  @override
  Future<String> accessToken() async {
    if (!_connected) throw const AuthException('Google 연결이 필요합니다.');
    await _ensureInitialized();
    final authz = await GoogleSignIn.instance.authorizationClient.authorizationForScopes(_scopes);
    if (authz == null) throw const AuthException('Google 연결을 다시 해야 합니다.');
    return authz.accessToken;
  }

  @override
  Future<void> invalidate(String token) async {
    await _ensureInitialized();
    await GoogleSignIn.instance.authorizationClient.clearAuthorizationToken(accessToken: token);
  }

  @override
  Future<void> signOut() async {
    try {
      await _ensureInitialized();
      await GoogleSignIn.instance.disconnect();
    } catch (_) {}
    _connected = false;
    _email = null;
    await _save();
    notifyListeners();
  }
}

// ======================================================================
// Windows: 브라우저로 로그인(루프백 + PKCE), 갱신 토큰을 저장해 두고 계속 사용
// ======================================================================

class DesktopAuth extends Auth {
  DesktopAuth(this._dataDir);

  final Directory _dataDir;
  String? _refreshToken;
  String? _accessToken;
  int _expiresAt = 0;
  String? _email;
  Future<void>? _signingIn;
  Future<String>? _refreshing;

  static const _authEndpoint = 'https://accounts.google.com/o/oauth2/v2/auth';
  static const _tokenEndpoint = 'https://oauth2.googleapis.com/token';
  static const _revokeEndpoint = 'https://oauth2.googleapis.com/revoke';

  File get _stateFile => File(p.join(_dataDir.path, 'auth.json'));

  @override
  bool get configured => AppConfig.desktopClientId.isNotEmpty && AppConfig.desktopClientSecret.isNotEmpty;

  @override
  bool get connected => _refreshToken != null;

  @override
  String? get email => _email;

  @override
  Future<void> init() async {
    try {
      final j = jsonDecode(await _stateFile.readAsString()) as Map<String, dynamic>;
      _refreshToken = j['refreshToken'] as String?;
      _accessToken = j['accessToken'] as String?;
      _expiresAt = (j['expiresAt'] as num?)?.toInt() ?? 0;
      _email = j['email'] as String?;
    } catch (_) {}
  }

  Future<void> _save() async {
    await _dataDir.create(recursive: true);
    await _stateFile.writeAsString(jsonEncode({
      'refreshToken': _refreshToken,
      'accessToken': _accessToken,
      'expiresAt': _expiresAt,
      'email': _email,
    }));
  }

  @override
  Future<void> signIn() => _signingIn ??= _signIn().whenComplete(() => _signingIn = null);

  Future<void> _signIn() async {
    if (!configured) throw const AuthException('Google 클라이언트 ID가 빌드에 없습니다. README를 참고하세요.');

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    try {
      final redirectUri = 'http://127.0.0.1:${server.port}';
      final verifier = randomToken(48);
      final challenge = base64Url.encode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', '');
      final state = randomToken(16);
      final url = Uri.parse(_authEndpoint).replace(queryParameters: {
        'client_id': AppConfig.desktopClientId,
        'redirect_uri': redirectUri,
        'response_type': 'code',
        'scope': 'openid email $driveScope',
        'code_challenge': challenge,
        'code_challenge_method': 'S256',
        'state': state,
        'access_type': 'offline',
        'prompt': 'consent',
      });
      if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
        throw const AuthException('브라우저를 열지 못했습니다.');
      }

      // 브라우저가 돌아올 때까지 기다림 (favicon 같은 다른 요청은 무시)
      String? code;
      String? error;
      await for (final req in server.timeout(const Duration(minutes: 5))) {
        final q = req.uri.queryParameters;
        if (!q.containsKey('code') && !q.containsKey('error')) {
          req.response.statusCode = 404;
          await req.response.close();
          continue;
        }
        if (q['state'] != state) {
          error = '잘못된 응답입니다.';
        } else {
          code = q['code'];
          error = q['error'];
        }
        req.response.headers.contentType = ContentType('text', 'html', charset: 'utf-8');
        req.response.write('<!DOCTYPE html><meta charset="utf-8"><title>메모 동기화</title>'
            '<body style="font-family:sans-serif;text-align:center;margin-top:20vh">'
            '<h2>${code != null ? '연결되었습니다' : '연결하지 못했습니다'}</h2>'
            '<p>이 창을 닫고 앱으로 돌아가세요.</p></body>');
        await req.response.close();
        break;
      }
      if (code == null) {
        throw AuthException(error == 'access_denied' ? '로그인을 취소했습니다.' : '로그인 실패: ${error ?? '응답 없음'}');
      }

      final res = await http.post(Uri.parse(_tokenEndpoint), body: {
        'code': code,
        'client_id': AppConfig.desktopClientId,
        'client_secret': AppConfig.desktopClientSecret,
        'redirect_uri': redirectUri,
        'grant_type': 'authorization_code',
        'code_verifier': verifier,
      });
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode != 200) {
        throw AuthException('토큰을 받지 못했습니다: ${data['error_description'] ?? data['error']}');
      }
      final scope = (data['scope'] as String?) ?? '';
      if (!scope.contains(driveScope)) {
        throw const AuthException('Drive 접근 권한을 허용해야 동기화할 수 있습니다.');
      }
      _refreshToken = data['refresh_token'] as String?;
      if (_refreshToken == null) throw const AuthException('갱신 토큰을 받지 못했습니다. 다시 시도하세요.');
      _setAccess(data);
      _email = _emailFromIdToken(data['id_token'] as String?) ?? _email;
      await _save();
      notifyListeners();
    } on TimeoutException {
      throw const AuthException('로그인 시간이 지났습니다. 다시 시도하세요.');
    } finally {
      await server.close(force: true);
    }
  }

  void _setAccess(Map<String, dynamic> data) {
    _accessToken = data['access_token'] as String?;
    final expiresIn = (data['expires_in'] as num?)?.toInt() ?? 3600;
    _expiresAt = DateTime.now().millisecondsSinceEpoch + (expiresIn - 60) * 1000;
  }

  String? _emailFromIdToken(String? idToken) {
    if (idToken == null) return null;
    try {
      final payload = utf8.decode(base64Url.decode(base64Url.normalize(idToken.split('.')[1])));
      return (jsonDecode(payload) as Map<String, dynamic>)['email'] as String?;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String> accessToken() async {
    if (_refreshToken == null) throw const AuthException('Google 연결이 필요합니다.');
    if (_accessToken != null && DateTime.now().millisecondsSinceEpoch < _expiresAt) return _accessToken!;
    return _refreshing ??= _refresh().whenComplete(() => _refreshing = null);
  }

  Future<String> _refresh() async {
    final res = await http.post(Uri.parse(_tokenEndpoint), body: {
      'client_id': AppConfig.desktopClientId,
      'client_secret': AppConfig.desktopClientSecret,
      'refresh_token': _refreshToken!,
      'grant_type': 'refresh_token',
    });
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      if (data['error'] == 'invalid_grant') {
        // 연결이 취소되었거나 만료됨 (테스트 상태 앱은 7일마다 만료)
        _refreshToken = null;
        _accessToken = null;
        await _save();
        notifyListeners();
        throw const AuthException('Google 연결이 만료되었습니다. 다시 연결하세요.');
      }
      throw AuthException('토큰 갱신 실패: ${data['error_description'] ?? data['error']}');
    }
    _setAccess(data);
    await _save();
    return _accessToken!;
  }

  @override
  Future<void> invalidate(String token) async {
    if (_accessToken == token) {
      _accessToken = null;
      _expiresAt = 0;
    }
  }

  @override
  Future<void> signOut() async {
    final token = _refreshToken;
    _refreshToken = null;
    _accessToken = null;
    _expiresAt = 0;
    _email = null;
    await _save();
    notifyListeners();
    if (token != null) {
      try {
        await http.post(Uri.parse(_revokeEndpoint), body: {'token': token});
      } catch (_) {}
    }
  }
}
