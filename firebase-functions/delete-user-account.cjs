'use strict';

const { isReadOnlyLogin } = require('./access.cjs');

const uidPattern = /^[A-Za-z0-9_-]{1,128}$/;
const REQUIRED_CONFIRM_PHRASE = 'DELETE_MY_ACCOUNT';

/**
 * Permanently deletes the caller's personal account data (Apple 5.1.1(v) and
 * Google Play compliance). Never touches `platformCatalog/v1`, `platform/`,
 * or any other user's data.
 */
function createDeleteUserAccountHandler({ db, bucket, auth, HttpsError }) {
  return async (request) => {
    const uid = request.auth?.uid;
    if (!uid || !uidPattern.test(uid)) {
      throw new HttpsError('unauthenticated', 'Sign in to delete your account.');
    }
    if (isReadOnlyLogin(request.auth?.token)) {
      throw new HttpsError(
        'permission-denied',
        'Read-only login cannot delete the owner account.',
      );
    }
    if (request.data?.confirmPhrase !== REQUIRED_CONFIRM_PHRASE) {
      throw new HttpsError(
        'invalid-argument',
        'Account deletion requires explicit confirmation.',
      );
    }

    const userRef = db.doc(`users/${uid}`);
    if (typeof db.recursiveDelete === 'function') {
      await db.recursiveDelete(userRef);
    } else if (typeof userRef.delete === 'function') {
      await userRef.delete();
    }

    if (bucket && typeof bucket.deleteFiles === 'function') {
      await bucket.deleteFiles({ prefix: `users/${uid}/`, force: true });
    }

    try {
      await auth.deleteUser(uid);
    } catch (error) {
      if (error?.code !== 'auth/user-not-found') {
        throw error;
      }
    }

    return { deleted: true, uid };
  };
}

module.exports = {
  createDeleteUserAccountHandler,
  REQUIRED_CONFIRM_PHRASE,
};
