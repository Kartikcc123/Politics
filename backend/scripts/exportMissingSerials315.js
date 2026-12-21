/**
 * Exports exact missing voter serial numbers (1..officialPdfTotal) for ALL 315 Parts
 * to /app/uploads/missing_serials_315.json (so the Laptop surgical filler can fetch it
 * automatically and fill ONLY the missing cards from the 315 PDFs!).
 *
 * Usage on VPS:
 *   docker exec politics_backend node scripts/exportMissingSerials315.js
 */
const fs = require('fs');
const path = require('path');
const mongoose = require('mongoose');
const pdfTruth = require('../src/config/pdfGroundTruth315.json');

async function main() {
  const mongoUri = process.env.MONGO_URI || 'mongodb://politics_mongo:27017/political_crm';
  await mongoose.connect(mongoUri);
  const col = mongoose.connection.db.collection('members');

  const agg = await col.aggregate([
    { $match: { partNumber: { $regex: /^\d{1,3}$/ } } },
    {
      $group: {
        _id: '$partNumber',
        serials: { $addToSet: '$voterSerial' },
        activeCount: { $sum: { $cond: [{ $eq: ['$isDeleted', true] }, 0, 1] } },
      },
    },
  ]).toArray();

  const serialsByPart = new Map();
  for (const row of agg) {
    const p = parseInt(String(row._id), 10);
    if (isNaN(p) || p < 1 || p > 315) continue;
    const set = new Set();
    for (const s of row.serials || []) {
      const n = parseInt(String(s || '').trim(), 10);
      if (!isNaN(n) && n > 0 && n < 3000) set.add(n);
    }
    serialsByPart.set(p, set);
  }

  const missingMap = {};
  let totalMissing = 0;
  let partsWithMissing = 0;

  for (let p = 1; p <= 315; p++) {
    const existing = serialsByPart.get(p) || new Set();
    const gt = pdfTruth[String(p)] || {};
    // Official serial upper bound = Mother Roll + Additions (because Deletions keep their original serial!)
    const gtMax = (gt.mother?.total || 0) + (gt.additions?.total || 0);
    // Fallback if GT unverified for this part: use max existing serial <= 1600
    let maxSerial = gtMax > 0 ? gtMax : 0;
    if (!maxSerial) {
      for (const n of existing) {
        if (n <= 1600 && n > maxSerial) maxSerial = n;
      }
    }
    if (!maxSerial) continue;

    const missing = [];
    for (let s = 1; s <= maxSerial; s++) {
      if (!existing.has(s)) missing.push(s);
    }
    if (missing.length > 0) {
      missingMap[String(p)] = { expectedMax: maxSerial, missing };
      totalMissing += missing.length;
      partsWithMissing++;
    }
  }

  const outPath = '/app/uploads/missing_serials_315.json';
  fs.mkdirSync(path.dirname(outPath), { recursive: true });
  fs.writeFileSync(outPath, JSON.stringify({ generatedAt: new Date().toISOString(), totalMissing, partsWithMissing, parts: missingMap }, null, 2));

  console.log(`=== EXPORTED EXACT MISSING SERIALS FOR ALL 315 PARTS ===`);
  console.log(`Parts with missing serials: ${partsWithMissing} / 315 | Total missing serial cards: ${totalMissing}`);
  console.log(`Part 1 missing:`, missingMap['1'] ? missingMap['1'].missing.slice(0, 20) : 'NONE (0 missing!)');
  const top = Object.entries(missingMap).sort((a, b) => b[1].missing.length - a[1].missing.length).slice(0, 15);
  console.log('Top 15 parts with missing serials:', top.map(([p, v]) => `P${p}(${v.missing.length})`).join(', '));
  console.log(`Saved JSON to ${outPath} (ready for Laptop surgical filler!).`);

  await mongoose.disconnect();
  process.exit(0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
