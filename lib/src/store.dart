import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'model.dart';
import 'util.dart';

/// 기기 안의 저장소. 파일로 저장합니다.
///
/// ```
/// <root>/notes/<메모id>.json      메모 (동기화 상태 포함)
/// <root>/blobs/<첨부id>/<파일이름>  첨부 원본
/// <root>/meta.json               동기화 상태 값 (pageToken, lastSync)
/// ```
class Store extends ChangeNotifier {
  Store._(this.root);

  final Directory root;
  final Map<String, Note> _notes = {};
  Map<String, dynamic> _meta = {};

  Directory get _notesDir => Directory(p.join(root.path, 'notes'));
  Directory get _blobsDir => Directory(p.join(root.path, 'blobs'));
  File get _metaFile => File(p.join(root.path, 'meta.json'));

  static Future<Directory> defaultRoot() async {
    final base = await getApplicationSupportDirectory();
    return Directory(p.join(base.path, 'memo_sync'));
  }

  static Future<Store> open(Directory root) async {
    final s = Store._(root);
    await s._notesDir.create(recursive: true);
    await s._blobsDir.create(recursive: true);
    await s.reload();
    return s;
  }

  /// 디스크에서 다시 읽습니다. (백그라운드 동기화가 파일을 바꿨을 수 있을 때)
  Future<void> reload() async {
    final map = <String, Note>{};
    await for (final e in _notesDir.list()) {
      if (e is! File || !e.path.endsWith('.json')) continue;
      try {
        final n = Note.fromLocalJson(jsonDecode(await e.readAsString()) as Map<String, dynamic>);
        map[n.id] = n;
      } catch (_) {
        // 쓰는 도중이던 파일 등은 건너뜀
      }
    }
    _notes
      ..clear()
      ..addAll(map);
    try {
      _meta = jsonDecode(await _metaFile.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      _meta = {};
    }
    notifyListeners();
  }

  void notifyChanged() => notifyListeners();

  // ---------------- 메모 ----------------

  /// 메모 복사본 (바꿔도 저장소에는 영향 없음)
  Note? get(String id) => _notes[id]?.copy();

  Iterable<Note> get allNotes => _notes.values.map((n) => n.copy());

  List<Note> visibleNotes([String query = '']) {
    final list = _notes.values.where((n) => !n.deleted && n.matches(query)).map((n) => n.copy()).toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list;
  }

  int get pendingCount => _notes.values.where((n) => n.dirty).length;

  Future<void> put(Note note, {bool notify = true}) async {
    final n = note.copy();
    _notes[n.id] = n;
    await _writeAtomic(File(p.join(_notesDir.path, '${safeId(n.id)}.json')), jsonEncode(n.toLocalJson()));
    if (notify) notifyListeners();
  }

  bool isAttachmentUsedElsewhere(String attId, String exceptNoteId) => _notes.values
      .any((n) => n.id != exceptNoteId && !n.deleted && n.attachments.any((a) => a.id == attId));

  bool isDriveMediaUsedElsewhere(String driveId, String exceptNoteId) => _notes.values
      .any((n) => n.id != exceptNoteId && !n.deleted && n.attachments.any((a) => a.driveId == driveId));

  // ---------------- 동기화 상태 값 ----------------

  Object? meta(String key) => _meta[key];

  Future<void> setMeta(String key, Object? value) async {
    if (value == null) {
      _meta.remove(key);
    } else {
      _meta[key] = value;
    }
    await _writeAtomic(_metaFile, jsonEncode(_meta));
  }

  // ---------------- 첨부 원본 ----------------

  Directory _blobDir(String attId) => Directory(p.join(_blobsDir.path, safeId(attId)));

  /// 이 기기에 있는 첨부 원본. 없으면 null.
  Future<File?> blobFile(String attId) async {
    final d = _blobDir(attId);
    if (!await d.exists()) return null;
    await for (final e in d.list()) {
      if (e is File && !e.path.endsWith('.part')) return e;
    }
    return null;
  }

  /// 첨부 원본을 저장합니다. 원래 파일 이름을 살려 두어 다른 앱으로 열 때 형식이 맞게 합니다.
  Future<File> writeBlob(String attId, String name, Stream<List<int>> data) async {
    final d = _blobDir(attId);
    await d.create(recursive: true);
    final target = File(p.join(d.path, safeFileName(name)));
    final tmp = File('${target.path}.${randomToken(4)}.part');
    final sink = tmp.openWrite();
    try {
      await sink.addStream(data);
      await sink.flush();
    } finally {
      await sink.close();
    }
    if (await target.exists()) await target.delete();
    return tmp.rename(target.path);
  }

  Future<void> deleteBlob(String attId) async {
    final d = _blobDir(attId);
    if (await d.exists()) await d.delete(recursive: true);
  }

  // ---------------- 내부 ----------------

  Future<void> _writeAtomic(File file, String content) async {
    final tmp = File('${file.path}.${randomToken(4)}.tmp');
    await tmp.writeAsString(content, flush: true);
    await tmp.rename(file.path);
  }
}
