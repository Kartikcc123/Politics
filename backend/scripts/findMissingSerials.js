/**
 * Checks EVERY SINGLE PART (1..315) for exact missing voter serial numbers (gaps in 1..maxSerial)
 * AND checks where specific missing EPICs (like RJ/20/153/744403 from Part 307 #67) currently are!
 *
 * Usage on VPS:
 *   docker exec politics_backend node scripts/findMissingSerials.js
 */
const mongoose = require('mongoose');
const { getMasterLocationForBooth } = require('../src/config/boothToVillageMaster');

async function main() {
  const mongoUri = process.env.MONGO_URI || 'mongodb://politics_mongo:27017/political_crm';
  await mongoose.connect(mongoUri);
  const col = mongoose.connection.db.collection('members');

  // Spot-check Part 307 #67 (कैलाश, RJ/20/153/744403)
  const kailash = await col.findOne(
    { voterId: 'RJ/20/153/744403' },
    { projection: { name: 1, guardianName: 1, partNumber: 1, voterSerial: 1, isDeleted: 1, village: 1, verificationStatus: 1 } }
  );
  console.log('=== SPOT CHECK: Part 307 #67 (RJ/20/153/744403) ===');
  console.log(kailash ? JSON.stringify(kailash) : 'NOT FOUND IN DB');

  console.log('\n=== EXACT MISSING SERIAL GAP AUDIT ACROSS ALL 315 PARTS ===');
  const agg = await col.aggregate([
    { $match: { partNumber: { $regex: /^\d{1,3}$/ } } },
    {
      $group: {
        _id: '$partNumber',
        serials: { $addToSet: '$voterSerial' },
        activeCount: { $sum: { $cond: [{ $eq: ['$isDeleted', true] }, 0, 1] } },
        deletedCount: { $sum: { $cond: [{ $eq: ['$isDeleted', true] }, 1, 0] } },
      },
    },
  ]).toArray();

  let totalMissingGaps = 0;
  let zeroGapParts = 0;
  const partsWithGaps = [];

  for (const row of agg) {
    const p = parseInt(String(row._id), 10);
    if (isNaN(p) || p < 1 || p > 315) continue;
    const nums = new Set();
    let maxS = 0;
    for (const s of row.serials || []) {
      const n = parseInt(String(s || '').trim(), 10);
      if (!isNaN(n) && n > 0 && n < 5000) {
        nums.add(n);
        if (n > maxS) maxS = n;
      }
    }
    const missing = [];
    for (let i = 1; i <= maxS; i++) {
      if (!nums.has(i)) missing.push(i);
    }
    if (missing.length === 0) {
      zeroGapParts++;
    } else {
      totalMissingGaps += missing.length;
      const loc = getMasterLocationForBooth(p);
      partsWithGaps.push({ part: p, village: loc?.village || '', maxS, missingCount: missing.length, sample: missing.slice(0, 12) });
    }
  }

  partsWithGaps.sort((a, b) => b.missingCount - a.missingCount);
  console.log(`Parts with ZERO missing serials (1..Max complete): ${zeroGapParts} / 315`);
  console.log(`Parts with serial gaps: ${partsWithGaps.length} | Total missing serial slots across all 315 parts: ${totalMissingGaps}`);
  console.log('\nTop 25 Parts with Most Missing Serial Numbers:');
  for (const x of partsWithGaps.slice(0, 25)) {
    console.log(`  Part ${String(x.part).padStart(3)} (${x.village}): ${x.missingCount} missing out of 1..${x.maxS} | e.g. [${x.sample.join(', ')}${x.missingCount > 12 ? ', ...' : ''}]`);
  }

  await mongoose.disconnect();
  process.exit(0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
