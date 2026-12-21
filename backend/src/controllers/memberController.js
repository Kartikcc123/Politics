const mongoose = require('mongoose');
const QRCode = require('qrcode');
const Member = require('../models/Member');
const ElectoralMembership = require('../models/ElectoralMembership');
const Family = require('../models/Family');
const Booth = require('../models/Booth');
const Group = require('../models/Group');
const Party = require('../models/Party');
const Ward = require('../models/Ward');
const Area = require('../models/Area');
const User = require('../models/User');
const { applyMemberScope, assertBoothAccess, assertWardAccess, assertMemberAccess, requirePermission } = require('../utils/boothAccess');
const { writeActivity } = require('../middleware/activityLogger');
const { requireValidEpic, isValidEpic, normalizeEpic } = require('../utils/epic');
const { syncMemberFamily, removeMemberFromFamilies } = require('../utils/familySync');
const { persistLocalImage, deleteLocalImageIfSafe } = require('../utils/persistentMedia');
const { recheckCardOcr } = require('../utils/cardOcr');
const { matchingLocationNames } = require('../utils/locationMerge');
const { invalidateMemberData } = require('../utils/dataCache');
const { SUBCASTE_GROUPS, normalizeSingleCasteToken, normalizeCastePair } = require('../utils/casteTaxonomy');
const {
  buildMemberSearchData,
  buildSearchConditions,
  buildFieldSearchConditions,
  buildStrictFieldSearchConditions,
  searchExactCandidates,
} = require('../utils/memberSearch');
const { getCanonicalLabelForBooth, getCanonicalVillageForBooth } = require('../config/boothToVillageMaster');

const populate = 'party ward booth area createdBy updatedBy groups';
const maskMobile = (value) => {
  const text = String(value || '');
  return text.length >= 4 ? `${'*'.repeat(Math.max(0, text.length - 4))}${text.slice(-4)}` : text;
};
const maskMemberMobile = (member, user) => {
  if (user.role === 'admin' || user.permissions?.canViewFullMobile) return member;
  const value = member.toObject ? member.toObject() : { ...member };
  value.mobile = maskMobile(value.mobile);
  value.altMobile = maskMobile(value.altMobile);
  return value;
};

const searchRegex = (value) => new RegExp(String(value).replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'i');
const escapeRegex = (value) => String(value).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

const hindiFlexibleRegex = (value) => {
  if (!value) return undefined;
  const clean = String(value).trim().normalize('NFC');
  const tokens = [];
  for (let i = 0; i < clean.length; i++) {
    const char = clean[i];
    if (/[ँं़]/.test(char)) continue;
    if (/[डड़ड़]/.test(char)) {
      tokens.push('[डड़ड़]ा?[ँं़]?');
    } else if (/[ढढ़ढ़]/.test(char)) {
      tokens.push('[ढढ़ढ़]ा?[ँं़]?');
    } else if (/[नण]/.test(char)) {
      tokens.push('[नण]ा?[ँं़]?');
    } else if (/[शषस]/.test(char)) {
      tokens.push('[शषस]ा?[ँं़]?');
    } else if (/[बव]/.test(char)) {
      tokens.push('[बव]ा?[ँं़]?');
    } else if (/[इईिी]/.test(char)) {
      tokens.push('[इईिी]?[ँं़]?');
    } else if (/[उऊुू]/.test(char)) {
      tokens.push('[उऊुू]?[ँं़]?');
    } else if (/[एऐेै]/.test(char)) {
      tokens.push('[एऐेै]?[ँं़]?');
    } else if (/[ओऔोौ]/.test(char)) {
      tokens.push('[ओऔोौ]?[ँं़]?');
    } else if (/[दधथ]/.test(char)) {
      tokens.push('[दधथ]ा?[ँं़]?');
    } else if (char === 'ा') {
      tokens.push('ा?');
    } else if (char === ' ') {
      // space handled between tokens
    } else {
      tokens.push(char.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + 'ा?[ँं़]?');
    }
  }
  return new RegExp(tokens.join('\\s*'), 'i');
};
const normalizeMonthDayDate = (value) => {
  const raw = String(value ?? '').trim();
  if (!raw) return undefined;
  const normalized = raw.replace(/\//g, '-');
  let match = normalized.match(/^(\d{4})-(\d{1,2})-(\d{1,2})/);
  if (!match) match = normalized.match(/^(\d{1,2})-(\d{1,2})$/);
  if (!match) return value;
  const month = Number(match.length === 4 ? match[2] : match[1]);
  const day = Number(match.length === 4 ? match[3] : match[2]);
  if (!month || !day || month < 1 || month > 12 || day < 1 || day > 31) return undefined;
  return new Date(Date.UTC(2000, month - 1, day));
};

const estimateDobFromAge = (age) => {
  const numeric = Number(age);
  if (!Number.isFinite(numeric) || numeric < 18 || numeric > 120) return undefined;
  const now = new Date();
  return new Date(Date.UTC(now.getUTCFullYear() - Math.floor(numeric), 0, 1));
};

const normalizeMemberDates = (data) => {
  for (const key of ['dob', 'anniversary']) {
    if (!Object.prototype.hasOwnProperty.call(data, key)) continue;
    if (String(data[key] ?? '').trim() === '') {
      data[key] = undefined;
      continue;
    }
    data[key] = normalizeMonthDayDate(data[key]);
  }
};
const normalizeCasteName = (raw) => {
  if (!raw) return '';
  const s = String(raw).trim();
  const lower = s.toLowerCase();

  if (/^(brahman|brahamn|brahmin|ब्राहमण|ब्राह्मण|brahmane)$/i.test(lower) || lower.includes('brahm') || lower.includes('ब्राह्') || lower.includes('ब्राहम')) {
    return 'ब्राह्मण';
  }
  if (/^(lohar|lauhar|luhar|लोहार|लौहार)$/i.test(lower) || lower.includes('लोहार') || lower.includes('लौहार')) {
    return 'लोहार';
  }
  if (/^(bhambi|भांबी|भाम्भी)$/i.test(lower) || lower.includes('भांब') || lower.includes('भाम्भ')) {
    return 'भांबी';
  }
  if (/^(prajapat|prajapati|kumhar|प्रजापत|कुम्हार)$/i.test(lower) || lower.includes('प्रजाप') || lower.includes('कुम्हा')) {
    return 'प्रजापत';
  }
  if (/^(jain|mahajan|जैन|महाजन)$/i.test(lower) || lower.includes('जैन')) {
    return 'जैन';
  }
  if (/^(teli|sahu|तेली|साहू)$/i.test(lower) || lower.includes('तेली') || lower.includes('साहू')) {
    return 'तेली';
  }
  if (/^(meghwal|balai|salvi|मेघवाल|बलाई|सालवी)$/i.test(lower) || lower.includes('मेघवाल') || lower.includes('सालवी') || lower.includes('बलाई')) {
    return 'मेघवाल / बलाई';
  }
  if (/^(sen|nai|सेन|नाई)$/i.test(lower) || lower.includes('सेन') || lower.includes('नाई')) {
    return 'सेन (नाई)';
  }
  if (/^(rajput|राजपूत)$/i.test(lower) || lower.includes('राजपूत') || lower.includes('rajput')) {
    return 'राजपूत';
  }
  if (/^(jat|jaat|जाट)$/i.test(lower) || lower.includes('जाट') || lower.includes('jat')) {
    return 'जाट';
  }
  if (/^(gurjar|gujjar|गुर्जर)$/i.test(lower) || lower.includes('गुर्जर') || lower.includes('gurjar')) {
    return 'गुर्जर';
  }
  if (/^(muslim|मुस्लिम)$/i.test(lower) || lower.includes('मुस्लिम') || lower.includes('muslim')) {
    return 'मुस्लिम';
  }
  return s;
};

const getCasteRegex = (caste) => {
  const c = String(caste || '').trim();
  const lower = c.toLowerCase();
  if (lower.includes('brahm') || lower.includes('ब्राह्') || lower.includes('ब्राहम')) {
    const subs = (SUBCASTE_GROUPS['ब्राह्मण'] || []).map(escapeRegex).join('|');
    return `^(brahman|brahamn|brahmin|ब्राह्मण|ब्राहमण|${subs})$`;
  }
  if (lower.includes('लोहार') || lower.includes('लौहार') || lower.includes('lohar')) {
    return '^(lohar|lauhar|luhar|लोहार|लौहार|लौहर|गाडोलिया लौहार|गाडोलिया|गाडिया लौहार|गाडिया लोहार|गाड़िया लुहार|पांचाल)$';
  }
  if (lower.includes('भांब') || lower.includes('भाम्भ') || lower.includes('bhambi')) {
    return '^(bhambi|भांबी|भाम्भी|भाम्बी|बांबी)$';
  }
  if (lower.includes('प्रजाप') || lower.includes('कुम्हा') || lower.includes('prajapat')) {
    return '^(prajapat|prajapati|kumhar|प्रजापत|प्रजापति|कुम्हार|कुम्हार\\s*/\\s*प्रजापत)$';
  }
  if (lower.includes('जैन') || lower.includes('महाजन') || lower.includes('वैश्य') || lower.includes('jain')) {
    const mahajanSubs = (SUBCASTE_GROUPS['महाजन'] || []).map(escapeRegex).join('|');
    const jainSubs = (SUBCASTE_GROUPS['जैन'] || []).map(escapeRegex).join('|');
    return `^(jain|mahajan|जैन|महाजन|वैश्य\\s*/\\s*महाजन|${mahajanSubs}|${jainSubs})$`;
  }
  if (lower.includes('तेली') || lower.includes('साहू') || lower.includes('teli')) {
    return '^(teli|sahu|तेली|साहू|मोदी|तेली\\s*/\\s*राठौर)$';
  }
  if (lower.includes('मेघवाल') || lower.includes('बलाई') || lower.includes('सालवी') || lower.includes('meghwal')) {
    return '^(meghwal|balai|salvi|मेघवाल|बलाई|सालवी|मेघवाल\\s*/\\s*बलाई|मेघवाल\\s*/\\s*SC)$';
  }
  if (lower.includes('सेन') || lower.includes('नाई') || lower.includes('sen')) {
    return '^(sen|nai|सेन|नाई|सविता|सेन\\s*\\(नाई\\)|नाई\\s*/\\s*सेन)$';
  }
  if (lower.includes('रावणा राजपूत')) {
    return '^(रावणा राजपूत|दरोगा)$';
  }
  if (lower.includes('राजपूत') || lower.includes('rajput')) {
    const subs = (SUBCASTE_GROUPS['राजपूत'] || []).map(escapeRegex).join('|');
    return `^(rajput|राजपूत|चोहान राजपूत|तंवर राजपूत|सोलंकी राजपूत|चुण्डावत राजपूत|${subs})$`;
  }
  if (lower.includes('जाट') || lower.includes('jat')) {
    const subs = (SUBCASTE_GROUPS['जाट'] || []).map(escapeRegex).join('|');
    return `^(jat|jaat|जाट|${subs})$`;
  }
  if (lower.includes('गुर्जर') || lower.includes('gurjar')) {
    const subs = (SUBCASTE_GROUPS['गुर्जर'] || []).map(escapeRegex).join('|');
    return `^(gurjar|gujjar|गुर्जर|${subs})$`;
  }
  if (lower.includes('अहीर') || lower.includes('यादव') || lower.includes('yadav')) {
    return '^(अहीर|यादव|यदुवंशी|नंदवंशी|यादव\\s*/\\s*अहीर)$';
  }
  if (lower.includes('कलाल') || lower.includes('सुवालका')) {
    return '^(कलाल|सुवालका|टांक|टाक|मेवाड़ा|जायसवाल)$';
  }
  if (lower.includes('मुस्लिम') || lower.includes('muslim')) {
    const subs = (SUBCASTE_GROUPS['मुस्लिम'] || []).map(escapeRegex).join('|');
    return `^(muslim|मुस्लिम|मुसलमान|${subs})$`;
  }
  const canonical = normalizeSingleCasteToken(c);
  if (SUBCASTE_GROUPS[canonical]) {
    const subs = SUBCASTE_GROUPS[canonical].map(escapeRegex).join('|');
    return `^(${escapeRegex(canonical)}|${escapeRegex(c)}|${subs})$`;
  }
  return `^${escapeRegex(c)}$`;
};

const hindiEnglishCollator = new Intl.Collator(['en', 'hi'], {
  numeric: true,
  sensitivity: 'base',
  ignorePunctuation: true,
});

function compareLabels(a, b) {
  const left = String(a?.label ?? a?.value ?? '').trim();
  const right = String(b?.label ?? b?.value ?? '').trim();
  return hindiEnglishCollator.compare(left, right);
}

const isPersonalContact = (data) => data?.contactType === 'personal';

const assertPersonalContactAllowed = (user, data) => {
  if (!isPersonalContact(data)) return;
  if (user.role !== 'admin') {
    const err = new Error('Only admin can save personal contacts.');
    err.status = 403;
    throw err;
  }
};

const removeBlankObjectRefs = (data) => {
  for (const field of ['ward', 'booth', 'area', 'party']) {
    if (Object.prototype.hasOwnProperty.call(data, field) && !String(data[field] || '').trim()) {
      delete data[field];
    }
  }
};

const duplicateWarnings = async (data, excludeId) => {
  const or = [];
  if (data.mobile) or.push({ mobile: data.mobile });
  if (data.address) or.push({ address: data.address });
  if (!or.length) return [];
  const query = { $or: or };
  if (excludeId) query._id = { $ne: excludeId };
  const matches = await Member.find(query).select('mobile address name surname');
  return matches.flatMap((m) => {
    const warnings = [];
    if (data.mobile && m.mobile === data.mobile) warnings.push({ field: 'mobile', member: m._id, value: data.mobile });
    if (data.address && m.address === data.address) warnings.push({ field: 'address', member: m._id, value: data.address });
    return warnings;
  });
};

const attachBoothWard = async (data, user) => {
  if (user.role === 'booth') {
    data.booth = user.assignedBooth?._id || user.assignedBooth;
  }
  if (user.role === 'ward_head') {
    data.ward = user.assignedWard?._id || user.assignedWard;
  }
  if (!data.booth && data.partNumber) {
    try {
      const foundBooth = await Booth.findOne({ number: String(data.partNumber).trim() });
      if (foundBooth) {
        data.booth = foundBooth._id;
        if (foundBooth.ward) data.ward = foundBooth.ward;
      }
    } catch (_) { }
  }
  if (data.booth) {
    const booth = await Booth.findById(data.booth).select('ward');
    if (booth && booth.ward) {
      data.ward = booth.ward;
    }
  }
  return data;
};

exports.create = async (req, res, next) => {
  try { requirePermission(req.currentUser, 'canCreateVoters'); } catch (error) { return next(error); }
  try {
    const data = { ...req.body };
    normalizeMemberDates(data);
    data.contactType = data.contactType === 'personal' ? 'personal' : 'voter';
    removeBlankObjectRefs(data);
    assertPersonalContactAllowed(req.currentUser, data);

    if (isPersonalContact(data)) {
      if (!String(data.mobile || '').trim() && !String(data.address || '').trim()) {
        const err = new Error('Personal contact ke liye mobile ya address me se ek zaroori hai.');
        err.status = 400;
        throw err;
      }
    }
    const rawVoterId = String(data.voterId || '').trim();
    if (!rawVoterId) {
      delete data.voterId;
    } else {
      data.voterId = requireValidEpic(rawVoterId);
      const existingWithEpic = await Member.findOne({ voterId: data.voterId });
      if (existingWithEpic) {
        return res.status(409).json({ message: `EPIC नंबर ${data.voterId} पहले से किसी अन्य मतदाता (${existingWithEpic.name}) में दर्ज है।` });
      }
    }

    if (req.file) {
      data.photo = await persistLocalImage(req.file.path, req.currentUser._id, true);
      if (data.photo) data.photoSource = 'manual';
    } else if (data.photo) {
      data.photo = await persistLocalImage(data.photo, req.currentUser._id, false);
      if (data.photo) data.photoSource = 'manual';
    }
    await attachBoothWard(data, req.currentUser);
    if (data.booth) assertBoothAccess(req.currentUser, data.booth);
    if (data.ward) assertWardAccess(req.currentUser, data.ward);
    data.createdBy = req.currentUser._id;
    data.updatedBy = req.currentUser._id;
    data.duplicateWarnings = await duplicateWarnings(data);
    if (data.duplicateWarnings.length) data.verificationStatus = 'duplicate';
    const member = await Member.create(data);
    member.qrCode = await QRCode.toDataURL((process.env.APP_PUBLIC_URL || 'political-booth-crm') + ':/members/' + member._id);
    await member.save();
    await syncMemberFamily(member, req.currentUser._id);
    await writeActivity({ req, action: 'member.created', module: 'members', entityId: member._id, after: member });
    invalidateMemberData();
    res.status(201).json(await Member.findById(member._id).populate(populate));
  } catch (error) {
    next(error);
  }
};

exports.list = async (req, res, next) => {
  try {
    const { q, qMode, party, supportLevel, gender, booth, ward, area, verificationStatus, location, village, gramPanchayat, tehsil, municipality, caste, organizationPost, occupation, contactType, sectionNumber, sectionName, sectionNames, assemblyNumber, assemblyName, partNumber, pinCode, voterSerial, profileCompletionStatus, partyPreference, favorite, letter, rollType, matchStatus, municipalWard } = req.query;
    const limit = Math.min(Number(req.query.limit) || 100, 3000);
    const page = Math.max(Number(req.query.page) || 1, 1);
    const paged = String(req.query.paged || '').toLowerCase() === 'true' || req.query.page !== undefined;
    const filter = applyMemberScope(req.currentUser, {});
    const selectedRoll = String(rollType || "").toLowerCase();
    const hasWardFilter = Boolean(ward || req.query.municipalWard || req.query.municipalWardNumber);
    if (contactType !== "personal") {
      if (selectedRoll === "assembly" && !hasWardFilter) {
        filter.$and = [...(filter.$and || []), {
          $or: [
            { hasAssemblyMembership: true },
            { hasAssemblyMembership: { $exists: false }, assemblyNumber: { $nin: ["", null] } },
          ]
        }];
      } else if (selectedRoll === "municipal" || selectedRoll === "ward") {
        filter.hasMunicipalMembership = true;
      }
      if (matchStatus === "both") {
        filter.hasAssemblyMembership = true;
        filter.hasMunicipalMembership = true;
      } else if (matchStatus === "assembly_only") {
        filter.$and = [...(filter.$and || []), {
          $or: [
            { hasAssemblyMembership: true },
            { hasAssemblyMembership: { $exists: false }, assemblyNumber: { $nin: ["", null] } },
          ]
        }, { hasMunicipalMembership: { $ne: true } }];
      } else if (matchStatus === "municipal_only" || matchStatus === "ward_only") {
        filter.hasMunicipalMembership = true;
        filter.hasAssemblyMembership = { $ne: true };
      }
    }
    if (party) filter.party = party;
    if (supportLevel) filter.supportLevel = supportLevel;
    if (partyPreference) filter.partyPreference = partyPreference;
    if (favorite === 'true') filter.isFavorite = true;
    if (req.query.favoriteRating !== undefined && req.query.favoriteRating !== '') {
      const fr = parseInt(req.query.favoriteRating, 10);
      if (!isNaN(fr) && fr >= 0 && fr <= 3) filter.favoriteRating = fr;
    }
    if (req.query.label) filter.labels = String(req.query.label).trim();
    if (req.query.groupId) filter.groups = req.query.groupId;
    if (req.query.group) {
      if (mongoose.Types.ObjectId.isValid(req.query.group)) {
        filter.groups = req.query.group;
      } else {
        filter.labels = String(req.query.group).trim();
      }
    }
    if (req.query.updatedBy) {
      if (mongoose.Types.ObjectId.isValid(req.query.updatedBy)) {
        filter.updatedBy = new mongoose.Types.ObjectId(req.query.updatedBy);
      }
    }
    if (req.query.createdBy) {
      if (mongoose.Types.ObjectId.isValid(req.query.createdBy)) {
        filter.createdBy = new mongoose.Types.ObjectId(req.query.createdBy);
      }
    }
    const addOrClause = (conditions) => {
      if (!conditions || !conditions.length) return;
      if (filter.$or) {
        filter.$and = [...(filter.$and || []), { $or: filter.$or }, { $or: conditions }];
        delete filter.$or;
      } else if (filter.$and) {
        filter.$and.push({ $or: conditions });
      } else {
        filter.$or = conditions;
      }
    };

    if (ward || req.query.wardNumber || req.query.municipalWard || req.query.municipalWardNumber) {
      const rawWard = String(ward || req.query.wardNumber || req.query.municipalWard || req.query.municipalWardNumber || '').replace(/\D/g, '').trim();
      if (rawWard) {
        const wardRegex = new RegExp(`^(वार्ड|वॉर्ड)\\s*0*${rawWard}$`, 'i');
        const wardConditions = [
          { wardNumber: rawWard },
          { wardNumber: wardRegex },
          { wardNumber: { $in: ['', null, 'NO_WARD'] }, municipalWardNumbers: rawWard },
          { wardNumber: { $in: ['', null, 'NO_WARD'] }, municipalWardNumbers: wardRegex }
        ];
        if (ward && mongoose.Types.ObjectId.isValid(ward)) {
          wardConditions.push({ ward: ward });
        }
        addOrClause(wardConditions);
      }
    }
    if (area) filter.area = area;
    if (village) {
      const vRegex = hindiFlexibleRegex(village);
      addOrClause([
        { village: vRegex },
        { mukhyaGram: vRegex }
      ]);
    }
    const mukhyaGram = req.query.mukhyaGram;
    if (mukhyaGram) {
      const mgRegex = hindiFlexibleRegex(mukhyaGram);
      addOrClause([
        { mukhyaGram: mgRegex },
        { village: mgRegex }
      ]);
    }
    if (pinCode) {
      const normalizedPin = String(pinCode).replace(/\D/g, '');
      if (normalizedPin) filter.pinCode = new RegExp('^' + escapeRegex(normalizedPin) + '$', 'i');
    }
    if (gramPanchayat) {
      const gpRegex = hindiFlexibleRegex(gramPanchayat);
      addOrClause([
        { gramPanchayat: gpRegex },
        { gramPanchayat: { $in: ['', null] }, village: gpRegex }
      ]);
    }
    if (req.query.panchayatSamiti) {
      filter.panchayatSamiti = hindiFlexibleRegex(req.query.panchayatSamiti);
    } else {
      const tehsilParam = tehsil || req.query.samiti || req.query.simiti;
      if (tehsilParam) {
        const tRegex = hindiFlexibleRegex(tehsilParam);
        addOrClause([
          { panchayatSamiti: tRegex },
          { panchayatSamiti: { $in: ['', null] }, tehsil: tRegex }
        ]);
      }
    }
    const samitiWardParam = req.query.panchayatSamitiWard || req.query.samitiWard;
    if (samitiWardParam) filter.panchayatSamitiWard = samitiWardParam;
    if (municipality) filter.municipality = hindiFlexibleRegex(municipality);
    if (caste && caste !== 'all') {
      const cReg = new RegExp(getCasteRegex(caste), 'i');
      filter.$and = [
        ...(filter.$and || []),
        {
          $or: [
            { caste: cReg },
            { subCaste: cReg }
          ]
        }
      ];
    }
    if (req.query.subCaste && req.query.subCaste !== 'all') {
      const scVal = String(req.query.subCaste).trim();
      if (scVal) {
        filter.$and = [
          ...(filter.$and || []),
          { subCaste: new RegExp(`^${escapeRegex(scVal)}$`, 'i') }
        ];
      }
    }
    if (occupation) filter.occupation = searchRegex(occupation);
    if (contactType === 'personal') filter.contactType = 'personal';
    if (contactType === 'voter') filter.contactType = { $ne: 'personal' };
    if (sectionNumber) filter.sectionNumber = new RegExp(`^${String(sectionNumber).replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`, 'i');
    if (sectionNames) {
      try {
        const values = JSON.parse(String(sectionNames));
        if (Array.isArray(values) && values.length) {
          filter.sectionName = { $in: values.map((value) => String(value).trim()).filter(Boolean) };
        }
      } catch (_) { }
    }
    if (sectionName && !filter.sectionName) filter.sectionName = searchRegex(sectionName); if (assemblyNumber) filter.assemblyNumber = assemblyNumber;
    if (assemblyName) filter.assemblyName = searchRegex(assemblyName);
    const rawPartFilter = partNumber || req.query.boothNumber || req.query.part;
    if (rawPartFilter) {
      const parts = String(rawPartFilter)
        .split(',')
        .map((p) => {
          const trimmed = p.trim();
          const digitsOnly = trimmed.replace(/[\u0966-\u096f]/g, (d) => String('०१२३४५६७८९'.indexOf(d))).match(/\d+/);
          return digitsOnly ? String(parseInt(digitsOnly[0], 10)) : trimmed;
        })
        .filter(Boolean);
      if (parts.length > 1) {
        filter.partNumber = { $in: parts };
      } else if (parts.length === 1) {
        filter.partNumber = parts[0];
      }
    }
    if (voterSerial) {
      const serial = String(voterSerial).replace(/[\u0966-\u096f]/g, (digit) => String('\u0966\u0967\u0968\u0969\u096a\u096b\u096c\u096d\u096e\u096f'.indexOf(digit))).replace(/\D/g, '');
      if (serial) filter.voterSerial = new RegExp(`^${escapeRegex(serial)}$`, 'i');
    }
    if (verificationStatus) {
      if (verificationStatus === 'needs_review' || verificationStatus === 'review') {
        filter.$and = [...(filter.$and || []), {
          $or: [
            { verificationStatus: 'needs_review' },
            { verificationStatus: 'duplicate' },
            { ocrNeedsReview: true },
            { 'ocrReviewReasons.0': { $exists: true } },
          ],
        }];
      } else {
        filter.verificationStatus = verificationStatus;
      }
    }
    if (gender) {
      // Support short codes (m/f) and full words (male/female)
      const genderMap = { 'm': 'male', 'f': 'female', 'o': 'other' };
      const normalizedGender = genderMap[String(gender).toLowerCase()] || String(gender).toLowerCase();
      filter.gender = new RegExp(`^${escapeRegex(normalizedGender)}`, 'i');
    }
    if (location) filter.location = searchRegex(location);
    if (profileCompletionStatus) filter.profileCompletionStatus = profileCompletionStatus;
    if (letter) {
      const escapedLetter = escapeRegex(String(letter).trim());
      filter.name = new RegExp(`^${escapedLetter}`, 'i');
    }
    if (req.query.ids) {
      const idsList = String(req.query.ids).split(',').map((id) => id.trim()).filter((id) => mongoose.Types.ObjectId.isValid(id));
      if (idsList.length) {
        filter._id = { $in: idsList.map((id) => new mongoose.Types.ObjectId(id)) };
      }
    }
    if (req.query.hasMobile === 'true') filter.mobile = { $nin: ['', null], $exists: true };
    if (req.query.missingMobile === 'true') filter.$and = [...(filter.$and || []), { $or: [{ mobile: '' }, { mobile: null }, { mobile: { $exists: false } }] }];
    if (req.query.missingHouse === 'true') filter.$and = [...(filter.$and || []), { $or: [{ houseNumber: '' }, { houseNumber: null }, { houseNumber: { $exists: false } }] }];
    if (req.query.religion && req.query.religion !== 'all') {
      const rel = String(req.query.religion).trim().toLowerCase();
      const muslimCasteRegex = /^(मुस्लिम|पठान|कुरैशी|क़ुरैशी|शेख|अंसारी|सिलावट|पिंजारा|सैयद|काजी|खत्री मुस्लिम)$/i;
      const muslimSurnameRegex = /^(खान|खां|अंसारी|कुरैशी|पठान|शेख|काजी|सैयद|अली)$/i;
      const muslimNameRegex = /(मोह|खान|खां|अंसारी|कुरैशी|पठान|शेख|काजी|सैयद|अली|हुसैन|इरफान|अब्दुल|साकिर|शब्बीर|जावेद|रिजवान|फारुक|रफीक|सलीम|शकील|अकील|मुबारक|मुस्ताक|मुश्ताक|इस्माइल|इब्राहिम|साजिद|शाहिद|नसीर|बशीर|इकबाल|अकबर)/i;
      if (rel === 'muslim' || rel === 'मुस्लिम') {
        addOrClause([
          { caste: muslimCasteRegex },
          { surname: muslimSurnameRegex },
          { name: muslimNameRegex }
        ]);
      } else if (rel === 'hindu' || rel === 'हिन्दू' || rel === 'हिंदू') {
        filter.$and = [
          ...(filter.$and || []),
          { caste: { $not: muslimCasteRegex } },
          { surname: { $not: muslimSurnameRegex } },
          { name: { $not: muslimNameRegex } }
        ];
      }
    }
    if (req.query.supplementType) {
      if (req.query.supplementType === 'addition' || req.query.supplementType === 'parivardhan') {
        filter.supplementType = { $in: ['addition', 'parivardhan'] };
      } else if (req.query.supplementType === 'main' || req.query.supplementType === 'mool') {
        filter.supplementType = { $nin: ['addition', 'parivardhan'] };
        filter.isDeleted = { $ne: true };
      } else {
        filter.supplementType = req.query.supplementType;
      }
    }
    if (req.query.supplementDate) {
      filter.supplementDate = req.query.supplementDate;
    }
    if (req.query.supplementNumber) {
      filter.supplementNumber = Number(req.query.supplementNumber);
    }
    if (req.query.isDeleted === 'true') {
      filter.isDeleted = true;
    } else if (req.query.isDeleted === 'false') {
      filter.isDeleted = { $ne: true };
    }
    if (req.query.voteStatus) {
      const vs = String(req.query.voteStatus).trim().toLowerCase();
      if (vs === 'voted') {
        filter.voteStatus = 'voted';
      } else if (vs === 'absent') {
        filter.voteStatus = 'absent';
      } else if (vs === 'pending') {
        filter.$and = [...(filter.$and || []), { $or: [{ voteStatus: 'pending' }, { voteStatus: '' }, { voteStatus: null }, { voteStatus: { $exists: false } }] }];
      }
    }
    if (req.query.subCaste) {
      filter.$and = [...(filter.$and || []), { subCaste: hindiFlexibleRegex(String(req.query.subCaste).trim()) }];
    }
    if (req.query.gotra) {
      filter.$and = [...(filter.$and || []), { gotra: hindiFlexibleRegex(String(req.query.gotra).trim()) }];
    }
    if (req.query.houseNumber) {
      const hn = String(req.query.houseNumber).trim();
      if (hn) {
        filter.$and = [...(filter.$and || []), { houseNumber: new RegExp(`^${escapeRegex(hn)}$`, 'i') }];
      }
    }
    if (req.query.minAge !== undefined || req.query.maxAge !== undefined) {
      const minA = parseInt(req.query.minAge, 10);
      const maxA = parseInt(req.query.maxAge, 10);
      if (Number.isFinite(minA) || Number.isFinite(maxA)) {
        const ageRange = {};
        if (Number.isFinite(minA)) ageRange.$gte = minA;
        if (Number.isFinite(maxA)) ageRange.$lte = maxA;
        filter.age = ageRange;
      }
    }
    if (req.query.houseFilter === 'missing') {
      filter.$and = [...(filter.$and || []), { $or: [{ houseNumber: { $in: ['', null, '0', '00', '000', '-'] } }, { houseNumber: { $exists: false } }] }];
    }
    if (req.query.missingCaste === 'true') {
      filter.$and = [...(filter.$and || []), { $or: [{ caste: { $in: ['', null, '0', '-'] } }, { caste: { $exists: false } }] }];
    }
    if (req.query.missingSubCaste === 'true') {
      filter.$and = [...(filter.$and || []), { $or: [{ subCaste: { $in: ['', null, '0', '-'] } }, { subCaste: { $exists: false } }] }];
    }
    if (req.query.missingGotra === 'true') {
      filter.$and = [...(filter.$and || []), { $or: [{ gotra: { $in: ['', null, '0', '-'] } }, { gotra: { $exists: false } }] }];
    }
    if (req.query.missingVillage === 'true') {
      filter.$and = [...(filter.$and || []), { $or: [{ village: { $in: ['', null, '0', '-'] } }, { village: { $exists: false } }] }];
    }
    if (req.query.missingSection === 'true') {
      filter.$and = [...(filter.$and || []), { $or: [{ sectionName: { $in: ['', null, '0', '-'] } }, { sectionName: { $exists: false } }] }];
    }
    if (req.query.missingAge === 'true') {
      filter.$and = [...(filter.$and || []), { $or: [{ age: null }, { age: 0 }, { age: { $exists: false } }] }];
    }
    const duplicateFilter = String(req.query.duplicateFilter || '').trim().toLowerCase();
    let duplicateSortOverride = null;
    if (['epic', 'mobile', 'name', 'serial'].includes(duplicateFilter)) {
      if (duplicateFilter === 'serial') {
        const dupSerialGroups = await Member.aggregate([
          {
            $match: {
              $and: [
                filter,
                { partNumber: { $exists: true, $nin: ['', null] } },
                { voterSerial: { $exists: true, $nin: ['', null] } },
              ],
            },
          },
          { $group: { _id: { partNumber: '$partNumber', voterSerial: '$voterSerial' }, count: { $sum: 1 } } },
          { $match: { count: { $gt: 1 } } },
          { $sort: { count: -1 } },
          { $limit: 1500 },
        ]);
        if (!dupSerialGroups.length) {
          return res.json(paged ? { items: [], total: 0, page, limit, totalPages: 1 } : []);
        }
        filter.$and = [
          ...(filter.$and || []),
          { $or: dupSerialGroups.map((g) => ({ partNumber: g._id.partNumber, voterSerial: g._id.voterSerial })) },
        ];
        duplicateSortOverride = { partNumber: 1, voterSerial: 1, updatedAt: -1 };
      } else {
        let dupMatch = { ...filter };
        let groupExpr = '$voterId';
        if (duplicateFilter === 'epic') {
          dupMatch = {
            $and: [
              filter,
              { voterId: { $exists: true, $nin: ['', null] } },
              { voterId: { $not: /^(REV-|TMP-|WARD)/i } },
            ],
          };
          groupExpr = '$voterId';
        } else if (duplicateFilter === 'mobile') {
          dupMatch = {
            $and: [
              filter,
              { mobile: { $exists: true, $nin: ['', null, '0', '-'], $regex: /\d{8,}/ } },
            ],
          };
          groupExpr = '$mobile';
        } else if (duplicateFilter === 'name') {
          dupMatch = {
            $and: [
              filter,
              { name: { $exists: true, $nin: ['', null] } },
            ],
          };
          groupExpr = '$name';
        }
        const dupGroups = await Member.aggregate([
          { $match: dupMatch },
          { $group: { _id: groupExpr, count: { $sum: 1 } } },
          { $match: { count: { $gt: 1 } } },
          { $sort: { count: -1 } },
          { $limit: 1500 },
        ]);
        const dupValues = dupGroups.map((g) => g._id).filter(Boolean);
        if (!dupValues.length) {
          return res.json(paged ? { items: [], total: 0, page, limit, totalPages: 1 } : []);
        }
        if (duplicateFilter === 'epic') {
          filter.$and = [...(filter.$and || []), { voterId: { $in: dupValues } }];
          duplicateSortOverride = { voterId: 1, partNumber: 1, voterSerial: 1 };
        } else if (duplicateFilter === 'mobile') {
          filter.$and = [...(filter.$and || []), { mobile: { $in: dupValues } }];
          duplicateSortOverride = { mobile: 1, name: 1 };
        } else if (duplicateFilter === 'name') {
          filter.$and = [...(filter.$and || []), { name: { $in: dupValues } }];
          duplicateSortOverride = { name: 1, guardianName: 1, partNumber: 1 };
        }
      }
    }
    if (booth && req.currentUser.role === 'admin') filter.booth = booth;
    if (q) {
      const cleanMode = qMode ? String(qMode).trim().toLowerCase() : '';
      let conditions = cleanMode
        ? buildFieldSearchConditions(q, cleanMode)
        : buildSearchConditions(q);
      if (cleanMode) {
        const strictConditions = buildStrictFieldSearchConditions(q, cleanMode);
        const strictFilter = {
          ...filter,
          $and: [...(filter.$and || []), ...strictConditions],
        };
        if (await Member.exists(strictFilter)) conditions = strictConditions;
      }
      filter.$and = [...(filter.$and || []), ...conditions];
    }

    const isWardScope = Boolean(
      ward ||
      req.query.municipalWardNumber ||
      req.query.wardNumber ||
      req.query.municipalWard ||
      req.query.ward ||
      selectedRoll === 'municipal' ||
      selectedRoll === 'ward' ||
      req.currentUser?.allowedRollType === 'municipal' ||
      (Array.isArray(req.currentUser?.assignedWards) && req.currentUser.assignedWards.length > 0)
    );
    const hasLocationScope = Boolean(village || partNumber || booth || sectionName || gramPanchayat || isWardScope);
    const sortParam = String(req.query.sortBy || req.query.sort || '').toLowerCase();
    let sortObj = { hasAssemblyMembership: -1, partNumber: 1, voterSerial: 1, name: 1 };
    const hasSpecificWard = Boolean(ward || req.query.wardNumber || req.query.municipalWard || req.query.municipalWardNumber);

    if (sortParam === 'recent') {
      sortObj = { _id: -1 };
    } else if (['name', 'alphabetic', 'alphabetical'].includes(sortParam)) {
      sortObj = { name: 1, surname: 1, houseNumber: 1 };
    } else if (['voterserial', 'serial', 'serialnumber', 'matdatakram', 'kram'].includes(sortParam)) {
      if (hasSpecificWard) {
        sortObj = { wardVoterSerial: 1, voterSerial: 1, name: 1 };
      } else if (gramPanchayat) {
        sortObj = { hasMunicipalMembership: -1, wardNumber: 1, wardVoterSerial: 1, voterSerial: 1, name: 1 };
      } else if (isWardScope) {
        sortObj = { hasMunicipalMembership: -1, wardNumber: 1, wardVoterSerial: 1, voterSerial: 1, name: 1 };
      } else if (hasLocationScope) {
        sortObj = { voterSerial: 1, name: 1 };
      } else {
        sortObj = { village: 1, partNumber: 1, voterSerial: 1, name: 1 };
      }
    } else if (['house', 'housenumber', 'makan'].includes(sortParam)) {
      sortObj = { houseNumber: 1, voterSerial: 1 };
    } else if (sortParam === 'family') {
      sortObj = { partNumber: 1, village: 1, sectionName: 1, houseNumber: 1, voterSerial: 1, name: 1 };
    } else if (hasSpecificWard) {
      sortObj = { wardVoterSerial: 1, voterSerial: 1, name: 1 };
    } else if (gramPanchayat) {
      sortObj = { hasMunicipalMembership: -1, wardNumber: 1, wardVoterSerial: 1, voterSerial: 1, name: 1 };
    } else if (isWardScope) {
      sortObj = { hasMunicipalMembership: -1, wardNumber: 1, wardVoterSerial: 1, voterSerial: 1, name: 1 };
    } else if (hasLocationScope) {
      sortObj = { voterSerial: 1, name: 1 };
    }
    if (duplicateSortOverride) {
      sortObj = duplicateSortOverride;
    }

    const listQuery = (query) => {
      let qBuilder = Member.find(query)
        .select('contactType photo ocrCardImage cardImage wardCardImage isDeleted deletionReason deletionSupplement deletionDate supplementType supplementNumber supplementDate name surname relativeName mobile altMobile dob estimatedDob anniversary voterId voterSerial wardVoterSerial wardSerialMap wardNumber guardianName houseNumber address location area tehsil gramPanchayat village municipality caste subCaste organizationPost organizationLevel influenceLevel occupation workplaceState workplaceCity workplaceVillage spouseName marriageState marriageCity marriageVillage education extraDetails supportLevel partyPreference isFavorite favoriteRating groups labels ward booth updatedAt age gender sectionNumber sectionName assemblyNumber assemblyName partNumber partName postOffice policeStation district pinCode verificationStatus profileCompletionStatus profileCompletedBy profileCompletedAt ocrConfidence houseNumberConfidence locationMatchConfidence locationResolution ocrReviewReasons ocrValidationPassed ocrFieldConfidence ocrValues sourceDocument hasAssemblyMembership hasMunicipalMembership municipalWardNumbers googleMapUrl')
        .populate(populate)
        .sort(sortObj);
      if (hasLocationScope || isWardScope || gramPanchayat || hasSpecificWard) {
        qBuilder = qBuilder.collation({ locale: 'en', numericOrdering: true, strength: 1 });
      }
      return qBuilder;
    };
    const start = paged ? (page - 1) * limit : 0;
    let members;
    let total;
    if (q) {
      const exactValues = qMode ? [] : searchExactCandidates(q);
      const exactFilter = exactValues.length ? { ...filter, searchExact: { $in: exactValues } } : null;
      const [matchingTotal, exactTotal] = await Promise.all([
        Member.countDocuments(filter),
        exactFilter ? Member.countDocuments(exactFilter) : 0,
      ]);
      total = matchingTotal;
      const exactMembers = start < exactTotal
        ? await listQuery(exactFilter).skip(start).limit(limit).lean()
        : [];
      const remaining = Math.max(0, limit - exactMembers.length);
      let generalMembers = [];
      if (remaining) {
        const generalFilter = exactValues.length
          ? {
            ...filter,
            $and: [...(filter.$and || []), { searchExact: { $nin: exactValues } }],
          }
          : filter;
        generalMembers = await listQuery(generalFilter)
          .skip(Math.max(0, start - exactTotal))
          .limit(remaining)
          .lean();
      }
      members = [...exactMembers, ...generalMembers];
    } else {
      members = await listQuery(filter).skip(start).limit(limit).lean();
      if (paged) total = await Member.countDocuments(filter);
    }
    const membershipRows = members.length
      ? await ElectoralMembership.find({ member: { $in: members.map((member) => member._id) } })
        .populate("electoralList", "type name year municipality wardNumber assemblyNumber assemblyName partNumber status")
        .lean()
      : [];
    const membershipsByMember = new Map();
    for (const membership of membershipRows) {
      const key = String(membership.member);
      if (!membershipsByMember.has(key)) membershipsByMember.set(key, []);
      membershipsByMember.get(key).push(membership);
    }
    const items = members.map((member) => ({
      ...maskMemberMobile(member, req.currentUser),
      electoralMemberships: membershipsByMember.get(String(member._id)) || [],
    }));
    if (!paged) return res.json(items);
    res.json({
      items,
      total,
      page,
      limit,
      pages: Math.max(Math.ceil(total / limit), 1),
    });
  } catch (error) {
    next(error);
  }
};

const optionDefinitions = {
  assembly: {
    group: { number: '$assemblyNumber', name: '$assemblyName' },
    match: { $or: [{ assemblyNumber: { $nin: ['', null] } }, { assemblyName: { $nin: ['', null] } }] },
    option: (id, count) => ({
      value: id.number || id.name,
      label: [id.number, id.name].filter(Boolean).join(' - '),
      count,
      filters: {
        ...(id.number ? { assemblyNumber: id.number } : {}),
        ...(id.name ? { assemblyName: id.name } : {}),
      },
    }),
  },
  section: {
    group: '$sectionName',
    match: { sectionName: { $nin: ['', null] } },
    option: (id, count) => ({
      value: id,
      label: id,
      count,
      filters: { sectionName: id },
    }),
  },
  sectionName: {
    group: '$sectionName',
    match: { sectionName: { $nin: ['', null] } },
    option: (id, count) => ({
      value: id,
      label: id,
      count,
      filters: { sectionName: id },
    }),
  },
  partVillage: {
    group: { village: { $ifNull: ['$village', '$mukhyaGram'] }, partNumber: '$partNumber' },
    match: {
      $or: [
        { village: { $nin: ['', null] } },
        { mukhyaGram: { $nin: ['', null] } },
        { partNumber: { $nin: ['', null] } },
      ],
    },
    option: (id, count) => {
      let vLabel = id.village && id.village !== 'गाँव उपलब्ध नहीं' ? id.village : '';
      if (id.partNumber) {
        const canVil = getCanonicalVillageForBooth(id.partNumber);
        if (canVil) {
          vLabel = canVil;
        }
      }
      const pLabel = id.partNumber ? `भाग ${id.partNumber}` : (vLabel ? 'वार्ड केवल' : '');
      const labelText = [vLabel, pLabel].filter(Boolean).join(' • ') || vLabel || pLabel || 'भाग / गाँव';
      return {
        value: [vLabel || id.village, id.partNumber].filter(Boolean).join('|'),
        label: labelText,
        count,
        filters: {
          ...(vLabel || id.village ? { village: vLabel || id.village } : {}),
          ...(id.partNumber ? { partNumber: id.partNumber } : {}),
        },
      };
    },
  },
  mukhyaGram: {
    field: 'mukhyaGram',
    group: '$mukhyaGram',
    match: { mukhyaGram: { $nin: ['', null] } },
    option: (id, count) => ({
      value: String(id),
      label: String(id),
      count,
      filters: { mukhyaGram: String(id) },
    }),
  },
  booth: {
    group: '$partNumber',
    match: { partNumber: { $nin: ['', null] } },
    option: (id, count) => ({
      value: String(id),
      label: getCanonicalLabelForBooth(id) || `भाग ${id}`,
      count,
      filters: { partNumber: String(id) },
    }),
  },
  part: {
    group: '$partNumber',
    match: { partNumber: { $nin: ['', null] } },
    option: (id, count) => ({
      value: String(id),
      label: getCanonicalLabelForBooth(id) || `भाग ${id}`,
      count,
      filters: { partNumber: String(id) },
    }),
  },
  partName: { field: 'partName' },
  village: { field: 'village' },
  pinCode: { field: 'pinCode' },
  gramPanchayat: { field: 'gramPanchayat' },
  tehsil: { field: 'tehsil' },
  municipality: { field: 'municipality' },
  partNumber: {
    group: '$partNumber',
    match: { partNumber: { $nin: ['', null] } },
    option: (id, count) => ({
      value: String(id),
      label: getCanonicalLabelForBooth(id) || `भाग ${id}`,
      count,
      filters: { partNumber: String(id) },
    }),
  },
  caste: { field: 'caste' },
  occupation: { field: 'occupation' },
  organizationPost: { field: 'organizationPost' },
  wardNumber: {
    field: 'wardNumber',
    group: '$wardNumber',
    match: { wardNumber: { $nin: ['', null] } },
    option: (id, count) => ({
      value: String(id),
      label: `वार्ड ${id}`,
      count,
      filters: { wardNumber: String(id) },
    }),
  },
  ward: {
    field: 'wardNumber',
    group: '$wardNumber',
    match: { wardNumber: { $nin: ['', null] } },
    option: (id, count) => ({
      value: String(id),
      label: `वार्ड ${id}`,
      count,
      filters: { wardNumber: String(id) },
    }),
  },
};

function addOptionFilter(filter, key, value) {
  if (!value) return;
  if (['assemblyNumber', 'partNumber', 'sectionNumber', 'pinCode', 'supportLevel', 'verificationStatus', 'gender', 'booth', 'area', 'wardNumber', 'ward'].includes(key)) {
    filter.$and = [...(filter.$and || []), { [key]: value }];
  } else if (['assemblyName', 'sectionName', 'partName', 'village', 'mukhyaGram', 'gramPanchayat', 'tehsil', 'municipality', 'caste', 'occupation', 'organizationPost'].includes(key)) {
    filter.$and = [...(filter.$and || []), {
      [key]: new RegExp(String(value).replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'i'),
    }];
  }
}

const locationFields = [
  'assemblyNumber',
  'assemblyName',
  'gramPanchayat',
  'village',
  'partNumber',
  'partName',
  'tehsil',
  'municipality',
  'sectionNumber',
  'sectionName',
  'location',
  'municipalWardNumbers',
];

const cleanText = (value) => String(value ?? '').trim();
const escapeRegExp = (value) => String(value).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

const exactLocationFilter = (source = {}) => {
  const filter = {};
  for (const field of ['assemblyNumber', 'assemblyName', 'gramPanchayat', 'village', 'partNumber', 'partName', 'sectionNumber', 'sectionName', 'municipalWardNumbers']) {
    if (Object.prototype.hasOwnProperty.call(source, field) && source[field] !== undefined && source[field] !== null) {
      const val = cleanText(source[field]);
      if (val) filter[field] = val;
    }
  }
  return filter;
};

const cleanLocationUpdates = (updates = {}) => {
  const cleaned = {};
  for (const field of locationFields) {
    if (Object.prototype.hasOwnProperty.call(updates, field) && updates[field] !== undefined && updates[field] !== null) {
      if (field === 'municipalWardNumbers') {
        const val = cleanText(updates[field]);
        if (val) cleaned.municipalWardNumbers = [val];
      } else {
        const val = cleanText(updates[field]);
        if (val) cleaned[field] = val;
      }
    }
  }
  return cleaned;
};

const locationSearchFields = ['assemblyNumber', 'assemblyName', 'gramPanchayat', 'village', 'partNumber', 'tehsil', 'municipality', 'sectionNumber', 'sectionName', 'location', 'address'];

const locationVariantsFor = (token) => {
  const lower = cleanText(token).toLowerCase();
  const variants = new Set([cleanText(token)]);
  if (['bheeta', 'bhita', 'beeta', 'hier'].includes(lower) || /भीट|हीर|हियर/.test(token)) {
    ['bheeta', 'bhita', 'beeta', 'भीटा', 'भीट', 'hier', 'हीर', 'हियर'].forEach((value) => variants.add(value));
  }
  if (['shara', 'sahara', 'sahada', 'sahra'].includes(lower) || /सहाड़|सहारा|सहरा/.test(token)) {
    ['shara', 'sahara', 'sahada', 'sahra', 'सहाड़ा', 'सहारा', 'सहरा'].forEach((value) => variants.add(value));
  }
  return [...variants].filter(Boolean);
};

const regexesForLocationValue = (value) => [...new Set(locationVariantsFor(value))]
  .map((variant) => new RegExp(escapeRegExp(variant), 'i'));

const addSmartLocationSearch = (filter, query) => {
  const tokens = cleanText(query).split(/\s+/).filter((token) => token.length >= 2).slice(0, 6);
  if (!tokens.length) return;
  const regexes = [...new Set(tokens.flatMap(locationVariantsFor))]
    .map((variant) => new RegExp(escapeRegExp(variant), 'i'));
  filter.$and = [
    ...(filter.$and || []),
    { $or: locationSearchFields.flatMap((field) => regexes.map((regex) => ({ [field]: regex }))) },
  ];
};
exports.locationGroups = async (req, res, next) => {
  try {
    const { rollType, contactType, matchStatus, municipalWard } = req.query;
    const filter = applyMemberScope(req.currentUser, {});
    const selectedRoll = String(rollType || "").toLowerCase();
    if (contactType !== "personal") {
      if (selectedRoll === "assembly") {
        filter.$and = [...(filter.$and || []), {
          $or: [
            { hasAssemblyMembership: true },
            { hasAssemblyMembership: { $exists: false }, assemblyNumber: { $nin: ["", null] } },
          ]
        }];
      } else if (selectedRoll === "municipal") {
        filter.hasMunicipalMembership = true;
      }
      if (matchStatus === "both") {
        filter.hasAssemblyMembership = true;
        filter.hasMunicipalMembership = true;
      } else if (matchStatus === "assembly_only") {
        filter.$and = [...(filter.$and || []), {
          $or: [
            { hasAssemblyMembership: true },
            { hasAssemblyMembership: { $exists: false }, assemblyNumber: { $nin: ["", null] } },
          ]
        }, { hasMunicipalMembership: { $ne: true } }];
      } else if (matchStatus === "municipal_only") {
        filter.hasMunicipalMembership = true;
        filter.hasAssemblyMembership = { $ne: true };
      }
      if (municipalWard) filter.municipalWardNumbers = String(municipalWard).trim();
    }
    for (const key of ['assemblyNumber', 'assemblyName', 'gramPanchayat', 'village', 'partNumber', 'sectionNumber', 'sectionName']) {
      addOptionFilter(filter, key, req.query[key]);
    }
    const q = cleanText(req.query.q).toLocaleLowerCase('hi-IN');
    const rows = await Member.aggregate([
      { $match: filter },
      {
        $group: {
          _id: {
            assemblyNumber: { $ifNull: ['$assemblyNumber', ''] },
            assemblyName: { $ifNull: ['$assemblyName', ''] },
            gramPanchayat: { $ifNull: ['$gramPanchayat', ''] },
            village: { $ifNull: ['$village', ''] },
            partNumber: { $ifNull: ['$partNumber', ''] },
            sectionNumber: { $ifNull: ['$sectionNumber', ''] },
            sectionName: { $ifNull: ['$sectionName', ''] },
          },
          count: { $sum: 1 },
          sampleNames: { $push: '$name' },
        },
      },
      { $sort: { count: -1 } },
      { $limit: Math.min(Number(req.query.limit) || 200, 500) },
    ]);
    const items = rows.map((row) => {
      const key = row._id || {};
      const label = [
        key.assemblyNumber || key.assemblyName ? `विधानसभा ${[key.assemblyNumber, key.assemblyName].filter(Boolean).join(' - ')}` : '',
        key.gramPanchayat ? `पंचायत ${key.gramPanchayat}` : '',
        key.village ? `गाँव ${key.village}` : '',
        key.partNumber ? `भाग ${key.partNumber}` : '',
        key.sectionNumber || key.sectionName
          ? `अनुभाग ${[key.sectionNumber, key.sectionName].filter(Boolean).join(' - ')}`
          : '',
      ].filter(Boolean).join(' • ') || 'Location खाली';
      return {
        key,
        label,
        count: row.count,
        sampleNames: (row.sampleNames || []).filter(Boolean).slice(0, 3),
      };
    }).filter((item) => !q || item.label.toLocaleLowerCase('hi-IN').includes(q));
    res.json({ items });
  } catch (error) {
    next(error);
  }
};

exports.bulkLocationCorrection = async (req, res, next) => {
  try {
    const rawSource = req.body?.source || {};
    const source = exactLocationFilter(rawSource);
    const smartQuery = cleanText(rawSource.smartQuery || rawSource.q);
    const updates = cleanLocationUpdates(req.body?.updates || {});
    const dryRun = req.body?.dryRun !== false;
    // The bulk anubhag editor deliberately works from an explicit, checked
    // voter list. That is an equally narrow source as a location filter.
    const hasExplicitMemberSelection = Array.isArray(req.body?.memberIds) &&
      req.body.memberIds.some((id) => cleanText(id));
    if (req.body?.mergeMatchingOnly === true) {
      if (!source.sectionName || !updates.sectionName) {
        return res.status(400).json({ message: 'Merge के लिए source और target अनुभाग नाम जरूरी हैं।' });
      }
      if (!matchingLocationNames(source.sectionName, updates.sectionName)) {
        return res.status(400).json({ message: 'केवल मिलते-जुलते अनुभाग नाम merge किए जा सकते हैं।' });
      }
    }
    const sourceKeyCount = Object.values(source).filter((value) => value !== '').length;
    const safeVillageSource = Boolean(source.village && sourceKeyCount >= 1);
    const safeSectionSource = Boolean((source.sectionName || source.sectionNumber) && sourceKeyCount >= 1);
    const safePartSource = Boolean((source.partNumber || source.partName) && sourceKeyCount >= 1);
    const safeWardSource = Boolean(source.municipalWardNumbers && sourceKeyCount >= 1);
    if (!hasExplicitMemberSelection && !smartQuery && !safeVillageSource && !safeSectionSource && !safePartSource && !safeWardSource && sourceKeyCount < 2) {
      return res.status(400).json({
        message: 'Source में कम से कम एक गाँव, अनुभाग, भाग या फ़िल्टर वैल्यू ज़रूर दें।',
      });
    }
    if (!dryRun && !Object.keys(updates).length) {
      return res.status(400).json({ message: 'Correct location values required.' });
    }
    const looksLikeOcrGarbage = source.village && !/[\u0900-\u097F]/.test(source.village);
    const baseSource = looksLikeOcrGarbage
      ? Object.fromEntries(Object.entries(source).filter(([key]) => key !== 'village'))
      : source;
    const filter = applyMemberScope(req.currentUser, baseSource);
    if (Array.isArray(req.body?.memberIds) && req.body.memberIds.length) {
      filter._id = { $in: req.body.memberIds };
    }
    addSmartLocationSearch(filter, smartQuery);
    if (looksLikeOcrGarbage) {
      const regexes = regexesForLocationValue(source.village);
      filter.$or = [
        ...regexes.map((regex) => ({ village: regex })),
        ...regexes.map((regex) => ({ location: regex })),
        ...regexes.map((regex) => ({ address: regex })),
        ...regexes.map((regex) => ({ sectionName: regex })),
      ];
    }
    const count = await Member.countDocuments(filter);
    const sample = await Member.find(filter)
      .select('name voterId guardianName houseNumber assemblyNumber assemblyName gramPanchayat village partNumber sectionNumber sectionName location address')
      .limit(20)
      .lean();
    if (dryRun) {
      return res.json({ dryRun: true, matched: count, source: smartQuery ? { ...source, smartQuery } : source, updates, sample });
    }
    if (count > 5000) {
      return res.status(400).json({ message: 'एक बार में 5000 से ज्यादा voters update नहीं होंगे। Filter छोटा करें।', matched: count });
    }
    const members = await Member.find(filter);
    let updated = 0;
    let changedFields = 0;
    for (const member of members) {
      let changed = false;
      const oldSectionName = cleanText(member.sectionName);
      for (const [field, value] of Object.entries(updates)) {
        if (field === 'municipalWardNumbers') {
          const newWards = Array.isArray(value) ? value : [cleanText(value)];
          member.municipalWardNumbers = newWards.filter(Boolean);
          changed = true;
          changedFields += 1;
        } else {
          if (cleanText(member[field]) === cleanText(value)) continue;
          member[field] = value;
          changed = true;
          changedFields += 1;
        }
      }
      if (!changed) continue;
      if (updates.sectionName && oldSectionName) {
        const escaped = new RegExp(escapeRegExp(oldSectionName), 'gi');
        if (cleanText(member.location)) {
          member.location = String(member.location).replace(escaped, updates.sectionName);
        }
        if (cleanText(member.address)) {
          member.address = String(member.address).replace(escaped, updates.sectionName);
        }
      }
      member.updatedBy = req.currentUser._id;
      await member.save();
      await syncMemberFamily(member, req.currentUser._id);
      updated += 1;
    }
    await writeActivity({
      req,
      action: 'members.location_corrected',
      module: 'members',
      after: { matched: count, updated, changedFields, source: smartQuery ? { ...source, smartQuery } : source, updates },
    });
    invalidateMemberData();
    res.json({
      dryRun: false,
      matched: count,
      updated,
      changedFields,
      noChange: count > 0 && updated === 0,
      source: smartQuery ? { ...source, smartQuery } : source,
      updates,
    });
  } catch (error) {
    next(error);
  }
};

exports.filterOptions = async (req, res, next) => {
  try {
    const {
      rollType, contactType, matchStatus, municipalWard, favorite, favoriteRating,
      partyPreference, profileCompletionStatus, groupId: selectedGroupId, letter, voterSerial,
    } = req.query;
    let field = req.query.field;
    if (field === 'gav' || field === 'gaon' || field === 'gaw') field = 'village';
    if (field === 'part' || field === 'boothNumber') field = 'booth';
    if (field === 'section') field = 'sectionName';

    const filter = applyMemberScope(req.currentUser, {});
    if (filter.$or) {
      filter.$and = [...(filter.$and || []), { $or: filter.$or }];
      delete filter.$or;
    }
    const selectedRoll = String(rollType || "").toLowerCase();
    if (contactType === 'personal') {
      filter.$and = [...(filter.$and || []), { contactType: 'personal' }];
    } else if (contactType === 'voter') {
      filter.$and = [...(filter.$and || []), { contactType: { $ne: 'personal' } }];
    }
    if (contactType !== "personal") {
      if (selectedRoll === "assembly") {
        filter.$and = [...(filter.$and || []), {
          $or: [
            { hasAssemblyMembership: true },
            { hasAssemblyMembership: { $exists: false }, assemblyNumber: { $nin: ["", null] } },
          ]
        }];
      } else if (selectedRoll === "municipal" || selectedRoll === "ward") {
        filter.hasMunicipalMembership = true;
      }
      if (matchStatus === "both") {
        filter.hasAssemblyMembership = true;
        filter.hasMunicipalMembership = true;
      } else if (matchStatus === "assembly_only") {
        filter.$and = [...(filter.$and || []), {
          $or: [
            { hasAssemblyMembership: true },
            { hasAssemblyMembership: { $exists: false }, assemblyNumber: { $nin: ["", null] } },
          ]
        }, { hasMunicipalMembership: { $ne: true } }];
      } else if (matchStatus === "municipal_only" || matchStatus === "ward_only") {
        filter.hasMunicipalMembership = true;
        filter.hasAssemblyMembership = { $ne: true };
      }
    }
    // 1. Part Number (support single or comma-separated)
    const partVal = req.query.partNumber || req.query.part || req.query.boothNumber;
    if (partVal) {
      const parts = String(partVal).split(',').map((p) => p.trim()).filter(Boolean);
      if (parts.length > 1) {
        filter.$and = [...(filter.$and || []), { partNumber: { $in: parts } }];
      } else if (parts.length === 1) {
        filter.$and = [...(filter.$and || []), { partNumber: parts[0] }];
      }
    }

    // 2. Samiti / Tehsil
    if (req.query.panchayatSamiti) {
      filter.$and = [...(filter.$and || []), { panchayatSamiti: hindiFlexibleRegex(req.query.panchayatSamiti) }];
    } else {
      const tehsilParam = req.query.tehsil || req.query.samiti || req.query.simiti;
      if (tehsilParam) {
        const tRegex = hindiFlexibleRegex(tehsilParam);
        filter.$and = [...(filter.$and || []), {
          $or: [
            { panchayatSamiti: tRegex },
            { panchayatSamiti: { $in: ['', null] }, tehsil: tRegex }
          ]
        }];
      }
    }

    // 3. Gram Panchayat
    const gpParam = req.query.gramPanchayat || req.query.panchayat;
    if (gpParam) {
      filter.$and = [...(filter.$and || []), {
        $or: [
          { gramPanchayat: hindiFlexibleRegex(gpParam) },
          { gramPanchayat: { $in: ['', null] }, village: hindiFlexibleRegex(gpParam) }
        ]
      }];
    }

    // 3.5. Panchayat Samiti Ward
    const samitiWardParam = req.query.panchayatSamitiWard || req.query.samitiWard;
    if (samitiWardParam) {
      filter.$and = [...(filter.$and || []), { panchayatSamitiWard: samitiWardParam }];
    }

    // 4. Village
    const vilParam = req.query.village || req.query.gaon || req.query.gav;
    if (vilParam) {
      const vRegex = hindiFlexibleRegex(vilParam);
      filter.$and = [...(filter.$and || []), {
        $or: [
          { village: vRegex },
          { mukhyaGram: vRegex }
        ]
      }];
    }

    // 5. Ward Number
    const wardParam = municipalWard || req.query.ward || req.query.wardNumber || req.query.municipalWardNumber;
    if (wardParam) {
      const rawWard = String(wardParam).replace(/\D/g, '').trim();
      if (rawWard) {
        const wardRegex = new RegExp(`^(वॉर्ड|वार्ड)\\s*0*${rawWard}$`, 'i');
        filter.$and = [...(filter.$and || []), {
          $or: [
            { wardNumber: rawWard }, { wardNumber: wardRegex },
            { municipalWardNumbers: rawWard }, { municipalWardNumbers: wardRegex },
          ],
        }];
      }
    }

    for (const key of [
      'assemblyNumber', 'assemblyName', 'sectionNumber', 'sectionName',
      'municipality', 'caste', 'mukhyaGram',
      'occupation', 'organizationPost', 'supportLevel', 'verificationStatus', 'gender',
      'pinCode', 'area',
    ]) {
      const value = key === 'area' && mongoose.Types.ObjectId.isValid(req.query[key])
        ? new mongoose.Types.ObjectId(req.query[key])
        : req.query[key];
      addOptionFilter(filter, key, value);
    }
    if (partyPreference) filter.$and = [...(filter.$and || []), { partyPreference }];
    if (profileCompletionStatus) filter.$and = [...(filter.$and || []), { profileCompletionStatus }];
    if (favorite === 'true') filter.$and = [...(filter.$and || []), { isFavorite: true }];
    if (favoriteRating !== undefined && favoriteRating !== '') {
      const rating = Number(favoriteRating);
      if (Number.isInteger(rating) && rating >= 0 && rating <= 3) {
        filter.$and = [...(filter.$and || []), { favoriteRating: rating }];
      }
    }
    if (selectedGroupId) {
      const group = mongoose.Types.ObjectId.isValid(selectedGroupId)
        ? new mongoose.Types.ObjectId(selectedGroupId)
        : selectedGroupId;
      filter.$and = [...(filter.$and || []), { groups: group }];
    }
    if (letter) filter.$and = [...(filter.$and || []), { name: new RegExp(`^${escapeRegex(String(letter).trim())}`, 'i') }];
    if (voterSerial) filter.$and = [...(filter.$and || []), { voterSerial: new RegExp(`^${escapeRegex(String(voterSerial).trim())}$`, 'i') }];
    if (req.query.missingMobile === 'true') filter.$and = [...(filter.$and || []), { $or: [{ mobile: '' }, { mobile: null }, { mobile: { $exists: false } }] }];
    if (req.query.missingHouse === 'true') filter.$and = [...(filter.$and || []), { $or: [{ houseNumber: '' }, { houseNumber: null }, { houseNumber: { $exists: false } }] }];

    const search = String(req.query.q || '').trim();
    const normalizedSearch = search.toLocaleLowerCase('hi-IN');

    // If no specific field requested, build options for all major location filter categories
    if (!field) {
      const keysToFetch = ['village', 'booth', 'sectionName', 'assembly', 'gramPanchayat', 'caste', 'occupation'];
      const result = {};
      let allItems = [];
      for (const k of keysToFetch) {
        const def = optionDefinitions[k];
        if (!def) continue;
        const gId = def.group || `$${def.field}`;
        const nonE = def.match || { [def.field]: { $nin: ['', null] } };
        const rows = await Member.aggregate([
          { $match: { $and: [filter, nonE] } },
          { $group: { _id: gId, count: { $sum: 1 } } },
          { $sort: { count: -1, _id: 1 } },
          { $limit: 200 },
        ]);
        const opts = rows.map((row) => def.option
          ? def.option(row._id || {}, row.count)
          : ({ value: String(row._id), label: String(row._id), count: row.count, filters: { [def.field]: String(row._id) } }))
          .filter((item) => item.value && (!normalizedSearch || item.label.toLocaleLowerCase('hi-IN').includes(normalizedSearch)));
        result[k] = opts;
        allItems = allItems.concat(opts);
      }
      result.items = allItems;
      // The bulk section editor still consumes these legacy keys.
      const [samitis, panchayats, villages, parts, sections, castes] = await Promise.all([
        Member.distinct('tehsil', { $and: [filter, { tehsil: { $nin: ['', null] } }] }),
        Member.distinct('gramPanchayat', { $and: [filter, { gramPanchayat: { $nin: ['', null] } }] }),
        Member.distinct('village', { $and: [filter, { village: { $nin: ['', null] } }] }),
        Member.distinct('partNumber', { $and: [filter, { partNumber: { $nin: ['', null] } }] }),
        Member.distinct('sectionName', { $and: [filter, { sectionName: { $nin: ['', null] } }] }),
        Member.distinct('caste', { $and: [filter, { caste: { $nin: ['', null] } }] }),
      ]);
      result.samitis = samitis.filter(Boolean).sort();
      result.panchayats = panchayats.filter(Boolean).sort();
      result.villages = villages.filter(Boolean).sort();
      result.parts = parts.filter(Boolean).sort((a, b) => (Number(a) || 0) - (Number(b) || 0));
      result.partNumbers = result.parts;
      result.sectionNames = sections.filter(Boolean).sort();
      result.castes = castes.filter(Boolean).sort();
      return res.json(result);
    }

    if (field === 'caste') {
      const casteRows = await Member.aggregate([
        { $match: { $and: [filter, { caste: { $nin: ['', null, '0', '-'] } }] } },
        { $group: { _id: '$caste', count: { $sum: 1 } } },
        { $sort: { count: -1 } },
        { $limit: 5000 }
      ]);

      const mainCasteMap = new Map();
      for (const row of casteRows) {
        const rawCaste = String(row._id || '').trim();
        const normCaste = normalizeCasteName(rawCaste);
        if (!normCaste || normCaste === '0' || normCaste === '-') continue;
        if (mainCasteMap.has(normCaste)) {
          mainCasteMap.get(normCaste).count += row.count;
        } else {
          mainCasteMap.set(normCaste, {
            value: normCaste,
            label: normCaste,
            count: row.count,
            filters: { caste: normCaste }
          });
        }
      }

      const allCasteOptions = Array.from(mainCasteMap.values())
        .filter((item) => !normalizedSearch || item.label.toLocaleLowerCase('hi-IN').includes(normalizedSearch));

      const items = allCasteOptions
        .sort((a, b) => {
          if (!normalizedSearch) return compareLabels(a, b);
          const aStarts = a.label.toLocaleLowerCase('hi-IN').startsWith(normalizedSearch);
          const bStarts = b.label.toLocaleLowerCase('hi-IN').startsWith(normalizedSearch);
          if (aStarts !== bStarts) return aStarts ? -1 : 1;
          return compareLabels(a, b);
        })
        .slice(0, Math.min(Math.max(Number(req.query.limit) || 100, 1), 500));

      return res.json({ items, caste: items });
    }

    if (field === 'subCaste' || field === 'upjati') {
      const casteParam = String(req.query.caste || '').trim();
      const subMatch = { $and: [filter, { subCaste: { $nin: ['', null, '0', '-'] } }] };
      if (casteParam && casteParam !== 'all') {
        subMatch.$and.push({ caste: new RegExp(getCasteRegex(casteParam), 'i') });
      }
      const subRows = await Member.aggregate([
        { $match: subMatch },
        { $group: { _id: '$subCaste', count: { $sum: 1 } } },
        { $sort: { count: -1 } },
        { $limit: 1000 }
      ]);
      const items = subRows
        .map((r) => String(r._id || '').trim())
        .filter((val, idx, arr) => val && val !== '0' && val !== '-' && val !== 'सामान्य' && arr.indexOf(val) === idx)
        .map((val, idx) => ({
          value: val,
          label: val,
          count: subRows.find((r) => String(r._id || '').trim() === val)?.count || 0,
          filters: casteParam ? { caste: casteParam, subCaste: val } : { subCaste: val },
        }))
        .filter((item) => !normalizedSearch || item.label.toLocaleLowerCase('hi-IN').includes(normalizedSearch))
        .slice(0, Math.min(Math.max(Number(req.query.limit) || 160, 1), 500));
      return res.json({ items, subCaste: items });
    }

    const definition = optionDefinitions[field];
    if (!definition) return res.status(400).json({ message: 'Invalid filter field' });

    const groupId = definition.group || `$${definition.field}`;
    const nonEmpty = definition.match || { [definition.field]: { $nin: ['', null] } };
    const rows = await Member.aggregate([
      { $match: { $and: [filter, nonEmpty] } },
      { $group: { _id: groupId, count: { $sum: 1 } } },
      { $sort: { count: -1, _id: 1 } },
      { $limit: 5000 },
    ]);
    const rawItems = rows.map((row) => definition.option
      ? definition.option(row._id || {}, row.count)
      : ({ value: String(row._id), label: String(row._id), count: row.count, filters: { [definition.field]: String(row._id) } }))
      .filter((item) => item.value && (!normalizedSearch || item.label.toLocaleLowerCase('hi-IN').includes(normalizedSearch)));

    const consolidatedMap = new Map();
    for (const item of rawItems) {
      const itemKey = field === 'caste' ? normalizeCasteName(item.value) : item.value;
      if (consolidatedMap.has(itemKey)) {
        const existing = consolidatedMap.get(itemKey);
        existing.count += item.count;
      } else {
        consolidatedMap.set(itemKey, {
          ...item,
          value: itemKey,
          label: itemKey,
          filters: field === 'caste' ? { caste: itemKey } : item.filters
        });
      }
    }
    const items = Array.from(consolidatedMap.values())
      .sort((a, b) => {
        if (!normalizedSearch) return compareLabels(a, b);
        const aStarts = a.label.toLocaleLowerCase('hi-IN').startsWith(normalizedSearch);
        const bStarts = b.label.toLocaleLowerCase('hi-IN').startsWith(normalizedSearch);
        if (aStarts !== bStarts) return aStarts ? -1 : 1;
        return compareLabels(a, b);
      })
      .slice(0, Math.min(Math.max(Number(req.query.limit) || 100, 1), 500));
    res.json({ items, [field]: items });
  } catch (error) { next(error); }
};
exports.suggestions = async (req, res, next) => {
  try {
    const scope = applyMemberScope(req.currentUser, {});
    const { q = '' } = req.query;
    const matcher = q ? new RegExp(q, 'i') : /.*/;
    const [sections, locations, assemblies] = await Promise.all([
      Member.distinct('sectionName', { ...scope, sectionName: matcher }),
      Member.distinct('location', { ...scope, location: matcher }),
      Member.distinct('assemblyName', { ...scope, assemblyName: matcher }),
    ]);
    res.json({
      sections: sections.filter(Boolean).slice(0, 30),
      locations: locations.filter(Boolean).slice(0, 30),
      assemblies: assemblies.filter(Boolean).slice(0, 30),
    });
  } catch (error) {
    next(error);
  }
};

exports.locationReviews = async (req, res, next) => {
  try {
    const status = String(req.query.status || 'pending');
    const statusFilter = status === 'all'
      ? { $in: ['suggested', 'unmatched', 'rejected'] }
      : status === 'rejected' ? 'rejected' : { $in: ['suggested', 'unmatched'] };
    const filter = { 'locationResolution.status': statusFilter };
    const q = String(req.query.q || '').trim();
    if (q) {
      const regex = searchRegex(q);
      filter.$or = [
        { name: regex }, { voterId: regex }, { village: regex }, { gramPanchayat: regex }, { pinCode: regex },
        { 'locationResolution.raw.village': regex }, { 'locationResolution.raw.pinCode': regex },
        { 'locationResolution.suggested.village': regex }, { 'locationResolution.suggested.pinCode': regex },
      ];
    }
    const items = await Member.find(filter)
      .select('name voterId guardianName houseNumber photo tehsil gramPanchayat village pinCode locationMatchConfidence locationResolution verificationStatus')
      .sort({ locationMatchConfidence: 1, updatedAt: -1 })
      .limit(Math.min(Number(req.query.limit) || 200, 500))
      .lean();
    res.json(items);
  } catch (error) { next(error); }
};

exports.resolveLocationReview = async (req, res, next) => {
  try {
    const member = await Member.findById(req.params.id);
    if (!member) return res.status(404).json({ message: 'Voter not found.' });
    const decision = String(req.body.decision || '').toLowerCase();
    const resolution = member.locationResolution?.toObject?.() || member.locationResolution || {};
    if (decision === 'reject') {
      member.locationResolution = {
        ...resolution,
        status: 'rejected',
        reviewNote: String(req.body.note || '').trim(),
        verifiedBy: req.currentUser._id,
        verifiedAt: new Date(),
      };
    } else if (decision === 'verify') {
      const suggested = resolution.suggested || {};
      const verified = {
        tehsil: String(req.body.tehsil ?? suggested.tehsil ?? member.tehsil ?? '').trim(),
        gramPanchayat: String(req.body.gramPanchayat ?? suggested.gramPanchayat ?? member.gramPanchayat ?? '').trim(),
        village: String(req.body.village ?? suggested.village ?? member.village ?? '').trim(),
        pinCode: String(req.body.pinCode ?? suggested.pinCode ?? member.pinCode ?? '').trim(),
      };
      if (!verified.village && !verified.gramPanchayat) {
        return res.status(400).json({ message: 'Village or gram panchayat is required for verification.' });
      }
      Object.assign(member, verified);
      member.locationResolution = {
        ...resolution,
        verified,
        status: 'verified',
        reviewNote: String(req.body.note || '').trim(),
        verifiedBy: req.currentUser._id,
        verifiedAt: new Date(),
      };
    } else {
      return res.status(400).json({ message: 'Decision must be verify or reject.' });
    }
    member.updatedBy = req.currentUser._id;
    await member.save();
    res.json(member);
  } catch (error) { next(error); }
};
exports.get = async (req, res, next) => {
  try {
    const member = await Member.findById(req.params.id).populate(populate);
    if (!member) return res.status(404).json({ message: 'Member not found' });
    assertMemberAccess(req.currentUser, member);
    assertBoothAccess(req.currentUser, member.booth?._id || member.booth);
    assertWardAccess(req.currentUser, member.ward?._id || member.ward);
    const memberships = await ElectoralMembership.find({ member: member._id })
      .populate("electoralList", "type name year municipality wardNumber assemblyNumber assemblyName partNumber status")
      .lean();
    const masked = maskMemberMobile(member, req.currentUser);
    const payload = masked.toObject ? masked.toObject() : masked;
    res.json({ ...payload, electoralMemberships: memberships });
  } catch (error) {
    next(error);
  }
};

exports.update = async (req, res, next) => {
  const user = req.currentUser;
  const isUserAdmin = user.role === 'admin';
  const canEditVoters = isUserAdmin || user.permissions?.canEditVoters !== false;
  const canEditPhoto = isUserAdmin || user.permissions?.canEditPhoto !== false;
  const canEditParty = isUserAdmin || user.permissions?.canEditParty !== false;
  const canEditAnubhag = isUserAdmin || user.permissions?.canEditAnubhag !== false;
  const canEditEpic = isUserAdmin || user.permissions?.canEditEpic === true;

  // Allow update if user has at least one relevant permission (voters, photo, party, or anubhag),
  // or if the request is toggling favorite / star status
  const isFavoriteToggle = (req.body?.isFavorite !== undefined || req.body?.favoriteRating !== undefined) &&
    !Object.keys(req.body || {}).some((k) => !['isFavorite', 'favoriteRating', '_id', 'id'].includes(k));

  const canDoAnyEdit = canEditVoters || canEditPhoto || canEditParty || canEditAnubhag;
  if (!canDoAnyEdit && !isFavoriteToggle) {
    try { requirePermission(user, 'canEditVoters'); } catch (error) { return next(error); }
  }
  try {
    const member = await Member.findById(req.params.id);
    if (!member) return res.status(404).json({ message: 'Member not found' });
    assertMemberAccess(req.currentUser, member);
    assertBoothAccess(req.currentUser, member.booth);
    assertWardAccess(req.currentUser, member.ward);
    if (req.body.booth) assertBoothAccess(req.currentUser, req.body.booth);
    if (req.body.ward) assertWardAccess(req.currentUser, req.body.ward);
    const before = member.toObject();
    const updates = { ...req.body };

    // Favorite status & rating: allowed for all authenticated users who have access to the member
    if (updates.favoriteRating !== undefined && updates.favoriteRating !== null && updates.favoriteRating !== '') {
      const parsedRating = parseInt(updates.favoriteRating, 10);
      updates.favoriteRating = isNaN(parsedRating) ? 0 : Math.max(0, Math.min(3, parsedRating));
      updates.isFavorite = updates.favoriteRating > 0;
    } else if (updates.isFavorite !== undefined) {
      updates.isFavorite = updates.isFavorite === true || updates.isFavorite === 'true';
      updates.favoriteRating = updates.isFavorite ? Math.max(1, Number(member.favoriteRating) || 0) : 0;
    }

    // Only if canEditVoters is explicitly false, protect demographic fields
    if (!canEditVoters && member.contactType !== 'personal') {
      const protectedVoterFields = [
        'name', 'surname', 'guardianName', 'gender', 'age', 'dob',
        'relationType', 'voterSerial', 'houseNumber', 'address', 'location',
        'assemblyNumber', 'assemblyName', 'partNumber', 'partName', 'sectionNumber',
        'sectionName', 'tehsil', 'gramPanchayat', 'village', 'district',
        'pinCode', 'verificationStatus', 'caste', 'subCaste', 'occupation',
        'education', 'workplaceVillage', 'workplaceState', 'workplaceCity',
        'spouseName', 'marriageVillage', 'marriageState', 'marriageCity',
      ];
      for (const field of protectedVoterFields) {
        delete updates[field];
      }
    }
    // Allow partyPreference update only if canEditParty is allowed
    if (!canEditParty) {
      delete updates.partyPreference;
    }
    // Allow photo update only if canEditPhoto is allowed
    if (!canEditPhoto) {
      delete updates.photo;
      if (req.file) {
        return res.status(403).json({ message: 'Photo upload permission denied.' });
      }
    }
    // Allow section/anubhag update only if canEditAnubhag or canEditVoters
    if (!canEditAnubhag && !canEditVoters) {
      delete updates.sectionNumber;
      delete updates.sectionName;
    }
    normalizeMemberDates(updates);
    // OCR provenance is server-owned; admins verify through the normal status field.
    delete updates.locationResolution;
    delete updates.ocrValues;
    if (updates.contactType && updates.contactType !== member.contactType) {
      return res.status(400).json({ message: 'Contact type cannot be changed after creation.' });
    }
    updates.contactType = member.contactType || 'voter';
    removeBlankObjectRefs(updates);
    assertPersonalContactAllowed(req.currentUser, updates);
    if (isPersonalContact(updates) && !String(updates.mobile || member.mobile || '').trim() && !String(updates.address || member.address || '').trim()) {
      const err = new Error('Personal contact ke liye mobile ya address me se ek zaroori hai.');
      err.status = 400;
      throw err;
    }
    await attachBoothWard(updates, req.currentUser);
    if (updates.booth) assertBoothAccess(req.currentUser, updates.booth);
    if (updates.ward) assertWardAccess(req.currentUser, updates.ward);
    if (updates.voterId !== undefined) {
      const rawEpic = String(updates.voterId || '').trim();
      const currentEpic = String(member.voterId || '').trim();
      const isCurrentSynthetic = !currentEpic || currentEpic.startsWith('WARD') || currentEpic.startsWith('TMP') || currentEpic.startsWith('REV');

      if (!rawEpic || rawEpic === '-' || rawEpic === 'null' || rawEpic === 'undefined') {
        if (!isCurrentSynthetic && (canEditEpic || isUserAdmin)) {
          member.voterId = undefined;
        } else if (isCurrentSynthetic && (canEditEpic || isUserAdmin)) {
          member.voterId = undefined;
        }
      } else if (rawEpic === currentEpic || (isCurrentSynthetic && rawEpic.startsWith('WARD'))) {
        // Unchanged or keeping synthetic Ward ID -> Do not re-validate or error
      } else {
        const cleanEpic = normalizeEpic(rawEpic);
        if (!isValidEpic(cleanEpic)) {
          return res.status(400).json({ message: 'अमान्य EPIC नंबर (उदा. ABC1234567 या RJ/...)' });
        }
        if (cleanEpic !== member.voterId) {
          if (!isCurrentSynthetic && !canEditEpic && !isUserAdmin) {
            return res.status(403).json({ message: 'EPIC नंबर केवल admin या विशेष अनुमति वाले बदल सकते हैं।' });
          }
          if (isCurrentSynthetic && !canEditVoters && !canEditEpic && !isUserAdmin) {
            return res.status(403).json({ message: 'मतदाता संपादित करने की अनुमति नहीं है।' });
          }
          const existingWithEpic = await Member.findOne({ voterId: cleanEpic, _id: { $ne: member._id } });
          if (existingWithEpic) {
            return res.status(409).json({ message: `EPIC नंबर ${cleanEpic} पहले से किसी अन्य मतदाता (${existingWithEpic.name}) में दर्ज है।` });
          }
          member.voterId = cleanEpic;
        }
      }
      delete updates.voterId;
    }
    if (updates.caste !== undefined || updates.subCaste !== undefined) {
      const normalized = normalizeCastePair(
        updates.caste !== undefined ? updates.caste : member.caste,
        updates.subCaste !== undefined ? updates.subCaste : member.subCaste,
      );
      if (updates.caste !== undefined) updates.caste = normalized.caste;
      if (updates.subCaste !== undefined) updates.subCaste = normalized.subCaste;
    }
    if (updates.gotra !== undefined) updates.gotra = normalizeSingleCasteToken(updates.gotra);
    const manualRollFields = [
      'name', 'surname', 'guardianName', 'houseNumber', 'age', 'gender',
      'voterSerial', 'tehsil', 'village', 'gramPanchayat', 'sectionNumber', 'sectionName', 'address',
    ];
    const editedRollField = manualRollFields.some((f) => Object.prototype.hasOwnProperty.call(updates, f));
    Object.assign(member, updates);
    if (editedRollField && !['verified', 'manual'].includes(member.ocrValues?.status)) {
      const currentOcr = member.ocrValues?.toObject?.() || member.ocrValues || {};
      member.ocrValues = {
        raw: currentOcr.raw || {},
        suggested: currentOcr.suggested || {},
        verified: currentOcr.verified || {},
        status: 'manual',
        verifiedBy: req.currentUser._id,
        verifiedAt: new Date(),
      };
    }
    if (Object.prototype.hasOwnProperty.call(updates, 'profileCompletionStatus')) {
      if (updates.profileCompletionStatus === 'complete') {
        member.profileCompletedBy = req.currentUser._id;
        member.profileCompletedAt = new Date();
      } else {
        member.profileCompletedBy = undefined;
        member.profileCompletedAt = undefined;
      }
    }
    if (updates.verificationStatus === 'verified' && req.currentUser.role === 'admin') {
      const currentResolution = member.locationResolution?.toObject?.() || member.locationResolution || {};
      const verifiedSnapshot = {
        tehsil: String(member.tehsil || '').trim(),
        gramPanchayat: String(member.gramPanchayat || '').trim(),
        village: String(member.village || '').trim(),
        pinCode: String(member.pinCode || '').trim(),
      };
      member.ocrValues = {
        raw: member.ocrValues?.raw || {},
        suggested: member.ocrValues?.suggested || {},
        verified: {
          name: String(member.name || '').trim(),
          guardianName: String(member.guardianName || '').trim(),
          houseNumber: String(member.houseNumber || '').trim(),
          age: member.age ?? null,
          gender: member.gender || '',
          voterId: member.voterId || '',
          voterSerial: String(member.voterSerial || '').trim(),
        },
        status: Object.keys(member.ocrValues?.suggested || {}).length ? 'verified' : 'manual',
        verifiedBy: req.currentUser._id,
        verifiedAt: new Date(),
      };
      member.locationResolution = {
        ...currentResolution,
        raw: currentResolution.raw || {},
        suggested: currentResolution.suggested || {},
        verified: verifiedSnapshot,
        status: currentResolution.suggested?.village ? 'verified' : 'manual',
        confidence: currentResolution.confidence || member.locationMatchConfidence || 0,
        verifiedBy: req.currentUser._id,
        verifiedAt: new Date(),
      };
    }
    const submittedPhoto = updates.photo;
    if (req.file) {
      const nextPhoto = await persistLocalImage(req.file.path, req.currentUser._id, true);
      if (nextPhoto) {
        if (before.photo && before.photo !== nextPhoto) deleteLocalImageIfSafe(before.photo);
        member.photo = nextPhoto;
        member.photoSource = 'manual';
      }
    } else if (submittedPhoto && submittedPhoto !== before.photo) {
      const nextPhoto = await persistLocalImage(submittedPhoto, req.currentUser._id, false);
      if (nextPhoto) {
        if (before.photo && before.photo !== nextPhoto) deleteLocalImageIfSafe(before.photo);
        member.photo = nextPhoto;
        member.photoSource = 'manual';
      }
    }
    member.updatedBy = req.currentUser._id;
    member.duplicateWarnings = await duplicateWarnings(member, member._id);
    if (member.duplicateWarnings.length && member.verificationStatus !== 'verified') member.verificationStatus = 'duplicate';
    await member.save();
    await syncMemberFamily(member, req.currentUser._id);
    await writeActivity({ req, action: 'member.updated', module: 'members', entityId: member._id, before, after: member });
    if (!before.isFavorite && member.isFavorite) {
      await writeActivity({
        req,
        action: 'member.favorite',
        module: 'members',
        entityId: member._id,
        after: { isFavorite: member.isFavorite, favoriteRating: member.favoriteRating },
      });
    }
    invalidateMemberData();
    res.json(await Member.findById(member._id).populate(populate));
  } catch (error) {
    next(error);
  }
};

exports.remove = async (req, res, next) => {
  try { requirePermission(req.currentUser, 'canDeleteVoters'); } catch (error) { return next(error); }
  try {
    const member = await Member.findById(req.params.id);
    if (!member) return res.status(404).json({ message: 'Member not found' });
    const isOwner = String(member.createdBy) === String(req.currentUser._id);
    if (!isOwner) {
      assertMemberAccess(req.currentUser, member);
      assertBoothAccess(req.currentUser, member.booth);
      assertWardAccess(req.currentUser, member.ward);
    }
    await removeMemberFromFamilies(member._id, req.currentUser._id);
    await member.deleteOne();
    await writeActivity({ req, action: 'member.deleted', module: 'members', entityId: member._id, before: member });
    invalidateMemberData();
    res.json({ message: 'Deleted' });
  } catch (error) {
    next(error);
  }
};

exports.removeAll = async (req, res, next) => {
  try { requirePermission(req.currentUser, 'canDeleteVoters'); } catch (error) { return next(error); }
  try {
    if (req.body?.confirmation !== 'DELETE ALL VOTERS') {
      return res.status(400).json({ message: 'Bulk delete confirmation is invalid.' });
    }
    const [members, families] = await Promise.all([
      Member.deleteMany({}),
      Family.deleteMany({}),
    ]);
    await writeActivity({
      req,
      action: 'members.bulk_deleted',
      module: 'members',
      after: { members: members.deletedCount, families: families.deletedCount },
    });
    invalidateMemberData();
    res.json({
      message: 'All voter and family data deleted.',
      deletedMembers: members.deletedCount,
      deletedFamilies: families.deletedCount,
    });
  } catch (error) {
    next(error);
  }
};

exports.bulkDelete = async (req, res, next) => {
  try { requirePermission(req.currentUser, 'canDeleteVoters'); } catch (error) { return next(error); }
  try {
    const rawIds = req.body?.ids || req.query?.ids;
    const ids = Array.isArray(rawIds)
      ? rawIds.map((id) => String(id).trim()).filter(Boolean)
      : String(rawIds || '').split(',').map((id) => id.trim()).filter(Boolean);
    if (!ids.length) {
      return res.status(400).json({ message: 'No member IDs provided for deletion.' });
    }
    const validObjectIds = ids.filter((id) => mongoose.Types.ObjectId.isValid(id));
    if (!validObjectIds.length) {
      return res.json({ message: 'No valid member IDs provided for deletion.', deletedCount: 0, deletedIds: [] });
    }
    let scopeFilter = { _id: { $in: validObjectIds } };
    if (req.currentUser?.role === 'booth') {
      const boothId = req.currentUser.assignedBooth?._id || req.currentUser.assignedBooth;
      scopeFilter = {
        _id: { $in: validObjectIds },
        $or: [{ booth: boothId }, { createdBy: req.currentUser._id }],
      };
    } else if (req.currentUser?.role === 'ward_head') {
      const wardId = req.currentUser.assignedWard?._id || req.currentUser.assignedWard;
      scopeFilter = {
        _id: { $in: validObjectIds },
        $or: [{ ward: wardId }, { createdBy: req.currentUser._id }],
      };
    }

    const membersToDelete = await Member.find(scopeFilter).select('_id booth ward');
    const deleteIds = membersToDelete.map((m) => m._id);
    const deleteIdStrings = deleteIds.map((id) => String(id));
    if (!deleteIds.length) {
      return res.json({ message: 'No matching members found to delete.', deletedCount: 0, deletedIds: [] });
    }
    const [deletedResult] = await Promise.all([
      Member.deleteMany({ _id: { $in: deleteIds } }),
      Family.updateMany(
        { members: { $in: deleteIds } },
        { $pull: { members: { $in: deleteIds } }, $set: { updatedBy: req.currentUser._id } },
      ),
    ]);
    await Family.deleteMany({ members: { $size: 0 } });
    await writeActivity({
      req,
      action: 'members.bulk_deleted',
      module: 'members',
      after: { ids: deleteIdStrings, count: deletedResult.deletedCount },
    });
    invalidateMemberData();
    res.json({
      message: `${deletedResult.deletedCount} members deleted successfully.`,
      deletedCount: deletedResult.deletedCount,
      deletedIds: deleteIdStrings,
    });
  } catch (error) {
    next(error);
  }
};

exports.birthdays = async (req, res, next) => {
  try {
    const now = new Date();
    const month = now.getMonth() + 1;
    const filter = applyMemberScope(req.currentUser, {
      $expr: { $eq: [{ $month: '$dob' }, month] },
    });
    res.json(await Member.find(filter).populate(populate).sort({ dob: 1 }));
  } catch (error) {
    next(error);
  }
};

exports.duplicates = async (req, res, next) => {
  try {
    const scope = applyMemberScope(req.currentUser, {});
    const mobile = await Member.aggregate([
      { $match: { ...scope, mobile: { $nin: [null, ''] } } },
      { $group: { _id: '$mobile', count: { $sum: 1 }, members: { $push: '$_id' } } },
      { $match: { count: { $gt: 1 } } },
      { $limit: 50 },
    ]);
    const voterId = await Member.aggregate([
      { $match: { ...scope, voterId: { $nin: [null, ''] } } },
      { $group: { _id: '$voterId', count: { $sum: 1 }, members: { $push: '$_id' } } },
      { $match: { count: { $gt: 1 } } },
      { $limit: 50 },
    ]);
    const address = await Member.aggregate([
      { $match: { ...scope, address: { $nin: [null, ''] } } },
      { $group: { _id: '$address', count: { $sum: 1 }, members: { $push: '$_id' } } },
      { $match: { count: { $gt: 1 } } },
      { $limit: 50 },
    ]);

    // Populate candidate member info for easy review & merge
    const memberIds = [...new Set([...mobile, ...voterId, ...address].flatMap((g) => g.members))];
    const memberDocs = memberIds.length
      ? await Member.find({ _id: { $in: memberIds } })
        .select('name guardianName mobile voterId houseNumber sectionName photo isFavorite labels')
        .lean()
      : [];
    const memberMap = new Map(memberDocs.map((m) => [String(m._id), m]));

    const formatGroup = (group) => ({
      key: group._id,
      count: group.count,
      members: group.members.map((id) => memberMap.get(String(id))).filter(Boolean),
    });

    res.json({
      mobile: mobile.map(formatGroup),
      voterId: voterId.map(formatGroup),
      address: address.map(formatGroup),
    });
  } catch (error) {
    next(error);
  }
};

exports.merge = async (req, res, next) => {
  try {
    const { primaryId, secondaryId } = req.body;
    if (!primaryId || !secondaryId || primaryId === secondaryId) {
      return res.status(400).json({ message: 'Primary and Secondary member IDs are required and must be different.' });
    }
    const primary = await Member.findById(primaryId);
    const secondary = await Member.findById(secondaryId);
    if (!primary || !secondary) return res.status(404).json({ message: 'One or both members not found.' });

    // Consolidate fields
    if (!primary.mobile && secondary.mobile) primary.mobile = secondary.mobile;
    if (!primary.altMobile && secondary.altMobile) primary.altMobile = secondary.altMobile;
    if (!primary.dob && secondary.dob) primary.dob = secondary.dob;
    if (!primary.anniversary && secondary.anniversary) primary.anniversary = secondary.anniversary;
    if (!primary.photo && secondary.photo) primary.photo = secondary.photo;
    if (!primary.caste && secondary.caste) primary.caste = secondary.caste;

    // Consolidate labels & favorites
    const combinedLabels = [...new Set([...(primary.labels || []), ...(secondary.labels || [])])];
    primary.labels = combinedLabels;
    if (secondary.isFavorite) primary.isFavorite = true;

    // Consolidate extra details & notes
    if (secondary.notes) primary.notes = [primary.notes, secondary.notes].filter(Boolean).join('\n\n--- Merged Notes ---\n');
    if (secondary.extraDetails?.length) {
      const existingLabels = new Set((primary.extraDetails || []).map((e) => e.label));
      for (const extra of secondary.extraDetails) {
        if (!existingLabels.has(extra.label)) primary.extraDetails.push(extra);
      }
    }

    // Merge array collections
    if (secondary.visits?.length) primary.visits.push(...secondary.visits);
    if (secondary.followUps?.length) primary.followUps.push(...secondary.followUps);

    primary.updatedBy = req.currentUser._id;
    await primary.save();

    // Re-link family memberships and remove secondary record
    await syncMemberFamily(primary);
    await removeMemberFromFamilies(secondaryId);
    await Member.findByIdAndDelete(secondaryId);
    invalidateMemberData();

    res.json({ message: 'Members successfully merged.', member: primary });
  } catch (error) {
    next(error);
  }
};

exports.toggleFavorite = async (req, res, next) => {
  try {
    const { id } = req.params;
    const { rating } = req.body || {};
    const member = await Member.findById(id);
    if (!member) return res.status(404).json({ message: 'Member not found.' });
    try {
      assertMemberAccess(req.currentUser, member);
      assertBoothAccess(req.currentUser, member.booth);
      assertWardAccess(req.currentUser, member.ward);
    } catch (accessErr) {
      // If user has GP/ward level access to this voter or admin, allow favoriting even if rollType flag is mismatched
      const isScopeOk = req.currentUser.role === 'admin' ||
        (!req.currentUser.assignedGramPanchayats?.length || req.currentUser.assignedGramPanchayats.includes(member.gramPanchayat));
      if (!isScopeOk) throw accessErr;
    }

    if (rating !== undefined && rating !== null) {
      const parsed = parseInt(rating, 10);
      member.favoriteRating = isNaN(parsed) ? 0 : Math.max(0, Math.min(3, parsed));
    } else {
      // Cycle: 0 -> 1 -> 2 -> 3 -> 0
      member.favoriteRating = (member.favoriteRating >= 3 ? 0 : (member.favoriteRating || 0) + 1);
    }
    member.isFavorite = member.favoriteRating > 0;
    member.updatedBy = req.currentUser._id;
    await member.save();
    await writeActivity({
      req,
      action: 'member.favorite',
      module: 'members',
      entityId: member._id,
      after: { isFavorite: member.isFavorite, favoriteRating: member.favoriteRating, name: member.name, voterId: member.voterId, mobile: member.mobile },
    });
    invalidateMemberData();

    const starDesc = member.favoriteRating === 0 ? 'हटाया गया' : `${member.favoriteRating} स्टार`;
    res.json({
      message: member.isFavorite ? `पसंदीदा (${starDesc}) में जोड़ा गया` : 'पसंदीदा सूची से हटाया गया',
      isFavorite: member.isFavorite,
      favoriteRating: member.favoriteRating,
      member: member.toObject(),
    });
  } catch (error) {
    next(error);
  }
};

exports.labels = async (req, res, next) => {
  try {
    const scope = applyMemberScope(req.currentUser, {});
    const result = await Member.aggregate([
      { $match: { ...scope, 'labels.0': { $exists: true } } },
      { $unwind: '$labels' },
      { $group: { _id: '$labels', count: { $sum: 1 } } },
      { $sort: { count: -1 } },
    ]);
    res.json(result.map((r) => ({ label: r._id, count: r.count })));
  } catch (error) {
    next(error);
  }
};

exports.bulkLabels = async (req, res, next) => {
  try {
    const { memberIds = [], label, action = 'add' } = req.body;
    if (!memberIds.length || !label) {
      return res.status(400).json({ message: 'memberIds array and label string are required.' });
    }
    const cleanLabel = String(label).trim();
    if (!cleanLabel) return res.status(400).json({ message: 'Invalid label string.' });

    const updateQuery = action === 'remove'
      ? { $pull: { labels: cleanLabel } }
      : { $addToSet: { labels: cleanLabel } };

    const scope = applyMemberScope(req.currentUser, { _id: { $in: memberIds } });
    const result = await Member.updateMany(scope, updateQuery);
    invalidateMemberData();

    res.json({ message: `Label '${cleanLabel}' ${action === 'remove' ? 'removed from' : 'added to'} ${result.modifiedCount} member(s).` });
  } catch (error) {
    next(error);
  }
};

// --- Custom Groups (Google Contacts Style) CRUD ---
exports.listGroups = async (req, res, next) => {
  try {
    const Group = require('../models/Group');
    const groups = await Group.find({
      $or: [
        { createdBy: req.currentUser._id },
        { createdBy: { $exists: false } },
        { createdBy: null },
      ],
    }).sort({ name: 1 });

    const groupCounts = await Member.aggregate([
      { $match: applyMemberScope(req.currentUser, { 'groups.0': { $exists: true } }) },
      { $unwind: '$groups' },
      { $group: { _id: '$groups', count: { $sum: 1 } } },
    ]);
    const countMap = new Map(groupCounts.map((c) => [String(c._id), c.count]));

    const result = groups.map((g) => ({
      _id: g._id,
      name: g.name,
      color: g.color || '#1A73E8',
      icon: g.icon || 'label',
      description: g.description || '',
      memberCount: countMap.get(String(g._id)) || 0,
      createdAt: g.createdAt,
    }));

    res.json(result);
  } catch (error) {
    next(error);
  }
};

exports.createGroup = async (req, res, next) => {
  try {
    const Group = require('../models/Group');
    const { name, color, icon, description } = req.body;
    const cleanName = String(name || '').trim();
    if (!cleanName) {
      return res.status(400).json({ message: 'ग्रुप का नाम आवश्यक है।' });
    }

    const existing = await Group.findOne({
      name: new RegExp(`^${escapeRegex(cleanName)}$`, 'i'),
      $or: [{ createdBy: req.currentUser._id }, { createdBy: null }, { createdBy: { $exists: false } }],
    });
    if (existing) {
      return res.status(400).json({ message: 'इस नाम का ग्रुप पहले से मौजूद है।' });
    }

    const group = await Group.create({
      name: cleanName,
      color: color || '#1A73E8',
      icon: icon || 'label',
      description: description || '',
      createdBy: req.currentUser._id,
    });

    res.status(201).json({ message: `ग्रुप '${cleanName}' सफलतापूर्वक बनाया गया।`, group });
  } catch (error) {
    next(error);
  }
};

exports.updateGroup = async (req, res, next) => {
  try {
    const Group = require('../models/Group');
    const { id } = req.params;
    const { name, color, icon, description } = req.body;
    const group = await Group.findOne({ _id: id, createdBy: req.currentUser._id });
    if (!group) return res.status(404).json({ message: 'ग्रुप नहीं मिला।' });

    const oldName = group.name;
    if (name) group.name = String(name).trim();
    if (color) group.color = color;
    if (icon) group.icon = icon;
    if (description !== undefined) group.description = description;
    await group.save();

    if (name && oldName !== group.name) {
      await Member.updateMany(
        { groups: group._id, labels: oldName },
        { $set: { 'labels.$': group.name } },
      );
      invalidateMemberData();
    }

    res.json({ message: 'ग्रुप अपडेट हो गया।', group });
  } catch (error) {
    next(error);
  }
};

exports.deleteGroup = async (req, res, next) => {
  try {
    const Group = require('../models/Group');
    const { id } = req.params;
    const group = await Group.findOne({ _id: id, createdBy: req.currentUser._id });
    if (!group) return res.status(404).json({ message: 'ग्रुप नहीं मिला।' });

    await Member.updateMany(
      { groups: group._id },
      { $pull: { groups: group._id, labels: group.name } },
    );
    await Group.findByIdAndDelete(id);
    invalidateMemberData();

    res.json({ message: `ग्रुप '${group.name}' हटा दिया गया।` });
  } catch (error) {
    next(error);
  }
};

exports.bulkAssignGroup = async (req, res, next) => {
  try {
    const Group = require('../models/Group');
    const { memberIds = [], groupId, action = 'add' } = req.body;
    if (!memberIds.length || !groupId) {
      return res.status(400).json({ message: 'memberIds array and groupId are required.' });
    }
    const group = await Group.findById(groupId);
    if (!group) return res.status(404).json({ message: 'ग्रुप नहीं मिला।' });

    const scope = applyMemberScope(req.currentUser, { _id: { $in: memberIds } });
    const updateQuery = action === 'remove'
      ? { $pull: { groups: group._id, labels: group.name } }
      : { $addToSet: { groups: group._id, labels: group.name } };

    const result = await Member.updateMany(scope, updateQuery);
    invalidateMemberData();

    res.json({
      message: `${result.modifiedCount} वोटर(्स) को ग्रुप '${group.name}' ${action === 'remove' ? 'से हटाया गया' : 'में जोड़ा गया'}।`,
      modifiedCount: result.modifiedCount,
    });
  } catch (error) {
    next(error);
  }
};

exports.assignMemberGroups = async (req, res, next) => {
  try {
    const Group = require('../models/Group');
    const { id } = req.params;
    const { groupIds = [] } = req.body;
    const member = await Member.findById(id);
    if (!member) return res.status(404).json({ message: 'Member not found.' });

    const validGroups = await Group.find({ _id: { $in: groupIds } });
    const groupNames = validGroups.map((g) => g.name);

    member.groups = validGroups.map((g) => g._id);
    const nonGroupLabels = (member.labels || []).filter((l) => !groupNames.includes(l));
    member.labels = [...new Set([...nonGroupLabels, ...groupNames])];
    member.updatedBy = req.currentUser._id;
    await member.save();
    invalidateMemberData();

    const populated = await Member.findById(id).populate('groups', 'name color icon');
    res.json({ message: 'ग्रुप्स अपडेट हो गए।', member: populated });
  } catch (error) {
    next(error);
  }
};




exports.suggestions = async (req, res, next) => {
  try {
    const { q = '' } = req.query;
    if (!q || !String(q).trim()) return res.json({ suggestions: [] });
    const scope = applyMemberScope(req.currentUser, {
      $or: [
        { name: { $regex: String(q).trim(), $options: 'i' } },
        { voterId: { $regex: String(q).trim(), $options: 'i' } },
        { houseNumber: { $regex: String(q).trim(), $options: 'i' } },
      ],
    });
    const members = await Member.find(scope).select('name voterId houseNumber age gender').limit(20).lean();
    res.json({ suggestions: members });
  } catch (error) {
    next(error);
  }
};

const recheckFields = ['voterSerial', 'name', 'guardianName', 'relationType', 'houseNumber', 'age', 'gender'];

const applyRecheckOcr = async (member, user, req) => {
  const before = member.toObject();
  const image = member.ocrCardImage || member.cardImage || member.sourceDocument?.ocrCardImage;
  if (!image) throw new Error('No saved voter card image is available.');
  const result = await recheckCardOcr(image);
  for (const field of recheckFields) {
    let value = result[field];
    if (value !== undefined && value !== null && String(value).trim() !== '') {
      if (field === 'houseNumber') {
        const currentHouse = String(member.houseNumber || '').trim();
        let newHouse = String(value).trim();

        // Automatic Hybrid Cross-Check:
        // If extracted house is short/truncated (e.g. 162 or 62) or missing,
        // cross-check with guardian in the same booth/section automatically!
        const guardianName = String(result.guardianName || member.guardianName || '').trim();
        const sectionNum = String(member.sectionNumber || '').trim();
        const boothNum = String(member.booth || '').trim();
        if (guardianName && guardianName.length >= 3) {
          const guardianQuery = {
            _id: { $ne: member._id },
            name: { $regex: new RegExp(`^${guardianName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`, 'i') },
          };
          if (sectionNum) guardianQuery.sectionNumber = sectionNum;
          if (boothNum) guardianQuery.booth = boothNum;
          const head = await Member.findOne(guardianQuery).select('houseNumber').lean();
          if (head && head.houseNumber && head.houseNumber !== '0') {
            const headHouse = String(head.houseNumber).trim();
            // If newHouse is a truncated prefix or suffix of headHouse (e.g. head has 1162, OCR got 162; or head has 3761, OCR got 376)
            if (headHouse.length > newHouse.length && (headHouse.endsWith(newHouse) || headHouse.startsWith(newHouse))) {
              newHouse = headHouse;
              value = headHouse;
              result.houseNumber = headHouse;
            } else if (!newHouse || newHouse === '0') {
              newHouse = headHouse;
              value = headHouse;
              result.houseNumber = headHouse;
            }
          }
        }

        // Never truncate an already fuller house number (e.g. keep '551' over '55')
        if (currentHouse && currentHouse !== '0' && currentHouse.length > newHouse.length
          && (currentHouse.startsWith(newHouse) || currentHouse.endsWith(newHouse))) {
          continue;
        }

        // If new house is empty or '0', keep existing valid house
        if (currentHouse && currentHouse !== '0' && (!newHouse || newHouse === '0')) {
          continue;
        }
        member.houseNumber = newHouse;
        continue;
      }
      if (field === 'name' || field === 'guardianName') {
        const existingVal = String(member[field] || '').trim();
        const newVal = String(value || '').trim();
        const existingDeva = (existingVal.match(/[\u0900-\u097F]/g) || []).length;
        const newDeva = (newVal.match(/[\u0900-\u097F]/g) || []).length;
        if (existingDeva >= 3 && newDeva < existingDeva - 2 && existingVal.includes(newVal)) {
          continue;
        }
      }
      if (field === 'voterSerial') {
        const existingSerial = String(member.voterSerial || '').trim();
        const hasValidExistingSerial = Boolean(existingSerial && /^\d{1,5}$/.test(existingSerial) && parseInt(existingSerial, 10) > 0);
        const newSerial = String(value || '').trim();
        // Never overwrite an already-valid voterSerial during single-card Recheck OCR
        if (!hasValidExistingSerial && newSerial && /^\d{1,5}$/.test(newSerial) && parseInt(newSerial, 10) > 0) {
          member.voterSerial = newSerial;
        }
        continue;
      }
      if (field === 'age') {
        const ageNum = parseInt(value, 10);
        if (Number.isInteger(ageNum) && ageNum >= 18 && ageNum <= 120) {
          member.age = ageNum;
          member.estimatedDob = estimateDobFromAge(ageNum);
        }
        continue;
      }
      member[field] = value;
    }
  }

  const currentValues = member.ocrValues?.toObject?.() || member.ocrValues || {};
  const pristineSuggestedEpic = currentValues.suggested?.voterId;
  const recheckSuggestedEntries = Object.fromEntries(
    [...recheckFields, 'voterId']
      .filter((key) => {
        if (key === 'voterId' && pristineSuggestedEpic && isValidEpic(pristineSuggestedEpic)) {
          return false; // Preserve pristine original PDF EPIC in suggested values
        }
        return result[key] !== undefined && result[key] !== null && String(result[key]).trim() !== '';
      })
      .map((key) => [key, result[key]])
  );

  member.ocrValues = {
    raw: result.rawText ? { ...(currentValues.raw || {}), recheckRawText: result.rawText } : (currentValues.raw || {}),
    suggested: { ...(currentValues.suggested || {}), ...recheckSuggestedEntries },
    verified: currentValues.verified || {},
    status: result.validationPassed ? 'suggested' : (currentValues.status || 'raw'),
    verifiedBy: currentValues.verifiedBy,
    verifiedAt: currentValues.verifiedAt,
  };
  member.ocrConfidence = result.confidence || 0;
  member.houseNumberConfidence = result.houseNumberConfidence || 0;
  member.ocrFieldConfidence = result.fieldConfidence || {};
  const retained = (member.ocrReviewReasons || []).filter((reason) => !/(?:_ocr_disagreement$|^(?:serial|name|guardian_name|house_number|age|gender|voter_id)_(?:missing|ocr))/i.test(reason));
  member.ocrReviewReasons = [...new Set([...retained, ...(result.reviewReasons || [])])];

  const rawEpic = String(result.voterId || '').toUpperCase().trim();
  const cleanEpic = normalizeEpic(rawEpic);
  const currentEpic = normalizeEpic(member.voterId || '');
  const hasValidCurrentEpic = Boolean(currentEpic && isValidEpic(currentEpic));

  // Only update member.voterId if:
  // 1. Current EPIC is missing or invalid, OR
  // 2. Current EPIC was flagged for review/failure and new cleanEpic is valid
  const shouldUpdateEpic = cleanEpic && isValidEpic(cleanEpic) && (
    !hasValidCurrentEpic ||
    (currentEpic !== cleanEpic && member.ocrReviewReasons?.includes('voter_id_invalid'))
  );

  if (shouldUpdateEpic && cleanEpic !== member.voterId) {
    const duplicate = await Member.findOne({ voterId: cleanEpic, _id: { $ne: member._id } });
    if (!duplicate) {
      member.voterId = cleanEpic;
    } else {
      member.duplicateWarnings = member.duplicateWarnings || [];
      member.duplicateWarnings.push({
        field: 'voterId',
        member: duplicate._id,
        value: cleanEpic,
      });
    }
  }

  const effectiveEpic = member.voterId;
  const complete = Boolean(member.voterSerial && member.name && member.guardianName && member.houseNumber && effectiveEpic && member.age && member.gender);
  member.profileCompletionStatus = complete ? 'complete' : 'pending';
  if (complete) { member.profileCompletedBy = user._id; member.profileCompletedAt = new Date(); } else { member.profileCompletedBy = undefined; member.profileCompletedAt = undefined; }
  if (!member.ocrReviewReasons.length && member.verificationStatus === 'needs_review') member.verificationStatus = 'pending';
  member.updatedBy = user._id;

  // Re-build all search tokens for accurate searching after rescan
  Object.assign(member, buildMemberSearchData(member));
  await member.save();

  // Keep collection-level voterId and search fields in sync if duplicate or collection update is needed
  if (cleanEpic && isValidEpic(cleanEpic) && member.voterId !== cleanEpic) {
    const duplicate = await Member.findOne({ voterId: cleanEpic, _id: { $ne: member._id } });
    if (!duplicate) {
      member.voterId = cleanEpic;
      const searchData = buildMemberSearchData(member);
      await Member.collection.updateOne(
        { _id: member._id },
        { $set: { voterId: cleanEpic, ...searchData } }
      );
    }
  }

  if (member.voterId) {
    await ElectoralMembership.updateMany(
      { member: member._id },
      { $set: { voterId: member.voterId } }
    );
  }

  const updated = await Member.findById(member._id).populate(populate);
  await writeActivity({ req, action: 'member.ocr_rechecked', module: 'members', entityId: member._id, before, after: updated });
  return { member: updated, result };
};

exports.recheckOcr = async (req, res, next) => {
  try {
    const ids = req.params.id ? [req.params.id] : (Array.isArray(req.body.memberIds) ? req.body.memberIds : (Array.isArray(req.body.ids) ? req.body.ids : []));
    const filter = applyMemberScope(req.currentUser, {});
    if (ids.length) {
      filter._id = { $in: ids.filter((id) => mongoose.isValidObjectId(id)) };
    } else {
      const scopeFields = [
        'booth', 'ward', 'sectionNumber', 'sectionName', 'partNumber',
        'assemblyNumber', 'village', 'gramPanchayat', 'tehsil', 'municipality'
      ];
      const selected = scopeFields.filter((field) => String(req.body[field] || '').trim());
      if (req.body.q) {
        addSmartLocationSearch(filter, req.body.q);
      }
      if (!selected.length && !req.body.all && !req.body.q) {
        return res.status(400).json({
          message: 'Select voters or provide booth, ward, section, part, village, or assembly scope.'
        });
      }
      for (const field of selected) filter[field] = String(req.body[field]).trim();
    }
    const limit = Math.min(Math.max(Number(req.body.limit) || 500, 1), 500);
    const members = await Member.find(filter).limit(limit);
    const processed = [];
    const failed = [];

    // Process members concurrently in small batches to prevent timeouts while avoiding CPU exhaustion
    const cpuCount = require('os').cpus()?.length || 2;
    const concurrency = Math.min(Math.max(2, cpuCount), 4);
    let cursor = 0;
    const worker = async () => {
      while (cursor < members.length) {
        const currentIndex = cursor++;
        const member = members[currentIndex];
        try {
          const outcome = await applyRecheckOcr(member, req.currentUser, req);
          processed.push({
            id: member._id,
            member: members.length === 1 ? outcome.member : {
              _id: member._id,
              voterSerial: member.voterSerial,
              voterId: member.voterId,
              name: member.name,
              guardianName: member.guardianName,
              relationType: member.relationType,
              houseNumber: member.houseNumber,
              age: member.age,
              gender: member.gender,
              ocrReviewReasons: member.ocrReviewReasons
            },
            reviewReasons: outcome.result.reviewReasons || []
          });
        } catch (error) {
          failed.push({
            id: member._id,
            voterId: member.voterId,
            name: member.name,
            message: error.message
          });
        }
      }
    };

    if (members.length > 0) {
      await Promise.all(Array.from({ length: concurrency }, () => worker()));
    }

    invalidateMemberData();
    res.json({
      requested: members.length,
      processed: processed.length,
      failedCount: failed.length,
      failed,
      members: processed
    });
  } catch (error) { next(error); }
};

exports.hierarchicalTree = async (req, res, next) => {
  try {
    const baseFilter = applyMemberScope(req.currentUser, {});
    const rollType = String(req.query.rollType || '').trim().toLowerCase();
    if (rollType === 'assembly') {
      baseFilter.hasAssemblyMembership = true;
      baseFilter.partNumber = { $nin: ['', null] };
    } else if (rollType === 'municipal' || rollType === 'panchayat') {
      baseFilter.hasMunicipalMembership = true;
    }
    const pipeline = [
      { $match: baseFilter },
      {
        $group: {
          _id: {
            assembly: { $ifNull: ['$assemblyName', 'सामान्य विधानसभा'] },
            municipality: { $ifNull: ['$municipality', ''] },
            village: { $ifNull: ['$village', '$location'] },
            partNumber: { $ifNull: ['$partNumber', 'अज्ञात'] },
            sectionName: { $ifNull: ['$sectionName', 'सामान्य अनुभाग'] },
          },
          count: {
            $sum: { $cond: [{ $eq: ['$isDeleted', true] }, 0, 1] },
          },
          additionsCount: {
            $sum: {
              $cond: [
                {
                  $and: [
                    { $ne: ['$isDeleted', true] },
                    { $eq: ['$supplementType', 'addition'] },
                  ],
                },
                1,
                0,
              ],
            },
          },
          deletionsCount: {
            $sum: { $cond: [{ $eq: ['$isDeleted', true] }, 1, 0] },
          },
        },
      },
    ];
    const results = await Member.aggregate(pipeline);
    res.json({ tree: results });
  } catch (error) { next(error); }
};

exports.bulkParty = async (req, res, next) => {
  try {
    const { memberIds, partyPreference, partyAffiliation, party } = req.body;
    if (!Array.isArray(memberIds) || !memberIds.length) {
      return res.status(400).json({ message: 'मतदाता चुनें।' });
    }
    const val = String(partyPreference || partyAffiliation || party || '').trim();
    const filter = applyMemberScope(req.currentUser, { _id: { $in: memberIds } });
    await Member.updateMany(filter, {
      $set: {
        partyPreference: val,
        partyAffiliation: val,
        updatedBy: req.currentUser._id,
      }
    });
    invalidateMemberData();
    res.json({ message: 'पार्टी प्राथमिकता सफलतापूर्वक अपडेट की गई।' });
  } catch (error) { next(error); }
};

function normalizeCasteText(raw) {
  const val = String(raw || '').replace(/\s+/g, ' ').trim();
  if (!val) return '';
  const key = val.toLowerCase().replace(/[\s\.\-]/g, '');
  const aliases = {
    'brahman': 'ब्राह्मण', 'brahmin': 'ब्राह्मण', 'ब्राहमण': 'ब्राह्मण', 'ब्राहम्ण': 'ब्राह्मण', 'ब्रह्मण': 'ब्राह्मण',
    'trivedi': 'त्रिवेदी', 'तिवेदी': 'त्रिवेदी', 'त्रिबेदी': 'त्रिवेदी',
    'sharma': 'शर्मा', 'सर्मा': 'शर्मा',
    'prajapat': 'प्रजापत', 'प्रजापत्त': 'प्रजापत', 'प्रजापति': 'प्रजापत',
    'kumawat': 'कुमावत', 'कुमावतत': 'कुमावत',
    'gurjar': 'गुर्जर', 'gujjar': 'गुर्जर',
    'rajput': 'राजपूत', 'राजपुत': 'राजपूत',
    'meghwal': 'मेघवाल', 'मेघबाल': 'मेघवाल',
    'bairwa': 'बैरवा', 'बेरवा': 'बैरवा',
    'balai': 'बलाई', 'बलाइ': 'बलाई',
    'vaishnav': 'वैष्णव', 'वैस्णव': 'वैष्णव',
    'mahajan': 'महाजन', 'maheshwari': 'माहेश्वरी', 'महेश्वरी': 'माहेश्वरी',
    'agarwal': 'अग्रवाल', 'अग्गरवाल': 'अग्रवाल',
    'jain': 'जैन', 'jat': 'जाट', 'jaat': 'जाट',
    'mali': 'माली', 'saini': 'सैनी', 'sen': 'सेन', 'soni': 'सोनी', 'khatik': 'खटीक',
    'meena': 'मीणा', 'मीना': 'मीणा', 'bhil': 'भील', 'bheel': 'भील',
    'muslim': 'मुस्लिम', 'musalman': 'मुस्लिम',
  };
  return aliases[key] || val;
}

exports.bulkAnubhag = async (req, res, next) => {
  try {
    const { memberIds, sectionName, sectionNumber } = req.body;
    if (!Array.isArray(memberIds) || !memberIds.length) {
      return res.status(400).json({ message: 'मतदाता चुनें।' });
    }
    const updates = { updatedBy: req.currentUser._id };
    if (sectionName !== undefined) updates.sectionName = String(sectionName).trim();
    if (sectionNumber !== undefined) updates.sectionNumber = String(sectionNumber).trim();

    const filter = applyMemberScope(req.currentUser, { _id: { $in: memberIds } });
    const result = await Member.updateMany(filter, { $set: updates });
    invalidateMemberData();
    res.json({
      message: `${result.modifiedCount} मतदाताओं का अनुभाग सफलतापूर्वक अपडेट किया गया।`,
      modifiedCount: result.modifiedCount
    });
  } catch (error) { next(error); }
};

exports.bulkHouse = async (req, res, next) => {
  try {
    const { memberIds, houseNumber } = req.body;
    if (!Array.isArray(memberIds) || !memberIds.length) {
      return res.status(400).json({ message: 'मतदाता चुनें।' });
    }
    const cleanHouse = String(houseNumber || '').trim();
    if (!cleanHouse) {
      return res.status(400).json({ message: 'सही मकान नंबर दर्ज करें।' });
    }
    const filter = applyMemberScope(req.currentUser, { _id: { $in: memberIds } });
    const docs = await Member.find(filter).lean();
    if (!docs.length) {
      return res.status(404).json({ message: 'कोई मतदाता नहीं मिला।' });
    }
    const ops = docs.map((doc) => {
      const updatedAddr = [doc.sectionName || doc.location || doc.village || doc.assemblyName, cleanHouse].filter(Boolean).join(', ');
      const merged = { ...doc, houseNumber: cleanHouse, address: updatedAddr };
      const searchData = buildMemberSearchData(merged);
      return {
        updateOne: {
          filter: { _id: doc._id },
          update: {
            $set: {
              houseNumber: cleanHouse,
              address: updatedAddr,
              ...searchData,
              ...(!['verified', 'manual'].includes(doc.ocrValues?.status) ? { 'ocrValues.status': 'manual' } : {}),
              updatedBy: req.currentUser._id,
              updatedAt: new Date(),
            },
          },
        },
      };
    });
    const result = await Member.bulkWrite(ops, { ordered: false });
    invalidateMemberData();
    res.json({
      message: `${result.modifiedCount} मतदाताओं का मकान नंबर (${cleanHouse}) सफलतापूर्वक अपडेट किया गया।`,
      modifiedCount: result.modifiedCount,
    });
  } catch (error) { next(error); }
};

exports.bulkCaste = async (req, res, next) => {
  try {
    const { memberIds, caste, subCaste, gotra } = req.body || {};
    if (!Array.isArray(memberIds) || !memberIds.length) {
      return res.status(400).json({ message: 'मतदाता चुनें।' });
    }
    const pair = normalizeCastePair(caste || '', subCaste || '');
    const cleanCaste = pair.caste;
    const cleanSubCaste = pair.subCaste;
    const cleanGotra = normalizeSingleCasteToken(gotra || '');
    if (!cleanCaste && !cleanSubCaste && !cleanGotra) {
      return res.status(400).json({ message: 'कृपया कम से कम जाति, उपजाति या गोत्र चुनें।' });
    }
    const filter = applyMemberScope(req.currentUser, { _id: { $in: memberIds } });
    const docs = await Member.find(filter).lean();
    if (!docs.length) {
      return res.status(404).json({ message: 'कोई मतदाता नहीं मिला।' });
    }
    const ops = docs.map((doc) => {
      const updates = {};
      if (cleanCaste) updates.caste = cleanCaste;
      if (cleanSubCaste) updates.subCaste = cleanSubCaste;
      if (cleanGotra) updates.gotra = cleanGotra;
      const merged = { ...doc, ...updates };
      const searchData = buildMemberSearchData(merged);
      return {
        updateOne: {
          filter: { _id: doc._id },
          update: {
            $set: {
              ...updates,
              ...searchData,
              updatedBy: req.currentUser._id,
              updatedAt: new Date(),
            },
          },
        },
      };
    });
    const result = await Member.bulkWrite(ops, { ordered: false });
    invalidateMemberData();
    res.json({
      message: `${result.modifiedCount} मतदाताओं की जाति जानकारी सफलतापूर्वक अपडेट की गई।`,
      matchedCount: docs.length,
      modifiedCount: result.modifiedCount,
    });
  } catch (error) { next(error); }
};

exports.bulkFieldUpdate = async (req, res, next) => {
  try {
    const { memberIds, matchField, matchValue, matchMode = 'exact', scope = {}, updates = {} } = req.body || {};
    const allowedFields = new Set([
      'name', 'guardianName', 'houseNumber', 'village', 'gramPanchayat', 'tehsil',
      'municipality', 'sectionName', 'sectionNumber', 'caste', 'subCaste', 'gotra',
      'partyPreference', 'organizationPost', 'organizationLevel', 'occupation',
      'education', 'notes', 'gender',
    ]);
    const cleanUpdates = {};
    for (const [k, v] of Object.entries(updates || {})) {
      if (!allowedFields.has(k) || v === undefined || v === null) continue;
      cleanUpdates[k] = typeof v === 'string' ? v.trim() : v;
    }
    if (cleanUpdates.caste !== undefined || cleanUpdates.subCaste !== undefined) {
      const pair = normalizeCastePair(cleanUpdates.caste ?? '', cleanUpdates.subCaste ?? '');
      if (cleanUpdates.caste !== undefined) cleanUpdates.caste = pair.caste;
      if (cleanUpdates.subCaste !== undefined) cleanUpdates.subCaste = pair.subCaste;
    }
    if (cleanUpdates.gotra !== undefined) {
      cleanUpdates.gotra = normalizeSingleCasteToken(cleanUpdates.gotra);
    }
    if (!Object.keys(cleanUpdates).length) {
      return res.status(400).json({ message: 'अपडेट करने के लिए कम से कम एक मान्य फ़ील्ड दें।' });
    }

    const isWordReplace = String(matchMode || '').toLowerCase() === 'contains';
    let query;
    let fallbackQuery = null;
    const cleanMatch = String(matchValue ?? '').trim();

    if (Array.isArray(memberIds) && memberIds.length) {
      query = applyMemberScope(req.currentUser, { _id: { $in: memberIds } });
    } else if (matchField && allowedFields.has(String(matchField)) && cleanMatch) {
      const buildScopedBase = (fieldRegex) => {
        const base = { [matchField]: fieldRegex };
        if (scope.partNumber) base.partNumber = String(scope.partNumber).trim();
        if (scope.village && matchField !== 'village') {
          base.village = hindiFlexibleRegex(String(scope.village).trim());
        }
        if (scope.gramPanchayat && matchField !== 'gramPanchayat') {
          base.gramPanchayat = hindiFlexibleRegex(String(scope.gramPanchayat).trim());
        }
        if ((scope.samiti || scope.tehsil) && matchField !== 'tehsil') {
          base.tehsil = hindiFlexibleRegex(String(scope.samiti || scope.tehsil).trim());
        }
        return applyMemberScope(req.currentUser, base);
      };

      const primaryRegex = isWordReplace
        ? new RegExp(escapeRegex(cleanMatch), 'i')
        : new RegExp(`^\\s*${escapeRegex(cleanMatch)}\\s*$`, 'i');
      query = buildScopedBase(primaryRegex);
      if (!isWordReplace) {
        fallbackQuery = buildScopedBase(hindiFlexibleRegex(cleanMatch));
      }
    } else {
      return res.status(400).json({ message: 'कृपया चयनित मतदाता या matchField/matchValue चुनें।' });
    }

    let docs = await Member.find(query).limit(50000).lean();
    if (!docs.length && fallbackQuery) {
      docs = await Member.find(fallbackQuery).limit(50000).lean();
    }
    if (!docs.length) {
      return res.status(404).json({ message: 'अपडेट के लिए कोई मतदाता नहीं मिला।' });
    }

    const manualFields = ['name', 'guardianName', 'houseNumber', 'tehsil', 'village', 'gramPanchayat', 'sectionName', 'sectionNumber', 'gender'];
    const touchesManual = manualFields.some((f) => cleanUpdates[f] !== undefined);
    const wordReplaceRegex = isWordReplace && cleanMatch ? new RegExp(escapeRegex(cleanMatch), 'gi') : null;

    let totalModified = 0;
    const BATCH_SIZE = 1000;
    for (let i = 0; i < docs.length; i += BATCH_SIZE) {
      const slice = docs.slice(i, i + BATCH_SIZE);
      const ops = slice.map((doc) => {
        const docUpdates = { ...cleanUpdates };
        if (wordReplaceRegex && matchField && typeof docUpdates[matchField] === 'string') {
          const existingStr = String(doc[matchField] || '');
          docUpdates[matchField] = existingStr.replace(wordReplaceRegex, docUpdates[matchField]).replace(/\s+/g, ' ').trim();
        }
        const merged = { ...doc, ...docUpdates };
        const searchData = buildMemberSearchData(merged);
        return {
          updateOne: {
            filter: { _id: doc._id },
            update: {
              $set: {
                ...docUpdates,
                ...searchData,
                ...(touchesManual && !['verified', 'manual'].includes(doc.ocrValues?.status) ? { 'ocrValues.status': 'manual' } : {}),
                updatedBy: req.currentUser._id,
                updatedAt: new Date(),
              },
            },
          },
        };
      });
      const result = await Member.bulkWrite(ops, { ordered: false });
      totalModified += result.modifiedCount || 0;
    }
    invalidateMemberData();
    res.json({
      message: `${totalModified} मतदाता रिकॉर्ड सफलतापूर्वक अपडेट हुए।`,
      matchedCount: docs.length,
      modifiedCount: totalModified,
    });
  } catch (error) { next(error); }
};

exports.assignPartToVillage = async (req, res, next) => {
  try {
    const { partNumber, village } = req.body;
    if (!partNumber || !village) {
      return res.status(400).json({ message: 'भाग संख्या और गाँव दोनों आवश्यक हैं।' });
    }
    const filter = applyMemberScope(req.currentUser, { partNumber: String(partNumber).trim() });
    const result = await Member.updateMany(filter, { $set: { village: String(village).trim() } });
    res.json({ message: `${result.modifiedCount} मतदाताओं का गाँव ${village} में अपडेट किया गया।` });
  } catch (error) { next(error); }
};

exports.enrichBatch = async (req, res, next) => {
  try {
    const { batch } = req.body;
    if (!Array.isArray(batch) || batch.length === 0) {
      return res.status(400).json({ message: 'Batch array is required' });
    }

    const bulkOps = [];
    for (const item of batch) {
      const epic = normalizeEpic(item.voterId);
      if (!epic || !isValidEpic(epic)) continue;

      const $set = {};
      if (item.caste) {
        $set.caste = item.caste;
      }
      if (item.mobile && item.mobile !== '0' && item.mobile.length >= 10) {
        $set.mobile = item.mobile;
      }

      if (Object.keys($set).length > 0) {
        $set.updatedBy = req.currentUser._id;
        bulkOps.push({
          updateOne: {
            filter: { voterId: epic },
            update: { $set }
          }
        });
      }
    }

    if (bulkOps.length > 0) {
      const result = await Member.bulkWrite(bulkOps, { ordered: false });
      invalidateMemberData();
      return res.json({
        success: true,
        matchedCount: result.matchedCount,
        modifiedCount: result.modifiedCount
      });
    }

    return res.json({ success: true, matchedCount: 0, modifiedCount: 0 });
  } catch (err) {
    next(err);
  }
};

exports.partyAnalytics = async (req, res, next) => {
  try {
    const { groupBy, gramPanchayat, village, partNumber } = req.query;
    const filter = applyMemberScope(req.currentUser, {});
    if (gramPanchayat) filter.gramPanchayat = new RegExp(`^${escapeRegex(gramPanchayat.trim())}$`, 'i');
    if (village) filter.village = new RegExp(`^${escapeRegex(village.trim())}$`, 'i');
    if (partNumber) filter.partNumber = String(partNumber).trim();

    let groupField = '$gramPanchayat';
    if (groupBy === 'village') groupField = '$village';
    else if (groupBy === 'ward') groupField = '$wardNumber';
    else if (groupBy === 'partNumber' || groupBy === 'part') groupField = '$partNumber';

    const congCond = { $in: ['$partyPreference', ['congress', 'Congress', 'CONGRESS', 'inc', 'INC', 'कांग्रेस', 'हाथ']] };
    const bjpCond = { $in: ['$partyPreference', ['bjp', 'BJP', 'बीजेपी', 'भाजपा', 'कमल']] };
    const otherCond = { $in: ['$partyPreference', ['other', 'Other', 'अन्य', 'rld', 'bsp', 'aap']] };
    const votedCond = { $in: ['$voteStatus', ['voted', 'VOTED', 'वोट दिया', 'done']] };

    const pipeline = [
      { $match: filter },
      {
        $group: {
          _id: groupField,
          totalVoters: { $sum: 1 },
          congress: { $sum: { $cond: [congCond, 1, 0] } },
          bjp: { $sum: { $cond: [bjpCond, 1, 0] } },
          other: { $sum: { $cond: [otherCond, 1, 0] } },
          undecided: {
            $sum: {
              $cond: [
                {
                  $or: [
                    { $eq: ['$partyPreference', 'undecided'] },
                    { $eq: ['$partyPreference', ''] },
                    { $eq: ['$partyPreference', null] },
                    { $not: ['$partyPreference'] }
                  ]
                },
                1,
                0
              ]
            }
          },
          voted: { $sum: { $cond: [votedCond, 1, 0] } },
          votedCongress: { $sum: { $cond: [{ $and: [votedCond, congCond] }, 1, 0] } },
          votedBjp: { $sum: { $cond: [{ $and: [votedCond, bjpCond] }, 1, 0] } },
          votedOther: { $sum: { $cond: [{ $and: [votedCond, otherCond] }, 1, 0] } },
          pendingCongress: { $sum: { $cond: [{ $and: [{ $not: [votedCond] }, congCond] }, 1, 0] } },
          pendingBjp: { $sum: { $cond: [{ $and: [{ $not: [votedCond] }, bjpCond] }, 1, 0] } },
        }
      },
      { $sort: { totalVoters: -1 } }
    ];

    const results = await Member.aggregate(pipeline);

    const totals = {
      totalVoters: 0,
      congress: 0,
      bjp: 0,
      other: 0,
      undecided: 0,
      voted: 0,
      votedCongress: 0,
      votedBjp: 0,
      votedOther: 0,
      votedUndecided: 0,
      pendingCongress: 0,
      pendingBjp: 0,
    };

    const breakdown = results.map(r => {
      const vCong = r.votedCongress || 0;
      const vBjp = r.votedBjp || 0;
      const vOther = r.votedOther || 0;
      const vTot = r.voted || 0;
      const vUnd = Math.max(0, vTot - vCong - vBjp - vOther);
      const pCong = r.pendingCongress || 0;
      const pBjp = r.pendingBjp || 0;

      totals.totalVoters += r.totalVoters || 0;
      totals.congress += r.congress || 0;
      totals.bjp += r.bjp || 0;
      totals.other += r.other || 0;
      totals.undecided += r.undecided || 0;
      totals.voted += vTot;
      totals.votedCongress += vCong;
      totals.votedBjp += vBjp;
      totals.votedOther += vOther;
      totals.votedUndecided += vUnd;
      totals.pendingCongress += pCong;
      totals.pendingBjp += pBjp;

      return {
        name: r._id || 'अन्य / अनिर्दिष्ट',
        totalVoters: r.totalVoters,
        congress: r.congress,
        bjp: r.bjp,
        other: r.other,
        undecided: r.undecided,
        voted: vTot,
        votedCongress: vCong,
        votedBjp: vBjp,
        votedOther: vOther,
        votedUndecided: vUnd,
        pendingCongress: pCong,
        pendingBjp: pBjp,
        projectedLead: vCong - vBjp,
        pendingVotes: Math.max(0, r.totalVoters - vTot),
        congressPercent: r.totalVoters > 0 ? Number(((r.congress / r.totalVoters) * 100).toFixed(1)) : 0,
        bjpPercent: r.totalVoters > 0 ? Number(((r.bjp / r.totalVoters) * 100).toFixed(1)) : 0,
        votedPercent: r.totalVoters > 0 ? Number(((vTot / r.totalVoters) * 100).toFixed(1)) : 0,
      };
    });

    res.json({
      breakdown,
      totals: {
        ...totals,
        projectedLead: totals.votedCongress - totals.votedBjp,
        pendingVotes: Math.max(0, totals.totalVoters - totals.voted),
        congressPercent: totals.totalVoters > 0 ? Number(((totals.congress / totals.totalVoters) * 100).toFixed(1)) : 0,
        bjpPercent: totals.totalVoters > 0 ? Number(((totals.bjp / totals.totalVoters) * 100).toFixed(1)) : 0,
        votedPercent: totals.totalVoters > 0 ? Number(((totals.voted / totals.totalVoters) * 100).toFixed(1)) : 0,
      }
    });
  } catch (error) { next(error); }
};

exports.bulkVoteStatus = async (req, res, next) => {
  try {
    const { memberIds, status, partyPreference } = req.body;
    if (!Array.isArray(memberIds) || !memberIds.length) {
      return res.status(400).json({ message: 'मतदाता चुनें।' });
    }
    const rawStatus = String(status || 'voted').trim().toLowerCase();
    const val = ['voted', 'pending', 'absent'].includes(rawStatus) ? rawStatus : 'voted';
    const setObj = {
      voteStatus: val,
      votedAt: val === 'voted' ? new Date() : null,
      votedBy: val === 'voted' ? req.currentUser._id : null,
      updatedBy: req.currentUser._id,
    };
    if (partyPreference && ['congress', 'bjp', 'nota', 'other', 'undecided'].includes(String(partyPreference).trim())) {
      setObj.partyPreference = String(partyPreference).trim();
    }
    const filter = applyMemberScope(req.currentUser, { _id: { $in: memberIds } });
    const result = await Member.updateMany(filter, { $set: setObj });
    invalidateMemberData();
    res.json({
      message: `${result.modifiedCount} मतदाताओं का वोट स्टेटस '${val}' अपडेट किया गया।`,
      modifiedCount: result.modifiedCount,
      voteStatus: val,
    });
  } catch (error) { next(error); }
};

exports.fieldValues = async (req, res, next) => {
  try {
    const { field, limit, tehsil, samiti, simiti, gramPanchayat, panchayat, village, caste, partNumber, part, booth, boothNumber, ward, wardNumber, municipalWard } = req.query;
    const maxLimit = Math.min(Number(limit) || 300, 1000);
    const filter = applyMemberScope(req.currentUser, {});
    if (filter.$or) {
      filter.$and = [...(filter.$and || []), { $or: filter.$or }];
      delete filter.$or;
    }

    const samitiVal = (samiti || simiti || tehsil || '').trim();
    const gpVal = (gramPanchayat || panchayat || '').trim();
    const vilVal = (village || '').trim();
    const casteVal = (caste || '').trim();
    const partVal = (partNumber || part || booth || boothNumber || '').trim();
    const wardVal = (wardNumber || ward || municipalWard || '').trim();

    if (samitiVal && samitiVal !== 'all') {
      filter.$and = [...(filter.$and || []), { tehsil: hindiFlexibleRegex(samitiVal) }];
    }
    if (gpVal && gpVal !== 'all') {
      filter.$and = [...(filter.$and || []), { gramPanchayat: hindiFlexibleRegex(gpVal) }];
    }
    if (vilVal && vilVal !== 'all') {
      filter.$and = [...(filter.$and || []), { village: hindiFlexibleRegex(vilVal) }];
    }
    if (partVal && partVal !== 'all') {
      const parts = partVal.split(',').map((p) => p.trim()).filter(Boolean);
      if (parts.length > 1) {
        filter.$and = [...(filter.$and || []), { partNumber: { $in: parts } }];
      } else if (parts.length === 1) {
        filter.$and = [...(filter.$and || []), { partNumber: parts[0] }];
      }
    }
    if (wardVal && wardVal !== 'all') {
      const rawWard = wardVal.replace(/\D/g, '').trim();
      if (rawWard) {
        const wardRegex = new RegExp(`^(वॉर्ड|वार्ड)\\s*0*${rawWard}$`, 'i');
        filter.$and = [...(filter.$and || []), {
          $or: [
            { wardNumber: rawWard }, { wardNumber: wardRegex },
            { municipalWardNumbers: rawWard }, { municipalWardNumbers: wardRegex },
          ],
        }];
      }
    }
    if (casteVal && casteVal !== 'all') {
      const cReg = new RegExp(getCasteRegex(casteVal), 'i');
      filter.$and = [
        ...(filter.$and || []),
        { $or: [{ caste: cReg }, { subCaste: cReg }] },
      ];
    }
    const subCasteVal = (req.query.subCaste || '').trim();
    if (subCasteVal && subCasteVal !== 'all') {
      filter.$and = [...(filter.$and || []), { subCaste: hindiFlexibleRegex(subCasteVal) }];
    }

    let targetField = String(field || 'village').trim();
    if (['samiti', 'simiti', 'block', 'tehsil'].includes(targetField.toLowerCase())) {
      targetField = 'tehsil';
    } else if (['panchayat', 'gp', 'grampanchayat'].includes(targetField.toLowerCase())) {
      targetField = 'gramPanchayat';
    } else if (['village', 'gaav', 'gram'].includes(targetField.toLowerCase())) {
      targetField = 'village';
    } else if (['booth', 'part', 'partnumber'].includes(targetField.toLowerCase())) {
      targetField = 'partNumber';
    } else if (['ward', 'wardnumber'].includes(targetField.toLowerCase())) {
      targetField = 'wardNumber';
    } else if (['assembly', 'assemblyname'].includes(targetField.toLowerCase())) {
      targetField = 'assemblyName';
    } else if (['caste', 'jati'].includes(targetField.toLowerCase())) {
      targetField = 'caste';
    } else if (['subcaste', 'upjati'].includes(targetField.toLowerCase())) {
      targetField = 'subCaste';
    } else if (['gotra'].includes(targetField.toLowerCase())) {
      targetField = 'gotra';
    }

    const pipeline = [
      {
        $match: {
          $and: [
            filter,
            { [targetField]: { $nin: ['', null, undefined, '0', '-', 'N/A'], $exists: true } },
          ],
        }
      },
      {
        $group: {
          _id: `$${targetField}`,
          count: { $sum: 1 },
          mobileCount: {
            $sum: {
              $cond: [
                { $gt: [{ $strLenCP: { $ifNull: ['$mobile', ''] } }, 0] },
                1,
                0
              ]
            }
          }
        }
      },
      { $sort: { count: -1, _id: 1 } },
      { $limit: maxLimit }
    ];

    const results = await Member.aggregate(pipeline);
    let items = results.map(r => ({
      value: String(r._id).trim(),
      label: String(r._id).trim(),
      count: r.count,
      mobileCount: r.mobileCount
    })).filter(i => i.value.length > 0);

    if (targetField === 'caste') {
      const canonicalMap = new Map();
      for (const it of items) {
        const canonical = normalizeCasteName(it.value);
        if (!canonicalMap.has(canonical)) {
          canonicalMap.set(canonical, {
            value: canonical,
            label: canonical,
            count: it.count,
            mobileCount: it.mobileCount
          });
        } else {
          const exist = canonicalMap.get(canonical);
          exist.count += it.count;
          exist.mobileCount += it.mobileCount;
        }
      }
      items = Array.from(canonicalMap.values()).sort((a, b) => b.count - a.count);
    }

    res.json({ items, count: items.length });
  } catch (error) { next(error); }
};

exports.locationGroups = async (req, res, next) => {
  try {
    const filter = applyMemberScope(req.currentUser, {});
    const groups = await Member.aggregate([
      { $match: filter },
      {
        $group: {
          _id: {
            samiti: { $ifNull: ['$tehsil', ''] },
            gramPanchayat: { $ifNull: ['$gramPanchayat', ''] },
            village: { $ifNull: ['$village', ''] },
          },
          totalVoters: { $sum: 1 },
          mobileCount: {
            $sum: {
              $cond: [
                { $and: [{ $ne: ['$mobile', ''] }, { $ne: ['$mobile', null] }] },
                1,
                0
              ]
            }
          },
          partNumbers: { $addToSet: '$partNumber' },
          wardNumbers: { $addToSet: '$wardNumber' },
        }
      },
      { $sort: { '_id.samiti': 1, '_id.gramPanchayat': 1, '_id.village': 1 } }
    ]);

    res.json({
      groups: groups.map(g => ({
        samiti: g._id.samiti,
        gramPanchayat: g._id.gramPanchayat,
        village: g._id.village,
        totalVoters: g.totalVoters,
        mobileCount: g.mobileCount,
        partNumbers: (g.partNumbers || []).filter(Boolean).sort((a, b) => (Number(a) || 0) - (Number(b) || 0)),
        wardNumbers: (g.wardNumbers || []).filter(Boolean).sort((a, b) => (Number(a) || 0) - (Number(b) || 0)),
      }))
    });
  } catch (error) { next(error); }
};

const _dupSummaryCache = new Map();
exports.duplicateSummary = async (req, res, next) => {
  try {
    const scope = applyMemberScope(req.currentUser, {});
    const cacheKey = JSON.stringify(scope);
    const cached = _dupSummaryCache.get(cacheKey);
    if (cached && (Date.now() - cached.ts) < 60000) {
      return res.json(cached.data);
    }

    const [epicAgg, mobileAgg, serialAgg] = await Promise.all([
      Member.aggregate([
        {
          $match: {
            $and: [
              scope,
              { voterId: { $exists: true, $nin: ['', null] } },
              { voterId: { $not: /^(REV-|TMP-|WARD)/i } },
            ],
          },
        },
        { $group: { _id: '$voterId', count: { $sum: 1 } } },
        { $match: { count: { $gt: 1 } } },
        { $group: { _id: null, groups: { $sum: 1 }, voters: { $sum: '$count' } } },
      ]),
      Member.aggregate([
        {
          $match: {
            $and: [
              scope,
              { mobile: { $exists: true, $nin: ['', null, '0', '-'], $regex: /\d{8,}/ } },
            ],
          },
        },
        { $group: { _id: '$mobile', count: { $sum: 1 } } },
        { $match: { count: { $gt: 1 } } },
        { $group: { _id: null, groups: { $sum: 1 }, voters: { $sum: '$count' } } },
      ]),
      Member.aggregate([
        {
          $match: {
            $and: [
              scope,
              { partNumber: { $exists: true, $nin: ['', null] } },
              { voterSerial: { $exists: true, $nin: ['', null] } },
            ],
          },
        },
        { $group: { _id: { partNumber: '$partNumber', voterSerial: '$voterSerial' }, count: { $sum: 1 } } },
        { $match: { count: { $gt: 1 } } },
        { $group: { _id: null, groups: { $sum: 1 }, voters: { $sum: '$count' } } },
      ]),
    ]);

    const data = {
      duplicateEpicGroups: epicAgg[0]?.groups || 0,
      duplicateEpicVoters: epicAgg[0]?.voters || 0,
      duplicateMobileGroups: mobileAgg[0]?.groups || 0,
      duplicateMobileVoters: mobileAgg[0]?.voters || 0,
      duplicateSerialGroups: serialAgg[0]?.groups || 0,
      duplicateSerialVoters: serialAgg[0]?.voters || 0,
    };
    _dupSummaryCache.set(cacheKey, { ts: Date.now(), data });
    res.json(data);
  } catch (error) { next(error); }
};




