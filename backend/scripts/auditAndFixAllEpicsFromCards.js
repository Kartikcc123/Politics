/**
 * Audits ALL voterId (EPIC) numbers across the entire MongoDB collection and
 * recovers missing / REV-* / TMP-* / malformed EPICs directly from each voter's
 * saved original voter card image (/app/uploads/voters/card-*.jpg) by cropping
 * the exact top-right EPIC strip at 300% zoom with English-only Tesseract OCR.
 *
 * Usage on VPS:
 *   1) Audit only (3 seconds):
 *      docker exec politics_backend node scripts/auditAndFixAllEpicsFromCards.js
 *   2) Audit + Auto-Recover all bad/REV EPICs from saved card images:
 *      docker exec politics_backend node scripts/auditAndFixAllEpicsFromCards.js --fix
 */
const fs = require('fs');
const path = require('path');
const { execFile } = require('child_process');
const { promisify } = require('util');
const mongoose = require('mongoose');

const execFileAsync = promisify(execFile);
const APPLY_FIX = process.argv.includes('--fix');
const CONCURRENCY = Number((process.argv.find((a) => a.startsWith('--workers=')) || '').split('=')[1]) || 4;

const VALID_EPIC_RE = /^(?:[A-Z]{3}\d{7}|RJ\/\d{2}\/\d{3}\/\d{6})$/;

function isValidStandardEpic(val) {
  return VALID_EPIC_RE.test(String(val || '').trim().toUpperCase());
}

function classifyEpic(val) {
  const s = String(val || '').trim().toUpperCase();
  if (!s) return 'empty';
  if (isValidStandardEpic(s)) return 'valid';
  if (/^REV-|^TMP-|^WARD/i.test(s)) return 'synthetic_rev';
  if (/-REV-/i.test(s)) return 'collision_rev_suffix';
  return 'malformed';
}

function normalizeOcrEpic(rawText) {
  const raw = String(rawText || '').toUpperCase().replace(/[^A-Z0-9/]/g, '');
  if (!raw || raw.length < 9) return '';

  // Case 1: Old Rajasthan format RJ/20/152/040282 (or RJ20152040282)
  const rjMatch = raw.match(/R[J1I]\/?([0-9OILSBZ]{2})\/?([0-9OILSBZ]{3})\/?([0-9OILSBZ]{6})/);
  if (rjMatch) {
    const fixD = (x) => x.replace(/O/g, '0').replace(/[IL]/g, '1').replace(/S/g, '5').replace(/B/g, '8').replace(/Z/g, '2');
    const cand = `RJ/${fixD(rjMatch[1])}/${fixD(rjMatch[2])}/${fixD(rjMatch[3])}`;
    if (VALID_EPIC_RE.test(cand)) return cand;
  }

  // Case 2: Standard 10-char EPIC (3 letters + 7 digits), e.g. SNE1952142, KDY1254976
  const noSlash = raw.replace(/\//g, '');
  // Search sliding window of length 10
  for (let i = 0; i <= noSlash.length - 10; i++) {
    const sub = noSlash.slice(i, i + 10);
    const pfx = sub.slice(0, 3)
      .replace(/0/g, 'O')
      .replace(/1/g, 'I')
      .replace(/5/g, 'S')
      .replace(/8/g, 'B')
      .replace(/2/g, 'Z');
    const num = sub.slice(3)
      .replace(/O/g, '0')
      .replace(/[IL]/g, '1')
      .replace(/S/g, '5')
      .replace(/B/g, '8')
      .replace(/Z/g, '2')
      .replace(/G/g, '6');
    const cand = pfx + num;
    if (/^[A-Z]{3}\d{7}$/.test(cand)) {
      return cand;
    }
  }
  return '';
}

function resolveLocalCardPath(cardUrl) {
  const p = String(cardUrl || '').trim();
  if (!p || (!p.startsWith('/uploads/') && !p.startsWith('uploads/'))) return '';
  const rel = p.replace(/^\/?uploads\//, '');
  const abs = path.join('/app/uploads', rel);
  return fs.existsSync(abs) ? abs : '';
}

async function extractEpicFromCardImage(cardAbsPath, workerTag) {
  const tmp1 = `/tmp/epic_ocr_${process.pid}_${workerTag}_1.png`;
  const tmp2 = `/tmp/epic_ocr_${process.pid}_${workerTag}_2.png`;
  const tmp3 = `/tmp/epic_ocr_${process.pid}_${workerTag}_3.png`;
  const cropAttempts = [
    { file: tmp1, crop: '48%x24%+51%+0%', psm: '7' },   // Primary top-right EPIC box (standard ECI assembly card)
    { file: tmp2, crop: '58%x28%+42%+0%', psm: '6' },   // Wider top-right block if shifted or 2-line
    { file: tmp3, crop: '98%x26%+1%+0%', psm: '6' },    // Full top strip fallback (municipal/ward cards & old RJ/ format)
  ];
  try {
    for (const attempt of cropAttempts) {
      await execFileAsync('convert', [
        cardAbsPath,
        '-crop', attempt.crop,
        '+repage',
        '-resize', '300%',
        '-colorspace', 'Gray',
        '-contrast-stretch', '1%x1%',
        '-sharpen', '0x1',
        attempt.file,
      ], { timeout: 8000 });

      const { stdout } = await execFileAsync('tesseract', [
        attempt.file,
        'stdout',
        '-l', 'eng',
        '--oem', '1',
        '--psm', attempt.psm,
        '-c', 'tessedit_char_whitelist=ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/',
      ], { timeout: 8000 });

      const epic = normalizeOcrEpic(stdout);
      if (epic) return epic;
    }
    return '';
  } catch (_) {
    return '';
  } finally {
    try { fs.unlinkSync(tmp1); } catch (_) {}
    try { fs.unlinkSync(tmp2); } catch (_) {}
    try { fs.unlinkSync(tmp3); } catch (_) {}
  }
}

async function main() {
  const mongoUri = process.env.MONGO_URI || 'mongodb://mongo:27017/political_crm';
  await mongoose.connect(mongoUri);
  const col = mongoose.connection.db.collection('members');

  console.log(`=== EPIC (voterId) QUALITY AUDIT (mode: ${APPLY_FIX ? 'AUDIT + AUTO-RECOVER FROM CARDS' : 'AUDIT-ONLY'}) ===`);
  const stats = { valid: 0, synthetic_rev: 0, collision_rev_suffix: 0, malformed: 0, empty: 0 };
  const badByPart = {};
  const toFix = [];
  const existingValidEpics = new Set();

  const cursor = col.find(
    {},
    { projection: { voterId: 1, partNumber: 1, voterSerial: 1, name: 1, ocrCardImage: 1, cardImage: 1, isDeleted: 1 } }
  );

  for await (const doc of cursor) {
    const cat = classifyEpic(doc.voterId);
    stats[cat] = (stats[cat] || 0) + 1;
    if (cat === 'valid') {
      existingValidEpics.add(String(doc.voterId).trim().toUpperCase());
    } else {
      const pt = String(doc.partNumber || 'unknown');
      badByPart[pt] = (badByPart[pt] || 0) + 1;
      toFix.push(doc);
    }
  }

  const total = Object.values(stats).reduce((a, b) => a + b, 0);
  const totalBad = total - stats.valid;
  console.log(`Total Voters Checked: ${total}`);
  console.log(`Valid Standard EPICs: ${stats.valid} (${((stats.valid / total) * 100).toFixed(2)}%)`);
  console.log(`Invalid / Missing / REV EPICs: ${totalBad} ->`, JSON.stringify(stats));

  const topParts = Object.entries(badByPart).sort((a, b) => b[1] - a[1]).slice(0, 25);
  console.log('Top Parts with Bad/REV EPICs:', topParts.map(([p, c]) => `Part ${p}(${c})`).join(', '));

  if (!APPLY_FIX || toFix.length === 0) {
    await mongoose.disconnect();
    process.exit(0);
  }

  console.log(`\nStarting parallel card re-OCR recovery for ${toFix.length} records (workers=${CONCURRENCY})...`);
  let idx = 0;
  let recovered = 0;
  let noCardImage = 0;
  let ocrFailed = 0;
  let collisionSkipped = 0;
  const startMs = Date.now();

  async function worker(wId) {
    while (true) {
      const myIdx = idx++;
      if (myIdx >= toFix.length) break;
      const doc = toFix[myIdx];

      // Fast check: if voterId is like "SNE1952142-REV-307-648", check base EPIC first!
      const rawStr = String(doc.voterId || '').trim().toUpperCase();
      let candidate = '';
      if (/-REV-/i.test(rawStr)) {
        const basePart = rawStr.split(/-REV-/i)[0];
        if (isValidStandardEpic(basePart) && !existingValidEpics.has(basePart)) {
          candidate = basePart;
        }
      }

      if (!candidate) {
        const cardAbs = resolveLocalCardPath(doc.ocrCardImage || doc.cardImage);
        if (!cardAbs) {
          noCardImage++;
          continue;
        }
        candidate = await extractEpicFromCardImage(cardAbs, wId);
      }

      if (!candidate) {
        ocrFailed++;
        continue;
      }

      if (existingValidEpics.has(candidate)) {
        collisionSkipped++;
        continue;
      }

      try {
        await col.updateOne(
          { _id: doc._id },
          {
            $set: {
              voterId: candidate,
              ocrNeedsReview: false,
              verificationStatus: 'verified',
            },
          }
        );
        existingValidEpics.add(candidate);
        recovered++;
      } catch (err) {
        // Unique index race / collision
        collisionSkipped++;
      }

      const done = myIdx + 1;
      if (done % 200 === 0 || done === toFix.length) {
        const sec = Math.round((Date.now() - startMs) / 1000);
        console.log(`  Progress: ${done}/${toFix.length} (${sec}s) | Recovered: ${recovered} | Collisions: ${collisionSkipped} | OCR-miss: ${ocrFailed} | No-card: ${noCardImage}`);
      }
    }
  }

  await Promise.all(Array.from({ length: CONCURRENCY }, (_, i) => worker(i)));

  const elapsed = Math.round((Date.now() - startMs) / 1000);
  console.log('\n================================================================');
  console.log(` DONE in ${elapsed}s!`);
  console.log(` Recovered Real EPICs: ${recovered} / ${toFix.length}`);
  console.log(` Duplicate/Collision Skipped: ${collisionSkipped} | Card OCR Unreadable: ${ocrFailed} | No Card File: ${noCardImage}`);
  console.log(` Final Valid EPIC Rate: ${stats.valid + recovered} / ${total} (${(((stats.valid + recovered) / total) * 100).toFixed(2)}%)`);
  console.log('================================================================');

  await mongoose.disconnect();
  process.exit(0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
