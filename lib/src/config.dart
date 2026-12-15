/// 빌드할 때 `--dart-define-from-file=config.json`으로 넣는 Google 클라이언트 값.
/// config.json은 저장소에 올리지 않습니다. 형식은 config.example.json을 참고하세요.
class AppConfig {
  /// 웹 애플리케이션 클라이언트 ID. 안드로이드 로그인에 serverClientId로 씁니다.
  static const webClientId = String.fromEnvironment('WEB_CLIENT_ID');

  /// 데스크톱 앱 클라이언트 ID와 보안 비밀번호. Windows 로그인에 씁니다.
  static const desktopClientId = String.fromEnvironment('DESKTOP_CLIENT_ID');
  static const desktopClientSecret = String.fromEnvironment('DESKTOP_CLIENT_SECRET');
}
