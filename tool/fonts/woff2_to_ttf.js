// Converts a WOFF2 font to a TrueType (.ttf) file, without changing any glyph.
// Flutter on Android cannot load WOFF2, and the desktop ships Vazirmatn FD only as WOFF2.
// Uses only Node's built-in Brotli. Implements the glyf/loca and hmtx transforms of the
// W3C WOFF2 specification (https://www.w3.org/TR/WOFF2/).
//
// Usage: node tool/fonts/woff2_to_ttf.js <input.woff2> <output.ttf>
'use strict';

const fs = require('fs');
const zlib = require('zlib');

const KNOWN_TAGS = [
  'cmap', 'head', 'hhea', 'hmtx', 'maxp', 'name', 'OS/2', 'post', 'cvt ', 'fpgm', 'glyf', 'loca', 'prep', 'CFF ',
  'VORG', 'EBDT', 'EBLC', 'gasp', 'hdmx', 'kern', 'LTSH', 'PCLT', 'VDMX', 'vhea', 'vmtx', 'BASE', 'GDEF', 'GPOS',
  'GSUB', 'EBSC', 'JSTF', 'MATH', 'CBDT', 'CBLC', 'COLR', 'CPAL', 'SVG ', 'sbix', 'acnt', 'avar', 'bdat', 'bloc',
  'bsln', 'cvar', 'fdsc', 'feat', 'fmtx', 'fvar', 'gvar', 'hsty', 'just', 'lcar', 'mort', 'morx', 'opbd', 'prop',
  'trak', 'Zapf', 'Silf', 'Glat', 'Gloc', 'Feat', 'Sill',
];
const ARBITRARY_TAG = 63;
const WOFF2_HEADER_SIZE = 48;
const COMPRESSED_SIZE_OFFSET = 20;

class Reader {
  constructor(buffer, offset = 0) {
    this.buffer = buffer;
    this.offset = offset;
  }
  u8() { return this.buffer.readUInt8(this.offset++); }
  u16() { const v = this.buffer.readUInt16BE(this.offset); this.offset += 2; return v; }
  i16() { const v = this.buffer.readInt16BE(this.offset); this.offset += 2; return v; }
  u32() { const v = this.buffer.readUInt32BE(this.offset); this.offset += 4; return v; }
  bytes(n) { const v = this.buffer.subarray(this.offset, this.offset + n); this.offset += n; return v; }
  base128() {
    let value = 0;
    for (let i = 0; i < 5; i++) {
      const byte = this.u8();
      if (i === 0 && byte === 0x80) throw new Error('UIntBase128 with a leading zero');
      value = value * 128 + (byte & 0x7f);
      if ((byte & 0x80) === 0) return value;
    }
    throw new Error('UIntBase128 longer than 5 bytes');
  }
  u255() {
    const code = this.u8();
    if (code === 253) return this.u16();
    if (code === 255) return this.u8() + 253;
    if (code === 254) return this.u8() + 506;
    return code;
  }
}

function readDirectory(reader, numTables) {
  const tables = [];
  for (let i = 0; i < numTables; i++) {
    const flags = reader.u8();
    const tagIndex = flags & 0x3f;
    const transformVersion = flags >> 6;
    const tag = tagIndex === ARBITRARY_TAG ? reader.bytes(4).toString('latin1') : KNOWN_TAGS[tagIndex];
    const origLength = reader.base128();
    const isGlyfOrLoca = tag === 'glyf' || tag === 'loca';
    const transformed = isGlyfOrLoca ? transformVersion === 0 : transformVersion !== 0;
    const transformLength = transformed ? reader.base128() : origLength;
    tables.push({ tag, origLength, transformed, transformLength });
  }
  return tables;
}

function withSign(flag, value) {
  return flag & 1 ? value : -value;
}

function decodeTriplet(flag, glyphStream) {
  if (flag < 10) return [0, withSign(flag, ((flag & 14) << 7) + glyphStream.u8())];
  if (flag < 20) return [withSign(flag, (((flag - 10) & 14) << 7) + glyphStream.u8()), 0];
  if (flag < 84) {
    const b0 = flag - 20;
    const b1 = glyphStream.u8();
    return [withSign(flag, 1 + (b0 & 0x30) + (b1 >> 4)), withSign(flag >> 1, 1 + ((b0 & 0x0c) << 2) + (b1 & 0x0f))];
  }
  if (flag < 120) {
    const b0 = flag - 84;
    const x = glyphStream.u8();
    const y = glyphStream.u8();
    return [withSign(flag, 1 + (Math.floor(b0 / 12) << 8) + x), withSign(flag >> 1, 1 + (((b0 % 12) >> 2) << 8) + y)];
  }
  if (flag < 124) {
    const b1 = glyphStream.u8();
    const b2 = glyphStream.u8();
    const b3 = glyphStream.u8();
    return [withSign(flag, (b1 << 4) + (b2 >> 4)), withSign(flag >> 1, ((b2 & 0x0f) << 8) + b3)];
  }
  const b1 = glyphStream.u8();
  const b2 = glyphStream.u8();
  const b3 = glyphStream.u8();
  const b4 = glyphStream.u8();
  return [withSign(flag, (b1 << 8) + b2), withSign(flag >> 1, (b3 << 8) + b4)];
}

function compositeLength(data, start) {
  const ARG_WORDS = 0x0001, HAS_SCALE = 0x0008, MORE = 0x0020, XY_SCALE = 0x0040, TWO_BY_TWO = 0x0080, INSTRUCTIONS = 0x0100;
  let offset = start;
  let hasInstructions = false;
  let flags;
  do {
    flags = data.readUInt16BE(offset);
    offset += 4 + (flags & ARG_WORDS ? 4 : 2);
    if (flags & HAS_SCALE) offset += 2;
    else if (flags & XY_SCALE) offset += 4;
    else if (flags & TWO_BY_TWO) offset += 8;
    if (flags & INSTRUCTIONS) hasInstructions = true;
  } while (flags & MORE);
  return { length: offset - start, hasInstructions };
}

function encodeSimpleGlyph(endPoints, points, instructions, bbox, overlap) {
  const flags = [];
  const xs = [];
  const ys = [];
  let lastX = 0;
  let lastY = 0;
  points.forEach((point, index) => {
    let flag = point.onCurve ? 0x01 : 0;
    if (index === 0 && overlap) flag |= 0x40;
    const dx = point.x - lastX;
    const dy = point.y - lastY;
    lastX = point.x;
    lastY = point.y;
    if (dx === 0) flag |= 0x10;
    else if (dx > -256 && dx < 256) { flag |= 0x02 | (dx > 0 ? 0x10 : 0); xs.push({ size: 1, value: Math.abs(dx) }); }
    else xs.push({ size: 2, value: dx });
    if (dy === 0) flag |= 0x20;
    else if (dy > -256 && dy < 256) { flag |= 0x04 | (dy > 0 ? 0x20 : 0); ys.push({ size: 1, value: Math.abs(dy) }); }
    else ys.push({ size: 2, value: dy });
    flags.push(flag);
  });
  const coordSize = (list) => list.reduce((sum, c) => sum + c.size, 0);
  const size = 10 + 2 * endPoints.length + 2 + instructions.length + flags.length + coordSize(xs) + coordSize(ys);
  const out = Buffer.alloc(size);
  let o = 0;
  o = out.writeInt16BE(endPoints.length, o);
  for (const v of bbox) o = out.writeInt16BE(v, o);
  for (const end of endPoints) o = out.writeUInt16BE(end, o);
  o = out.writeUInt16BE(instructions.length, o);
  instructions.copy(out, o);
  o += instructions.length;
  for (const flag of flags) o = out.writeUInt8(flag, o);
  for (const c of [...xs, ...ys]) o = c.size === 1 ? out.writeUInt8(c.value, o) : out.writeInt16BE(c.value, o);
  return out;
}

function reconstructGlyf(data) {
  const header = new Reader(data);
  header.u16();
  const optionFlags = header.u16();
  const numGlyphs = header.u16();
  header.u16();
  const sizes = Array.from({ length: 7 }, () => header.u32());
  let offset = header.offset;
  const streams = sizes.map((size) => { const r = new Reader(data, offset); offset += size; return r; });
  const [contourStream, pointsStream, flagStream, glyphStream, compositeStream, bboxStream, instructionStream] = streams;
  const overlapBitmap = optionFlags & 1 ? data.subarray(offset, offset + ((numGlyphs + 7) >> 3)) : null;
  const bboxBitmapLength = 4 * Math.floor((numGlyphs + 31) / 32);
  const bboxBitmap = bboxStream.bytes(bboxBitmapLength);
  const hasBbox = (i) => (bboxBitmap[i >> 3] & (0x80 >> (i & 7))) !== 0;
  const readBbox = () => [bboxStream.i16(), bboxStream.i16(), bboxStream.i16(), bboxStream.i16()];

  const glyphs = [];
  const xMins = [];
  for (let i = 0; i < numGlyphs; i++) {
    const contours = contourStream.i16();
    if (contours === 0) {
      glyphs.push(Buffer.alloc(0));
      xMins.push(0);
      continue;
    }
    if (contours === -1) {
      const { length, hasInstructions } = compositeLength(data, compositeStream.offset);
      const composite = compositeStream.bytes(length);
      const bbox = readBbox();
      const instructionLength = hasInstructions ? glyphStream.u255() : 0;
      const instructions = instructionStream.bytes(instructionLength);
      const out = Buffer.alloc(10 + length + (hasInstructions ? 2 + instructionLength : 0));
      let o = out.writeInt16BE(-1, 0);
      for (const v of bbox) o = out.writeInt16BE(v, o);
      composite.copy(out, o);
      o += length;
      if (hasInstructions) { o = out.writeUInt16BE(instructionLength, o); instructions.copy(out, o); }
      glyphs.push(out);
      xMins.push(bbox[0]);
      continue;
    }
    const endPoints = [];
    let total = 0;
    for (let c = 0; c < contours; c++) {
      total += pointsStream.u255();
      endPoints.push(total - 1);
    }
    const points = [];
    let x = 0;
    let y = 0;
    for (let p = 0; p < total; p++) {
      const flag = flagStream.u8();
      const [dx, dy] = decodeTriplet(flag & 0x7f, glyphStream);
      x += dx;
      y += dy;
      points.push({ x, y, onCurve: (flag & 0x80) === 0 });
    }
    const instructionLength = glyphStream.u255();
    const instructions = instructionStream.bytes(instructionLength);
    let bbox;
    if (hasBbox(i)) bbox = readBbox();
    else {
      const px = points.map((p) => p.x);
      const py = points.map((p) => p.y);
      bbox = [Math.min(...px), Math.min(...py), Math.max(...px), Math.max(...py)];
    }
    const overlap = overlapBitmap !== null && (overlapBitmap[i >> 3] & (0x80 >> (i & 7))) !== 0;
    glyphs.push(encodeSimpleGlyph(endPoints, points, instructions, bbox, overlap));
    xMins.push(bbox[0]);
  }

  const padded = glyphs.map((g) => (g.length % 4 === 0 ? g : Buffer.concat([g, Buffer.alloc(4 - (g.length % 4))])));
  const glyf = Buffer.concat(padded);
  const loca = Buffer.alloc(4 * (numGlyphs + 1));
  let position = 0;
  padded.forEach((g, i) => { loca.writeUInt32BE(position, 4 * i); position += g.length; });
  loca.writeUInt32BE(position, 4 * numGlyphs);
  return { glyf, loca, xMins, numGlyphs };
}

function reconstructHmtx(data, numGlyphs, numberOfHMetrics, xMins) {
  const reader = new Reader(data);
  const flags = reader.u8();
  const advances = Array.from({ length: numberOfHMetrics }, () => reader.u16());
  const lsbs = [];
  for (let i = 0; i < numberOfHMetrics; i++) lsbs.push(flags & 1 ? xMins[i] : reader.i16());
  for (let i = numberOfHMetrics; i < numGlyphs; i++) lsbs.push(flags & 2 ? xMins[i] : reader.i16());
  const out = Buffer.alloc(4 * numberOfHMetrics + 2 * (numGlyphs - numberOfHMetrics));
  let o = 0;
  for (let i = 0; i < numberOfHMetrics; i++) { o = out.writeUInt16BE(advances[i], o); o = out.writeInt16BE(lsbs[i], o); }
  for (let i = numberOfHMetrics; i < numGlyphs; i++) o = out.writeInt16BE(lsbs[i], o);
  return out;
}

function checksum(buffer) {
  const padded = buffer.length % 4 === 0 ? buffer : Buffer.concat([buffer, Buffer.alloc(4 - (buffer.length % 4))]);
  let sum = 0;
  for (let i = 0; i < padded.length; i += 4) sum = (sum + padded.readUInt32BE(i)) >>> 0;
  return sum;
}

function writeSfnt(flavor, tables) {
  const tags = Object.keys(tables).sort();
  const numTables = tags.length;
  const entrySelector = Math.floor(Math.log2(numTables));
  const searchRange = 16 * 2 ** entrySelector;
  const headerSize = 12 + 16 * numTables;
  const head = tables.head;
  head.writeUInt32BE(0, 8);
  let offset = headerSize;
  const records = tags.map((tag) => {
    const data = tables[tag];
    const record = { tag, data, offset, sum: checksum(data) };
    offset += Math.ceil(data.length / 4) * 4;
    return record;
  });
  const out = Buffer.alloc(offset);
  out.writeUInt32BE(flavor, 0);
  out.writeUInt16BE(numTables, 4);
  out.writeUInt16BE(searchRange, 6);
  out.writeUInt16BE(entrySelector, 8);
  out.writeUInt16BE(numTables * 16 - searchRange, 10);
  records.forEach((r, i) => {
    const at = 12 + 16 * i;
    out.write(r.tag, at, 4, 'latin1');
    out.writeUInt32BE(r.sum, at + 4);
    out.writeUInt32BE(r.offset, at + 8);
    out.writeUInt32BE(r.data.length, at + 12);
    r.data.copy(out, r.offset);
  });
  const headRecord = records.find((r) => r.tag === 'head');
  out.writeUInt32BE((0xb1b0afba - checksum(out)) >>> 0, headRecord.offset + 8);
  return out;
}

function convert(woff2) {
  const reader = new Reader(woff2);
  if (reader.bytes(4).toString('latin1') !== 'wOF2') throw new Error('Not a WOFF2 file');
  const flavor = reader.u32();
  if (flavor === 0x74746366) throw new Error('Font collections are not supported');
  reader.u32();
  const numTables = reader.u16();
  reader.offset = COMPRESSED_SIZE_OFFSET;
  const compressedSize = reader.u32();
  reader.offset = WOFF2_HEADER_SIZE;
  const directory = readDirectory(reader, numTables);
  const stream = zlib.brotliDecompressSync(reader.bytes(compressedSize));

  const raw = {};
  let position = 0;
  for (const table of directory) {
    raw[table.tag] = { ...table, data: stream.subarray(position, position + table.transformLength) };
    position += table.transformLength;
  }
  const tables = {};
  for (const tag of Object.keys(raw)) tables[tag] = Buffer.from(raw[tag].data);
  if (raw.glyf && raw.glyf.transformed) {
    const { glyf, loca, xMins, numGlyphs } = reconstructGlyf(raw.glyf.data);
    tables.glyf = glyf;
    tables.loca = loca;
    tables.head.writeInt16BE(1, 50);
    if (raw.hmtx && raw.hmtx.transformed) {
      const numberOfHMetrics = tables.hhea.readUInt16BE(34);
      tables.hmtx = reconstructHmtx(raw.hmtx.data, numGlyphs, numberOfHMetrics, xMins);
    }
  } else if (raw.hmtx && raw.hmtx.transformed) {
    throw new Error('A transformed hmtx needs a transformed glyf');
  }
  return writeSfnt(flavor, tables);
}

const [input, output] = process.argv.slice(2);
if (!input || !output) {
  console.error('Usage: node tool/fonts/woff2_to_ttf.js <input.woff2> <output.ttf>');
  process.exit(2);
}
fs.writeFileSync(output, convert(fs.readFileSync(input)));
console.log(`${input} -> ${output}`);
