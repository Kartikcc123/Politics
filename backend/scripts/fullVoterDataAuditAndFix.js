/**
 * Full Voter Data Audit, Safe Deduplication, Parivardhan/Vilopan Cleanup,
 * and Official VIDHANSHABHA 2028 Hierarchy Sync for all 315 Parts.
 *
 * Usage on VPS:
 *   docker exec politics_backend node scripts/fullVoterDataAuditAndFix.js
 */
const mongoose = require('mongoose');
const { getMasterLocationForBooth } = require('../src/config/boothToVillageMaster');

const PRESERVE_FIELDS = [
  'mobile',
  'alternatePhone',
  'whatsappNumber',
  'caste',
  'subCaste',
  'gotra',
  'partyPreference',
  'partyAffiliation',
  'voteStatus',
  'votedAt',
  'notes',
  'dob',
  'anniversary',
  'occupation',
  'education',
  'isFavorite',
];

function scoreDoc(doc) {
  let s = 0;
  if (doc.mobile && String(doc.mobile).trim().length >= 10) s += 50;
  if (doc.photoSource === 'manual' && doc.photo) s += 40;
  if (doc.caste && String(doc.caste).trim()) s += 20;
  if (doc.subCaste && String(doc.subCaste).trim()) s += 10;
  if (doc.partyPreference && doc.partyPreference !== 'undecided') s += 15;
  if (doc.voteStatus && doc.voteStatus !== 'pending') s += 15;
  if (doc.ocrCardImage && String(doc.ocrCardImage).trim()) s += 10;
  if (doc.photo && String(doc.photo).trim()) s += 8;
  if (doc.voterId && !/^REV-/i.test(String(doc.voterId))) s += 12;
  if (doc.updatedAt) s += 1;
  return s;
}

async function main() {
  const mongoUri = process.env.MONGO_URI || 'mongodb://mongo:27017/political_crm';
  await mongoose.connect(mongoUri);
  const col = mongoose.connection.db.collection('members');

  console.log('================================================================');
  console.log(' 1. SAFE DEDUPLICATION (same partNumber + voterSerial)');
  console.log('================================================================');
  const dupGroups = await col.aggregate([
    {
      $match: {
        partNumber: { $nin: ['', null] },
        voterSerial: { $nin: ['', null] },
      },
    },
    {
      $group: {
        _id: { partNumber: '$partNumber', voterSerial: '$voterSerial' },
        ids: { $push: '$_id' },
        count: { $sum: 1 },
      },
    },
    { $match: { count: { $gt: 1 } } },
  ]).toArray();

  let dupGroupsFixed = 0;
  let dupDocsRemoved = 0;

  for (const grp of dupGroups) {
    const docs = await col.find({ _id: { $in: grp.ids } }).toArray();
    if (docs.length < 2) continue;

    // Sort best record first
    docs.sort((a, b) => scoreDoc(b) - scoreDoc(a));
    const keeper = docs[0];
    const extras = docs.slice(1);

    const mergeSet = {};
    for (const extra of extras) {
      for (const f of PRESERVE_FIELDS) {
        const keepVal = keeper[f];
        const extraVal = extra[f];
        const isKeepEmpty = keepVal === undefined || keepVal === null || keepVal === '' || keepVal === 'undecided' || keepVal === 'pending' || keepVal === false;
        const isExtraFilled = extraVal !== undefined && extraVal !== null && extraVal !== '' && extraVal !== 'undecided' && extraVal !== 'pending' && extraVal !== false;
        if (isKeepEmpty && isExtraFilled && mergeSet[f] === undefined) {
          mergeSet[f] = extraVal;
        }
      }
      // Preserve manual photo if keeper doesn't have manual photo
      if (keeper.photoSource !== 'manual' && extra.photoSource === 'manual' && extra.photo) {
        mergeSet.photo = extra.photo;
        mergeSet.photoSource = 'manual';
      } else if (!keeper.photo && extra.photo && !mergeSet.photo) {
        mergeSet.photo = extra.photo;
      }
      // Preserve valid OCR card image if keeper lacks it
      if (!keeper.ocrCardImage && extra.ocrCardImage && !mergeSet.ocrCardImage) {
        mergeSet.ocrCardImage = extra.ocrCardImage;
        mergeSet.cardImage = extra.cardImage || extra.ocrCardImage;
      }
      // Preserve Parivardhan / Vilopan flags if set on extra
      if (!keeper.isDeleted && extra.isDeleted) {
        mergeSet.isDeleted = true;
        mergeSet.supplementType = 'deletion';
        if (extra.deletionReason) mergeSet.deletionReason = extra.deletionReason;
      } else if (!keeper.supplementType && extra.supplementType === 'addition' && !keeper.isDeleted && !mergeSet.isDeleted) {
        mergeSet.supplementType = 'addition';
        if (extra.supplementDate) mergeSet.supplementDate = extra.supplementDate;
      }
    }

    if (Object.keys(mergeSet).length > 0) {
      await col.updateOne({ _id: keeper._id }, { $set: mergeSet });
    }
    const delIds = extras.map((e) => e._id);
    const delRes = await col.deleteMany({ _id: { $in: delIds } });
    dupGroupsFixed++;
    dupDocsRemoved += delRes.deletedCount || 0;
  }
  console.log(`Duplicate (part + serial) groups merged: ${dupGroupsFixed}, duplicate shells removed: ${dupDocsRemoved}`);

  console.log('\n================================================================');
  console.log(' 2. PARIVARDHAN & VILOPAN NORMALIZATION');
  console.log('================================================================');
  const fixDelFlag = await col.updateMany(
    { supplementType: 'deletion', isDeleted: { $ne: true } },
    { $set: { isDeleted: true, deletionReason: 'विलोपन सूची' } }
  );
  const fixDeletedAddConflict = await col.updateMany(
    { isDeleted: true, supplementType: 'addition' },
    { $set: { supplementType: 'deletion' } }
  );
  console.log(`Fixed deletion flags: ${fixDelFlag.modifiedCount}, fixed deleted+addition conflicts: ${fixDeletedAddConflict.modifiedCount}`);

  console.log('\n================================================================');
  console.log(' 3. SYNC ALL 315 PARTS TO VIDHANSHABHA 2028 MASTER HIERARCHY');
  console.log('================================================================');
  let hierarchyUpdated = 0;
  let villageFixed = 0;
  for (let p = 1; p <= 315; p++) {
    const loc = getMasterLocationForBooth(p);
    if (!loc || !loc.panchayatSamiti) continue;
    const partVariants = [String(p), p];

    const setFields = {
      partNumber: String(p),
      panchayatSamiti: loc.panchayatSamiti,
      tehsil: loc.tehsil || loc.panchayatSamiti,
    };
    if (loc.gramPanchayat) setFields.gramPanchayat = loc.gramPanchayat;
    if (loc.panchayatSamitiWard) setFields.panchayatSamitiWard = loc.panchayatSamitiWard;

    const r1 = await col.updateMany(
      { partNumber: { $in: partVariants } },
      { $set: setFields }
    );
    hierarchyUpdated += r1.modifiedCount || 0;

    // Fix blank, garbage, or mismatched OCR village names for this part
    if (loc.village) {
      const r2 = await col.updateMany(
        {
          partNumber: String(p),
          $or: [
            { village: { $in: ['', null, 'अज्ञात', 'Unknown'] } },
            { village: /^भाग\s*\d+/i },
            { village: /[a-zA-Z]{3,}/ },
          ],
        },
        { $set: { village: loc.village } }
      );
      villageFixed += r2.modifiedCount || 0;
    }
  }
  console.log(`Hierarchy updated on ${hierarchyUpdated} records; garbled/empty villages fixed on ${villageFixed} records.`);

  console.log('\n================================================================');
  console.log(' 4. COMPLETE 315-PART AUDIT REPORT (REAL LIVE NUMBERS)');
  console.log('================================================================');
  const partStats = await col.aggregate([
    {
      $group: {
        _id: '$partNumber',
        total: { $sum: 1 },
        active: { $sum: { $cond: [{ $eq: ['$isDeleted', true] }, 0, 1] } },
        additions: {
          $sum: {
            $cond: [
              { $and: [{ $ne: ['$isDeleted', true] }, { $eq: ['$supplementType', 'addition'] }] },
              1,
              0,
            ],
          },
        },
        deletions: { $sum: { $cond: [{ $eq: ['$isDeleted', true] }, 1, 0] } },
      },
    },
  ]).toArray();

  const statsByPart = new Map();
  let grandTotal = 0, grandActive = 0, grandAdd = 0, grandDel = 0;
  for (const r of partStats) {
    grandTotal += r.total;
    grandActive += r.active;
    grandAdd += r.additions;
    grandDel += r.deletions;
    const p = parseInt(String(r._id || '').trim(), 10);
    if (!isNaN(p) && p >= 1 && p <= 315) {
      const prev = statsByPart.get(p) || { total: 0, active: 0, additions: 0, deletions: 0 };
      prev.total += r.total;
      prev.active += r.active;
      prev.additions += r.additions;
      prev.deletions += r.deletions;
      statsByPart.set(p, prev);
    }
  }

  const missingParts = [];
  const lowParts = [];
  const highParts = [];
  let partsWithParivardhan = 0;
  let partsWithVilopan = 0;

  for (let p = 1; p <= 315; p++) {
    const st = statsByPart.get(p);
    const loc = getMasterLocationForBooth(p);
    if (!st || st.active === 0) {
      missingParts.push(`${p} (${loc?.village || ''}/${loc?.panchayatSamiti || ''})`);
    } else {
      if (st.additions > 0) partsWithParivardhan++;
      if (st.deletions > 0) partsWithVilopan++;
      if (st.active < 150) {
        lowParts.push(`Part ${p}: ${st.active} active (${loc?.village || ''})`);
      }
      if (st.active > 1600) {
        highParts.push(`Part ${p}: ${st.active} active (${loc?.village || ''})`);
      }
    }
  }

  console.log(`GRAND TOTALS -> Active: ${grandActive} | Parivardhan (+): ${grandAdd} | Vilopan (-): ${grandDel} | All Docs: ${grandTotal}`);
  console.log(`Parts with data: ${315 - missingParts.length} / 315 | Parts with Parivardhan: ${partsWithParivardhan} | Parts with Vilopan: ${partsWithVilopan}`);
  console.log(`Missing Parts (0 active): ${missingParts.length}`);
  if (missingParts.length) console.log('  ->', missingParts.join(', '));
  console.log(`Low-count Parts (< 150 active): ${lowParts.length}`);
  if (lowParts.length) console.log('  ->', lowParts.join(', '));
  console.log(`High-count Parts (> 1600 active): ${highParts.length}`);
  if (highParts.length) console.log('  ->', highParts.join(', '));

  const samitiSummary = await col.aggregate([
    {
      $group: {
        _id: '$panchayatSamiti',
        active: { $sum: { $cond: [{ $eq: ['$isDeleted', true] }, 0, 1] } },
        additions: {
          $sum: {
            $cond: [
              { $and: [{ $ne: ['$isDeleted', true] }, { $eq: ['$supplementType', 'addition'] }] },
              1,
              0,
            ],
          },
        },
        deletions: { $sum: { $cond: [{ $eq: ['$isDeleted', true] }, 1, 0] } },
        gps: { $addToSet: '$gramPanchayat' },
        villages: { $addToSet: '$village' },
        parts: { $addToSet: '$partNumber' },
      },
    },
    { $sort: { active: -1 } },
  ]).toArray();

  console.log('\n=== SAMITI-WISE EXACT LIVE SUMMARY ===');
  for (const s of samitiSummary) {
    console.log(
      `  ${(s._id || '(blank)').padEnd(22)} | Active: ${String(s.active).padStart(6)} | +Parivardhan: ${String(s.additions).padStart(4)} | -Vilopan: ${String(s.deletions).padStart(4)} | Parts: ${(s.parts || []).filter(Boolean).length} | GPs: ${(s.gps || []).filter(Boolean).length} | Villages: ${(s.villages || []).filter(Boolean).length}`
    );
  }

  await mongoose.disconnect();
  process.exit(0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
