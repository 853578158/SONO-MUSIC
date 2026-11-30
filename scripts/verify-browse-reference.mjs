import { readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const reference = path.resolve(root, '../sono-player');
const contract = JSON.parse(readFileSync(path.join(root, 'Tests/Fixtures/browse-reference-contract.json'), 'utf8'));
const git = args => execFileSync('git', args, { cwd: reference, encoding: 'utf8' }).trim();
if (git(['rev-parse', 'HEAD']) !== contract.commit) throw Error('Electron reference HEAD differs from the pinned commit');
for (const [name, expected] of Object.entries(contract.sourceFingerprints)) {
  const saved = execFileSync('git', ['show', `${contract.commit}:${name}`], { cwd: reference });
  const current = readFileSync(path.join(reference, name));
  for (const [kind, bytes] of [['commit', saved], ['working source', current]]) {
    const actual = createHash('sha256').update(bytes).digest('hex');
    if (actual !== expected) throw Error(`${name}: ${kind} does not match the audited source fingerprint`);
  }
}
const ids = contract.rules.map(rule => rule.id);
if (ids.length !== new Set(ids).size) throw Error('Duplicate rule IDs');
console.log(JSON.stringify({ commit: contract.commit, verifiedSources: Object.keys(contract.sourceFingerprints).length,
  indexedRules: ids.length, boundary: 'Reference integrity only; does not certify complete extraction or implementation parity.' }, null, 2));
