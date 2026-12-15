import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:memo_sync/src/auth.dart';
import 'package:memo_sync/src/drive_api.dart';
import 'package:memo_sync/src/model.dart';
import 'package:memo_sync/src/store.dart';
import 'package:memo_sync/src/sync.dart';

// ---------------- 가짜 Drive (메모리 안) ----------------

class FakeFile {
  FakeFile(this.id, this.name, this.props, this.bytes);
  final String id;
  final String name;
  Map<String, String> props;
  List<int> bytes;
}

class FakeDrive implements DriveApi {
  final files = <String, FakeFile>{};
  final log = <String>[];
  final calls = <String>[];
  var seq = 0;

  void put(FakeFile f) {
    files[f.id] = f;
    log.add(f.id);
  }

  String addRemote(String name, Map<String, String> props, List<int> bytes) {
    final id = 'f${++seq}';
    put(FakeFile(id, name, props, bytes));
    return id;
  }

  FakeFile noteFile(String noteId) =>
      files.values.firstWhere((f) => f.props['kind'] == 'note' && f.props['noteId'] == noteId);

  Map<String, dynamic> noteJson(String noteId) =>
      jsonDecode(utf8.decode(noteFile(noteId).bytes)) as Map<String, dynamic>;

  /// 다른 기기에서 메모를 고친 것처럼 만듭니다.
  void remoteEdit(String noteId, Map<String, dynamic> patch) {
    final f = noteFile(noteId);
    final obj = {...noteJson(noteId), ...patch};
    f
      ..bytes = utf8.encode(jsonEncode(obj))
      ..props = {...f.props, 'updatedAt': '${obj['updatedAt']}'};
    log.add(f.id);
  }

  List<String> remoteSummaries() => files.values
      .where((f) => f.props['kind'] == 'note')
      .map((f) => jsonDecode(utf8.decode(f.bytes)) as Map<String, dynamic>)
      .map((o) => '${o['title']}|${o['body']}|${o['deleted'] == true ? 'deleted' : ''}')
      .toList()
    ..sort();

  int get mediaCount => files.values.where((f) => f.props['kind'] == 'media').length;

  @override
  Future<List<DriveFile>> listFiles(String query) async {
    calls.add('list');
    return files.values.where((f) => f.name.contains('note-')).map((f) => DriveFile(f.id, f.name, f.props)).toList();
  }

  @override
  Future<String> getStartPageToken() async => '${log.length}';

  @override
  Future<ChangesPage> listChanges(String pageToken) async {
    calls.add('changes');
    final ids = log.skip(int.parse(pageToken)).toSet();
    final changes = ids
        .map((id) => files.containsKey(id)
            ? DriveChange(id, file: DriveFile(id, files[id]!.name, files[id]!.props))
            : DriveChange(id, removed: true))
        .toList();
    return ChangesPage(changes, '${log.length}');
  }

  @override
  Future<Map<String, dynamic>> downloadJson(String fileId) async {
    calls.add('downloadJson');
    return jsonDecode(utf8.decode(files[fileId]!.bytes)) as Map<String, dynamic>;
  }

  @override
  Future<Stream<List<int>>> downloadStream(String fileId) async {
    calls.add('download');
    return Stream.value(files[fileId]!.bytes);
  }

  @override
  Future<String> createJson(String name, Map<String, dynamic> obj, Map<String, String> appProperties) async {
    calls.add('create');
    return addRemote(name, appProperties, utf8.encode(jsonEncode(obj)));
  }

  @override
  Future<void> updateJson(String fileId, Map<String, dynamic> obj, Map<String, String> appProperties) async {
    calls.add('update');
    final f = files[fileId];
    if (f == null) throw DriveException(404, 'not found');
    f
      ..bytes = utf8.encode(jsonEncode(obj))
      ..props = {...f.props, ...appProperties};
    log.add(fileId);
  }

  @override
  Future<String> uploadFile(String name, File file, String mimeType, Map<String, String> appProperties,
      {void Function(double progress)? onProgress}) async {
    calls.add('upload');
    return addRemote(name, appProperties, await file.readAsBytes());
  }

  @override
  Future<void> deleteFile(String fileId) async {
    calls.add('delete');
    if (files.remove(fileId) != null) log.add(fileId);
  }
}

class FakeAuth extends Auth {
  @override
  bool get configured => true;
  @override
  bool get connected => true;
  @override
  String? get email => 'test@example.com';
  @override
  Future<void> init() async {}
  @override
  Future<void> signIn() async {}
  @override
  Future<void> signOut() async {}
  @override
  Future<String> accessToken() async => 'fake';
  @override
  Future<void> invalidate(String token) async {}
}

Stream<List<int>> bytesOf(String s) => Stream.value(utf8.encode(s));

void main() {
  late Directory dir;
  late Store store;
  late FakeDrive drive;
  late SyncEngine engine;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('memo_sync_test');
    store = await Store.open(dir);
    drive = FakeDrive();
    engine = SyncEngine(store, drive, FakeAuth());
  });

  tearDown(() async {
    await dir.delete(recursive: true);
  });

  int now() => DateTime.now().millisecondsSinceEpoch;

  List<String> localSummaries() => store.visibleNotes()
      .map((n) => '${n.title}|${n.body}|${n.dirty ? 'dirty' : 'clean'}')
      .toList()
    ..sort();

  /// 다른 기기(B)가 첨부 있는 메모 R1을 올려 둔 상태
  String seedRemoteR1() {
    final mediaId = drive.addRemote('media-attB', {'kind': 'media', 'attId': 'attB', 'noteId': 'R1'}, utf8.encode('B의 사진'));
    final t = now() - 60000;
    drive.addRemote('note-R1.json', {'kind': 'note', 'noteId': 'R1', 'updatedAt': '$t'}, utf8.encode(jsonEncode({
      'id': 'R1', 'title': 'B에서 쓴 메모', 'body': '폰에서 작성', 'createdAt': t, 'updatedAt': t, 'deleted': false,
      'attachments': [{'id': 'attB', 'name': 'b.jpg', 'type': 'image/jpeg', 'size': 10, 'thumb': null, 'driveId': mediaId}],
    })));
    return mediaId;
  }

  /// 이 기기에서 만든 메모 L1 (사진 첨부)
  Future<void> createLocalL1() async {
    await store.writeBlob('attS', 's.png', bytesOf('small'));
    final t = now();
    await store.put(Note(id: 'L1', title: '내 PC 메모', body: '본문', createdAt: t, updatedAt: t, dirty: true,
        attachments: [Attachment(id: 'attS', name: 's.png', type: 'image/png', size: 5)]));
  }

  Future<void> localEdit(String id, {required String body}) async {
    final n = store.get(id)!
      ..body = body
      ..updatedAt = now()
      ..dirty = true;
    await store.put(n);
  }

  test('1. 처음 동기화: 다른 기기의 메모와 첨부 원본을 받는다', () async {
    seedRemoteR1();
    await engine.requestSync();
    expect(engine.state.value.status, SyncStatus.idle);
    expect(store.get('R1')!.title, 'B에서 쓴 메모');
    expect(store.get('R1')!.dirty, isFalse);

    final f = await engine.attachmentFile(store.get('R1')!.attachments.first);
    expect(await f.readAsString(), 'B의 사진');
    expect(f.path, endsWith('b.jpg'));

    drive.calls.clear();
    await engine.requestSync();
    expect(drive.calls, ['changes'], reason: '바뀐 것이 없으면 변경 목록만 확인');
  });

  test('2. 이 기기 메모를 첨부와 함께 올리고, 자기 변경은 다시 받지 않는다', () async {
    await createLocalL1();
    await engine.requestSync();
    final l1 = store.get('L1')!;
    expect(l1.dirty, isFalse);
    expect(l1.attachments.first.driveId, isNotNull);
    expect(drive.noteJson('L1')['attachments'][0]['driveId'], l1.attachments.first.driveId);
    expect(drive.noteFile('L1').props['updatedAt'], '${l1.updatedAt}');

    drive.calls.clear();
    await engine.requestSync();
    expect(drive.calls, ['changes']);
  });

  test('3. 다른 기기에서 고친 내용이 반영된다', () async {
    await createLocalL1();
    await engine.requestSync();
    drive.remoteEdit('L1', {'body': 'B가 고친 본문', 'updatedAt': now() + 1000});
    await engine.requestSync();
    expect(store.get('L1')!.body, 'B가 고친 본문');
    expect(store.get('L1')!.dirty, isFalse);
  });

  test('4. 충돌: 다른 기기가 나중에 고치면 Drive 쪽이 원본, 이 기기 내용은 사본', () async {
    await createLocalL1();
    await engine.requestSync();
    await localEdit('L1', body: '이 기기 수정(먼저)');
    drive.remoteEdit('L1', {'body': 'B 수정(나중)', 'updatedAt': now() + 5000});
    await engine.requestSync();
    expect(localSummaries(), ['내 PC 메모 (충돌 사본)|이 기기 수정(먼저)|clean', '내 PC 메모|B 수정(나중)|clean']);
    expect(drive.remoteSummaries(), ['내 PC 메모 (충돌 사본)|이 기기 수정(먼저)|', '내 PC 메모|B 수정(나중)|']);
  });

  test('5. 충돌: 이 기기가 나중에 고치면 이 기기 쪽이 원본, Drive 내용은 사본', () async {
    seedRemoteR1();
    await engine.requestSync();
    drive.remoteEdit('R1', {'body': 'B 수정(먼저)', 'updatedAt': now() - 1000});
    await localEdit('R1', body: '이 기기 수정(나중)');
    await engine.requestSync();
    expect(localSummaries(), ['B에서 쓴 메모 (충돌 사본)|B 수정(먼저)|clean', 'B에서 쓴 메모|이 기기 수정(나중)|clean']);
    expect(drive.remoteSummaries(), ['B에서 쓴 메모 (충돌 사본)|B 수정(먼저)|', 'B에서 쓴 메모|이 기기 수정(나중)|']);
  });

  test('6. 다른 기기에서 지운 메모는 여기서도 지워지고 원본 파일도 정리된다', () async {
    seedRemoteR1();
    await engine.requestSync();
    await engine.attachmentFile(store.get('R1')!.attachments.first);
    expect(await store.blobFile('attB'), isNotNull);

    drive.remoteEdit('R1', {'deleted': true, 'title': '', 'body': '', 'attachments': [], 'updatedAt': now() + 1000});
    await engine.requestSync();
    expect(store.get('R1')!.deleted, isTrue);
    expect(store.visibleNotes(), isEmpty);
    expect(await store.blobFile('attB'), isNull);
  });

  test('7. 이 기기에서 메모를 지우면 Drive의 첨부도 지워진다 (다른 메모가 쓰는 첨부는 남김)', () async {
    await createLocalL1();
    await engine.requestSync();
    final sDrive = store.get('L1')!.attachments.first.driveId!;

    // 충돌 사본처럼 같은 첨부를 쓰는 메모가 있으면 남겨야 함
    final twin = store.get('L1')!.copy();
    await store.put(Note.fromLocalJson({...twin.toLocalJson(), 'id': 'L1-copy', 'dirty': true, 'driveId': null}));
    final l1 = store.get('L1')!
      ..attachments = []
      ..removedMedia = [sDrive]
      ..updatedAt = now() + 10
      ..dirty = true;
    await store.put(l1);
    await engine.requestSync();
    expect(drive.files.containsKey(sDrive), isTrue);
    expect(store.get('L1')!.removedMedia, isEmpty);
    expect(store.get('L1')!.dirty, isFalse);

    // 사본도 지우면 이제 Drive에서 지워짐
    final copy = store.get('L1-copy')!;
    await store.put(copy
      ..deleted = true
      ..removedMedia = copy.attachments.map((a) => a.driveId!).toList()
      ..attachments = []
      ..updatedAt = now() + 20
      ..dirty = true);
    await engine.requestSync();
    expect(drive.files.containsKey(sDrive), isFalse);
    expect(drive.noteJson('L1-copy')['deleted'], isTrue);
  });

  test('8. 연결을 끊었다 다시 연결해도 중복으로 올리지 않는다', () async {
    seedRemoteR1();
    await createLocalL1();
    await engine.requestSync();
    final before = drive.files.length;

    await engine.resetSyncState();
    expect(store.pendingCount, 2);
    drive.calls.clear();
    await engine.requestSync();
    expect(drive.files.length, before);
    expect(drive.calls.where((c) => c == 'create' || c == 'upload' || c == 'update'), isEmpty);
    expect(store.pendingCount, 0);
  });

  test('9. 웹앱이 올린 메모 형식(썸네일 data URL 등)도 그대로 읽는다', () async {
    final t = now();
    drive.addRemote('note-W1.json', {'kind': 'note', 'noteId': 'W1', 'updatedAt': '$t'}, utf8.encode(jsonEncode({
      'id': 'W1', 'title': '', 'body': '첫 줄 제목\n둘째 줄', 'createdAt': t, 'updatedAt': t, 'deleted': false,
      'attachments': [{'id': 'a', 'name': 'x.png', 'type': 'image/png', 'size': 3, 'thumb': 'data:image/jpeg;base64,AAAA', 'driveId': 'm1'}],
    })));
    await engine.requestSync();
    final n = store.get('W1')!;
    expect(n.displayTitle, '첫 줄 제목');
    expect(n.snippet, '둘째 줄');
    expect(n.attachments.single.thumb, startsWith('data:image/jpeg'));
  });

  // ---------------- 실제 HTTP 요청 형식 ----------------

  group('HttpDriveApi', () {
    late List<http.BaseRequest> requests;
    late List<String> invalidated;

    TokenSource tokens() => _Tokens(invalidated);

    setUp(() {
      requests = [];
      invalidated = [];
    });

    test('작은 파일은 멀티파트 한 번으로 올린다', () async {
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response(jsonEncode({'id': 'new1'}), 200);
      });
      final api = HttpDriveApi(tokens(), client: client);
      final f = File('${dir.path}/small.bin')..writeAsBytesSync(List.filled(1000, 7));
      final id = await api.uploadFile('media-a', f, 'image/png', {'kind': 'media'});
      expect(id, 'new1');
      final req = requests.single as http.Request;
      expect(req.url.queryParameters['uploadType'], 'multipart');
      expect(req.headers['Content-Type'], startsWith('multipart/related; boundary='));
      expect(req.headers['Authorization'], 'Bearer token1');
      final text = latin1.decode(req.bodyBytes);
      expect(text, contains('"parents":["appDataFolder"]'));
      expect(text, contains('Content-Type: image/png'));
    });

    test('큰 파일은 8MB 조각으로 이어 올린다', () async {
      const size = 9 * 1024 * 1024;
      final client = MockClient((req) async {
        requests.add(req);
        if (req.url.queryParameters['uploadType'] == 'resumable') {
          return http.Response('', 200, headers: {'location': 'https://upload.example/session1'});
        }
        final range = req.headers['Content-Range']!;
        if (range.startsWith('bytes 0-')) return http.Response('', 308, headers: {'range': 'bytes=0-8388607'});
        return http.Response(jsonEncode({'id': 'big1'}), 200);
      });
      final api = HttpDriveApi(tokens(), client: client);
      final f = File('${dir.path}/big.bin')..writeAsBytesSync(Uint8List(size));
      final progress = <double>[];
      final id = await api.uploadFile('media-v', f, 'video/mp4', {'kind': 'media'}, onProgress: progress.add);
      expect(id, 'big1');
      expect(requests.length, 3);
      expect(requests[0].headers['X-Upload-Content-Length'], '$size');
      expect(requests[1].headers['Content-Range'], 'bytes 0-8388607/$size');
      expect(requests[2].headers['Content-Range'], 'bytes 8388608-${size - 1}/$size');
      expect((requests[2] as http.Request).bodyBytes.length, size - 8388608);
      expect(progress.last, 1.0);
    });

    test('토큰이 만료되면(401) 토큰을 버리고 한 번 다시 시도한다', () async {
      var n = 0;
      final client = MockClient((req) async {
        requests.add(req);
        if (n++ == 0) return http.Response('', 401);
        return http.Response(jsonEncode({'startPageToken': '42'}), 200);
      });
      final api = HttpDriveApi(tokens(), client: client);
      expect(await api.getStartPageToken(), '42');
      expect(invalidated, ['token1']);
      expect(requests[1].headers['Authorization'], 'Bearer token2');
    });

    test('Drive 오류 메시지를 꺼내 준다', () async {
      final client = MockClient((req) async =>
          http.Response(jsonEncode({'error': {'message': 'Rate limit'}}), 403));
      final api = HttpDriveApi(tokens(), client: client);
      expect(() => api.getStartPageToken(),
          throwsA(isA<DriveException>().having((e) => e.message, 'message', 'Drive 오류 403: Rate limit')));
    });
  });
}

class _Tokens implements TokenSource {
  _Tokens(this.invalidated);
  final List<String> invalidated;
  var n = 0;
  @override
  Future<String> accessToken() async => 'token${++n}';
  @override
  Future<void> invalidate(String token) async => invalidated.add(token);
}
