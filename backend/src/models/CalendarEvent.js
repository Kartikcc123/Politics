const mongoose = require('mongoose');

const calendarEventSchema = new mongoose.Schema(
  {
    title: { type: String, required: true, trim: true },
    category: {
      type: String,
      trim: true,
      default: 'अन्य',
    },
    // Stored as YYYY-MM-DD (IST local date) so dates never shift across timezones
    date: {
      type: String,
      required: true,
      trim: true,
      index: true,
    },
    time: { type: String, trim: true, default: '' },
    location: { type: String, trim: true, default: '' },
    contactName: { type: String, trim: true, default: '' },
    contactPhone: { type: String, trim: true, default: '' },
    description: { type: String, trim: true, default: '' },
    imageUrl: { type: String, trim: true, default: '' },
    colorHex: { type: String, trim: true, default: '#2563EB' },
    reminderEnabled: { type: Boolean, default: true },
    status: {
      type: String,
      enum: ['scheduled', 'completed', 'cancelled'],
      default: 'scheduled',
    },
    createdBy: { type: mongoose.Schema.Types.ObjectId, ref: 'User' },
  },
  { timestamps: true },
);

calendarEventSchema.index({ date: 1, time: 1 });
calendarEventSchema.index({ status: 1, date: 1 });

module.exports = mongoose.model('CalendarEvent', calendarEventSchema);
