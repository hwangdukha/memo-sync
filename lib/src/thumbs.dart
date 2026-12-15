import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:fc_native_video_thumbnail/fc_native_video_thumbnail.dart';
import 'package:flutter/painting.dart';
import 'package:image/image.dart' as img;

import 'util.dart';

const _maxSide = 320;

/// 첨부의 작은 JPEG 썸네일을 data URL로 만듭니다. 만들 수 없으면 null.
/// 썸네일은 메모 JSON에 함께 들어가서, 다른 기기에서 원본을 받기 전에도 목록에 보입니다.
Future<String?> makeThumb(File file, String mimeType) async {
  try {
    switch (kindOf(mimeType)) {
      case MediaKind.image:
        return await _imageThumb(file);
      case MediaKind.video:
        return await _videoThumb(file);
      default:
        return null;
    }
  } catch (_) {
    // HEIC처럼 이 기기가 못 여는 형식은 썸네일 없이 둡니다.
    return null;
  }
}

Future<String?> _imageThumb(File file) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(await file.readAsBytes());
  final descriptor = await ui.ImageDescriptor.encoded(buffer);
  final w = descriptor.width;
  final h = descriptor.height;
  final scale = (_maxSide / (w > h ? w : h)).clamp(0.0, 1.0);
  final codec = await descriptor.instantiateCodec(
    targetWidth: (w * scale).round().clamp(1, w),
    targetHeight: (h * scale).round().clamp(1, h),
  );
  final frame = await codec.getNextFrame();
  final image = frame.image;
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return null;
    final pic = img.Image.fromBytes(
      width: image.width,
      height: image.height,
      bytes: data.buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    return _dataUrl(img.encodeJpg(pic, quality: 70));
  } finally {
    image.dispose();
    codec.dispose();
    descriptor.dispose();
    buffer.dispose();
  }
}

Future<String?> _videoThumb(File file) async {
  final bytes = await FcNativeVideoThumbnail().saveThumbnailToBytes(
    srcFile: file.path,
    width: _maxSide,
    height: _maxSide,
    format: 'jpeg',
    quality: 70,
  );
  return bytes == null ? null : _dataUrl(bytes);
}

String _dataUrl(List<int> jpeg) => 'data:image/jpeg;base64,${base64Encode(jpeg)}';

final _cache = <String, MemoryImage>{};

/// 썸네일 data URL을 화면에 그릴 이미지로 바꿉니다. (같은 썸네일은 한 번만 해석)
ImageProvider? thumbImage(String? dataUrl) {
  if (dataUrl == null) return null;
  final comma = dataUrl.indexOf(',');
  if (comma < 0) return null;
  final cached = _cache[dataUrl];
  if (cached != null) return cached;
  try {
    final image = MemoryImage(Uint8List.fromList(base64Decode(dataUrl.substring(comma + 1))));
    if (_cache.length > 500) _cache.clear();
    return _cache[dataUrl] = image;
  } catch (_) {
    return null;
  }
}
