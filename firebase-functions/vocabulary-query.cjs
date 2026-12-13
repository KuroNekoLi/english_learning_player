'use strict';
const {scheduledDecisionPath,scheduledPointer}=require('./scheduled-publication-reader.cjs');
const {createHash}=require('node:crypto');
const hash=v=>createHash('sha256').update(v).digest('hex');
const id=v=>typeof v==='string'&&/^[A-Za-z0-9_-]{1,128}$/.test(v);
const CURSOR=/^[a-f0-9]{64}-[0-9]{4}$/;
const PAGE_BUDGET=6;
const deny=()=>{throw Error('CONTENT_ACCESS_DENIED');};
function queryArgs(data){
  if(!data||typeof data!=='object'||Array.isArray(data)||Object.keys(data).some(k=>!['word','scope','cursor'].includes(k))||
    typeof data.word!=='string'||data.word.length>128||!/^[a-z]+(?:'[a-z]+)*$/.test(data.word)||
    !['platform','private'].includes(data.scope)||
    !(data.cursor==null||typeof data.cursor==='string'&&CURSOR.test(data.cursor)))throw Error('CONTENT_QUERY_INVALID');
  return data;
}
function decodePage(doc,scope,uid,lemma){
  const row=doc.data();
  if(typeof row.payloadJson!=='string'||Buffer.byteLength(row.payloadJson)>128*1024||hash(row.payloadJson)!==row.sha256)throw Error('CONTENT_PAGE_CORRUPT');
  const p=JSON.parse(row.payloadJson),r=p.content;
  if(!r||r.scope!==scope||r.ownerId!==(scope==='platform'?null:uid)||!id(r.materialId)||!id(r.releaseId)||
    p.lemma!==lemma||row.lemma!==lemma||row.searchScope!==(scope==='platform'?'platform':'private:'+uid)||
    typeof p.title!=='string'||!p.title.trim()||p.title.length>1024||! /^[a-f0-9]{64}$/.test(p.manifestSha256)||
    !/^[a-f0-9]{64}$/.test(p.transcriptSha256)||!Number.isSafeInteger(p.page)||p.page<0||p.page>2000||
    !Array.isArray(p.postings)||p.postings.length<1||p.postings.length>50)throw Error('CONTENT_PAGE_CORRUPT');
  const headPath=scope==='platform'?'platformMaterials/'+r.materialId:'users/'+uid+'/privateMaterials/'+r.materialId;
  const key=hash(JSON.stringify([headPath,r.releaseId]))+'-'+String(p.page).padStart(4,'0');
  if(row.sortKey!==key||doc.ref.path!==headPath+'/releases/'+r.releaseId+'/occurrencePages/'+hash(lemma)+'-'+p.page)throw Error('CONTENT_PAGE_CORRUPT');
  const seen=new Set();
  for(const q of p.postings){
    if(!id(q.segmentId)||seen.has(q.segmentId)||!Number.isSafeInteger(q.startMs)||!Number.isSafeInteger(q.endMs)||q.startMs<0||q.endMs<=q.startMs)throw Error('CONTENT_PAGE_CORRUPT');
    seen.add(q.segmentId);
  }
  return {headPath,p,key};
}
/** One indexed query per scope. No catalog enumeration. Check visibility
 * and exact-release entitlement in the same read transaction. The cursor
 * advances over scanned pages, including denied/stale pages, so empty pages
 * are not necessarily end-of-results. No server-initiated continuation.
 */
async function searchVocabulary(db,auth,data){
  if(!auth||!id(auth.uid)||auth.token?.elpReadOnlyOwnerUid)deny();
  const uid=auth.uid,{word,scope,cursor}=queryArgs(data);
  return db.runTransaction(async tx=>{
    let accessRead=0;
    if(scope==='platform'){
      const access=await tx.get(db.doc('users/'+uid+'/platformSearchAccess/state'));
      accessRead=1;
      if(!access.exists||access.data().allowed!==true)deny();
    }
    let query=db.collectionGroup('occurrencePages')
      .where('searchScope','==',scope==='platform'?'platform':'private:'+uid)
      .where('lemma','==',word).orderBy('sortKey').limit(PAGE_BUDGET);
    if(cursor!=null)query=query.startAfter(cursor);
    const result=await tx.get(query);
    const pages=result.docs.map(d=>decodePage(d,scope,uid,word));
    const refs=new Map();
    for(const {headPath,p} of pages){
      refs.set(headPath,db.doc(headPath));
      if(scope==='platform'){
        const path='users/'+uid+'/platformContentGrants/'+p.content.materialId;
        refs.set(path,db.doc(path));
      }
    }
    const snapshots=refs.size?await tx.getAll(...refs.values()):[];
    const byPath=new Map([...refs.keys()].map((k,i)=>[k,snapshots[i]]));
    const eligible=[],decisionRefs=new Map();
    for(const {headPath,p} of pages){
      const head=byPath.get(headPath);
      if(!head?.exists||head.data().releaseId!==p.content.releaseId||head.data().manifestSha256!==p.manifestSha256)continue;
      if(scope==='platform'){
        const grant=byPath.get('users/'+uid+'/platformContentGrants/'+p.content.materialId);
        if(!grant?.exists||grant.data().allowed!==true||grant.data().releaseId!==p.content.releaseId)continue;
      }
      const row=head.data(), path=scheduledDecisionPath(row);
      if(path&&!decisionRefs.has(path))decisionRefs.set(path,db.doc(path));
      eligible.push({p,row,path});
    }
    // Read each decision once in this transaction's snapshot. Every match
    // still checks its own owner, material, binding and transcript digest.
    const decisions=decisionRefs.size?await tx.getAll(...decisionRefs.values()):[];
    const byDecision=new Map([...decisionRefs.keys()].map((path,i)=>[path,decisions[i]]));
    const matches=[];
    for(const {p,row,path} of eligible){
      if(path&&(await scheduledPointer(key=>byDecision.get(key),row,p.content.ownerId,p.content.materialId)).subtitle!==p.transcriptSha256)continue;
      matches.push({content:p.content,title:p.title,transcriptSha256:p.transcriptSha256,postings:p.postings});
    }
    return {matches,nextCursor:pages.length===PAGE_BUDGET?pages.at(-1).key:null,
      // Internal diagnostic, never equate to billed reads.
      readPositions:accessRead+pages.length+refs.size+decisionRefs.size};
  },{readOnly:true});
}
module.exports={searchVocabulary,PAGE_BUDGET,queryArgs};
