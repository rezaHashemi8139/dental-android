// Asks for the version of the next release, as the desktop's scripts/build.mjs does, and builds it.
//
//   node tool/build.js
//
// Enter takes the value in brackets: the last version with its third number raised by one. Gradle refuses a version that is not
// higher than the last one, and writes the new one to version.properties once it is built, so a failed build uses none up.
'use strict';

const { spawnSync } = require('child_process');
const fs = require('fs');
const path = require('path');
const { createInterface } = require('readline');

const root = path.join(__dirname, '..');
/** The most that app/build.gradle.kts takes in one part. */
const MAX = 9999;

const last = /^name=(\d+)\.(\d+)\.(\d+)\s*$/m.exec(fs.readFileSync(path.join(root, 'version.properties'), 'utf8'))?.slice(1).map(Number);
if (!last) stop('version.properties names no version.');

const input = createInterface({ input: process.stdin });
const lines = input[Symbol.asyncIterator]();

function stop(message, code = 1) {
  console.error(message);
  process.exit(code);
}

async function askNumber(label, fallback) {
  for (;;) {
    process.stdout.write(`${label} [${fallback}]: `);
    const { value, done } = await lines.next();
    if (done) stop('\nNo input received, build cancelled.');
    const answer = value.trim();
    if (answer === '') return fallback;
    if (/^\d+$/.test(answer) && Number(answer) <= MAX) return Number(answer);
    console.error(`${label} must be a whole number from 0 to ${MAX}.`);
  }
}

const isHigher = (next) => next.map((part, i) => part - last[i]).find((difference) => difference !== 0) > 0;

async function askVersion() {
  for (;;) {
    const major = await askNumber('Major', last[0]);
    const minor = await askNumber('Minor', last[1]);
    const patch = await askNumber('Patch', major === last[0] && minor === last[1] ? last[2] + 1 : 0);
    const next = [major, minor, patch];
    if (isHigher(next)) return next.join('.');
    console.error(`Version ${next.join('.')} must be higher than ${last.join('.')}.\n`);
  }
}

async function main() {
  console.log(`Last version: ${last.join('.')}\nPress Enter to accept the value in brackets.\n`);
  const version = await askVersion();
  input.close();
  console.log(`\nBuilding version ${version}...\n`);
  const gradle = process.platform === 'win32' ? '.\\gradlew.bat' : './gradlew';
  const { status } = spawnSync(`${gradle} :app:assembleRelease -PappVersion=${version} --no-daemon --console=plain`, {
    cwd: root,
    stdio: 'inherit',
    shell: true,
  });
  if (status !== 0) stop(`Build failed. The version stays at ${last.join('.')}.`, status ?? 1);
  console.log(`\nVersion ${version} is saved. Commit version.properties.`);
}

main();
