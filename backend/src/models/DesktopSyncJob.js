const mongoose = require('mongoose');

const DesktopSyncJobSchema = new mongoose.Schema({
  folderPath: { type: String, required: true, trim: true },
  partsFilter: { type: String, default: 'all', trim: true },
  status: {
    type: String,
    enum: ['queued', 'running', 'completed', 'failed', 'cancelled'],
    default: 'queued',
    index: true,
  },
  totalFiles: { type: Number, default: 0 },
  currentFileIndex: { type: Number, default: 0 },
  currentFile: { type: String, default: '' },
  currentPage: { type: Number, default: 0 },
  totalPages: { type: Number, default: 0 },
  totalSynced: { type: Number, default: 0 },
  message: { type: String, default: 'Desktop वर्कर की प्रतीक्षा में…' },
  workerName: { type: String, default: '' },
  heartbeatAt: { type: Date, default: null },
  createdBy: { type: mongoose.Schema.Types.ObjectId, ref: 'User', default: null },
}, { timestamps: true });

module.exports = mongoose.model('DesktopSyncJob', DesktopSyncJobSchema);
