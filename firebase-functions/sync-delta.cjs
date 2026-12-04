'use strict';

const { createHash } = require('node:crypto');

const entityScopes = Object.freeze({
  materials: 'materials',
  subtitles: 'subtitles',
  learning: 'learning',
  standaloneSubtitles: 'standaloneSubtitles',
  library: 'library',
  progress: 'progress',
  wordBank: 'wordBank',
  wordContexts: 'wordContexts',
});

function operation(before, after) {
  if (!before.exists && after.exists) return 'create';
  if (before.exists && after.exists) return 'update';
  if (before.exists && !after.exists) return 'delete';
  throw new Error('Invalid Firestore write event.');
}

function createJournalWriter({ db, FieldValue }) {
  return async function writeJournal(event, entityScope, entityId, materialId) {
    if (!Object.hasOwn(entityScopes, entityScope) ||
        typeof entityId !== 'string' || entityId.length === 0 ||
        entityId.length > 1000 || entityId.includes('/')) {
      throw new Error('Invalid sync journal source identity.');
    }
    const before = event.data?.before;
    const after = event.data?.after;
    if (!before || !after) throw new Error('Missing sync source snapshots.');
    const source = after.exists ? after : before;
    const ownerId = event.params?.uid;
    if (typeof ownerId !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(ownerId)) {
      throw new Error('Invalid sync journal owner scope.');
    }

    const digest = createHash('sha256')
      .update(`${source.ref.path}\n${event.id}`)
      .digest('hex');
    const journal = db.doc(
      `users/${ownerId}/syncChanges/${entityScope}/events/${digest}`,
    );
    const sourceUpdateTime = source.updateTime?.toDate?.();
    const payload = {
      protocolVersion: 1,
      ownerId,
      eventId: event.id,
      entityScope,
      entityId,
      operation: operation(before, after),
      sourcePath: source.ref.path,
      sourceUpdateTime: sourceUpdateTime?.toISOString() ?? null,
      createdAt: FieldValue.serverTimestamp(),
    };
    if (materialId) payload.materialId = materialId;

    try {
      await db.runTransaction(async (transaction) => {
        const current = await transaction.get(journal);
        if (current.exists) {
          if (current.data()?.eventId !== event.id) {
            throw new Error('Sync journal event ID collision.');
          }
          return;
        }
        transaction.create(journal, payload);
      });
    } catch (error) {
      // Firestore retries may invoke this handler more than once. The
      // transaction above handles same-ID duplicates; unexpected failures
      // propagate so the configured trigger retry can repair them.
      throw error;
    }
  };
}

module.exports = { createJournalWriter, entityScopes, operation };
