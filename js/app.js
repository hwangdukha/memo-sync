// 화면 동작
import { db, isAttachmentUsedElsewhere } from './db.js';
import * as drive from './drive.js';
import * as sync from './sync.js';
import { makeThumb, kindOf, iconOf, formatSize } from './media.js';

const $ = (id) => document.getElementById(id);
function el(tag, cls, text) {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text != null) e.textContent = text;
  return e;
}

let current = null;   // 편집 중인 메모
let changed = false;  // 편집 화면에 아직 저장하지 않은 변경이 있음
let saving = false;
let saveTimer = null;
let viewing = null;   // 보고 있는 첨부 { att, url }

// ---------------- 공통 ----------------

let toastTimer = null;
function toast(message, ms = 2800) {
  const t = $('toast');
  t.textContent = message;
  t.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { t.hidden = true; }, ms);
}

function formatDate(ms) {
  const d = new Date(ms);
  const now = new Date();
  if (d.toDateString() === now.toDateString()) {
    return d.toLocaleTimeString('ko-KR', { hour: '2-digit', minute: '2-digit' });
  }
  if (d.getFullYear() === now.getFullYear()) {
    return d.toLocaleDateString('ko-KR', { month: 'long', day: 'numeric' });
  }
  return d.toLocaleDateString('ko-KR');
}

function noteTitle(n) {
  return n.title.trim()
    || n.body.trim().split('\n')[0].slice(0, 60)
    || (n.attachments.length ? '첨부 메모' : '제목 없음');
}

function noteSnippet(n) {
  const body = n.body.trim();
  if (n.title.trim()) return body.slice(0, 300);
  return body.split('\n').slice(1).join('\n').trim().slice(0, 300);
}

// ---------------- 목록 ----------------

async function renderList() {
  const q = $('search').value.trim().toLowerCase();
  const notes = (await db.allNotes())
    .filter((n) => !n.deleted)
    .filter((n) => !q || `${n.title}\n${n.body}\n${n.attachments.map((a) => a.name).join(' ')}`.toLowerCase().includes(q))
    .sort((a, b) => b.updatedAt - a.updatedAt);

  const cards = notes.map((n) => {
    const card = el('article', 'card');
    card.append(el('h2', null, noteTitle(n)));
    const snippet = noteSnippet(n);
    if (snippet) card.append(el('p', null, snippet));

    if (n.attachments.length) {
      const thumbs = el('div', 'thumbs');
      for (const a of n.attachments.slice(0, 4)) {
        if (a.thumb) {
          const img = el('img', 't');
          img.src = a.thumb;
          img.alt = a.name;
          img.loading = 'lazy';
          thumbs.append(img);
        } else {
          thumbs.append(el('div', 't', iconOf(a.type)));
        }
      }
      if (n.attachments.length > 4) thumbs.append(el('span', 'more', `+${n.attachments.length - 4}`));
      card.append(thumbs);
    }

    const meta = el('div', 'meta');
    meta.append(el('span', null, formatDate(n.updatedAt)));
    if (n.dirty) meta.append(el('span', 'pending', '올리기 대기'));
    card.append(meta);
    card.addEventListener('click', () => openEditor(n.id));
    return card;
  });

  $('list').replaceChildren(...cards);
  $('empty').hidden = notes.length > 0 || !!q;
}

// ---------------- 편집 ----------------

function newNote() {
  const now = Date.now();
  return {
    id: sync.uid(), title: '', body: '', attachments: [],
    createdAt: now, updatedAt: now, deleted: false,
    dirty: false, driveId: null, syncedAt: 0, removedMedia: [],
  };
}

async function openEditor(id) {
  if (id) {
    const note = await db.getNote(id);
    if (!note || note.deleted) return renderList();
    current = { ...note, removedMedia: [] };
  } else {
    current = newNote();
  }
  changed = false;
  $('titleInput').value = current.title;
  $('bodyInput').value = current.body;
  renderAttachments();
  renderEditorInfo();
  $('editor').hidden = false;
  history.pushState({ layer: 'editor' }, '');
  if (!id) $('bodyInput').focus();
}

async function closeEditor() {
  await saveCurrent();
  current = null;
  $('editor').hidden = true;
  $('dropHint').hidden = true;
  renderList();
}

function renderEditorInfo() {
  if (!current) return;
  const parts = [];
  if (current.syncedAt || current.dirty) parts.push(`수정 ${formatDate(current.updatedAt)}`);
  if (current.dirty) parts.push('올리기 대기');
  $('editorInfo').textContent = parts.join(' · ');
}

function markChanged() {
  changed = true;
  clearTimeout(saveTimer);
  saveTimer = setTimeout(saveCurrent, 700);
}

async function saveCurrent() {
  clearTimeout(saveTimer);
  saveTimer = null;
  if (!current || !changed) return;
  changed = false;
  saving = true;
  try {
    const title = $('titleInput').value;
    const body = $('bodyInput').value;
    const stored = await db.getNote(current.id);
    const isEmpty = !title.trim() && !body.trim() && current.attachments.length === 0;
    if (!stored && isEmpty) return; // 빈 새 메모는 저장하지 않음

    // 편집하는 동안 동기화가 기록한 값(Drive id 등)을 살려서 합칩니다.
    const storedAtts = new Map((stored?.attachments || []).map((a) => [a.id, a]));
    const note = {
      ...(stored || current),
      title,
      body,
      attachments: current.attachments.map((a) => ({
        ...a, driveId: a.driveId || storedAtts.get(a.id)?.driveId || null,
      })),
      removedMedia: [...new Set([...(stored?.removedMedia || []), ...(current.removedMedia || [])])],
      deleted: false,
      updatedAt: Date.now(),
      dirty: true,
    };
    await db.putNote(note);
    current = { ...note, removedMedia: [] };
    renderEditorInfo();
    sync.requestSyncSoon();
  } finally {
    saving = false;
  }
}

// 동기화로 바뀐 내용을 열려 있는 편집 화면에 반영합니다.
async function refreshCurrentFromDb() {
  if (!current || $('editor').hidden || saving || saveTimer) return;
  const stored = await db.getNote(current.id);
  if (!stored || !current || stored.id !== current.id) return;

  if (stored.deleted) {
    if (!changed) {
      current = null;
      toast('다른 기기에서 삭제된 메모입니다.');
      history.back();
    }
    return;
  }

  if (changed) {
    // 입력 중이면 글은 그대로 두고 첨부의 Drive id만 받아 둡니다.
    const byId = new Map(stored.attachments.map((a) => [a.id, a]));
    current.attachments = current.attachments.map((a) => ({ ...a, driveId: a.driveId || byId.get(a.id)?.driveId || null }));
  } else {
    if (stored.updatedAt > current.updatedAt) {
      $('titleInput').value = stored.title;
      $('bodyInput').value = stored.body;
    }
    current = { ...stored, removedMedia: [] };
  }
  renderAttachments();
  renderEditorInfo();
}

async function deleteCurrent() {
  if (!current) return;
  if (!confirm('이 메모를 삭제할까요?\n모든 기기에서 삭제됩니다.')) return;
  clearTimeout(saveTimer);
  saveTimer = null;
  changed = false;

  const stored = await db.getNote(current.id);
  const atts = stored ? stored.attachments : current.attachments;
  for (const a of atts) {
    if (!(await isAttachmentUsedElsewhere(a.id, current.id))) await db.deleteBlob(a.id);
  }
  if (stored) {
    const driveIds = stored.attachments.map((a) => a.driveId).filter(Boolean);
    const neverUploaded = !stored.driveId && driveIds.length === 0;
    await db.putNote({
      ...stored,
      deleted: true, title: '', body: '', attachments: [],
      removedMedia: [...new Set([...(stored.removedMedia || []), ...driveIds])],
      updatedAt: Date.now(),
      dirty: !neverUploaded,
    });
    sync.requestSyncSoon(300);
  }
  current = null;
  history.back();
}

// ---------------- 첨부 ----------------

function renderAttachments() {
  if (!current) return;
  const items = current.attachments.map((att) => {
    const b = el('button', 'att');
    b.type = 'button';
    b.title = `${att.name} (${formatSize(att.size)})`;
    if (att.thumb) {
      const img = el('img');
      img.src = att.thumb;
      img.alt = att.name;
      b.append(img);
    } else {
      b.append(el('span', 'icon', iconOf(att.type)), el('span', 'name', att.name));
    }
    if (kindOf(att.type) === 'video') b.append(el('span', 'badge', '▶ 영상'));
    if (!att.driveId) {
      const dot = el('span', 'dot');
      dot.title = '아직 Drive에 올리지 않음';
      b.append(dot);
    }
    b.addEventListener('click', () => openViewer(att));
    return b;
  });
  $('attachments').replaceChildren(...items);
}

async function addFiles(fileList) {
  if (!current) return;
  const files = [...fileList];
  if (!files.length) return;
  toast(`첨부 ${files.length}개 추가 중…`, 60_000);
  try {
    for (const f of files) {
      const ext = (f.type.split('/')[1] || 'bin').split(';')[0];
      const att = {
        id: sync.uid(),
        name: f.name || `붙여넣기-${Date.now()}.${ext}`,
        type: f.type || 'application/octet-stream',
        size: f.size,
        thumb: await makeThumb(f),
        driveId: null,
      };
      await db.putBlob(att.id, f);
      current.attachments.push(att);
    }
    renderAttachments();
    changed = true;
    await saveCurrent();
    toast(`첨부 ${files.length}개를 추가했습니다.`);
  } catch (e) {
    console.error(e);
    toast(`첨부하지 못했습니다: ${e.message}`);
  }
}

async function openViewer(att) {
  viewing = { att, url: null };
  const content = $('viewerContent');
  content.replaceChildren(el('p', null, '불러오는 중…'));
  $('viewerDownload').hidden = true;
  $('viewer').hidden = false;
  history.pushState({ layer: 'viewer' }, '');
  try {
    const blob = await sync.getAttachmentBlob(att);
    if (viewing?.att !== att) return;
    const url = URL.createObjectURL(blob);
    viewing.url = url;
    let node;
    const kind = kindOf(att.type);
    if (kind === 'image') {
      node = el('img');
      node.alt = att.name;
    } else if (kind === 'video') {
      node = el('video');
      node.controls = true;
      node.playsInline = true;
      node.autoplay = true;
    } else if (kind === 'audio') {
      node = el('audio');
      node.controls = true;
    } else {
      node = el('p', null, `${att.name} (${formatSize(att.size)})`);
    }
    if (kind !== 'file') node.src = url;
    content.replaceChildren(node);
    const dl = $('viewerDownload');
    dl.href = url;
    dl.download = att.name;
    dl.hidden = false;
  } catch (e) {
    if (viewing?.att === att) content.replaceChildren(el('p', null, e.message));
  }
}

function closeViewer() {
  if (viewing?.url) URL.revokeObjectURL(viewing.url);
  viewing = null;
  $('viewerContent').replaceChildren();
  $('viewer').hidden = true;
}

async function removeViewingAttachment() {
  if (!viewing || !current) return;
  if (!confirm('이 첨부를 삭제할까요?')) return;
  const att = viewing.att;
  const stored = await db.getNote(current.id);
  const driveId = att.driveId || stored?.attachments.find((a) => a.id === att.id)?.driveId;
  current.attachments = current.attachments.filter((a) => a.id !== att.id);
  if (driveId) current.removedMedia = [...(current.removedMedia || []), driveId];
  if (!(await isAttachmentUsedElsewhere(att.id, current.id))) await db.deleteBlob(att.id);
  changed = true;
  await saveCurrent();
  renderAttachments();
  history.back();
}

// ---------------- 동기화 상태 · 연결 ----------------

let lastSync = 0;

async function renderStatus() {
  const s = sync.getState();
  const btn = $('syncStatus');
  const pending = (await db.allNotes()).filter((n) => n.dirty).length;
  if (s.status === 'idle') lastSync = (await db.getMeta('lastSync')) || lastSync;

  let text;
  let cls;
  switch (s.status) {
    case 'syncing':
      text = `동기화 중… ${sync.getProgressText()}`.trim(); cls = 'busy'; break;
    case 'offline':
      text = pending ? `오프라인 · 대기 ${pending}` : '오프라인'; cls = 'warn'; break;
    case 'unconfigured':
      text = '설정 필요'; cls = 'err'; break;
    case 'signedout':
      text = drive.hasConnectedBefore() ? '연결 만료 · 눌러서 다시 연결' : '연결 안 됨'; cls = 'warn'; break;
    case 'error':
      text = '동기화 오류'; cls = 'err'; break;
    default:
      if (pending) { text = `올리기 대기 ${pending}`; cls = 'warn'; }
      else { text = lastSync ? `동기화됨 ${formatDate(lastSync)}` : '동기화됨'; cls = 'ok'; }
  }
  btn.textContent = text;
  btn.title = s.message || '눌러서 지금 동기화';
  btn.className = `status ${cls}`;
}

function renderAuth() {
  const b = $('authBtn');
  if (drive.isSignedIn()) {
    b.textContent = '연결됨';
    b.classList.remove('primary');
    b.title = '눌러서 Google 연결 끊기';
  } else {
    b.textContent = drive.hasConnectedBefore() ? '다시 연결' : 'Google 연결';
    b.classList.add('primary');
    b.title = '';
  }
}

async function doSignIn() {
  try {
    await drive.signIn();
    toast('Google Drive에 연결되었습니다.');
    sync.requestSync();
  } catch (e) {
    toast(e.message);
  }
}

async function onAuthButton() {
  if (!drive.isSignedIn()) return doSignIn();
  if (!confirm('Google 연결을 끊을까요?\n이 기기의 메모는 그대로 남고, 다시 연결하면 이어서 동기화됩니다.')) return;
  drive.signOut();
  await sync.resetSyncState();
  sync.requestSync();
  renderList();
}

function onStatusButton() {
  const s = sync.getState();
  if (s.status === 'signedout') return doSignIn();
  if (s.status === 'unconfigured') return toast('config.js에 Google 클라이언트 ID를 넣어야 동기화됩니다. README.md를 참고하세요.', 5000);
  if (s.status === 'error') toast(s.message, 5000);
  sync.requestSync();
}

// ---------------- 시작 ----------------

function bindEvents() {
  $('search').addEventListener('input', renderList);
  $('newBtn').addEventListener('click', () => openEditor(null));
  $('backBtn').addEventListener('click', () => history.back());
  $('deleteBtn').addEventListener('click', deleteCurrent);
  $('titleInput').addEventListener('input', markChanged);
  $('bodyInput').addEventListener('input', markChanged);
  $('fileInput').addEventListener('change', (e) => {
    addFiles(e.target.files);
    e.target.value = '';
  });
  $('viewerClose').addEventListener('click', () => history.back());
  $('viewerRemove').addEventListener('click', removeViewingAttachment);
  $('authBtn').addEventListener('click', onAuthButton);
  $('syncStatus').addEventListener('click', onStatusButton);

  // 안드로이드 뒤로 가기 버튼 · 브라우저 뒤로 가기
  window.addEventListener('popstate', () => {
    if (!$('viewer').hidden) closeViewer();
    else if (!$('editor').hidden) closeEditor();
  });

  // PC: 붙여넣기와 끌어다 놓기로 첨부
  document.addEventListener('paste', (e) => {
    if (!current || $('editor').hidden || !$('viewer').hidden) return;
    const files = [...(e.clipboardData?.files || [])];
    if (files.length) {
      e.preventDefault();
      addFiles(files);
    }
  });
  const editor = $('editor');
  editor.addEventListener('dragover', (e) => {
    if (![...e.dataTransfer.types].includes('Files')) return;
    e.preventDefault();
    $('dropHint').hidden = false;
  });
  editor.addEventListener('dragleave', (e) => {
    if (!e.relatedTarget || !editor.contains(e.relatedTarget)) $('dropHint').hidden = true;
  });
  editor.addEventListener('drop', (e) => {
    e.preventDefault();
    $('dropHint').hidden = true;
    addFiles(e.dataTransfer.files);
  });
  // 편집 화면 밖에 파일을 떨어뜨려도 페이지가 바뀌지 않게 막음
  window.addEventListener('dragover', (e) => e.preventDefault());
  window.addEventListener('drop', (e) => e.preventDefault());

  // 동기화 시점: 화면으로 돌아올 때, 인터넷이 다시 될 때, 열려 있는 동안 30초마다
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'visible') sync.requestSync();
    else saveCurrent().then(() => sync.requestSync());
  });
  window.addEventListener('pagehide', () => { saveCurrent(); });
  window.addEventListener('online', () => sync.requestSync());
  window.addEventListener('offline', () => sync.requestSync());
  setInterval(() => {
    if (document.visibilityState === 'visible') sync.requestSync();
  }, 30_000);
}

async function init() {
  if ('serviceWorker' in navigator) {
    navigator.serviceWorker.register('sw.js').catch((e) => console.warn('서비스 워커 등록 실패', e));
  }
  // 브라우저가 저장 공간이 부족할 때 이 앱 데이터를 지우지 않도록 요청
  navigator.storage?.persist?.().catch(() => {});

  bindEvents();
  sync.onState((s) => {
    renderStatus();
    renderAuth();
    if (s.status !== 'syncing') {
      renderList();
      refreshCurrentFromDb();
    }
  });
  sync.onNotesChanged(() => {
    renderList();
    refreshCurrentFromDb();
  });
  drive.onAuthChange(() => {
    renderAuth();
    renderStatus();
  });

  await renderList();
  sync.requestSync();
}

init();
