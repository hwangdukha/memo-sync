// 기기 안의 저장소(IndexedDB).
// notes: 메모, blobs: 첨부 원본(첨부 id → Blob), meta: 동기화 상태 값
//
// 메모 형태:
// {
//   id, title, body, createdAt, updatedAt, deleted,
//   attachments: [{ id, name, type, size, thumb, driveId }],
//   // 아래는 이 기기에서만 쓰는 값
//   dirty,        // Drive에 아직 올리지 않은 변경이 있음
//   driveId,      // Drive에 있는 메모 JSON 파일 id
//   syncedAt,     // 마지막으로 Drive와 맞춘 버전의 updatedAt
//   removedMedia, // Drive에서 지워야 할 첨부 파일 id 목록
// }

const DB_NAME = 'memo-sync';
const VERSION = 1;
let dbPromise;

function open() {
  if (!dbPromise) {
    dbPromise = new Promise((resolve, reject) => {
      const req = indexedDB.open(DB_NAME, VERSION);
      req.onupgradeneeded = () => {
        const d = req.result;
        if (!d.objectStoreNames.contains('notes')) d.createObjectStore('notes', { keyPath: 'id' });
        if (!d.objectStoreNames.contains('blobs')) d.createObjectStore('blobs');
        if (!d.objectStoreNames.contains('meta')) d.createObjectStore('meta');
      };
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => reject(req.error);
    });
  }
  return dbPromise;
}

function run(storeName, mode, fn) {
  return open().then((d) => new Promise((resolve, reject) => {
    const t = d.transaction(storeName, mode);
    const req = fn(t.objectStore(storeName));
    let result;
    if (req) req.onsuccess = () => { result = req.result; };
    t.oncomplete = () => resolve(result);
    t.onerror = () => reject(t.error);
    t.onabort = () => reject(t.error);
  }));
}

export const db = {
  getNote: (id) => run('notes', 'readonly', (s) => s.get(id)),
  allNotes: () => run('notes', 'readonly', (s) => s.getAll()),
  putNote: (note) => run('notes', 'readwrite', (s) => s.put(note)),

  getBlob: (id) => run('blobs', 'readonly', (s) => s.get(id)),
  putBlob: (id, blob) => run('blobs', 'readwrite', (s) => s.put(blob, id)),
  deleteBlob: (id) => run('blobs', 'readwrite', (s) => s.delete(id)),

  getMeta: (key) => run('meta', 'readonly', (s) => s.get(key)),
  setMeta: (key, value) => run('meta', 'readwrite', (s) => s.put(value, key)),
  deleteMeta: (key) => run('meta', 'readwrite', (s) => s.delete(key)),
};

// 다른 메모(충돌 사본 등)가 같은 첨부를 쓰고 있는지 확인합니다.
export async function isAttachmentUsedElsewhere(attId, exceptNoteId) {
  const notes = await db.allNotes();
  return notes.some((n) => n.id !== exceptNoteId && !n.deleted
    && n.attachments.some((a) => a.id === attId));
}

export async function isDriveMediaUsedElsewhere(driveId, exceptNoteId) {
  const notes = await db.allNotes();
  return notes.some((n) => n.id !== exceptNoteId && !n.deleted
    && n.attachments.some((a) => a.driveId === driveId));
}
