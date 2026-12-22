'use strict';

const { initializeApp } = require('firebase-admin/app');
const { getFirestore } = require('firebase-admin/firestore');
const { getStorage } = require('firebase-admin/storage');
const { onRequest } = require('firebase-functions/v2/https');
const { createStorageDebugGateway } = require('./debug-newsroom-gateway.cjs');

initializeApp();

exports.debugNewsroomGateway = onRequest({
  region: process.env.ELP_PROGRESS_REGION || 'us-central1',
  timeoutSeconds: 60,
  memory: '256MiB',
  invoker: 'public',
}, createStorageDebugGateway({ bucket: getStorage().bucket(), db: getFirestore() }));
