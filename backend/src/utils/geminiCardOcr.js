const fs = require('fs');

const VALID_EPIC_RE = /^(?:[A-Z]{3}\d{7}|RJ\/\d{2}\/\d{3}\/\d{6})$/;

function normalizeGeminiEpic(raw) {
  let s = String(raw || '').trim().toUpperCase().replace(/\s+/g, '');
  if (VALID_EPIC_RE.test(s)) return s;
  s = s.replace(/[^A-Z0-9/]/g, '');
  if (VALID_EPIC_RE.test(s)) return s;
  const rjM = s.match(/R[J1I]\/?(\d{2})\/?(\d{3})\/?(\d{6})/);
  if (rjM) return `RJ/${rjM[1]}/${rjM[2]}/${rjM[3]}`;
  return '';
}

async function callGeminiEndpoint(url, body) {
  const res = await fetch(url, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(20000),
  });
  if (!res.ok) {
    const errTxt = await res.text().catch(() => '');
    const err = new Error(`Gemini HTTP ${res.status}: ${errTxt.slice(0, 180)}`);
    err.status = res.status;
    throw err;
  }
  return res.json();
}

let _cachedModelName = null;

async function resolveWorkingGeminiModel(apiKey) {
  if (process.env.GEMINI_VISION_MODEL) return process.env.GEMINI_VISION_MODEL.replace(/^models\//, '');
  if (_cachedModelName) return _cachedModelName;
  try {
    const res = await fetch(`https://generativelanguage.googleapis.com/v1beta/models?key=${encodeURIComponent(apiKey)}`, {
      signal: AbortSignal.timeout(10000),
    });
    if (res.ok) {
      const data = await res.json();
      const candidates = (data.models || [])
        .filter((m) => Array.isArray(m.supportedGenerationMethods) && m.supportedGenerationMethods.includes('generateContent'))
        .map((m) => String(m.name || '').replace(/^models\//, ''))
        .filter((n) => /gemini/i.test(n) && /flash/i.test(n) && !/tts|audio|image|embed|live|thinking/i.test(n));
      // Prefer newest flash-lite or flash (sorted descending by version number)
      candidates.sort((a, b) => b.localeCompare(a));
      const preferred = candidates.find((n) => /3\.5-flash-lite/i.test(n))
        || candidates.find((n) => /3\.\d-flash/i.test(n))
        || candidates.find((n) => /flash-lite/i.test(n))
        || candidates[0];
      if (preferred) {
        _cachedModelName = preferred;
        console.log('[geminiCardOcr] Auto-selected active Gemini Vision model:', _cachedModelName);
        return _cachedModelName;
      }
    }
  } catch (_) {}
  return 'gemini-2.5-flash';
}

/**
 * Reads an Indian ECI voter card image using Gemini Flash Vision (auto-discovers active model).
 * Never throws on missing key — returns null cleanly so Tesseract fallback runs seamlessly.
 */
exports.readVoterCardWithGemini = async (cardPath, apiKeyOverride = '') => {
  const apiKey = String(apiKeyOverride || process.env.GEMINI_API_KEY || '').trim();
  if (!apiKey || !cardPath || !fs.existsSync(cardPath)) return null;

  const mimeType = /\.png$/i.test(cardPath) ? 'image/png' : 'image/jpeg';
  const base64Data = fs.readFileSync(cardPath).toString('base64');

  const prompt = [
    'Read this Indian Election Commission (ECI) Hindi voter card image carefully.',
    'Return ONLY a compact JSON object with these exact keys:',
    '{"voterId":"","voterSerial":"","name":"","guardianName":"","relationType":"","houseNumber":"","age":0,"gender":""}',
    'Rules:',
    '- voterId: Exact top-right EPIC number (e.g. SNE1952142, KDY1254976, MBY..., LKD..., or old format RJ/20/153/744403). Keep slashes in RJ/20/... format. Do NOT guess if completely illegible.',
    '- voterSerial: Boxed serial number at top-left (digits only).',
    '- name: Voter name in exact Devanagari Hindi (without "निर्वाचक का नाम :" label).',
    '- guardianName: Father/Husband/Mother name in exact Devanagari Hindi (without "पिता/पति का नाम :" label).',
    '- relationType: "father", "husband", or "mother".',
    '- houseNumber: House number (ASCII digits/letters, without "गृह संख्या :" label).',
    '- age: Integer between 18 and 115, or 0 if illegible.',
    '- gender: "male", "female", or "other".',
  ].join('\n');

  const payload = {
    contents: [
      {
        role: 'user',
        parts: [
          { text: prompt },
          { inlineData: { mimeType, data: base64Data } },
        ],
      },
    ],
    generationConfig: {
      temperature: 0,
      responseMimeType: 'application/json',
    },
  };

  const model = await resolveWorkingGeminiModel(apiKey);
  const url = `https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent?key=${encodeURIComponent(apiKey)}`;
  const jsonResp = await callGeminiEndpoint(url, payload);
  if (!jsonResp) return null;

  const text = jsonResp?.candidates?.[0]?.content?.parts?.[0]?.text || '';
  const match = text.match(/\{[\s\S]*\}/);
  if (!match) return null;

  const parsed = JSON.parse(match[0]);
  const epic = normalizeGeminiEpic(parsed.voterId);
  const ageNum = parseInt(parsed.age, 10);
  const gRaw = String(parsed.gender || '').toLowerCase().trim();
  const gender = gRaw.includes('fem') || gRaw.includes('महिला')
    ? 'female'
    : (gRaw.includes('male') || gRaw.includes('पुरुष') ? 'male' : (gRaw === 'other' ? 'other' : ''));

  return {
    voterId: epic,
    voterSerial: String(parsed.voterSerial || '').replace(/\D/g, ''),
    name: String(parsed.name || '').trim(),
    guardianName: String(parsed.guardianName || '').trim(),
    relationType: ['father', 'husband', 'mother'].includes(String(parsed.relationType || '').toLowerCase())
      ? String(parsed.relationType).toLowerCase()
      : '',
    houseNumber: String(parsed.houseNumber || '').trim(),
    age: (Number.isInteger(ageNum) && ageNum >= 18 && ageNum <= 115) ? ageNum : undefined,
    gender,
    confidence: 0.98,
    validationPassed: Boolean(epic && parsed.name),
    provider: 'gemini-2.5-flash',
  };
};
