'use strict';

const { createHash } = require('node:crypto');

const ID_PATTERN = /^[A-Za-z0-9_-]{1,128}$/;
const PROGRESS_STATES = new Set(['playing', 'paused', 'stopped', 'completed']);

const isValidId = (value) => typeof value === 'string' && ID_PATTERN.test(value);
const isSafeIntAtLeast = (value, min) => Number.isSafeInteger(value) && value >= min;
const sha256Hex = (value) => createHash('sha256').update(value).digest('hex');

module.exports = {
  ID_PATTERN,
  PROGRESS_STATES,
  isValidId,
  isSafeIntAtLeast,
  sha256Hex,
};
