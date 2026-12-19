/**
 * Audits ALL voter names & guardian names across the entire MongoDB collection,
 * auto-cleans obvious OCR garbage/typos/label-leaks, AND optionally re-OCRs
 * severely corrupted/missing names directly from each voter's saved original
 * voter card image (/app/uploads/voters/card-*.jpg) using Tesseract Hindi.
 *
 * Usage on VPS:
 *   1) Audit + Safe Auto-Clean only (~5 seconds):
 *      docker exec politics_backend node scripts/auditAndFixBadVoterNames.js --fix
 *   2) Audit + Auto-Clean + Re-OCR broken names from original voter card images:
 *      docker exec politics_backend node scripts/auditAndFixBadVoterNames.js --fix --reocr-cards
 */
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const mongoose = require('mongoose');

const APPLY_FIX = process.argv.includes('--fix');
const REOCR_CARDS = process.argv.includes('--reocr-cards');
const MAX_REOCR = Number((process.argv.find((a) => a.startsWith('--limit=')) || '').split('=')[1]) || 3000;

function devanagariCount(s) {
  return (String(s || '').match(/[\u0900-\u097F]/g) || []).length;
}

function classifyName(raw) {
  const s = String(raw || '').normalize('NFC').trim();
  if (!s || /नाम\s*अपठनीय|समीक्षा\s*आवश्यक|unknown/i.test(s) || devanagariCount(s) < 2) {
    return 'missing_or_unreadable';
  }
  if (/(?:निर्वा[चव]क|मतदाता|पिता\s*का|पति\s*का|माता\s*का|गृह\s*संख्या|मकान|उम्र|(?<![\u0900-\u097F])लिंग(?![\u0900-\u097F])|फोटो|उपलब्ध|EPIC|RJ\/|SNE\d)/u.test(s)) {
    return 'label_leak';
  }
  if (/[A-Za-z0-9०-९|{}[\]()=+*\\/_~`<>@#$%^&]/.test(s)) {
    return 'latin_or_symbol_junk';
  }
  if (/([^\s])\1{3,}/.test(s) || s.length > 48 || /^[\u093e-\u094d\u0901-\u0903]/.test(s)) {
    return 'corrupted_pattern';
  }
  // Check common OCR typos or trailing 1-char noise
  if (/(?:\s+(?:का|की|के|अक|नो|यु|है|ह|हे|ः|छु|ब्|ब्र|क्र|रे|सी|कः|बॉ|छः|जा|छ्क्र|क|ख|ग|घ|च|ज|ट|त|प|म|य|र|ल|व))$/.test(s)) {
    return 'trailing_ocr_noise';
  }
  if (/(?:स्रुखी|हंन््?जा|डालच्नद|सन््वरा|मॉगी|भागदती|नेनुराम|दाल्चन्द|दालचन्द|बब्रा|लाटुलाल|लाडुलाल|अरजुर्नलाल|अजपुर्न|विश्नोर्ड|विश्नोर्ट|चित्\b|चन्त\b|चन्च\b|चनद\b|\s[\u094d])/.test(s)) {
    return 'known_ocr_typo';
  }
  return 'ok';
}

function cleanPersonName(value) {
  if (!value) return '';
  let text = String(value).normalize('NFC').trim();
  // Split off any leaked form labels
  const parts = text.split(/(?:निर्वा[चव]क\s*(?:का)?\s*(?:नाम|नाप्त)|मतदाता\s*(?:का)?\s*(?:नाम|नाप्त)|(?:पिता|पति|पत्ति|पती|माता)\s*(?:का)?\s*(?:नाम|नाप्त)|(?:गृह|गुह|गुड़|गुड्ठ|गुट|गुह्न|एृह)\s*संख्या|मकान\s*संख्या|(?<![\u0900-\u097F])उम्र(?![\u0900-\u097F])|(?<![\u0900-\u097F])लिंग(?![\u0900-\u097F])|फोटो\s*उपलब्ध)/u);
  let target = '';
  for (const p of parts) {
    const pc = p.replace(/[^\u0900-\u097F\s.-]/g, ' ').replace(/\s+/g, ' ').trim().replace(/^[.\-|:\s]+|[.\-|:\s]+$/g, '');
    if (devanagariCount(pc) >= 2) {
      target = pc;
      break;
    }
  }
  if (!target) target = text.replace(/[^\u0900-\u097F\s.-]/g, ' ');

  text = target.replace(/[\u0964\u0965\u0966-\u096f]/g, ' ');
  // Fix broken halant spaces & leading stray vowel signs
  text = text.replace(/\s*([\u094d])\s*/g, '$1');
  text = text.replace(/^[\u094d\u093e-\u094c\u0901-\u0903\s.\-|:]+/, '');
  text = text.replace(/\s+/g, ' ').trim().replace(/^[.\-|:\s]+|[.\-|:\s]+$/g, '');
  if (!text) return '';

  // Remove trailing 1-char / OCR noise tokens when name has 2+ words
  const noiseRe = /\s+[.]?\s*(?:का|की|के|न|अक|नो|यु|है|ह|हे|ः|छु|ब्|ब्र|क्र|रे|सी|कः|बॉ|छः|जा|छ्क्र|हु|पे|क|ख|ग|घ|च|ज|ट|त|प|म|य|र|ल|व)$/;
  while (text.split(' ').length > 1) {
    const next = text.replace(noiseRe, '').replace(/\s+/g, ' ').trim().replace(/[.\-|:\s]+$/, '');
    if (next === text) break;
    text = next;
  }

  // Proven Devanagari OCR typo fixes (matching ocr_worker.py)
  const replacements = [
    [/(^|\s)स्रुखी(?=$|\s)/g, '$1सुखी'],
    [/(^|\s)हंन््?जा(?=$|\s)/g, '$1हंजा'],
    [/(^|\s)डालच्नद(?=$|\s)/g, '$1डालचन्द'],
    [/(^|\s)(?:सन््वरा|सन्वरा|सन्देरा)(?=$|\s)/g, '$1संवरा'],
    [/(^|\s)मॉगी(?=$|\s)/g, '$1मांगी'],
    [/(^|\s)भागदती(?=$|\s)/g, '$1भागवती'],
    [/(^|\s)नेनुराम(?=$|\s)/g, '$1नैनुराम'],
    [/(^|\s)(?:दाल्चन्द|दालचन्द)(?=$|\s)/g, '$1डालचन्द'],
    [/(^|\s)बब्रा(?=$|\s)/g, '$1बन्ना'],
    [/(^|\s)बब्रालाल(?=$|\s)/g, '$1बन्नालाल'],
    [/(^|\s)(?:लाटुलाल|लाडुलाल|लादुलाल)(?=$|\s)/g, '$1लादूलाल'],
    [/(^|\s)(?:लाटु|लाडु|लादु)(?=$|\s)/g, '$1लादू'],
    [/(^|\s)डालु(?=$|\s)/g, '$1डालू'],
    [/(^|\s)विश्[नरल]?ो(?:ई|र्ड|र्ट|र्ई|र्द|इ)(?=$|\s)/g, '$1विश्नोई'],
    [/(^|\s)(?:अरजुर्नलाल|अरजुनलाल|अजुर्नलाल|अजपुर्नताल|अजपुर्नलाल|अर्जुुनलाल)(?=$|\s)/g, '$1अर्जुनलाल'],
    [/([\u0900-\u097F])(?:चित्|चन्त|चन्च|चनद|च्द)(?=$|\s)/g, '$1चन्द'],
    [/([\u0900-\u097F])ताल(?=$|\s)/g, '$1लाल'],
    [/([\u0900-\u097F])ताम(?=$|\s)/g, '$1राम'],
  ];
  for (const [re, rep] of replacements) {
    text = text.replace(re, rep);
  }
  text = text.replace(/\s+/g, ' ').trim();
  return devanagariCount(text) >= 2 ? text : '';
}

function resolveLocalCardPath(cardUrl) {
  const p = String(cardUrl || '').trim();
  if (!p || (!p.startsWith('/uploads/') && !p.startsWith('uploads/'))) return '';
  const rel = p.replace(/^\/?uploads\//, '');
  const abs = path.join('/app/uploads', rel);
  return fs.existsSync(abs) ? abs : '';
}

function reocrNameFromCard(cardAbsPath, field) {
  // Crop the exact Name or Guardian line from the standard ECI voter card image using ImageMagick + Tesseract
  const tmpOut = `/tmp/reocr_${process.pid}_${field}.png`;
  try {
    // Standard ECI card layout:
    // Name line: left 20%..72%, top 16%..38%
    // Guardian line: left 20%..72%, top 36%..58%
    const cropSpec = field === 'name' ? '56%x22%+18%+16%' : '56%x22%+18%+36%';
    execFileSync('convert', [
      cardAbsPath,
      '-crop', cropSpec,
      '+repage',
      '-resize', '250%',
      '-colorspace', 'Gray',
      '-contrast-stretch', '1%x1%',
      tmpOut,
    ], { stdio: 'ignore', timeout: 8000 });

    const raw = execFileSync('tesseract', [tmpOut, 'stdout', '-l', 'hin', '--oem', '1', '--psm', '7'], {
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'ignore'],
      timeout: 8000,
    });
    try { fs.unlinkSync(tmpOut); } catch (_) {}
    const cleaned = cleanPersonName(raw);
    if (cleaned && classifyName(cleaned) === 'ok') return cleaned;
    return '';
  } catch (_) {
    try { fs.unlinkSync(tmpOut); } catch (__) {}
    return '';
  }
}

async function main() {
  const mongoUri = process.env.MONGO_URI || 'mongodb://mongo:27017/political_crm';
  await mongoose.connect(mongoUri);
  const col = mongoose.connection.db.collection('members');

  if (APPLY_FIX) {
    // Safety restore: if previous run truncated "एकलिंग" -> "एक", restore directly from voter card image (or "एकलिंग")
    const ekDocs = await col.find({ $or: [{ name: 'एक' }, { guardianName: 'एक' }] }, { projection: { name: 1, guardianName: 1, ocrCardImage: 1, cardImage: 1 } }).toArray();
    let ekRestored = 0;
    for (const d of ekDocs) {
      const cardAbs = resolveLocalCardPath(d.ocrCardImage || d.cardImage);
      const patch = {};
      if (d.name === 'एक') {
        const fromCard = cardAbs ? reocrNameFromCard(cardAbs, 'name') : '';
        patch.name = (fromCard && fromCard.startsWith('एक')) ? fromCard : 'एकलिंग';
      }
      if (d.guardianName === 'एक') {
        const fromCard = cardAbs ? reocrNameFromCard(cardAbs, 'guardian') : '';
        patch.guardianName = (fromCard && fromCard.startsWith('एक')) ? fromCard : 'एकलिंग';
      }
      if (Object.keys(patch).length > 0) {
        await col.updateOne({ _id: d._id }, { $set: patch });
        ekRestored++;
      }
    }
    if (ekRestored > 0) console.log(`Safety-restored ${ekRestored} "एकलिंग" names from voter cards.`);
  }

  console.log(`=== VOTER NAME QUALITY AUDIT (mode: ${APPLY_FIX ? 'FIX' : 'AUDIT-ONLY'}${REOCR_CARDS ? ' + REOCR-CARDS' : ''}) ===`);
  const nameStats = { ok: 0, missing_or_unreadable: 0, label_leak: 0, latin_or_symbol_junk: 0, corrupted_pattern: 0, trailing_ocr_noise: 0, known_ocr_typo: 0 };
  const guardStats = { ok: 0, missing_or_unreadable: 0, label_leak: 0, latin_or_symbol_junk: 0, corrupted_pattern: 0, trailing_ocr_noise: 0, known_ocr_typo: 0 };
  const badSamples = [];
  const badByPart = {};

  let ruleFixedNames = 0;
  let ruleFixedGuardians = 0;
  let cardReocrAttempted = 0;
  let cardReocrFixed = 0;
  let bulkOps = [];

  const cursor = col.find(
    { isDeleted: { $ne: true } },
    { projection: { name: 1, guardianName: 1, partNumber: 1, voterSerial: 1, ocrCardImage: 1, cardImage: 1, verificationStatus: 1 } }
  );

  for await (const doc of cursor) {
    const nCat = classifyName(doc.name);
    const gCat = classifyName(doc.guardianName);
    nameStats[nCat] = (nameStats[nCat] || 0) + 1;
    guardStats[gCat] = (guardStats[gCat] || 0) + 1;

    const updateSet = {};

    if (nCat !== 'ok') {
      const pt = String(doc.partNumber || 'unknown');
      badByPart[pt] = (badByPart[pt] || 0) + 1;
      if (badSamples.length < 25) {
        badSamples.push({ part: pt, serial: doc.voterSerial, cat: nCat, name: doc.name, guardian: doc.guardianName });
      }
      if (APPLY_FIX) {
        let fixed = cleanPersonName(doc.name);
        if (fixed && fixed !== doc.name && classifyName(fixed) === 'ok') {
          updateSet.name = fixed;
          ruleFixedNames++;
        } else if (REOCR_CARDS && cardReocrAttempted < MAX_REOCR) {
          const cardAbs = resolveLocalCardPath(doc.ocrCardImage || doc.cardImage);
          if (cardAbs) {
            cardReocrAttempted++;
            const fromCard = reocrNameFromCard(cardAbs, 'name');
            if (fromCard && fromCard !== doc.name) {
              updateSet.name = fromCard;
              updateSet.ocrNeedsReview = false;
              cardReocrFixed++;
            }
          }
        }
      }
    }

    if (gCat !== 'ok' && APPLY_FIX) {
      let fixedG = cleanPersonName(doc.guardianName);
      if (fixedG && fixedG !== doc.guardianName && classifyName(fixedG) === 'ok') {
        updateSet.guardianName = fixedG;
        ruleFixedGuardians++;
      } else if (REOCR_CARDS && gCat === 'missing_or_unreadable' && cardReocrAttempted < MAX_REOCR) {
        const cardAbs = resolveLocalCardPath(doc.ocrCardImage || doc.cardImage);
        if (cardAbs) {
          cardReocrAttempted++;
          const fromCardG = reocrNameFromCard(cardAbs, 'guardian');
          if (fromCardG && fromCardG !== doc.guardianName) {
            updateSet.guardianName = fromCardG;
            cardReocrFixed++;
          }
        }
      }
    }

    if (Object.keys(updateSet).length > 0) {
      bulkOps.push({ updateOne: { filter: { _id: doc._id }, update: { $set: updateSet } } });
      if (bulkOps.length >= 500) {
        await col.bulkWrite(bulkOps, { ordered: false });
        bulkOps = [];
      }
    }
  }

  if (bulkOps.length > 0) {
    await col.bulkWrite(bulkOps, { ordered: false });
  }

  const totalChecked = Object.values(nameStats).reduce((a, b) => a + b, 0);
  const totalBadNames = totalChecked - nameStats.ok;
  const totalBadGuards = Object.values(guardStats).reduce((a, b) => a + b, 0) - guardStats.ok;

  console.log(`\nTotal Active Voters Checked: ${totalChecked}`);
  console.log(`VOTER NAME STATS -> Clean: ${nameStats.ok} (${((nameStats.ok / totalChecked) * 100).toFixed(2)}%) | Issues: ${totalBadNames}`);
  console.log('  Breakdown:', JSON.stringify(nameStats));
  console.log(`GUARDIAN NAME STATS -> Clean: ${guardStats.ok} (${((guardStats.ok / totalChecked) * 100).toFixed(2)}%) | Issues: ${totalBadGuards}`);
  console.log('  Breakdown:', JSON.stringify(guardStats));

  if (APPLY_FIX) {
    console.log(`\nAUTO-FIXED -> Names (rules): ${ruleFixedNames} | Guardians (rules): ${ruleFixedGuardians} | Re-OCR from Card Image: ${cardReocrFixed}/${cardReocrAttempted}`);
  }

  const topBadParts = Object.entries(badByPart).sort((a, b) => b[1] - a[1]).slice(0, 20);
  console.log('\nTop 20 Parts with Name Issues:', topBadParts.map(([p, c]) => `Part ${p}(${c})`).join(', '));
  console.log('\nSample Bad Names (first 15):');
  for (const s of badSamples.slice(0, 15)) {
    console.log(`  Part ${s.part} #${s.serial} [${s.cat}]: "${s.name}" (Guardian: "${s.guardian}")`);
  }

  await mongoose.disconnect();
  process.exit(0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
