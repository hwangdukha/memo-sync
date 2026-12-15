import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'auth.dart';
import 'drive_api.dart';
import 'model.dart';
import 'store.dart';
import 'util.dart';

// Drive와 이 기기의 메모를 맞추는 로직.
//
// Drive(appDataFolder) 구성:
//   note-<메모id>.json   메모 하나당 파일 하나. appProperties: { kind: 'note', noteId, updatedAt }
//   media-<첨부id>       첨부 원본.          appProperties: { kind: 'media', attId, noteId }
//
// 한 번의 동기화 = 받기(pull) → 올리기(push)
// 충돌(두 기기가 같은 메모를 각각 고침): 나중에 고친 쪽이 원래 메모가 되고,
// 다른 쪽은 "(충돌 사본)" 메모로 남겨 내용이 사라지지 않게 합니다.

enum SyncStatus { idle, syncing, offline, unconfigured, signedOut, error }

@immutable
class SyncState {
  const SyncState(this.status, {this.message = '', this.progress = ''});
  final SyncStatus status;
  final String message;
  final String progress;
}

class SyncEngine {
  SyncEngine(this.store, this.drive, this.auth);

  final Store store;
  final DriveApi drive;
  final Auth auth;

  final ValueNotifier<SyncState> state = ValueNotifier(const SyncState(SyncStatus.idle));

  Future<void>? _running;
  bool _again = false;
  Timer? _soonTimer;
  final Map<String, Future<File>> _downloads = {};

  void _set(SyncStatus status, {String message = '', String progress = ''}) {
    state.value = SyncState(status, message: message, progress: progress);
  }

  /// 동기화 요청. 이미 도는 중이면 끝난 뒤 한 번 더 돕니다.
  Future<void> requestSync() {
    if (_running != null) {
      _again = true;
      return _running!;
    }
    final run = _loop();
    _running = run;
    return run.whenComplete(() => _running = null);
  }

  void requestSyncSoon([Duration delay = const Duration(milliseconds: 1500)]) {
    _soonTimer?.cancel();
    _soonTimer = Timer(delay, requestSync);
  }

  Future<void> _loop() async {
    do {
      _again = false;
      await _syncOnce();
    } while (_again);
  }

  Future<void> _syncOnce() async {
    if (!auth.configured) return _set(SyncStatus.unconfigured);
    if (!auth.connected) return _set(SyncStatus.signedOut);
    final lock = await _acquireLock();
    if (lock == null) return; // 다른 곳(백그라운드 작업)에서 동기화 중
    _set(SyncStatus.syncing);
    try {
      final changed = await _pull();
      await _push();
      await store.setMeta('lastSync', DateTime.now().millisecondsSinceEpoch);
      _set(SyncStatus.idle);
      if (changed) store.notifyChanged();
    } on AuthException catch (e) {
      _set(SyncStatus.signedOut, message: e.message);
    } on SocketException {
      _set(SyncStatus.offline);
    } on http.ClientException {
      _set(SyncStatus.offline);
    } on TimeoutException {
      _set(SyncStatus.offline);
    } catch (e) {
      debugPrint('동기화 오류: $e');
      _set(SyncStatus.error, message: '$e');
    } finally {
      await _releaseLock(lock);
      store.notifyChanged();
    }
  }

  // 같은 기기에서 앱 화면과 백그라운드 작업이 동시에 동기화하지 않도록 잠금 파일을 씁니다.
  Future<File?> _acquireLock() async {
    final f = File(p.join(store.root.path, 'sync.lock'));
    for (var i = 0; i < 2; i++) {
      try {
        await f.create(exclusive: true);
        return f;
      } on FileSystemException {
        try {
          final age = DateTime.now().difference(await f.lastModified());
          if (age > const Duration(minutes: 10)) {
            await f.delete(); // 비정상 종료로 남은 잠금
            continue;
          }
        } catch (_) {
          continue;
        }
        return null;
      }
    }
    return null;
  }

  Future<void> _releaseLock(File f) async {
    try {
      await f.delete();
    } catch (_) {}
  }

  // ---------------- 받기 ----------------

  Future<bool> _pull() async {
    var changed = false;
    final pageToken = store.meta('pageToken') as String?;

    if (pageToken == null) {
      // 처음 동기화: Drive에 있는 메모를 모두 받습니다.
      // 목록을 받는 동안 생긴 변경을 놓치지 않도록 시작 지점을 먼저 받아 둡니다.
      final start = await drive.getStartPageToken();
      final files = await drive.listFiles("name contains 'note-'");
      for (final f in files) {
        if (f.appProperties['kind'] == 'note' && await _applyRemote(f)) changed = true;
      }
      await store.setMeta('pageToken', start);
      return changed;
    }

    ChangesPage page;
    try {
      page = await drive.listChanges(pageToken);
    } on DriveException catch (e) {
      // 시작 지점이 너무 오래되었거나 잘못되면 처음부터 다시 받습니다.
      if (e.status == 400 || e.status == 404) {
        await store.setMeta('pageToken', null);
        return _pull();
      }
      rethrow;
    }

    for (final c in page.changes) {
      if (c.removed || (c.file?.trashed ?? false)) {
        if (await _applyRemoteRemoval(c.fileId)) changed = true;
      } else if (c.file?.appProperties['kind'] == 'note') {
        if (await _applyRemote(c.file!)) changed = true;
      }
    }
    if (page.newStartPageToken != null) await store.setMeta('pageToken', page.newStartPageToken);
    return changed;
  }

  static bool _sameContent(Note a, Note b) =>
      a.title == b.title &&
      a.body == b.body &&
      a.deleted == b.deleted &&
      a.attachments.map((x) => x.id).join(',') == b.attachments.map((x) => x.id).join(',');

  static Note _conflictCopy(Note note) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final title = note.title.trim().isEmpty ? '제목 없음' : note.title;
    final copy = note._withNewId();
    copy
      ..title = '$title (충돌 사본)'
      ..createdAt = now
      ..updatedAt = now
      ..deleted = false
      ..dirty = true
      ..driveId = null
      ..syncedAt = 0
      ..removedMedia = [];
    return copy;
  }

  /// Drive의 메모 하나를 이 기기에 반영합니다. 바뀐 것이 있으면 true.
  Future<bool> _applyRemote(DriveFile file) async {
    final noteId = file.appProperties['noteId'];
    final remoteUpdated = int.tryParse(file.appProperties['updatedAt'] ?? '') ?? 0;
    if (noteId == null) return false;

    final local = store.get(noteId);
    // 이미 이 버전(또는 더 새 버전)을 맞춰 둔 상태면 받을 필요 없음 (내가 올린 변경도 여기서 걸러짐)
    if (local != null && local.driveId == file.id && local.syncedAt >= remoteUpdated) return false;

    final incoming = Note.fromRemote(await drive.downloadJson(file.id), file.id);

    if (local == null || !local.dirty) {
      await _replaceLocal(local, incoming);
      return true;
    }

    // 이 기기에도 아직 올리지 않은 변경이 있음
    if (_sameContent(local, incoming)) {
      // 내용이 같으면 Drive 쪽 정보만 받아 둠 (예: 다시 연결한 뒤 처음 동기화)
      final byId = {for (final a in incoming.attachments) a.id: a};
      for (final a in local.attachments) {
        a.driveId ??= byId[a.id]?.driveId;
      }
      local
        ..driveId = file.id
        ..syncedAt = incoming.updatedAt
        ..dirty = local.updatedAt != incoming.updatedAt || local.removedMedia.isNotEmpty;
      await store.put(local, notify: false);
      return true;
    }

    if (incoming.updatedAt >= local.updatedAt) {
      // Drive 쪽이 더 최근 → Drive 내용을 원래 메모로, 이 기기 내용은 충돌 사본으로
      if (!local.deleted) await store.put(_conflictCopy(local), notify: false);
      await _replaceLocal(local, incoming);
    } else {
      // 이 기기 쪽이 더 최근 → 이 기기 내용을 그대로 올리고, Drive 내용은 충돌 사본으로
      if (!incoming.deleted) await store.put(_conflictCopy(incoming), notify: false);
      local
        ..driveId = file.id
        ..syncedAt = incoming.updatedAt;
      await store.put(local, notify: false);
    }
    return true;
  }

  /// 이 기기의 메모를 Drive 버전으로 바꾸고, 더는 쓰지 않는 첨부 원본은 기기에서 지웁니다.
  Future<void> _replaceLocal(Note? local, Note incoming) async {
    if (incoming.deleted) {
      incoming
        ..attachments = []
        ..title = ''
        ..body = '';
    }
    final keep = incoming.attachments.map((a) => a.id).toSet();
    await store.put(incoming, notify: false);
    if (local != null) {
      for (final a in local.attachments) {
        if (!keep.contains(a.id) && !store.isAttachmentUsedElsewhere(a.id, local.id)) {
          await store.deleteBlob(a.id);
        }
      }
    }
  }

  /// Drive에서 파일이 아예 사라진 경우
  Future<bool> _applyRemoteRemoval(String fileId) async {
    Note? local;
    for (final n in store.allNotes) {
      if (n.driveId == fileId) local = n;
    }
    if (local == null) return false; // 첨부 파일이 지워진 것 등
    if (local.dirty) {
      // 이 기기에서 고친 내용이 있으면 새 파일로 다시 올림
      local
        ..driveId = null
        ..syncedAt = 0;
      await store.put(local, notify: false);
      return false;
    }
    final atts = local.attachments;
    local
      ..deleted = true
      ..attachments = []
      ..title = ''
      ..body = ''
      ..driveId = null;
    await store.put(local, notify: false);
    for (final a in atts) {
      if (!store.isAttachmentUsedElsewhere(a.id, local.id)) await store.deleteBlob(a.id);
    }
    return true;
  }

  // ---------------- 올리기 ----------------

  Future<void> _push() async {
    final dirty = store.allNotes.where((n) => n.dirty).map((n) => n.id).toList();
    for (final id in dirty) {
      await _pushNote(id);
    }
  }

  Future<void> _pushNote(String noteId) async {
    var note = store.get(noteId);
    if (note == null || !note.dirty) return;

    // 1) 아직 올리지 않은 첨부 올리기
    if (!note.deleted) {
      for (final att in note.attachments.toList()) {
        if (att.driveId != null) continue;
        final file = await store.blobFile(att.id);
        if (file == null) continue; // 원본이 이 기기에 없음 (다른 기기에서 올려야 함)
        final driveId = await drive.uploadFile(
          'media-${att.id}',
          file,
          att.type,
          {'kind': 'media', 'attId': att.id, 'noteId': noteId},
          onProgress: (v) => _set(SyncStatus.syncing, progress: '${att.name} ${(v * 100).round()}%'),
        );
        // 올리는 동안 메모가 바뀌었을 수 있으므로 최신 상태에 기록
        final fresh = store.get(noteId);
        final target = fresh?.attachments.where((a) => a.id == att.id).firstOrNull;
        if (fresh != null && target != null) {
          target.driveId = driveId;
          await store.put(fresh, notify: false);
        } else {
          await drive.deleteFile(driveId); // 올리는 사이 첨부가 삭제됨
        }
        if (fresh == null) return;
      }
      _set(SyncStatus.syncing);
    }

    // 2) 지운 첨부를 Drive에서도 지우기
    note = store.get(noteId)!;
    final removed = [...note.removedMedia];
    for (final driveId in removed) {
      if (!store.isDriveMediaUsedElsewhere(driveId, noteId)) await drive.deleteFile(driveId);
    }

    // 3) 메모 JSON 올리기
    note = store.get(noteId)!;
    final payload = note.toRemoteJson();
    final props = {'kind': 'note', 'noteId': note.id, 'updatedAt': '${note.updatedAt}'};
    var driveId = note.driveId;
    if (driveId != null) {
      try {
        await drive.updateJson(driveId, payload, props);
      } on DriveException catch (e) {
        if (e.status != 404) rethrow;
        driveId = null;
      }
    }
    driveId ??= await drive.createJson('note-${note.id}.json', payload, props);

    // 4) 올린 뒤 바뀌지 않았으면 깨끗한 상태로 표시
    final after = store.get(noteId)!;
    after
      ..driveId = driveId
      ..syncedAt = note.updatedAt
      ..removedMedia = after.removedMedia.where((id) => !removed.contains(id)).toList();
    if (after.updatedAt == note.updatedAt && after.removedMedia.isEmpty) after.dirty = false;
    await store.put(after, notify: false);
  }

  // ---------------- 첨부 원본 ----------------

  /// 첨부 원본 파일. 이 기기에 없으면 Drive에서 받아 저장해 둡니다.
  Future<File> attachmentFile(Attachment att) async {
    final cached = await store.blobFile(att.id);
    if (cached != null) return cached;
    // 주의: 콜백이 remove의 반환값(이 Future 자신)을 돌려주면 스스로를 기다려 멈추므로 블록으로 씁니다.
    return _downloads[att.id] ??= _download(att).whenComplete(() {
      _downloads.remove(att.id);
    });
  }

  Future<File> _download(Attachment att) async {
    final driveId = att.driveId;
    if (driveId == null) throw Exception('원본이 아직 다른 기기에서 올라오지 않았습니다.');
    if (!auth.connected) throw Exception('원본을 받으려면 Google 연결이 필요합니다.');
    try {
      return await store.writeBlob(att.id, att.name, await drive.downloadStream(driveId));
    } on SocketException {
      throw Exception('인터넷에 연결되어 있지 않아 원본을 받을 수 없습니다.');
    }
  }

  /// 연결을 끊을 때: 다음에 연결하면 처음부터 다시 맞추도록 표시합니다.
  /// (같은 계정이면 내용이 같은 메모는 다시 올리지 않고 그대로 이어집니다.)
  Future<void> resetSyncState() async {
    await store.setMeta('pageToken', null);
    for (final n in store.allNotes) {
      if (n.deleted && !n.dirty) continue;
      n
        ..driveId = null
        ..syncedAt = 0
        ..dirty = true;
      await store.put(n, notify: false);
    }
    store.notifyChanged();
  }
}

extension on Note {
  /// 같은 내용에 새 id를 붙인 메모
  Note _withNewId() {
    final j = toLocalJson()..['id'] = uid();
    return Note.fromLocalJson(j);
  }
}
