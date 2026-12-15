import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../src/model.dart';
import '../src/services.dart';
import '../src/util.dart';
import 'editor_page.dart';
import 'widgets.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.services});

  final Services services;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _search = TextEditingController();
  late final AppLifecycleListener _lifecycle;
  Timer? _timer;

  Services get s => widget.services;

  @override
  void initState() {
    super.initState();
    // 동기화 시점: 앱을 열 때, 화면으로 돌아올 때, 화면을 떠날 때, 열려 있는 동안 30초마다
    _lifecycle = AppLifecycleListener(
      onResume: () async {
        await s.store.reload(); // 백그라운드 동기화가 바꾼 내용 읽기
        s.sync.requestSync();
      },
      onHide: () => s.sync.requestSync(),
    );
    _timer = Timer.periodic(const Duration(seconds: 30), (_) {
      final state = WidgetsBinding.instance.lifecycleState;
      if (state == null || state == AppLifecycleState.resumed) s.sync.requestSync();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => s.sync.requestSync());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _timer?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _open(String? noteId) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => EditorPage(services: s, noteId: noteId)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('메모'),
        actions: [
          SyncStatusButton(services: s),
          IconButton(
            tooltip: 'Google 연결',
            icon: const Icon(Icons.account_circle_outlined),
            onPressed: () => showAccountSheet(context, s),
          ),
          const SizedBox(width: 4),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: '새 메모',
        onPressed: () => _open(null),
        child: const Icon(Icons.add),
      ),
      body: Column(
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                child: TextField(
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: '메모 검색',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear),
                            onPressed: () => setState(_search.clear),
                          ),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(28)),
                    isDense: true,
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: ListenableBuilder(
              listenable: s.store,
              builder: (context, _) {
                final query = _search.text.trim();
                final notes = s.store.visibleNotes(query);
                return RefreshIndicator(
                  onRefresh: s.sync.requestSync,
                  child: notes.isEmpty
                      ? ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          children: [
                            SizedBox(height: MediaQuery.sizeOf(context).height * 0.2),
                            Text(
                              query.isEmpty ? '메모가 없습니다.\n＋ 버튼으로 새 메모를 만드세요.' : '찾는 메모가 없습니다.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                            ),
                          ],
                        )
                      : ListView.builder(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.fromLTRB(12, 4, 12, 96),
                          itemCount: notes.length,
                          itemBuilder: (context, i) => Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 820),
                              child: _NoteCard(note: notes[i], onTap: () => _open(notes[i].id)),
                            ),
                          ),
                        ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _NoteCard extends StatelessWidget {
  const _NoteCard({required this.note, required this.onTap});

  final Note note;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final snippet = note.snippet;
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 5),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(note.displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
              if (snippet.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(snippet,
                    maxLines: 3, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyMedium?.copyWith(color: muted)),
              ],
              if (note.attachments.isNotEmpty) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    for (final a in note.attachments.take(4))
                      Padding(padding: const EdgeInsets.only(right: 6), child: AttachmentThumb(attachment: a)),
                    if (note.attachments.length > 4)
                      Text('+${note.attachments.length - 4}', style: TextStyle(color: muted)),
                  ],
                ),
              ],
              const SizedBox(height: 6),
              Row(
                children: [
                  Text(formatDate(note.updatedAt), style: theme.textTheme.bodySmall?.copyWith(color: muted)),
                  if (note.dirty) ...[
                    const SizedBox(width: 8),
                    Text('올리기 대기', style: theme.textTheme.bodySmall?.copyWith(color: Colors.orange.shade800)),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
