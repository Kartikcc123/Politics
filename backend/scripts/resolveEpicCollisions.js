/**
 * Resolves REV-* / *-REV-* Assembly voter records whose real EPIC (from their saved card image)
 * collides with an older duplicate record in MongoDB (e.g., an old Ward/Municipal shell or
 * an older part duplicate).
 *
 * Safely merges mobile, caste, subCaste, gotra, manual photo, party, voteStatus, and ward fields
 * from the old duplicate into the active 315-part Assembly record, removes the stale duplicate,
 * and assigns the real EPIC!
 *
 * Usage on VPS:
 *   docker exec politics_backend node scripts/resolveEpicCollisions.js
 */
const fs = require('fs');
const path = require('path');
const { execFile } = require('child_process');
const { promisify } = require('util');
const mongoose = require('mongoose');

const execFileAsync = promisify(execFile);
const VALID_EPIC_RE = /^(?:[A-Z]{3}\d{7}|RJ\/\d{2}\/\d{3}\/\d{6})$/;

const PRESERVE_FIELDS = [
  'mobile', 'alternatePhone', 'whatsappNumber', 'caste', 'subCaste', 'gotra',
  'partyPreference', 'partyAffiliation', 'voteStatus', 'votedAt', 'notes',
  'dob', 'anniversary', 'occupation', 'education', 'isFavorite',
  'wardNumber', 'wardSerial', 'municipality', 'hasMunicipalMembership',
];

function normalizeOcrEpic(rawText) {
  const raw = String(rawText || '').toUpperCase().replace(/[^A-Z0-9/]/g, '');
  if (!raw || raw.length < 9) return '';
  const fixD = (x) => x.replace(/O/g, '0').replace(/[IL]/g, '1').replace(/S/g, '5').replace(/B/g, '8').replace(/Z/g, '2').replace(/G/g, '6');

  // Case 1: Old Rajasthan format RJ/20/152/040282 or RJ/20/153/744403 or RJ/20/184/744402
  // Tolerate R misread as F/P/B/K and J misread as J/1/I/U
  const rjMatch = raw.match(/[RFPBK][J1IU]\/?([0-9OILSBZ]{2})\/?([0-9OILSBZ]{3})\/?([0-9OILSBZ]{6})/)
    || raw.match(/\/([0-9OILSBZ]{2})\/([0-9OILSBZ]{3})\/([0-9OILSBZ]{6})/);
  if (rjMatch) {
    const cand = `RJ/${fixD(rjMatch[1])}/${fixD(rjMatch[2])}/${fixD(rjMatch[3])}`;
    if (VALID_EPIC_RE.test(cand)) return cand;
  }

  // Never let a slash-containing or 12+ char RJ-style string fall through into the 10-char sliding window!
  if (raw.includes('/') || raw.replace(/\//g, '').length >= 12) return '';

  // Case 2: Standard 10-char EPIC (3 real letters + 7 digits), e.g. SNE1952142, KDY1254976
  // Never turn digits like '2' into 'Z' in the 3-letter prefix!
  const noSlash = raw.replace(/\//g, '');
  for (let i = 0; i <= noSlash.length - 10; i++) {
    const sub = noSlash.slice(i, i + 10);
    const pfx = sub.slice(0, 3).replace(/0/g, 'O').replace(/1/g, 'I').replace(/5/g, 'S').replace(/8/g, 'B');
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
  const tmp1 = `/tmp/rc_ep_${process.pid}_${tag}_1.png`;
  const tmp2 = `/tmp/rc_ep_${process.pid}_${tag}_2.png`;
  const passes = [
    { file: tmp1, crop: '48%x24%+51%+0%', psm: '7' },
    { file: tmp2, crop: '98%x26%+1%+0%', psm: '6' },
  ];
  try {
    for (const p of passes) {
      await execFileAsync('convert', [
        cardAbs, '-crop', p.crop, '+repage', '-resize', '300%',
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

function samePerson(a, b) {
  const na = String(a?.name || '').replace(/\s+/g, '').trim();
  const nb = String(b?.name || '').replace(/\s+/g, '').trim();
  if (!na || !nb) return false;
  if (na === nb) return true;
  if (na.length >= 3 && nb.length >= 3 && (na.includes(nb) || nb.includes(na))) return true;
  if (na.slice(0, 3) === nb.slice(0, 3)) return true;
  return false;
}

async function main() {
  const mongoUri = process.env.MONGO_URI || 'mongodb://politics_mongo:27017/political_crm';
  await mongoose.connect(mongoUri);
  const col = mongoose.connection.db.collection('members');

  // Print prefix audit first so any bogus OCR prefix (like FJZ, RJZ, RIZ, etc.) is 100% visible
  const prefixAgg = await col.aggregate([
    { $match: { partNumber: { $regex: /^\d{1,3}$/ } } },
    { $group: { _id: { $substrCP: [{ $ifNull: ['$voterId', ''] }, 0, 3] }, count: { $sum: 1 } } },
    { $sort: { count: -1 } },
  ]).toArray();
  console.log('=== TOP EPIC PREFIXES IN ASSEMBLY DB ===');
  console.log(prefixAgg.slice(0, 15).map((x) => `${x._id}:${x.count}`).join(' | '));
  const suspiciousPrefixes = prefixAgg.filter((x) => x._id && /^[A-Z]{2}Z$/i.test(x._id));
  if (suspiciousPrefixes.length) {
    console.log('Suspicious *JZ/*IZ/*Z prefixes found:', suspiciousPrefixes.map((x) => `${x._id}:${x.count}`).join(', '));
  }

  const revDocs = await col.find({
    partNumber: { $regex: /^\d{1,3}$/ },
    $or: [
      { voterId: { $not: VALID_EPIC_RE } },
      // Catch ALL RJ/20/... EPICs mangled into XXZ0... (e.g. FJZ0157444, RJZ0152..., RIZ0153..., PJZ0184...)
      { voterId: /^[A-Z]{2}Z0\d{6}$/i },
    ],
  }).toArray();

  console.log(`Found ${revDocs.length} non-standard/REV EPIC assembly records to inspect for collisions...`);

  let directFixed = 0;
  let mergedCollisions = 0;
  let diffPersonSkipped = 0;
  let unreadable = 0;

  for (let i = 0; i < revDocs.length; i++) {
    const doc = revDocs[i];
    const rawId = String(doc.voterId || '').trim().toUpperCase();
    let realEpic = '';
    if (/-REV-/i.test(rawId)) {
      const base = rawId.split(/-REV-/i)[0];
      if (VALID_EPIC_RE.test(base)) realEpic = base;
    }
    if (!realEpic) {
      const abs = resolveLocalCard(doc.ocrCardImage || doc.cardImage);
      if (abs) realEpic = await readCardEpic(abs, 'w');
    }
    if (!realEpic) {
      unreadable++;
      continue;
    }

    const holder = await col.findOne({ voterId: realEpic, _id: { $ne: doc._id } });
    if (!holder) {
      await col.updateOne({ _id: doc._id }, { $set: { voterId: realEpic, ocrNeedsReview: false, verificationStatus: 'verified' } });
      directFixed++;
      continue;
    }

    const holderIsNoPart = !holder.partNumber || !/^\d{1,3}$/.test(String(holder.partNumber).trim());
    const holderIsSamePart = String(holder.partNumber || '').trim() === String(doc.partNumber || '').trim();
    if (samePerson(doc, holder) || holderIsNoPart || holderIsSamePart) {
      // Safely merge user-entered fields from holder -> doc, then delete stale holder & set realEpic on doc!
      const mergeSet = { voterId: realEpic, ocrNeedsReview: false, verificationStatus: 'verified' };
      for (const f of PRESERVE_FIELDS) {
        const curEmpty = doc[f] === undefined || doc[f] === null || doc[f] === '' || doc[f] === 'undecided' || doc[f] === 'pending' || doc[f] === false;
        const oldFilled = holder[f] !== undefined && holder[f] !== null && holder[f] !== '' && holder[f] !== 'undecided' && holder[f] !== 'pending' && holder[f] !== false;
        if (curEmpty && oldFilled) mergeSet[f] = holder[f];
      }
      if (doc.photoSource !== 'manual' && holder.photoSource === 'manual' && holder.photo) {
        mergeSet.photo = holder.photo;
        mergeSet.photoSource = 'manual';
      }
      await col.deleteOne({ _id: holder._id });
      await col.updateOne({ _id: doc._id }, { $set: mergeSet });
      mergedCollisions++;
    } else {
      diffPersonSkipped++;
    }
  }

  console.log('\n================================================================');
  console.log(` DONE! Direct Fixed: ${directFixed} | Collision Merged & Fixed: ${mergedCollisions} | Different-Person Skipped: ${diffPersonSkipped} | Card Unreadable: ${unreadable}`);
  console.log('================================================================');

  await mongoose.disconnect();
  process.exit(0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
