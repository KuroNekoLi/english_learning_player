'use strict';
const {domainPaths,validateDomainState}=require('./sync-v3-domain.cjs');
const {combineCatalogPartitions,partitionPath}=require('./sync-v3-catalog-partitions.cjs');
const {sourceTarget,authoritativeRecord,equivalent,buildCatalogPlan}=require('./sync-v3-catalog.cjs');
const {planSnapshotUpdate}=require('./category-taxonomy.cjs');
async function readExplorerCatalogV3({db,tx,uid}){
  const paths=domainPaths(uid,'catalog');
  const [sd,md]=await Promise.all([tx.get(db.doc(paths.state)),tx.get(db.doc(paths.manifest))]);
  if(md.data()?.protocolVersion!==3||md.data()?.status!=='ACTIVE')throw new Error('V3 manifest inactive.');
  const state=validateDomainState(sd.data(),'catalog'),count=state.partitionCount;
  if(!state.ready||![1,2,4,8,16,32,64].includes(count))throw new Error('Catalog not ready.');
  const parts=new Map(await Promise.all(Array.from({length:count},async(_,index)=>{
    const path=partitionPath(uid,state.generation,index,count),doc=await tx.get(db.doc(path)),part=doc.data();
    if(!part||part.index!==index)throw new Error('Partition missing or index mismatch.');
    return [index,{path,part}];
  })));
  const catalog=combineCatalogPartitions({uid,parts:[...parts.values()].map(v=>v.part),generation:state.generation,count,revision:state.revision});
  return {paths,state,parts,catalog};
}
async function commitExplorerCatalogV3({db,tx,FieldValue,uid,view,writes,extraTargets=[]}){
  const {paths,state,parts,catalog}=view,root='users/'+uid+'/',pending=new Map(),targets=new Map();
  const add=t=>targets.set(t.scope+':'+t.id,t);
  for(const [ref,value] of writes){
    if(!ref.path.startsWith(root)||pending.has(ref.path))throw new Error('Invalid Explorer write set.');
    pending.set(ref.path,value);
    const relative=ref.path.slice(root.length);
    if(/^(mediaAssets|materialIdentities)\//.test(relative))continue;
    try{add(sourceTarget(relative));}catch(error){
      // Physical delete may include historical non-projected child manifests.
      if(value!==null||!/^materials\/[A-Za-z0-9_-]+\/(subtitleTracks|learningDocuments)\/[^/]+$/.test(relative))throw error;
    }
  }
  if(!targets.size||targets.size>80||writes.length>450)throw new Error('Explorer write set exceeds bounds.');
  const read=path=>tx.get(db.doc(path));
  const overlay=async path=>pending.has(path)?{exists:pending.get(path)!==null,data:()=>pending.get(path)}:read(path);
  const list=[...targets.values()],checked=new Map(targets);
  for(const t of extraTargets)checked.set(t.scope+':'+t.id,t);
  const addAncestor=id=>{
    const visited=new Set();
    while(id){
      if(visited.has(id))throw new Error('Catalog folder cycle.');
      visited.add(id);
      const t={scope:'folders',id};checked.set('folders:'+id,t);
      id=catalog.folders.find(f=>f.id===id)?.parentId??null;
    }
  };
  for(const t of list){
    const prior=catalog[t.scope].find(x=>x.id===t.id);
    if(t.scope==='folders')addAncestor(prior?.parentId);
    if(t.scope==='materials')for(const id of prior?.folderIds??[])addAncestor(id);
  }
  for(const value of pending.values()){
    if(value?.field==='folderParent')addAncestor(value.value);
    if(value?.field==='materialFolders')for(const id of JSON.parse(value.value))addAncestor(id);
  }
  if(checked.size>160)throw new Error('Explorer dependency bound exceeded.');
  for(const t of checked.values()){
    const prior=catalog[t.scope].find(x=>x.id===t.id)??null;
    const actual=await authoritativeRecord({read,uid,target:t,generation:state.generation,sequence:0});
    if(!equivalent(t.scope,prior,actual))throw new Error('Canonical source changed before projection.');
  }
  const records=await Promise.all(list.map(target=>authoritativeRecord({read:overlay,uid,target,generation:state.generation,sequence:0})));
  const removed=new Set(list.filter((t,i)=>t.scope==='folders'&&!records[i]).map(t=>t.id));
  if(removed.size){
    // Explicit destructive operation only: reject any unprojected surviving references.
    const page=await tx.get(db.collection(root+'libraryChanges').where('field','in',['folderParent','materialFolders']).limit(2001));
    if(page.size>2000)throw new Error('Folder deletion validation bound exceeded.');
    for(const d of page.docs){
      const v=pending.has(d.ref.path)?pending.get(d.ref.path):d.data();
      if(!v)continue;
      const ids=v.field==='folderParent'?[v.value]:JSON.parse(v.value);
      if(!ids.some(id=>removed.has(id)))continue;
      const t={scope:v.field==='folderParent'?'folders':'materials',id:v.entityId};
      if(await authoritativeRecord({read:overlay,uid,target:t,generation:state.generation,sequence:0}))
        throw new Error('Surviving reference to deleted folder.');
    }
  }
  const plan=buildCatalogPlan({uid,state,list,parts,records});
  const revision=state.revision+plan.events.length;
  const next=combineCatalogPartitions({uid,parts:[...parts.values()].map(v=>v.part),generation:state.generation,count:state.partitionCount,revision});
  const folders=new Map(next.folders.map(f=>[f.id,f]));
  for(const f of folders.values()){
    const visited=new Set([f.id]);let parent=f.parentId;
    while(parent){if(visited.has(parent)||!folders.has(parent))throw new Error('Invalid folder hierarchy.');visited.add(parent);parent=folders.get(parent).parentId;}
  }
  if(next.materials.some(m=>m.folderIds.some(id=>!folders.has(id))))throw new Error('Invalid material placement.');
  const roots=next.folders.filter(f=>!f.parentId);
  if(folders.size&&(roots.length!==1||roots[0].name!=='英文學習'))throw new Error('Invalid catalog root.');
  if(writes.length+plan.events.length+plan.snapshots.length+1>450)throw new Error('Explorer transaction bound exceeded.');
  const category=await planSnapshotUpdate({db,tx,uid,changes:[...pending.values()].filter(v=>v?.field?.startsWith('folder'))});
  for(const [ref,value] of writes)value===null?tx.delete(ref):tx.set(ref,value);
  if(category)tx.set(category.ref,category.next);
  for(const s of plan.snapshots)tx.set(db.doc(s.path),s.data);
  for(const [i,e] of plan.events.entries()){
    const sequence=state.revision+i+1;
    tx.create(db.doc(paths.event(state.generation,sequence)),{...e,protocolVersion:3,domain:'catalog',generation:state.generation,sequence,createdAt:FieldValue.serverTimestamp()});
  }
  if(plan.events.length)tx.update(db.doc(paths.state),{revision,updatedAt:FieldValue.serverTimestamp()});
  return revision;
}
module.exports={readExplorerCatalogV3,commitExplorerCatalogV3};
