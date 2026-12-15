// 첨부 미리보기(작은 JPEG 썸네일) 만들기.
// 썸네일은 메모 JSON에 함께 들어가서, 다른 기기에서 원본을 받기 전에도 목록에 보입니다.

const MAX = 320;

function draw(source, w, h) {
  const scale = Math.min(1, MAX / Math.max(w, h));
  const canvas = document.createElement('canvas');
  canvas.width = Math.max(1, Math.round(w * scale));
  canvas.height = Math.max(1, Math.round(h * scale));
  canvas.getContext('2d').drawImage(source, 0, 0, canvas.width, canvas.height);
  return canvas.toDataURL('image/jpeg', 0.7);
}

async function imageThumb(file) {
  const bmp = await createImageBitmap(file);
  try { return draw(bmp, bmp.width, bmp.height); } finally { bmp.close?.(); }
}

function videoThumb(file) {
  return new Promise((resolve) => {
    const url = URL.createObjectURL(file);
    const video = document.createElement('video');
    let done = false;
    const finish = (value) => {
      if (done) return;
      done = true;
      URL.revokeObjectURL(url);
      video.removeAttribute('src');
      video.load();
      resolve(value);
    };
    video.muted = true;
    video.playsInline = true;
    video.preload = 'metadata';
    video.onloadedmetadata = () => {
      video.currentTime = Math.min(1, (video.duration || 0) / 2);
    };
    video.onseeked = () => {
      try { finish(draw(video, video.videoWidth, video.videoHeight)); } catch { finish(null); }
    };
    video.onerror = () => finish(null);
    setTimeout(() => finish(null), 8000);
    video.src = url;
  });
}

export async function makeThumb(file) {
  try {
    if (file.type.startsWith('image/')) return await imageThumb(file);
    if (file.type.startsWith('video/')) return await videoThumb(file);
  } catch {
    // HEIC처럼 브라우저가 못 여는 형식은 썸네일 없이 둡니다.
  }
  return null;
}

export function kindOf(type = '') {
  if (type.startsWith('image/')) return 'image';
  if (type.startsWith('video/')) return 'video';
  if (type.startsWith('audio/')) return 'audio';
  return 'file';
}

export function iconOf(type) {
  return { image: '🖼', video: '🎬', audio: '🎵', file: '📄' }[kindOf(type)];
}

export function formatSize(bytes = 0) {
  if (bytes < 1024) return `${bytes}B`;
  if (bytes < 1024 ** 2) return `${(bytes / 1024).toFixed(0)}KB`;
  if (bytes < 1024 ** 3) return `${(bytes / 1024 ** 2).toFixed(1)}MB`;
  return `${(bytes / 1024 ** 3).toFixed(2)}GB`;
}
