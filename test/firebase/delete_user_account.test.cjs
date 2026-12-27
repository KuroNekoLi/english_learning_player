'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
class HttpsError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}
const {
  createDeleteUserAccountHandler,
  REQUIRED_CONFIRM_PHRASE,
} = require('../../firebase-functions/src/auth/delete-user-account.cjs');

function makeDeps({ authError = null } = {}) {
  const deletedDocs = [];
  const deletedPrefixes = [];
  const deletedUsers = [];
  const db = {
    doc: (path) => ({ path }),
    recursiveDelete: async (ref) => { deletedDocs.push(ref.path); },
  };
  const bucket = {
    deleteFiles: async (opts) => { deletedPrefixes.push(opts.prefix); },
  };
  const auth = {
    deleteUser: async (uid) => {
      if (authError) throw authError;
      deletedUsers.push(uid);
    },
  };
  return {
    deletedDocs,
    deletedPrefixes,
    deletedUsers,
    handler: createDeleteUserAccountHandler({ db, bucket, auth, HttpsError }),
  };
}

test('rejects unauthenticated, read-only, and unconfirmed account deletions', async () => {
  const d = makeDeps();
  await assert.rejects(
    d.handler({ data: { confirmPhrase: REQUIRED_CONFIRM_PHRASE } }),
    { code: 'unauthenticated' },
  );
  await assert.rejects(
    d.handler({
      auth: { uid: 'reader1', token: { elpReadOnlyOwnerUid: 'owner1' } },
      data: { confirmPhrase: REQUIRED_CONFIRM_PHRASE },
    }),
    { code: 'permission-denied' },
  );
  await assert.rejects(
    d.handler({
      auth: { uid: 'user1', token: {} },
      data: { confirmPhrase: 'WRONG' },
    }),
    { code: 'invalid-argument' },
  );
  assert.deepEqual(d.deletedDocs, []);
  assert.deepEqual(d.deletedPrefixes, []);
  assert.deepEqual(d.deletedUsers, []);
});

test('deletes only caller personal data and treats missing auth user as idempotent', async () => {
  const d = makeDeps();
  const res = await d.handler({
    auth: { uid: 'user_abc', token: {} },
    data: { confirmPhrase: REQUIRED_CONFIRM_PHRASE },
  });
  assert.deepEqual(res, { deleted: true, uid: 'user_abc' });
  assert.deepEqual(d.deletedDocs, ['users/user_abc']);
  assert.deepEqual(d.deletedPrefixes, ['users/user_abc/']);
  assert.deepEqual(d.deletedUsers, ['user_abc']);

  const d2 = makeDeps({ authError: { code: 'auth/user-not-found' } });
  const res2 = await d2.handler({
    auth: { uid: 'user_gone', token: {} },
    data: { confirmPhrase: REQUIRED_CONFIRM_PHRASE },
  });
  assert.deepEqual(res2, { deleted: true, uid: 'user_gone' });
});
