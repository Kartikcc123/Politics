const router = require('express').Router();
const auth = require('../middleware/auth');
const upload = require('../middleware/upload');
const controller = require('../controllers/calendarEventController');

router.use(auth);
router.get('/', controller.list);
router.post('/', upload.single('photo'), controller.create);
router.put('/:id', upload.single('photo'), controller.update);
router.delete('/:id', controller.remove);

module.exports = router;
