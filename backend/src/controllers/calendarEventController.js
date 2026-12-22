const CalendarEvent = require('../models/CalendarEvent');

function getIstDateString(offsetDays = 0) {
  const now = new Date();
  const istMs = now.getTime() + 5.5 * 60 * 60 * 1000 + offsetDays * 24 * 60 * 60 * 1000;
  const d = new Date(istMs);
  const y = d.getUTCFullYear();
  const m = String(d.getUTCMonth() + 1).padStart(2, '0');
  const day = String(d.getUTCDate()).padStart(2, '0');
  return `${y}-${m}-${day}`;
}

function normalizeBool(val, fallback = true) {
  if (typeof val === 'boolean') return val;
  if (typeof val === 'string') {
    const lower = val.trim().toLowerCase();
    if (lower === 'true' || lower === '1') return true;
    if (lower === 'false' || lower === '0') return false;
  }
  return fallback;
}

exports.getIstDateString = getIstDateString;

exports.list = async (req, res, next) => {
  try {
    const { month, date, upcoming, category, q, status } = req.query;
    const filter = {};

    if (date && /^\d{4}-\d{2}-\d{2}$/.test(String(date).trim())) {
      filter.date = String(date).trim();
    } else if (month && /^\d{4}-\d{2}$/.test(String(month).trim())) {
      filter.date = { $regex: `^${String(month).trim()}-` };
    } else if (String(upcoming || '').toLowerCase() === 'true') {
      filter.date = { $gte: getIstDateString(0) };
      filter.status = { $ne: 'cancelled' };
    }

    if (category && String(category).trim() && String(category).trim() !== 'all') {
      filter.category = String(category).trim();
    }
    if (status && String(status).trim()) {
      filter.status = String(status).trim();
    }
    if (q && String(q).trim()) {
      const rx = new RegExp(String(q).trim().replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'i');
      filter.$or = [
        { title: rx },
        { location: rx },
        { description: rx },
        { contactName: rx },
        { contactPhone: rx },
        { category: rx },
      ];
    }

    const items = await CalendarEvent.find(filter)
      .sort({ date: 1, time: 1, createdAt: -1 })
      .populate('createdBy', 'name role')
      .lean();

    res.json({
      items,
      count: items.length,
      today: getIstDateString(0),
    });
  } catch (err) {
    next(err);
  }
};

exports.create = async (req, res, next) => {
  try {
    const body = req.body || {};
    const title = String(body.title || '').trim();
    const date = String(body.date || '').trim();
    if (!title) {
      return res.status(400).json({ message: 'कृपया कार्यक्रम का नाम (Title) लिखें।' });
    }
    if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) {
      return res.status(400).json({ message: 'कृपया सही तारीख चुनें (YYYY-MM-DD)।' });
    }

    const imageUrl = req.file
      ? `/uploads/${req.file.filename}`
      : String(body.imageUrl || '').trim();

    const doc = await CalendarEvent.create({
      title,
      category: String(body.category || 'अन्य').trim() || 'अन्य',
      date,
      time: String(body.time || '').trim(),
      location: String(body.location || '').trim(),
      contactName: String(body.contactName || '').trim(),
      contactPhone: String(body.contactPhone || '').trim(),
      description: String(body.description || '').trim(),
      imageUrl,
      colorHex: String(body.colorHex || '#2563EB').trim() || '#2563EB',
      reminderEnabled: normalizeBool(body.reminderEnabled, true),
      status: ['scheduled', 'completed', 'cancelled'].includes(String(body.status || ''))
        ? String(body.status)
        : 'scheduled',
      createdBy: req.currentUser?._id,
    });

    res.status(201).json({ event: doc });
  } catch (err) {
    next(err);
  }
};

exports.update = async (req, res, next) => {
  try {
    const existing = await CalendarEvent.findById(req.params.id);
    if (!existing) {
      return res.status(404).json({ message: 'कार्यक्रम नहीं मिला।' });
    }

    const body = req.body || {};
    if (body.title !== undefined) existing.title = String(body.title).trim();
    if (body.category !== undefined) existing.category = String(body.category).trim() || 'अन्य';
    if (body.date !== undefined && /^\d{4}-\d{2}-\d{2}$/.test(String(body.date).trim())) {
      existing.date = String(body.date).trim();
    }
    if (body.time !== undefined) existing.time = String(body.time).trim();
    if (body.location !== undefined) existing.location = String(body.location).trim();
    if (body.contactName !== undefined) existing.contactName = String(body.contactName).trim();
    if (body.contactPhone !== undefined) existing.contactPhone = String(body.contactPhone).trim();
    if (body.description !== undefined) existing.description = String(body.description).trim();
    if (body.colorHex !== undefined) existing.colorHex = String(body.colorHex).trim() || '#2563EB';
    if (body.reminderEnabled !== undefined) {
      existing.reminderEnabled = normalizeBool(body.reminderEnabled, existing.reminderEnabled);
    }
    if (body.status !== undefined && ['scheduled', 'completed', 'cancelled'].includes(String(body.status))) {
      existing.status = String(body.status);
    }

    if (req.file) {
      existing.imageUrl = `/uploads/${req.file.filename}`;
    } else if (String(body.removeImage || '').toLowerCase() === 'true') {
      existing.imageUrl = '';
    } else if (body.imageUrl !== undefined) {
      existing.imageUrl = String(body.imageUrl).trim();
    }

    await existing.save();
    res.json({ event: existing });
  } catch (err) {
    next(err);
  }
};

exports.remove = async (req, res, next) => {
  try {
    const deleted = await CalendarEvent.findByIdAndDelete(req.params.id);
    if (!deleted) {
      return res.status(404).json({ message: 'कार्यक्रम नहीं मिला।' });
    }
    res.json({ ok: true, id: req.params.id });
  } catch (err) {
    next(err);
  }
};
