import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../src/model.dart';
import '../src/services.dart';
import '../src/thumbs.dart';
import '../src/util.dart';
import 'viewer_page.dart';
import 'widgets.dart';

/// 첨부로 들어올 파일 (출처마다 읽는 방법이 달라서 감쌉니다)
class _Incoming {
  _Incoming(this.name, this.open);
  final String name;
  final Stream<List<int>> Function() open;
}

class EditorPage extends StatefulWidget {
  const EditorPage({super.key, required this.services, this.noteId});

  final Services services;

  /// null이면 새 메모
  final String? noteId;

  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> {
  late Note _note;
  final _title = TextEditingController();
  final _body = TextEditingController();
  late final AppLifecycleListener _lifecycle;

  bool _changed = false; // 아직 저장하지 않은 변경이 있음
  bool _saving = false;
  Timer? _saveTimer;
  bool _adding = false;
  bool _dragging = false;

  Services get s => widget.services;

  @override
  void initState() {
    super.initState();
    final existing = widget.noteId == null ? null : s.store.get(widget.noteId!);
    _note = (existing ?? Note.create())..removedMedia = [];
    _title.text = _note.title;
    _body.text = _note.body;
    s.store.addListener(_onStoreChanged);
    _lifecycle = AppLifecycleListener(onHide: _save);
  }

  @override
  void dispose() {
    s.store.removeListener(_onStoreChanged);
    _lifecycle.dispose();
    _saveTimer?.cancel();
    _saveTimer = null;
    if (_changed) _save(); // 글을 먼저 읽고 저장하므로 아래에서 컨트롤러를 정리해도 됨
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  // ---------------- 저장 ----------------

  void _markChanged() {
    _changed = true;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 700), _save);
  }

  Future<void> _save() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    if (!_changed) return;
    _changed = false;
    _saving = true;
    try {
      final title = _title.text;
      final body = _body.text;
      final stored = s.store.get(_note.id);
      final isEmpty = title.trim().isEmpty && body.trim().isEmpty && _note.attachments.isEmpty;
      if (stored == null && isEmpty) return; // 빈 새 메모는 저장하지 않음

      // 편집하는 동안 동기화가 기록한 값(첨부를 올렸는지 등)을 살려서 합칩니다.
      final storedAtts = {for (final a in stored?.attachments ?? const <Attachment>[]) a.id: a};
      final note = (stored ?? _note.copy())
        ..title = title
        ..body = body
        ..attachments = _note.attachments
            .map((a) => a.copy()..uploaded = a.uploaded || (storedAtts[a.id]?.uploaded ?? false))
            .toList()
        ..removedMedia = {...?stored?.removedMedia, ..._note.removedMedia}.toList()
        ..deleted = false
        ..updatedAt = DateTime.now().millisecondsSinceEpoch
        ..dirty = true;
      await s.store.put(note);
      final current = note.copy()..removedMedia = [];
      if (mounted) {
        setState(() => _note = current);
      } else {
        _note = current;
      }
      s.sync.requestSyncSoon();
    } finally {
      _saving = false;
    }
  }

  /// 동기화로 바뀐 내용을 열려 있는 편집 화면에 반영합니다.
  void _onStoreChanged() {
    if (!mounted || _saving || _saveTimer != null) return;
    final stored = s.store.get(_note.id);
    if (stored == null) return;

    if (stored.deleted) {
      if (!_changed) {
        showSnack(context, '다른 기기에서 삭제된 메모입니다.');
        Navigator.of(context).maybePop();
      }
      return;
    }

    setState(() {
      if (_changed) {
        // 입력 중이면 글은 그대로 두고 첨부를 올렸는지만 받아 둡니다.
        final byId = {for (final a in stored.attachments) a.id: a};
        for (final a in _note.attachments) {
          a.uploaded = a.uploaded || (byId[a.id]?.uploaded ?? false);
        }
      } else {
        if (stored.updatedAt > _note.updatedAt) {
          _title.text = stored.title;
          _body.text = stored.body;
        }
        _note = stored..removedMedia = [];
      }
    });
  }

  // ---------------- 첨부 ----------------

  Future<void> _pickFiles(FileType type) async {
    final files = await FilePicker.pickFiles(type: type);
    await _addIncoming(files.map((f) => _Incoming(f.name, f.readAsByteStream)));
  }

  Future<void> _capture({required bool video}) async {
    final picker = ImagePicker();
    final x = video
        ? await picker.pickVideo(source: ImageSource.camera)
        : await picker.pickImage(source: ImageSource.camera);
    if (x == null) return;
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final name = x.name.isNotEmpty ? x.name : (video ? 'video_$stamp.mp4' : 'photo_$stamp.jpg');
    await _addIncoming([_Incoming(name, x.openRead)]);
  }

  Future<void> _onDrop(DropDoneDetails details) async {
    setState(() => _dragging = false);
    final files = details.files.where((f) => FileSystemEntity.isFileSync(f.path));
    await _addIncoming(files.map((f) => _Incoming(f.name, f.openRead)));
  }

  Future<void> _addIncoming(Iterable<_Incoming> items) async {
    final list = items.toList();
    if (list.isEmpty) return;
    setState(() => _adding = true);
    var added = 0;
    try {
      for (final it in list) {
        final id = uid();
        final name = it.name.isEmpty ? 'file_${DateTime.now().millisecondsSinceEpoch}' : it.name;
        final type = mimeFromName(name);
        final file = await s.store.writeBlob(id, name, it.open());
        final size = await file.length();
        final thumb = await makeThumb(file, type);
        _note.attachments.add(Attachment(id: id, name: name, type: type, size: size, thumb: thumb));
        added++;
      }
    } catch (e) {
      if (mounted) showSnack(context, '첨부하지 못했습니다: $e');
    } finally {
      if (mounted) setState(() => _adding = false);
    }
    if (added > 0) {
      _changed = true;
      await _save();
      if (mounted) showSnack(context, '첨부 $added개를 추가했습니다.');
    }
  }

  Future<void> _openAttachment(Attachment att) async {
    final remove = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => ViewerPage(services: s, attachment: att)),
    );
    if (remove == true) await _removeAttachment(att);
  }

  Future<void> _removeAttachment(Attachment att) async {
    final stored = s.store.get(_note.id);
    final uploaded = att.uploaded || (stored?.attachments.where((a) => a.id == att.id).firstOrNull?.uploaded ?? false);
    setState(() {
      _note.attachments.removeWhere((a) => a.id == att.id);
      if (uploaded) _note.removedMedia.add(att.id);
    });
    if (!s.store.isAttachmentUsedElsewhere(att.id, _note.id)) await s.store.deleteBlob(att.id);
    _changed = true;
    await _save();
  }

  // ---------------- 삭제 ----------------

  Future<void> _deleteNote() async {
    final ok = await confirm(context, '메모 삭제', '이 메모를 삭제할까요?\n모든 기기에서 삭제됩니다.', ok: '삭제', danger: true);
    if (!ok) return;
    _saveTimer?.cancel();
    _saveTimer = null;
    _changed = false;

    final stored = s.store.get(_note.id);
    final atts = stored?.attachments ?? _note.attachments;
    for (final a in atts) {
      if (!s.store.isAttachmentUsedElsewhere(a.id, _note.id)) await s.store.deleteBlob(a.id);
    }
    if (stored != null) {
      final uploadedIds = stored.attachments.where((a) => a.uploaded).map((a) => a.id).toList();
      final neverUploaded = stored.remoteVersion == null && uploadedIds.isEmpty;
      await s.store.put(stored
        ..deleted = true
        ..title = ''
        ..body = ''
        ..attachments = []
        ..removedMedia = {...stored.removedMedia, ...uploadedIds}.toList()
        ..updatedAt = DateTime.now().millisecondsSinceEpoch
        ..dirty = !neverUploaded);
      s.sync.requestSyncSoon(const Duration(milliseconds: 300));
    }
    if (mounted) Navigator.of(context).pop();
  }

  // ---------------- 화면 ----------------

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final info = (_note.syncedAt > 0 || _note.dirty)
        ? '수정 ${formatDate(_note.updatedAt)}${_note.dirty ? ' · 올리기 대기' : ''}'
        : '';

    final body = Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
          children: [
            TextField(
              controller: _title,
              onChanged: (_) => _markChanged(),
              style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
              decoration: const InputDecoration(hintText: '제목', border: InputBorder.none),
              textInputAction: TextInputAction.next,
            ),
            if (_note.attachments.isNotEmpty || _adding) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final a in _note.attachments)
                    AttachmentThumb(
                      attachment: a,
                      size: 96,
                      showPending: !a.uploaded,
                      onTap: () => _openAttachment(a),
                    ),
                  if (_adding)
                    const SizedBox(width: 96, height: 96, child: Center(child: CircularProgressIndicator())),
                ],
              ),
              const SizedBox(height: 8),
            ],
            TextField(
              controller: _body,
              onChanged: (_) => _markChanged(),
              autofocus: widget.noteId == null,
              maxLines: null,
              minLines: 12,
              keyboardType: TextInputType.multiline,
              style: theme.textTheme.bodyLarge?.copyWith(height: 1.6),
              decoration: const InputDecoration(hintText: '내용을 입력하세요', border: InputBorder.none),
            ),
          ],
        ),
      ),
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(info, style: theme.textTheme.bodySmall),
        actions: [
          PopupMenuButton<String>(
            tooltip: '첨부',
            icon: const Icon(Icons.attach_file),
            onSelected: (v) => switch (v) {
              'media' => _pickFiles(FileType.media),
              'photo' => _capture(video: false),
              'video' => _capture(video: true),
              _ => _pickFiles(FileType.any),
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'media', child: ListTile(leading: Icon(Icons.photo_library_outlined), title: Text('사진·영상 고르기'))),
              if (Platform.isAndroid) ...[
                const PopupMenuItem(value: 'photo', child: ListTile(leading: Icon(Icons.photo_camera_outlined), title: Text('사진 찍기'))),
                const PopupMenuItem(value: 'video', child: ListTile(leading: Icon(Icons.videocam_outlined), title: Text('영상 찍기'))),
              ],
              const PopupMenuItem(value: 'file', child: ListTile(leading: Icon(Icons.insert_drive_file_outlined), title: Text('파일 고르기'))),
            ],
          ),
          IconButton(tooltip: '메모 삭제', icon: const Icon(Icons.delete_outline), onPressed: _deleteNote),
          const SizedBox(width: 4),
        ],
      ),
      body: Platform.isWindows
          ? DropTarget(
              onDragEntered: (_) => setState(() => _dragging = true),
              onDragExited: (_) => setState(() => _dragging = false),
              onDragDone: _onDrop,
              child: Stack(
                children: [
                  body,
                  if (_dragging)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: Container(
                          margin: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primary.withValues(alpha: 0.08),
                            border: Border.all(color: theme.colorScheme.primary, width: 3),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          alignment: Alignment.center,
                          child: Text('여기에 놓으면 첨부됩니다', style: theme.textTheme.titleMedium),
                        ),
                      ),
                    ),
                ],
              ),
            )
          : body,
    );
  }
}
