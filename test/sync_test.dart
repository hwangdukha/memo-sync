import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:memo_sync/src/account.dart';
import 'package:memo_sync/src/model.dart';
import 'package:memo_sync/src/remote.dart';
import 'package:memo_sync/src/store.dart';
import 'package:memo_sync/src/sync.dart';

// ---------------- 가짜 서버 (메모리 안) ----------------

class FakeRemote implements RemoteStore {
  final notes = <String, List<int>>{}; // 메모id → JSON 바이트
  final versions = <String, String>{};
  final media = <String, List<int>>{};
  final calls = <String>[];
  var seq = 0;

  void _setNote(String id, Map<String, dynamic> obj) {
    notes[id] = utf8.encode(jsonEncode(obj));
    versions[id] = 'v${++seq}';
  }

  Map<String, dynamic> noteJson(String id) => jsonDecode(utf8.decode(notes[id]!)) as Map<String, dynamic>;

  /// 다른 기기가 메모를 올린 것처럼 만듭니다.
  void addRemote(Map<String, dynamic> obj) => _setNote(obj['id'] as String, obj);

  /// 다른 기기에서 메모를 고친 것처럼 만듭니다.
  void remoteEdit(String id, Map<String, dynamic> patch) => _setNote(id, {...noteJson(id), ...patch});

  List<String> remoteSummaries() => notes.keys
      .map(noteJson)
      .map((o) => '${o['title']}|${o['body']}|${o['deleted'] == true ? 'deleted' : ''}')
      .toList()
    ..sort();

  @override
  Future<void> prepare() async => calls.add('prepare');

  @override
  Future<Map<String, String>> listNotes() async {
    calls.add('list');
    return {...versions};
  }

  @override
  Future<Map<String, dynamic>?> readNote(String noteId) async {
    calls.add('read');
    return notes.containsKey(noteId) ? noteJson(noteId) : null;
  }

  @override
  Future<String?> writeNote(String noteId, Map<String, dynamic> obj) async {
    calls.add('write');
    _setNote(noteId, obj);
    return versions[noteId];
  }

  @override
  Future<Stream<List<int>>> downloadMedia(String attId) async {
    calls.add('download');
    return Stream.value(media[attId]!);
  }

  @override
  Future<void> uploadMedia(String attId, File file, {void Function(double progress)? onProgress}) async {
    calls.add('upload');
    media[attId] = await file.readAsBytes();
  }

  @override
  Future<void> deleteMedia(String attId) async {
    calls.add('delete');
    media.remove(attId);
  }
}

Stream<List<int>> bytesOf(String s) => Stream.value(utf8.encode(s));

void main() {
  late Directory dir;
  late Store store;
  late FakeRemote remote;
  late Account account;
  late SyncEngine engine;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('memo_sync_test');
    store = await Store.open(dir);
    remote = FakeRemote();
    account = Account(dir);
    await account.connect('https://dav.example.com/dav', 'me', 'pw', probe: (_) => remote);
    engine = SyncEngine(store, remote, account);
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
  void seedRemoteR1() {
    remote.media['attB'] = utf8.encode('B의 사진');
    final t = now() - 60000;
    remote.addRemote({
      'id': 'R1', 'title': 'B에서 쓴 메모', 'body': '폰에서 작성', 'createdAt': t, 'updatedAt': t, 'deleted': false,
      'attachments': [{'id': 'attB', 'name': 'b.jpg', 'type': 'image/jpeg', 'size': 10, 'thumb': null, 'uploaded': true}],
    });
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

    remote.calls.clear();
    await engine.requestSync();
    expect(remote.calls, ['list'], reason: '바뀐 것이 없으면 목록만 확인');
  });

  test('2. 이 기기 메모를 첨부와 함께 올리고, 자기 변경은 다시 받지 않는다', () async {
    await createLocalL1();
    await engine.requestSync();
    final l1 = store.get('L1')!;
    expect(l1.dirty, isFalse);
    expect(l1.attachments.first.uploaded, isTrue);
    expect(utf8.decode(remote.media['attS']!), 'small');
    expect(remote.noteJson('L1')['attachments'][0]['uploaded'], isTrue);
    expect(l1.remoteVersion, remote.versions['L1']);

    remote.calls.clear();
    await engine.requestSync();
    expect(remote.calls, ['list']);
  });

  test('3. 다른 기기에서 고친 내용이 반영된다', () async {
    await createLocalL1();
    await engine.requestSync();
    remote.remoteEdit('L1', {'body': 'B가 고친 본문', 'updatedAt': now() + 1000});
    await engine.requestSync();
    expect(store.get('L1')!.body, 'B가 고친 본문');
    expect(store.get('L1')!.dirty, isFalse);
  });

  test('4. 충돌: 다른 기기가 나중에 고치면 서버 쪽이 원본, 이 기기 내용은 사본', () async {
    await createLocalL1();
    await engine.requestSync();
    await localEdit('L1', body: '이 기기 수정(먼저)');
    remote.remoteEdit('L1', {'body': 'B 수정(나중)', 'updatedAt': now() + 5000});
    await engine.requestSync();
    expect(localSummaries(), ['내 PC 메모 (충돌 사본)|이 기기 수정(먼저)|clean', '내 PC 메모|B 수정(나중)|clean']);
    expect(remote.remoteSummaries(), ['내 PC 메모 (충돌 사본)|이 기기 수정(먼저)|', '내 PC 메모|B 수정(나중)|']);
  });

  test('5. 충돌: 이 기기가 나중에 고치면 이 기기 쪽이 원본, 서버 내용은 사본', () async {
    seedRemoteR1();
    await engine.requestSync();
    remote.remoteEdit('R1', {'body': 'B 수정(먼저)', 'updatedAt': now() - 1000});
    await localEdit('R1', body: '이 기기 수정(나중)');
    await engine.requestSync();
    expect(localSummaries(), ['B에서 쓴 메모 (충돌 사본)|B 수정(먼저)|clean', 'B에서 쓴 메모|이 기기 수정(나중)|clean']);
    expect(remote.remoteSummaries(), ['B에서 쓴 메모 (충돌 사본)|B 수정(먼저)|', 'B에서 쓴 메모|이 기기 수정(나중)|']);
  });

  test('6. 다른 기기에서 지운 메모는 여기서도 지워지고 원본 파일도 정리된다', () async {
    seedRemoteR1();
    await engine.requestSync();
    await engine.attachmentFile(store.get('R1')!.attachments.first);
    expect(await store.blobFile('attB'), isNotNull);

    remote.remoteEdit('R1', {'deleted': true, 'title': '', 'body': '', 'attachments': [], 'updatedAt': now() + 1000});
    await engine.requestSync();
    expect(store.get('R1')!.deleted, isTrue);
    expect(store.visibleNotes(), isEmpty);
    expect(await store.blobFile('attB'), isNull);
  });

  test('7. 이 기기에서 메모를 지우면 서버의 첨부도 지워진다 (다른 메모가 쓰는 첨부는 남김)', () async {
    await createLocalL1();
    await engine.requestSync();

    // 충돌 사본처럼 같은 첨부를 쓰는 메모가 있으면 남겨야 함
    final twin = store.get('L1')!.copy();
    await store.put(Note.fromLocalJson({...twin.toLocalJson(), 'id': 'L1-copy', 'dirty': true, 'remoteVersion': null}));
    final l1 = store.get('L1')!
      ..attachments = []
      ..removedMedia = ['attS']
      ..updatedAt = now() + 10
      ..dirty = true;
    await store.put(l1);
    await engine.requestSync();
    expect(remote.media.containsKey('attS'), isTrue);
    expect(store.get('L1')!.removedMedia, isEmpty);
    expect(store.get('L1')!.dirty, isFalse);

    // 사본도 지우면 이제 서버에서 지워짐
    final copy = store.get('L1-copy')!;
    await store.put(copy
      ..deleted = true
      ..removedMedia = ['attS']
      ..attachments = []
      ..updatedAt = now() + 20
      ..dirty = true);
    await engine.requestSync();
    expect(remote.media.containsKey('attS'), isFalse);
    expect(remote.noteJson('L1-copy')['deleted'], isTrue);
  });

  test('8. 연결을 끊었다 다시 연결해도 중복으로 올리지 않는다', () async {
    seedRemoteR1();
    await createLocalL1();
    await engine.requestSync();
    final before = remote.notes.length;

    await engine.resetSyncState();
    expect(store.pendingCount, 2);
    remote.calls.clear();
    await engine.requestSync();
    expect(remote.notes.length, before);
    expect(remote.calls.where((c) => c == 'write' || c == 'upload'), isEmpty);
    expect(store.pendingCount, 0);
    expect(store.get('L1')!.attachments.single.uploaded, isTrue);
  });

  test('9. 서버에서 메모 파일을 직접 지우면 이 기기에서도 지운다 (고친 내용이 있으면 다시 올림)', () async {
    seedRemoteR1();
    await createLocalL1();
    await engine.requestSync();

    await localEdit('L1', body: '아직 안 올린 수정');
    remote.notes.remove('R1');
    remote.versions.remove('R1');
    remote.notes.remove('L1');
    remote.versions.remove('L1');
    await engine.requestSync();
    expect(store.get('R1')!.deleted, isTrue);
    expect(remote.noteJson('L1')['body'], '아직 안 올린 수정');
    expect(store.get('L1')!.dirty, isFalse);
  });

  test('10. 연결이 없으면 "연결 안 됨" 상태로 두고 아무것도 하지 않는다', () async {
    await account.disconnect();
    await createLocalL1();
    await engine.requestSync();
    expect(engine.state.value.status, SyncStatus.signedOut);
    expect(remote.calls, ['prepare']);
    expect(store.pendingCount, 1);
  });

  // ---------------- 실제 WebDAV 요청 형식 ----------------

  group('WebDavStore', () {
    late List<http.BaseRequest> requests;
    const cred = Credentials('https://dav.example.com/dav/Koofr', 'me@example.com', 'app-pw');
    final authHeader = 'Basic ${base64.encode(utf8.encode('me@example.com:app-pw'))}';

    setUp(() => requests = []);

    String multistatus(List<String> responses) =>
        '<?xml version="1.0" encoding="utf-8"?><D:multistatus xmlns:D="DAV:">${responses.join()}</D:multistatus>';

    String entry(String href, {String? etag, bool folder = false}) => '<D:response><D:href>$href</D:href>'
        '<D:propstat><D:prop>'
        '${etag == null ? '' : '<D:getetag>"$etag"</D:getetag>'}'
        '<D:getlastmodified>Mon, 14 Dec 2026 10:00:00 GMT</D:getlastmodified>'
        '<D:resourcetype>${folder ? '<D:collection/>' : ''}</D:resourcetype>'
        '</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>';

    test('연결 확인: 주소를 확인하고 memo-sync, notes, media 폴더를 만든다 (이미 있으면 405도 통과)', () async {
      final client = MockClient((req) async {
        requests.add(req);
        if (req.method == 'PROPFIND') return http.Response(multistatus([entry('/dav/Koofr/', folder: true)]), 207);
        return http.Response('', req.url.path.endsWith('/notes/') ? 405 : 201);
      });
      await WebDavStore(() => cred, client: client).prepare();
      expect(requests.map((r) => '${r.method} ${r.url.path}'), [
        'PROPFIND /dav/Koofr/',
        'MKCOL /dav/Koofr/memo-sync/',
        'MKCOL /dav/Koofr/memo-sync/notes/',
        'MKCOL /dav/Koofr/memo-sync/media/',
      ]);
      expect(requests.first.headers['Authorization'], authHeader);
      expect(requests.first.headers['Depth'], '0');
    });

    test('메모 목록: 접두어가 다른 XML도 읽고, 폴더 자신과 .json 아닌 파일은 뺀다', () async {
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response(
            multistatus([
              entry('/dav/Koofr/memo-sync/notes/', folder: true),
              entry('/dav/Koofr/memo-sync/notes/abc.json', etag: 'e1'),
              entry('/dav/Koofr/memo-sync/notes/%ED%95%9C.json'), // ETag가 없는 서버
              entry('/dav/Koofr/memo-sync/notes/tmp.part', etag: 'x'),
            ]),
            207);
      });
      final list = await WebDavStore(() => cred, client: client).listNotes();
      expect(list['abc'], 'e1');
      expect(list['한'], startsWith('Mon, 14 Dec 2026'));
      expect(list.length, 2);
      expect(requests.single.headers['Depth'], '1');
    });

    test('PROPFIND 응답의 접두어가 없어도(기본 이름공간) 읽는다', () {
      const xml = '<?xml version="1.0"?><multistatus xmlns="DAV:"><response><href>/d/n/a.json</href>'
          '<propstat><prop><getetag>W/"77"</getetag><resourcetype/></prop><status>HTTP/1.1 200 OK</status></propstat>'
          '</response></multistatus>';
      final e = parseMultistatus(xml).single;
      expect(e.name, 'a.json');
      expect(e.version, '77');
      expect(e.isFolder, isFalse);
    });

    test('메모 올리기: PUT 뒤 버전을 다시 읽는다', () async {
      final client = MockClient((req) async {
        requests.add(req);
        if (req.method == 'PUT') return http.Response('', 201);
        return http.Response(multistatus([entry('/dav/Koofr/memo-sync/notes/n1.json', etag: 'e9')]), 207);
      });
      final v = await WebDavStore(() => cred, client: client).writeNote('n1', {'id': 'n1', 'title': '가'});
      expect(v, 'e9');
      final put = requests.first as http.Request;
      expect(put.url.path, '/dav/Koofr/memo-sync/notes/n1.json');
      expect(jsonDecode(utf8.decode(put.bodyBytes))['title'], '가');
    });

    test('첨부 올리기: 파일을 나눠 보내고 진행률을 알린다', () async {
      final f = File('${dir.path}/big.bin')..writeAsBytesSync(List.filled(300000, 7));
      late List<int> received;
      final client = MockClient.streaming((req, body) async {
        requests.add(req);
        received = await body.expand((c) => c).toList();
        return http.StreamedResponse(const Stream.empty(), 201);
      });
      final progress = <double>[];
      await WebDavStore(() => cred, client: client).uploadMedia('att1', f, onProgress: progress.add);
      expect(requests.single.url.path, '/dav/Koofr/memo-sync/media/att1');
      expect(requests.single.contentLength, 300000);
      expect(received.length, 300000);
      expect(progress.last, 1.0);
    });

    test('401이면 아이디·앱 비밀번호 오류, 없는 메모는 null, 없는 첨부 삭제는 통과', () async {
      final client = MockClient((req) async {
        if (req.method == 'PROPFIND') return http.Response('', 401);
        return http.Response('', 404);
      });
      final dav = WebDavStore(() => cred, client: client);
      await expectLater(dav.listNotes(), throwsA(isA<AuthException>()));
      expect(await dav.readNote('없음'), isNull);
      await dav.deleteMedia('없음');
      await expectLater(dav.downloadMedia('없음'), throwsA(isA<RemoteException>().having((e) => e.status, 'status', 404)));
    });

    test('주소 검사: https만 받고 끝의 / 는 정리한다', () {
      expect(Account.normalizeUrl(' https://app.koofr.net/dav/Koofr/ '), 'https://app.koofr.net/dav/Koofr');
      expect(() => Account.normalizeUrl('http://example.com/dav'), throwsFormatException);
      expect(() => Account.normalizeUrl('https://'), throwsFormatException);
    });
  });
}
