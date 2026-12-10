const fs = require('fs');
const path = require('path');
const mongoose = require('mongoose');
const MediaAsset = require('../models/MediaAsset');
const { getFromS3 } = require('../utils/s3');
const { resolveUploadPublicPath } = require('../utils/uploadPath');

function findLocalVoterImage(key) {
  const raw = String(key || '').trim().replace(/\\/g, '/').replace(/^\/+/, '');
  if (!raw) return null;

  // 1. Direct relative path under /uploads (e.g. voters/..., cards/..., ocr/...)
  const directAbs = resolveUploadPublicPath(`/uploads/${raw.replace(/^uploads\//, '')}`);
  if (directAbs && fs.existsSync(directAbs) && fs.statSync(directAbs).isFile()) {
    return directAbs;
  }

  // 2. Basename lookup across known upload folders
  const cleanKey = path.basename(raw);
  if (!cleanKey) return null;
  const candidates = [cleanKey];
  const stripped = cleanKey.replace(/^\d+-/, '');
  if (stripped && stripped !== cleanKey) candidates.push(stripped);

  const dirs = ['voters', 'cards', 'ocr', ''];
  for (const dir of dirs) {
    for (const name of candidates) {
      const publicPath = dir ? `/uploads/${dir}/${name}` : `/uploads/${name}`;
      const abs = resolveUploadPublicPath(publicPath);
      if (abs && fs.existsSync(abs) && fs.statSync(abs).isFile()) {
        return abs;
      }
    }
  }
  return null;
}

exports.get = async (req, res, next) => {
  try {
    if (!mongoose.isValidObjectId(req.params.id)) {
      return res.status(404).end();
    }
    const asset = await MediaAsset.findById(req.params.id).select('+data');
    if (!asset?.data) return res.status(404).end();
    const data = Buffer.from(asset.data);
    res.set({
      'Content-Type': asset.contentType || 'image/jpeg',
      'Content-Length': data.length,
      'Cache-Control': 'public, max-age=31536000, immutable',
      'X-Content-Type-Options': 'nosniff',
    });
    return res.send(data);
  } catch (error) {
    return next(error);
  }
};

exports.getS3 = async (req, res, next) => {
  try {
    const rawKey = req.params[0] || req.params.key || '';
    const key = decodeURIComponent(rawKey);
    if (!key) return res.status(404).end();

    try {
      const s3Object = await getFromS3(key);
      if (s3Object && s3Object.Body) {
        res.set({
          'Content-Type': s3Object.ContentType || 'image/jpeg',
          'Content-Length': s3Object.ContentLength,
          'Cache-Control': 'public, max-age=31536000, immutable',
        });
        return s3Object.Body.pipe(res);
      }
    } catch (_) {
      // Fall back to local /uploads/voters disk copy if S3 fails (e.g. AllAccessDisabled)
    }

    const localPath = findLocalVoterImage(key);
    if (localPath) {
      res.set('Cache-Control', 'public, max-age=31536000, immutable');
      return res.sendFile(localPath);
    }

    return res.status(404).end();
  } catch (error) {
    return next(error);
  }
};

