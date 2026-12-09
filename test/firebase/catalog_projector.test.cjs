'use strict';

const assert = require('node:assert/strict');
const { test } = require('node:test');
const { createCatalogProjector, applyCatalogMutation } = require('../../firebase-functions/catalog-projector.cjs');

const serverTimestamp = Symbol('serverTimestamp');
const FieldValue = { serverTimestamp: () => serverTimestamp };

function baseSnapshot() {
  return {
    schemaVersion: 1,
    epoch: 2,
    revision: 0,
    highWater: 0,
    folders: [],
    materials: [],
    standaloneSubtitles: [],
    tombstones: [],
  };
}

function material(id, extra = {}) {
  return {
    materialId: id,
    title: `Lesson ${id}`,
    sourceFileName: null,
    audioAssetId: `asset-${id}`,
    assetSha256: 'a'.repeat(64),
    byteLength: 2048,
    mediaType: 'audio/mp4',
    status: 'cloudReady',
    ...extra,
  };
}

function harness(snapshot = baseSnapshot()) {
  let transactionOptions;
  const reads = [];
  const documents = new Map([
    ['users/owner/snapshots/catalog', snapshot],
    ['users/owner/syncV2/state', { epoch: snapshot.epoch, catalogRevision: snapshot.highWater, catalogReady: true }],
  ]);
  const db = {
    doc: (path) => ({ path }),
    async runTransaction(callback, options) {
      transactionOptions = options;
      const pending = [];
      const tx = {
        async get(ref) {
          reads.push(ref.path);
          const data = documents.get(ref.path);
          return { exists: data !== undefined, data: () => data };
        },
        set(ref, value) { pending.push([ref.path, value]); },
        create(ref, value) {
          if (documents.has(ref.path)) throw new Error('already exists');
          pending.push([ref.path, value]);
        },
      };
      const value = await callback(tx);
      for (const [path, data] of pending) documents.set(path, data);
      return value;
    },
  };
  return { db, documents, reads, getTransactionOptions: () => transactionOptions };
}

test('catalog projector allows additional retries for hot account snapshots', async () => {
  const { db, getTransactionOptions } = harness();
  const project = createCatalogProjector({ db, FieldValue });
  await project(
    { id: 'catalog-contention-event', params: { uid: 'owner' } },
    { scope: 'materials', id: 'lesson-1', operation: 'upsert', entity: material('lesson-1') },
  );
  assert.equal(getTransactionOptions().maxAttempts, 20);
});

test('material and LibraryChange projections preserve field-level versions and tombstones', () => {
  let snapshot = applyCatalogMutation(baseSnapshot(), {
    scope: 'materials', id: 'lesson-1', operation: 'upsert', entity: material('lesson-1'),
  }, 1);
  snapshot = applyCatalogMutation(snapshot, {
    scope: 'library', id: 'lesson-1', operation: 'upsert',
    entity: { field: 'materialTitle', entityId: 'lesson-1', value: 'Edited title', revision: 3, opId: 'op-3' },
  }, 2);
  snapshot = applyCatalogMutation(snapshot, {
    scope: 'library', id: 'lesson-1', operation: 'upsert',
    entity: { field: 'materialTitle', entityId: 'lesson-1', value: 'Stale title', revision: 2, opId: 'op-2' },
  }, 3);
  assert.equal(snapshot.materials[0].displayName, 'Edited title');
  assert.equal(snapshot.highWater, 3);

  snapshot = applyCatalogMutation(snapshot, {
    scope: 'library', id: 'lesson-1', operation: 'upsert',
    entity: { field: 'materialDeleted', entityId: 'lesson-1', value: '1', revision: 4, opId: 'op-4' },
  }, 4);
  assert.equal(snapshot.materials.length, 0);
  assert.deepEqual(snapshot.tombstones, [{ scope: 'materials', id: 'lesson-1', revision: 4 }]);
});

test('subtitle and standalone subtitle mutations project manifests without body fields', () => {
  let snapshot = applyCatalogMutation(baseSnapshot(), {
    scope: 'materials', id: 'lesson-1', operation: 'upsert', entity: material('lesson-1'),
  }, 1);
  snapshot = applyCatalogMutation(snapshot, {
    scope: 'subtitles', id: 'lesson-1:en', operation: 'upsert',
    entity: { materialId: 'lesson-1', languageTag: 'en', sha256: 'b'.repeat(64), byteLength: 400, revision: 2, offsetMs: 0 },
  }, 2);
  assert.equal(snapshot.materials[0].subtitleTracks.length, 1);
  assert.equal('body' in snapshot.materials[0].subtitleTracks[0], false);
  snapshot = applyCatalogMutation(snapshot, {
    scope: 'standaloneSubtitles', id: 'srt-1', operation: 'upsert',
    entity: { fileId: 'srt-1', bindingId: 'binding-1', relativePath: 'Unit/lesson.srt', sha256: 'c'.repeat(64), byteLength: 300, revision: 1, createdAtMs: 1, updatedAtMs: 1 },
  }, 3);
  assert.equal(snapshot.standaloneSubtitles[0].relativePath, 'Unit/lesson.srt');
});

test('transaction projector updates snapshot, state and direct-payload journal atomically and de-duplicates retries', async () => {
  const { db, documents } = harness();
  const project = createCatalogProjector({ db, FieldValue });
  const event = { id: 'cloud-event-1', params: { uid: 'owner' } };
  const mutation = { scope: 'materials', id: 'lesson-1', operation: 'upsert', entity: material('lesson-1') };

  assert.equal(await project(event, mutation), 1);
  assert.equal(await project(event, mutation), 1);
  const snapshot = documents.get('users/owner/snapshots/catalog');
  const state = documents.get('users/owner/syncV2/state');
  const journal = [...documents.entries()].find(([path]) => path.includes('/catalogEvents/items/'))[1];
  assert.equal(snapshot.highWater, 1);
  assert.equal(state.catalogRevision, 1);
  assert.equal(journal.protocolVersion, 2);
  assert.deepEqual(journal.payload, mutation);
  assert.equal([...documents.keys()].filter((path) => path.includes('/catalogEvents/items/')).length, 1);
});

test('delayed source trigger projects the current Firestore document image', async () => {
  const { db, documents } = harness();
  documents.set('users/owner/materials/lesson-1', material('lesson-1', {
    title: 'Latest source title',
    assetSha256: 'd'.repeat(64),
  }));
  const project = createCatalogProjector({ db, FieldValue });
  await project(
    { id: 'delayed-trigger', params: { uid: 'owner' } },
    { scope: 'materials', id: 'lesson-1', operation: 'delete', entity: material('lesson-1') },
    db.doc('users/owner/materials/lesson-1'),
  );
  const snapshot = documents.get('users/owner/snapshots/catalog');
  const journal = [...documents.entries()].find(([path]) => path.includes('/catalogEvents/items/'))[1];
  assert.equal(snapshot.materials[0].displayName, 'Latest source title');
  assert.equal(snapshot.materials[0].sha256, 'd'.repeat(64));
  assert.equal(journal.operation, 'upsert');
});

test('projector waits for a ready backfill and rejects catalog hard-limit overflow', async () => {
  const notReady = harness();
  notReady.documents.set('users/owner/syncV2/state', { epoch: 2, catalogRevision: 0, catalogReady: false });
  const project = createCatalogProjector({ db: notReady.db, FieldValue });
  await assert.rejects(
    project({ id: 'event', params: { uid: 'owner' } }, { scope: 'materials', id: 'm', operation: 'upsert', entity: material('m') }),
    (error) => error.code === 'catalog_snapshot_not_ready',
  );

  const tooLarge = baseSnapshot();
  tooLarge.folders.push(...Array.from({ length: 5000 }, (_, index) => ({
    id: `folder-${index}`,
    name: '長資料夾名稱'.repeat(20),
    parentId: null,
  })));
  const large = harness(tooLarge);
  const largeProject = createCatalogProjector({ db: large.db, FieldValue });
  await assert.rejects(
    largeProject({ id: 'event-large', params: { uid: 'owner' } }, { scope: 'materials', id: 'm', operation: 'upsert', entity: material('m') }),
    (error) => error.code === 'snapshot_document_too_large',
  );
  assert.equal(large.documents.get('users/owner/syncV2/state').catalogRevision, 0);
});

test('publication metadata persists in snapshot across metadata-less updates', () => {
  const fields = {publishedAt:'2026-12-06T12:00:00Z',publishedAtPrecision:'estimated',sourceChannelId:'bbc',sourceChannelName:'BBC News'};
  let snapshot = applyCatalogMutation(baseSnapshot(), {scope:'materials',id:'lesson',operation:'upsert',entity:material('lesson',fields)},1);
  snapshot = applyCatalogMutation(snapshot,{scope:'materials',id:'lesson',operation:'upsert',entity:material('lesson')},2);
  for (const [key,value] of Object.entries(fields)) assert.equal(snapshot.materials[0][key],value);
});


test('out-of-order child trigger hydrates parent and all canonical children atomically', async () => {
  const {db, documents} = harness();
  const root = 'users/owner';
  const id = 'lesson-race';
  const path = root + '/materials/' + id;
  const folder = {field:'materialFolders',entityId:id,value:'["law"]',revision:1,opId:'folder-op'};
  const learning = {materialId:id,documentId:'learning-doc',sha256:'c'.repeat(64),byteLength:200};
  const track = languageTag => ({materialId:id,languageTag,sha256:'b'.repeat(64),byteLength:400,revision:1,offsetMs:0,cueProjection:'bilingual'});
  documents.set(path, material(id));
  documents.set(root+'/libraryChanges/materialFolders_'+id, folder);
  documents.set(path+'/learningDocuments/current', learning);
  documents.set(path+'/subtitleTracks/en', track('en'));
  documents.set(path+'/subtitleTracks/zh', track('zh-TW'));
  const project = createCatalogProjector({db,FieldValue});
  const event = {id:'learning-first',params:{uid:'owner'}};
  const mutation = {scope:'learning',id:id+':current',operation:'upsert',entity:learning};
  assert.equal(await project(event,mutation,db.doc(path+'/learningDocuments/current')),5);
  assert.equal(await project(event,mutation,db.doc(path+'/learningDocuments/current')),5);
  const snapshot = documents.get(root+'/snapshots/catalog');
  assert.deepEqual(snapshot.materials[0].folderIds,['law']);
  assert.deepEqual(snapshot.materials[0].subtitleTracks.map(t=>t.languageTag),['en','zh-TW']);
  assert.equal(snapshot.materials[0].learningManifest.documentId,'learning-doc');
  assert.equal(snapshot.highWater,5);
  assert.equal(documents.get(root+'/syncV2/state').catalogRevision,5);
  const journal = [...documents].filter(([k])=>k.includes('/catalogEvents/items/')).map(([,v])=>v);
  assert.deepEqual(journal.map(j=>j.sequence),[1,2,3,4,5]);
  assert.equal(journal[0].entityScope,'materials');
  assert.equal(journal.find(j=>j.entityScope==='library').entityId,id);
  let replay = baseSnapshot();
  for (const j of journal) replay=applyCatalogMutation(replay,j.payload,j.sequence);
  assert.deepEqual(replay,snapshot);
});

test('late parent event repairs already-receipted child events and preserves title', async () => {
  const {db, documents} = harness();
  const root='users/owner', id='lesson-late', path=root+'/materials/'+id;
  const learning={materialId:id,documentId:'doc',sha256:'c'.repeat(64),byteLength:200};
  const title={field:'materialTitle',entityId:id,value:'Custom title',revision:1,opId:'title-op'};
  documents.set(path+'/learningDocuments/current',learning);
  documents.set(root+'/libraryChanges/materialTitle_'+id,title);
  const project=createCatalogProjector({db,FieldValue});
  await project({id:'early',params:{uid:'owner'}},{scope:'learning',id:id+':current',operation:'upsert',entity:learning},db.doc(path+'/learningDocuments/current'));
  documents.set(path,material(id));
  const parent={scope:'materials',id,operation:'upsert',entity:material(id)};
  await project({id:'parent',params:{uid:'owner'}},parent,db.doc(path));
  await project({id:'parent-again',params:{uid:'owner'}},parent,db.doc(path));
  const item=documents.get(root+'/snapshots/catalog').materials[0];
  assert.equal(item.learningManifest.documentId,'doc');
  assert.equal(item.displayName,'Custom title');
});


test('real Firestore transaction converges under concurrent parent and dependent triggers', {
  skip: !process.env.FIRESTORE_EMULATOR_HOST, timeout: 60000,
}, async () => {
  assert.match(process.env.FIRESTORE_EMULATOR_HOST, /^(127[.]0[.]0[.]1|localhost):[0-9]+$/);
  const {Firestore,FieldValue:fv}=require('../../firebase-functions/node_modules/@google-cloud/firestore');
  const {randomUUID}=require('node:crypto');
  const db=new Firestore({projectId:'demo-english-learning-player'});
  const uid='race-'+randomUUID(), root='users/'+uid, id='lesson-race', path=root+'/materials/'+id;
  const base=baseSnapshot();
  base.folders.push({id:'law',name:'Law',parentId:null});
  const parent={...material(id),ownerId:uid};
  const folder={field:'materialFolders',entityId:id,value:'["law"]',revision:1,opId:'folder-op',ownerId:uid};
  const learning={materialId:id,documentId:'doc',sha256:'c'.repeat(64),byteLength:200,ownerId:uid};
  const track=languageTag=>({materialId:id,languageTag,sha256:'b'.repeat(64),byteLength:400,revision:1,offsetMs:0,cueProjection:'bilingual',ownerId:uid});
  const inputs=[
    ['learning',id+':current',path+'/learningDocuments/current',learning],
    ['library','materialFolders_'+id,root+'/libraryChanges/materialFolders_'+id,folder],
    ['subtitles',id+':zh',path+'/subtitleTracks/zh',track('zh-TW')],
    ['materials',id,path,parent],
    ['subtitles',id+':en',path+'/subtitleTracks/en',track('en')],
  ];
  try {
    const batch=db.batch();
    batch.set(db.doc(root+'/snapshots/catalog'),base);
    batch.set(db.doc(root+'/syncV2/state'),{epoch:base.epoch,catalogRevision:0,catalogReady:true});
    for(const [, ,source,entity] of inputs) batch.set(db.doc(source),entity);
    await batch.commit();
    const project=createCatalogProjector({db,FieldValue:fv});
    const call=([scope,entityId,source,entity],i)=>project({id:'event-'+i,params:{uid}},{scope,id:entityId,operation:'upsert',entity},db.doc(source));
    const results=await Promise.all(inputs.map(call));
    assert.equal(await call(inputs[0],0),results[0]);
    const actual=(await db.doc(root+'/snapshots/catalog').get()).data();
    const state=(await db.doc(root+'/syncV2/state').get()).data();
    assert.equal(actual.highWater,state.catalogRevision);
    assert.deepEqual(actual.materials[0].folderIds,['law']);
    assert.deepEqual(actual.materials[0].subtitleTracks.map(t=>t.languageTag),['en','zh-TW']);
    assert.equal(actual.materials[0].learningManifest.documentId,'doc');
    const journal=await db.collection(root+'/syncV2/catalogEvents/items').orderBy('sequence').get();
    let replay=base;
    for (const [i,doc] of journal.docs.entries()) {
      const event=doc.data();
      assert.equal(event.sequence,i+1);
      replay=applyCatalogMutation(replay,event.payload,event.sequence);
    }
    assert.deepEqual(replay,actual);
  } finally {await db.terminate();}
});


test('same event replay reads only its immutable receipt', async () => {
  const { db, documents, reads } = harness();
  const project = createCatalogProjector({ db, FieldValue });
  const path = 'users/owner/materials/replay';
  const entity = material('replay');
  documents.set(path, entity);
  const event = { id: 'receipt-fast-path', params: { uid: 'owner' } };
  const mutation = { scope: 'materials', id: 'replay', operation: 'upsert', entity };
  await project(event, mutation, db.doc(path));
  reads.length = 0;
  assert.equal(await project(event, mutation, db.doc(path)), 1);
  assert.equal(reads.length, 1);
  assert.match(reads[0], /catalogReceipts\/items\//);
});

test('exact non-deleting library replay creates receipt without advancing catalog', async () => {
  const { db, documents } = harness();
  const project = createCatalogProjector({ db, FieldValue });
  const materialMutation = { scope: 'materials', id: 'm', operation: 'upsert', entity: material('m') };
  await project({ id: 'material', params: { uid: 'owner' } }, materialMutation);
  const entity = { field: 'materialTitle', entityId: 'm', value: 'New title', revision: 1, opId: 'title-op' };
  const change = { scope: 'library', id: 'm', operation: 'upsert', entity };
  assert.equal(await project({ id: 'title-1', params: { uid: 'owner' } }, change), 2);
  const before = documents.get('users/owner/snapshots/catalog');
  assert.equal(await project({ id: 'title-2', params: { uid: 'owner' } }, change), 2);
  assert.equal(documents.get('users/owner/snapshots/catalog'), before);
  assert.equal(documents.get('users/owner/syncV2/state').catalogRevision, 2);
  assert.equal([...documents.keys()].filter(path => path.includes('/catalogEvents/items/')).length, 2);
  assert.equal([...documents.keys()].filter(path => path.includes('/catalogReceipts/items/')).length, 3);
  assert.equal(await project({ id: 'title-3', params: { uid: 'owner' } },
    { ...change, entity: { ...entity, value: 'Later title', revision: 2, opId: 'title-op-2' } }), 3);
  assert.equal(documents.get('users/owner/snapshots/catalog').materials[0].displayName, 'Later title');
  assert.equal(await project({ id: 'delete-1', params: { uid: 'owner' } },
    { ...change, entity: { ...entity, field: 'materialDeleted', value: '1', revision: 3, opId: 'delete-op' } }), 4);
  assert.equal(documents.get('users/owner/snapshots/catalog').materials.length, 0);
});

test('child-first hydration reuses the already-read source document', async () => {
  const { db, documents, reads } = harness();
  const root = 'users/owner/materials/m';
  const path = root + '/learningDocuments/current';
  const learning = { materialId: 'm', documentId: 'doc', sha256: 'c'.repeat(64), byteLength: 200 };
  documents.set(root, material('m'));
  documents.set(path, learning);
  const project = createCatalogProjector({ db, FieldValue });
  assert.equal(await project({ id: 'child-first', params: { uid: 'owner' } },
    { scope: 'learning', id: 'm:current', operation: 'upsert', entity: learning }, db.doc(path)), 2);
  assert.equal(reads.filter(read => read === path).length, 1);
  assert.equal(documents.get('users/owner/snapshots/catalog').materials[0].learningManifest.documentId, 'doc');
});
