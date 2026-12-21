/**
 * Uses Gemini 2.5 Flash Vision (via process.env.GEMINI_API_KEY) to fix ALL remaining
 * blurry REV-* / RZO / PZO / RUZ / ZOI assembly voter cards directly from their saved
 * original voter card images (/app/uploads/voters/*.jpg), with safe collision merging!
 *
 * Usage on VPS:
 *   docker exec -d politics_backend sh -c "node scripts/fixRevWithGemini.js > /tmp/gemini_fix.log 2>&1"
 *   docker exec politics_backend cat /tmp/gemini_fix.log
 */
const fs = require('fs');
const path = require('path');
const mongoose = require('mongoose');
const { readVoterCardWithGemini } = require('../src/utils/geminiCardOcr');

const VALID_EPIC_RE = /^(?:[A-Z]{3}\d{7}|RJ\/\d{2}\/\d{3}\/\d{6})$/;
const PRESERVE_FIELDS = [
  'mobile', 'alternatePhone', 'whatsappNumber', 'caste', 'subCaste', 'gotra',
  'partyPreference', 'partyAffiliation', 'voteStatus', 'votedAt', 'notes',
  'dob', 'anniversary', 'occupation', 'education', 'isFavorite',
  'wardNumber', 'wardSerial', 'municipality', 'hasMunicipalMembership',
];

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

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function main() {
  if (!process.env.GEMINI_API_KEY) {
    console.error('ERROR: GEMINI_API_KEY is not set in environment (.env).');
    process.exit(1);
  }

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

  console.log(`=== GEMINI VISION FIXER: Found ${docs.length} remaining REV-*/bogus-prefix cards ===`);
  let directFixed = 0, collisionMerged = 0, diffPerson = 0, noEpic = 0, errors = 0, quotaHits = 0;

  for (let i = 0; i < docs.length; i++) {
    const d = docs[i];
    const abs = resolveLocalCard(d.ocrCardImage || d.cardImage);
    if (!abs) { noEpic++; continue; }

    let gem = null;
    try {
      gem = await readVoterCardWithGemini(abs);
    } catch (err) {
      if (err.status === 429) {
        quotaHits++;
        if (quotaHits >= 5) {
          console.log(`Paused cleanly at ${i}/${docs.length} due to Gemini rate/quota limit. Re-run later to finish remaining.`);
          break;
        }
        await sleep(12000);
        i--;
        continue;
      }
      errors++;
      if (errors <= 3) console.log(`  Sample error on ${d.voterId}:`, err.message);
      continue;
    }

    if (!gem || !gem.voterId || !VALID_EPIC_RE.test(gem.voterId)) {
      noEpic++;
      continue;
    }

    const patch = {
      voterId: gem.voterId,
      ocrNeedsReview: false,
      verificationStatus: 'verified',
    };
    if (gem.name && gem.name.length >= 2) patch.name = gem.name;
    if (gem.guardianName && gem.guardianName.length >= 2) patch.guardianName = gem.guardianName;
    if (gem.age && (!d.age || d.age < 18 || d.age > 115)) patch.age = gem.age;
    if (gem.gender && !d.gender) patch.gender = gem.gender;
    if (gem.houseNumber && (!d.houseNumber || d.houseNumber === '0')) patch.houseNumber = gem.houseNumber;

    const holder = await col.findOne({ voterId: gem.voterId, _id: { $ne: d._id } });
    if (!holder) {
      await col.updateOne({ _id: d._id }, { $set: patch });
      directFixed++;
      console.log(`  [FIXED] P${d.partNumber} #${d.voterSerial} | ${patch.name || d.name} | ${d.voterId} -> ${gem.voterId}`);
    } else {
      const holderNoPart = !holder.partNumber || !/^\d{1,3}$/.test(String(holder.partNumber).trim());
      const holderSamePart = String(holder.partNumber || '').trim() === String(d.partNumber || '').trim();
      if (samePerson({ name: patch.name || d.name }, holder) || holderNoPart || holderSamePart) {
        for (const f of PRESERVE_FIELDS) {
          const curEmpty = d[f] === undefined || d[f] === null || d[f] === '' || d[f] === 'undecided' || d[f] === 'pending' || d[f] === false;
          const oldFilled = holder[f] !== undefined && holder[f] !== null && holder[f] !== '' && holder[f] !== 'undecided' && holder[f] !== 'pending' && holder[f] !== false;
          if (curEmpty && oldFilled) patch[f] = holder[f];
        }
        if (d.photoSource !== 'manual' && holder.photoSource === 'manual' && holder.photo) {
          patch.photo = holder.photo;
          patch.photoSource = 'manual';
        }
        await col.deleteOne({ _id: holder._id });
        await col.updateOne({ _id: d._id }, { $set: patch });
        collisionMerged++;
        console.log(`  [MERGED] P${d.partNumber} #${d.voterSerial} | ${patch.name || d.name} | ${d.voterId} -> ${gem.voterId}`);
      } else {
        diffPerson++;
      }
    }

    if ((i + 1) % 50 === 0 || i + 1 === docs.length) {
      console.log(`  Progress: ${i + 1}/${docs.length} | DirectFixed: ${directFixed} | Merged: ${collisionMerged} | DiffPerson: ${diffPerson} | NoEpic: ${noEpic} | Errors: ${errors}`);
    }
    await sleep(350); // gentle pacing for free-tier rate limits
  }

  const revLeft = await col.countDocuments({ partNumber: { $regex: /^\d{1,3}$/ }, voterId: /^REV-/i });
  console.log('\n================================================================');
  console.log(` DONE! DirectFixed: ${directFixed} | CollisionMerged: ${collisionMerged} | Remaining REV-*: ${revLeft}`);
  console.log('================================================================');
  await mongoose.disconnect();
  process.exit(0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
