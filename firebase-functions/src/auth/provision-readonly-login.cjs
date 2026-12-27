'use strict';

const { isGoogleOwner, readerEmail } = require('./access.cjs');

function createProvisionReadOnlyLoginHandler({ auth, HttpsError, allowedOwnerUid }) {
  return async (request) => {
    const ownerUid = request.auth?.uid;
    const configuredOwner = allowedOwnerUid().trim();
    if (!isGoogleOwner(request.auth?.token, ownerUid, configuredOwner)) {
      throw new HttpsError('permission-denied', 'This account cannot provision the reader.');
    }

    const username = request.data?.username;
    const password = request.data?.password;
    if (
      username !== 'kuroneko_li' ||
      typeof password !== 'string' ||
      password.length < 6 ||
      password.length > 4096
    ) {
      throw new HttpsError('invalid-argument', 'Invalid reader credentials.');
    }

    const firebaseConfig = JSON.parse(process.env.FIREBASE_CONFIG || '{}');
    const projectId = process.env.GCLOUD_PROJECT || firebaseConfig.projectId || '';
    const email = readerEmail(username, projectId);
    let reader;
    let created = false;
    try {
      try {
        reader = await auth.getUserByEmail(email);
        if (reader.customClaims?.elpReadOnlyOwnerUid !== ownerUid) {
          throw new HttpsError('already-exists', 'The reader identity is already assigned.');
        }
        await auth.updateUser(reader.uid, { password, disabled: false });
        reader = await auth.getUser(reader.uid);
      } catch (error) {
        if (error instanceof HttpsError) throw error;
        if (error.code !== 'auth/user-not-found') throw error;
        reader = await auth.createUser({ email, password, displayName: username });
        created = true;
      }
      await auth.setCustomUserClaims(reader.uid, {
        ...(reader.customClaims ?? {}),
        elpReadOnlyOwnerUid: ownerUid,
      });
      return { readerUid: reader.uid };
    } catch (error) {
      if (created && reader?.uid) {
        try {
          await auth.deleteUser(reader.uid);
        } catch (_) {
          // Keep the provisioning failure; no credential or token is logged.
        }
      }
      if (error instanceof HttpsError) throw error;
      if (error.code === 'auth/email-already-exists') {
        throw new HttpsError('already-exists', 'The reader identity is already assigned.');
      }
      throw new HttpsError('internal', 'Unable to provision the reader account.');
    }
  };
}

module.exports = { createProvisionReadOnlyLoginHandler };
