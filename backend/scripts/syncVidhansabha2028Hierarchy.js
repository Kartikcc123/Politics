/**
 * Syncs all existing MongoDB Members to the official VIDHANSHABHA 2028 Excel hierarchy
 * (panchayatSamiti, tehsil, gramPanchayat, panchayatSamitiWard, canonical village)
 * AND prints an audit of all 315 Parts (missing parts + low-voter parts).
 *
 * Usage on VPS:
 *   docker exec politics_backend node scripts/syncVidhansabha2028Hierarchy.js
 */
const mongoose = require('mongoose');
const { getMasterLocationForBooth } = require('../src/config/boothToVillageMaster');

async function main() {
  const mongoUri = process.env.MONGO_URI || 'mongodb://mongo:27017/political_crm';
  await mongoose.connect(mongoUri);
  const col = mongoose.connection.db.collection('members');

  console.log('=== 1. AUDITING ALL 315 PARTS IN LIVE MONGODB ===');
  const partCountsAgg = await col.aggregate([
    { $group: { _id: '$partNumber', count: { $sum: 1 } } },
  ]).toArray();
  const countByPart = new Map();
  for (const row of partCountsAgg) {
    const p = parseInt(String(row._id || '').trim(), 10);
    if (!isNaN(p) && p > 0) {
      countByPart.set(p, (countByPart.get(p) || 0) + row.count);
    }
  }

  const missingParts = [];
  const lowParts = [];
  for (let p = 1; p <= 315; p++) {
    const c = countByPart.get(p) || 0;
    const loc = getMasterLocationForBooth(p);
    if (c === 0) {
      missingParts.push({ part: p, village: loc?.village || '', samiti: loc?.panchayatSamiti || '' });
    } else if (c < 100) {
      lowParts.push({ part: p, count: c, village: loc?.village || '', samiti: loc?.panchayatSamiti || '' });
    }
  }

  console.log(`Total parts with data: ${315 - missingParts.length} / 315`);
  console.log(`Missing parts (0 voters): ${missingParts.length}`);
  if (missingParts.length) {
    console.log('Missing Part Numbers:', missingParts.map((x) => `${x.part} (${x.village}/${x.samiti})`).join(', '));
  }
  console.log(`Low-count parts (< 100 voters): ${lowParts.length}`);
  if (lowParts.length) {
    console.log('Low Parts:', lowParts.map((x) => `Part ${x.part}: ${x.count} (${x.village}/${x.samiti})`).join(', '));
  }

  console.log('\n=== 2. SYNCING SAMITI / GP / WARD / VILLAGE FROM VIDHANSHABHA 2028 MASTER ===');
  let totalModified = 0;
  for (let p = 1; p <= 315; p++) {
    const loc = getMasterLocationForBooth(p);
    if (!loc || !loc.panchayatSamiti) continue;
    const updateSet = {
      panchayatSamiti: loc.panchayatSamiti,
      tehsil: loc.tehsil || loc.panchayatSamiti,
    };
    if (loc.gramPanchayat) updateSet.gramPanchayat = loc.gramPanchayat;
    if (loc.panchayatSamitiWard) updateSet.panchayatSamitiWard = loc.panchayatSamitiWard;

    const partStr = String(p);
    const res = await col.updateMany(
      { partNumber: { $in: [partStr, p] } },
      { $set: updateSet }
    );
    totalModified += res.modifiedCount || 0;
  }

  console.log(`Updated hierarchy fields on ${totalModified} member records.`);

  const samitiSummary = await col.aggregate([
    { $group: { _id: '$panchayatSamiti', count: { $sum: 1 }, villages: { $addToSet: '$village' } } },
    { $sort: { count: -1 } },
  ]).toArray();
  console.log('\n=== 3. FINAL SAMITI BREAKDOWN IN MONGODB ===');
  for (const s of samitiSummary) {
    console.log(`  ${s._id || '(blank)'}: ${s.count} voters, ${(s.villages || []).filter(Boolean).length} villages`);
  }

  await mongoose.disconnect();
  process.exit(0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
