// Builds the phone's Persian texts from the desktop's fa.json, the single source of Persian text.
//
//   node tool/l10n/sync_locale.js [path to dental-desktop/src/locales/fa.json]
//
// Writes app/src/main/assets/texts (a line for each text: key, tab, text) and the app's name for Android. Fails (exit 1) on a key
// missing from both sources, on a phone text that differs from the desktop's and on i18next syntax the phone cannot use.
'use strict';

const fs = require('fs');
const path = require('path');

const root = path.join(__dirname, '../..');
const DESKTOP_KEYS = path.join(__dirname, 'desktop_keys.txt');
const PHONE_TEXTS = path.join(__dirname, 'phone_keys.fa.json');
const TEXTS = path.join(root, 'app/src/main/assets/texts');
const STRINGS = path.join(root, 'app/src/main/res/values/strings.xml');
const APP_NAME = 'assistant.title';
const COMMENT = '_comment';
const UNSUPPORTED = /\$t\(|\{\{\s*\w+\s*,|_(zero|one|two|few|many|other)$/;

function flatten(node, prefix = '', result = new Map()) {
  for (const [name, value] of Object.entries(node)) {
    const key = prefix ? `${prefix}.${name}` : name;
    if (typeof value === 'string') result.set(key, value);
    else if (value && typeof value === 'object') flatten(value, key, result);
  }
  return result;
}

const read = (file) => flatten(JSON.parse(fs.readFileSync(file, 'utf8')));
const escapeXml = (text) => text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/'/g, "\\'");

const desktop = read(process.argv[2] ?? path.join(root, '../dental-desktop/src/locales/fa.json'));
const phone = read(PHONE_TEXTS);
const wanted = fs.readFileSync(DESKTOP_KEYS, 'utf8').split('\n').map((line) => line.trim())
  .filter((line) => line && !line.startsWith('#'));

const texts = new Map();
const errors = [];
for (const entry of wanted) {
  // "group.*" takes everything under it: its keys come from the computer at run time.
  const keys = entry.endsWith('.*') ? [...desktop.keys()].filter((key) => key.startsWith(entry.slice(0, -1))) : [entry];
  if (!keys.length || !desktop.has(keys[0])) errors.push(`Not in the desktop texts: ${entry}`);
  else for (const key of keys) texts.set(key, desktop.get(key));
}
for (const [key, text] of phone) {
  if (key.startsWith(COMMENT)) continue;
  // Two versions of one text: an old sentence could come back with the next change of either file.
  if (desktop.has(key) && desktop.get(key) !== text) {
    errors.push(`The phone's copy of ${key} differs from the desktop text: take it out of phone_keys.fa.json`);
  }
  texts.set(key, text);
}
for (const [key, text] of texts) {
  if (UNSUPPORTED.test(key) || UNSUPPORTED.test(text)) errors.push(`i18next syntax the phone cannot use: ${key}`);
  if (/[\t\n]/.test(text)) errors.push(`A tab or line end in ${key}`);
}
if (!texts.has(APP_NAME)) errors.push(`The app's name is missing: ${APP_NAME}`);
if (errors.length) {
  console.error(errors.join('\n'));
  process.exit(1);
}

const lines = [...texts].sort(([a], [b]) => (a < b ? -1 : 1)).map(([key, text]) => {
  return `${key}\t${text.replace(/\{\{\s*(\w+)\s*\}\}/g, '{{$1}}')}\n`;
});
fs.mkdirSync(path.dirname(TEXTS), { recursive: true });
fs.writeFileSync(TEXTS, lines.join(''));
fs.writeFileSync(STRINGS, `<?xml version="1.0" encoding="utf-8"?>
<!-- Made by tool/l10n/sync_locale.js from ${APP_NAME}. Do not edit. -->
<resources>
    <string name="app_name">${escapeXml(texts.get(APP_NAME))}</string>
</resources>
`);
console.log(`Wrote ${texts.size} texts.`);
