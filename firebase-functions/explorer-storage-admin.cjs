'use strict';
const {buildStorageGcDryRun,collectReferences}=require('./storage-gc-dry-run.cjs');
function createExplorerStorageAdmin({db,bucket,HttpsError,ownerUid}){
  return async request=>{
    const uid=request.auth?.uid;
    const fail=(code,message)=>{throw new HttpsError(code,message)};
    if(!uid||uid!==ownerUid()||request.auth.token?.firebase?.sign_in_provider!=='google.com'||request.auth.token?.elpReadOnlyOwnerUid)fail('permission-denied','需要教材擁有者登入');
    const d=request.data||{},root='users/'+uid+'/';
    if(d.action==='audit'){
      const report=await buildStorageGcDryRun({db,bucket,uid});
      return {candidateCount:report.candidateCount,scannedObjectCount:report.scannedObjectCount,minAgeDays:report.minAgeDays,candidates:report.candidates};
    }
    if(!['inspect','delete'].includes(d.action)||typeof d.path!=='string'||!d.path.startsWith(root))fail('invalid-argument','操作無效');
    const match=d.path.slice(root.length).match(/^(subtitles|learning)\/([A-Za-z0-9_-]{1,128})\/([a-f0-9]{64}|current)$/);
    if(!match||match[2].startsWith('standalone-')||(match[1]==='subtitles'&&match[3]==='current'))fail('failed-precondition','僅支援已刪除教材的字幕與 Learning 檔案，不清理共用音檔或獨立字幕');
    const materialId=match[2];
    const [material,tombstone,catalog,refs]=await Promise.all([
      db.doc(root+'materials/'+materialId).get(),
      db.doc(root+'libraryChanges/materialDeleted_'+materialId).get(),
      db.doc(root+'snapshots/catalog').get(),
      collectReferences(db,uid)
    ]);
    if(material.exists||!tombstone.exists||tombstone.data()?.value!=='1'||!catalog.exists||catalog.data()?.materials?.some(m=>m.id===materialId)||refs.has(d.path))fail('failed-precondition','教材仍存在、未確認刪除或檔案仍有引用');
    const file=bucket.file(d.path);
    const [metadata]=await file.getMetadata();
    const generation=String(metadata.generation||'');
    if(!/^\d+$/.test(generation))fail('failed-precondition','無法確認 Storage 版本');
    if(d.action==='inspect')return {path:d.path,generation,size:Number(metadata.size||0),eligible:true};
    if(typeof d.generation!=='string'||d.generation!==generation)fail('aborted','檔案已更新，請重新確認');
    await bucket.file(d.path,{preconditionOpts:{ifGenerationMatch:generation}}).delete();
    return {deleted:true,path:d.path};
  };
}
module.exports={createExplorerStorageAdmin};