import 'dart:math';

final _random = Random.secure();

/// 무작위 id (UUID v4 형식)
String uid() {
  final b = List<int>.generate(16, (_) => _random.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
      '${h.substring(16, 20)}-${h.substring(20)}';
}

String randomToken([int bytes = 32]) {
  final b = List<int>.generate(bytes, (_) => _random.nextInt(256));
  return b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
}

const _mimeByExt = <String, String>{
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'png': 'image/png',
  'gif': 'image/gif',
  'webp': 'image/webp',
  'bmp': 'image/bmp',
  'heic': 'image/heic',
  'heif': 'image/heif',
  'avif': 'image/avif',
  'mp4': 'video/mp4',
  'm4v': 'video/mp4',
  'mov': 'video/quicktime',
  'webm': 'video/webm',
  'mkv': 'video/x-matroska',
  'avi': 'video/x-msvideo',
  '3gp': 'video/3gpp',
  'mp3': 'audio/mpeg',
  'm4a': 'audio/mp4',
  'aac': 'audio/aac',
  'wav': 'audio/wav',
  'ogg': 'audio/ogg',
  'flac': 'audio/flac',
  'pdf': 'application/pdf',
  'txt': 'text/plain',
  'md': 'text/markdown',
  'csv': 'text/csv',
  'json': 'application/json',
  'zip': 'application/zip',
  'doc': 'application/msword',
  'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'xls': 'application/vnd.ms-excel',
  'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'ppt': 'application/vnd.ms-powerpoint',
  'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'hwp': 'application/x-hwp',
};

String mimeFromName(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0) return 'application/octet-stream';
  return _mimeByExt[name.substring(dot + 1).toLowerCase()] ?? 'application/octet-stream';
}

enum MediaKind { image, video, audio, file }

MediaKind kindOf(String type) {
  if (type.startsWith('image/')) return MediaKind.image;
  if (type.startsWith('video/')) return MediaKind.video;
  if (type.startsWith('audio/')) return MediaKind.audio;
  return MediaKind.file;
}

String formatSize(int bytes) {
  if (bytes < 1024) return '${bytes}B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)}KB';
  if (bytes < 1024 * 1024 * 1024) return '${(bytes / 1024 / 1024).toStringAsFixed(1)}MB';
  return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)}GB';
}

/// 오늘이면 "오후 3:04", 올해면 "12월 15일", 그 밖에는 "2025. 3. 1."
String formatDate(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final now = DateTime.now();
  if (d.year == now.year && d.month == now.month && d.day == now.day) {
    final ampm = d.hour < 12 ? '오전' : '오후';
    final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
    return '$ampm $h:${d.minute.toString().padLeft(2, '0')}';
  }
  if (d.year == now.year) return '${d.month}월 ${d.day}일';
  return '${d.year}. ${d.month}. ${d.day}.';
}

/// 파일 이름으로 쓸 수 없는 글자를 바꿉니다.
String safeFileName(String name) {
  var s = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
  if (s.isEmpty || s == '.' || s == '..') s = 'file';
  if (s.length > 120) {
    final dot = s.lastIndexOf('.');
    final ext = dot > 0 && s.length - dot <= 10 ? s.substring(dot) : '';
    s = s.substring(0, 120 - ext.length) + ext;
  }
  return s;
}

/// id를 폴더·파일 이름으로 쓸 수 있게 바꿉니다.
String safeId(String id) => id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
