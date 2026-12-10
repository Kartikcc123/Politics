const rateLimit = require('express-rate-limit');

const FORBIDDEN_KEY_CHARS = /[\$\.]/;

function sanitizeValue(val, depth = 0) {
  if (depth > 12 || val === null || val === undefined) return val;
  if (Array.isArray(val)) {
    for (let i = 0; i < val.length; i += 1) {
      val[i] = sanitizeValue(val[i], depth + 1);
    }
    return val;
  }
  if (typeof val === 'object' && !(val instanceof Date) && !Buffer.isBuffer(val)) {
    for (const key of Object.keys(val)) {
      if (key.startsWith('$') || key.includes('.')) {
        delete val[key];
      } else {
        val[key] = sanitizeValue(val[key], depth + 1);
      }
    }
  }
  return val;
}

/**
 * Strips MongoDB operator injection keys (`$...`, keys containing `.`)
 * from req.body, req.query, and req.params (OWASP NoSQL Injection Prevention).
 */
function nosqlSanitize(req, res, next) {
  try {
    if (req.body && typeof req.body === 'object') sanitizeValue(req.body);
    if (req.query && typeof req.query === 'object') sanitizeValue(req.query);
    if (req.params && typeof req.params === 'object') sanitizeValue(req.params);
  } catch (_) {}
  next();
}

const loginRateLimiter = rateLimit({
  windowMs: 15 * 60 * 1000,
  max: 25,
  standardHeaders: true,
  legacyHeaders: false,
  message: { message: 'बहुत अधिक लॉगिन प्रयास। कृपया 15 मिनट बाद पुनः प्रयास करें।' },
});

const apiRateLimiter = rateLimit({
  windowMs: 15 * 60 * 1000,
  max: 1500,
  standardHeaders: true,
  legacyHeaders: false,
  skip: (req) => req.path === '/health',
  message: { message: 'बहुत अधिक अनुरोध भेजे गए हैं। कृपया थोड़ी देर बाद प्रयास करें।' },
});

module.exports = {
  nosqlSanitize,
  loginRateLimiter,
  apiRateLimiter,
  FORBIDDEN_KEY_CHARS,
};
