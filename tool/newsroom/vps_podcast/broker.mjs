// Runs separately from the generator. No publisher secrets or OAuth tokens in argv/logs.
import { createFirebaseServiceAccountTokenProvider } from '/app/dist/coordinator/firebase-service-account.js';
import { createHash } from 'node:crypto';
const project = 'english-learning-player-auth';
const target = 'codepilot-original-worker@english-learning-player-auth.iam.gserviceaccount.com';
const safeFetch = (u, options) => fetch(u, {...options, redirect: 'error', signal: AbortSignal.timeout(25000)});
const tokenFor = createFirebaseServiceAccountTokenProvider({
  credentialFile: '/run/secrets/publisher', expectedProject: project, fetcher: safeFetch,
});
const token = await tokenFor();
async function read(url, data) {
  const res = await safeFetch(url, {
    method: data ? 'POST' : 'GET',
    headers: {Authorization: 'Bearer ' + token, 'Content-Type':'application/json'},
    body: data ? JSON.stringify(data) : undefined
  });
  if (!res.ok) throw Error('Google request failed: ' + res.status + ' ' + new URL(url).hostname);
  return res;
}
if (process.argv[2] === 'mint') {
  const reply = await read('https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/' + target + ':generateAccessToken',
    {scope:['https://www.googleapis.com/auth/cloud-platform'], lifetime:'1800s'});
  const {accessToken, expireTime} = await reply.json();
  if (!accessToken || Date.parse(expireTime) <= Date.now()) throw Error('No short-lived credentials');
  process.stdout.write(JSON.stringify({accessToken}));
} else if (process.argv[2] === 'index') {
  const doc = await (await read('https://firestore.googleapis.com/v1/projects/' + project +
    '/databases/(default)/documents/platformCatalog/v1/newsroom/current')).json();
  const digest = doc.fields.indexSha256.stringValue;
  if (!/^[a-f0-9]{64}$/.test(digest)) throw Error('Bad index pointer');
  const url = 'https://storage.googleapis.com/storage/v1/b/' + project + '.firebasestorage.app/o/' +
    encodeURIComponent('platform-newsroom/indexes/' + digest + '.json') + '?alt=media';
  const data = Buffer.from(await (await read(url)).arrayBuffer());
  if (createHash('sha256').update(data).digest('hex') !== digest) throw Error('Index digest mismatch');
  process.stdout.write(JSON.stringify(JSON.parse(data).map(
    ({kind,materialId,audioSha256,subtitleSha256,sound,issuedAt}) =>
      ({kind,materialId,audioSha256,subtitleSha256,sound,issuedAt}))));
} else {
  throw Error('Unknown operation');
}
