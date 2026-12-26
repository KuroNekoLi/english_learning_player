// Provision once, inside Coordinator only, using its authenticated worker administration API.
// Stdout is a secret. The installer connects it directly to a protected file.
const worker = 'elp-daily-podcast-linux-v1';
const admin = process.env.WORKFLOW_COORDINATOR_ADMIN_TOKEN;
if (!admin) throw Error('Coordinator admin environment is missing');
const res = await fetch('http://127.0.0.1:8090/api/v1/admin/workers', {
  method:'POST', redirect:'error', signal:AbortSignal.timeout(15000),
  headers:{'content-type':'application/json','x-coordinator-admin-token':admin,'idempotency-key':worker},
  body:JSON.stringify({worker_id:worker,device_id:worker,runtime_id:'elp-podcast',
    session_id:worker,instance_id:worker,platform:'linux',capabilities:['bbc.pipeline']})
});
if (!res.ok) throw Error('Worker enrollment failed: ' + res.status);
const row=await res.json();
if (row.worker_id !== worker || !/^[A-Za-z0-9._:-]{32,512}$/.test(row.token) ||
    row.capabilities?.length !== 1 || row.capabilities[0] !== 'bbc.pipeline') throw Error('Invalid enrollment');
process.stdout.write(JSON.stringify({workerId:worker,token:row.token}));
