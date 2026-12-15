// 앱 파일을 캐시해 두어 오프라인에서도 열리게 합니다.
// 인터넷이 되면 항상 새 파일을 먼저 받으므로(네트워크 우선) 배포한 수정이 바로 반영됩니다.
const CACHE = 'memo-sync-v1';
const SHELL = [
  './',
  'index.html',
  'style.css',
  'config.js',
  'manifest.webmanifest',
  'icon.svg',
  'icon-192.png',
  'icon-512.png',
  'js/app.js',
  'js/db.js',
  'js/drive.js',
  'js/sync.js',
  'js/media.js',
];

self.addEventListener('install', (e) => {
  e.waitUntil(caches.open(CACHE).then((c) => c.addAll(SHELL)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', (e) => {
  e.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('fetch', (e) => {
  const url = new URL(e.request.url);
  // Google 로그인·Drive 요청은 건드리지 않습니다.
  if (e.request.method !== 'GET' || url.origin !== self.location.origin) return;
  e.respondWith(
    fetch(e.request)
      .then((res) => {
        if (res.ok) {
          const copy = res.clone();
          caches.open(CACHE).then((c) => c.put(e.request, copy));
        }
        return res;
      })
      .catch(() =>
        caches.match(e.request, { ignoreSearch: true })
          .then((r) => r || caches.match('index.html'))
      )
  );
});
