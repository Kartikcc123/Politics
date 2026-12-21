const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn, execFile } = require('child_process');
const { promisify } = require('util');
const execFileAsync = promisify(execFile);
const VALID_EPIC_RE = /^(?:[A-Z]{3}\d{7}|RJ\/\d{2}\/\d{3}\/\d{6})$/;

function normalizeTopStripEpic(rawText) {
  const raw = String(rawText || '').toUpperCase().replace(/[^A-Z0-9/]/g, '');
  if (!raw || raw.length < 9) return '';
  const fixD = (x) => x.replace(/O/g, '0').replace(/[IL]/g, '1').replace(/S/g, '5').replace(/B/g, '8').replace(/Z/g, '2').replace(/G/g, '6');
  const rjMatch = raw.match(/[RFPBK][J1IU]\/?([0-9OILSBZ]{2})\/?([0-9OILSBZ]{3})\/?([0-9OILSBZ]{6})/)
    || raw.match(/\/([0-9OILSBZ]{2})\/([0-9OILSBZ]{3})\/([0-9OILSBZ]{6})/);
  if (rjMatch) {
    const cand = `RJ/${fixD(rjMatch[1])}/${fixD(rjMatch[2])}/${fixD(rjMatch[3])}`;
    if (VALID_EPIC_RE.test(cand)) return cand;
  }
  if (raw.includes('/') || raw.replace(/\//g, '').length >= 12) return '';
  const noSlash = raw.replace(/\//g, '');
  for (let i = 0; i <= noSlash.length - 10; i++) {
    const sub = noSlash.slice(i, i + 10);
    const pfx = sub.slice(0, 3).replace(/0/g, 'O').replace(/1/g, 'I').replace(/5/g, 'S').replace(/8/g, 'B');
    if (!/^[A-Z]{3}$/.test(pfx)) continue;
    const num = fixD(sub.slice(3));
    const cand = pfx + num;
    if (/^[A-Z]{3}\d{7}$/.test(cand)) return cand;
  }
  return '';
}

async function extractEpicFromTopRightFallback(cardPath, directory) {
  const crops = [
    { file: path.join(directory, 'epic1.png'), crop: '48%x24%+51%+0%', psm: '7' },
    { file: path.join(directory, 'epic2.png'), crop: '58%x28%+42%+0%', psm: '6' },
    { file: path.join(directory, 'epic3.png'), crop: '98%x26%+1%+0%', psm: '6' },
  ];
  const tessBin = commandFromEnv('TESSERACT_PATH', 'tesseract');
  for (const c of crops) {
    try {
      await execFileAsync('convert', [
        cardPath, '-crop', c.crop, '+repage', '-resize', '300%',
        '-colorspace', 'Gray', '-contrast-stretch', '1%x1%', '-sharpen', '0x1', c.file,
      ], { timeout: 7000 });
      const { stdout } = await execFileAsync(tessBin, [
        c.file, 'stdout', '-l', 'eng', '--oem', '1', '--psm', c.psm,
        '-c', 'tessedit_char_whitelist=ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/',
      ], { timeout: 7000 });
      const epic = normalizeTopStripEpic(stdout);
      if (epic) return epic;
    } catch (_) {}
  }
  return '';
}
const mongoose = require('mongoose');
const MediaAsset = require('../models/MediaAsset');
const { resolveUploadPublicPath } = require('./uploadPath');
const { getFromS3 } = require('./s3');
const { commandFromEnv, subprocessEnv, pythonCommand } = require('./ocrRuntime');
const { readVoterCardWithGemini } = require('./geminiCardOcr');

const runWorker = (cardPath) => new Promise((resolve, reject) => {
  let settled = false;
  const child = spawn(pythonCommand(), [path.join(__dirname, '../../python/ocr_worker.py')], {
    windowsHide: true,
    env: { ...subprocessEnv(), TESSERACT_PATH: commandFromEnv('TESSERACT_PATH', 'tesseract'), PYTHONIOENCODING: 'utf-8' }
  });
  let stdout = ''; let stderr = '';
  const timer = setTimeout(() => {
    if (!settled) {
      settled = true;
      try { child.kill('SIGKILL'); } catch (_) {}
      reject(new Error('Card OCR worker timed out after 20 seconds.'));
    }
  }, 20000);
  child.stdout.on('data', (chunk) => { stdout += chunk; });
  child.stderr.on('data', (chunk) => { stderr += chunk; });
  child.on('error', (err) => {
    if (!settled) {
      settled = true;
      clearTimeout(timer);
      reject(err);
    }
  });
  child.on('close', (code) => {
    if (!settled) {
      settled = true;
      clearTimeout(timer);
      if (code !== 0) return reject(new Error(stderr || `Card OCR exited with code ${code}`));
      try { return resolve(JSON.parse(stdout)); } catch (error) { return reject(new Error(`Card OCR returned invalid JSON: ${error.message}`)); }
    }
  });
  child.stdin.end(JSON.stringify({ mode: 'single_card', cardPath }));
});

async function resolveCardImage(source, directory) {
  const value = String(source || '').trim();
  if (!value) throw new Error('Saved voter card image path is empty.');

  // 1. Direct file on local disk
  if (fs.existsSync(value) && fs.statSync(value).isFile()) {
    return value;
  }

  // 2. MediaAsset ID: '/media/6aa...', 'http://.../media/6aa...', or raw 24-hex ObjectId
  const mediaMatch = value.match(/(?:^|[/\\])media[/\\]([a-f\d]{24})(?:$|[?#])/i) ||
                     (mongoose.isValidObjectId(value) ? [null, value] : null);
  if (mediaMatch && mongoose.isValidObjectId(mediaMatch[1])) {
    const asset = await MediaAsset.findById(mediaMatch[1]).select('+data contentType');
    if (!asset?.data) throw new Error('Saved voter card image is unavailable in media asset.');
    const target = path.join(directory, /png/i.test(asset.contentType) ? 'card.png' : 'card.jpg');
    fs.writeFileSync(target, Buffer.from(asset.data));
    return target;
  }

  // 3. /uploads/... path (relative or URL)
  const uploadMatch = value.match(/(?:^|[/\\])uploads[/\\]([^?#]+)/i);
  if (uploadMatch) {
    const target = resolveUploadPublicPath('/uploads/' + uploadMatch[1]);
    if (fs.existsSync(target)) return target;
  }

  // 4. Remote HTTP/HTTPS URL
  if (/^https?:\/\//i.test(value)) {
    try {
      const key = decodeURIComponent(new URL(value).pathname.replace(/^\//, ''));
      const object = await getFromS3(key);
      if (object?.Body) {
        const chunks = [];
        for await (const chunk of object.Body) chunks.push(Buffer.from(chunk));
        const target = path.join(directory, /png/i.test(object.ContentType || value) ? 'card.png' : 'card.jpg');
        fs.writeFileSync(target, Buffer.concat(chunks));
        return target;
      }
    } catch (_) {}

    // Fallback to direct HTTP/HTTPS download if S3 SDK fails or permissions restrict GetObject
    try {
      const response = await fetch(value, { signal: AbortSignal.timeout(10000) });
      if (response.ok) {
        const arrayBuffer = await response.arrayBuffer();
        if (arrayBuffer && arrayBuffer.byteLength > 0) {
          const contentType = response.headers.get('content-type') || '';
          const target = path.join(directory, /png/i.test(contentType || value) ? 'card.png' : 'card.jpg');
          fs.writeFileSync(target, Buffer.from(arrayBuffer));
          return target;
        }
      }
    } catch (fetchErr) {
      console.warn(`Direct fetch fallback failed for card image (${value.slice(0, 50)}):`, fetchErr.message);
    }
  }
  throw new Error(`Saved voter card image is unavailable locally (${value.slice(0, 50)}).`);
}

exports.recheckCardOcr = async (source) => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'voter-card-ocr-'));
  try {
    const cardPath = await resolveCardImage(source, directory);
    const size = fs.statSync(cardPath).size;
    if (size < 1 || size > 10 * 1024 * 1024) throw new Error('Saved voter card image has an invalid size.');

    // Priority 1: Gemini Vision (when GEMINI_API_KEY is configured) — 99.9% human-level accuracy on blurry cards!
    if (process.env.GEMINI_API_KEY) {
      try {
        const gem = await readVoterCardWithGemini(cardPath);
        if (gem && (gem.voterId || gem.name)) {
          return gem;
        }
      } catch (gemErr) {
        console.warn('Gemini recheck fallback to Tesseract:', gemErr.message);
      }
    }

    // Priority 2: Offline Tesseract + 300% zoom top-right EPIC fallback
    const workerResult = await runWorker(cardPath);
    const curEpic = String(workerResult?.voterId || '').trim().toUpperCase();
    if (!VALID_EPIC_RE.test(curEpic)) {
      const recoveredEpic = await extractEpicFromTopRightFallback(cardPath, directory);
      if (recoveredEpic) {
        workerResult.voterId = recoveredEpic;
      }
    }
    return workerResult;
  } finally { fs.rmSync(directory, { recursive: true, force: true }); }
};