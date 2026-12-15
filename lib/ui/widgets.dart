import 'package:material_ui/material_ui.dart';

import 'connect_page.dart';
import '../src/model.dart';
import '../src/services.dart';
import '../src/sync.dart';
import '../src/thumbs.dart';
import '../src/util.dart';

void showSnack(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

Future<bool> confirm(BuildContext context, String title, String message, {String ok = '확인', bool danger = false}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('취소')),
        FilledButton(
          style: danger ? FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error) : null,
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(ok),
        ),
      ],
    ),
  );
  return result ?? false;
}

IconData iconForKind(MediaKind kind) => switch (kind) {
      MediaKind.image => Icons.image_outlined,
      MediaKind.video => Icons.movie_outlined,
      MediaKind.audio => Icons.music_note_outlined,
      MediaKind.file => Icons.insert_drive_file_outlined,
    };

/// 첨부 썸네일 (없으면 종류 아이콘)
class AttachmentThumb extends StatelessWidget {
  const AttachmentThumb({super.key, required this.attachment, this.size = 56, this.showPending = false, this.onTap});

  final Attachment attachment;
  final double size;
  final bool showPending;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final image = thumbImage(attachment.thumb);
    final big = size >= 80;
    Widget child = image != null
        ? Image(image: image, fit: BoxFit.cover, width: size, height: size, gaplessPlayback: true)
        : Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(iconForKind(attachment.kind), size: big ? 32 : 22, color: scheme.onSurfaceVariant),
              if (big)
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
                  child: Text(attachment.name,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelSmall),
                ),
            ],
          );
    child = Stack(
      fit: StackFit.expand,
      children: [
        child,
        if (attachment.kind == MediaKind.video)
          Center(
            child: Container(
              decoration: const BoxDecoration(color: Colors.black45, shape: BoxShape.circle),
              padding: const EdgeInsets.all(2),
              child: Icon(Icons.play_arrow, color: Colors.white, size: big ? 28 : 18),
            ),
          ),
        if (showPending)
          Positioned(
            right: 5,
            top: 5,
            child: Tooltip(
              message: '아직 서버에 올리지 않음',
              child: Container(
                width: 11,
                height: 11,
                decoration: BoxDecoration(
                  color: Colors.orange,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2),
                ),
              ),
            ),
          ),
      ],
    );
    return SizedBox(
      width: size,
      height: size,
      child: Material(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: InkWell(onTap: onTap, child: child),
      ),
    );
  }
}

// ---------------- 연결·동기화 ----------------

/// 앱 바의 동기화 상태 표시. 누르면 지금 동기화하거나 연결 화면을 엽니다.
class SyncStatusButton extends StatelessWidget {
  const SyncStatusButton({super.key, required this.services});

  final Services services;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SyncState>(
      valueListenable: services.sync.state,
      builder: (context, st, _) => ListenableBuilder(
        listenable: Listenable.merge([services.store, services.account]),
        builder: (context, _) {
          final scheme = Theme.of(context).colorScheme;
          final pending = services.store.pendingCount;
          final last = services.store.meta('lastSync') as int?;
          final (String text, Widget icon, Color color) = switch (st.status) {
            SyncStatus.syncing => (
                st.progress.isEmpty ? '동기화 중' : st.progress,
                const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                scheme.primary,
              ),
            SyncStatus.offline => (
                pending > 0 ? '오프라인 · 대기 $pending' : '오프라인',
                const Icon(Icons.cloud_off, size: 18),
                Colors.orange,
              ),
            SyncStatus.signedOut => (
                services.account.connected ? '다시 연결' : '연결 안 됨',
                const Icon(Icons.link_off, size: 18),
                Colors.orange,
              ),
            SyncStatus.error => ('동기화 오류', const Icon(Icons.error_outline, size: 18), scheme.error),
            SyncStatus.idle => pending > 0
                ? ('올리기 대기 $pending', const Icon(Icons.cloud_upload_outlined, size: 18), Colors.orange)
                : (
                    last == null ? '동기화됨' : '동기화됨 ${formatDate(last)}',
                    const Icon(Icons.cloud_done_outlined, size: 18),
                    Colors.green.shade700,
                  ),
          };
          return ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 200),
            child: TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: color),
              onPressed: () => _onTap(context, st),
              icon: icon,
              label: Text(text, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
            ),
          );
        },
      ),
    );
  }

  void _onTap(BuildContext context, SyncState st) {
    switch (st.status) {
      case SyncStatus.signedOut:
        if (st.message.isNotEmpty) showSnack(context, st.message);
        openConnectPage(context, services);
      case SyncStatus.error:
        showSnack(context, st.message);
        services.sync.requestSync();
      default:
        services.sync.requestSync();
    }
  }
}

/// 서버 연결 상태와 연결·바꾸기·끊기
Future<void> showAccountSheet(BuildContext context, Services s) => showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => ListenableBuilder(
        listenable: s.account,
        builder: (ctx, _) {
          final account = s.account;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('서버 연결', style: Theme.of(ctx).textTheme.titleLarge),
                  const SizedBox(height: 12),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(account.connected ? Icons.cloud_done_outlined : Icons.cloud_off_outlined),
                    title: Text(account.label ?? '연결 안 됨'),
                    subtitle: Text(account.connected
                        ? '메모와 첨부는 서버의 memo-sync 폴더에 저장됩니다.'
                        : 'WebDAV 저장소(Koofr 등)에 연결하면 다른 기기와 동기화됩니다. 연결 전에도 메모는 이 기기에 저장됩니다.'),
                  ),
                  const SizedBox(height: 12),
                  if (account.connected) ...[
                    OutlinedButton.icon(
                      icon: const Icon(Icons.edit_outlined),
                      label: const Text('연결 정보 바꾸기'),
                      onPressed: () => openConnectPage(ctx, s),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.link_off),
                      label: const Text('연결 끊기'),
                      onPressed: () async {
                        final ok = await confirm(ctx, '연결 끊기',
                            '이 기기의 메모는 그대로 남고, 다시 연결하면 이어서 동기화됩니다.', ok: '연결 끊기');
                        if (!ok) return;
                        await s.account.disconnect();
                        await s.sync.resetSyncState();
                        s.sync.requestSync();
                      },
                    ),
                  ] else
                    FilledButton.icon(
                      icon: const Icon(Icons.link),
                      label: const Text('연결하기'),
                      onPressed: () => openConnectPage(ctx, s),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );