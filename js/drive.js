// Google 로그인과 Drive API.
// Drive의 앱 전용 숨김 폴더(appDataFolder)만 씁니다. 이 앱은 사용자의 다른 Drive 파일을 볼 수 없습니다.

const SCOPE = 'https://www.googleapis.com/auth/drive.appdata';
const API = 'https://www.googleapis.com/drive/v3';
const UPLOAD = 'https://www.googleapis.com/upload/drive/v3';
const TOKEN_KEY = 'memo.token';
const CONNECTED_KEY = 'memo.connected';
const CHUNK = 8 * 1024 * 1024;           // 이어 올리기 조각 크기 (256KB의 배수여야 함)
const SIMPLE_LIMIT = 5 * 1024 * 1024;    // 이보다 작은 파일은 한 번에 올림

export class AuthError extends Error {}
export class DriveError extends Error {
  constructor(status, message) { super(message); this.status = status; }
}

let token = loadToken();
let tokenClient = null;
let pending = null; // 진행 중인 로그인 요청의 { resolve, reject }
const listeners = new Set();

function loadToken() {
  try { return JSON.parse(localStorage.getItem(TOKEN_KEY)); } catch { return null; }
}
function saveToken() {
  if (token) localStorage.setItem(TOKEN_KEY, JSON.stringify(token));
  else localStorage.removeItem(TOKEN_KEY);
}
function emit() { listeners.forEach((fn) => fn(isSignedIn())); }

export function onAuthChange(fn) { listeners.add(fn); }
export function isSignedIn() { return !!token && token.expiresAt > Date.now() + 30_000; }
export function hasConnectedBefore() { return localStorage.getItem(CONNECTED_KEY) === '1'; }
export function isConfigured() { return !!window.MEMO_CONFIG?.clientId; }

function waitForGis() {
  return new Promise((resolve, reject) => {
    const start = Date.now();
    (function check() {
      if (window.google?.accounts?.oauth2) resolve();
      else if (Date.now() - start > 15_000) reject(new Error('Google 로그인 스크립트를 불러오지 못했습니다. 인터넷 연결을 확인하세요.'));
      else setTimeout(check, 100);
    })();
  });
}

// 버튼 클릭 같은 사용자 동작 안에서 불러야 팝업이 막히지 않습니다.
export async function signIn() {
  if (!isConfigured()) throw new Error('config.js에 clientId를 넣어야 합니다. README.md를 참고하세요.');
  await waitForGis();
  if (!tokenClient) {
    tokenClient = google.accounts.oauth2.initTokenClient({
      client_id: window.MEMO_CONFIG.clientId,
      scope: SCOPE,
      callback: (resp) => {
        const p = pending; pending = null;
        if (!p) return;
        if (resp.error) return p.reject(new Error(resp.error_description || resp.error));
        if (!google.accounts.oauth2.hasGrantedAllScopes(resp, SCOPE)) {
          return p.reject(new Error('Drive 접근 권한을 허용해야 동기화할 수 있습니다.'));
        }
        token = { accessToken: resp.access_token, expiresAt: Date.now() + Number(resp.expires_in) * 1000 };
        saveToken();
        localStorage.setItem(CONNECTED_KEY, '1');
        emit();
        p.resolve();
      },
      error_callback: (err) => {
        const p = pending; pending = null;
        if (p) p.reject(new Error(err.type === 'popup_closed' ? '로그인 창이 닫혔습니다.' : (err.message || '로그인에 실패했습니다.')));
      },
    });
  }
  return new Promise((resolve, reject) => {
    pending = { resolve, reject };
    tokenClient.requestAccessToken({ prompt: hasConnectedBefore() ? '' : 'consent' });
  });
}

export function signOut() {
  if (token && window.google?.accounts?.oauth2) {
    try { google.accounts.oauth2.revoke(token.accessToken, () => {}); } catch { /* 무시 */ }
  }
  token = null;
  saveToken();
  localStorage.removeItem(CONNECTED_KEY);
  emit();
}

async function api(url, options = {}) {
  if (!isSignedIn()) throw new AuthError('Google 연결이 필요합니다.');
  const res = await fetch(url, {
    ...options,
    headers: { ...(options.headers || {}), Authorization: `Bearer ${token.accessToken}` },
  });
  if (res.status === 401) {
    token = null; saveToken(); emit();
    throw new AuthError('Google 연결이 만료되었습니다.');
  }
  if (!res.ok && res.status !== 308) {
    let detail = '';
    try { detail = (await res.json())?.error?.message || ''; } catch { /* 무시 */ }
    throw new DriveError(res.status, `Drive 오류 ${res.status}${detail ? ': ' + detail : ''}`);
  }
  return res;
}

// ---- 목록과 변경 내역 ----

export async function listFiles(query) {
  const files = [];
  let pageToken = '';
  do {
    const params = new URLSearchParams({
      spaces: 'appDataFolder',
      q: query,
      pageSize: '1000',
      fields: 'nextPageToken, files(id, name, appProperties)',
    });
    if (pageToken) params.set('pageToken', pageToken);
    const data = await (await api(`${API}/files?${params}`)).json();
    files.push(...(data.files || []));
    pageToken = data.nextPageToken || '';
  } while (pageToken);
  return files;
}

export async function getStartPageToken() {
  const data = await (await api(`${API}/changes/startPageToken`)).json();
  return data.startPageToken;
}

export async function listChanges(pageToken) {
  const changes = [];
  let token = pageToken;
  let newStartPageToken = null;
  while (token) {
    const params = new URLSearchParams({
      pageToken: token,
      spaces: 'appDataFolder',
      pageSize: '1000',
      fields: 'nextPageToken, newStartPageToken, changes(fileId, removed, file(id, name, trashed, appProperties))',
    });
    const data = await (await api(`${API}/changes?${params}`)).json();
    changes.push(...(data.changes || []));
    if (data.newStartPageToken) newStartPageToken = data.newStartPageToken;
    token = data.nextPageToken || null;
  }
  return { changes, newStartPageToken };
}

// ---- 내려받기 ----

export async function downloadJson(fileId) {
  return (await api(`${API}/files/${fileId}?alt=media`)).json();
}

export async function downloadBlob(fileId) {
  return (await api(`${API}/files/${fileId}?alt=media`)).blob();
}

// ---- 올리기 ----

function multipartBody(metadata, content, contentType) {
  const boundary = 'memo' + Math.random().toString(36).slice(2);
  const body = new Blob([
    `--${boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n`,
    JSON.stringify(metadata),
    `\r\n--${boundary}\r\nContent-Type: ${contentType}\r\n\r\n`,
    content,
    `\r\n--${boundary}--`,
  ]);
  return { body, type: `multipart/related; boundary=${boundary}` };
}

export async function createJson(name, obj, appProperties) {
  const { body, type } = multipartBody(
    { name, parents: ['appDataFolder'], appProperties, mimeType: 'application/json' },
    JSON.stringify(obj), 'application/json');
  const res = await api(`${UPLOAD}/files?uploadType=multipart&fields=id`, {
    method: 'POST', headers: { 'Content-Type': type }, body,
  });
  return (await res.json()).id;
}

export async function updateJson(fileId, obj, appProperties) {
  const { body, type } = multipartBody({ appProperties }, JSON.stringify(obj), 'application/json');
  await api(`${UPLOAD}/files/${fileId}?uploadType=multipart&fields=id`, {
    method: 'PATCH', headers: { 'Content-Type': type }, body,
  });
}

// 첨부 파일 올리기. 큰 파일은 조각으로 나눠 올립니다. onProgress(0~1)
export async function uploadBlob(name, blob, appProperties, onProgress) {
  const contentType = blob.type || 'application/octet-stream';
  const metadata = { name, parents: ['appDataFolder'], appProperties };

  if (blob.size <= SIMPLE_LIMIT) {
    const { body, type } = multipartBody(metadata, blob, contentType);
    const res = await api(`${UPLOAD}/files?uploadType=multipart&fields=id`, {
      method: 'POST', headers: { 'Content-Type': type }, body,
    });
    onProgress?.(1);
    return (await res.json()).id;
  }

  const init = await api(`${UPLOAD}/files?uploadType=resumable&fields=id`, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json; charset=UTF-8',
      'X-Upload-Content-Type': contentType,
      'X-Upload-Content-Length': String(blob.size),
    },
    body: JSON.stringify(metadata),
  });
  const session = init.headers.get('Location');
  if (!session) throw new Error('Drive 업로드를 시작하지 못했습니다.');

  let start = 0;
  while (start < blob.size) {
    const end = Math.min(start + CHUNK, blob.size);
    const res = await api(session, {
      method: 'PUT',
      headers: { 'Content-Range': `bytes ${start}-${end - 1}/${blob.size}` },
      body: blob.slice(start, end),
    });
    onProgress?.(end / blob.size);
    if (res.status === 200 || res.status === 201) return (await res.json()).id;
    // 308: 다음 조각을 계속 보냄. Range 헤더가 보이면 서버가 받은 위치에서 이어 갑니다.
    const range = res.headers.get('Range');
    start = range ? Number(range.split('-')[1]) + 1 : end;
  }
  throw new Error('Drive 업로드가 끝나지 않았습니다.');
}

export async function deleteFile(fileId) {
  try {
    await api(`${API}/files/${fileId}`, { method: 'DELETE' });
  } catch (e) {
    if (!(e instanceof DriveError && e.status === 404)) throw e;
  }
}
