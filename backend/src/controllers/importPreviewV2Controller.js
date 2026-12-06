const XLSX = require('xlsx');
const ImportPreview = require('../models/ImportPreview');
const ImportReview = require('../models/ImportReview');
const Member = require('../models/Member');
const Area = require('../models/Area');
const { normalizeEpic, isValidEpic } = require('../utils/epic');
const { normalizeCastePair, normalizeSingleCasteToken } = require('../utils/casteTaxonomy');

const targets = [
  'name', 'surname', 'mobile', 'altMobile', 'voterId', 'voterSerial',
  'guardianName', 'houseNumber', 'age', 'gender', 'address', 'location',
  'village', 'gramPanchayat', 'tehsil', 'areaName', 'caste', 'subCaste', 'gotra',
  'organizationPost', 'occupation', 'education', 'supportLevel', 'partyPreference',
  'assemblyNumber', 'assemblyName', 'partNumber', 'boothNumber',
  'sectionNumber', 'sectionName', 'pinCode', 'spouseName', 'notes',
];

const guess = (header) => {
  const key = String(header).toLowerCase().replace(/[\s_-]/g, '');
  const aliases = {
    name: ['name', 'fullname', 'नाम', 'मतदाताकानाम'],
    surname: ['surname', 'lastname', 'उपनाम'],
    mobile: ['mobile', 'phone', 'मोबाइल'],
    altMobile: ['altmobile', 'alternate', 'वैकल्पिक'],
    voterId: ['voterid', 'epic', 'मतदातापहचान'],
    voterSerial: ['voterserial', 'serial', 'srno', 'sno', 'क्रमांक', 'क्रम'],
    guardianName: ['guardian', 'father', 'husband', 'पिता', 'पति'],
    houseNumber: ['houseno', 'housenumber', 'house', 'मकान', 'गृह'],
    age: ['age', 'उम्र', 'आयु'],
    gender: ['gender', 'sex', 'लिंग'],
    address: ['address', 'पता'],
    village: ['village', 'गांव', 'गाँव'],
    gramPanchayat: ['grampanchayat', 'panchayat', 'ग्रामपंचायत', 'पंचायत'],
    tehsil: ['tehsil', 'तहसील'],
    areaName: ['area', 'नगरपालिका', 'क्षेत्र'],
    caste: ['caste', 'जाति'],
    subCaste: ['subcaste', 'उपजाति'],
    gotra: ['gotra', 'गोत्र'],
    organizationPost: ['post', 'designation', 'पद'],
    occupation: ['occupation', 'business', 'व्यवसाय', 'काम'],
    education: ['education', 'शिक्षा'],
    partyPreference: ['party', 'पार्टी'],
    partNumber: ['partno', 'partnumber', 'part', 'भाग'],
    boothNumber: ['boothno', 'boothnumber', 'booth', 'बूथ'],
    sectionNumber: ['sectionno', 'sectionnumber', 'अनुभागसंख्या'],
    sectionName: ['sectionname', 'section', 'अनुभाग'],
    pinCode: ['pincode', 'pin', 'पिन'],
    spouseName: ['spouse', 'जीवनसाथी'],
    notes: ['note', 'remark', 'टिप्पणी', 'विवरण'],
  };
  return Object.entries(aliases).find(([, values]) => values.some((value) => key.includes(value)))?.[0] || '';
};

const rowsFrom = (preview) => {
  const workbook = XLSX.readFile(preview.filePath);
  return XLSX.utils.sheet_to_json(workbook.Sheets[workbook.SheetNames[0]], { defval: '' });
};

const normalizeGenderVal = (raw) => {
  const s = String(raw || '').trim().toLowerCase();
  if (!s) return '';
  if (s === 'm' || s === 'male' || s.includes('पुरुष') || s === 'पु') return 'male';
  if (s === 'f' || s === 'female' || s.includes('महिला') || s === 'म') return 'female';
  if (s === 'o' || s === 'other' || s.includes('अन्य')) return 'other';
  return '';
};

const mapRows = (rows, mapping, corrections = {}) => rows.map((row, index) => {
  const item = {};
  for (const [source, target] of Object.entries(mapping || {})) {
    if (target && targets.includes(target)) {
      const val = row[source];
      if (val !== undefined && val !== null && String(val).trim() !== '') {
        item[target] = String(val).trim();
      }
    }
  }
  Object.assign(item, corrections[String(index + 2)] || {});
  if (item.voterId) item.voterId = normalizeEpic(item.voterId);
  if (item.mobile) {
    const digits = String(item.mobile).replace(/\D/g, '').slice(-10);
    if (digits.length >= 10) item.mobile = digits;
    else delete item.mobile;
  }
  if (item.voterSerial) {
    const digits = String(item.voterSerial).replace(/\D/g, '').trim();
    if (digits) item.voterSerial = digits;
    else delete item.voterSerial;
  }
  if (item.partNumber) item.partNumber = String(item.partNumber).replace(/\D/g, '').trim() || item.partNumber;
  if (item.age !== undefined) {
    const ageNum = Number(String(item.age).replace(/\D/g, ''));
    if (ageNum >= 18 && ageNum <= 120) item.age = ageNum;
    else delete item.age;
  }
  if (item.gender) {
    const g = normalizeGenderVal(item.gender);
    if (g) item.gender = g;
    else delete item.gender;
  }
  return item;
});

const analyze = async (mapped) => {
  const epics = mapped.map((row) => row.voterId).filter(isValidEpic);
  const mobiles = mapped.map((row) => row.mobile).filter(Boolean);
  const partSerialQueries = mapped
    .filter((row) => !isValidEpic(row.voterId) && row.partNumber && row.voterSerial)
    .slice(0, 500)
    .map((row) => ({ partNumber: String(row.partNumber), voterSerial: String(row.voterSerial) }));

  const existing = await Member.find({
    $or: [
      ...(epics.length ? [{ voterId: { $in: epics } }] : []),
      ...(mobiles.length ? [{ mobile: { $in: mobiles } }] : []),
      ...(partSerialQueries.length ? [{ $or: partSerialQueries }] : []),
    ].length
      ? [
          ...(epics.length ? [{ voterId: { $in: epics } }] : []),
          ...(mobiles.length ? [{ mobile: { $in: mobiles } }] : []),
          ...(partSerialQueries.length ? [{ $or: partSerialQueries }] : []),
        ]
      : [{ _id: null }],
  }).select('voterId mobile partNumber voterSerial').lean();

  const existingEpics = new Set(existing.map((item) => item.voterId));
  const existingMobiles = new Set(existing.map((item) => item.mobile).filter(Boolean));
  const existingPartSerials = new Set(existing.map((item) => `${item.partNumber}::${item.voterSerial}`));
  const counts = new Map();
  for (const epic of epics) counts.set(epic, (counts.get(epic) || 0) + 1);
  const partSerialMatches = mapped.filter(
    (row) => !isValidEpic(row.voterId) && row.partNumber && row.voterSerial && existingPartSerials.has(`${row.partNumber}::${row.voterSerial}`),
  ).length;
  const epicUpdates = epics.filter((epic) => existingEpics.has(epic)).length;
  return {
    total: mapped.length,
    validEpic: epics.length,
    invalidEpic: mapped.filter((row) => !isValidEpic(row.voterId)).length,
    partSerialMatches,
    updates: epicUpdates + partSerialMatches,
    creates: mapped.filter((row) => isValidEpic(row.voterId) && !existingEpics.has(row.voterId)).length,
    fileDuplicates: [...counts.values()].filter((count) => count > 1).reduce((sum, count) => sum + count, 0),
    mobileDuplicates: mapped.filter((row) => row.mobile && existingMobiles.has(row.mobile)).length,
    invalidRows: mapped.map((row, index) => ({
      row: index + 2,
      name: row.name || '',
      voterId: row.voterId || '',
      mobile: row.mobile || '',
      areaName: row.areaName || '',
      organizationPost: row.organizationPost || '',
    })).filter((row) => !isValidEpic(row.voterId)).slice(0, 100),
  };
};

exports.preview = async (req, res, next) => {
  try {
    if (!req.file) return res.status(400).json({ message: 'Excel/CSV file required' });
    const workbook = XLSX.readFile(req.file.path);
    const rows = XLSX.utils.sheet_to_json(workbook.Sheets[workbook.SheetNames[0]], { defval: '' });
    const headers = rows.length ? Object.keys(rows[0]) : [];
    const mapping = Object.fromEntries(headers.map((header) => [header, guess(header)]));
    const preview = await ImportPreview.create({
      filename: req.file.originalname,
      filePath: req.file.path,
      headers,
      sampleRows: rows.slice(0, 20),
      rowCount: rows.length,
      createdBy: req.currentUser._id,
      expiresAt: new Date(Date.now() + 86400000),
    });
    res.json({
      previewId: preview._id,
      filename: preview.filename,
      headers,
      targets,
      suggestedMapping: mapping,
      sampleRows: preview.sampleRows,
      summary: await analyze(mapRows(rows, mapping)),
    });
  } catch (error) { next(error); }
};

exports.validate = async (req, res, next) => {
  try {
    const preview = await ImportPreview.findOne({ _id: req.params.id, createdBy: req.currentUser._id });
    if (!preview) return res.status(404).json({ message: 'Preview expired or not found' });
    res.json(await analyze(mapRows(rowsFrom(preview), req.body.mapping, req.body.corrections)));
  } catch (error) { next(error); }
};

exports.commit = async (req, res, next) => {
  try {
    const preview = await ImportPreview.findOne({ _id: req.params.id, createdBy: req.currentUser._id });
    if (!preview) return res.status(404).json({ message: 'Preview expired or not found' });
    const mode = req.body.mode === 'update_only' ? 'update_only' : 'upsert';
    const ward = req.currentUser.role === 'ward_head' ? req.currentUser.assignedWard?._id || req.currentUser.assignedWard : req.body.ward;
    const booth = req.currentUser.role === 'booth' ? req.currentUser.assignedBooth?._id || req.currentUser.assignedBooth : req.body.booth;
    if (mode !== 'update_only' && (!ward || !booth)) {
      return res.status(400).json({ message: 'Ward and booth are required before adding new voters.' });
    }
    const mapped = mapRows(rowsFrom(preview), req.body.mapping, req.body.corrections);
    const seen = new Set();
    let created = 0; let updated = 0; let reviewRequired = 0; let duplicateSkipped = 0; let notFoundSkipped = 0;
    for (const item of mapped) {
      const hasEpic = Boolean(item.voterId && isValidEpic(item.voterId));
      const dedupKey = hasEpic
        ? `epic:${item.voterId}`
        : (item.partNumber && item.voterSerial ? `ps:${item.partNumber}::${item.voterSerial}` : (item.mobile ? `mob:${item.mobile}` : ''));
      if (dedupKey && seen.has(dedupKey)) { duplicateSkipped += 1; continue; }
      if (dedupKey) seen.add(dedupKey);

      if (item.areaName) {
        const escaped = String(item.areaName).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
        const area = await Area.findOne({ name: new RegExp(`^${escaped}$`, 'i'), active: true });
        if (area) item.area = area._id;
      }
      delete item.areaName;

      let existing = null;
      if (hasEpic) {
        existing = await Member.findOne({ voterId: item.voterId });
      }
      if (!existing && item.partNumber && item.voterSerial) {
        existing = await Member.findOne({ partNumber: String(item.partNumber), voterSerial: String(item.voterSerial) });
      }
      if (!existing && item.mobile) {
        const mobMatches = await Member.find({ mobile: item.mobile }).limit(2);
        if (mobMatches.length === 1) existing = mobMatches[0];
      }

      if (existing) {
        for (const [k, v] of Object.entries(item)) {
          if (k === 'voterId') continue;
          if (v !== undefined && v !== null && String(v).trim() !== '') {
            existing[k] = v;
          }
        }
        if (item.caste || item.subCaste) {
          const pair = normalizeCastePair(existing.caste, existing.subCaste);
          existing.caste = pair.caste;
          existing.subCaste = pair.subCaste;
        }
        if (item.gotra) {
          existing.gotra = normalizeSingleCasteToken(existing.gotra);
        }
        existing.updatedBy = req.currentUser._id;
        await existing.save();
        updated += 1;
        continue;
      }

      if (mode === 'update_only') {
        notFoundSkipped += 1;
        continue;
      }

      if (item.caste || item.subCaste) {
        const pair = normalizeCastePair(item.caste, item.subCaste);
        item.caste = pair.caste;
        item.subCaste = pair.subCaste;
      }
      if (item.gotra) item.gotra = normalizeSingleCasteToken(item.gotra);

      if (!item.name || !hasEpic) {
        await ImportReview.create({
          sourceType: preview.filename.toLowerCase().endsWith('.csv') ? 'csv' : 'excel',
          sourceFile: preview.filename,
          reason: !item.name ? 'Name missing' : 'EPIC missing or invalid',
          suggestedData: item, ward, booth, createdBy: req.currentUser._id,
        });
        reviewRequired += 1;
        continue;
      }
      await Member.create({ ...item, ward, booth, createdBy: req.currentUser._id, updatedBy: req.currentUser._id });
      created += 1;
    }
    await preview.deleteOne();
    res.json({ created, updated, reviewRequired, duplicateSkipped, notFoundSkipped, total: mapped.length });
  } catch (error) { next(error); }
};
