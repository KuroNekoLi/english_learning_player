'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const {createWriterMaintenance}=require('../../firebase-functions/src/shared/writer-maintenance.cjs');
class HttpsError extends Error {constructor(code,message){super(message);this.code=code;}}
test('writer maintenance denies callable mutations and skips retention before side effects',async()=>{
  let frozen=false,calls=0;
  const gate=createWriterMaintenance({isFrozen:()=>frozen,HttpsError});
  const handler=gate.callable(async v=>{calls++;return v;});
  const schedule=gate.scheduled(async()=>{calls++;return {status:'ran'};});
  assert.equal(await handler('before'),'before');
  frozen=true;
  await assert.rejects(handler('during'),{code:'unavailable'});
  assert.deepEqual(await schedule(),{status:'maintenance_frozen'});
  assert.equal(calls,1);
  frozen=false;
  assert.deepEqual(await schedule(),{status:'ran'});
  assert.equal(await handler('after'),'after');
  assert.equal(calls,3);
});
test('invalid maintenance flag fails closed',async()=>{
  const gate=createWriterMaintenance({isFrozen:()=>undefined,HttpsError});
  await assert.rejects(gate.callable(async()=>assert.fail('unexpected write'))({}),/Invalid writer/);
});
