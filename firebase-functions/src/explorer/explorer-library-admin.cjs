'use strict';

const { randomUUID } = require('node:crypto');
const { applyCatalogMutation } = require('../sync_v3/catalog-mutation.cjs');
const { assertSnapshotFitsFirestore } = require('../sync_v3/schemas/account-snapshot.cjs');
const {readExplorerCatalogV3,commitExplorerCatalogV3}=require('../sync_v3/explorer.cjs');
const {planSnapshotUpdate}=require('./category-taxonomy.cjs');

const ID = /^[A-Za-z0-9_-]{1,128}$/;
const FIELDS = new Set(['folderName', 'folderParent', 'folderDeleted', 'materialTitle', 'materialFolders', 'materialDeleted']);

function createExplorerLibraryAdmin({ db, FieldValue, HttpsError, ownerUid, useV3=()=>false }) {
  return async function manageExplorerLibrary(request) {
    const allowedOwnerUid = typeof ownerUid === 'function' ? ownerUid() : ownerUid;
    if (!request.auth || request.auth.uid !== allowedOwnerUid ||
        request.auth.token?.firebase?.sign_in_provider !== 'google.com' ||
        request.auth.token?.elpReadOnlyOwnerUid) {
      throw new HttpsError('permission-denied', '需要以教材擁有者的 Google 帳戶登入。');
    }
    const { action, id, value, parentId, expectedRevision, expectedGeneration } = request.data || {};
    if (!['createFolder', 'renameFolder', 'moveFolder', 'deleteFolder', 'renameMaterial', 'moveMaterial', 'deleteMaterial', 'deleteFolderTree'].includes(action)) {
      throw new HttpsError('invalid-argument', '不支援這項管理操作。');
    }
    const newId = action === 'createFolder' ? (id || randomUUID().replaceAll('-', '')) : id;
    if (typeof newId !== 'string' || !ID.test(newId)) throw new HttpsError('invalid-argument', '項目識別碼格式無效。');
    if (['createFolder', 'renameFolder', 'renameMaterial'].includes(action) &&
        (typeof value !== 'string' || !value.trim() || [...value.trim()].length > 80)) {
      throw new HttpsError('invalid-argument', '名稱需為 1 到 80 個字元。');
    }
    if (parentId !== undefined && parentId !== null && !ID.test(parentId)) {
      throw new HttpsError('invalid-argument', '目的資料夾無效。');
    }

    const uid = request.auth.uid;
    const snapshotRef = db.doc(`users/${uid}/snapshots/catalog`);
    const stateRef = db.doc(`users/${uid}/syncV2/state`);
    const userRef = db.doc(`users/${uid}`);
    const operations = [];
    if (action === 'createFolder') {
      operations.push({ field: 'folderName', entityId: newId, value: value.trim() });
      if (parentId) operations.push({ field: 'folderParent', entityId: newId, value: parentId });
    } else if (action === 'renameFolder' || action === 'renameMaterial') {
      operations.push({ field: action === 'renameFolder' ? 'folderName' : 'materialTitle', entityId: id, value: value.trim() });
    } else if (action === 'moveFolder' || action === 'moveMaterial') {
      operations.push({ field: action === 'moveFolder' ? 'folderParent' : 'materialFolders', entityId: id,
        value: action === 'moveFolder' ? (parentId || '') : JSON.stringify(parentId ? [parentId] : []) });
    } else if (action === 'deleteMaterial') {
      operations.push({ field: 'materialDeleted', entityId: id, value: '1' });
    } else if (action !== 'deleteFolderTree') {
      operations.push({ field: 'folderDeleted', entityId: id, value: '1' });
    }
    for (const op of operations) {
      if (!FIELDS.has(op.field) || !ID.test(op.entityId)) throw new HttpsError('invalid-argument', '項目資料無效。');
    }

    const v3=useV3();
    try {
      return await db.runTransaction(async (tx) => {
        const view=v3?await readExplorerCatalogV3({db,tx,uid}):null;
        let catalog,state;
        if(view){catalog=structuredClone(view.catalog);state={epoch:view.state.generation,catalogRevision:view.state.revision,catalogReady:true};}
        else {
        const [snapshotDoc, stateDoc] = await Promise.all([tx.get(snapshotRef), tx.get(stateRef)]);
        if (!snapshotDoc.exists || !stateDoc.exists || stateDoc.data().catalogReady !== true) {
          throw new HttpsError('failed-precondition', 'Catalog 尚未完成同步，無法安全修改。');
        }
        catalog = snapshotDoc.data();
        state = stateDoc.data();
        }
        if (catalog.epoch !== state.epoch || catalog.highWater !== state.catalogRevision) {
          throw new HttpsError('aborted', 'Catalog 與同步游標不一致，請重新整理後再試。');
        }
        const canonicalRoots = catalog.folders.filter(f => !f.parentId && f.name === '英文學習');
        const root = canonicalRoots.length === 1 ? canonicalRoots[0] : null;
        if (action === 'createFolder' && !parentId && (catalog.folders.length || value.trim() !== '英文學習')) throw new HttpsError('failed-precondition', '只能在英文學習下新增子資料夾。');
        if (action === 'createFolder' && catalog.folders.some(f => f.id === newId)) throw new HttpsError('already-exists','資料夾 ID 已存在。');
        if (['moveFolder','moveMaterial'].includes(action) && !parentId) throw new HttpsError('failed-precondition','不可移至根層，請選取英文學習下的資料夾。');
        if (root && id === root.id && ['moveFolder','renameFolder','deleteFolder','deleteFolderTree'].includes(action)) throw new HttpsError('failed-precondition','不可修改英文學習根目錄。');
        if (['createFolder','moveFolder','moveMaterial'].includes(action) && parentId) {
          let cursor=parentId; const visited=new Set();
          while(cursor && !visited.has(cursor)) {
            visited.add(cursor); const folder=catalog.folders.find(f=>f.id===cursor);
            if(!folder) break;
            if(root && cursor===root.id) break;
            cursor=folder.parentId;
          }
          if(!root || cursor!==root.id) throw new HttpsError('failed-precondition','目的地必須位於英文學習根目錄下。');
        }
        const physical = ['deleteMaterial', 'deleteFolderTree'].includes(action);
        if (physical && (expectedRevision !== catalog.highWater || (v3 && expectedGeneration !== state.epoch))) {
          throw new HttpsError('aborted', '目錄已更新，請重新確認刪除範圍。');
        }
        const ops = [...operations];
        if (action === 'deleteFolderTree') {
          const root = catalog.folders.find(f => f.id === id);
          if (!root) throw new HttpsError('not-found', '找不到資料夾。');
          if (!root.parentId) throw new HttpsError('failed-precondition', '不可遞迴刪除根目錄。');
          const ids = new Set();
          const visit = folderId => {
            if (ids.has(folderId)) throw new HttpsError('failed-precondition', '資料夾階層異常。');
            ids.add(folderId);
            catalog.folders.filter(f => f.parentId === folderId).forEach(f => visit(f.id));
          };
          visit(id);
          for (const m of catalog.materials.filter(m => (m.folderIds || []).some(f => ids.has(f)))) {
            const remaining = m.folderIds.filter(f => !ids.has(f));
            ops.push({ field: remaining.length ? 'materialFolders' : 'materialDeleted', entityId: m.id, value: remaining.length ? JSON.stringify(remaining) : '1' });
          }
          for (const folderId of [...ids].reverse()) ops.push({ field: 'folderDeleted', entityId: folderId, value: '1' });
        }
        if (ops.length > 80) throw new HttpsError('resource-exhausted', '單次最多處理 80 個項目，請分批刪除。');
        const deletes = new Map();
        for (const op of ops.filter(o => o.field === 'materialDeleted')) {
          const m = catalog.materials.find(x => x.id === op.entityId);
          if (!m) throw new HttpsError('not-found', '找不到教材。');
          const base = 'users/' + uid + '/materials/' + m.id;
          const materialRef = db.doc(base);
          const source = await tx.get(materialRef);
          if (!source.exists || source.data().assetSha256 !== m.sha256) throw new HttpsError('failed-precondition', '教材來源與目錄不一致。');
          deletes.set(base, materialRef);
          for (const child of ['subtitleTracks', 'learningDocuments']) {
            const rows = await tx.get(db.collection(base + '/' + child));
            for (const row of rows.docs) deletes.set(row.ref.path, row.ref);
          }
          const identity = db.doc('users/' + uid + '/materialIdentities/' + m.sha256);
          const identityDoc = await tx.get(identity);
          if (identityDoc.exists && identityDoc.data().materialId === m.id) deletes.set(identity.path, identity);
        }
        if (deletes.size + ops.length * 3 + 2 > 450) throw new HttpsError('resource-exhausted', '刪除範圍過大，請分批處理。');
        const writes = [];
        for (const op of ops) {
          const folder = catalog.folders.find(item => item.id === op.entityId);
          const material = catalog.materials.find(item => item.id === op.entityId);
          if (op.field.startsWith('folder') && op.field !== 'folderName' && !folder) {
            if (!(action === 'createFolder' && op.field === 'folderParent')) throw new HttpsError('not-found', '找不到指定資料夾。');
          }
          if (op.field === 'folderName' && action !== 'createFolder' && !folder) throw new HttpsError('not-found', '找不到指定資料夾。');
          if (op.field.startsWith('material') && !material) throw new HttpsError('not-found', '找不到指定教材。');
          if (op.field === 'folderParent' && op.value) {
            if (!catalog.folders.some(item => item.id === op.value)) throw new HttpsError('not-found', '找不到目的資料夾。');
            let cursor = op.value;
            const seen = new Set([op.entityId]);
            while (cursor) {
              if (seen.has(cursor)) throw new HttpsError('failed-precondition', '無法將資料夾移入自己或其子資料夾。');
              seen.add(cursor);
              cursor = catalog.folders.find(item => item.id === cursor)?.parentId || null;
            }
          }
          if (op.field === 'materialFolders' && op.value !== '[]' && JSON.parse(op.value).some(folderId => !catalog.folders.some(item => item.id === folderId))) {
            throw new HttpsError('not-found', '找不到目的資料夾。');
          }
          if (op.field === 'folderDeleted' && (catalog.folders.some(item => item.parentId === op.entityId) || catalog.materials.some(item => (item.folderIds || []).includes(op.entityId)))) {
            throw new HttpsError('failed-precondition', '資料夾尚有內容，請先移動內容或子資料夾。');
          }
          const changeRef = userRef.collection('libraryChanges').doc(`${op.field}_${op.entityId}`);
          const oldChange = await tx.get(changeRef);
          const change = { ownerId: uid, schemaVersion: 1, field: op.field, entityId: op.entityId, value: op.value,
            revision: (oldChange.data()?.revision || 0) + 1, opId: randomUUID() };
          const sequence = state.catalogRevision + writes.length + 1;
          catalog = applyCatalogMutation(catalog, { scope: 'library', id: op.entityId, operation: 'upsert', entity: change }, sequence);
          const eventId = `e${String(sequence).padStart(16, '0')}`;
          const eventRef = db.doc(`users/${uid}/syncV2/catalogEvents/items/${eventId}`);
          const operationReceiptRef = db.doc(`users/${uid}/syncV2/explorerOps/items/${change.opId}`);
          writes.push({ changeRef, change, eventRef, operationReceiptRef, event: { protocolVersion: 2, epoch: catalog.epoch, sequence,
            entityScope: 'library', entityId: op.entityId, operation: 'upsert', payload: { scope: 'library', id: op.entityId, operation: 'upsert', entity: change } } });
        }
        if(view){
          const revision=await commitExplorerCatalogV3({db,tx,FieldValue,uid,view,
            writes:[...writes.map(w=>[w.changeRef,w.change]),...[...deletes.values()].map(ref=>[ref,null])]});
          return {ok:true,id:newId,generation:view.state.generation,revision,physicallyDeletedDocuments:deletes.size};
        }
        const category=await planSnapshotUpdate({db,tx,uid,changes:writes.map(w=>w.change).filter(v=>v.field.startsWith('folder'))});
        assertSnapshotFitsFirestore(['users', uid, 'snapshots', 'catalog'], catalog);
        if(category)tx.set(category.ref,category.next);
        writes.forEach(write => {
          tx.set(write.changeRef, write.change);
          tx.create(write.eventRef, { ...write.event, createdAt: FieldValue.serverTimestamp() });
          tx.create(write.operationReceiptRef, { sequence: write.event.sequence, createdAt: FieldValue.serverTimestamp() });
        });
        for (const ref of deletes.values()) tx.delete(ref);
        tx.set(snapshotRef, catalog);
        tx.set(stateRef, { ...state, catalogRevision: catalog.highWater, updatedAt: FieldValue.serverTimestamp() });
        return { ok: true, id: newId, revision: catalog.highWater, physicallyDeletedDocuments: deletes.size };
      }, { maxAttempts: v3?3:10 });
    } catch (error) {
      if (error instanceof HttpsError) throw error;
      console.error('Explorer library operation failed.', { action, code: error.code || 'unknown' });
      throw new HttpsError('internal', '資料未能更新，請稍後重試。');
    }
  };
}

module.exports = { createExplorerLibraryAdmin };
