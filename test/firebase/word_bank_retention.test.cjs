'use strict';
const test=require('node:test');
const assert=require('node:assert/strict');
const {planWordBankRetention,runWordBankRetention}=require('../../firebase-functions/word-bank-retention.cjs');
const {runScheduledRetention}=require('../../firebase-functions/sync-retention-schedule.cjs');
const DAY=86400000, nowMs=100*DAY, uid='owner';
const generation='a'.repeat(32),oldGeneration='b'.repeat(32);
const state={epoch:2,wordBankReady:true,wordBankRevision:0,wordBankV2Revision:250};
const manifest={schemaVersion:1,ownerId:uid,revision:160,generation,chunkCount:1,entryCount:1};
const event=(sequence,age=31)=>({id:'e'+String(sequence).padStart(16,'0'),sequence,epoch:2,protocolVersion:2,createdAtMs:nowMs-age*DAY});
const chunk=(generation,age=31)=>({id:generation+'-000000',ownerId:uid,schemaVersion:1,generation,index:0,createdAtMs:nowMs-age*DAY});
const args={uid,nowMs,state,manifest,manifestUpdatedAtMs:nowMs-2*DAY};
test('compaction threshold is independent from age and never prunes beyond the snapshot or the minimum tail',()=>{
  const plan=planWordBankRetention({...args,events:Array.from({length:160},(_,i)=>event(i+1))});
  assert.equal(plan.compact,false);
  assert.equal(plan.eventIds.length,150);
  const stale={...manifest,revision:100};
  const pending=planWordBankRetention({...args,manifest:stale,events:Array.from({length:160},(_,i)=>event(i+1))});
  assert.equal(pending.compact,true);
  assert.equal(pending.eventIds.length,100);
});
test('old events are only a contiguous age-eligible prefix',()=>{
  const p=planWordBankRetention({...args,events:[event(1),event(2,29),event(3)]});
  assert.deepEqual(p.eventIds,[event(1).id]);
  assert.throws(()=>planWordBankRetention({...args,events:[event(1),event(3)]}),/discontinuous/);
  assert.throws(()=>planWordBankRetention({...args,events:[{...event(1),epoch:3}]}),/Invalid/);
});
test('chunk cleanup protects current generation, recent generations, new manifests and foreign records',()=>{
  const chunks=[chunk(generation),chunk(oldGeneration),chunk('c'.repeat(32),29),{...chunk('d'.repeat(32)),ownerId:'foreign'}];
  assert.deepEqual(planWordBankRetention({...args,chunks}).chunkIds,[chunk(oldGeneration).id]);
  assert.deepEqual(planWordBankRetention({...args,chunks,manifestUpdatedAtMs:nowMs-DAY+1}).chunkIds,[]);
  assert.deepEqual(planWordBankRetention({...args,chunks,manifestUpdatedAtMs:undefined}).chunkIds,[]);
});
test('invalid ready baseline is rejected and disabled mode makes no Firestore calls',async()=>{
  for(const m of [{...manifest,ownerId:'foreign'},{...manifest,revision:251},{...manifest,chunkCount:33},{...manifest,entryCount:0}])
    assert.throws(()=>planWordBankRetention({...args,manifest:m}),/valid ready baseline/);
  const db={doc(){throw Error('unexpected read');},runTransaction(){throw Error('unexpected read');}};
  assert.deepEqual(await runWordBankRetention({db,mode:'off'}),{status:'disabled'});
  assert.deepEqual(await runScheduledRetention({db,mode:'off'}),{catalog:{status:'disabled'},wordBank:{status:'disabled'}});
  await assert.rejects(runWordBankRetention({db,mode:'invalid',uid}),/Unsupported/);
});
