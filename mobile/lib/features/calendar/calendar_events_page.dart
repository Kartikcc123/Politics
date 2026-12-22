import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/contact_actions.dart';
import '../../core/theme.dart';
import '../../widgets/voice_search_field.dart';

class CalendarEventsPage extends StatefulWidget {
  const CalendarEventsPage({super.key});

  @override
  State<CalendarEventsPage> createState() => _CalendarEventsPageState();
}

class _CalendarEventsPageState extends State<CalendarEventsPage> {
  static const List<String> _monthNamesHi = [
    'जनवरी',
    'फरवरी',
    'मार्च',
    'अप्रैल',
    'मई',
    'जून',
    'जुलाई',
    'अगस्त',
    'सितंबर',
    'अक्टूबर',
    'नवंबर',
    'दिसंबर',
  ];

  static const List<String> _weekdayShortHi = [
    'रवि',
    'सोम',
    'मंगल',
    'बुध',
    'गुरु',
    'शुक्र',
    'शनि',
  ];

  static const List<_EventCategory> _categories = [
    _EventCategory('रैली / सभा', '#DC2626', Icons.campaign_rounded),
    _EventCategory('जनसंपर्क', '#2563EB', Icons.groups_rounded),
    _EventCategory('बैठक', '#7C3AED', Icons.meeting_room_rounded),
    _EventCategory('विवाह / निमंत्रण', '#DB2777', Icons.celebration_rounded),
    _EventCategory('शोक सभा', '#475569', Icons.spa_rounded),
    _EventCategory('त्यौहार / उत्सव', '#EA580C', Icons.festival_rounded),
    _EventCategory('अन्य', '#0D9488', Icons.event_note_rounded),
  ];

  late DateTime _focusedMonth;
  late DateTime _selectedDate;
  bool _loading = true;
  String? _error;
  String _categoryFilter = 'all';
  final _searchCtrl = TextEditingController();

  List<Map<String, dynamic>> _monthEvents = [];
  List<Map<String, dynamic>> _upcomingEvents = [];

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _focusedMonth = DateTime(now.year, now.month, 1);
    _selectedDate = DateTime(now.year, now.month, now.day);
    _loadEvents();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  static String _fmtDate(DateTime d) {
    final y = d.year.toString().padLeft(4, '0');
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '$y-$m-$day';
  }

  static String _fmtMonth(DateTime d) {
    final y = d.year.toString().padLeft(4, '0');
    final m = d.month.toString().padLeft(2, '0');
    return '$y-$m';
  }

  static String _fmtReadableDate(DateTime d) {
    final wd = _weekdayShortHi[d.weekday % 7];
    return '$wd, ${d.day} ${_monthNamesHi[d.month - 1]} ${d.year}';
  }

  static Color _hexColor(String? hex, {Color fallback = blue}) {
    final clean = (hex ?? '').replaceAll('#', '').trim();
    if (clean.length == 6) {
      final val = int.tryParse('FF$clean', radix: 16);
      if (val != null) return Color(val);
    }
    return fallback;
  }

  static _EventCategory _categoryMeta(String? name) {
    final target = (name ?? '').trim();
    for (final c in _categories) {
      if (c.label == target) return c;
    }
    return _categories.last;
  }

  String _fullImageUrl(String? rel) {
    final path = (rel ?? '').trim();
    if (path.isEmpty) return '';
    if (path.startsWith('http://') || path.startsWith('https://')) return path;
    return '${api.baseUrl}${path.startsWith('/') ? '' : '/'}$path';
  }

  Future<void> _loadEvents() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final query = <String, String?>{
        'month': _fmtMonth(_focusedMonth),
        if (_categoryFilter != 'all') 'category': _categoryFilter,
        if (_searchCtrl.text.trim().isNotEmpty) 'q': _searchCtrl.text.trim(),
      };
      final results = await Future.wait([
        api.getQuery('/api/calendar-events', query),
        api.getQuery('/api/calendar-events', {'upcoming': 'true'}),
      ]);
      if (!mounted) return;
      final monthRaw = results[0]['items'] ?? results[0]['data'];
      final upRaw = results[1]['items'] ?? results[1]['data'];
      setState(() {
        _monthEvents = (monthRaw is List ? monthRaw : const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _upcomingEvents = (upRaw is List ? upRaw : const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .take(12)
            .toList();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  Map<String, List<Map<String, dynamic>>> get _eventsByDate {
    final map = <String, List<Map<String, dynamic>>>{};
    for (final ev in _monthEvents) {
      final key = '${ev['date'] ?? ''}'.trim();
      if (key.isEmpty) continue;
      map.putIfAbsent(key, () => []).add(ev);
    }
    return map;
  }

  void _changeMonth(int delta) {
    setState(() {
      _focusedMonth = DateTime(_focusedMonth.year, _focusedMonth.month + delta, 1);
    });
    _loadEvents();
  }

  void _jumpToToday() {
    final now = DateTime.now();
    setState(() {
      _focusedMonth = DateTime(now.year, now.month, 1);
      _selectedDate = DateTime(now.year, now.month, now.day);
    });
    _loadEvents();
  }

  void _openImageViewer(String url, String title) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(16),
        child: Stack(
          children: [
            InteractiveViewer(
              minScale: 0.6,
              maxScale: 4.0,
              child: Center(
                child: Image.network(
                  url,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const Padding(
                    padding: EdgeInsets.all(32),
                    child: Text(
                      'इमेज लोड नहीं हो सकी।',
                      style: TextStyle(color: Colors.white),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 8,
              left: 12,
              right: 48,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                  fontSize: 15,
                  shadows: [Shadow(color: Colors.black, blurRadius: 8)],
                ),
              ),
            ),
            Positioned(
              top: 4,
              right: 4,
              child: IconButton(
                onPressed: () => Navigator.pop(ctx),
                icon: const Icon(Icons.close_rounded, color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openEventEditor({Map<String, dynamic>? existing}) async {
    final isEdit = existing != null;
    final titleCtrl = TextEditingController(text: '${existing?['title'] ?? ''}');
    final locationCtrl =
        TextEditingController(text: '${existing?['location'] ?? ''}');
    final contactNameCtrl =
        TextEditingController(text: '${existing?['contactName'] ?? ''}');
    final contactPhoneCtrl =
        TextEditingController(text: '${existing?['contactPhone'] ?? ''}');
    final descCtrl =
        TextEditingController(text: '${existing?['description'] ?? ''}');
    final timeCtrl = TextEditingController(text: '${existing?['time'] ?? ''}');

    DateTime pickedDate = _selectedDate;
    if (existing != null && '${existing['date'] ?? ''}'.length == 10) {
      pickedDate = DateTime.tryParse('${existing['date']}') ?? _selectedDate;
    }

    String selectedCategory = '${existing?['category'] ?? 'जनसंपर्क'}';
    if (!_categories.any((c) => c.label == selectedCategory)) {
      selectedCategory = 'अन्य';
    }
    bool reminderEnabled = existing?['reminderEnabled'] != false;
    String status = '${existing?['status'] ?? 'scheduled'}';
    String existingImageUrl = '${existing?['imageUrl'] ?? ''}';
    bool removeExistingImage = false;
    Uint8List? pickedImageBytes;
    String? pickedImageName;
    bool saving = false;

    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          Future<void> pickDate() async {
            final res = await showDatePicker(
              context: ctx,
              initialDate: pickedDate,
              firstDate: DateTime(2020),
              lastDate: DateTime(2035),
            );
            if (res != null) {
              setDlg(() => pickedDate = res);
            }
          }

          Future<void> pickTime() async {
            final res = await showTimePicker(
              context: ctx,
              initialTime: TimeOfDay.now(),
            );
            if (res != null && ctx.mounted) {
              setDlg(() => timeCtrl.text = res.format(ctx));
            }
          }

          Future<void> pickInvitationImage() async {
            final res = await FilePicker.platform.pickFiles(
              type: FileType.image,
              withData: true,
            );
            if (res == null || res.files.isEmpty) return;
            final f = res.files.first;
            if (f.bytes == null) return;
            setDlg(() {
              pickedImageBytes = f.bytes;
              pickedImageName = f.name;
              removeExistingImage = false;
            });
          }

          Future<void> submit() async {
            final title = titleCtrl.text.trim();
            if (title.isEmpty) {
              ScaffoldMessenger.of(ctx).showSnackBar(
                const SnackBar(content: Text('कृपया कार्यक्रम का नाम लिखें।')),
              );
              return;
            }
            setDlg(() => saving = true);
            try {
              final cat = _categoryMeta(selectedCategory);
              final fields = <String, String>{
                'title': title,
                'category': selectedCategory,
                'date': _fmtDate(pickedDate),
                'time': timeCtrl.text.trim(),
                'location': locationCtrl.text.trim(),
                'contactName': contactNameCtrl.text.trim(),
                'contactPhone': contactPhoneCtrl.text.trim(),
                'description': descCtrl.text.trim(),
                'colorHex': cat.colorHex,
                'reminderEnabled': reminderEnabled ? 'true' : 'false',
                'status': status,
                if (removeExistingImage) 'removeImage': 'true',
              };

              final endpoint = isEdit
                  ? '/api/calendar-events/${existing['_id']}'
                  : '/api/calendar-events';

              if (pickedImageBytes != null && pickedImageName != null) {
                await api.uploadFile(
                  endpoint,
                  method: isEdit ? 'PUT' : 'POST',
                  filename: pickedImageName!,
                  fileField: 'photo',
                  bytes: pickedImageBytes,
                  fields: fields,
                );
              } else if (isEdit) {
                await api.put(endpoint, {
                  ...fields,
                  'reminderEnabled': reminderEnabled,
                });
              } else {
                await api.post(endpoint, {
                  ...fields,
                  'reminderEnabled': reminderEnabled,
                });
              }

              api.notifyDataChanged();
              if (ctx.mounted) Navigator.pop(ctx, true);
            } catch (e) {
              setDlg(() => saving = false);
              if (ctx.mounted) {
                ScaffoldMessenger.of(ctx).showSnackBar(
                  SnackBar(content: Text('सेव करने में त्रुटि: $e')),
                );
              }
            }
          }

          return AlertDialog(
            title: Row(
              children: [
                const Icon(Icons.event_available_rounded, color: blue),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isEdit ? 'कार्यक्रम एडिट करें' : 'नया कार्यक्रम जोड़ें',
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w900,
                      color: navy,
                    ),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 520,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      controller: titleCtrl,
                      autofocus: !isEdit,
                      decoration: InputDecoration(
                        labelText: 'कार्यक्रम का नाम * (जैसे: ग्राम सभा, विवाह निमंत्रण)',
                        border: const OutlineInputBorder(),
                        suffixIcon: VoiceMicSuffix(
                          controller: titleCtrl,
                          onChanged: (_) => setDlg(() {}),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'श्रेणी (Category)',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: navy),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: _categories.map((cat) {
                        final selected = selectedCategory == cat.label;
                        final col = _hexColor(cat.colorHex);
                        return ChoiceChip(
                          avatar: Icon(cat.icon,
                              size: 16, color: selected ? Colors.white : col),
                          label: Text(cat.label),
                          selected: selected,
                          selectedColor: col,
                          labelStyle: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: selected ? Colors.white : navy,
                          ),
                          onSelected: (_) =>
                              setDlg(() => selectedCategory = cat.label),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: InkWell(
                            onTap: pickDate,
                            borderRadius: BorderRadius.circular(10),
                            child: InputDecorator(
                              decoration: const InputDecoration(
                                labelText: 'तारीख *',
                                border: OutlineInputBorder(),
                                prefixIcon: Icon(Icons.calendar_today_rounded,
                                    size: 18),
                                isDense: true,
                              ),
                              child: Text(
                                _fmtReadableDate(pickedDate),
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700, fontSize: 13),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: timeCtrl,
                            readOnly: false,
                            decoration: InputDecoration(
                              labelText: 'समय (Time)',
                              hintText: '10:30 AM',
                              border: const OutlineInputBorder(),
                              isDense: true,
                              suffixIcon: IconButton(
                                tooltip: 'समय चुनें',
                                icon: const Icon(Icons.access_time_rounded,
                                    size: 18),
                                onPressed: pickTime,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: locationCtrl,
                      decoration: InputDecoration(
                        labelText: 'स्थान / गाँव / पता',
                        prefixIcon: const Icon(Icons.location_on_outlined,
                            size: 19),
                        border: const OutlineInputBorder(),
                        isDense: true,
                        suffixIcon: VoiceMicSuffix(
                          controller: locationCtrl,
                          onChanged: (_) => setDlg(() {}),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: contactNameCtrl,
                            decoration: const InputDecoration(
                              labelText: 'आयोजक / संपर्क व्यक्ति',
                              prefixIcon: Icon(Icons.person_outline, size: 18),
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: contactPhoneCtrl,
                            keyboardType: TextInputType.phone,
                            decoration: const InputDecoration(
                              labelText: 'मोबाइल नंबर',
                              prefixIcon: Icon(Icons.phone_outlined, size: 18),
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: descCtrl,
                      maxLines: 3,
                      decoration: InputDecoration(
                        labelText: 'विस्तृत विवरण / नोट्स',
                        border: const OutlineInputBorder(),
                        suffixIcon: VoiceMicSuffix(
                          controller: descCtrl,
                          onChanged: (_) => setDlg(() {}),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    // Invitation Card / Event Photo Picker
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xfff8fafc),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.image_outlined,
                                  color: blue, size: 19),
                              const SizedBox(width: 6),
                              const Expanded(
                                child: Text(
                                  'निमंत्रण कार्ड / कार्यक्रम फोटो',
                                  style: TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 12.5,
                                      color: navy),
                                ),
                              ),
                              FilledButton.tonalIcon(
                                onPressed: pickInvitationImage,
                                icon: const Icon(Icons.add_photo_alternate_rounded,
                                    size: 17),
                                label: Text(pickedImageBytes != null ||
                                        (existingImageUrl.isNotEmpty &&
                                            !removeExistingImage)
                                    ? 'बदलें'
                                    : 'इमेज चुनें'),
                              ),
                            ],
                          ),
                          if (pickedImageBytes != null) ...[
                            const SizedBox(height: 8),
                            Stack(
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(10),
                                  child: Image.memory(
                                    pickedImageBytes!,
                                    height: 150,
                                    width: double.infinity,
                                    fit: BoxFit.cover,
                                  ),
                                ),
                                Positioned(
                                  top: 6,
                                  right: 6,
                                  child: CircleAvatar(
                                    radius: 14,
                                    backgroundColor: Colors.black54,
                                    child: IconButton(
                                      padding: EdgeInsets.zero,
                                      icon: const Icon(Icons.close,
                                          size: 16, color: Colors.white),
                                      onPressed: () => setDlg(() {
                                        pickedImageBytes = null;
                                        pickedImageName = null;
                                      }),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ] else if (existingImageUrl.isNotEmpty &&
                              !removeExistingImage) ...[
                            const SizedBox(height: 8),
                            Stack(
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(10),
                                  child: Image.network(
                                    _fullImageUrl(existingImageUrl),
                                    height: 150,
                                    width: double.infinity,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) =>
                                        const SizedBox.shrink(),
                                  ),
                                ),
                                Positioned(
                                  top: 6,
                                  right: 6,
                                  child: CircleAvatar(
                                    radius: 14,
                                    backgroundColor: Colors.black54,
                                    child: IconButton(
                                      padding: EdgeInsets.zero,
                                      icon: const Icon(Icons.delete_outline,
                                          size: 16, color: Colors.white),
                                      onPressed: () => setDlg(
                                          () => removeExistingImage = true),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: reminderEnabled,
                      onChanged: (v) => setDlg(() => reminderEnabled = v),
                      title: const Text(
                        '🔔 नोटिफिकेशन / रिमाइंडर चालू रखें',
                        style: TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w800),
                      ),
                      subtitle: const Text(
                        'कार्यक्रम वाले दिन ऐप की घंटी (Notification) में दिखेगा',
                        style: TextStyle(fontSize: 11),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(ctx, false),
                child: const Text('रद्द करें'),
              ),
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: blue),
                onPressed: saving ? null : submit,
                icon: saving
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.save_rounded, size: 18),
                label: Text(saving ? 'सेव हो रहा है...' : 'सेव करें'),
              ),
            ],
          );
        },
      ),
    );

    titleCtrl.dispose();
    locationCtrl.dispose();
    contactNameCtrl.dispose();
    contactPhoneCtrl.dispose();
    descCtrl.dispose();
    timeCtrl.dispose();

    if (saved == true && mounted) {
      setState(() {
        _selectedDate = DateTime(pickedDate.year, pickedDate.month, pickedDate.day);
        _focusedMonth = DateTime(pickedDate.year, pickedDate.month, 1);
      });
      await _loadEvents();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: green,
            content: Text(
              isEdit
                  ? '✅ कार्यक्रम अपडेट हो गया!'
                  : '✅ नया कार्यक्रम कैलेंडर में सेव हो गया!',
            ),
          ),
        );
      }
    }
  }

  Future<void> _deleteEvent(Map<String, dynamic> ev) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('कार्यक्रम हटाएं?'),
        content: Text('क्या आप "${ev['title'] ?? ''}" को कैलेंडर से हटाना चाहते हैं?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('रद्द करें'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: rose),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('हटाएं'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await api.delete('/api/calendar-events/${ev['_id']}');
      api.notifyDataChanged();
      await _loadEvents();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('कार्यक्रम हटा दिया गया।')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('त्रुटि: $e')),
        );
      }
    }
  }

  Future<void> _toggleCompleted(Map<String, dynamic> ev) async {
    final nextStatus = ev['status'] == 'completed' ? 'scheduled' : 'completed';
    try {
      await api.put('/api/calendar-events/${ev['_id']}', {'status': nextStatus});
      api.notifyDataChanged();
      await _loadEvents();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('त्रुटि: $e')),
        );
      }
    }
  }

  Widget _buildCalendarCard(Map<String, List<Map<String, dynamic>>> byDate) {
    final now = DateTime.now();
    final todayKey = _fmtDate(now);
    final selectedKey = _fmtDate(_selectedDate);

    final firstOfMonth = DateTime(_focusedMonth.year, _focusedMonth.month, 1);
    final daysInMonth =
        DateTime(_focusedMonth.year, _focusedMonth.month + 1, 0).day;
    final startOffset = firstOfMonth.weekday % 7; // Sunday = 0
    final totalCells = ((startOffset + daysInMonth + 6) ~/ 7) * 7;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: border),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A0F172A),
            blurRadius: 10,
            offset: Offset(0, 3),
          ),
        ],
      ),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Live Today Pill + Month Navigator
          Row(
            children: [
              IconButton.filledTonal(
                tooltip: 'पिछला महीना',
                onPressed: () => _changeMonth(-1),
                icon: const Icon(Icons.chevron_left_rounded),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  children: [
                    Text(
                      '${_monthNamesHi[_focusedMonth.month - 1]} ${_focusedMonth.year}',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                        color: navy,
                      ),
                    ),
                    Text(
                      'आज: ${_fmtReadableDate(now)}',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: blue,
                      ),
                    ),
                  ],
                ),
              ),
              OutlinedButton(
                onPressed: _jumpToToday,
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: blue,
                ),
                child: const Text('आज'),
              ),
              const SizedBox(width: 6),
              IconButton.filledTonal(
                tooltip: 'अगला महीना',
                onPressed: () => _changeMonth(1),
                icon: const Icon(Icons.chevron_right_rounded),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // Weekday Header Row
          Row(
            children: List.generate(7, (i) {
              return Expanded(
                child: Center(
                  child: Text(
                    _weekdayShortHi[i],
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: i == 0 ? rose : muted,
                    ),
                  ),
                ),
              );
            }),
          ),
          const SizedBox(height: 8),
          // Month Grid
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: totalCells,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 7,
              childAspectRatio: 1.05,
              mainAxisSpacing: 4,
              crossAxisSpacing: 4,
            ),
            itemBuilder: (_, idx) {
              final dayNum = idx - startOffset + 1;
              if (dayNum < 1 || dayNum > daysInMonth) {
                return const SizedBox.shrink();
              }
              final cellDate =
                  DateTime(_focusedMonth.year, _focusedMonth.month, dayNum);
              final key = _fmtDate(cellDate);
              final dayEvents = byDate[key] ?? const [];
              final isToday = key == todayKey;
              final isSelected = key == selectedKey;
              final isSunday = idx % 7 == 0;

              return InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => setState(() => _selectedDate = cellDate),
                onDoubleTap: () {
                  setState(() => _selectedDate = cellDate);
                  _openEventEditor();
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? blue
                        : isToday
                            ? softBlue
                            : dayEvents.isNotEmpty
                                ? const Color(0xffF8FAFC)
                                : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isSelected
                          ? blue
                          : isToday
                              ? blue
                              : dayEvents.isNotEmpty
                                  ? const Color(0xffCBD5E1)
                                  : Colors.transparent,
                      width: isToday || isSelected ? 1.5 : 1,
                    ),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        '$dayNum',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: (isSelected || isToday || dayEvents.isNotEmpty)
                              ? FontWeight.w900
                              : FontWeight.w600,
                          color: isSelected
                              ? Colors.white
                              : isSunday
                                  ? rose
                                  : navy,
                        ),
                      ),
                      if (dayEvents.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: dayEvents.take(3).map((ev) {
                            final dotColor = isSelected
                                ? Colors.white
                                : _hexColor('${ev['colorHex'] ?? ''}');
                            return Container(
                              width: 5.5,
                              height: 5.5,
                              margin: const EdgeInsets.symmetric(horizontal: 1.2),
                              decoration: BoxDecoration(
                                color: dotColor,
                                shape: BoxShape.circle,
                              ),
                            );
                          }).toList(),
                        ),
                      ],
                    ],
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 10),
          // Category Legend / Filter Chips
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                FilterChip(
                  label: const Text('सभी'),
                  selected: _categoryFilter == 'all',
                  onSelected: (_) {
                    setState(() => _categoryFilter = 'all');
                    _loadEvents();
                  },
                ),
                const SizedBox(width: 6),
                ..._categories.map((cat) {
                  final sel = _categoryFilter == cat.label;
                  final col = _hexColor(cat.colorHex);
                  return Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: FilterChip(
                      avatar: Icon(cat.icon, size: 15, color: col),
                      label: Text(cat.label, style: const TextStyle(fontSize: 12)),
                      selected: sel,
                      onSelected: (_) {
                        setState(() => _categoryFilter = sel ? 'all' : cat.label);
                        _loadEvents();
                      },
                    ),
                  );
                }),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEventTile(Map<String, dynamic> ev, {bool showDate = false}) {
    final cat = _categoryMeta('${ev['category'] ?? ''}');
    final col = _hexColor('${ev['colorHex'] ?? cat.colorHex}', fallback: blue);
    final isDone = ev['status'] == 'completed';
    final imgUrl = _fullImageUrl('${ev['imageUrl'] ?? ''}');
    final phone = '${ev['contactPhone'] ?? ''}'.trim();
    final location = '${ev['location'] ?? ''}'.trim();
    final time = '${ev['time'] ?? ''}'.trim();
    final desc = '${ev['description'] ?? ''}'.trim();
    final contactName = '${ev['contactName'] ?? ''}'.trim();

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: isDone ? const Color(0xffBBF7D0) : border),
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              width: 6,
              decoration: BoxDecoration(
                color: isDone ? green : col,
                borderRadius: const BorderRadius.horizontal(
                  left: Radius.circular(14),
                ),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: col.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(cat.icon, size: 13, color: col),
                              const SizedBox(width: 4),
                              Text(
                                '${ev['category'] ?? 'अन्य'}',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  color: col,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (showDate) ...[
                          const SizedBox(width: 6),
                          Text(
                            '📅 ${ev['date'] ?? ''}',
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: navy,
                            ),
                          ),
                        ],
                        if (time.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Text(
                            '🕒 $time',
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: muted,
                            ),
                          ),
                        ],
                        const Spacer(),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: isDone ? 'पुनः निर्धारित करें' : 'पूर्ण चिह्नित करें',
                          onPressed: () => _toggleCompleted(ev),
                          icon: Icon(
                            isDone
                                ? Icons.check_circle_rounded
                                : Icons.radio_button_unchecked_rounded,
                            color: isDone ? green : muted,
                            size: 20,
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: 'एडिट करें',
                          onPressed: () => _openEventEditor(existing: ev),
                          icon: const Icon(Icons.edit_outlined,
                              color: blue, size: 19),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: 'हटाएं',
                          onPressed: () => _deleteEvent(ev),
                          icon: const Icon(Icons.delete_outline_rounded,
                              color: rose, size: 19),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${ev['title'] ?? ''}',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                        color: navy,
                        decoration:
                            isDone ? TextDecoration.lineThrough : null,
                      ),
                    ),
                    if (location.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          const Icon(Icons.location_on_outlined,
                              size: 15, color: muted),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              location,
                              style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: navy),
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (contactName.isNotEmpty || phone.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          const Icon(Icons.person_outline,
                              size: 15, color: muted),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              [contactName, phone]
                                  .where((s) => s.isNotEmpty)
                                  .join(' • '),
                              style: const TextStyle(
                                  fontSize: 12, color: muted),
                            ),
                          ),
                          if (phone.isNotEmpty) ...[
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              tooltip: 'कॉल करें',
                              onPressed: () => callNumber(context, phone),
                              icon: const Icon(Icons.call_rounded,
                                  color: blue, size: 18),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              tooltip: 'WhatsApp',
                              onPressed: () => openWhatsApp(context, phone),
                              icon: const Icon(Icons.chat_rounded,
                                  color: green, size: 18),
                            ),
                          ],
                        ],
                      ),
                    ],
                    if (desc.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        desc,
                        style: const TextStyle(fontSize: 12.5, color: muted),
                      ),
                    ],
                    if (imgUrl.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      InkWell(
                        onTap: () =>
                            _openImageViewer(imgUrl, '${ev['title'] ?? 'निमंत्रण कार्ड'}'),
                        borderRadius: BorderRadius.circular(10),
                        child: Stack(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(10),
                              child: Image.network(
                                imgUrl,
                                height: 140,
                                width: double.infinity,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => Container(
                                  height: 60,
                                  alignment: Alignment.center,
                                  color: const Color(0xfff1f5f9),
                                  child: const Text(
                                    '🖼️ निमंत्रण कार्ड देखें',
                                    style: TextStyle(color: blue),
                                  ),
                                ),
                              ),
                            ),
                            Positioned(
                              bottom: 6,
                              right: 6,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: Colors.black54,
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.zoom_in_rounded,
                                        size: 14, color: Colors.white),
                                    SizedBox(width: 4),
                                    Text(
                                      'बड़ा देखें',
                                      style: TextStyle(
                                          color: Colors.white,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSelectedDayPanel(Map<String, List<Map<String, dynamic>>> byDate) {
    final selectedKey = _fmtDate(_selectedDate);
    final dayEvents = byDate[selectedKey] ?? const [];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: border),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: softBlue,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.event_note_rounded,
                    color: blue, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _fmtReadableDate(_selectedDate),
                      style: const TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w900,
                        color: navy,
                      ),
                    ),
                    Text(
                      dayEvents.isEmpty
                          ? 'इस तारीख पर कोई कार्यक्रम नहीं है'
                          : '${dayEvents.length} कार्यक्रम निर्धारित हैं',
                      style: const TextStyle(fontSize: 12, color: muted),
                    ),
                  ],
                ),
              ),
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: blue),
                onPressed: () => _openEventEditor(),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('कार्यक्रम जोड़ें'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (dayEvents.isEmpty)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: border),
            ),
            child: Column(
              children: [
                const Icon(Icons.calendar_today_outlined,
                    size: 40, color: Color(0xff94A3B8)),
                const SizedBox(height: 8),
                const Text(
                  'इस दिन कोई कार्यक्रम या निमंत्रण सेव नहीं है',
                  style: TextStyle(
                      fontWeight: FontWeight.w700, color: navy, fontSize: 13.5),
                ),
                const SizedBox(height: 4),
                const Text(
                  'रैली, बैठक, विवाह निमंत्रण कार्ड या कोई भी राजनीतिक विवरण जोड़ने के लिए बटन दबाएं।',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: muted, fontSize: 12),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () => _openEventEditor(),
                  icon: const Icon(Icons.add_circle_outline_rounded, size: 18),
                  label: const Text('इस तारीख पर कार्यक्रम जोड़ें'),
                ),
              ],
            ),
          )
        else
          ...dayEvents.map((ev) => _buildEventTile(ev)),
        if (_upcomingEvents.isNotEmpty) ...[
          const SizedBox(height: 16),
          const Padding(
            padding: EdgeInsets.only(left: 4, bottom: 8),
            child: Text(
              '📆 आने वाले कार्यक्रम (Upcoming)',
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w900,
                color: navy,
              ),
            ),
          ),
          ..._upcomingEvents.take(6).map((ev) => _buildEventTile(ev, showDate: true)),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final embedded = !Navigator.of(context).canPop();
    final wide = MediaQuery.sizeOf(context).width >= 960;
    final byDate = _eventsByDate;

    return Scaffold(
      backgroundColor: bg,
      appBar: embedded
          ? null
          : AppBar(
              title: const Text('कार्यक्रम कैलेंडर'),
              actions: [
                IconButton(
                  tooltip: 'Refresh',
                  onPressed: _loadEvents,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: blue,
        foregroundColor: Colors.white,
        onPressed: () => _openEventEditor(),
        icon: const Icon(Icons.add_rounded),
        label: const Text('नया कार्यक्रम'),
      ),
      body: Column(
        children: [
          // Compact Search Bar
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    onSubmitted: (_) => _loadEvents(),
                    decoration: InputDecoration(
                      hintText: 'कार्यक्रम, गाँव, आयोजक या निमंत्रण खोजें…',
                      prefixIcon: const Icon(Icons.search_rounded, size: 20),
                      suffixIcon: VoiceMicSuffix(
                        controller: _searchCtrl,
                        onChanged: (_) {},
                        onClear: _loadEvents,
                      ),
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  tooltip: 'खोजें / रिफ्रेश करें',
                  onPressed: _loadEvents,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_error!,
                                style: const TextStyle(color: rose)),
                            const SizedBox(height: 10),
                            FilledButton(
                              onPressed: _loadEvents,
                              child: const Text('पुनः प्रयास करें'),
                            ),
                          ],
                        ),
                      )
                    : wide
                        ? SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(16, 16, 16, 90),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  flex: 5,
                                  child: _buildCalendarCard(byDate),
                                ),
                                const SizedBox(width: 16),
                                Expanded(
                                  flex: 5,
                                  child: _buildSelectedDayPanel(byDate),
                                ),
                              ],
                            ),
                          )
                        : ListView(
                            padding: const EdgeInsets.fromLTRB(14, 14, 14, 90),
                            children: [
                              _buildCalendarCard(byDate),
                              const SizedBox(height: 14),
                              _buildSelectedDayPanel(byDate),
                            ],
                          ),
          ),
        ],
      ),
    );
  }
}

class _EventCategory {
  const _EventCategory(this.label, this.colorHex, this.icon);
  final String label;
  final String colorHex;
  final IconData icon;
}
