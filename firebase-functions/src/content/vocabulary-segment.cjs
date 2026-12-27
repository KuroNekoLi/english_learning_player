'use strict';
const {scheduledPointer}=require('../newsroom/scheduled-publication-reader.cjs');
const {createHash}=require('node:crypto');
const {assertLegacySourceCurrent}=require('./content-legacy-source-guard.cjs');
const hash=v=>createHash('sha256').update(v).digest('hex');
const id=v=>typeof v==='string'&&/^[A-Za-z0-9_-]{1,128}$/.test(v);
const digest=v=>typeof v==='string'&&/^[a-f0-9]{64}$/.test(v);
const fail=code=>{throw Error(code);};
function requestRef(data,auth){
 if(!auth||!id(auth.uid)||auth.token?.elpReadOnlyOwnerUid)fail('CONTENT_ACCESS_DENIED');
 if(!data||typeof data!=='object'||Object.keys(data).some(k=>!['content','transcriptSha256','segmentId'].includes(k)))fail('CONTENT_QUERY_INVALID');
 const r=data.content;
 if(!r||typeof r!=='object'||Object.keys(r).some(k=>!['scope','ownerId','materialId','releaseId'].includes(k))||
   !id(r.materialId)||!id(r.releaseId)||!digest(data.transcriptSha256)||typeof data.segmentId!=='string'||!/^cue-[1-9][0-9]{0,5}$/.test(data.segmentId))fail('CONTENT_QUERY_INVALID');
 if(!(r.scope==='platform'&&r.ownerId===null||r.scope==='private'&&r.ownerId===auth.uid))fail('CONTENT_ACCESS_DENIED');
 return r;
}
async function authorizeSegment(db,auth,r,sha,{includeAudio=false}={}){
 const path=r.scope==='platform'?'platformMaterials/'+r.materialId:'users/'+auth.uid+'/privateMaterials/'+r.materialId;
 const head=db.doc(path),release=head.collection('releases').doc(r.releaseId);
 return db.runTransaction(async tx=>{
  const [current,manifest,...grants]=await tx.getAll(head,release,...(r.scope==='platform'?
   [db.doc('users/'+auth.uid+'/platformSearchAccess/state'),db.doc('users/'+auth.uid+'/platformContentGrants/'+r.materialId)]:[]));
  if(!current.exists||current.data().releaseId!==r.releaseId||!manifest.exists)fail('CONTENT_NOT_CURRENT');
  if(r.scope==='platform'&&(!grants[0]?.exists||grants[0].data().allowed!==true||!grants[1]?.exists||grants[1].data().allowed!==true||grants[1].data().releaseId!==r.releaseId))fail('CONTENT_ACCESS_DENIED');
  const scheduled=await scheduledPointer(path=>tx.get(db.doc(path)),current.data(),r.ownerId,r.materialId);
  await assertLegacySourceCurrent(tx,db,r,current.data().legacySourceVersions);
  const row=manifest.data();
  if(typeof row.payloadJson!=='string'||hash(row.payloadJson)!==row.sha256)fail('CONTENT_PAGE_CORRUPT');
  const outer=JSON.parse(row.payloadJson);
  if(hash(outer.manifestJson)!==outer.manifestSha256||outer.manifestSha256!==current.data().manifestSha256)fail('CONTENT_PAGE_CORRUPT');
  const m=JSON.parse(outer.manifestJson);
  if(m.scope!==r.scope||m.ownerId!==r.ownerId||m.materialId!==r.materialId||m.releaseId!==r.releaseId)fail('CONTENT_PAGE_CORRUPT');
  const a=m.artifacts.find(x=>x.slot==='transcript-en'&&x.kind==='transcript');
  if((scheduled&&scheduled.subtitle!==sha)||!a||a.sha256!==sha||!Number.isSafeInteger(a.byteLength)||a.byteLength<1||a.byteLength>2*1024*1024)fail('CONTENT_QUERY_INVALID');
  const objectPath=r.scope==='platform'?'platform-content/'+r.materialId+'/artifacts/'+sha:'users/'+auth.uid+'/contentArtifacts/'+r.materialId+'/'+sha;
  let audio;
  if(includeAudio){
    const descriptor=m.artifacts.find(x=>x.slot==='audio'&&x.kind==='audio');
    const verified=current.data().verifiedArtifacts;
    if((scheduled&&scheduled.media!==descriptor?.sha256)||!descriptor||!digest(descriptor.sha256)||!Number.isSafeInteger(descriptor.byteLength)||
       descriptor.byteLength<1||descriptor.byteLength>200*1024*1024||
       !['audio/mp4','audio/mpeg'].includes(descriptor.mediaType)||!Array.isArray(verified))
      fail('CONTENT_AUDIO_UNVERIFIED');
    const receipt=verified.find(x=>x.slot==='audio');
    if(!receipt||receipt.sha256!==descriptor.sha256||receipt.byteLength!==descriptor.byteLength||
       typeof receipt.generation!=='string'||! /^[1-9][0-9]{0,29}$/.test(receipt.generation))
      fail('CONTENT_AUDIO_UNVERIFIED');
    audio={objectPath:r.scope==='platform'?'platform-content/'+r.materialId+'/artifacts/'+descriptor.sha256:
      'users/'+auth.uid+'/contentArtifacts/'+r.materialId+'/'+descriptor.sha256,
      sha256:descriptor.sha256,byteLength:descriptor.byteLength,mediaType:descriptor.mediaType,objectGeneration:receipt.generation};
  }
  return {objectPath,byteLength:a.byteLength,manifestSha256:outer.manifestSha256,generation:current.data().generation,...(audio?{audio}:{})};
 },{readOnly:true});
}
function extractSegment(bytes,segmentId){
 const text=new TextDecoder('utf-8',{fatal:true}).decode(bytes).replace(/^\uFEFF/,'').replace(/\r\n?/g,'\n').trim();
 const blocks=text.split(/\n[ \t]*\n+/);
 const n=Number(segmentId.slice(4)),lines=blocks[n-1]?.split('\n');
 if(!lines||lines[0].trim()!==String(n))fail('CONTENT_SEGMENT_INVALID');
 const time=lines[1]?.trim().match(/^(\d{2,}):(\d{2}):(\d{2}),(\d{3})\s+-->\s+(\d{2,}):(\d{2}):(\d{2}),(\d{3})(?:\s+.*)?$/);
 if(!time)fail('CONTENT_SEGMENT_INVALID');
 function ms(i){
  const [h,m,s,frac]=time.slice(i,i+4).map(Number);
  const v=((h*60+m)*60+s)*1000+frac;
  if(m>59||s>59||!Number.isSafeInteger(v))fail('CONTENT_SEGMENT_INVALID');
  return v;
 }
 const startMs=ms(1),endMs=ms(5),body=lines.slice(2),split=body.findIndex(v=>/[\u3400-\u9fff\uf900-\ufaff]/u.test(v));
 if(startMs<0||endMs<=startMs||split<1||body.slice(split).some(v=>!/[\u3400-\u9fff\uf900-\ufaff]/u.test(v)))fail('CONTENT_SEGMENT_INVALID');
 const english=body.slice(0,split).join('\n').trim(),translations=body.slice(split).map(v=>v.trim());
 if(!english||english.length>8192||translations.join('\n').length>8192)fail('CONTENT_SEGMENT_INVALID');
 return {english,translations,startMs,endMs};
}
/** Resolve only one selected cue. No duplicate sentence SSOT and no signed
 * media URL. Storage read uses the exact authorized manifest and digest. */
async function resolveVocabularySegment(db,auth,data,loadArtifact){
 const r=requestRef(data,auth),sha=data.transcriptSha256;
 const before=await authorizeSegment(db,auth,r,sha);
 const bytes=await loadArtifact(before.objectPath,before.byteLength);
 if(!Buffer.isBuffer(bytes)||bytes.length!==before.byteLength||hash(bytes)!==sha)fail('CONTENT_ARTIFACT_MISMATCH');
 const result=extractSegment(bytes,data.segmentId);
 const after=await authorizeSegment(db,auth,r,sha);
 if(before.manifestSha256!==after.manifestSha256||before.generation!==after.generation)fail('CONTENT_NOT_CURRENT');
 return result;
}
/** A short-lived bearer URL for the verified audio object, never the latest
 * object at its path. Authorization and release are checked around I/O.
 * Previously issued URLs remain valid until expiry (or object deletion). */
async function resolveVocabularyAudio(db,auth,data,{loadArtifact,signRead,clock=Date.now}){
 const r=requestRef(data,auth),sha=data.transcriptSha256;
 const before=await authorizeSegment(db,auth,r,sha,{includeAudio:true});
 const bytes=await loadArtifact(before.objectPath,before.byteLength);
 if(!Buffer.isBuffer(bytes)||bytes.length!==before.byteLength||hash(bytes)!==sha)fail('CONTENT_ARTIFACT_MISMATCH');
 const segment=extractSegment(bytes,data.segmentId);
 const same=after=>before.manifestSha256===after.manifestSha256&&before.generation===after.generation&&
   ['objectPath','sha256','byteLength','mediaType','objectGeneration'].every(k=>before.audio[k]===after.audio[k]);
 if(!same(await authorizeSegment(db,auth,r,sha,{includeAudio:true})))fail('CONTENT_NOT_CURRENT');
 const expiresAtMs=clock()+120000;
 const url=await signRead(before.audio,expiresAtMs);
 const parsed=new URL(url);
 if(parsed.protocol!=='https:'||parsed.searchParams.get('generation')!==before.audio.objectGeneration)
   fail('CONTENT_AUDIO_UNVERIFIED');
 if(!same(await authorizeSegment(db,auth,r,sha,{includeAudio:true})))fail('CONTENT_NOT_CURRENT');
 return {url,expiresAtMs,startMs:segment.startMs,endMs:segment.endMs,audioSha256:before.audio.sha256,mediaType:before.audio.mediaType};
}
module.exports={resolveVocabularySegment,extractSegment,resolveVocabularyAudio};
