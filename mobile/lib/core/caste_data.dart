import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_client.dart';
import '../widgets/voice_search_field.dart';

/// Comprehensive Indian & Rajasthan Caste -> Sub-caste catalog aligned with backend casteTaxonomy.
const Map<String, List<String>> defaultCasteSubCastes = {
  'जाट': [
    'चौधरी', 'पूनिया', 'बेनीवाल', 'कस्वां', 'गोदारा', 'महिया', 'सियाग',
    'डूडी', 'मूंड', 'ताखर', 'सारण', 'जाखड़', 'ढाका', 'पिलानिया',
    'झाझड़िया', 'कुल्हरी', 'हुड्डा', 'सांगवान', 'सहरावत', 'फौगाट',
    'मलिक', 'अहलावत', 'दहिया', 'गिल', 'संधू', 'ओला', 'धायल', 'भाकर',
  ],
  'ब्राह्मण': [
    'शर्मा', 'पारीक', 'दाधीच', 'जोशी', 'गौड़', 'पालीवाल', 'तिवारी',
    'त्रिपाठी', 'त्रिवेदी', 'द्विवेदी', 'चतुर्वेदी', 'चौबे', 'शुक्ला',
    'मिश्रा', 'पांडे', 'पाठक', 'दुबे', 'भट्ट', 'उपाध्याय', 'व्यास',
    'पुरोहित', 'आचार्य', 'लाड', 'ओझा', 'झा', 'भारद्वाज', 'वशिष्ठ',
    'सारस्वत', 'गौतम', 'पुष्करना', 'दवे', 'पाराशर', 'दीक्षित', 'भार्गव',
    'अग्निहोत्री', 'पचौरी', 'शास्त्री', 'श्रोत्रिय', 'सेवक', 'सुखवाल', 'डाकोत', 'पंचोली',
  ],
  'राजपूत': [
    'राठौड़', 'चौहान', 'सिसोदिया', 'शेखावत', 'शक्तावत', 'चुंडावत',
    'भाटी', 'सोलंकी', 'पंवार', 'परमार', 'गहलोत', 'कछवाहा', 'तंवर',
    'तोमर', 'हाड़ा', 'उदावत', 'परिहार', 'प्रतिहार', 'जादौन', 'चंदेल',
    'झाला', 'देवड़ा', 'राणावत', 'पुंडीर',
  ],
  'गुर्जर': [
    'भाटी', 'कसाना', 'बैंसला', 'चंदीला', 'तंवर', 'खटाना', 'पोसवाल',
    'नागर', 'बिधूड़ी', 'डेढ़ा', 'अधाना', 'मावी', 'चपराना', 'दायमा', 'चेची',
  ],
  'महाजन': [
    'माहेश्वरी', 'अग्रवाल', 'गर्ग', 'सोमानी', 'भदादा', 'मंडोवरा', 'काबरा',
    'झंवर', 'समदानी', 'नुवाल', 'बहेड़िया', 'मूंदड़ा', 'लढा', 'मालू',
    'सोडाणी', 'चंडक', 'चेचाणी', 'मंत्री', 'गांधी', 'पोरवाल', 'खंडेलवाल',
    'विजयवर्गीय', 'गुप्ता', 'मित्तल', 'गोयल', 'बंसल', 'जिंदल', 'सिंघल',
    'न्याती', 'तातेड़ा', 'मोगरा', 'लोहिया',
  ],
  'जैन': [
    'ओसवाल', 'नोलखा', 'सिंघवी', 'नाहर', 'चोरड़िया', 'भंडारी', 'संचेती',
    'बाबेल', 'बापना', 'कोठारी', 'पोखरना', 'बोलिया', 'मेहता', 'गोखरू',
    'डेसरड़ा', 'सेठिया', 'सुखलेचा', 'हिरण', 'बम्ब', 'मान्दोत', 'हिगड़',
  ],
  'गाडरी': ['गाडरी', 'गायरी', 'पाल', 'बघेल', 'पूर्बिया', 'धनगर'],
  'कुमावत': ['कुमावत', 'मारू कुमावत', 'मेवाड़ा कुमावत'],
  'भील': ['भील', 'गरासिया', 'डामोर', 'कटारा', 'मीणा'],
  'मीणा': ['मीणा', 'जमींदार मीणा', 'चौकीदार मीणा', 'रावत मीणा'],
  'रावणा राजपूत': ['रावणा राजपूत', 'दरोगा'],
  'सालवी': ['सालवी', 'मेघवाल', 'बलाई'],
  'बैरवा': ['बैरवा', 'मेघवाल'],
  'मेघवाल': ['मेघवाल', 'बलाई', 'सालवी', 'बैरवा', 'रेगर'],
  'रेगर': ['रेगर'],
  'बलाई': ['बलाई'],
  'प्रजापत': ['प्रजापत', 'कुम्हार', 'प्रजापति', 'मारू'],
  'तेली': ['तेली', 'साहू', 'राठौर', 'मोदी'],
  'सुथार': ['सुथार', 'जांगिड़', 'खाती', 'विश्वकर्मा'],
  'मुस्लिम': [
    'पठान', 'खान', 'मंसूरी', 'पिनारा', 'नीलगर', 'साईं', 'शाह', 'मोहम्मद',
    'रंगरेज', 'मेवाती', 'बिसायती', 'कुरैशी', 'शेख', 'अंसारी', 'कायमखानी',
    'सैयद', 'मुगल', 'सिलावट', 'अब्बासी', 'मिरासी', 'सिकलीगर',
  ],
  'वैष्णव': ['वैष्णव', 'बैरागी', 'स्वामी', 'दास'],
  'माली': ['माली', 'सैनी', 'कच्छवाहा', 'कुशवाहा', 'मौर्य', 'शाक्य', 'गहलोत'],
  'खटीक': ['खटीक', 'बगड़ी', 'चावला'],
  'सेन': ['सेन', 'नाई', 'सविता', 'ठाकुर', 'श्रीवास'],
  'कालबेलिया': ['कालबेलिया', 'सपेरा', 'नाथ'],
  'लौहार': ['लौहार', 'गाडोलिया लौहार', 'पांचाल'],
  'योगी': ['योगी', 'जोगी', 'नाथ'],
  'खारोल': ['खारोल'],
  'सोनी': ['सोनी', 'सुनार', 'स्वर्णकार', 'कसेरा', 'जौहरी'],
  'रेबारी': ['रेबारी', 'देवासी', 'रायका'],
  'दमामी': ['दमामी', 'ढोली'],
  'कीर': ['कीर'],
  'कलाल': ['कलाल', 'सुवालका', 'टांक', 'मेवाड़ा', 'जायसवाल', 'अहलूवालिया'],
  'बंजारा': ['बंजारा'],
  'नायक': ['नायक', 'थोड़ी'],
  'गोस्वामी': ['गोस्वामी', 'पुरी', 'गिरि', 'भारती', 'साधू', 'वन', 'तीर्थ'],
  'अहीर': ['अहीर', 'यादव', 'यदुवंशी', 'नंदवंशी', 'राव'],
  'कुर्मी / पटेल': ['पटेल', 'पाटीदार', 'धाकड़', 'डांगी', 'वर्मा', 'चौधरी'],
  'टेलर': ['टेलर', 'दर्जी'],
  'बागरिया': ['बागरिया'],
  'चारण': ['चारण'],
  'हरिजन': ['हरिजन', 'अरवाल', 'वाल्मीकि'],
  'भांबी': ['भांबी'],
  'लखारा': ['लखारा', 'लक्षकार'],
  'राव': ['राव'],
  'रावत': ['रावत'],
  'दरोगा': ['दरोगा'],
  'धोबी': ['धोबी'],
  'बड़वा': ['बड़वा'],
  'छीपा': ['छीपा', 'नामदेव', 'टांक'],
  'रावल': ['रावल'],
  'नट': ['नट'],
  'सरगरा': ['सरगरा'],
  'जीनगर': ['जीनगर'],
  'विश्नोई': ['विश्नोई'],
  'सीरवी': ['सीरवी'],
  'ओड': ['ओड'],
  'गवारिया': ['गवारिया'],
};

const Map<String, List<String>> defaultFieldPresets = {
  'organizationPost': [
    'बूथ अध्यक्ष',
    'पन्ना प्रमुख',
    'बूथ प्रभारी',
    'वार्ड अध्यक्ष',
    'ग्राम अध्यक्ष',
    'मंडल अध्यक्ष',
    'मंडल उपाध्यक्ष',
    'मंडल महामंत्री',
    'जिला अध्यक्ष',
    'जिला उपाध्यक्ष',
    'जिला मंत्री',
    'सरपंच',
    'पूर्व सरपंच',
    'उप सरपंच',
    'वार्ड पंच',
    'पंचायत समिति सदस्य',
    'जिला परिषद सदस्य',
    'वरिष्ठ कार्यकर्ता',
    'सक्रिय कार्यकर्ता',
    'यूथ अध्यक्ष',
    'महिला मोर्चा',
  ],
  'organizationLevel': [
    'बूथ स्तर',
    'गाँव / वार्ड स्तर',
    'ग्राम पंचायत स्तर',
    'मंडल स्तर',
    'ब्लॉक / तहसील स्तर',
    'विधानसभा स्तर',
    'जिला स्तर',
    'प्रदेश स्तर',
  ],
  'occupation': [
    'कृषि / किसान',
    'पशुपालन / डेयरी',
    'व्यापार / दुकान',
    'सरकारी नौकरी',
    'प्राइवेट नौकरी',
    'शिक्षक / अध्यापक',
    'मज़दूरी',
    'गृहिणी',
    'छात्र / विद्यार्थी',
    'सेवानिवृत्त (Retired)',
    'मिस्त्री / कारीगर',
    'ड्राइवर',
    'डॉक्टर / मेडिकल',
    'वकील (Advocate)',
    'इंजीनियर',
    'ठेकेदार (Contractor)',
    'समाज सेवा / राजनीति',
    'अन्य व्यवसाय',
  ],
  'education': [
    'अशिक्षित',
    'साक्षर',
    '5वीं पास',
    '8वीं पास',
    '10वीं पास',
    '12वीं पास',
    'स्नातक (BA/BSc/BCom)',
    'स्नातकोत्तर (MA/MSc/MCom)',
    'डिप्लोमा / ITI',
    'B.Ed / शिक्षक प्रशिक्षण',
    'इंजीनियरिंग / B.Tech',
    'मेडिकल / MBBS',
    'LLB / कानून',
    'PhD / डॉक्टरेट',
  ],
};

const _prefCustomCasteMapKey = 'custom_caste_subcastes_v1';
const _prefCustomGotraMapKey = 'custom_caste_gotras_v1';
const _prefCustomGenericFieldKey = 'custom_generic_fields_v1';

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

  /// Remember a custom caste, sub-caste, gotra, or generic field value.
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
    } else {
      final map = await _loadCustomMap(_prefCustomGenericFieldKey);
      final list = map.putIfAbsent(field, () => []);
      if (!list.contains(trimmed)) list.add(trimmed);
      await _saveCustomMap(_prefCustomGenericFieldKey, map);
    }
  }
}

Future<String?> _showSearchablePickerDialog(
  BuildContext context, {
  required String title,
  required List<String> sortedItems,
  required Map<String, int> counts,
  String? contextBanner,
  String initialValue = '',
  bool allowClear = true,
  bool allowCustomAdd = true,
  String clearLabel = 'साफ़ करें / खाली छोड़ें',
  required Future<void> Function(String value) onRememberCustom,
}) async {
  if (!context.mounted) return null;
  final searchCtrl = TextEditingController();
  final picked = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlgState) {
        final rawQ = searchCtrl.text.trim();
        final q = rawQ.toLowerCase();
        final filtered = q.isEmpty
            ? sortedItems
            : sortedItems.where((e) => e.toLowerCase().contains(q)).toList();
        final exactMatch = sortedItems.any((e) => e.toLowerCase() == q);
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
                if (contextBanner != null && contextBanner.isNotEmpty)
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
                      contextBanner,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Color(0xff1e40af),
                      ),
                    ),
                  ),
                if (initialValue.trim().isNotEmpty && allowCustomAdd)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0xfffefce8),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xfffde68a)),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'मौजूदा: ${initialValue.trim()}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: Color(0xff92400e),
                            ),
                          ),
                        ),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          ),
                          onPressed: () {
                            final v = initialValue.trim();
                            searchCtrl.text = v;
                            searchCtrl.selection = TextSelection.fromPosition(
                              TextPosition(offset: v.length),
                            );
                            setDlgState(() {});
                          },
                          icon: const Icon(Icons.edit_rounded, size: 14),
                          label: const Text('सुधारें', style: TextStyle(fontSize: 11.5)),
                        ),
                      ],
                    ),
                  ),
                TextField(
                  controller: searchCtrl,
                  decoration: InputDecoration(
                    hintText: allowCustomAdd
                        ? 'खोजें या नया लिखकर जोड़ें…'
                        : 'खोजें…',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: VoiceMicSuffix(
                      controller: searchCtrl,
                      onChanged: (_) => setDlgState(() {}),
                    ),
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
                                  await onRememberCustom(rawQ);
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
                      title: Text('नया जोड़ें ($title)'),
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
                    await onRememberCustom(created.trim());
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

/// Shows a searchable cascading selector for `caste`, `subCaste`, or `gotra`.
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
        if (val.isNotEmpty &&
            val != '0' &&
            val != '-' &&
            val.toUpperCase() != 'N/A') {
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

  final banner = (currentCaste.trim().isNotEmpty && field != 'caste')
      ? (field == 'gotra' && currentSubCaste.trim().isNotEmpty
          ? 'चयनित: $currentCaste • $currentSubCaste'
          : 'चयनित जाति: $currentCaste')
      : null;

  if (!context.mounted) return null;
  return _showSearchablePickerDialog(
    context,
    title: title,
    sortedItems: sorted,
    counts: counts,
    contextBanner: banner,
    allowClear: allowClear,
    allowCustomAdd: allowCustomAdd,
    clearLabel: clearLabel,
    onRememberCustom: (val) => CasteCatalog.rememberCustomValue(
      field: field,
      value: val,
      parentCaste: currentCaste,
      parentSubCaste: currentSubCaste,
    ),
  );
}

/// Shows a searchable DB + preset + custom dropdown picker for any voter field
/// (`tehsil`, `gramPanchayat`, `village`, `municipality`, `sectionName`, `partNumber`,
/// `organizationPost`, `organizationLevel`, `occupation`, `education`).
Future<String?> showFieldDropdownPicker(
  BuildContext context, {
  required String field,
  required String title,
  String initialValue = '',
  String currentSamiti = '',
  String currentGp = '',
  String currentVillage = '',
  String currentPart = '',
  List<String> extraPresets = const [],
  bool allowClear = true,
  bool allowCustomAdd = true,
}) async {
  final params = <String, String?>{'field': field};
  if (currentSamiti.trim().isNotEmpty && field != 'tehsil') {
    params['samiti'] = currentSamiti.trim();
  }
  if (currentGp.trim().isNotEmpty &&
      field != 'tehsil' &&
      field != 'gramPanchayat') {
    params['gramPanchayat'] = currentGp.trim();
  }
  if (currentVillage.trim().isNotEmpty &&
      field != 'tehsil' &&
      field != 'gramPanchayat' &&
      field != 'village') {
    params['village'] = currentVillage.trim();
  }
  if (currentPart.trim().isNotEmpty && field == 'sectionName') {
    params['partNumber'] = currentPart.trim();
  }

  final counts = <String, int>{};
  try {
    final res = await api.getQuery('/api/members/field-values', params);
    for (final raw in (res['items'] as List? ?? const [])) {
      if (raw is Map) {
        final v = '${raw['value'] ?? ''}'.trim();
        final cnt = int.tryParse('${raw['count'] ?? 0}') ?? 0;
        if (v.isNotEmpty && v != '0' && v != '-') {
          counts[v] = cnt;
        }
      }
    }
  } catch (_) {}

  final customMap =
      await CasteCatalog._loadCustomMap(_prefCustomGenericFieldKey);
  final merged = <String>{
    ...counts.keys,
    ...(defaultFieldPresets[field] ?? const []),
    ...extraPresets,
    ...(customMap[field] ?? const []),
  };

  final sorted = merged.toList()
    ..sort((a, b) {
      final ca = counts[a] ?? 0;
      final cb = counts[b] ?? 0;
      if (ca != cb) return cb.compareTo(ca);
      return a.compareTo(b);
    });

  if (!context.mounted) return null;
  return _showSearchablePickerDialog(
    context,
    title: title,
    sortedItems: sorted,
    counts: counts,
    initialValue: initialValue,
    allowClear: allowClear,
    allowCustomAdd: allowCustomAdd,
    clearLabel: 'खाली छोड़ें / साफ़ करें',
    onRememberCustom: (val) => CasteCatalog.rememberCustomValue(
      field: field,
      value: val,
    ),
  );
}
