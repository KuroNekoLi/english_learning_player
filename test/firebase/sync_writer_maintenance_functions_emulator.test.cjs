'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
test('deployed callable wrappers reject requests before mutation while frozen',
 {skip:process.env.ELP_RUN_WRITER_FREEZE_TEST!=='1',timeout:30000},async()=>{
  assert.match(process.env.FIRESTORE_EMULATOR_HOST??'',/^(localhost|127\.0\.0\.1):\d+$/);
  // Fixed local demo emulator URL. Never call production endpoints.
  const port=Number(process.env.ELP_FUNCTIONS_EMULATOR_PORT??require('../../firebase.emulator.json').emulators.functions.port);
  assert.ok(Number.isInteger(port)&&port>=1024&&port<=65535);
  for(const name of ['syncProgress','manageExplorerLibrary','manageExplorerFile','manageExplorerStorage']){
    const response=await fetch('http://127.0.0.1:'+port+'/demo-elp-wp37/us-central1/'+name,
      {method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({data:{}})});
    const body=await response.json();
    assert.equal(response.status,503,name);
    assert.equal(body.error.status,'UNAVAILABLE',name);
    assert.match(body.error.message,/sync maintenance/i);
  }
});
