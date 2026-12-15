# 메모 동기화

PC(Windows)와 안드로이드폰 여러 대 사이에서 메모·사진·영상·파일을 **Google Drive로 동기화**하는 Flutter 앱입니다.
따로 운영하는 서버는 없습니다.

- 메모는 각 기기 안에 먼저 저장되므로 **오프라인에서도** 쓰고 읽을 수 있습니다.
- 인터넷이 되면 내 Google Drive의 **앱 전용 숨김 폴더**(`appDataFolder`)로 동기화됩니다.
  이 앱은 내 다른 Drive 파일을 볼 수 없고, 이 폴더는 Drive 화면에도 보이지 않습니다.
- **동기화 시점**: 앱을 열 때, 화면으로 돌아올 때, 화면을 떠날 때, 열려 있는 동안 30초마다 동기화합니다.
  안드로이드는 앱이 꺼져 있어도 약 15분마다 동기화합니다(정확한 시점은 OS가 정함).
- **로그인**: 안드로이드는 폰에 로그인된 Google 계정을 씁니다. Windows는 처음 한 번 브라우저로 로그인하면 계속 유지됩니다.

---

## 1단계. Google 클라이언트 만들기

https://console.cloud.google.com 에서 진행합니다. 메뉴 이름은 조금씩 바뀔 수 있습니다.

### 1-1. 공통 준비 (한 번만)
1. **새 프로젝트**를 만듭니다 (예: `memo-sync`).
2. **API 및 서비스 → 라이브러리**에서 `Google Drive API`를 **사용**으로 바꿉니다.
3. **Google 인증 플랫폼 → 시작하기**: 앱 이름 `메모 동기화`, 지원 이메일, 대상 **외부**, 연락처 이메일을 넣고 만듭니다.
4. **대상 → 테스트 사용자**에 본인 Gmail을 추가합니다.
5. **데이터 액세스 → 범위 추가 또는 삭제**에서 `.../auth/drive.appdata`를 추가하고 저장합니다.

### 1-2. 클라이언트 세 개 만들기 (**클라이언트 → 클라이언트 만들기**)

| 유형 | 입력할 것 | 쓰는 곳 |
| --- | --- | --- |
| **웹 애플리케이션** | 이름만 (원본·리디렉션 URI는 비워도 됨) | 안드로이드 로그인 (`WEB_CLIENT_ID`) |
| **Android** | 패키지 이름 `io.github.hwangdukha.memo_sync`, SHA-1 인증서 지문 (아래) | 안드로이드 로그인 (값을 앱에 넣지는 않음) |
| **데스크톱 앱** | 이름만 | Windows 로그인 (`DESKTOP_CLIENT_ID`, `DESKTOP_CLIENT_SECRET`) |

**SHA-1 지문 확인**: 이 PC에서 한 번이라도 안드로이드 빌드를 하면 개발용 서명 키가 만들어집니다. 아래 명령 결과의 `SHA1:` 줄을 복사합니다.

```powershell
& "C:\Program Files\Microsoft\jdk-17.0.21.103-hotspot\bin\keytool.exe" -list -v -keystore "$env:USERPROFILE\.android\debug.keystore" -alias androiddebugkey -storepass android -keypass android
```

> 릴리스 APK도 이 개발용 키로 서명되므로 SHA-1은 하나면 됩니다. 다른 PC에서 빌드하면 키가 달라지므로 그 PC의 SHA-1도 추가해야 합니다.

### 1-3. 7일마다 로그인이 풀리지 않게 하기
앱이 **테스트** 상태이면 Windows 로그인이 7일마다 만료됩니다. **대상 → 앱 게시**를 눌러 **프로덕션**으로 바꾸면 계속 유지됩니다.
이 앱은 민감하지 않은 범위(`drive.appdata`, `email`)만 써서 보통 Google 심사 없이 게시됩니다.
심사가 필요하다고 나오면 테스트 상태로 두고, 만료될 때마다 앱에서 **다시 연결**을 누르면 됩니다.

## 2단계. `config.json` 만들기

`config.example.json`을 복사해 `config.json`을 만들고 값을 넣습니다. 이 파일은 저장소에 올라가지 않습니다(`.gitignore`).

```json
{
  "WEB_CLIENT_ID": "....apps.googleusercontent.com",
  "DESKTOP_CLIENT_ID": "....apps.googleusercontent.com",
  "DESKTOP_CLIENT_SECRET": "GOCSPX-..."
}
```

## 3단계. 빌드하고 설치하기

```powershell
flutter build windows --release --dart-define-from-file=config.json
```

```powershell
flutter build apk --release --dart-define-from-file=config.json
```

- **Windows**: `build\windows\x64\runner\Release` 폴더를 **통째로** 원하는 곳에 복사하고 `memo_sync.exe`를 실행합니다.
- **안드로이드**: `build\app\outputs\flutter-apk\app-release.apk`를 폰으로 옮겨 설치합니다.
  USB 디버깅을 켜고 연결했다면 `flutter install --release`로 바로 설치할 수도 있습니다.

`config.json` 없이 빌드해도 앱은 동작하지만, 동기화 없이 그 기기 안에만 저장됩니다(상단에 "설정 필요" 표시).

---

## 사용법

- **새 메모**: 오른쪽 아래 ＋. 입력하면 자동으로 저장됩니다.
- **첨부**: 편집 화면의 📎 → 사진·영상 고르기 / 사진 찍기 / 영상 찍기(안드로이드) / 파일 고르기.
  PC에서는 파일을 편집 화면에 **끌어다 놓아도** 됩니다.
- **첨부 보기**: 사진은 앱 안에서 확대해 볼 수 있고, 영상·파일은 **다른 앱으로 열기**로 엽니다.
  원본은 처음 열 때 Drive에서 받아 기기에 저장해 둡니다. 목록의 썸네일은 원본 없이도 바로 보입니다.
- **동기화 상태**(위쪽): 누르면 바로 동기화합니다. 목록을 아래로 당겨도 됩니다.
  - `올리기 대기 N` — 아직 Drive에 올리지 못한 메모 수
  - `다시 연결` — 눌러서 Google에 다시 연결합니다
  - 첨부의 주황색 점 — 아직 Drive에 올리지 않은 첨부
- **연결 끊기**: 오른쪽 위 계정 아이콘. 메모는 기기에 남고, 다시 연결하면 이어서 동기화됩니다.

## 충돌 처리

두 기기에서 같은 메모를 각각 고친 뒤 동기화하면 **나중에 고친 쪽**이 원래 메모가 됩니다.
다른 쪽 내용은 `(충돌 사본)`이 붙은 새 메모로 남으므로 내용이 사라지지 않습니다. 필요 없으면 지우면 됩니다.

## Drive 저장 공간

동기화된 메모와 첨부는 내 Google Drive 저장 용량을 씁니다.
전부 지우려면 Google Drive 웹 → 설정(⚙) → **앱 관리** → 이 앱의 **옵션 → 숨겨진 앱 데이터 삭제**를 누릅니다.

## 막히면

- **안드로이드에서 로그인 창이 바로 닫히거나 "취소" 오류**: Android 클라이언트의 패키지 이름·SHA-1, `WEB_CLIENT_ID`가 맞는지 확인합니다. 설정이 틀려도 "취소"로 나옵니다.
- **`access_denied` / "액세스 차단됨"**: 테스트 사용자에 그 계정이 있는지 확인합니다.
- **"Google에서 확인하지 않은 앱" 경고**: 내가 만든 앱이라서 나오는 경고입니다. **고급 → 메모 동기화(으)로 이동**을 누르면 됩니다.

---

## 개발

```powershell
flutter test
```

- `test/sync_test.dart` — 가짜 Drive로 동기화(처음 받기, 올리기, 충돌 두 방향, 삭제 전파, 다시 연결)와 HTTP 요청 형식(멀티파트, 8MB 이어 올리기, 토큰 만료 재시도)을 검사
- `test/widget_test.dart` — 목록·편집·검색·삭제 화면 흐름

| 파일 | 역할 |
| --- | --- |
| `lib/main.dart` | 앱 시작 |
| `lib/ui/home_page.dart` | 메모 목록·검색 |
| `lib/ui/editor_page.dart` | 메모 편집·첨부·삭제 |
| `lib/ui/viewer_page.dart` | 첨부 보기 |
| `lib/ui/widgets.dart` | 썸네일, 동기화 상태, 계정 연결 화면 |
| `lib/src/sync.dart` | 동기화(받기·올리기·충돌 처리) |
| `lib/src/drive_api.dart` | Drive API (appDataFolder) |
| `lib/src/auth.dart` | Google 로그인 (안드로이드 / Windows) |
| `lib/src/store.dart` | 기기 안 저장소 (메모 JSON 파일, 첨부 원본) |
| `lib/src/thumbs.dart` | 사진·영상 썸네일 |
| `lib/src/background.dart` | 안드로이드 백그라운드 동기화 |

Drive에 저장하는 형식(`note-<id>.json`, `media-<id>`)은 이전 웹앱 버전과 같습니다.
