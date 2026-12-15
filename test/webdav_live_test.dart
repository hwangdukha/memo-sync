// 실제 WebDAV 서버로 두 기기 동기화를 확인하는 시험입니다. 서버 주소가 없으면 건너뜁니다.
//
//   $env:MEMO_DAV_URL='http://127.0.0.1:8099/dav'; $env:MEMO_DAV_USER='tester'; $env:MEMO_DAV_PASSWORD='...'
//   flutter test test/webdav_live_test.dart
//
// 서버의 memo-sync 폴더를 쓰고 지우므로, 시험용 서버나 계정에서만 돌리세요.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memo_sync/src/account.dart';
import 'package:memo_sync/src/model.dart';
import 'package:memo_sync/src/remote.dart';
import 'package:memo_sync/src/store.dart';
import 'package:memo_sync/src/sync.dart';

class Device {
  Device(this.dir, this.store, this.account, this.engine);
  final Directory dir;
  final Store store;
  final Account account;
  final SyncEngine engine;
}

void main() {
  final env = Platform.environment;
  final url = env['MEMO_DAV_URL'];
  final skip = url == null ? 'MEMO_DAV_URL이 없어 건너뜀' : null;
  final cred = Credentials(url ?? '', env['MEMO_DAV_USER'] ?? '', env['MEMO_DAV_PASSWORD'] ?? '');
  final dirs = <Directory>[];

  Future<Device> device(String name) async {
    final dir = await Directory.systemTemp.createTemp('memo_live_$name');
    dirs.add(dir);
    // 시험 서버는 http라 connect(https 검사)를 거치지 않고 연결 정보를 직접 씁니다.
    await File('${dir.path}/account.json')
        .writeAsString(jsonEncode({'url': cred.url, 'user': cred.user, 'password': cred.password}));
    final account = Account(dir);
    await account.init();
    final store = await Store.open(dir);
    return Device(dir, store, account, SyncEngine(store, WebDavStore(() => account.credentials), account));
  }

  tearDownAll(() async {
    for (final d in dirs) {
      await d.delete(recursive: true);
    }
  });

  test('두 기기가 실제 WebDAV 서버로 메모·첨부를 주고받는다', () async {
    final dav = WebDavStore(() => cred);
    await dav.prepare();
    await dav.prepare(); // 두 번째는 "이미 있음"이어도 통과해야 함

    final a = await device('a');
    final b = await device('b');

    // A: 첨부(약 3MB) 있는 메모 작성 → 동기화
    final big = List<int>.generate(3 * 1024 * 1024, (i) => i % 251);
    await a.store.writeBlob('att-1', '여름 사진.jpg', Stream.value(big));
    final t = DateTime.now().millisecondsSinceEpoch;
    await a.store.put(Note(id: 'note-1', title: '장보기', body: '우유\n계란', createdAt: t, updatedAt: t, dirty: true,
        attachments: [Attachment(id: 'att-1', name: '여름 사진.jpg', type: 'image/jpeg', size: big.length)]));
    await a.engine.requestSync();
    expect(a.engine.state.value.status, SyncStatus.idle, reason: a.engine.state.value.message);
    expect(a.store.pendingCount, 0);
    expect(a.store.get('note-1')!.remoteVersion, isNotNull);

    // A가 다시 동기화하면 받을 것이 없어야 함 (자기 변경 걸러내기)
    final listed = await dav.listNotes();
    expect(listed['note-1'], a.store.get('note-1')!.remoteVersion);

    // B: 받기 + 원본 내려받기
    await b.engine.requestSync();
    expect(b.engine.state.value.status, SyncStatus.idle, reason: b.engine.state.value.message);
    final nb = b.store.get('note-1')!;
    expect(nb.title, '장보기');
    expect(nb.attachments.single.uploaded, isTrue);
    final file = await b.engine.attachmentFile(nb.attachments.single);
    expect(await file.readAsBytes(), big);

    // B: 수정 → A가 받음
    await Future<void>.delayed(const Duration(milliseconds: 1100)); // 수정 시각 기반 버전을 쓰는 서버 대비
    await b.store.put(nb
      ..body = '우유\n계란\n빵'
      ..updatedAt = DateTime.now().millisecondsSinceEpoch
      ..dirty = true);
    await b.engine.requestSync();
    await a.engine.requestSync();
    expect(a.store.get('note-1')!.body, '우유\n계란\n빵');
    expect(a.store.get('note-1')!.dirty, isFalse);

    // A: 삭제 → 서버 첨부 삭제, B에서도 삭제
    final na = a.store.get('note-1')!;
    await a.store.put(na
      ..deleted = true
      ..title = ''
      ..body = ''
      ..removedMedia = ['att-1']
      ..attachments = []
      ..updatedAt = DateTime.now().millisecondsSinceEpoch + 1000
      ..dirty = true);
    await a.engine.requestSync();
    await expectLater(dav.downloadMedia('att-1'), throwsA(isA<RemoteException>()));
    await b.engine.requestSync();
    expect(b.store.get('note-1')!.deleted, isTrue);
    expect(await b.store.blobFile('att-1'), isNull);

    // 틀린 비밀번호
    final wrong = WebDavStore(() => Credentials(cred.url, cred.user, 'wrong'));
    await expectLater(wrong.listNotes(), throwsA(isA<AuthException>()));
  }, skip: skip, timeout: const Timeout(Duration(minutes: 2)));
}
