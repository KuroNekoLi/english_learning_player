'use strict';
const { createHash, randomUUID } = require('node:crypto');
const { applyCatalogMutation } = require('../sync_v3/catalog-mutation.cjs');
const { assertSnapshotFitsFirestore } = require('../sync_v3/schemas/account-snapshot.cjs');
const {readExplorerCatalogV3,commitExplorerCatalogV3}=require('../sync_v3/explorer.cjs');
const schema = require('./explorer-learning-v1.schema.json');
const id = v => typeof v === 'string' && /^[A-Za-z0-9_-]{1,128}$/.test(v);
const hash = v => createHash('sha256').update(v).digest('hex');
const digest = v => typeof v === 'string' && /^[a-f0-9]{64}$/.test(v);
const mediaTypes = new Set(['audio/mp4','audio/mpeg','video/webm']);
const MAX_TEXT = 2097152;
const canonical = v => Array.isArray(v) ? v.map(canonical) : v && typeof v === 'object' ? Object.fromEntries(Object.keys(v).sort().map(k=>[k,canonical(v[k])])) : v;
function canonicalLearning(bytes) {
  const value = canonical(JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(bytes)));
  const encoded = Buffer.from(JSON.stringify(value));
  if (encoded.length > MAX_TEXT) throw new Error('標準化後檔案超過 2 MiB');
  return {bytes:encoded,documentId:hash(JSON.stringify(['learning-document-v1',value]))};
}
function validateSchema(v, s) {
  if (s.oneOf) return s.oneOf.filter(x => validateSchema(v,x)).length === 1;
  if (s.enum) return s.enum.some(x => JSON.stringify(x) === JSON.stringify(v));
  if (s.type === 'object') return v !== null && typeof v === 'object' && !Array.isArray(v) &&
    s.required.every(k => Object.hasOwn(v,k)) && Object.entries(v).every(([k,x]) => Object.hasOwn(s.properties,k) && validateSchema(x,s.properties[k]));
  if (s.type === 'array') return Array.isArray(v) && v.length >= s.minItems && v.length <= s.maxItems && v.every(x => validateSchema(x,s.items));
  if (s.type === 'integer') return Number.isInteger(v) && v >= s.minimum && v <= s.maximum;
  if (s.type === 'boolean') return typeof v === 'boolean';
  if (s.type === 'string') return typeof v === 'string' && (!s.pattern || new RegExp(s.pattern).test(v)) &&
    (s.minLength == null || [...v].length >= s.minLength && (s.minLength === 0 || v.trim())) &&
    (s.maxLength == null || [...v].length <= s.maxLength);
  return false;
}
function validateText(kind, bytes) {
  if (!bytes.length || bytes.length > MAX_TEXT) throw new Error('檔案大小須為 1 至 2 MiB');
  const text = new TextDecoder('utf-8',{fatal:true}).decode(bytes);
  if (kind === 'learning') {
    if (!validateSchema(JSON.parse(text),schema)) throw new Error('Learning JSON 不符合 ELP v1 Schema');
  } else {
    const blocks = text.replace(/\r\n?/g,'\n').trim().split(/\n[ \t]*\n+/);
    const ms = a => (((+a[0]*60 + +a[1])*60 + +a[2])*1000 + +a[3]);
    for (const block of blocks) {
      const lines = block.split('\n');
      if (/^\d+$/.test(lines[0].trim())) lines.shift();
      const t = lines.shift()?.match(/^\s*(\d{1,9}):([0-5]\d):([0-5]\d),(\d{3})\s*-->\s*(\d{1,9}):([0-5]\d):([0-5]\d),(\d{3})\s*$/);
      if (!t || ms(t.slice(1,5)) >= ms(t.slice(5,9)) || !lines.join('').trim()) throw new Error('SRT 時間或文字格式錯誤');
    }
  }
}
function createExplorerFileAdmin({db,bucket,FieldValue,HttpsError,ownerUid,useV3=()=>false}) {
  return async request => {
    const uid = request.auth?.uid;
    if (!id(uid) || uid !== ownerUid() || request.auth.token?.firebase?.sign_in_provider !== 'google.com' || request.auth.token?.elpReadOnlyOwnerUid) throw new HttpsError('permission-denied','需要教材擁有者登入');
    const d = request.data || {};
    const fail = (code,message) => { throw new HttpsError(code,message); };
    const root = 'users/'+uid+'/';
    if (!['importAudio','writeSubtitle','writeLearning','deleteSubtitle','deleteLearning'].includes(d.action) || !id(d.materialId)) fail('invalid-argument','操作或教材 ID 無效');
    const audio = d.action === 'importAudio';
    const subtitle = d.action.endsWith('Subtitle');
    const remove = d.action.startsWith('delete');
    if (subtitle && !['en','zh'].includes(d.language)) fail('invalid-argument','字幕語言無效');
    const materialRef = db.doc(root+'materials/'+d.materialId);
    let source, asset, identity, textBytes, storagePath, sha, manifest, documentId;
    if (audio) {
      if (!id(d.assetId) || !id(d.folderId) || !digest(d.sha256) || !digest(d.payloadHash) || !id(d.opId) || !mediaTypes.has(d.mediaType) || !Number.isSafeInteger(d.byteLength) || d.byteLength < 1 || d.byteLength > 209715200 || typeof d.title !== 'string' || !d.title.trim() || d.title.length > 500 || typeof d.sourceFileName !== 'string' || d.sourceFileName.length > 1024) fail('invalid-argument','音檔資訊無效');
      storagePath = root+'assets/'+d.assetId+'/'+d.sha256;
      const file = bucket.file(storagePath);
      const [metadata] = await file.getMetadata();
      const m = metadata.metadata || {};
      if (Number(metadata.size) !== d.byteLength || metadata.contentType !== d.mediaType || m.ownerId !== uid || m.assetId !== d.assetId || m.sha256 !== d.sha256 || m.opId !== d.opId || m.payloadHash !== d.payloadHash) fail('failed-precondition','音檔 metadata 不一致');
      const h = createHash('sha256');
      for await (const chunk of file.createReadStream({validation:'crc32c'})) h.update(chunk);
      if (h.digest('hex') !== d.sha256) fail('data-loss','音檔 SHA-256 不一致');
      asset = {schemaVersion:1,ownerId:uid,assetId:d.assetId,sha256:d.sha256,byteLength:d.byteLength,mediaType:d.mediaType,storagePath,opId:d.opId,payloadHash:d.payloadHash};
      source = {schemaVersion:1,ownerId:uid,materialId:d.materialId,title:d.title.trim(),sourceFileName:d.sourceFileName,audioAssetId:d.assetId,assetSha256:d.sha256,byteLength:d.byteLength,mediaType:d.mediaType,storagePath,opId:d.opId,payloadHash:d.payloadHash,status:'cloudReady'};
      identity = {schemaVersion:1,ownerId:uid,sha256:d.sha256,materialId:d.materialId};
    } else if (!remove) {
      if (typeof d.base64 !== 'string' || d.base64.length > Math.ceil(MAX_TEXT/3)*4) fail('invalid-argument','檔案過大');
      textBytes = Buffer.from(d.base64,'base64');
      try { validateText(subtitle?'subtitle':'learning',textBytes); } catch(e) { fail('invalid-argument',e.message); }
      if (!subtitle) { const normalized = canonicalLearning(textBytes); textBytes = normalized.bytes; documentId = normalized.documentId; }
      sha = hash(textBytes);
      storagePath = root+(subtitle?'subtitles/':'learning/')+d.materialId+'/'+sha;
      const file = bucket.file(storagePath);
      try { await file.save(textBytes,{resumable:false,preconditionOpts:{ifGenerationMatch:0},metadata:{contentType:subtitle?'application/x-subrip':'application/json',metadata:{ownerId:uid,sha256:sha}}}); }
      catch(e) { if (Number(e.code)!==412) throw e; const [existing]=await file.download(); if(hash(existing)!==sha) fail('data-loss','既有檔案雜湊不一致'); }
    }
    const snapshotRef=db.doc(root+'snapshots/catalog'), stateRef=db.doc(root+'syncV2/state');
    const v3=useV3();
    return db.runTransaction(async tx => {
      const view=v3?await readExplorerCatalogV3({db,tx,uid}):null;
      const [materialDoc,tombstone]=await Promise.all([tx.get(materialRef),tx.get(db.doc(root+'libraryChanges/materialDeleted_'+d.materialId))]);
      let catalog,state;
      if(view){catalog=structuredClone(view.catalog);state={catalogReady:true,epoch:view.state.generation,catalogRevision:view.state.revision};}
      else {
        const [snapshotDoc,stateDoc]=await Promise.all([tx.get(snapshotRef),tx.get(stateRef)]);
        catalog=snapshotDoc.data();state=stateDoc.data();
      }
      if (!catalog || !state?.catalogReady || catalog.epoch!==state.epoch || catalog.highWater!==state.catalogRevision) fail('aborted','Catalog 尚未就緒');
      if (tombstone.exists) fail('failed-precondition','教材已刪除');
      const mutations=[], writes=[];
      if(audio) {
        const assetRef=db.doc(root+'mediaAssets/'+d.assetId), identityRef=db.doc(root+'materialIdentities/'+d.sha256);
        const [a,i,duplicates]=await Promise.all([tx.get(assetRef),tx.get(identityRef),tx.get(db.collection(root+'materials').where('assetSha256','==',d.sha256).limit(1))]);
        if(materialDoc.exists || a.exists || i.exists || !duplicates.empty || catalog.materials.some(m=>m.sha256===d.sha256)) fail('already-exists','音檔已存在，不重複匯入');
        if(!catalog.folders.some(f=>f.id===d.folderId)) fail('not-found','目的資料夾不存在');
        const placement={ownerId:uid,schemaVersion:1,field:'materialFolders',entityId:d.materialId,value:JSON.stringify([d.folderId]),revision:1,opId:randomUUID()};
        writes.push([assetRef,asset],[identityRef,identity],[materialRef,source],[db.doc(root+'libraryChanges/materialFolders_'+d.materialId),placement]);
        mutations.push({scope:'materials',id:d.materialId,operation:'upsert',entity:source},{scope:'library',id:d.materialId,operation:'upsert',entity:placement});
      } else {
        if(!materialDoc.exists || !catalog.materials.some(m=>m.id===d.materialId)) fail('not-found','教材不存在');
        const ref=db.doc(materialRef.path+(subtitle?'/subtitleTracks/'+d.language:'/learningDocuments/current'));
        const prior=(await tx.get(ref)).data();
        if ((prior?.sha256 || null)!==(d.expectedSha256 || null)) fail('aborted','檔案已更新，請重新整理');
        if(remove && !prior) fail('not-found','檔案不存在');
        manifest=remove?prior:subtitle?{schemaVersion:1,ownerId:uid,materialId:d.materialId,languageTag:d.language,sha256:sha,byteLength:textBytes.length,revision:(prior?.revision||0)+1,offsetMs:prior?.offsetMs||0,storagePath,cueProjection:'original'}:{schemaVersion:1,ownerId:uid,materialId:d.materialId,documentId,sha256:sha,byteLength:textBytes.length,storagePath};
        writes.push([ref,remove?null:manifest]);
        mutations.push({scope:subtitle?'subtitles':'learning',id:d.materialId+':'+(subtitle?d.language:'current'),operation:remove?'delete':'upsert',entity:manifest});
      }
      if(view){
        const revision=await commitExplorerCatalogV3({db,tx,FieldValue,uid,view,writes});
        return {ok:true,generation:view.state.generation,revision,materialId:d.materialId,sha256:sha||d.sha256||null};
      }
      for(const m of mutations) {
        const sequence=catalog.highWater+1;
        catalog=applyCatalogMutation(catalog,m,sequence);
        tx.create(db.doc(root+'syncV2/catalogEvents/items/e'+String(sequence).padStart(16,'0')),{protocolVersion:2,epoch:catalog.epoch,sequence,entityScope:m.scope,entityId:m.id,operation:m.operation,payload:m,createdAt:FieldValue.serverTimestamp()});
        if(m.scope==='library') tx.create(db.doc(root+'syncV2/explorerOps/items/'+m.entity.opId),{sequence,createdAt:FieldValue.serverTimestamp()});
      }
      assertSnapshotFitsFirestore(['users',uid,'snapshots','catalog'],catalog);
      for(const [ref,value] of writes) value===null?tx.delete(ref):tx.set(ref,value);
      tx.set(snapshotRef,catalog);
      tx.set(stateRef,{...state,catalogRevision:catalog.highWater,updatedAt:FieldValue.serverTimestamp()});
      return {ok:true,revision:catalog.highWater,materialId:d.materialId,sha256:sha||d.sha256||null};
    },{maxAttempts:v3?3:10});
  };
}
module.exports={createExplorerFileAdmin,validateText,canonicalLearning};
