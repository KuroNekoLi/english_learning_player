'use strict';

const { createHash } = require('node:crypto');

function stable(v) {
  if (v === null || typeof v !== 'object') return v;
  if (
    typeof v.toMillis === 'function' &&
    Number.isSafeInteger(v.seconds) &&
    Number.isInteger(v.nanoseconds)
  ) {
    return { $timestamp: [v.seconds, v.nanoseconds] };
  }
  if (Array.isArray(v)) return v.map(stable);
  return Object.fromEntries(
    Object.keys(v)
      .sort()
      .map((k) => [k, stable(v[k])]),
  );
}

const hash = (v) =>
  createHash('sha256').update(JSON.stringify(stable(v))).digest('hex');

module.exports = { stable, hash };
