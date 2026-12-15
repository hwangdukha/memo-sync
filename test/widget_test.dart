import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memo_sync/main.dart';
import 'package:memo_sync/src/model.dart';
import 'package:memo_sync/src/services.dart';

/// 위젯 테스트는 가짜 시계로 돌아가므로, 실제 파일 쓰기가 끝날 때까지 실제 시간을 조금씩 흘려 줍니다.
Future<void> settleIO(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('memo_sync_widget');
  });

  tearDown(() async {
    await dir.delete(recursive: true);
  });

  testWidgets('목록 → 새 메모 쓰기 → 저장되어 목록에 보임 → 열어서 삭제', (tester) async {
    final s = (await tester.runAsync(() => Services.create(root: dir)))!;
    await tester.pumpWidget(MemoApp(services: s));
    await tester.pump();

    expect(find.textContaining('메모가 없습니다'), findsOneWidget);
    expect(find.text('연결 안 됨'), findsOneWidget, reason: '서버에 연결하기 전');

    // 새 메모
    await tester.tap(find.byTooltip('새 메모'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, '제목'), '장보기');
    await tester.enterText(find.widgetWithText(TextField, '내용을 입력하세요'), '우유\n계란');
    await tester.pump(const Duration(seconds: 1)); // 자동 저장 대기
    await settleIO(tester);

    // 뒤로 가면 목록에 보임
    await tester.pageBack();
    await tester.pumpAndSettle();
    await settleIO(tester);
    expect(find.text('장보기'), findsOneWidget);
    expect(find.text('우유\n계란'), findsOneWidget);
    expect(find.text('올리기 대기'), findsOneWidget);

    // 디스크에도 저장되었는지
    final saved = s.store.visibleNotes().single;
    expect(saved.title, '장보기');
    expect(saved.dirty, isTrue);

    // 검색
    await tester.enterText(find.widgetWithText(TextField, '메모 검색'), '계란');
    await tester.pump();
    expect(find.text('장보기'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, '메모 검색'), '없는말');
    await tester.pump();
    expect(find.text('찾는 메모가 없습니다.'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, '메모 검색'), '');
    await tester.pump();

    // 열어서 삭제
    await tester.tap(find.text('장보기'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('메모 삭제'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '삭제'));
    await settleIO(tester);
    await tester.pumpAndSettle();
    expect(find.textContaining('메모가 없습니다'), findsOneWidget);
    expect(s.store.allNotes.single.deleted, isTrue);
    expect(s.store.allNotes.single.dirty, isFalse, reason: '한 번도 올리지 않은 메모는 Drive에 지울 것이 없음');

    await tester.pumpWidget(const SizedBox()); // 타이머 정리
  });

  testWidgets('연결 화면: Koofr 주소가 기본으로 들어가고, https가 아닌 주소는 막는다', (tester) async {
    final s = (await tester.runAsync(() => Services.create(root: dir)))!;
    await tester.pumpWidget(MemoApp(services: s));
    await tester.pump();

    await tester.tap(find.byTooltip('서버 연결'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('연결하기'));
    await tester.pumpAndSettle();
    expect(find.text('https://app.koofr.net/dav/Koofr'), findsOneWidget);

    await tester.tap(find.text('직접 입력'));
    await tester.pump();
    await tester.enterText(find.widgetWithText(TextField, 'WebDAV 주소'), 'http://nas.local/dav');
    await tester.enterText(find.widgetWithText(TextField, '아이디'), 'me');
    await tester.enterText(find.widgetWithText(TextField, '앱 비밀번호'), 'pw');
    await tester.tap(find.widgetWithText(FilledButton, '연결'));
    await settleIO(tester);
    expect(find.textContaining('https:// 주소만'), findsOneWidget);
    expect(s.account.connected, isFalse);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('다른 기기에서 받은 메모(첨부 썸네일 포함)를 목록에 그린다', (tester) async {
    final s = (await tester.runAsync(() => Services.create(root: dir)))!;
    final now = DateTime.now().millisecondsSinceEpoch;
    // 1x1 JPEG 썸네일
    const thumb = 'data:image/jpeg;base64,/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAP//////////////////////////////////////////////////////////////////////////////////////wgALCAABAAEBAREA/8QAFBABAAAAAAAAAAAAAAAAAAAAAP/aAAgBAQABPxA=';
    await tester.runAsync(() => s.store.put(Note(
          id: 'R1',
          title: '',
          body: '폰에서 쓴 첫 줄\n둘째 줄',
          createdAt: now,
          updatedAt: now,
          syncedAt: now,
          remoteVersion: 'v1',
          attachments: [
            Attachment(id: 'a1', name: 'p.jpg', type: 'image/jpeg', size: 10, thumb: thumb, uploaded: true),
            Attachment(id: 'a2', name: 'v.mp4', type: 'video/mp4', size: 10, uploaded: true),
          ],
        )));
    await tester.pumpWidget(MemoApp(services: s));
    await tester.pump();
    expect(find.text('폰에서 쓴 첫 줄'), findsOneWidget);
    expect(find.text('둘째 줄'), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);
    expect(find.text('올리기 대기'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
