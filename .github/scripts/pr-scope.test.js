'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { classify, run } = require('./pr-scope');
const changed = (...paths) => paths.map(filename => ({ filename, status: 'modified' }));
const all = { ci: true, windows: true, bin_image: true };
const cases = [
  ['documentation', changed('docs/orqesta-integration.md'), { ci: false, windows: false, bin_image: false }],
  ['Linux CI', changed('.github/workflows/ci.yml', 'hack/validate/go-modules'), { ci: true, windows: false, bin_image: false }],
  ['Windows CI', changed('.github/workflows/windows.yml'), { ci: true, windows: true, bin_image: false }],
  ['shared tracing', changed('.github/actions/tracing/action.yml', 'build/config/otelcol.yaml'), { ci: true, windows: true, bin_image: false }],
  ['shared CI tools', changed('.github/actions/ci-tools/action.yml'), { ci: true, windows: true, bin_image: false }],
  ['metadata', changed('.github/workflows/validate-pr.yml'), { ci: true, windows: false, bin_image: false }],
  ['root manifest', changed('go.mod'), all],
  ['tool manifest', changed('tools/runc/go.mod'), all],
  ['Dockerfile', changed('Dockerfile'), all],
  ['shared source with documentation', changed('docs/orqesta-integration.md', 'daemon/daemon.go'), all],
  ['policy changes', changed('.github/scripts/pr-scope.js'), all],
  ['unknown input', changed('new-build-script'), all],
  ['rename out of build', [{ filename: 'docs/old.md', previous_filename: 'daemon/old.go', status: 'renamed' }], all],
  ['rename documentation', [{ filename: 'docs/new.md', previous_filename: 'docs/old.md', status: 'renamed' }], { ci: false, windows: false, bin_image: false }],
  ['deleted build file', [{ filename: 'Dockerfile', status: 'removed' }], all],
  ['invalid rename', [{ filename: 'docs/new.md', status: 'renamed' }], all],
];
for (const [name, files, expected] of cases) {
  test(name, () => assert.deepEqual(classify(files, files.length), expected));
}
test('incomplete file list', () => assert.deepEqual(classify(changed('docs/old.md'), 2), all));
test('empty file list', () => assert.deepEqual(classify([], 0), all));
test('API limit', () => assert.deepEqual(classify(changed('docs/old.md'), 3001), all));
test('changed PR revision cannot suppress builds', async () => {
  const pr = { number: 1, head: { sha: 'h' }, base: { sha: 'b' }, changed_files: 1 };
  let reads = 0;
  const result = {};
  await run({
    context: { repo: { owner: 'o', repo: 'r' }, payload: { pull_request: pr } },
    github: {
      rest: { pulls: { get: async () => ({ data: reads++ ? { ...pr, head: { sha: 'other' } } : pr }), listFiles: () => {} } },
      paginate: async () => changed('docs/old.md'),
    },
    core: { setOutput: (key, value) => { result[key] = value; }, info: () => {} },
  });
  assert.deepEqual(result, { ci: 'true', windows: 'true', bin_image: 'true' });
});
