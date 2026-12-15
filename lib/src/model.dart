import 'util.dart';

/// 메모에 붙은 첨부 하나.
class Attachment {
  Attachment({
    required this.id,
    required this.name,
    required this.type,
    required this.size,
    this.thumb,
    this.driveId,
  });

  final String id;
  final String name;
  final String type;
  final int size;

  /// 작은 JPEG 썸네일 (data:image/jpeg;base64,...). 메모와 함께 동기화됩니다.
  final String? thumb;

  /// Drive에 올라간 원본 파일 id. 아직 안 올렸으면 null.
  String? driveId;

  MediaKind get kind => kindOf(type);

  factory Attachment.fromJson(Map<String, dynamic> j) => Attachment(
        id: j['id'] as String,
        name: (j['name'] as String?) ?? '첨부',
        type: (j['type'] as String?) ?? 'application/octet-stream',
        size: (j['size'] as num?)?.toInt() ?? 0,
        thumb: j['thumb'] as String?,
        driveId: j['driveId'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'type': type,
        'size': size,
        'thumb': thumb,
        'driveId': driveId,
      };

  Attachment copy() => Attachment.fromJson(toJson());
}

/// 메모 하나.
///
/// Drive에는 [toRemoteJson] 형태로 올라가고(`note-<id>.json`),
/// 이 기기에는 동기화 상태까지 담은 [toLocalJson] 형태로 저장됩니다.
class Note {
  Note({
    required this.id,
    this.title = '',
    this.body = '',
    required this.createdAt,
    required this.updatedAt,
    this.deleted = false,
    List<Attachment>? attachments,
    this.dirty = false,
    this.driveId,
    this.syncedAt = 0,
    List<String>? removedMedia,
  })  : attachments = attachments ?? [],
        removedMedia = removedMedia ?? [];

  final String id;
  String title;
  String body;
  int createdAt;
  int updatedAt;
  bool deleted;
  List<Attachment> attachments;

  // ---- 이 기기에서만 쓰는 값 ----

  /// Drive에 아직 올리지 않은 변경이 있음
  bool dirty;

  /// Drive에 있는 메모 JSON 파일 id
  String? driveId;

  /// 마지막으로 Drive와 맞춘 버전의 updatedAt
  int syncedAt;

  /// Drive에서 지워야 할 첨부 파일 id 목록
  List<String> removedMedia;

  factory Note.create() {
    final now = DateTime.now().millisecondsSinceEpoch;
    return Note(id: uid(), createdAt: now, updatedAt: now);
  }

  Map<String, dynamic> toRemoteJson() => {
        'id': id,
        'title': title,
        'body': body,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
        'deleted': deleted,
        'attachments': attachments.map((a) => a.toJson()).toList(),
      };

  Map<String, dynamic> toLocalJson() => {
        ...toRemoteJson(),
        'dirty': dirty,
        'driveId': driveId,
        'syncedAt': syncedAt,
        'removedMedia': removedMedia,
      };

  factory Note.fromLocalJson(Map<String, dynamic> j) {
    final n = Note.fromRemote(j, j['driveId'] as String?);
    n.dirty = (j['dirty'] as bool?) ?? false;
    n.syncedAt = (j['syncedAt'] as num?)?.toInt() ?? 0;
    n.removedMedia = ((j['removedMedia'] as List?) ?? const []).cast<String>().toList();
    return n;
  }

  /// Drive에서 받은 메모. 받은 그대로이므로 깨끗한(dirty 아님) 상태입니다.
  factory Note.fromRemote(Map<String, dynamic> j, String? fileId) {
    final updatedAt = (j['updatedAt'] as num?)?.toInt() ?? 0;
    return Note(
      id: j['id'] as String,
      title: (j['title'] as String?) ?? '',
      body: (j['body'] as String?) ?? '',
      createdAt: (j['createdAt'] as num?)?.toInt() ?? updatedAt,
      updatedAt: updatedAt,
      deleted: (j['deleted'] as bool?) ?? false,
      attachments: ((j['attachments'] as List?) ?? const [])
          .map((a) => Attachment.fromJson((a as Map).cast<String, dynamic>()))
          .toList(),
      driveId: fileId,
      syncedAt: updatedAt,
    );
  }

  Note copy() => Note.fromLocalJson(toLocalJson());

  /// 목록에 보일 제목
  String get displayTitle {
    final t = title.trim();
    if (t.isNotEmpty) return t;
    final first = body.trim().split('\n').first.trim();
    if (first.isNotEmpty) return first.length > 60 ? first.substring(0, 60) : first;
    return attachments.isNotEmpty ? '첨부 메모' : '제목 없음';
  }

  /// 목록에 보일 본문 일부
  String get snippet {
    final b = body.trim();
    final text = title.trim().isNotEmpty ? b : b.split('\n').skip(1).join('\n').trim();
    return text.length > 300 ? text.substring(0, 300) : text;
  }

  bool matches(String query) {
    if (query.isEmpty) return true;
    final q = query.toLowerCase();
    return title.toLowerCase().contains(q) ||
        body.toLowerCase().contains(q) ||
        attachments.any((a) => a.name.toLowerCase().contains(q));
  }
}
