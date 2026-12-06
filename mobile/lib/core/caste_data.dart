import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_client.dart';

/// Default curated mapping of Caste -> Sub-castes aligned with live constituency DB & regional communities.
const Map<String, List<String>> defaultCasteSubCastes = {
  'जाट': [
    'चौधरी',
    'पूनिया',
    'बेनीवाल',
    'कस्वां',
    'गोदारा',
    'महिया',
    'सियाग',
    'डूडी',
    'मूंड',
    'ताखर',
  ],
  'गुर्जर': ['भाटी', 'कसाना', 'बैंसला', 'चंदीला', 'तंवर', 'खटाना', 'पोसवाल'],
  'गाडरी': ['गाडरी', 'गायरी', 'पूर्बिया'],
  'ब्राह्मण': [
    'शर्मा',
    'पारीक',
    'दाधीच',
    'जोशी',
    'गौड़',
    'पालीवाल',
    'तिवारी',
    'आचार्य',
    'भट्ट',
    'लाड',
    'मिश्रा',
    'पांडे',
    'पुष्करना',
    'सारस्वत',
    'गौतम',
    'व्यास',
    'पुरोहित',
    'त्रिवेदी',
  ],
  'कुमावत': ['कुमावत'],
  'भील': ['भील', 'गरासिया', 'डामोर', 'मीणा'],
  'राजपूत': [
    'चुंडावत',
    'राठौड़',
    'चौहान',
    'सिसोदिया',
    'शेखावत',
    'शक्तावत',
    'भाटी',
    'सोलंकी',
    'पंवार',
    'गहलोत',
  ],
  'रावणा राजपूत': ['रावणा राजपूत', 'दरोगा'],
  'सालवी': ['सालवी', 'मेघवाल', 'बलाई'],
  'बैरवा': ['बैरवा', 'मेघवाल'],
  'मेघवाल': ['मेघवाल', 'बलाई', 'सालवी', 'बैरवा', 'रेगर'],
  'रेगर': ['रेगर'],
  'बलाई': ['बलाई'],
  'प्रजापत': ['प्रजापत', 'कुम्हार'],
  'तेली': ['तेली', 'साहू', 'राठौर'],
  'सुथार': ['सुथार', 'जांगिड़', 'खाती', 'शर्मा'],
  'मुस्लिम': [
    'बिसायती',
    'मंसूरी',
    'हुसैन',
    'कायमखानी',
    'पठान',
    'खान',
    'शेख',
    'कुरैशी',
    'अंसारी',
  ],
  'वैष्णव': ['वैष्णव', 'वैरागी', 'स्वामी'],
  'माली': ['माली', 'सैनी', 'कच्छवाहा', 'गहलोत'],
  'खटीक': ['खटीक'],
  'सेन': ['सेन', 'नाई'],
  'कालबेलिया': ['कालबेलिया', 'नाथ'],
  'लौहार': ['लौहार', 'लोहार', 'गाडोलिया'],
  'योगी': ['योगी', 'नाथ', 'गोस्वामी'],
  'खारोल': ['खारोल'],
  'महाजन': [
    'मुन्दडा',
    'नुवाल',
    'काबरा',
    'लाठी',
    'डांगी',
    'माहेश्वरी',
    'अग्रवाल',
    'खंडेलवाल',
    'ओसवाल',
  ],
  'जैन': ['जैन', 'बुलिया', 'ओसवाल', 'पोखरना'],
  'सोनी': ['सोनी', 'सुनार', 'स्वर्णकार'],
  'रेबारी': ['रेबारी', 'रायका', 'देवासी'],
  'दमामी': ['दमामी', 'ढोली'],
  'कीर': ['कीर'],
  'कलाल': ['कलाल', 'टांक', 'मेवाड़ा'],
  'बंजारा': ['बंजारा'],
  'नायक': ['नायक', 'थोड़ी'],
  'गोस्वामी': ['गोस्वामी', 'पूरी', 'गिरि', 'भारती'],
  'अहीर': ['अहीर', 'यादव'],
  'टेलर': ['टेलर', 'दर्जी'],
  'बागरिया': ['बागरिया'],
  'चारण': ['चारण'],
  'हरिजन': ['हरिजन', 'अरवाल', 'वाल्मीकि'],
  'राव': ['राव'],
  'रावत': ['रावत'],
  'दरोगा': ['दरोगा'],
  'धोबी': ['धोबी'],
  'सुवालका': ['सुवालका'],
  'बड़वा': ['बड़वा'],
  'छीपा': ['छीपा', 'नामदेव'],
  'मीणा': ['जमींदार', 'चौकीदार', 'रावत', 'मीना'],
};

const _prefCustomCasteMapKey = 'custom_caste_subcastes_v1';
const _prefCustomGotraMapKey = 'custom_caste_gotras_v1';

class CasteCatalog {
  static Future<Map<String, List<String>>> _loadCustomMap(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      final out = <String, List<String>>{};
      for (final entry in decoded.entries) {
        final k = '${entry.key}'.trim();
        final list = (entry.value as List? ?? const [])
            .map((e) => '$e'.trim())
            .where((e) => e.isNotEmpty)
            .toList();
        if (k.isNotEmpty) out[k] = list;
      }
      return out;
    } catch (_) {
      return {};
    }
  }

  static Future<void> _saveCustomMap(
      String key, Map<String, List<String>> map) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, jsonEncode(map));
    } catch (_) {}
  }

  /// Remember a custom caste, sub-caste (under [parentCaste]), or gotra (under [parentCaste]/[parentSubCaste]).
  static Future<void> rememberCustomValue({
    required String field,
    required String value,
    String parentCaste = '',
    String parentSubCaste = '',
  }) async {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return;

    if (field == 'caste') {
      final map = await _loadCustomMap(_prefCustomCasteMapKey);
      map.putIfAbsent(trimmed, () => []);
      await _saveCustomMap(_prefCustomCasteMapKey, map);
    } else if (field == 'subCaste') {
      final map = await _loadCustomMap(_prefCustomCasteMapKey);
      final bucketKey =
          parentCaste.trim().isEmpty ? '_other_' : parentCaste.trim();
      final list = map.putIfAbsent(bucketKey, () => []);
      if (!list.contains(trimmed)) list.add(trimmed);
      await _saveCustomMap(_prefCustomCasteMapKey, map);
    } else if (field == 'gotra') {
      final map = await _loadCustomMap(_prefCustomGotraMapKey);
      final bucketKey = [
        parentCaste.trim(),
        parentSubCaste.trim(),
      ].where((e) => e.isNotEmpty).join('::');
      final key = bucketKey.isEmpty ? '_all_' : bucketKey;
      final list = map.putIfAbsent(key, () => []);
      if (!list.contains(trimmed)) list.add(trimmed);
      await _saveCustomMap(_prefCustomGotraMapKey, map);
    }
  }
}

/// Shows a searchable cascading selector for `caste`, `subCaste`, or `gotra`.
/// Merges database counts from `/api/members/field-values`, curated defaults,
/// and user-added custom entries, plus lets the user add a new custom value
/// inline and returns it immediately.
Future<String?> showCasteCascadePicker(
  BuildContext context, {
  required String field,
  required String title,
  String currentCaste = '',
  String currentSubCaste = '',
  bool allowClear = true,
  bool allowCustomAdd = true,
  String clearLabel = 'साफ़ करें / सभी',
}) async {
  final queryParams = <String, String?>{'field': field};
  if (currentCaste.trim().isNotEmpty) {
    queryParams['caste'] = currentCaste.trim();
  }
  if (field == 'gotra' && currentSubCaste.trim().isNotEmpty) {
    queryParams['subCaste'] = currentSubCaste.trim();
  }

  final counts = <String, int>{};
  try {
    final res = await api.getQuery('/api/members/field-values', queryParams);
    final items = (res['items'] as List? ?? const []);
    for (final item in items) {
      if (item is Map) {
        final val = '${item['value'] ?? ''}'.trim();
        final cnt = int.tryParse('${item['count'] ?? 0}') ?? 0;
        if (val.isNotEmpty && val != '0' && val != '-' && val.toUpperCase() != 'N/A') {
          counts[val] = cnt;
        }
      }
    }
  } catch (_) {}

  final customCastes = await CasteCatalog._loadCustomMap(_prefCustomCasteMapKey);
  final customGotras = await CasteCatalog._loadCustomMap(_prefCustomGotraMapKey);

  final merged = <String>{...counts.keys};
  if (field == 'caste') {
    merged.addAll(defaultCasteSubCastes.keys);
    merged.addAll(customCastes.keys.where((k) => k != '_other_'));
  } else if (field == 'subCaste') {
    final casteKey = currentCaste.trim();
    if (casteKey.isNotEmpty) {
      if (defaultCasteSubCastes.containsKey(casteKey)) {
        merged.addAll(defaultCasteSubCastes[casteKey]!);
      }
      if (customCastes.containsKey(casteKey)) {
        merged.addAll(customCastes[casteKey]!);
      }
    } else {
      for (final subs in defaultCasteSubCastes.values) {
        merged.addAll(subs);
      }
      for (final subs in customCastes.values) {
        merged.addAll(subs);
      }
    }
  } else if (field == 'gotra') {
    final exactKey = [
      currentCaste.trim(),
      currentSubCaste.trim(),
    ].where((e) => e.isNotEmpty).join('::');
    if (exactKey.isNotEmpty && customGotras.containsKey(exactKey)) {
      merged.addAll(customGotras[exactKey]!);
    }
    if (currentCaste.trim().isNotEmpty &&
        customGotras.containsKey(currentCaste.trim())) {
      merged.addAll(customGotras[currentCaste.trim()]!);
    }
    if (customGotras.containsKey('_all_')) {
      merged.addAll(customGotras['_all_']!);
    }
  }

  final sorted = merged.toList()
    ..sort((a, b) {
      final ca = counts[a] ?? 0;
      final cb = counts[b] ?? 0;
      if (ca != cb) return cb.compareTo(ca);
      return a.compareTo(b);
    });

  if (!context.mounted) return null;
  final searchCtrl = TextEditingController();
  final picked = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlgState) {
        final rawQ = searchCtrl.text.trim();
        final q = rawQ.toLowerCase();
        final filtered = q.isEmpty
            ? sorted
            : sorted.where((e) => e.toLowerCase().contains(q)).toList();
        final exactMatch = sorted.any((e) => e.toLowerCase() == q);
        final showAddRow = allowCustomAdd && rawQ.isNotEmpty && !exactMatch;

        final leadingRows = (allowClear ? 1 : 0) + (showAddRow ? 1 : 0);

        return AlertDialog(
          title: Text(
            title,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
          ),
          content: SizedBox(
            width: 360,
            height: 410,
            child: Column(
              children: [
                if (currentCaste.trim().isNotEmpty && field != 'caste')
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 8),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: const Color(0xffeff6ff),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      field == 'gotra' && currentSubCaste.trim().isNotEmpty
                          ? 'चयनित: $currentCaste • $currentSubCaste'
                          : 'चयनित जाति: $currentCaste',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Color(0xff1e40af),
                      ),
                    ),
                  ),
                TextField(
                  controller: searchCtrl,
                  decoration: InputDecoration(
                    hintText: allowCustomAdd
                        ? 'खोजें या नया लिखकर जोड़ें…'
                        : 'खोजें…',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: rawQ.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear_rounded, size: 18),
                            onPressed: () {
                              searchCtrl.clear();
                              setDlgState(() {});
                            },
                          )
                        : null,
                    isDense: true,
                  ),
                  onChanged: (_) => setDlgState(() {}),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: (filtered.isEmpty && leadingRows == 0)
                      ? const Center(child: Text('कोई विकल्प नहीं मिला'))
                      : ListView.separated(
                          itemCount: filtered.length + leadingRows,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (_, idx) {
                            var cursor = idx;
                            if (showAddRow && cursor == 0) {
                              return ListTile(
                                dense: true,
                                tileColor: const Color(0xffecfdf5),
                                leading: const Icon(
                                  Icons.add_circle_outline_rounded,
                                  color: Color(0xff059669),
                                ),
                                title: Text(
                                  '+ "$rawQ" जोड़ें (Custom)',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                    color: Color(0xff065f46),
                                  ),
                                ),
                                onTap: () async {
                                  await CasteCatalog.rememberCustomValue(
                                    field: field,
                                    value: rawQ,
                                    parentCaste: currentCaste,
                                    parentSubCaste: currentSubCaste,
                                  );
                                  if (ctx.mounted) Navigator.pop(ctx, rawQ);
                                },
                              );
                            }
                            if (showAddRow) cursor--;

                            if (allowClear && cursor == 0) {
                              return ListTile(
                                dense: true,
                                leading:
                                    const Icon(Icons.clear_all_rounded, size: 18),
                                title: Text(
                                  clearLabel,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w700),
                                ),
                                onTap: () => Navigator.pop(ctx, ''),
                              );
                            }
                            if (allowClear) cursor--;

                            final val = filtered[cursor];
                            final cnt = counts[val];
                            return ListTile(
                              dense: true,
                              title: Text(val,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600)),
                              trailing: cnt != null && cnt > 0
                                  ? Text(
                                      '$cnt',
                                      style: const TextStyle(
                                        color: Color(0xff64748b),
                                        fontWeight: FontWeight.w700,
                                      ),
                                    )
                                  : null,
                              onTap: () => Navigator.pop(ctx, val),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
          actions: [
            if (allowCustomAdd)
              TextButton.icon(
                onPressed: () async {
                  final customCtrl = TextEditingController(text: rawQ);
                  final created = await showDialog<String>(
                    context: ctx,
                    builder: (dctx) => AlertDialog(
                      title: Text('नया विकल्प जोड़ें ($title)'),
                      content: TextField(
                        controller: customCtrl,
                        autofocus: true,
                        decoration: const InputDecoration(
                          labelText: 'नाम लिखें',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(dctx),
                          child: const Text('रद्द करें'),
                        ),
                        FilledButton(
                          onPressed: () =>
                              Navigator.pop(dctx, customCtrl.text.trim()),
                          child: const Text('जोड़ें'),
                        ),
                      ],
                    ),
                  );
                  customCtrl.dispose();
                  if (created != null && created.trim().isNotEmpty) {
                    await CasteCatalog.rememberCustomValue(
                      field: field,
                      value: created.trim(),
                      parentCaste: currentCaste,
                      parentSubCaste: currentSubCaste,
                    );
                    if (ctx.mounted) Navigator.pop(ctx, created.trim());
                  }
                },
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('कस्टम जोड़ें'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('बंद करें'),
            ),
          ],
        );
      },
    ),
  );
  searchCtrl.dispose();
  return picked;
}
