'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const { planCatalogRetention, previewCatalogRetention, applyCatalogRetention } = require('./sync-retention.cjs');
const nowMs = Date.UTC(2026, 11, 8);
const day = 86400000;
const state = { epoch: 2, catalogReady: true, progressReady: true, catalogRevision: 205, progressRevision: 8, wordBankRevision: 0 };
const catalog = { schemaVersion: 1, epoch: 2, revision: 205, highWater: 205, folders: [], materials: [], standaloneSubtitles: [], tombstones: [{scope:'materials',id:'old',revision:1}] };
const progress = { schemaVersion: 1, epoch: 2, revision: 8, highWater: 8, entries: [] };
const event = (sequence, days = 31, epoch = 2) => ({
  id: 'e' + String(sequence).padStart(16, '0'), sequence, epoch, protocolVersion: 2, createdAtMs: nowMs - days * day,
});
const plan = (events, overrides = {}) => planCatalogRetention({ uid:'owner', nowMs, state, catalog, progress, events, ...overrides });

test('only expired contiguous prefix is eligible, and retains minimum tail', () => {
  assert.equal(plan(Array.from({length:200}, (_,i)=>event(i+1))).candidateCount, 105);
  assert.deepEqual(plan([event(1),event(2,29),event(3)]).candidates.map(x=>x.sequence),[1]);
  assert.equal(plan([event(1,30)]).candidateCount,0);
  assert.equal(plan([event(106)]).candidateCount,0);
});
test('fails closed on mismatched snapshots, unsupported scope, malformed event or gap', () => {
  assert.throws(()=>plan([event(1)],{state:{...state,progressRevision:9}}),/consistent/);
  assert.throws(()=>plan([event(1)],{state:{...state,wordBankRevision:-1}}),/supported/);
  assert.equal(plan([event(1)],{state:{...state,wordBankRevision:7}}).wordBankRevision,7);
  assert.equal(plan([event(1)],{state:{...state,wordBankV2Revision:7}}).wordBankV2Revision,7);
  assert.throws(()=>plan([event(1),event(3)]),/discontinuous/);
  assert.throws(()=>plan([{...event(1),createdAtMs:undefined}]),/Invalid/);
  assert.throws(()=>plan([event(206)]),/Invalid/);
});
function harness(events) {
  const root='users/owner/';
  const docs=new Map([[root+'syncV2/state',structuredClone(state)],[root+'snapshots/catalog',structuredClone(catalog)],[root+'snapshots/progress',structuredClone(progress)]]);
  const journal=root+'syncV2/catalogEvents/items';
  for(const e of events)docs.set(journal+'/'+e.id,{...e,createdAt:{toMillis:()=>e.createdAtMs}});
  const writes=[];
  const db={
    doc:path=>({path}),
    collection:path=>({path,orderBy:()=>({limit:n=>({query:path,n})})}),
    async runTransaction(fn){
      const pending=[];
      const result=await fn({
        async get(ref){
          if(ref.path===root+'progress')return {docs:[]};
          if(ref.query)return {docs:[...docs].filter(([p])=>p.startsWith(ref.query+'/')).slice(0,ref.n).map(([p,v])=>({id:p.split('/').at(-1),ref:{path:p},data:()=>v}))};
          return {exists:docs.has(ref.path),data:()=>docs.get(ref.path)};
        },
        set(ref,data){pending.push(['set',ref.path,data]);},
        delete(ref){pending.push(['delete',ref.path]);},
      });
      for(const [op,p,v] of pending){writes.push([op,p]);if(op==='delete')docs.delete(p);else docs.set(p,v);}
      return result;
    },
  };
  return {db,docs,writes,root};
}
test('preview is read-only and stale reviewed plans cannot mutate data', async()=>{
  const {db,writes}=harness([event(1),event(2)]);
  const preview=await previewCatalogRetention({db,uid:'owner',nowMs});
  assert.equal(preview.candidateCount,2);assert.equal(writes.length,0);
  await assert.rejects(applyCatalogRetention({db,uid:'owner',nowMs,FieldValue:{serverTimestamp:()=>0},expectedPlanHash:'a'.repeat(64)}),/plan changed/);
  assert.equal(writes.length,0);
});
test('compaction rotates shared epoch atomically, preserves snapshots, tombstones and revisions', async()=>{
  const {db,docs,writes,root}=harness([event(1),event(2),event(3,2)]);
  const preview=await previewCatalogRetention({db,uid:'owner',nowMs});
  const result=await applyCatalogRetention({db,uid:'owner',nowMs,FieldValue:{serverTimestamp:()=>0},expectedPlanHash:preview.planHash});
  assert.deepEqual(result,{deletedCount:2,epoch:3,catalogRevision:205});
  assert.equal(docs.get(root+'syncV2/state').epoch,3);
  assert.deepEqual(docs.get(root+'snapshots/catalog'),{...catalog,epoch:3});
  assert.deepEqual(docs.get(root+'snapshots/progress'),{...progress,epoch:3});
  assert.equal(writes.filter(x=>x[0]==='delete').length,2);
  assert.equal(docs.has(root+'syncV2/catalogEvents/items/'+event(3).id),true);
});
test('no candidates does not rotate epoch or write anything',async()=>{
  const {db,writes}=harness([event(1,2)]);
  const preview=await previewCatalogRetention({db,uid:'owner',nowMs});
  assert.deepEqual(await applyCatalogRetention({db,uid:'owner',nowMs,FieldValue:{serverTimestamp:()=>0},expectedPlanHash:preview.planHash}),{deletedCount:0,epoch:2});
  assert.equal(writes.length,0);
});
