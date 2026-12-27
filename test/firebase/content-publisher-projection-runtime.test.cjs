'use strict';
const test=require('node:test'),assert=require('node:assert/strict');
const {validatePublisherIdentity,createPublisherProjection}=require('../../firebase-functions/src/content/content-publisher-projection-runtime.cjs');
const project='demo-publisher-identity';
test('only the pre-existing project-bound Publisher identity is accepted',()=>{
 const valid={projectId:project,clientEmail:'bbc-workflow-publisher@'+project+'.iam.gserviceaccount.com'};
 assert.doesNotThrow(()=>validatePublisherIdentity(valid,project));
 for(const x of [{...valid,projectId:'foreign-project'},{...valid,clientEmail:'elp-content-projection@'+project+'.iam.gserviceaccount.com'},null])
  assert.throws(()=>validatePublisherIdentity(x,project),/IDENTITY_MISMATCH/);
});
test('invalid target is denied before runtime or credential access',async()=>{
 await assert.rejects(()=>createPublisherProjection({project,bucket:'foreign-bucket',ownerId:'fixture',serviceAccountFile:'not-a-file'}),/CONFIG_INVALID/);
});
