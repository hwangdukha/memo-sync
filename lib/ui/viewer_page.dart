import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:open_filex/open_filex.dart';

import '../src/model.dart';
import '../src/services.dart';
import '../src/thumbs.dart';
import '../src/util.dart';
import 'widgets.dart';

/// 첨부 보기. 사진은 앱 안에서 보여 주고, 영상·파일은 다른 앱으로 엽니다.
/// "첨부 삭제"를 고르면 true를 돌려줍니다.
class ViewerPage extends StatefulWidget {
  const ViewerPage({super.key, required this.services, required this.attachment});

  final Services services;
  final Attachment attachment;

  @override
  State<ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends State<ViewerPage> {
  late Future<File> _file = widget.services.sync.attachmentFile(widget.attachment);

  Attachment get att => widget.attachment;

  Future<void> _openExternal() async {
    try {
      final f = await _file;
      final r = await OpenFilex.open(f.path, type: att.type);
      if (r.type != ResultType.done && mounted) showSnack(context, '열 수 있는 앱이 없습니다. (${r.message})');
    } catch (e) {
      if (mounted) showSnack(context, '$e');
    }
  }

  Future<void> _delete() async {
    final ok = await confirm(context, '첨부 삭제', '이 첨부를 삭제할까요?', ok: '삭제', danger: true);
    if (ok && mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(att.name, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16)),
        actions: [
          IconButton(tooltip: '다른 앱으로 열기', icon: const Icon(Icons.open_in_new), onPressed: _openExternal),
          IconButton(tooltip: '첨부 삭제', icon: const Icon(Icons.delete_outline), onPressed: _delete),
        ],
      ),
      body: FutureBuilder<File>(
        future: _file,
        builder: (context, snap) {
          if (snap.hasError) {
            return _Message(
              icon: Icons.cloud_off,
              text: '${snap.error}'.replaceFirst('Exception: ', ''),
              action: TextButton(
                onPressed: () => setState(() => _file = widget.services.sync.attachmentFile(att)),
                child: const Text('다시 시도'),
              ),
            );
          }
          if (!snap.hasData) {
            return const Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text('원본을 받는 중…', style: TextStyle(color: Colors.white70)),
              ]),
            );
          }
          final file = snap.data!;
          if (att.kind == MediaKind.image) {
            return InteractiveViewer(
              maxScale: 8,
              child: Center(
                child: Image.file(
                  file,
                  errorBuilder: (_, _, _) => _fileInfo(),
                ),
              ),
            );
          }
          return _fileInfo();
        },
      ),
    );
  }

  Widget _fileInfo() {
    final thumb = thumbImage(att.thumb);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (thumb != null)
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image(image: thumb, width: 280, fit: BoxFit.contain),
              )
            else
              Icon(iconForKind(att.kind), size: 96, color: Colors.white70),
            const SizedBox(height: 16),
            Text(att.name, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 16)),
            Text(formatSize(att.size), style: const TextStyle(color: Colors.white60)),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _openExternal,
              icon: Icon(att.kind == MediaKind.video || att.kind == MediaKind.audio ? Icons.play_arrow : Icons.open_in_new),
              label: Text(att.kind == MediaKind.video || att.kind == MediaKind.audio ? '재생' : '다른 앱으로 열기'),
            ),
          ],
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text, this.action});

  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 56, color: Colors.white54),
            const SizedBox(height: 12),
            Text(text, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
            ?action,
          ]),
        ),
      );
}
