/**
 * Border-Free White-Padded 400% Zoom EPIC Recovery + Safe Collision Merger
 * Fixes remaining REV-* / RZO / PZO / RUZ / ZOI assembly records where the card's
 * top/right black border line previously touched the EPIC text and caused Tesseract
 * to misread digits (e.g. "sNenaadso6").
 *
 * Usage on VPS:
 *   docker exec -d politics_backend sh -c "node scripts/fixRemainingRevEpics.js > /tmp/rev_fix.log 2>&1"
 *   docker exec politics_backend cat /tmp/rev_fix.log
 */
const fs = require('fs');
const path = require('path');
const { execFile } = require('child_process');
const { promisify } = require('util');
const mongoose = require('mongoose');

const execFileAsync = promisify(execFile);
const VALID_EPIC_RE = /^(?:[A-Z]{3}\d{7}|RJ\/\d{2}\/\d{3}\/\d{6})$/;
const REAL_PREFIXES = new Set(['SNE', 'RJ/', 'KDY', 'MBY', 'LKD']);
const KNOWN_1CHAR_FIX = {
  BNE: 'SNE', '5NE': 'SNE', SNC: 'SNE', SNF: 'SNE', SNG: 'SNE', SME: 'SNE',
  LAD: 'LKD', LED: 'LKD', LKO: 'LKD', LRO: 'LKD', LRD: 'LKD',
  KOY: 'KDY', KPY: 'KDY', KDV: 'KDY', KBY: 'KDY',
  MDY: 'MBY', NBY: 'MBY', HBY: 'MBY',
};
const PRESERVE_FIELDS = [
  'mobile', 'alternatePhone', 'whatsappNumber', 'caste', 'subCaste', 'gotra',
  'partyPreference', 'partyAffiliation', 'voteStatus', 'votedAt', 'notes',
  'dob', 'anniversary', 'occupation', 'education', 'isFavorite',
  'wardNumber', 'wardSerial', 'municipality', 'hasMunicipalMembership',
];

function fixD(x) {
  return String(x || '').replace(/O/g, '0').replace(/[IL]/g, '1').replace(/S/g, '5').replace(/B/g, '8').replace(/Z/g, '2').replace(/G/g, '6');
}

function normalizeOcrEpic(rawText) {
  const raw = String(rawText || '').toUpperCase().replace(/[^A-Z0-9/]/g, '');
  if (!raw || raw.length < 9) return '';
  const rjMatch = raw.match(/[RFPBAKH][J1IU]?\/?([0-9OILSBZ]{2})\/?([0-9OILSBZ]{3})\/?([0-9OILSBZ]{6})/)
    || raw.match(/\/([0-9OILSBZ]{2})\/([0-9OILSBZ]{3})\/([0-9OILSBZ]{6})/)
    || raw.match(/(20)(15[23]|184)([0-9OILSBZ]{6})/);
  if (rjMatch) {
    const cand = `RJ/${fixD(rjMatch[1])}/${fixD(rjMatch[2])}/${fixD(rjMatch[3])}`;
    if (VALID_EPIC_RE.test(cand)) return cand;
  }
  if (raw.includes('/') || raw.replace(/\//g, '').length >= 12) return '';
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

function samePerson(a, b) {
  const na = String(a?.name || '').replace(/\s+/g, '').trim();
  const nb = String(b?.name || '').replace(/\s+/g, '').trim();
  if (!na || !nb) return false;
  if (na === nb) return true;
  if (na.length >= 3 && nb.length >= 3 && (na.includes(nb) || nb.includes(na))) return true;
  return na.slice(0, 3) === nb.slice(0, 3);
}

async function readEpicBorderFree(cardAbs, tag) {
  const tmp = `/tmp/bf_ep_${process.pid}_${tag}.png`;
  // Border-free crops (skip top 3-5% and right 2% black card border) + 24px white padding + 400% zoom!
  const passes = [
    { args: ['-crop', '46%x19%+52%+3%', '+repage', '-resize', '400%', '-colorspace', 'Gray', '-contrast-stretch', '2%x2%', '-bordercolor', 'white', '-border', '24'], psm: '7' },
    { args: ['-crop', '46%x19%+52%+3%', '+repage', '-resize', '400%', '-colorspace', 'Gray', '-threshold', '55%', '-bordercolor', 'white', '-border', '24'], psm: '8' },
    { args: ['-crop', '48%x21%+50%+5%', '+repage', '-resize', '400%', '-colorspace', 'Gray', '-threshold', '68%', '-bordercolor', 'white', '-border', '24'], psm: '7' },
    { args: ['-crop', '94%x20%+3%+3%', '+repage', '-resize', '350%', '-colorspace', 'Gray', '-contrast-stretch', '2%x2%', '-bordercolor', 'white', '-border', '24'], psm: '6' },
  ];
  try {
    for (const p of passes) {
      await execFileAsync('convert', [cardAbs, ...p.args, tmp], { timeout: 8000 });
      const { stdout } = await execFileAsync('tesseract', [
        tmp, 'stdout', '-l', 'eng', '--oem', '1', '--psm', p.psm,
        '-c', 'tessedit_char_whitelist=ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/',
      ], { timeout: 8000 });
      const ep = normalizeOcrEpic(stdout);
      if (ep && REAL_PREFIXES.has(ep.slice(0, 3))) return ep;
    }
    return '';
  } catch (_) {
    return '';
  } finally {
    try { fs.unlinkSync(tmp); } catch (_) {}
  }
}

async function main() {
  const mongoUri = process.env.MONGO_URI || 'mongodb://politics_mongo:27017/political_crm';
  await mongoose.connect(mongoUri);
  const col = mongoose.connection.db.collection('members');

  const docs = await col.find({
    partNumber: { $regex: /^\d{1,3}$/ },
    $or: [
      { voterId: { $not: VALID_EPIC_RE } },
      { voterId: /^(?:RZO|PZO|FZO|AZO|ZOI|RUZ|RUL|UKD|FJZ|RJZ)/i },
    ],
  }).toArray();

  console.log(`Starting border-free 400% EPIC recovery on ${docs.length} remaining assembly records...`);
  let idx = 0, directFixed = 0, collisionMerged = 0, diffPerson = 0, stillUnreadable = 0;

  async function worker(wId) {
    while (true) {
      const i = idx++;
      if (i >= docs.length) break;
      const d = docs[i];
      const abs = resolveLocalCard(d.ocrCardImage || d.cardImage);
      if (!abs) { stillUnreadable++; continue; }
      const realEpic = await readEpicBorderFree(abs, wId);
      if (!realEpic) { stillUnreadable++; continue; }

      const holder = await col.findOne({ voterId: realEpic, _id: { $ne: d._id } });
      if (!holder) {
        try {
          await col.updateOne({ _id: d._id }, { $set: { voterId: realEpic, ocrNeedsReview: false, verificationStatus: 'verified' } });
          directFixed++;
        } catch (_) { diffPerson++; }
        continue;
      }

      const holderNoPart = !holder.partNumber || !/^\d{1,3}$/.test(String(holder.partNumber).trim());
      const holderSamePart = String(holder.partNumber || '').trim() === String(d.partNumber || '').trim();
      if (samePerson(d, holder) || holderNoPart || holderSamePart) {
        const mergeSet = { voterId: realEpic, ocrNeedsReview: false, verificationStatus: 'verified' };
        for (const f of PRESERVE_FIELDS) {
          const curEmpty = d[f] === undefined || d[f] === null || d[f] === '' || d[f] === 'undecided' || d[f] === 'pending' || d[f] === false;
          const oldFilled = holder[f] !== undefined && holder[f] !== null && holder[f] !== '' && holder[f] !== 'undecided' && holder[f] !== 'pending' && holder[f] !== false;
          if (curEmpty && oldFilled) mergeSet[f] = holder[f];
        }
        if (d.photoSource !== 'manual' && holder.photoSource === 'manual' && holder.photo) {
          mergeSet.photo = holder.photo;
          mergeSet.photoSource = 'manual';
        }
        try {
          await col.deleteOne({ _id: holder._id });
          await col.updateOne({ _id: d._id }, { $set: mergeSet });
          collisionMerged++;
        } catch (_) { diffPerson++; }
      } else {
        diffPerson++;
      }
    }
  }

  await Promise.all([0, 1, 2, 3].map((i) => worker(i)));

  console.log('\n================================================================');
  console.log(` DONE! Direct Fixed: ${directFixed} | Collision Merged: ${collisionMerged} | Diff-Person: ${diffPerson} | Still Unreadable: ${stillUnreadable}`);
  console.log('================================================================');
  const revLeft = await col.countDocuments({ partNumber: { $regex: /^\d{1,3}$/ }, voterId: /^REV-/i });
  console.log(`Remaining REV-* in all 315 Assembly Parts: ${revLeft}`);

  await mongoose.disconnect();
  process.exit(0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
