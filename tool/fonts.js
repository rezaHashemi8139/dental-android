// Makes the fonts in app/src/main/assets/fonts, as small as they can be: the letters of Persian, Arabic and Latin texts from the
// desktop's Vazirmatn FD, and the icons that the app uses from Google's Material Icons. Needed only when a source or the list of
// icons changes; the result is in Git.
//
//   npm install --prefix <a folder outside of this one> subset-font@2
//   NODE_PATH=<that folder>/node_modules node tool/fonts.js <MaterialIcons-Regular.otf> [<the desktop's folder>]
'use strict';

const fs = require('fs');
const path = require('path');
const subset = require('subset-font');

const root = path.join(__dirname, '..');
const target = path.join(root, 'app/src/main/assets/fonts');
const [icons, desktop = path.join(root, '../dental-desktop')] = process.argv.slice(2);
const source = path.join(desktop, 'src/assets/fonts/vazirmatn-fd');
const WEIGHTS = { 400: 'Regular', 500: 'Medium', 600: 'SemiBold', 700: 'Bold' };

/** Persian, Arabic and English with their digits and signs; the phone's own font draws the rest. */
const RANGES = [
  [0x20, 0x7e], [0xa0, 0xa0], [0xab, 0xab], [0xb0, 0xb0], [0xb7, 0xb7], [0xbb, 0xbb], [0xd7, 0xd7], [0xf7, 0xf7],
  [0x60c, 0x60c], [0x61b, 0x61b], [0x61f, 0x61f], [0x621, 0x63a], [0x640, 0x655], [0x660, 0x66c], [0x670, 0x671],
  [0x67e, 0x67e], [0x686, 0x686], [0x698, 0x698], [0x6a9, 0x6a9], [0x6af, 0x6af], [0x6c0, 0x6c0], [0x6cc, 0x6cc], [0x6d5, 0x6d5],
  [0x6f0, 0x6f9], [0x200b, 0x200f], [0x2010, 0x2015], [0x2018, 0x201e], [0x2022, 0x2022], [0x2026, 0x2026], [0x202a, 0x202e],
  [0x2030, 0x2030], [0x2039, 0x203a], [0x2066, 0x2069], [0x20ac, 0x20ac], [0x2190, 0x2193], [0x2212, 0x2212], [0xfdfc, 0xfdfc],
];
const letters = RANGES.map(([from, to]) => {
  return String.fromCodePoint(...Array.from({ length: to - from + 1 }, (_, i) => from + i));
}).join('');

/** The copyright and the licence stay in the file (OFL). */
const options = { targetFormat: 'sfnt', noHinting: true, preserveNameIds: [0, 13, 14] };

async function main() {
  fs.mkdirSync(target, { recursive: true });
  for (const [weight, name] of Object.entries(WEIGHTS)) {
    const font = fs.readFileSync(path.join(source, `Vazirmatn-FD-${name}.woff2`));
    write(`${weight}.ttf`, await subset(font, letters, options));
  }
  const list = fs.readFileSync(path.join(root, 'app/src/main/kotlin/ir/dental/mobile/ui/Icons.kt'), 'utf8');
  const used = [...list.matchAll(/const val \w+ = (0x[0-9a-f]+)/g)].map((match) => Number(match[1]));
  write('icons.otf', await subset(fs.readFileSync(icons), String.fromCodePoint(...used), options));
}

function write(name, bytes) {
  fs.writeFileSync(path.join(target, name), bytes);
  console.log(name, bytes.length);
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
