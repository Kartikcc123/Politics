const { validationResult } = require('express-validator');
let bcrypt;
try {
  bcrypt = require('bcrypt');
  if (typeof bcrypt.hash !== 'function') throw new Error('Native bcrypt binding failed');
} catch (_) {
  bcrypt = require('bcryptjs');
}
const jwt = require('jsonwebtoken');
const mongoose = require('mongoose');
const User = require('../models/User');
const Booth = require('../models/Booth');
const Member = require('../models/Member');
const Activity = require('../models/Activity');

const publicUser = (user) => {
  const obj = user.toObject ? user.toObject() : user;
  delete obj.password;
  return obj;
};

const sign = (user) => jwt.sign(
  { user: { id: user._id, role: user.role } },
  process.env.JWT_SECRET || 'change-this-secret',
  { algorithm: 'HS256', expiresIn: process.env.JWT_EXPIRES_IN || '7d' },
);

const throwBadRequest = (message) => {
  const err = new Error(message);
  err.status = 400;
  throw err;
};

const requireBooth = async (assignedBooth) => {
  if (!assignedBooth) throwBadRequest('Booth head requires assignedBooth');
  const booth = await Booth.findById(assignedBooth).populate('ward');
  if (!booth) throwBadRequest('Assigned booth was not found');
  return booth;
};

const normalizeUserPayload = async (body, existingUser) => {
  const data = { ...body };
  delete data.password;
  const role = data.role || existingUser?.role || 'user';
  data.role = role;

  if (data.email) data.email = String(data.email).trim().toLowerCase();
  if (data.phone) data.phone = String(data.phone).trim();
  if (data.name) data.name = String(data.name).trim();

  if (data.assignedBooth && mongoose.Types.ObjectId.isValid(data.assignedBooth)) {
    try {
      const booth = await Booth.findById(data.assignedBooth).populate('ward');
      if (booth) {
        data.assignedBooth = booth._id;
        data.assignedWard = booth.ward?._id || booth.ward;
      }
    } catch (_) {}
  } else if (!data.assignedBooth) {
    data.assignedBooth = undefined;
  }

  if (role === 'admin') {
    data.assignedBooth = undefined;
    data.assignedWard = undefined;
    data.assignedGramPanchayats = [];
    data.assignedVillages = [];
    data.assignedWards = [];
    data.assignedParts = [];
    data.allowedRollType = 'all';
  } else {
    if (data.allowedRollType && ['municipal', 'assembly', 'all'].includes(data.allowedRollType)) {
      data.allowedRollType = String(data.allowedRollType);
    } else if (existingUser?.allowedRollType) {
      data.allowedRollType = existingUser.allowedRollType;
    } else {
      // Default to assembly if booth-part user, otherwise municipal
      const hasParts = Array.isArray(data.assignedParts) && data.assignedParts.length > 0;
      const hasGps = Array.isArray(data.assignedGramPanchayats) && data.assignedGramPanchayats.length > 0;
      data.allowedRollType = (hasParts && !hasGps) ? 'assembly' : 'municipal';
    }
  }

  if (Array.isArray(data.assignedGramPanchayats)) {
    data.assignedGramPanchayats = data.assignedGramPanchayats.filter(Boolean).map(s => String(s).trim());
  }
  if (Array.isArray(data.assignedVillages)) {
    data.assignedVillages = data.assignedVillages.filter(Boolean).map(s => String(s).trim());
  }
  if (Array.isArray(data.assignedWards)) {
    data.assignedWards = data.assignedWards.filter(Boolean).map(s => String(s).trim());
  }
  if (Array.isArray(data.assignedParts)) {
    data.assignedParts = data.assignedParts.filter(Boolean).map(s => String(s).trim());
  }
  if (Array.isArray(data.assignedSamitiWards)) {
    data.assignedSamitiWards = data.assignedSamitiWards.filter(Boolean).map(s => String(s).trim());
  }
  if (data.assignedSamiti) {
    data.assignedSamiti = String(data.assignedSamiti).trim();
  }
  if (data.assignedVoterId) {
    data.assignedVoterId = String(data.assignedVoterId).trim();
  }

  // If user assigned to Samiti Ward(s) and assignedGramPanchayats is empty, populate GPs & villages from hierarchy
  if (Array.isArray(data.assignedSamitiWards) && data.assignedSamitiWards.length > 0) {
    try {
      const hierarchy = require('../config/official_samiti_ward_hierarchy.json');
      const samitiName = data.assignedSamiti || 'रायपुर';
      const samitiData = hierarchy[samitiName];
      if (samitiData && samitiData.wards) {
        const gpsSet = new Set(data.assignedGramPanchayats || []);
        const villagesSet = new Set(data.assignedVillages || []);
        for (const wKey of data.assignedSamitiWards) {
          const wObj = samitiData.wards[wKey];
          if (wObj && wObj.panchayats) {
            for (const [gpName, gpVal] of Object.entries(wObj.panchayats)) {
              gpsSet.add(gpName);
              for (const v of (gpVal.villages || [])) {
                if (v && v.name) villagesSet.add(v.name);
              }
            }
          }
        }
        data.assignedGramPanchayats = Array.from(gpsSet);
        if (villagesSet.size > 0 && (!data.assignedVillages || data.assignedVillages.length === 0)) {
          data.assignedVillages = Array.from(villagesSet);
        }
      }
    } catch (_) {}
  }

  // If municipal Panchayat manager has empty assignedWards, populate all wards of those GPs
  if (role !== 'admin' && data.allowedRollType === 'municipal') {
    if (Array.isArray(data.assignedGramPanchayats) && data.assignedGramPanchayats.length > 0) {
      if (!Array.isArray(data.assignedWards) || data.assignedWards.length === 0) {
        const wardsInGps = await Member.distinct('wardNumber', {
          gramPanchayat: { $in: data.assignedGramPanchayats },
          wardNumber: { $nin: ['', null, 'NO_WARD'] }
        });
        data.assignedWards = wardsInGps.map(String).sort((a,b) => (Number(a)||0) - (Number(b)||0));
      }
    }
  }

  return data;
};

const defaultStats = () => ({
  totalActivities: 0,
  votersCreated: 0,
  votersUpdated: 0,
  votersDeleted: 0,
  mobilesAdded: 0,
  voteStatusMarked: 0,
  favoritesMarked: 0,
  createdByCount: 0,
  updatedByCount: 0,
  boothVoterCount: 0,
});

const userWorkStats = async () => {
  const [activityRows, createdRows, updatedRows, boothRows] = await Promise.all([
    Activity.aggregate([
      { $match: { actor: { $ne: null } } },
      {
        $group: {
          _id: '$actor',
          totalActivities: { $sum: 1 },
          votersCreated: { $sum: { $cond: [{ $eq: ['$action', 'member.created'] }, 1, 0] } },
          votersUpdated: { $sum: { $cond: [{ $in: ['$action', ['member.updated', 'member.edit']] }, 1, 0] } },
          votersDeleted: { $sum: { $cond: [{ $eq: ['$action', 'member.deleted'] }, 1, 0] } },
          mobilesAdded: { $sum: { $cond: [{ $in: ['$action', ['member.mobile', 'member.mobile_added']] }, 1, 0] } },
          voteStatusMarked: { $sum: { $cond: [{ $in: ['$action', ['member.voted', 'member.vote_status', 'member.bulk_vote_status']] }, 1, 0] } },
          favoritesMarked: { $sum: { $cond: [{ $eq: ['$action', 'member.favorite'] }, 1, 0] } },
          lastActivityAt: { $max: '$createdAt' },
        },
      },
    ]),
    Member.aggregate([
      { $match: { createdBy: { $ne: null } } },
      { $group: { _id: '$createdBy', createdByCount: { $sum: 1 } } },
    ]),
    Member.aggregate([
      { $match: { updatedBy: { $ne: null } } },
      { $group: { _id: '$updatedBy', updatedByCount: { $sum: 1 } } },
    ]),
    Member.aggregate([
      { $match: { booth: { $ne: null } } },
      { $group: { _id: '$booth', boothVoterCount: { $sum: 1 } } },
    ]),
  ]);

  const stats = new Map();
  const ensure = (key) => {
    const id = String(key);
    if (!stats.has(id)) stats.set(id, {});
    return stats.get(id);
  };

  activityRows.forEach((row) => {
    const { _id, ...rest } = row;
    Object.assign(ensure(_id), rest);
  });
  createdRows.forEach((row) => {
    ensure(row._id).createdByCount = row.createdByCount;
  });
  updatedRows.forEach((row) => {
    ensure(row._id).updatedByCount = row.updatedByCount;
  });
  boothRows.forEach((row) => {
    ensure(`booth:${row._id}`).boothVoterCount = row.boothVoterCount;
  });

  return stats;
};

const statsForUser = (stats, user) => ({
  ...defaultStats(),
  ...(stats.get(String(user._id)) || {}),
  ...(user.assignedBooth ? stats.get(`booth:${user.assignedBooth._id || user.assignedBooth}`) || {} : {}),
});

exports.register = async (req, res, next) => {
  try {
    const errors = validationResult(req);
    if (!errors.isEmpty()) return res.status(400).json({ errors: errors.array() });
    
    const rawPassword = String(req.body.password || '').trim();
    if (!rawPassword || rawPassword.length < 6) {
      return res.status(400).json({ message: 'पासवर्ड कम से कम 6 अक्षरों का होना चाहिए (Password must be at least 6 characters)' });
    }

    const name = String(req.body.name || '').trim();
    const email = String(req.body.email || '').trim().toLowerCase();
    const phone = String(req.body.phone || '').trim();

    if (!name) return res.status(400).json({ message: 'नाम आवश्यक है (Name is required)' });
    if (!email) return res.status(400).json({ message: 'ईमेल / यूजरनेम आवश्यक है (Email is required)' });

    const data = await normalizeUserPayload(req.body);
    if (data.role === 'admin' && req.currentUser && req.currentUser.role !== 'admin') {
      return res.status(403).json({ message: 'Only admin can create admin users' });
    }

    const exists = await User.findOne({ email });
    if (exists) return res.status(409).json({ message: `उपयोगकर्ता '${email}' पहले से मौजूद है (User already exists)` });

    const hash = await bcrypt.hash(rawPassword, 12);
    const user = await User.create({
      ...data,
      name,
      email,
      phone,
      password: hash,
    });
    const populated = await User.findById(user._id).populate('assignedWard assignedBooth');
    res.status(201).json({ token: sign(user), user: publicUser(populated) });
  } catch (error) {
    next(error);
  }
};

exports.login = async (req, res, next) => {
  try {
    const loginInput = String(req.body.email || req.body.username || req.body.phone || '').trim();
    const password = String(req.body.password || '').trim();
    if (!loginInput || !password) {
      return res.status(400).json({ message: 'लॉगिन आईडी और पासवर्ड आवश्यक हैं।' });
    }

    const cleanPhone = loginInput.replace(/\D/g, '');
    const lower = loginInput.toLowerCase();

    const queryConditions = [
      { email: lower },
      { phone: loginInput },
    ];

    if (cleanPhone.length >= 10) {
      const ten = cleanPhone.slice(-10);
      queryConditions.push(
        { phone: ten },
        { phone: cleanPhone },
        { email: `${ten}@crm.com` },
        { email: `${cleanPhone}@crm.com` }
      );
    } else if (!lower.includes('@')) {
      queryConditions.push({ email: `${lower}@crm.com` });
      queryConditions.push({ assignedVoterId: loginInput.toUpperCase() });
    }

    const user = await User.findOne({ $or: queryConditions })
      .select('+password')
      .populate('assignedWard assignedBooth');

    if (!user || !user.active) return res.status(400).json({ message: 'गलत लॉगिन विवरण (Invalid credentials)' });
    const ok = await bcrypt.compare(password, user.password);
    if (!ok) return res.status(400).json({ message: 'गलत पासवर्ड (Invalid credentials)' });
    res.json({ token: sign(user), user: publicUser(user) });
  } catch (error) {
    next(error);
  }
};

exports.me = async (req, res, next) => {
  try {
    const user = await User.findById(req.currentUser._id).populate('assignedWard assignedBooth');
    res.json(publicUser(user));
  } catch (error) {
    next(error);
  }
};

exports.listUsers = async (req, res, next) => {
  try {
    const [users, stats] = await Promise.all([
      User.find().populate('assignedWard assignedBooth').sort({ createdAt: -1 }),
      userWorkStats(),
    ]);
    res.json(users.map((user) => ({
      ...publicUser(user),
      workStats: statsForUser(stats, user),
    })));
  } catch (error) {
    next(error);
  }
};

exports.updateUser = async (req, res, next) => {
  try {
    const existing = await User.findById(req.params.id);
    if (!existing) return res.status(404).json({ message: 'User not found' });
    const data = await normalizeUserPayload(req.body, existing);
    
    const rawPassword = req.body.password != null ? String(req.body.password).trim() : '';
    if (rawPassword.length >= 6) {
      data.password = await bcrypt.hash(rawPassword, 12);
    } else {
      delete data.password;
    }

    if (data.email) {
      data.email = String(data.email).trim().toLowerCase();
    }

    const user = await User.findByIdAndUpdate(req.params.id, data, { new: true, runValidators: true })
      .populate('assignedWard assignedBooth');
    if (!user) return res.status(404).json({ message: 'User not found' });
    res.json(publicUser(user));
  } catch (error) {
    next(error);
  }
};

exports.userWorkSummary = async (req, res, next) => {
  try {
    const user = await User.findById(req.params.id).populate('assignedWard assignedBooth');
    if (!user) return res.status(404).json({ message: 'User not found' });
    const [
      recentActivities,
      stats,
      memberUpdatedCount,
      memberCreatedCount,
      mobilesAddedCount,
      favoritesMarkedCount,
      votedCount,
    ] = await Promise.all([
      Activity.find({ actor: user._id }).sort({ createdAt: -1 }).limit(100).lean(),
      userWorkStats(),
      Member.countDocuments({ updatedBy: user._id }),
      Member.countDocuments({ createdBy: user._id }),
      Member.countDocuments({ updatedBy: user._id, mobile: { $exists: true, $nin: ['', null] } }),
      Member.countDocuments({ updatedBy: user._id, isFavorite: true }),
      Member.countDocuments({ updatedBy: user._id, voted: { $in: [true, 'true'] } }),
    ]);

    const baseStats = statsForUser(stats, user);
    const votersEdited = Math.max(baseStats.votersUpdated || 0, memberUpdatedCount || 0);
    const votersCreated = Math.max(baseStats.votersCreated || 0, memberCreatedCount || 0);
    const mobilesAdded = Math.max(baseStats.mobilesAdded || 0, mobilesAddedCount || 0);
    const favoritesMarked = Math.max(baseStats.favoritesMarked || 0, favoritesMarkedCount || 0);
    const voteStatusMarked = Math.max(baseStats.voteStatusMarked || 0, votedCount || 0);

    const formattedActivities = recentActivities.map((a) => {
      const details = {
        name: a.after?.name || a.before?.name || '',
        voterId: a.after?.voterId || a.before?.voterId || '',
        mobile: a.after?.mobile || a.before?.mobile || '',
        wardNumber: a.after?.wardNumber || a.before?.wardNumber || '',
        gramPanchayat: a.after?.gramPanchayat || a.before?.gramPanchayat || '',
      };
      return {
        ...a,
        details,
      };
    });

    const unifiedStats = {
      ...baseStats,
      votersEdited,
      votersUpdated: votersEdited,
      votersCreated,
      mobilesAdded,
      favoritesMarked,
      voteStatusMarked,
      recentActivity: formattedActivities,
      recentActivities: formattedActivities,
    };

    res.json({
      user: publicUser(user),
      stats: unifiedStats,
      ...unifiedStats,
      recentActivities: formattedActivities,
      recentActivity: formattedActivities,
    });
  } catch (error) {
    next(error);
  }
};

exports.removeUser = async (req, res, next) => {
  try {
    if (String(req.currentUser?._id || req.currentUser?.id || '') === String(req.params.id)) {
      return res.status(400).json({ message: 'You cannot delete your own user.' });
    }
    const user = await User.findById(req.params.id);
    if (!user) return res.status(404).json({ message: 'User not found' });
    await user.deleteOne();
    res.json({ message: 'Deleted' });
  } catch (error) {
    next(error);
  }
};

exports.hierarchyOptions = async (req, res, next) => {
  try {
    const Member = require('../models/Member');
    const [gps, gpBreakdown, parts, liveAgg] = await Promise.all([
      Member.distinct('gramPanchayat', { gramPanchayat: { $nin: ['', null] }, isDeleted: { $ne: true } }),
      Member.aggregate([
        { $match: { gramPanchayat: { $nin: ['', null] }, isDeleted: { $ne: true } } },
        {
          $group: {
            _id: { gp: '$gramPanchayat', ward: '$wardNumber', village: '$village', part: '$partNumber', tehsil: { $ifNull: ['$panchayatSamiti', '$tehsil'] } },
            count: { $sum: 1 }
          }
        }
      ]),
      Member.distinct('partNumber', { partNumber: { $nin: ['', null] } }),
      Member.aggregate([
        {
          $group: {
            _id: {
              samiti: { $ifNull: ['$panchayatSamiti', '$tehsil'] },
              samitiWard: '$panchayatSamitiWard',
              gp: '$gramPanchayat',
              village: '$village',
            },
            active: { $sum: { $cond: [{ $eq: ['$isDeleted', true] }, 0, 1] } },
            additions: {
              $sum: {
                $cond: [
                  { $and: [{ $ne: ['$isDeleted', true] }, { $eq: ['$supplementType', 'addition'] }] },
                  1,
                  0
                ]
              }
            },
            deletions: { $sum: { $cond: [{ $eq: ['$isDeleted', true] }, 1, 0] } },
          }
        }
      ])
    ]);

    const gpMap = {};
    for (const gp of gps.filter(Boolean).sort()) {
      gpMap[gp] = { name: gp, tehsils: {}, wards: new Set(), wardCounts: {}, villages: new Set(), parts: new Map(), totalVoters: 0 };
    }

    for (const item of gpBreakdown) {
      const gp = item._id.gp;
      if (!gpMap[gp]) gpMap[gp] = { name: gp, tehsils: {}, wards: new Set(), wardCounts: {}, villages: new Set(), parts: new Map(), totalVoters: 0 };
      if (item._id.tehsil && item._id.tehsil.trim()) {
        const t = item._id.tehsil.trim();
        gpMap[gp].tehsils[t] = (gpMap[gp].tehsils[t] || 0) + (item.count || 0);
      }
      if (item._id.ward && item._id.ward !== 'NO_WARD') {
        const wStr = String(item._id.ward).trim();
        if (wStr) {
          gpMap[gp].wards.add(wStr);
          gpMap[gp].wardCounts[wStr] = (gpMap[gp].wardCounts[wStr] || 0) + (item.count || 0);
        }
      }
      if (item._id.village && item._id.village !== 'NO_VILLAGE') gpMap[gp].villages.add(String(item._id.village));
      if (item._id.part) {
        const pStr = String(item._id.part);
        const existing = gpMap[gp].parts.get(pStr) || { partNumber: pStr, voterCount: 0, villages: new Set() };
        existing.voterCount += (item.count || 0);
        if (item._id.village && item._id.village !== 'NO_VILLAGE') existing.villages.add(String(item._id.village));
        gpMap[gp].parts.set(pStr, existing);
      }
      gpMap[gp].totalVoters += (item.count || 0);
    }

    // Official Samiti mapping from VIDHANSHABHA 2028 Excel (official_samiti_ward_hierarchy.json)
    const gpToOfficialSamiti = new Map();
    const normGpKey = (s) => String(s || '').normalize('NFC').trim().replace(/\s+/g, '').replace(/ड़|ड़/g, 'ड').replace(/ढ़|ढ़/g, 'ढ').replace(/़/g, '').replace(/[ंँ]/g, '');
    try {
      const officialHier = require('../config/official_samiti_ward_hierarchy.json');
      for (const [samitiName, sObj] of Object.entries(officialHier || {})) {
        for (const wObj of Object.values(sObj?.wards || {})) {
          for (const gpName of Object.keys(wObj?.panchayats || {})) {
            gpToOfficialSamiti.set(normGpKey(gpName), samitiName);
          }
        }
      }
    } catch (_) {}

    const panchayats = Object.values(gpMap).map(gp => {
      let primaryTehsil = gpToOfficialSamiti.get(normGpKey(gp.name)) || '';
      if (!primaryTehsil) {
        const tehsilEntries = Object.entries(gp.tehsils);
        if (tehsilEntries.length > 0) {
          tehsilEntries.sort((a, b) => b[1] - a[1]);
          primaryTehsil = tehsilEntries[0][0];
        } else {
          primaryTehsil = 'रायपुर';
        }
      }
      return {
        name: gp.name,
        samiti: primaryTehsil,
        tehsil: primaryTehsil,
        totalVoters: gp.totalVoters,
        wards: Array.from(gp.wards).sort((a, b) => (parseInt(a) || 0) - (parseInt(b) || 0)),
        wardCounts: gp.wardCounts || {},
        villages: Array.from(gp.villages).sort(),
        parts: Array.from(gp.parts.values()).map(p => ({
          partNumber: p.partNumber,
          voterCount: p.voterCount,
          villages: Array.from(p.villages)
        })).sort((a, b) => (parseInt(a.partNumber) || 0) - (parseInt(b.partNumber) || 0))
      };
    }).sort((a, b) => a.name.localeCompare(b.name, 'hi-IN'));

    let finalPanchayats = panchayats;
    if (finalPanchayats.length === 0) {
      try {
        const officialHier = require('../config/official_samiti_ward_hierarchy.json');
        const byKey = new Map();
        for (const [samitiName, sObj] of Object.entries(officialHier || {})) {
          for (const wObj of Object.values(sObj?.wards || {})) {
            for (const [gpName, gpObj] of Object.entries(wObj?.panchayats || {})) {
              const key = `${samitiName}::${gpName}`;
              const existing = byKey.get(key) || {
                name: gpName,
                samiti: samitiName,
                tehsil: samitiName,
                totalVoters: gpObj.population || 0,
                wards: Array.from({ length: gpObj.totalWards || 9 }, (_, i) => String(i + 1)),
                wardCounts: {},
                villages: new Set(),
                parts: []
              };
              for (const v of (gpObj.villages || [])) {
                const vName = typeof v === 'string' ? v : v?.name;
                if (vName) existing.villages.add(vName);
              }
              byKey.set(key, existing);
            }
          }
        }
        finalPanchayats = Array.from(byKey.values()).map((x) => ({
          ...x,
          villages: Array.from(x.villages),
        }));
      } catch (_) {}
    }

    const partsSet = new Set(parts.filter(Boolean).map(String));
    for (let i = 1; i <= 315; i++) {
      partsSet.add(String(i));
    }
    const sortedParts = Array.from(partsSet).sort((a, b) => (parseInt(a) || 0) - (parseInt(b) || 0));

    let samitiWardsHierarchy = {};
    try {
      samitiWardsHierarchy = require('../config/official_samiti_ward_hierarchy.json');
    } catch (_) {}

    const liveCounts = {
      totalActive: 0,
      totalAdditions: 0,
      totalDeletions: 0,
      bySamiti: {},
      bySamitiWard: {},
      byGp: {},
      byVillage: {},
    };
    for (const row of liveAgg || []) {
      const active = row.active || 0;
      const additions = row.additions || 0;
      const deletions = row.deletions || 0;
      liveCounts.totalActive += active;
      liveCounts.totalAdditions += additions;
      liveCounts.totalDeletions += deletions;

      const sKey = normGpKey(row._id?.samiti || '');
      const swKey = String(row._id?.samitiWard || '').trim();
      const gKey = normGpKey(row._id?.gp || '');
      const vKey = normGpKey(row._id?.village || '');

      if (sKey) liveCounts.bySamiti[sKey] = (liveCounts.bySamiti[sKey] || 0) + active;
      if (sKey && swKey) {
        const k = `${sKey}::${swKey}`;
        liveCounts.bySamitiWard[k] = (liveCounts.bySamitiWard[k] || 0) + active;
      }
      if (gKey) {
        liveCounts.byGp[gKey] = (liveCounts.byGp[gKey] || 0) + active;
        if (sKey) {
          const sgKey = `${sKey}::${gKey}`;
          liveCounts.byGp[sgKey] = (liveCounts.byGp[sgKey] || 0) + active;
        }
      }
      if (vKey) {
        liveCounts.byVillage[vKey] = (liveCounts.byVillage[vKey] || 0) + active;
        if (sKey) {
          const svKey = `${sKey}::${vKey}`;
          liveCounts.byVillage[svKey] = (liveCounts.byVillage[svKey] || 0) + active;
        }
      }
    }

    res.json({
      samiti: 'रायपुर (सहाड़ा विधानसभा)',
      samitis: ['रायपुर', 'सहाड़ा', 'सुवाणा'],
      panchayats: finalPanchayats,
      parts: sortedParts,
      samitiWards: samitiWardsHierarchy,
      liveCounts
    });
  } catch (error) {
    next(error);
  }
};

