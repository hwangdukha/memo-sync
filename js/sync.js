// Drive와 이 기기의 메모를 맞추는 로직.
//
// Drive(appDataFolder) 구성:
//   note-<메모id>.json   메모 하나당 파일 하나. appProperties: { kind: 'note', noteId, updatedAt }
//   media-<첨부id>       첨부 원본.          appProperties: { kind: 'media', attId, noteId }
//
// 한 번의 동기화 = 받기(pull) → 올리기(push)
// 충돌(두 기기가 같은 메모를 각각 고침): 나중에 고친 쪽이 원래 메모가 되고,
// 다른 쪽은 "(충돌 사본)" 메모로 남겨 내용이 사라지지 않게 합니다.

import { db, isDriveMediaUsedElsewhere } from './db.js';
import * as drive from './drive.js';

const listeners = { state: new Set(), notes: new Set() };
let state = { status: 'idle', message: '' };
let running = null;
let again = false;

export function onState(fn) { listeners.state.add(fn); fn(state); }
export function onNotesChanged(fn) { listeners.notes.add(fn); }
function setState(status, message = '') {
  state = { status, message };
  listeners.state.forEach((fn) => fn(state));
}
function notesChanged() { listeners.notes.forEach((fn) => fn()); }

export function getState() { return state; }

export function uid() {
  if (crypto.randomUUID) return crypto.randomUUID();
  return Date.now().toString(36) + Math.random().toString(36).slice(2, 10);
}

// 동기화 요청. 이미 도는 중이면 끝난 뒤 한 번 더 돕니다.
export function requestSync() {
  if (running) { again = true; return running; }
  running = (async () => {
    try {
      do { again = false; await syncOnce(); } while (again);
    } finally {
      running = null;
    }
  })();
  return running;
}

let soonTimer = null;
export function requestSyncSoon(delay = 1500) {
  clearTimeout(soonTimer);
  soonTimer = setTimeout(requestSync, delay);
}

async function syncOnce() {
  if (!navigator.onLine) return setState('offline');
  if (!drive.isConfigured()) return setState('unconfigured');
  if (!drive.isSignedIn()) return setState('signedout');
  setState('syncing');
  try {
    const changedByPull = await pull();
    await push();
    await db.setMeta('lastSync', Date.now());
    if (changedByPull) notesChanged();
    setState('idle');
  } catch (e) {
    console.error(e);
    if (e instanceof drive.AuthError) setState('signedout');
    else if (!navigator.onLine) setState('offline');
    else setState('error', e.message || String(e));
    notesChanged();
  }
}

// ---------------- 받기 ----------------

async function pull() {
  let changed = false;
  const pageToken = await db.getMeta('pageToken');

  if (!pageToken) {
    // 처음 동기화: Drive에 있는 메모를 모두 받습니다.
    // 목록을 받는 동안 생긴 변경을 놓치지 않도록 시작 지점을 먼저 받아 둡니다.
    const start = await drive.getStartPageToken();
    const files = await drive.listFiles("name contains 'note-'");
    for (const f of files) {
      if (f.appProperties?.kind === 'note' && await applyRemote(f)) changed = true;
    }
    await db.setMeta('pageToken', start);
    return changed;
  }

  let result;
  try {
    result = await drive.listChanges(pageToken);
  } catch (e) {
    // 시작 지점이 너무 오래되었거나 잘못되면 처음부터 다시 받습니다.
    if (e instanceof drive.DriveError && (e.status === 400 || e.status === 404)) {
      await db.deleteMeta('pageToken');
      return pull();
    }
    throw e;
  }

  for (const c of result.changes) {
    if (c.removed || c.file?.trashed) {
      if (await applyRemoteRemoval(c.fileId)) changed = true;
    } else if (c.file?.appProperties?.kind === 'note') {
      if (await applyRemote(c.file)) changed = true;
    }
  }
  if (result.newStartPageToken) await db.setMeta('pageToken', result.newStartPageToken);
  return changed;
}

function sameContent(a, b) {
  if (a.title !== b.title || a.body !== b.body || !!a.deleted !== !!b.deleted) return false;
  const ia = a.attachments.map((x) => x.id).join(',');
  const ib = b.attachments.map((x) => x.id).join(',');
  return ia === ib;
}

function fromRemote(remote, fileId) {
  return {
    id: remote.id,
    title: remote.title || '',
    body: remote.body || '',
    createdAt: remote.createdAt || remote.updatedAt,
    updatedAt: remote.updatedAt,
    deleted: !!remote.deleted,
    attachments: remote.attachments || [],
    dirty: false,
    driveId: fileId,
    syncedAt: remote.updatedAt,
    removedMedia: [],
  };
}

function conflictCopy(note) {
  const now = Date.now();
  return {
    ...note,
    id: uid(),
    title: (note.title || '제목 없음') + ' (충돌 사본)',
    attachments: note.attachments.map((a) => ({ ...a })),
    createdAt: now,
    updatedAt: now,
    deleted: false,
    dirty: true,
    driveId: null,
    syncedAt: 0,
    removedMedia: [],
  };
}

// Drive의 메모 하나를 이 기기에 반영합니다. 바뀐 것이 있으면 true.
async function applyRemote(file) {
  const noteId = file.appProperties?.noteId;
  const remoteUpdated = Number(file.appProperties?.updatedAt || 0);
  if (!noteId) return false;

  const local = await db.getNote(noteId);
  // 이미 이 버전(또는 더 새 버전)을 맞춰 둔 상태면 받을 필요 없음 (내가 올린 변경도 여기서 걸러짐)
  if (local && local.driveId === file.id && local.syncedAt >= remoteUpdated) return false;

  const remote = await drive.downloadJson(file.id);
  const incoming = fromRemote(remote, file.id);

  if (!local || !local.dirty) {
    await replaceLocal(local, incoming);
    return true;
  }

  // 이 기기에도 아직 올리지 않은 변경이 있음
  if (sameContent(local, incoming)) {
    // 내용이 같으면 Drive 쪽 정보만 받아 둠 (예: 다시 연결한 뒤 처음 동기화)
    const merged = mergeAttachmentDriveIds(local, incoming);
    merged.driveId = file.id;
    merged.syncedAt = incoming.updatedAt;
    merged.dirty = local.updatedAt !== incoming.updatedAt || (local.removedMedia || []).length > 0;
    await db.putNote(merged);
    return true;
  }

  if (incoming.updatedAt >= local.updatedAt) {
    // Drive 쪽이 더 최근 → Drive 내용을 원래 메모로, 이 기기 내용은 충돌 사본으로
    if (!local.deleted) await db.putNote(conflictCopy(local));
    await replaceLocal(local, incoming);
  } else {
    // 이 기기 쪽이 더 최근 → 이 기기 내용을 그대로 올리고, Drive 내용은 충돌 사본으로
    if (!incoming.deleted) await db.putNote(conflictCopy(incoming));
    local.driveId = file.id;
    local.syncedAt = incoming.updatedAt;
    await db.putNote(local);
  }
  return true;
}

function mergeAttachmentDriveIds(local, incoming) {
  const byId = new Map(incoming.attachments.map((a) => [a.id, a]));
  return {
    ...local,
    attachments: local.attachments.map((a) => ({ ...a, driveId: a.driveId || byId.get(a.id)?.driveId || null })),
  };
}

// 이 기기의 메모를 Drive 버전으로 바꾸고, 더는 쓰지 않는 첨부 원본은 기기에서 지웁니다.
async function replaceLocal(local, incoming) {
  if (local) {
    const keep = new Set(incoming.attachments.map((a) => a.id));
    for (const a of local.attachments) {
      if (!keep.has(a.id)) await deleteLocalBlobIfUnused(a.id, local.id);
    }
  }
  if (incoming.deleted) {
    incoming.attachments = [];
    incoming.title = '';
    incoming.body = '';
  }
  await db.putNote(incoming);
}

async function deleteLocalBlobIfUnused(attId, noteId) {
  const notes = await db.allNotes();
  const used = notes.some((n) => n.id !== noteId && !n.deleted && n.attachments.some((a) => a.id === attId));
  if (!used) await db.deleteBlob(attId);
}

// Drive에서 파일이 아예 사라진 경우
async function applyRemoteRemoval(fileId) {
  const notes = await db.allNotes();
  const local = notes.find((n) => n.driveId === fileId);
  if (!local) return false; // 첨부 파일이 지워진 것 등
  if (local.dirty) {
    // 이 기기에서 고친 내용이 있으면 새 파일로 다시 올림
    local.driveId = null;
    local.syncedAt = 0;
    await db.putNote(local);
    return false;
  }
  for (const a of local.attachments) await deleteLocalBlobIfUnused(a.id, local.id);
  await db.putNote({ ...local, deleted: true, attachments: [], title: '', body: '', driveId: null });
  return true;
}

// ---------------- 올리기 ----------------

let progressText = '';
export function getProgressText() { return progressText; }

async function push() {
  const dirty = (await db.allNotes()).filter((n) => n.dirty);
  for (const n of dirty) await pushNote(n.id);
  progressText = '';
}

async function pushNote(noteId) {
  let note = await db.getNote(noteId);
  if (!note || !note.dirty) return;

  // 1) 아직 올리지 않은 첨부 올리기
  if (!note.deleted) {
    for (const att of note.attachments) {
      if (att.driveId) continue;
      const blob = await db.getBlob(att.id);
      if (!blob) continue; // 원본이 이 기기에 없음 (다른 기기에서 올려야 함)
      const label = att.name || '첨부';
      const driveId = await drive.uploadBlob(
        `media-${att.id}`, blob, { kind: 'media', attId: att.id, noteId },
        (p) => { progressText = `${label} ${Math.round(p * 100)}%`; setState('syncing'); },
      );
      // 올리는 동안 메모가 바뀌었을 수 있으므로 최신 상태에 기록
      note = await db.getNote(noteId);
      const target = note?.attachments.find((a) => a.id === att.id);
      if (target) {
        target.driveId = driveId;
        await db.putNote(note);
      } else {
        await drive.deleteFile(driveId); // 올리는 사이 첨부가 삭제됨
      }
      if (!note) return;
    }
  }

  // 2) 지운 첨부를 Drive에서도 지우기
  const removed = [...(note.removedMedia || [])];
  for (const driveId of removed) {
    if (!(await isDriveMediaUsedElsewhere(driveId, noteId))) await drive.deleteFile(driveId);
  }

  // 3) 메모 JSON 올리기
  note = await db.getNote(noteId);
  const payload = {
    id: note.id,
    title: note.title,
    body: note.body,
    createdAt: note.createdAt,
    updatedAt: note.updatedAt,
    deleted: !!note.deleted,
    attachments: note.attachments.map(({ id, name, type, size, thumb, driveId }) => ({ id, name, type, size, thumb, driveId })),
  };
  const props = { kind: 'note', noteId: note.id, updatedAt: String(note.updatedAt) };
  let driveId = note.driveId;
  if (driveId) {
    try {
      await drive.updateJson(driveId, payload, props);
    } catch (e) {
      if (e instanceof drive.DriveError && e.status === 404) driveId = null;
      else throw e;
    }
  }
  if (!driveId) driveId = await drive.createJson(`note-${note.id}.json`, payload, props);

  // 4) 올린 뒤 바뀌지 않았으면 깨끗한 상태로 표시
  const after = await db.getNote(noteId);
  after.driveId = driveId;
  after.syncedAt = payload.updatedAt;
  after.removedMedia = (after.removedMedia || []).filter((id) => !removed.includes(id));
  if (after.updatedAt === payload.updatedAt && after.removedMedia.length === 0) after.dirty = false;
  await db.putNote(after);
}

// ---------------- 첨부 원본 ----------------

// 첨부 원본을 가져옵니다. 이 기기에 없으면 Drive에서 받아 저장해 둡니다.
export async function getAttachmentBlob(att) {
  const cached = await db.getBlob(att.id);
  if (cached) return cached;
  if (!att.driveId) throw new Error('원본이 아직 다른 기기에서 올라오지 않았습니다.');
  if (!navigator.onLine) throw new Error('오프라인이라 원본을 받을 수 없습니다.');
  if (!drive.isSignedIn()) throw new Error('원본을 받으려면 Google 연결이 필요합니다.');
  const blob = await drive.downloadBlob(att.driveId);
  const typed = att.type && blob.type !== att.type ? new Blob([blob], { type: att.type }) : blob;
  await db.putBlob(att.id, typed);
  return typed;
}

// 연결을 끊을 때: 다음에 연결하면 처음부터 다시 맞추도록 표시합니다.
// (같은 계정이면 내용이 같은 메모는 다시 올리지 않고 그대로 이어집니다.)
export async function resetSyncState() {
  await db.deleteMeta('pageToken');
  const notes = await db.allNotes();
  for (const n of notes) {
    if (n.deleted && !n.dirty) continue;
    await db.putNote({ ...n, driveId: null, syncedAt: 0, dirty: true });
  }
}
