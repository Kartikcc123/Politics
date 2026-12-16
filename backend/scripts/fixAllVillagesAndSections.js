/**
 * Fixes and standardizes ALL 315 Parts' Village names (strictly aligned with VIDHANSHABHA 2028 Excel)
 * AND cleans + canonicalizes every Anubhag (sectionName) per (partNumber + sectionNumber)
 * using majority-vote consensus + OCR junk removal.
 *
 * Usage on VPS:
 *   docker exec politics_backend node scripts/fixAllVillagesAndSections.js
 */
const mongoose = require('mongoose');
const { getMasterLocationForBooth } = require('../src/config/boothToVillageMaster');
const officialHierarchy = require('../src/config/official_samiti_ward_hierarchy.json');
let page1Master = {};
try {
  page1Master = require('../src/config/pdfPage1Master315.json');
} catch (_) {
  page1Master = {};
}

function normKey(s) {
  return String(s || '')
    .normalize('NFC')
    .trim()
    .replace(/\s+/g, '')
    .replace(/ड़|ड़/g, 'ड')
    .replace(/ढ़|ढ़/g, 'ढ')
    .replace(/़/g, '')
    .replace(/[ंँ]/g, '')
    .replace(/ी/g, 'ि')
    .replace(/ू/g, 'ु')
    .replace(/ै/g, 'े')
    .replace(/ौ/g, 'ो')
    .replace(/ण्ड/g, 'ंड')
    .replace(/न्द/g, 'ंद')
    .replace(/ण/g, 'न');
}

function devanagariCount(str) {
  return (String(str || '').match(/[\u0900-\u097F]/g) || []).length;
}

function cleanAnubhagName(raw) {
  let text = String(raw || '').normalize('NFC').replace(/\s+/g, ' ').trim();
  if (!text) return '';
  if (/EPIC|RJ\/|SNE\d/i.test(text)) return '';
  if (/(?:परिवर्धन\s*सूची|विलोपन\s*सूची|संशोधन\s*सूची|घटक\s*[I1l।]+\s*[-–]|^\s*से\s+[0-9\-\s]+तक|मतदाताओं\s*की\s*संख्या)/u.test(text)) {
    return '';
  }
  // Remove leading "अनुभाग संख्या व नाम :" or "1-" / "2." prefixes
  text = text.replace(/^(?:अनुभाग(?:\s*संख्या)?(?:\s*व\s*नाम)?\s*[:：\-]?\s*)/u, '');
  text = text.replace(/^[0-9०-९]+\s*[-–—.:)]\s*/, '');
  text = text.replace(/\u0951/g, '\u0902');
  // Strip Latin/English OCR garbage
  text = text.replace(/\b(?:google|polling|station|view|map|after|aftet|hier|uzar|zadt|merit|oiler|sffzr|freran|ore|atest|ante|arrest|wet)\b/gi, ' ');
  text = text.replace(/[A-Za-z]+/g, ' ');
  // Strip repeated halant junk or 4+ digit garbage
  text = text.replace(/\s+\S*[\u094d]\S*[\u094d]\S*[\u094d].*$/u, '');
  text = text.replace(/\s+\d{4,}.*$/u, '');
  text = text.replace(/\s+/g, ' ').trim();
  if (/([^\s])\1{3,}/.test(text)) return '';
  if (/["'.,\-]{3,}/.test(text)) return '';
  text = text.replace(/^[^\u0900-\u097F]+/, '').trim();
  if (!/(?:वार्ड|नं|न०|सं|क्र|no)\s*[:.\-\s]*\d+$/i.test(text)) {
    text = text.replace(/\s+\d+$/, '').trim();
  }
  text = text.replace(/[\s\-_,:;|/\\+=–—\u0964\u0965]+$/, '').trim();
  text = text.replace(/\s*,\s*/g, ', ').replace(/\s{2,}/g, ' ').trim();
  if (text.length > 120 || devanagariCount(text) < 2) return '';
  return text;
}

// Build exact GP -> Map(normVillage -> canonicalExcelVillage) from VIDHANSHABHA 2028 Excel JSON
const gpVillagesMap = new Map();
for (const sObj of Object.values(officialHierarchy || {})) {
  for (const wObj of Object.values(sObj?.wards || {})) {
    for (const [gpName, gpObj] of Object.entries(wObj?.panchayats || {})) {
      const gk = normKey(gpName);
      if (!gpVillagesMap.has(gk)) gpVillagesMap.set(gk, new Map());
      for (const v of (gpObj?.villages || [])) {
        const vName = typeof v === 'string' ? v : v?.name;
        if (vName) gpVillagesMap.get(gk).set(normKey(vName), vName.trim());
      }
    }
  }
}

async function main() {
  const mongoUri = process.env.MONGO_URI || 'mongodb://mongo:27017/political_crm';
  await mongoose.connect(mongoUri);
  const col = mongoose.connection.db.collection('members');

  console.log('================================================================');
  console.log(' 1. STANDARDIZING VILLAGE NAMES FOR ALL 315 PARTS (EXCEL MASTER)');
  console.log('================================================================');
  let villageUpdated = 0;

  for (let p = 1; p <= 315; p++) {
    const loc = getMasterLocationForBooth(p);
    const p1 = page1Master[String(p)] || {};
    const p1Village = String(p1.village || '').trim();
    // Prefer exact Page-1 PDF village if valid Hindi (at least 2 Devanagari chars), else master booth village
    const baseVillage = (p1Village && devanagariCount(p1Village) >= 2) ? p1Village : (loc?.village || '');
    if (!baseVillage) continue;

    const partStr = String(p);
    const gpKey = normKey(loc?.gramPanchayat || '');
    const validGpVillages = gpVillagesMap.get(gpKey) || new Map();

    // Find all distinct village strings currently stored in this part
    const distinctVillages = await col.distinct('village', { partNumber: { $in: [partStr, p] } });

    for (const rawV of distinctVillages) {
      const trimmed = String(rawV || '').trim();
      const nk = normKey(trimmed);

      // If this voter's village is already another valid village in the SAME Gram Panchayat (multi-village booth),
      // keep it cleanly canonicalized to the Excel spelling; otherwise normalize to Page-1 / master village!
      let targetVillage = baseVillage;
      if (nk && validGpVillages.has(nk) && nk !== normKey(baseVillage)) {
        targetVillage = validGpVillages.get(nk);
      }

      if (trimmed !== targetVillage) {
        const res = await col.updateMany(
          { partNumber: { $in: [partStr, p] }, village: rawV },
          { $set: { village: targetVillage } }
        );
        villageUpdated += res.modifiedCount || 0;
      }
    }
  }
  console.log(`Standardized village names on ${villageUpdated} voter records across 315 parts.`);

  console.log('\n================================================================');
  console.log(' 2. CLEANING & CANONICALIZING ANUBHAG (sectionName) PER SECTION');
  console.log('================================================================');
  const secAgg = await col.aggregate([
    { $match: { partNumber: { $nin: ['', null] } } },
    {
      $group: {
        _id: {
          partNumber: '$partNumber',
          sectionNumber: { $ifNull: ['$sectionNumber', '1'] },
          sectionName: { $ifNull: ['$sectionName', ''] },
        },
        count: { $sum: 1 },
      },
    },
  ]).toArray();

  // Group by (partNumber, sectionNumber)
  const byPartSection = new Map();
  for (const row of secAgg) {
    const pStr = String(row._id.partNumber || '').trim();
    const sNum = String(row._id.sectionNumber || '1').trim() || '1';
    const rawName = String(row._id.sectionName || '');
    const key = `${pStr}::${sNum}`;
    if (!byPartSection.has(key)) {
      byPartSection.set(key, { partNumber: pStr, sectionNumber: sNum, rawEntries: [] });
    }
    byPartSection.get(key).rawEntries.push({ rawName, cleaned: cleanAnubhagName(rawName), count: row.count });
  }

  let sectionsNormalized = 0;
  let sectionRecordsUpdated = 0;

  for (const grp of byPartSection.values()) {
    // Priority 1: Exact Official Page-1 PDF Anubhag Name (from pdfPage1Master315.json)
    const p1SecMap = (page1Master[String(grp.partNumber)] || {}).sectionMap || {};
    const p1ExactSec = cleanAnubhagName(p1SecMap[String(grp.sectionNumber)] || '');

    let bestName = p1ExactSec;

    // Priority 2: Majority vote among cleaned valid section names in DB
    if (!bestName) {
      const votes = new Map();
      for (const e of grp.rawEntries) {
        if (!e.cleaned) continue;
        votes.set(e.cleaned, (votes.get(e.cleaned) || 0) + e.count);
      }
      if (votes.size > 0) {
        const sorted = [...votes.entries()].sort((a, b) => b[1] - a[1]);
        bestName = sorted[0][0];
      } else {
        // Priority 3: Fallback "मुख्य ग्राम, <CanonicalVillage>"
        const loc = getMasterLocationForBooth(grp.partNumber);
        const p1V = String((page1Master[String(grp.partNumber)] || {}).village || '').trim();
        const vLabel = (p1V && devanagariCount(p1V) >= 2) ? p1V : (loc?.village || '');
        bestName = vLabel ? `मुख्य ग्राम, ${vLabel}` : '';
      }
    }

    if (!bestName) continue;

    // Update any rawName in this (partNumber, sectionNumber) that differs from bestName
    const mismatchedRaws = grp.rawEntries
      .filter((e) => e.rawName !== bestName)
      .map((e) => e.rawName);

    if (mismatchedRaws.length > 0) {
      const matchClause = {
        partNumber: grp.partNumber,
        $or: [
          { sectionNumber: grp.sectionNumber },
          ...(grp.sectionNumber === '1' ? [{ sectionNumber: { $in: ['', null] } }] : []),
        ],
        sectionName: { $in: mismatchedRaws.includes('') ? [...mismatchedRaws, null] : mismatchedRaws },
      };
      const res = await col.updateMany(matchClause, { $set: { sectionName: bestName } });
      if (res.modifiedCount > 0) {
        sectionsNormalized++;
        sectionRecordsUpdated += res.modifiedCount;
      }
    }
  }
  console.log(`Normalized ${sectionsNormalized} (part + section) groups -> updated ${sectionRecordsUpdated} voter records.`);

  console.log('\n================================================================');
  console.log(' 3. FINAL CLEAN SUMMARY (SAMITI -> GPs -> VILLAGES -> ANUBHAGS)');
  console.log('================================================================');
  const summary = await col.aggregate([
    { $match: { isDeleted: { $ne: true } } },
    {
      $group: {
        _id: '$panchayatSamiti',
        active: { $sum: 1 },
        parts: { $addToSet: '$partNumber' },
        gps: { $addToSet: '$gramPanchayat' },
        villages: { $addToSet: '$village' },
        sections: { $addToSet: '$sectionName' },
      },
    },
    { $sort: { active: -1 } },
  ]).toArray();

  for (const s of summary) {
    console.log(
      `  ${(s._id || '(blank)').padEnd(22)} | Active: ${String(s.active).padStart(6)} | Parts: ${String((s.parts || []).filter(Boolean).length).padStart(3)} | GPs: ${String((s.gps || []).filter(Boolean).length).padStart(2)} | Villages: ${String((s.villages || []).filter(Boolean).length).padStart(3)} | Unique Anubhags: ${(s.sections || []).filter(Boolean).length}`
    );
  }

  await mongoose.disconnect();
  process.exit(0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
