/**
 * Repairs OCR-corrupted EPIC prefixes in Sahada Vidhan Sabha (AC-179) directly from
 * each voter's saved original voter card image (/app/uploads/voters/card-*.jpg):
 *   - RZO, PZO, FZO, AZO, ZOI, RUZ, FJZ, RJZ -> RJ/20/...
 *   - BNE, 5NE, SNC, SNF -> SNE...
 *   - LAD, LED, LKO -> LKD...
 *   - KOY, KPY, KDV -> KDY...
 *   - MDY, NBY, HBY -> MBY...
 *
 * Usage on VPS:
 *   docker exec -d politics_backend sh -c "node scripts/fixBogusEpicPrefixes.js > /tmp/prefix_fix.log 2>&1"
 *   docker exec politics_backend cat /tmp/prefix_fix.log
 */
const fs = require('fs');
const path = require('path');
const { execFile } = require('child_process');
const { promisify } = require('util');
const mongoose = require('mongoose');

const execFileAsync = promisify(execFile);
const VALID_EPIC_RE = /^(?:[A-Z]{3}\d{7}|RJ\/\d{2}\/\d{3}\/\d{6})$/;
const REAL_PREFIXES = new Set(['SNE', 'RJ/', 'KDY', 'MBY', 'LKD']);

// Known 1-char OCR confusions for Sahada's 4 standard 3-letter prefixes
const KNOWN_1CHAR_FIX = {
  BNE: 'SNE', '5NE': 'SNE', SNC: 'SNE', SNF: 'SNE', SNG: 'SNE', SME: 'SNE', SHF: 'SNE',
  LAD: 'LKD', LED: 'LKD', LKO: 'LKD', LRO: 'LKD', LRD: 'LKD', LHD: 'LKD',
  KOY: 'KDY', KPY: 'KDY', KDV: 'KDY', KBY: 'KDY', ROY: 'KDY',
  MDY: 'MBY', NBY: 'MBY', HBY: 'MBY', M8Y: 'MBY', MBV: 'MBY',
};

const BOGUS_RJ_PREFIX_RE = /^(?:[RFPBAK]ZO|ZOI|[A-Z]{2}Z|REV)/i;

function fixD(x) {
  return String(x || '').replace(/O/g, '0').replace(/[IL]/g, '1').replace(/S/g, '5').replace(/B/g, '8').replace(/Z/g, '2').replace(/G/g, '6');
}

function normalizeOcrEpic(rawText) {
  const raw = String(rawText || '').toUpperCase().replace(/[^A-Z0-9/]/g, '');
  if (!raw || raw.length < 9) return '';

  // Case 1: Old Rajasthan RJ/20/152/..., RJ/20/153/..., RJ/20/184/...
  const rjMatch = raw.match(/[RFPBAKH][J1IU]?\/?([0-9OILSBZ]{2})\/?([0-9OILSBZ]{3})\/?([0-9OILSBZ]{6})/)
    || raw.match(/\/([0-9OILSBZ]{2})\/([0-9OILSBZ]{3})\/([0-9OILSBZ]{6})/)
    || raw.match(/(20)(15[23]|184)([0-9OILSBZ]{6})/);
  if (rjMatch) {
    const cand = `RJ/${fixD(rjMatch[1])}/${fixD(rjMatch[2])}/${fixD(rjMatch[3])}`;
    if (VALID_EPIC_RE.test(cand)) return cand;
  }

  if (raw.includes('/') || raw.replace(/\//g, '').length >= 12) return '';

  // Case 2: Standard 10-char EPIC
  const noSlash = raw.replace(/\//g, '');
  for (let i = 0; i <= noSlash.length - 10; i++) {
    const sub = noSlash.slice(i, i + 10);
    let pfx = sub.slice(0, 3).replace(/0/g, 'O').replace(/1/g, 'I').replace(/5/g, 'S').replace(/8/g, 'B');
    if (KNOWN_1CHAR_FIX[pfx]) pfx = KNOWN_1CHAR_FIX[pfx];
    if (!/^[A-Z]{3}$/.test(pfx)) continue;
    const num = fixD(sub.slice(3));
    const cand = pfx + num;
    if (/^[A-Z]{3}\d{7}$/.test(cand)) return cand;
  }
  return '';
}

function resolveLocalCard(cardUrl) {
  const p = String(cardUrl || '').trim();
  if (!p || (!p.startsWith('/uploads/') && !p.startsWith('uploads/'))) return '';
  const abs = path.join('/app/uploads', p.replace(/^\/?uploads\//, ''));
  return fs.existsSync(abs) ? abs : '';
}

async function readCardEpic(cardAbs, tag) {
  const tmp1 = `/tmp/pfx_ep_${process.pid}_${tag}_1.png`;
  const tmp2 = `/tmp/pfx_ep_${process.pid}_${tag}_2.png`;
  const passes = [
    { file: tmp1, crop: '52%x25%+47%+0%', psm: '7' },
    { file: tmp2, crop: '98%x26%+1%+0%', psm: '6' },
  ];
  try {
    for (const p of passes) {
      await execFileAsync('convert', [
        cardAbs, '-crop', p.crop, '+repage', '-resize', '320%',
        '-colorspace', 'Gray', '-contrast-stretch', '1%x1%', p.file,
      ], { timeout: 8000 });
      const { stdout } = await execFileAsync('tesseract', [
        p.file, 'stdout', '-l', 'eng', '--oem', '1', '--psm', p.psm,
        '-c', 'tessedit_char_whitelist=ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/',
      ], { timeout: 8000 });
      const ep = normalizeOcrEpic(stdout);
      if (ep) return ep;
    }
    return '';
  } catch (_) {
    return '';
  } finally {
    try { fs.unlinkSync(tmp1); } catch (_) {}
    try { fs.unlinkSync(tmp2); } catch (_) {}
  }
}

async function main() {
  const mongoUri = process.env.MONGO_URI || 'mongodb://politics_mongo:27017/political_crm';
  await mongoose.connect(mongoUri);
  const col = mongoose.connection.db.collection('members');

  const bogusPrefixes = Object.keys(KNOWN_1CHAR_FIX);
  const targetDocs = await col.find({
    partNumber: { $regex: /^\d{1,3}$/ },
    $or: [
      { voterId: BOGUS_RJ_PREFIX_RE },
      { voterId: { $regex: new RegExp(`^(?:${bogusPrefixes.join('|')})\\d{7}$`, 'i') } },
    ],
  }, { projection: { voterId: 1, partNumber: 1, voterSerial: 1, name: 1, ocrCardImage: 1, cardImage: 1 } }).toArray();

  console.log(`Found ${targetDocs.length} bogus-prefix / REV assembly records to repair...`);

  let idx = 0, fixedFromCard = 0, fixedByPrefixMap = 0, collisions = 0, unchanged = 0;
  const CONCURRENCY = 4;

  async function worker(wId) {
    while (true) {
      const i = idx++;
      if (i >= targetDocs.length) break;
      const d = targetDocs[i];
      const cur = String(d.voterId || '').trim().toUpperCase();
      const curPfx = cur.slice(0, 3);
      let nextEpic = '';

      const abs = resolveLocalCard(d.ocrCardImage || d.cardImage);
      if (abs) {
        const fromCard = await readCardEpic(abs, wId);
        if (fromCard && REAL_PREFIXES.has(fromCard.slice(0, 3))) {
          nextEpic = fromCard;
        }
      }

      // If it's a clean 1-char known OCR prefix typo (e.g. BNE1234567 -> SNE1234567, LAD -> LKD) and card OCR didn't disagree
      if (!nextEpic && KNOWN_1CHAR_FIX[curPfx] && /^[A-Z0-9]{3}\d{7}$/.test(cur)) {
        nextEpic = KNOWN_1CHAR_FIX[curPfx] + cur.slice(3);
      }

      if (!nextEpic || nextEpic === cur) {
        unchanged++;
        continue;
      }

      const exists = await col.findOne({ voterId: nextEpic, _id: { $ne: d._id } }, { projection: { _id: 1 } });
      if (exists) {
        collisions++;
        continue;
      }

      try {
        await col.updateOne({ _id: d._id }, { $set: { voterId: nextEpic, ocrNeedsReview: false, verificationStatus: 'verified' } });
        if (KNOWN_1CHAR_FIX[curPfx] && nextEpic === KNOWN_1CHAR_FIX[curPfx] + cur.slice(3)) {
          fixedByPrefixMap++;
        } else {
          fixedFromCard++;
        }
      } catch (_) {
        collisions++;
      }
    }
  }

  await Promise.all(Array.from({ length: CONCURRENCY }, (_, i) => worker(i)));

  console.log('\n================================================================');
  console.log(` DONE! Fixed from Card OCR: ${fixedFromCard} | Fixed 1-char Prefix (BNE/LAD/LED): ${fixedByPrefixMap} | Collisions: ${collisions} | Unchanged: ${unchanged}`);
  console.log('================================================================');

  const topAfter = await col.aggregate([
    { $match: { partNumber: { $regex: /^\d{1,3}$/ } } },
    { $group: { _id: { $substrCP: [{ $ifNull: ['$voterId', ''] }, 0, 3] }, c: { $sum: 1 } } },
    { $sort: { c: -1 } },
  ]).toArray();
  console.log('Top 12 Prefixes AFTER fix:', topAfter.slice(0, 12).map((x) => `${x._id}:${x.c}`).join(' | '));

  await mongoose.disconnect();
  process.exit(0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
