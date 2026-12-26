'use strict';

// Only explicitly unrelated inputs can suppress a build. Unknown paths,
// shared build inputs, and changes to this policy require full validation.
const metadata = new Set([
  '.github/workflows/validate-pr.yml',
  '.github/workflows/validate-milestone.yml',
  '.github/workflows/labeler.yml',
  '.github/workflows/codeql.yml',
  '.github/workflows/zizmor.yml',
  '.github/workflows/pr-review-trigger.yml',
  '.github/workflows/pr-review.yml',
]);
const linuxCI = new Set([
  '.github/workflows/ci.yml',
  '.github/workflows/.test.yml',
  '.github/workflows/.test-unit.yml',
  '.github/workflows/.vm.yml',
  '.github/actions/setup-runner/action.yml',
  'hack/validate/go-modules',
]);
const windowsCI = new Set([
  '.github/workflows/windows.yml',
  '.github/workflows/.windows.yml',
  '.github/actions/ensure-windows-docker/action.yml',
  '.github/actions/setup-windows-test-daemon/action.yml',
]);
const sharedCI = new Set([
  '.github/actions/tracing/action.yml',
  '.github/actions/ci-tools/action.yml',
  'build/config/otelcol.yaml',
]);
const documentation = path => /^docs\/.+\.(md|png)$/.test(path);
const full = () => ({ ci: true, windows: true, bin_image: true });

function classify(files, expected) {
  // GitHub caps the PR files endpoint. Never skip on an incomplete list.
  if (!Number.isInteger(expected) || expected <= 0 || expected > 3000 || files.length !== expected) {
    return full();
  }
  const paths = [];
  for (const file of files) {
    if (typeof file.filename !== 'string' || !file.filename ||
        !['added', 'modified', 'removed', 'renamed', 'copied', 'changed'].includes(file.status)) {
      return full();
    }
    paths.push(file.filename);
    if (file.status === 'renamed' || file.status === 'copied') {
      if (typeof file.previous_filename !== 'string' || !file.previous_filename) return full();
      paths.push(file.previous_filename);
    }
  }
  return {
    ci: paths.some(path => !documentation(path)),
    windows: paths.some(path => !documentation(path) && !metadata.has(path) && !linuxCI.has(path)),
    bin_image: paths.some(path => !documentation(path) && !metadata.has(path) && !linuxCI.has(path) && !windowsCI.has(path) && !sharedCI.has(path)),
  };
}

async function run({ github, context, core }) {
  const pr = context.payload.pull_request;
  const request = { ...context.repo, pull_number: pr.number };
  const sameRevision = data => data.head.sha === pr.head.sha && data.base.sha === pr.base.sha;
  const before = (await github.rest.pulls.get(request)).data;
  let scope = full();
  if (sameRevision(before) && before.changed_files > 0 && before.changed_files <= 3000) {
    const files = await github.paginate(github.rest.pulls.listFiles, { ...request, per_page: 100 });
    const after = (await github.rest.pulls.get(request)).data;
    if (sameRevision(after) && after.changed_files === before.changed_files) {
      scope = classify(files, before.changed_files);
    }
  }
  for (const [name, required] of Object.entries(scope)) core.setOutput(name, String(required));
  core.info("PR validation scope: " + JSON.stringify(scope));
}

module.exports = { classify, run };
