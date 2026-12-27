'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createExplorerLibraryAdmin } = require('../../firebase-functions/src/explorer/explorer-library-admin.cjs');

class MemoryDb {
  values = new Map();
  doc(path) { return { path, collection: (name) => ({ doc: (id) => ({ path: `${path}/${name}/${id}` }) }) }; }
  collection(path) { return { path, isCollection: true }; }
  async runTransaction(callback) {
    const writes = [];
    const tx = {
      get: async (ref) => ref.isCollection ? { docs: [...this.values.keys()].filter(k => k.startsWith(ref.path + "/") && k.split("/").length === ref.path.split("/").length + 1).map(path => ({ ref: this.doc(path), data: () => this.values.get(path) })) } : ({ exists: this.values.has(ref.path), data: () => this.values.get(ref.path) }),
      delete: ref => writes.push(["delete", ref.path]),
      set: (ref, value) => writes.push(['set', ref.path, structuredClone(value)]),
      create: (ref, value) => writes.push(['create', ref.path, structuredClone(value)]),
    };
    const result = await callback(tx);
    for (const [kind, path, value] of writes) {
      if (kind === 'create' && this.values.has(path)) throw new Error(`already exists: ${path}`);
      if (kind === "delete") this.values.delete(path); else this.values.set(path, value);
    }
    return result;
  }
}

const uid = 'owner-test';
const request = (action, data = {}) => ({
  auth: { uid, token: { firebase: { sign_in_provider: 'google.com' } } },
  data: { action, ...data },
});

test('Explorer library mutations keep snapshot, sync cursor and ELP changes in step', async () => {
  const db = new MemoryDb();
  db.values.set(`users/${uid}/snapshots/catalog`, {
    schemaVersion: 1, epoch: 1, revision: 0, highWater: 0,
    folders: [], materials: [], standaloneSubtitles: [], tombstones: [],
  });
  db.values.set(`users/${uid}/syncV2/state`, { epoch: 1, catalogRevision: 0, catalogReady: true });
  const handler = createExplorerLibraryAdmin({ db, FieldValue: { serverTimestamp: () => 'now' }, HttpsError: class extends Error { constructor(code, message) { super(message); this.code = code; } }, ownerUid: uid });

  await handler(request('createFolder', { id: 'parent', value: '英文學習' }));
  await handler(request('createFolder', { id: 'child', value: '子資料夾', parentId: 'parent' }));
  await assert.rejects(handler(request('moveFolder', { id: 'parent', parentId: 'child' })), /不可修改英文學習根目錄/);
  await handler(request('renameFolder', { id: 'child', value: '重新命名' }));
  await assert.rejects(handler(request('deleteFolder', { id: 'parent' })), /不可修改英文學習根目錄/);
  await assert.rejects(handler(request('moveFolder', { id: 'child', parentId: null })), /不可移至根層/);
  await assert.rejects(handler(request('createFolder', {id:'extra',value:'健康與醫療'})), /只能在英文學習/);
  await assert.rejects(handler(request('renameFolder', {id:'parent',value:'new'})), /不可修改英文學習/);
  await handler(request('deleteFolder', { id: 'child' }));

  const catalog = db.values.get(`users/${uid}/snapshots/catalog`);
  const state = db.values.get(`users/${uid}/syncV2/state`);
  assert.deepEqual(catalog.folders.map(folder => folder.id), ['parent']);
  assert.equal(catalog.highWater, 5);
  assert.equal(state.catalogRevision, 5);
  assert.equal(db.values.get(`users/${uid}/libraryChanges/folderName_parent`).value, '英文學習');
  assert.equal(db.values.get(`users/${uid}/libraryChanges/folderDeleted_child`).value, '1');
  assert.equal(db.values.size, 2 + 4 + 5 + 5); // seed docs, changes, catalog events, and trigger receipts
});

test('Explorer library mutations reject non-owner and read-only identities', async () => {
  const handler = createExplorerLibraryAdmin({ db: new MemoryDb(), FieldValue: {}, HttpsError: class extends Error { constructor(code, message) { super(message); this.code = code; } }, ownerUid: uid });
  await assert.rejects(handler({ auth: null, data: { action: 'createFolder' } }), /需要以教材擁有者/);
  await assert.rejects(handler({ auth: { uid, token: { firebase: { sign_in_provider: 'google.com' }, elpReadOnlyOwnerUid: 'owner' } }, data: { action: 'createFolder', value: 'x' } }), /需要以教材擁有者/);
});


test('recursive physical delete preserves shared material and records tombstones atomically', async () => {
  const db = new MemoryDb();
  const prefix = 'users/' + uid + '/';
  const folder = (id, parentId) => ({ id, name: id==='root'?'英文學習':id, parentId, libraryFields: {} });
  const hash = 'a'.repeat(64);
  const material = (id, folderIds) => ({ id, displayName: id, sourceFileName: null, assetId: 'asset', sha256: hash, byteLength: 1, mediaType: 'audio/mp4', revision: 0, folderIds, libraryFields: {}, subtitleTracks: [], learningManifest: null });
  db.values.set(prefix + 'snapshots/catalog', { schemaVersion: 1, epoch: 1, revision: 0, highWater: 0, folders: [folder('root', null), folder('target', 'root'), folder('child', 'target'), folder('other', 'root')], materials: [material('gone', ['child']), material('shared', ['target', 'other'])], standaloneSubtitles: [], tombstones: [] });
  db.values.set(prefix + 'syncV2/state', { epoch: 1, catalogRevision: 0, catalogReady: true });
  db.values.set(prefix + 'materials/gone', { assetSha256: hash });
  db.values.set(prefix + 'materials/gone/subtitleTracks/en', {});
  db.values.set(prefix + 'materials/gone/learningDocuments/current', {});
  db.values.set(prefix + 'materials/shared', { assetSha256: hash });
  db.values.set(prefix + 'materialIdentities/' + hash, { materialId: 'shared' });
  const handler = createExplorerLibraryAdmin({ db, FieldValue: { serverTimestamp: () => 'now' }, HttpsError: class extends Error { constructor(code, message) { super(message); this.code = code; } }, ownerUid: uid });
  await assert.rejects(handler(request('deleteFolderTree', {id:'target',expectedRevision: 1})), /重新確認/);
  await assert.rejects(handler(request('deleteFolderTree', {id:'root',expectedRevision: 0})), /根目錄/);
  const result = await handler(request('deleteFolderTree', {id:'target',expectedRevision: 0}));
  assert.equal(result.physicallyDeletedDocuments, 3);
  const catalog = db.values.get(prefix + 'snapshots/catalog');
  assert.deepEqual(catalog.folders.map(f => f.id), ['root','other']);
  assert.deepEqual(catalog.materials.map(m => [m.id, m.folderIds]), [['shared',['other']]]);
  assert.equal(catalog.highWater, 4);
  assert.equal(db.values.get(prefix + 'syncV2/state').catalogRevision, 4);
  assert.ok(db.values.has(prefix + 'libraryChanges/materialDeleted_gone'));
  assert.ok(db.values.has(prefix + 'materialIdentities/' + hash));
  assert.ok(![...db.values.keys()].some(k => k.startsWith(prefix + 'materials/gone')));
  assert.ok(db.values.has(prefix + 'materials/shared'));
});
