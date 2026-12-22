import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/caste_data.dart';
import '../../core/file_saver.dart';
import '../../core/offline_voter_cache.dart';
import '../../core/theme.dart';
import '../../utils/excel_generator.dart';
import '../../widgets/voice_search_field.dart';

class VoterSpreadsheetPage extends StatefulWidget {
  const VoterSpreadsheetPage({
    super.key,
    this.initialFilters = const {},
  });

  final Map<String, String?> initialFilters;

  @override
  State<VoterSpreadsheetPage> createState() => _VoterSpreadsheetPageState();
}

class _VoterSpreadsheetPageState extends State<VoterSpreadsheetPage> {
  static const int _pageSize = 50;
  static const Map<String, String> _partyLabels = {
    'undecided': 'अभी तय नहीं',
    'bjp': 'BJP - कमल',
    'congress': 'Congress - हाथ',
    'nota': 'NOTA',
    'other': 'अन्य पार्टी',
  };
  static const Map<String, String> _genderLabels = {
    'male': 'पुरुष',
    'female': 'महिला',
    'other': 'अन्य',
  };
  static const Map<String, String> _verificationLabels = {
    'verified': 'सत्यापित',
    'needs_review': 'समीक्षा (Review)',
    'pending': 'लंबित',
  };
  static const Map<String, String> _missingFieldLabels = {
    'mobile': '🚫 बिना मोबाइल',
    'caste': '🚫 बिना जाति',
    'subCaste': '🚫 बिना उपजाति',
    'gotra': '🚫 बिना गोत्र',
    'house': '🏠 बिना मकान नं.',
    'village': '🚫 बिना गाँव',
    'section': '🚫 बिना अनुभाग',
    'age': '🚫 बिना उम्र',
  };

  final _searchCtrl = TextEditingController();
  final _partCtrl = TextEditingController();
  final _houseCtrl = TextEditingController();
  final _minAgeCtrl = TextEditingController();
  final _maxAgeCtrl = TextEditingController();
  final _horizontalCtrl = ScrollController();
  final _verticalCtrl = ScrollController();

  // Staged Draft Edits + Undo / Redo + Last Edited Jump (prevents accidental saves & scroll jumps)
  final Map<String, Map<String, dynamic>> _pendingEdits = {};
  final Map<String, Map<String, dynamic>> _originalSnapshots = {};
  final List<_SpreadsheetEditAction> _undoStack = [];
  final List<_SpreadsheetEditAction> _redoStack = [];
  String? _lastEditedMemberId;
  String? _lastEditedField;
  String? _lastEditedName;
  bool _savingDrafts = false;

  Timer? _debounce;
  bool _loading = true;
  bool _exporting = false;
  String? _error;

  String _samitiFilter = '';
  String _gpFilter = '';
  String _villageFilter = '';
  String _wardFilter = '';
  String _sectionFilter = '';
  String _casteFilter = '';
  String _subCasteFilter = '';
  String _gotraFilter = '';
  String _religionFilter = '';
  String _genderFilter = '';
  String _partyFilter = '';
  String _mobileFilter = ''; // '', 'has_mobile', 'no_mobile'
  String _duplicateFilter = ''; // '', 'epic', 'mobile', 'name'
  String _missingFieldFilter = ''; // '', 'mobile', 'caste', 'subCaste', 'gotra', 'house', 'village', 'section', 'age'
  String _verificationFilter = '';
  bool _favoriteOnly = false;
  bool _familyMode = false;

  // Excel Clipboard (Copy one cell -> Paste to selected rows)
  String? _copiedField;
  String? _copiedLabel;
  dynamic _copiedValue;

  int _page = 1;
  int _totalPages = 1;
  int _total = 0;

  List<Map<String, dynamic>> _rows = [];
  final Set<String> _selectedIds = <String>{};

  @override
  void initState() {
    super.initState();
    _searchCtrl.text = (widget.initialFilters['q'] ?? '').trim();
    _partCtrl.text = (widget.initialFilters['partNumber'] ?? '').trim();
    _samitiFilter =
        (widget.initialFilters['samiti'] ?? widget.initialFilters['tehsil'] ?? '')
            .trim();
    _gpFilter = (widget.initialFilters['gramPanchayat'] ?? '').trim();
    _villageFilter = (widget.initialFilters['village'] ?? '').trim();
    _wardFilter = (widget.initialFilters['municipalWardNumber'] ??
            widget.initialFilters['wardNumber'] ??
            '')
        .trim();
    _sectionFilter = (widget.initialFilters['sectionName'] ?? '').trim();
    _casteFilter = (widget.initialFilters['caste'] ?? '').trim();
    _subCasteFilter = (widget.initialFilters['subCaste'] ?? '').trim();
    _gotraFilter = (widget.initialFilters['gotra'] ?? '').trim();
    _religionFilter = (widget.initialFilters['religion'] ?? '').trim();
    _genderFilter = (widget.initialFilters['gender'] ?? '').trim();
    _partyFilter = (widget.initialFilters['partyPreference'] ?? '').trim();
    if (widget.initialFilters['hasMobile'] == 'true') {
      _mobileFilter = 'has_mobile';
    } else if (widget.initialFilters['missingMobile'] == 'true') {
      _mobileFilter = 'no_mobile';
      _missingFieldFilter = 'mobile';
    }
    if (widget.initialFilters['houseFilter'] == 'missing') {
      _missingFieldFilter = 'house';
    }
    _houseCtrl.text = (widget.initialFilters['houseNumber'] ?? '').trim();
    _verificationFilter =
        (widget.initialFilters['verificationStatus'] ?? '').trim();
    _favoriteOnly = widget.initialFilters['favorite'] == 'true';
    _loadPage(resetPage: false);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    _partCtrl.dispose();
    _houseCtrl.dispose();
    _minAgeCtrl.dispose();
    _maxAgeCtrl.dispose();
    _horizontalCtrl.dispose();
    _verticalCtrl.dispose();
    super.dispose();
  }

  int get _activeFilterCount {
    var count = 0;
    if (_samitiFilter.isNotEmpty) count++;
    if (_gpFilter.isNotEmpty) count++;
    if (_villageFilter.isNotEmpty) count++;
    if (_wardFilter.isNotEmpty) count++;
    if (_partCtrl.text.trim().isNotEmpty) count++;
    if (_sectionFilter.isNotEmpty) count++;
    if (_casteFilter.isNotEmpty) count++;
    if (_subCasteFilter.isNotEmpty) count++;
    if (_gotraFilter.isNotEmpty) count++;
    if (_religionFilter.isNotEmpty) count++;
    if (_genderFilter.isNotEmpty) count++;
    if (_partyFilter.isNotEmpty) count++;
    if (_mobileFilter.isNotEmpty) count++;
    if (_duplicateFilter.isNotEmpty) count++;
    if (_missingFieldFilter.isNotEmpty) count++;
    if (_houseCtrl.text.trim().isNotEmpty) count++;
    if (_verificationFilter.isNotEmpty) count++;
    if (_favoriteOnly) count++;
    if (_familyMode) count++;
    if (_minAgeCtrl.text.trim().isNotEmpty ||
        _maxAgeCtrl.text.trim().isNotEmpty) {
      count++;
    }
    return count;
  }

  void _resetAllFilters() {
    setState(() {
      _searchCtrl.clear();
      _partCtrl.clear();
      _houseCtrl.clear();
      _minAgeCtrl.clear();
      _maxAgeCtrl.clear();
      _samitiFilter = '';
      _gpFilter = '';
      _villageFilter = '';
      _wardFilter = '';
      _sectionFilter = '';
      _casteFilter = '';
      _subCasteFilter = '';
      _gotraFilter = '';
      _religionFilter = '';
      _genderFilter = '';
      _partyFilter = '';
      _mobileFilter = '';
      _duplicateFilter = '';
      _missingFieldFilter = '';
      _verificationFilter = '';
      _favoriteOnly = false;
      _familyMode = false;
      _selectedIds.clear();
    });
    _loadPage(resetPage: true);
  }

  Map<String, String?> _buildQuery({int? page, int? limit}) {
    final q = <String, String?>{
      ...widget.initialFilters,
      'paged': 'true',
      'page': '${page ?? _page}',
      'limit': '${limit ?? _pageSize}',
    };
    void setOrDrop(String key, String val) {
      final t = val.trim();
      if (t.isNotEmpty) {
        q[key] = t;
      } else {
        q.remove(key);
      }
    }

    setOrDrop('q', _searchCtrl.text);
    setOrDrop('partNumber', _partCtrl.text);
    setOrDrop('samiti', _samitiFilter);
    q.remove('tehsil');
    setOrDrop('gramPanchayat', _gpFilter);
    setOrDrop('village', _villageFilter);
    setOrDrop('municipalWardNumber', _wardFilter);
    q.remove('wardNumber');
    setOrDrop('sectionName', _sectionFilter);
    setOrDrop('caste', _casteFilter);
    setOrDrop('subCaste', _subCasteFilter);
    setOrDrop('gotra', _gotraFilter);
    setOrDrop('religion', _religionFilter);
    setOrDrop('gender', _genderFilter);
    setOrDrop('partyPreference', _partyFilter);
    setOrDrop('houseNumber', _houseCtrl.text);
    setOrDrop('verificationStatus', _verificationFilter);
    setOrDrop('minAge', _minAgeCtrl.text);
    setOrDrop('maxAge', _maxAgeCtrl.text);
    setOrDrop('duplicateFilter', _duplicateFilter);

    for (final k in const [
      'hasMobile',
      'missingMobile',
      'missingCaste',
      'missingSubCaste',
      'missingGotra',
      'houseFilter',
      'missingVillage',
      'missingSection',
      'missingAge',
    ]) {
      q.remove(k);
    }

    if (_mobileFilter == 'has_mobile') q['hasMobile'] = 'true';
    if (_mobileFilter == 'no_mobile' || _missingFieldFilter == 'mobile') {
      q['missingMobile'] = 'true';
    }
    if (_missingFieldFilter == 'caste') q['missingCaste'] = 'true';
    if (_missingFieldFilter == 'subCaste') q['missingSubCaste'] = 'true';
    if (_missingFieldFilter == 'gotra') q['missingGotra'] = 'true';
    if (_missingFieldFilter == 'house') q['houseFilter'] = 'missing';
    if (_missingFieldFilter == 'village') q['missingVillage'] = 'true';
    if (_missingFieldFilter == 'section') q['missingSection'] = 'true';
    if (_missingFieldFilter == 'age') q['missingAge'] = 'true';

    if (_favoriteOnly) {
      q['favorite'] = 'true';
    } else {
      q.remove('favorite');
    }

    if (_familyMode) {
      q['sort'] = 'family';
    } else {
      q.remove('sort');
    }

    return q;
  }

  Future<void> _loadPage({bool resetPage = true}) async {
    if (resetPage) _page = 1;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await api.getQuery('/api/members', _buildQuery());
      if (!mounted) return;
      final dynamic rawItems = res['items'] ?? res['data'];
      final list = (rawItems is List ? rawItems : const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      final totalPages =
          res['pages'] is num ? (res['pages'] as num).toInt() : 1;
      final total =
          res['total'] is num ? (res['total'] as num).toInt() : list.length;
      setState(() {
        _rows = list;
        _totalPages = totalPages < 1 ? 1 : totalPages;
        _total = total;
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

  void _onSearchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) _loadPage(resetPage: true);
    });
  }

  void _copyToClipboard(String field, String label, dynamic value) {
    final text = '${value ?? ''}'.trim();
    if (text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('खाली मान कॉपी नहीं किया जा सकता।')),
      );
      return;
    }
    setState(() {
      _copiedField = field;
      _copiedLabel = label;
      _copiedValue = value;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('📋 "$text" ($label) कॉपी हो गया — पंक्तियां चुनकर पेस्ट करें'),
        duration: const Duration(milliseconds: 1600),
      ),
    );
  }

  Future<void> _pasteClipboardToSelected() async {
    if (_copiedField == null || _selectedIds.isEmpty) return;
    try {
      final res = await api.post('/api/members/bulk-field-update', {
        'memberIds': _selectedIds.toList(),
        'updates': {_copiedField!: _copiedValue},
      });
      await OfflineVoterCache.clear();
      api.notifyDataChanged();
      if (!mounted) return;
      await _loadPage(resetPage: false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
                '✅ ${res['modifiedCount'] ?? _selectedIds.length} मतदाताओं में $_copiedLabel पेस्ट हो गया'),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('पेस्ट त्रुटि: $e')));
    }
  }

  void _selectFamilyFromRow(Map<String, dynamic> row) {
    final part = '${row['partNumber'] ?? ''}'.trim();
    final house = '${row['houseNumber'] ?? ''}'.trim();
    final village = '${row['village'] ?? ''}'.trim();
    final section = '${row['sectionName'] ?? ''}'.trim();
    if (house.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('इस मतदाता का मकान नंबर खाली है।')),
      );
      return;
    }
    final matchingIds = <String>{};
    for (final r in _rows) {
      final rId = '${r['_id'] ?? ''}'.trim();
      if (rId.isEmpty) continue;
      final samePart = part.isEmpty || '${r['partNumber'] ?? ''}'.trim() == part;
      final sameHouse = '${r['houseNumber'] ?? ''}'.trim().toLowerCase() ==
          house.toLowerCase();
      final sameVillage =
          village.isEmpty || '${r['village'] ?? ''}'.trim() == village;
      final sameSec =
          section.isEmpty || '${r['sectionName'] ?? ''}'.trim() == section;
      if (samePart && sameHouse && sameVillage && sameSec) {
        matchingIds.add(rId);
      }
    }
    setState(() => _selectedIds.addAll(matchingIds));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
            '🏠 मकान नं. $house के ${matchingIds.length} सदस्य चुने गए'),
      ),
    );
  }

  void _filterFamilyFromRow(Map<String, dynamic> row) {
    final part = '${row['partNumber'] ?? ''}'.trim();
    final house = '${row['houseNumber'] ?? ''}'.trim();
    final village = '${row['village'] ?? ''}'.trim();
    final section = '${row['sectionName'] ?? ''}'.trim();
    if (house.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('इस मतदाता का मकान नंबर खाली है।')),
      );
      return;
    }
    setState(() {
      if (part.isNotEmpty) _partCtrl.text = part;
      if (village.isNotEmpty) _villageFilter = village;
      if (section.isNotEmpty) _sectionFilter = section;
      _houseCtrl.text = house;
      _familyMode = true;
    });
    _loadPage(resetPage: true);
  }

  Future<void> _showFamilyRowMenu(Map<String, dynamic> row) async {
    final house = '${row['houseNumber'] ?? ''}'.trim();
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(
          'परिवार विकल्प${house.isNotEmpty ? " (मकान नं. $house)" : ""}',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
        ),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 'select'),
            child: const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.checklist_rounded, color: blue),
              title: Text('इस परिवार के सभी सदस्य चुनें'),
              subtitle: Text('समान भाग + गाँव + अनुभाग + मकान नं. वाले चुनें'),
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 'filter'),
            child: const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.home_work_rounded, color: green),
              title: Text('केवल यही परिवार दिखाएं'),
              subtitle: Text('पूरे घर के सदस्यों को एक साथ फ़िल्टर करके देखें'),
            ),
          ),
        ],
      ),
    );
    if (action == 'select') _selectFamilyFromRow(row);
    if (action == 'filter') _filterFamilyFromRow(row);
  }

  Future<String?> _pickDbFieldOption({
    required String field,
    required String title,
    String currentSamiti = '',
    String currentGp = '',
    String currentVillage = '',
    String currentPart = '',
  }) =>
      showFieldDropdownPicker(
        context,
        field: field,
        title: title,
        currentSamiti: currentSamiti,
        currentGp: currentGp,
        currentVillage: currentVillage,
        currentPart: currentPart,
        allowClear: true,
        allowCustomAdd: false,
      );

  Future<void> _pickSimpleChoice({
    required String title,
    required Map<String, String> options,
    required String current,
    required ValueChanged<String> onSelected,
  }) async {
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(title,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        children: [
          RadioListTile<String>(
            value: '',
            groupValue: current,
            title: const Text('सभी (फ़िल्टर हटाएं)'),
            onChanged: (v) => Navigator.pop(ctx, v ?? ''),
          ),
          ...options.entries.map(
            (e) => RadioListTile<String>(
              value: e.key,
              groupValue: current,
              title: Text(e.value),
              onChanged: (v) => Navigator.pop(ctx, v ?? ''),
            ),
          ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    onSelected(picked);
  }

  Future<void> _openAllFiltersSheet() async {
    var nextSamiti = _samitiFilter;
    var nextGp = _gpFilter;
    var nextVillage = _villageFilter;
    var nextWard = _wardFilter;
    var nextSection = _sectionFilter;
    var nextCaste = _casteFilter;
    var nextSubCaste = _subCasteFilter;
    var nextGotra = _gotraFilter;
    var nextReligion = _religionFilter;
    var nextGender = _genderFilter;
    var nextParty = _partyFilter;
    var nextMobile = _mobileFilter;
    var nextMissingField = _missingFieldFilter;
    var nextVerif = _verificationFilter;
    var nextFav = _favoriteOnly;
    var nextFamily = _familyMode;
    final nextPartCtrl = TextEditingController(text: _partCtrl.text.trim());
    final nextHouseCtrl = TextEditingController(text: _houseCtrl.text.trim());
    final nextMinAgeCtrl = TextEditingController(text: _minAgeCtrl.text.trim());
    final nextMaxAgeCtrl = TextEditingController(text: _maxAgeCtrl.text.trim());

    final apply = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          Widget pickerTile({
            required String label,
            required String value,
            required IconData icon,
            required VoidCallback onTap,
          }) =>
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(icon, color: blue, size: 20),
                title: Text(label,
                    style: const TextStyle(
                        fontSize: 12.5, fontWeight: FontWeight.w800)),
                subtitle: Text(
                  value.isEmpty ? 'सभी' : value,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: value.isEmpty ? muted : navy,
                  ),
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: onTap,
              );

          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.88,
            minChildSize: 0.5,
            maxChildSize: 0.95,
            builder: (_, scrollCtrl) => SafeArea(
              top: false,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                    child: Row(
                      children: [
                        const Icon(Icons.tune_rounded, color: navy),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'शीट के सभी फ़िल्टर',
                            style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w900,
                                color: navy),
                          ),
                        ),
                        TextButton(
                          onPressed: () {
                            setSheetState(() {
                              nextSamiti = '';
                              nextGp = '';
                              nextVillage = '';
                              nextWard = '';
                              nextSection = '';
                              nextCaste = '';
                              nextSubCaste = '';
                              nextGotra = '';
                              nextReligion = '';
                              nextGender = '';
                              nextParty = '';
                              nextMobile = '';
                              nextMissingField = '';
                              nextVerif = '';
                              nextFav = false;
                              nextFamily = false;
                              nextPartCtrl.clear();
                              nextHouseCtrl.clear();
                              nextMinAgeCtrl.clear();
                              nextMaxAgeCtrl.clear();
                            });
                          },
                          child: const Text('सब साफ़ करें'),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: ListView(
                      controller: scrollCtrl,
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      children: [
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          value: nextFamily,
                          onChanged: (v) =>
                              setSheetState(() => nextFamily = v),
                          title: const Text(
                            '🏠 परिवार क्रम (समान गाँव + अनुभाग + मकान नं.)',
                            style: TextStyle(
                                fontWeight: FontWeight.w800, fontSize: 13.5),
                          ),
                          subtitle: const Text(
                            'एक ही घर के सभी सदस्यों को एक साथ नीचे-ऊपर दिखाएगा',
                            style: TextStyle(fontSize: 11.5),
                          ),
                        ),
                        const Divider(height: 14),
                        const Text('खाली डेटा फ़िल्टर (जल्दी भरने के लिए)',
                            style: TextStyle(
                                fontWeight: FontWeight.w900, color: blue)),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            ChoiceChip(
                              label: const Text('सभी रिकॉर्ड'),
                              selected: nextMissingField.isEmpty,
                              onSelected: (_) =>
                                  setSheetState(() => nextMissingField = ''),
                            ),
                            ..._missingFieldLabels.entries.map(
                              (e) => ChoiceChip(
                                label: Text(e.value),
                                selected: nextMissingField == e.key,
                                onSelected: (_) => setSheetState(
                                    () => nextMissingField = e.key),
                              ),
                            ),
                          ],
                        ),
                        const Divider(height: 20),
                        const Text('क्षेत्र व मतदान केंद्र',
                            style: TextStyle(
                                fontWeight: FontWeight.w900, color: blue)),
                        pickerTile(
                          label: 'समिति / तहसील',
                          value: nextSamiti,
                          icon: Icons.account_balance_outlined,
                          onTap: () async {
                            final v = await _pickDbFieldOption(
                                field: 'tehsil',
                                title: 'समिति / तहसील चुनें');
                            if (v != null) {
                              setSheetState(() {
                                if (v != nextSamiti) {
                                  nextGp = '';
                                  nextVillage = '';
                                }
                                nextSamiti = v;
                              });
                            }
                          },
                        ),
                        pickerTile(
                          label: 'ग्राम पंचायत',
                          value: nextGp,
                          icon: Icons.location_city_outlined,
                          onTap: () async {
                            final v = await _pickDbFieldOption(
                              field: 'gramPanchayat',
                              title: 'ग्राम पंचायत चुनें',
                              currentSamiti: nextSamiti,
                            );
                            if (v != null) {
                              setSheetState(() {
                                if (v != nextGp) nextVillage = '';
                                nextGp = v;
                              });
                            }
                          },
                        ),
                        pickerTile(
                          label: 'गाँव / क्षेत्र',
                          value: nextVillage,
                          icon: Icons.holiday_village_outlined,
                          onTap: () async {
                            final v = await _pickDbFieldOption(
                              field: 'village',
                              title: 'गाँव चुनें',
                              currentSamiti: nextSamiti,
                              currentGp: nextGp,
                            );
                            if (v != null) {
                              setSheetState(() => nextVillage = v);
                            }
                          },
                        ),
                        pickerTile(
                          label: 'वार्ड नंबर',
                          value: nextWard,
                          icon: Icons.map_outlined,
                          onTap: () async {
                            final v = await _pickDbFieldOption(
                              field: 'wardNumber',
                              title: 'वार्ड चुनें',
                              currentSamiti: nextSamiti,
                              currentGp: nextGp,
                              currentVillage: nextVillage,
                            );
                            if (v != null) setSheetState(() => nextWard = v);
                          },
                        ),
                        const SizedBox(height: 6),
                        TextField(
                          controller: nextPartCtrl,
                          decoration: InputDecoration(
                            labelText: 'भाग / बूथ नं. (जैसे 1 या 1,2,3)',
                            isDense: true,
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              tooltip: 'लिस्ट से चुनें',
                              icon: const Icon(Icons.list_alt_rounded),
                              onPressed: () async {
                                final v = await _pickDbFieldOption(
                                  field: 'partNumber',
                                  title: 'भाग संख्या चुनें',
                                  currentSamiti: nextSamiti,
                                  currentGp: nextGp,
                                  currentVillage: nextVillage,
                                );
                                if (v != null) {
                                  setSheetState(() => nextPartCtrl.text = v);
                                }
                              },
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        pickerTile(
                          label: 'अनुभाग / मोहल्ला',
                          value: nextSection,
                          icon: Icons.signpost_outlined,
                          onTap: () async {
                            final v = await _pickDbFieldOption(
                              field: 'sectionName',
                              title: 'अनुभाग चुनें',
                              currentSamiti: nextSamiti,
                              currentGp: nextGp,
                              currentVillage: nextVillage,
                              currentPart: nextPartCtrl.text.trim(),
                            );
                            if (v != null) {
                              setSheetState(() => nextSection = v);
                            }
                          },
                        ),
                        const Divider(height: 20),
                        const Text('जाति, उपजाति व गोत्र',
                            style: TextStyle(
                                fontWeight: FontWeight.w900, color: blue)),
                        pickerTile(
                          label: 'जाति',
                          value: nextCaste,
                          icon: Icons.diversity_3_rounded,
                          onTap: () async {
                            final v = await showCasteCascadePicker(
                              ctx,
                              field: 'caste',
                              title: 'जाति से फ़िल्टर करें',
                              allowCustomAdd: false,
                              clearLabel: 'सभी जातियां',
                            );
                            if (v != null) {
                              setSheetState(() {
                                if (v != nextCaste) {
                                  nextSubCaste = '';
                                  nextGotra = '';
                                }
                                nextCaste = v;
                              });
                            }
                          },
                        ),
                        pickerTile(
                          label: 'उपजाति',
                          value: nextSubCaste,
                          icon: Icons.account_tree_outlined,
                          onTap: () async {
                            final v = await showCasteCascadePicker(
                              ctx,
                              field: 'subCaste',
                              title: 'उपजाति से फ़िल्टर करें',
                              currentCaste: nextCaste,
                              allowCustomAdd: false,
                              clearLabel: 'सभी उपजातियां',
                            );
                            if (v != null) {
                              setSheetState(() {
                                if (v != nextSubCaste) nextGotra = '';
                                nextSubCaste = v;
                              });
                            }
                          },
                        ),
                        pickerTile(
                          label: 'गोत्र',
                          value: nextGotra,
                          icon: Icons.groups_outlined,
                          onTap: () async {
                            final v = await showCasteCascadePicker(
                              ctx,
                              field: 'gotra',
                              title: 'गोत्र से फ़िल्टर करें',
                              currentCaste: nextCaste,
                              currentSubCaste: nextSubCaste,
                              allowCustomAdd: false,
                              clearLabel: 'सभी गोत्र',
                            );
                            if (v != null) setSheetState(() => nextGotra = v);
                          },
                        ),
                        const Divider(height: 20),
                        const Text('जनसांख्यिकी, पार्टी व संपर्क',
                            style: TextStyle(
                                fontWeight: FontWeight.w900, color: blue)),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            ChoiceChip(
                              label: const Text('सभी लिंग'),
                              selected: nextGender.isEmpty,
                              onSelected: (_) =>
                                  setSheetState(() => nextGender = ''),
                            ),
                            ..._genderLabels.entries.map(
                              (e) => ChoiceChip(
                                label: Text(e.value),
                                selected: nextGender == e.key,
                                onSelected: (_) =>
                                    setSheetState(() => nextGender = e.key),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            ChoiceChip(
                              label: const Text('सभी पार्टी'),
                              selected: nextParty.isEmpty,
                              onSelected: (_) =>
                                  setSheetState(() => nextParty = ''),
                            ),
                            ..._partyLabels.entries.map(
                              (e) => ChoiceChip(
                                label: Text(e.value),
                                selected: nextParty == e.key,
                                onSelected: (_) =>
                                    setSheetState(() => nextParty = e.key),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            ChoiceChip(
                              label: const Text('सभी मोबाइल'),
                              selected: nextMobile.isEmpty,
                              onSelected: (_) =>
                                  setSheetState(() => nextMobile = ''),
                            ),
                            ChoiceChip(
                              label: const Text('📱 मोबाइल वाले'),
                              selected: nextMobile == 'has_mobile',
                              onSelected: (_) =>
                                  setSheetState(() => nextMobile = 'has_mobile'),
                            ),
                            ChoiceChip(
                              label: const Text('🚫 बिना मोबाइल'),
                              selected: nextMobile == 'no_mobile',
                              onSelected: (_) =>
                                  setSheetState(() => nextMobile = 'no_mobile'),
                            ),
                            ChoiceChip(
                              label: const Text('⭐ केवल पसंदीदा'),
                              selected: nextFav,
                              onSelected: (v) =>
                                  setSheetState(() => nextFav = v),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            ChoiceChip(
                              label: const Text('सभी धर्म'),
                              selected: nextReligion.isEmpty,
                              onSelected: (_) =>
                                  setSheetState(() => nextReligion = ''),
                            ),
                            ChoiceChip(
                              label: const Text('हिन्दू'),
                              selected: nextReligion == 'hindu',
                              onSelected: (_) =>
                                  setSheetState(() => nextReligion = 'hindu'),
                            ),
                            ChoiceChip(
                              label: const Text('मुस्लिम'),
                              selected: nextReligion == 'muslim',
                              onSelected: (_) =>
                                  setSheetState(() => nextReligion = 'muslim'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            ChoiceChip(
                              label: const Text('सभी सत्यापन'),
                              selected: nextVerif.isEmpty,
                              onSelected: (_) =>
                                  setSheetState(() => nextVerif = ''),
                            ),
                            ..._verificationLabels.entries.map(
                              (e) => ChoiceChip(
                                label: Text(e.value),
                                selected: nextVerif == e.key,
                                onSelected: (_) =>
                                    setSheetState(() => nextVerif = e.key),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: nextHouseCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'मकान नंबर',
                                  isDense: true,
                                  border: OutlineInputBorder(),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: nextMinAgeCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'न्यूनतम उम्र',
                                  isDense: true,
                                  border: OutlineInputBorder(),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: nextMaxAgeCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'अधिकतम उम्र',
                                  isDense: true,
                                  border: OutlineInputBorder(),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('रद्द करें'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: FilledButton.icon(
                            onPressed: () => Navigator.pop(ctx, true),
                            icon: const Icon(Icons.check_rounded),
                            label: const Text('फ़िल्टर लागू करें'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    if (apply == true && mounted) {
      setState(() {
        _samitiFilter = nextSamiti;
        _gpFilter = nextGp;
        _villageFilter = nextVillage;
        _wardFilter = nextWard;
        _sectionFilter = nextSection;
        _casteFilter = nextCaste;
        _subCasteFilter = nextSubCaste;
        _gotraFilter = nextGotra;
        _religionFilter = nextReligion;
        _genderFilter = nextGender;
        _partyFilter = nextParty;
        _mobileFilter = nextMobile;
        _missingFieldFilter = nextMissingField;
        _verificationFilter = nextVerif;
        _favoriteOnly = nextFav;
        _familyMode = nextFamily;
        _partCtrl.text = nextPartCtrl.text.trim();
        _houseCtrl.text = nextHouseCtrl.text.trim();
        _minAgeCtrl.text = nextMinAgeCtrl.text.trim();
        _maxAgeCtrl.text = nextMaxAgeCtrl.text.trim();
      });
      _loadPage(resetPage: true);
    }
    nextPartCtrl.dispose();
    nextHouseCtrl.dispose();
    nextMinAgeCtrl.dispose();
    nextMaxAgeCtrl.dispose();
  }

  Future<bool> _confirmDiscardOrSavePending() async {
    if (_pendingEdits.isEmpty) return true;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.save_as_rounded, color: orange),
            SizedBox(width: 8),
            Expanded(child: Text('बिना सेव किए बदलाव बाकी हैं')),
          ],
        ),
        content: Text(
          'आपने ${_pendingEdits.length} मतदाता रिकॉर्ड में बदलाव किए हैं जो अभी सेव नहीं हुए हैं। आगे बढ़ने से पहले क्या करना चाहते हैं?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'cancel'),
            child: const Text('रुकें'),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, 'discard'),
            child: const Text('बिना सेव छोड़ें'),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: green),
            onPressed: () => Navigator.pop(ctx, 'save'),
            icon: const Icon(Icons.save_rounded, size: 18),
            label: Text('सेव करें (${_pendingEdits.length})'),
          ),
        ],
      ),
    );
    if (choice == 'save') {
      return await _saveAllDrafts();
    }
    if (choice == 'discard') {
      _clearDraftState(restoreRows: true);
      return true;
    }
    return false;
  }

  void _clearDraftState({bool restoreRows = false}) {
    setState(() {
      if (restoreRows) {
        for (final entry in _originalSnapshots.entries) {
          final rowIdx = _rows.indexWhere((r) => '${r['_id'] ?? ''}' == entry.key);
          if (rowIdx != -1) {
            for (final kv in entry.value.entries) {
              _rows[rowIdx][kv.key] = kv.value;
            }
          }
        }
      }
      _pendingEdits.clear();
      _originalSnapshots.clear();
      _undoStack.clear();
      _redoStack.clear();
    });
  }

  void _syncPendingField(String id, String field, dynamic currentValue) {
    final orig = _originalSnapshots[id];
    final isBackToOriginal = orig != null &&
        orig.containsKey(field) &&
        '${orig[field] ?? ''}' == '${currentValue ?? ''}';
    if (isBackToOriginal) {
      _pendingEdits[id]?.remove(field);
      if (_pendingEdits[id]?.isEmpty ?? false) {
        _pendingEdits.remove(id);
      }
    } else {
      _pendingEdits.putIfAbsent(id, () => <String, dynamic>{})[field] =
          currentValue;
    }
  }

  void _scrollToMemberRow(String memberId) {
    final idx = _rows.indexWhere((r) => '${r['_id'] ?? ''}' == memberId);
    if (idx == -1 || !_verticalCtrl.hasClients) return;
    final targetOffset = (idx * 50.0 - 120.0).clamp(
      0.0,
      _verticalCtrl.position.maxScrollExtent,
    );
    _verticalCtrl.animateTo(
      targetOffset,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  void _undoLastEdit() {
    if (_undoStack.isEmpty) return;
    final action = _undoStack.removeLast();
    _redoStack.add(action);
    setState(() {
      final rowIdx =
          _rows.indexWhere((r) => '${r['_id'] ?? ''}' == action.memberId);
      if (rowIdx != -1) {
        _rows[rowIdx][action.field] = action.oldValue;
      }
      _syncPendingField(action.memberId, action.field, action.oldValue);
      _lastEditedMemberId = action.memberId;
      _lastEditedField = action.field;
      _lastEditedName = action.memberName;
    });
    _scrollToMemberRow(action.memberId);
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('↩ Undo: ${action.memberName} (${action.field}) वापस किया गया'),
        duration: const Duration(milliseconds: 1400),
      ),
    );
  }

  void _redoLastEdit() {
    if (_redoStack.isEmpty) return;
    final action = _redoStack.removeLast();
    _undoStack.add(action);
    setState(() {
      final rowIdx =
          _rows.indexWhere((r) => '${r['_id'] ?? ''}' == action.memberId);
      if (rowIdx != -1) {
        _rows[rowIdx][action.field] = action.newValue;
      }
      _syncPendingField(action.memberId, action.field, action.newValue);
      _lastEditedMemberId = action.memberId;
      _lastEditedField = action.field;
      _lastEditedName = action.memberName;
    });
    _scrollToMemberRow(action.memberId);
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('↪ Redo: ${action.memberName} (${action.field}) फिर लागू किया गया'),
        duration: const Duration(milliseconds: 1400),
      ),
    );
  }

  void _jumpToLastEdited() {
    final id = _lastEditedMemberId;
    if (id == null || id.isEmpty) return;
    final idx = _rows.indexWhere((r) => '${r['_id'] ?? ''}' == id);
    if (idx == -1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('अंतिम एडिट किया गया मतदाता इस पेज पर नहीं है।'),
        ),
      );
      return;
    }
    _scrollToMemberRow(id);
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '📍 अंतिम एडिट: ${_lastEditedName ?? 'मतदाता'} (पंक्ति #${idx + 1})',
        ),
        duration: const Duration(milliseconds: 1500),
      ),
    );
  }

  Future<bool> _saveAllDrafts() async {
    if (_pendingEdits.isEmpty || _savingDrafts) return true;
    setState(() => _savingDrafts = true);
    int savedCount = 0;
    final failedIds = <String>[];
    final entries = _pendingEdits.entries
        .map((e) => MapEntry(e.key, Map<String, dynamic>.from(e.value)))
        .toList();
    try {
      for (final entry in entries) {
        try {
          await api.put('/api/members/${entry.key}', entry.value);
          savedCount++;
          _pendingEdits.remove(entry.key);
          _originalSnapshots.remove(entry.key);
        } catch (_) {
          failedIds.add(entry.key);
        }
      }
      if (savedCount > 0) {
        await OfflineVoterCache.clear();
        api.notifyDataChanged();
      }
      if (!mounted) return failedIds.isEmpty;
      setState(() {
        _savingDrafts = false;
        if (failedIds.isEmpty) {
          _undoStack.clear();
          _redoStack.clear();
        }
      });
      ScaffoldMessenger.of(context).clearSnackBars();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: failedIds.isEmpty ? green : orange,
          content: Text(
            failedIds.isEmpty
                ? '✅ $savedCount मतदाताओं के सभी बदलाव सुरक्षित सेव हो गए!'
                : '⚠️ $savedCount सेव हुए, ${failedIds.length} में त्रुटि आई — दोबारा प्रयास करें।',
          ),
        ),
      );
      return failedIds.isEmpty;
    } catch (e) {
      if (mounted) {
        setState(() => _savingDrafts = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('सेव त्रुटि: $e')),
        );
      }
      return false;
    }
  }

  Future<void> _updateCell(
    Map<String, dynamic> row,
    Map<String, dynamic> updates,
  ) async {
    final id = '${row['_id'] ?? ''}'.trim();
    if (id.isEmpty) return;
    final rowIdx = _rows.indexWhere((r) => '${r['_id'] ?? ''}' == id);
    final memberName = '${row['name'] ?? 'मतदाता'}'.trim();
    var anyChanged = false;

    setState(() {
      for (final entry in updates.entries) {
        final field = entry.key;
        final newVal = entry.value;
        final oldVal = row[field];
        if ('${oldVal ?? ''}' == '${newVal ?? ''}') continue;

        anyChanged = true;
        final snap = _originalSnapshots.putIfAbsent(id, () => <String, dynamic>{});
        if (!snap.containsKey(field)) {
          snap[field] = oldVal;
        }
        row[field] = newVal;
        _undoStack.add(
          _SpreadsheetEditAction(
            memberId: id,
            memberName: memberName,
            field: field,
            oldValue: oldVal,
            newValue: newVal,
            rowIndex: rowIdx,
          ),
        );
        _redoStack.clear();
        _syncPendingField(id, field, newVal);
        _lastEditedMemberId = id;
        _lastEditedField = field;
        _lastEditedName = memberName;
      }
    });

    if (!anyChanged) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '✏️ ड्राफ्ट में बदला गया (${_pendingEdits.length} बाकी) — ऊपर "सेव करें" दबाएं या Undo करें',
        ),
        duration: const Duration(milliseconds: 1600),
      ),
    );
  }

  Future<void> _applyBulkFindReplace({
    required String matchField,
    required String oldVal,
    required Map<String, dynamic> updates,
    required bool scopePartOnly,
    required String partNumber,
    String matchMode = 'exact',
    bool allDatabase = false,
  }) async {
    try {
      final scope = <String, dynamic>{};
      if (!allDatabase) {
        if (scopePartOnly && partNumber.trim().isNotEmpty) {
          scope['partNumber'] = partNumber.trim();
        } else if (_partCtrl.text.trim().isNotEmpty) {
          scope['partNumber'] = _partCtrl.text.trim();
        }
        if (_villageFilter.isNotEmpty && matchField != 'village') {
          scope['village'] = _villageFilter;
        }
        if (_gpFilter.isNotEmpty && matchField != 'gramPanchayat') {
          scope['gramPanchayat'] = _gpFilter;
        }
        if (_samitiFilter.isNotEmpty && matchField != 'tehsil') {
          scope['samiti'] = _samitiFilter;
        }
      }

      final res = await api.post('/api/members/bulk-field-update', {
        'matchField': matchField,
        'matchValue': oldVal,
        'matchMode': matchMode,
        'scope': scope,
        'updates': updates,
      });
      await OfflineVoterCache.clear();
      api.notifyDataChanged();
      if (!mounted) return;
      await _loadPage(resetPage: false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
                '✅ ${res['modifiedCount'] ?? 0} रिकॉर्ड एक साथ अपडेट हुए'),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('त्रुटि: $e')));
    }
  }

  Future<void> _openFindReplaceDialog() async {
    const fieldOptions = <String, String>{
      'village': 'गाँव (Village)',
      'sectionName': 'अनुभाग / मोहल्ला',
      'gramPanchayat': 'ग्राम पंचायत',
      'tehsil': 'तहसील / पंचायत समिति',
      'caste': 'जाति (Caste)',
      'subCaste': 'उपजाति (Sub-Caste)',
      'gotra': 'गोत्र (Gotra)',
      'name': 'मतदाता का नाम',
      'guardianName': 'पिता / पति का नाम',
    };
    var selectedField = 'village';
    final oldCtrl = TextEditingController();
    final newCtrl = TextEditingController();
    var containsWord = false;
    var allDatabase = true;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.find_replace_rounded, color: blue),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'एक साथ नाम / शब्द बदलें',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: selectedField,
                  decoration: const InputDecoration(
                    labelText: 'कौन-सा फ़ील्ड बदलना है?',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: fieldOptions.entries
                      .map((e) => DropdownMenuItem(
                            value: e.key,
                            child: Text(e.value),
                          ))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setDlg(() => selectedField = v);
                  },
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: oldCtrl,
                  decoration: InputDecoration(
                    labelText: 'पुराना गलत नाम / शब्द (बोलें या लिखें)',
                    border: const OutlineInputBorder(),
                    isDense: true,
                    suffixIcon: VoiceMicSuffix(
                      controller: oldCtrl,
                      onChanged: (_) => setDlg(() {}),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: newCtrl,
                  decoration: InputDecoration(
                    labelText: 'नया सही नाम / शब्द (बोलें या लिखें)',
                    border: const OutlineInputBorder(),
                    isDense: true,
                    suffixIcon: VoiceMicSuffix(
                      controller: newCtrl,
                      onChanged: (_) => setDlg(() {}),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: containsWord,
                  onChanged: (v) => setDlg(() => containsWord = v),
                  title: const Text(
                    'जहाँ भी यह शब्द आए वहाँ बदलें',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                  ),
                  subtitle: const Text(
                    'चालू करने पर किसी बड़े नाम के अंदर का शब्द भी बदल जाएगा',
                    style: TextStyle(fontSize: 11),
                  ),
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: allDatabase,
                  onChanged: (v) => setDlg(() => allDatabase = v),
                  title: const Text(
                    'पूरे डेटाबेस (सभी भागों) में बदलें',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('रद्द करें'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.done_all_rounded, size: 18),
              label: const Text('सब बदलें'),
            ),
          ],
        ),
      ),
    );

    final oldVal = oldCtrl.text.trim();
    final newVal = newCtrl.text.trim();
    oldCtrl.dispose();
    newCtrl.dispose();

    if (ok != true || oldVal.isEmpty || newVal.isEmpty || oldVal == newVal) {
      return;
    }
    await _applyBulkFindReplace(
      matchField: selectedField,
      oldVal: oldVal,
      updates: {selectedField: newVal},
      scopePartOnly: !allDatabase,
      partNumber: _partCtrl.text.trim(),
      matchMode: containsWord ? 'contains' : 'exact',
      allDatabase: allDatabase,
    );
  }

  Future<void> _editTextCell(
    Map<String, dynamic> row, {
    required String field,
    required String label,
    String? initialValue,
    bool number = false,
    int maxLines = 1,
    bool allowBulkSimilar = true,
  }) async {
    final oldVal = (initialValue ?? '${row[field] ?? ''}').trim();
    final ctrl = TextEditingController(text: oldVal);
    bool applySimilar = false;
    bool scopePartOnly = true;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Row(
            children: [
              Expanded(child: Text('$label एडिट करें')),
              if (oldVal.isNotEmpty)
                IconButton(
                  tooltip: 'मान कॉपी करें',
                  onPressed: () {
                    Navigator.pop(ctx, false);
                    _copyToClipboard(field, label, oldVal);
                  },
                  icon: const Icon(Icons.copy_rounded, size: 18),
                ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ctrl,
                autofocus: true,
                maxLines: maxLines,
                keyboardType:
                    number ? TextInputType.number : TextInputType.text,
                decoration: InputDecoration(
                  labelText: label,
                  border: const OutlineInputBorder(),
                  suffixIcon: number
                      ? null
                      : VoiceMicSuffix(
                          controller: ctrl,
                          onChanged: (_) => setDlgState(() {}),
                        ),
                ),
              ),
              if (allowBulkSimilar && oldVal.isNotEmpty && !number) ...[
                const SizedBox(height: 10),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: applySimilar,
                  onChanged: (v) =>
                      setDlgState(() => applySimilar = v == true),
                  title: Text(
                    'इस जैसे सभी बदलें ("$oldVal" → नया)',
                    style: const TextStyle(
                        fontSize: 12.5, fontWeight: FontWeight.w700),
                  ),
                ),
                if (applySimilar &&
                    '${row['partNumber'] ?? ''}'.trim().isNotEmpty)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    value: scopePartOnly,
                    onChanged: (v) =>
                        setDlgState(() => scopePartOnly = v ?? true),
                    title: Text(
                      'केवल भाग ${row['partNumber']} में लागू करें',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('रद्द करें'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('लागू करें'),
            ),
          ],
        ),
      ),
    );
    final newVal = ctrl.text.trim();
    ctrl.dispose();
    if (confirmed != true) return;
    final dynamic value = number ? (int.tryParse(newVal) ?? newVal) : newVal;
    if (applySimilar && oldVal.isNotEmpty && newVal != oldVal) {
      await _applyBulkFindReplace(
        matchField: field,
        oldVal: oldVal,
        updates: {field: value},
        scopePartOnly: scopePartOnly,
        partNumber: '${row['partNumber'] ?? ''}',
      );
    } else {
      await _updateCell(row, {field: value});
    }
  }

  Future<void> _editDropdownFieldCell(
    Map<String, dynamic> row, {
    required String field,
    required String label,
  }) async {
    final oldVal = '${row[field] ?? ''}'.trim();
    final picked = await showFieldDropdownPicker(
      context,
      field: field,
      title: '$label चुनें (या बोलकर/लिखकर सुधारें)',
      initialValue: oldVal,
      currentSamiti: '${row['tehsil'] ?? ''}'.trim(),
      currentGp: '${row['gramPanchayat'] ?? ''}'.trim(),
      currentVillage: '${row['village'] ?? ''}'.trim(),
      currentPart: '${row['partNumber'] ?? ''}'.trim(),
    );
    if (picked == null || !mounted) return;
    if (oldVal.isNotEmpty && picked != oldVal) {
      final scopeChoice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('$label बदलें'),
          content: Text(
            '"$oldVal" → "$picked" कहाँ-कहाँ लागू करना है?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'single'),
              child: const Text('केवल यह 1'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.pop(ctx, 'all_part'),
              child: const Text('इस भाग में सभी'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'all_db'),
              child: const Text('पूरे डेटाबेस में सभी'),
            ),
          ],
        ),
      );
      if (scopeChoice == 'all_part' || scopeChoice == 'all_db') {
        await _applyBulkFindReplace(
          matchField: field,
          oldVal: oldVal,
          updates: {field: picked},
          scopePartOnly: scopeChoice == 'all_part',
          partNumber: '${row['partNumber'] ?? ''}',
          allDatabase: scopeChoice == 'all_db',
        );
        return;
      }
    }
    await _updateCell(row, {field: picked});
  }

  Future<void> _editCasteCell(
    Map<String, dynamic> row, {
    required String field,
    required String label,
  }) async {
    final currentCaste = '${row['caste'] ?? ''}'.trim();
    final currentSub = '${row['subCaste'] ?? ''}'.trim();
    final oldVal = '${row[field] ?? ''}'.trim();
    final picked = await showCasteCascadePicker(
      context,
      field: field,
      title: '$label चुनें (या नया जोड़ें)',
      currentCaste: currentCaste,
      currentSubCaste: currentSub,
      allowClear: true,
      allowCustomAdd: true,
      clearLabel: 'खाली छोड़ें / साफ़ करें',
    );
    if (picked == null || !mounted) return;

    final updates = <String, dynamic>{field: picked};
    if (field == 'caste' && picked != currentCaste) {
      updates['subCaste'] = '';
      updates['gotra'] = '';
    } else if (field == 'subCaste' && picked != currentSub) {
      updates['gotra'] = '';
    }
    if (oldVal.isNotEmpty && picked != oldVal) {
      final scopeChoice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('$label अपडेट विकल्प'),
          content: Text(
            'क्या "$oldVal" → "$picked" केवल इस मतदाता पर करें या इसी भाग में "$oldVal" वाले सभी मतदाताओं पर?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'single'),
              child: const Text('केवल यह 1'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.pop(ctx, 'all_part'),
              child: const Text('इस भाग में सभी'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'all_db'),
              child: const Text('पूरे डेटाबेस में सभी'),
            ),
          ],
        ),
      );
      if (scopeChoice == 'all_part' || scopeChoice == 'all_db') {
        await _applyBulkFindReplace(
          matchField: field,
          oldVal: oldVal,
          updates: updates,
          scopePartOnly: scopeChoice == 'all_part',
          partNumber: '${row['partNumber'] ?? ''}',
          allDatabase: scopeChoice == 'all_db',
        );
        return;
      }
    }
    await _updateCell(row, updates);
  }

  Future<void> _editChoiceCell(
    Map<String, dynamic> row, {
    required String field,
    required String title,
    required Map<String, String> choices,
    required String fallback,
  }) async {
    final current = '${row[field] ?? fallback}'.trim();
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(title),
        children: choices.entries
            .map(
              (entry) => RadioListTile<String>(
                value: entry.key,
                groupValue: current,
                title: Text(entry.value),
                onChanged: (v) => Navigator.pop(ctx, v),
              ),
            )
            .toList(),
      ),
    );
    if (picked == null || !mounted) return;
    await _updateCell(row, {field: picked});
  }

  Future<void> _bulkUpdateCaste() async {
    if (_selectedIds.isEmpty) return;
    String selectedCaste = '';
    String selectedSubCaste = '';
    String selectedGotra = '';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text('जाति / उपजाति अपडेट (${_selectedIds.length} मतदाता)'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('जाति (Caste)'),
                subtitle: Text(
                  selectedCaste.isEmpty
                      ? 'टैप करके चुनें या जोड़ें'
                      : selectedCaste,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: selectedCaste.isEmpty ? muted : navy,
                  ),
                ),
                trailing: const Icon(Icons.arrow_drop_down_circle_outlined),
                onTap: () async {
                  final v = await showCasteCascadePicker(
                    ctx,
                    field: 'caste',
                    title: 'जाति चुनें',
                    allowCustomAdd: true,
                  );
                  if (v != null) {
                    setDlgState(() {
                      if (v != selectedCaste) {
                        selectedSubCaste = '';
                        selectedGotra = '';
                      }
                      selectedCaste = v;
                    });
                  }
                },
              ),
              const Divider(height: 1),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('उपजाति (Sub-Caste)'),
                subtitle: Text(
                  selectedSubCaste.isEmpty
                      ? 'टैप करके चुनें या जोड़ें'
                      : selectedSubCaste,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: selectedSubCaste.isEmpty ? muted : navy,
                  ),
                ),
                trailing: const Icon(Icons.arrow_drop_down_circle_outlined),
                onTap: () async {
                  final v = await showCasteCascadePicker(
                    ctx,
                    field: 'subCaste',
                    title: 'उपजाति चुनें',
                    currentCaste: selectedCaste,
                    allowCustomAdd: true,
                  );
                  if (v != null) {
                    setDlgState(() {
                      if (v != selectedSubCaste) selectedGotra = '';
                      selectedSubCaste = v;
                    });
                  }
                },
              ),
              const Divider(height: 1),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('गोत्र (Gotra)'),
                subtitle: Text(
                  selectedGotra.isEmpty
                      ? 'टैप करके चुनें या जोड़ें'
                      : selectedGotra,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: selectedGotra.isEmpty ? muted : navy,
                  ),
                ),
                trailing: const Icon(Icons.arrow_drop_down_circle_outlined),
                onTap: () async {
                  final v = await showCasteCascadePicker(
                    ctx,
                    field: 'gotra',
                    title: 'गोत्र चुनें',
                    currentCaste: selectedCaste,
                    currentSubCaste: selectedSubCaste,
                    allowCustomAdd: true,
                  );
                  if (v != null) {
                    setDlgState(() => selectedGotra = v);
                  }
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('रद्द करें'),
            ),
            FilledButton(
              onPressed: (selectedCaste.isEmpty &&
                      selectedSubCaste.isEmpty &&
                      selectedGotra.isEmpty)
                  ? null
                  : () => Navigator.pop(ctx, true),
              child: const Text('सब पर लागू करें'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await api.post('/api/members/bulk-caste', {
        'memberIds': _selectedIds.toList(),
        if (selectedCaste.isNotEmpty) 'caste': selectedCaste,
        if (selectedSubCaste.isNotEmpty) 'subCaste': selectedSubCaste,
        if (selectedGotra.isNotEmpty) 'gotra': selectedGotra,
      });
      await OfflineVoterCache.clear();
      api.notifyDataChanged();
      if (!mounted) return;
      setState(() => _selectedIds.clear());
      await _loadPage(resetPage: false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('चयनित मतदाताओं की जाति अपडेट हो गई')),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('त्रुटि: $e')));
    }
  }

  Future<void> _bulkUpdateHouse() async {
    if (_selectedIds.isEmpty) return;
    final ctrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('मकान नंबर बदलें (${_selectedIds.length} मतदाता)'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'नया मकान नंबर',
            hintText: 'जैसे: 125 या 542 ख',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('रद्द करें'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('अपडेट करें'),
          ),
        ],
      ),
    );
    final newHouse = ctrl.text.trim();
    ctrl.dispose();
    if (confirmed != true || newHouse.isEmpty) return;
    try {
      await api.post('/api/members/bulk-house', {
        'memberIds': _selectedIds.toList(),
        'houseNumber': newHouse,
      });
      await OfflineVoterCache.clear();
      api.notifyDataChanged();
      if (!mounted) return;
      setState(() => _selectedIds.clear());
      await _loadPage(resetPage: false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('मकान नंबर "$newHouse" अपडेट हो गया')),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('त्रुटि: $e')));
    }
  }

  Future<void> _bulkUpdateParty() async {
    if (_selectedIds.isEmpty) return;
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('पार्टी चुनें (${_selectedIds.length} मतदाता)'),
        children: _partyLabels.entries
            .map(
              (e) => SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, e.key),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text(e.value,
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
              ),
            )
            .toList(),
      ),
    );
    if (picked == null || !mounted) return;
    try {
      await api.post('/api/members/bulk-party', {
        'memberIds': _selectedIds.toList(),
        'partyPreference': picked,
      });
      await OfflineVoterCache.clear();
      api.notifyDataChanged();
      if (!mounted) return;
      setState(() => _selectedIds.clear());
      await _loadPage(resetPage: false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('पार्टी "${_partyLabels[picked]}" अपडेट हो गई')),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('त्रुटि: $e')));
    }
  }

  Future<void> _exportCurrentSheet() async {
    if (_exporting) return;
    final scope = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Excel डाउनलोड विकल्प'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 'current_page'),
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.description_outlined, color: blue),
              title: Text('केवल यह पेज (${_rows.length} मतदाता)'),
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 'all'),
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.table_chart_outlined, color: green),
              title: Text('पूरी फ़िल्टर सूची (कुल $_total मतदाता)'),
            ),
          ),
        ],
      ),
    );
    if (scope == null || !mounted) return;

    setState(() => _exporting = true);
    try {
      final exportMembers = <Map<String, dynamic>>[];
      if (scope == 'current_page') {
        exportMembers.addAll(_rows);
      } else {
        var page = 1;
        while (exportMembers.length < 5000) {
          final res = await api.getQuery(
            '/api/members',
            _buildQuery(page: page, limit: 1000),
          );
          final dynamic rawItems = res['items'] ?? res['data'];
          final chunk = (rawItems is List ? rawItems : const [])
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          if (chunk.isEmpty) break;
          exportMembers.addAll(chunk);
          final totalPages =
              res['pages'] is num ? (res['pages'] as num).toInt() : 1;
          if (page >= totalPages) break;
          page++;
        }
      }

      if (exportMembers.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
                content: Text('एक्सपोर्ट करने के लिए कोई डेटा नहीं मिला।')),
          );
        }
        return;
      }

      const fields = [
        'partNumber',
        'voterSerial',
        'name',
        'guardianName',
        'voterId',
        'age',
        'gender',
        'mobile',
        'houseNumber',
        'village',
        'gramPanchayat',
        'sectionName',
        'caste',
        'subCaste',
        'gotra',
        'partyPreference',
        'occupation',
        'education',
        'organizationPost',
        'notes',
      ];
      final bytes = ExcelGenerator.createXlsx(
        members: exportMembers,
        fieldKeys: fields,
        sheetName: 'मतदाता शीट',
      );
      final savedPath = await saveBytes(
        'voters_sheet_${DateTime.now().millisecondsSinceEpoch}.xlsx',
        Uint8List.fromList(bytes),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            savedPath != null && savedPath.isNotEmpty
                ? '✅ ${exportMembers.length} मतदाता Excel में सेव: $savedPath'
                : '✅ ${exportMembers.length} मतदाता Excel फाइल तैयार हो गई।',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Export error: $e')));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  DataCell _editableCell(
    String value, {
    required VoidCallback onTap,
    VoidCallback? onLongPress,
    double maxWidth = 170,
    bool bold = false,
    bool isDirty = false,
    String? subtitle,
  }) {
    final text = value.trim().isEmpty ? '—' : value.trim();
    return DataCell(
      ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth, minWidth: 55),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
          decoration: isDirty
              ? BoxDecoration(
                  color: const Color(0xffFEF3C7),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: const Color(0xffF59E0B), width: 1),
                )
              : null,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isDirty) ...[
                const Icon(Icons.circle, size: 7, color: Color(0xffD97706)),
                const SizedBox(width: 4),
              ],
              Flexible(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: (bold || isDirty)
                            ? FontWeight.w800
                            : FontWeight.w600,
                        color: isDirty
                            ? const Color(0xff92400E)
                            : (text == '—' ? muted : navy),
                      ),
                    ),
                    if (subtitle != null && subtitle.trim().isNotEmpty)
                      Text(
                        subtitle.trim(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 10.5, color: muted),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.edit_outlined,
                size: 12,
                color: isDirty
                    ? const Color(0xffD97706)
                    : const Color(0xff94a3b8),
              ),
            ],
          ),
        ),
      ),
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }

  @override
  Widget build(BuildContext context) {
    final allPageIds = _rows
        .map((r) => '${r['_id'] ?? ''}')
        .where((id) => id.isNotEmpty)
        .toList();
    final allSelectedOnPage =
        allPageIds.isNotEmpty && allPageIds.every(_selectedIds.contains);
    final filterCount = _activeFilterCount;
    final embedded = !Navigator.of(context).canPop();
    final hasDraftTools = _pendingEdits.isNotEmpty ||
        _undoStack.isNotEmpty ||
        _redoStack.isNotEmpty ||
        _lastEditedMemberId != null;

    return Scaffold(
      backgroundColor: const Color(0xfff8fafc),
      appBar: embedded
          ? null
          : AppBar(
              title: const Text('एक्सेल शीट व्यू (तेज़ सर्च व एडिट)'),
              actions: [
                IconButton(
                  tooltip: 'एक साथ नाम / शब्द बदलें (Find & Replace)',
                  onPressed: _openFindReplaceDialog,
                  icon: const Icon(Icons.find_replace_rounded),
                ),
                IconButton(
                  tooltip: 'Refresh',
                  onPressed: _loading
                      ? null
                      : () async {
                          if (!await _confirmDiscardOrSavePending()) return;
                          _loadPage(resetPage: false);
                        },
                  icon: const Icon(Icons.refresh_rounded),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: FilledButton.icon(
                    onPressed: _exporting ? null : _exportCurrentSheet,
                    icon: _exporting
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.download_rounded, size: 18),
                    label: const Text('Excel'),
                  ),
                ),
              ],
            ),
      body: Column(
        children: [
          // Top Excel-style Search & Multi-Filter Bar
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: TextField(
                        controller: _searchCtrl,
                        onChanged: _onSearchChanged,
                        onSubmitted: (_) => _loadPage(resetPage: true),
                        decoration: InputDecoration(
                          hintText:
                              'नाम, जाति, उपजाति, गोत्र, EPIC, मोबाइल, मकान खोजें…',
                          prefixIcon: const Icon(Icons.search_rounded, size: 20),
                          suffixIcon: VoiceMicSuffix(
                            controller: _searchCtrl,
                            onChanged: _onSearchChanged,
                            onClear: () => _loadPage(resetPage: true),
                          ),
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 82,
                      child: TextField(
                        controller: _partCtrl,
                        keyboardType: TextInputType.text,
                        onSubmitted: (_) => _loadPage(resetPage: true),
                        onChanged: _onSearchChanged,
                        decoration: InputDecoration(
                          labelText: 'भाग नं.',
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonalIcon(
                      onPressed: _openAllFiltersSheet,
                      icon: const Icon(Icons.tune_rounded, size: 18),
                      label: Text(
                          filterCount > 0 ? 'फ़िल्टर ($filterCount)' : 'फ़िल्टर'),
                    ),
                    if (embedded) ...[
                      const SizedBox(width: 6),
                      IconButton(
                        tooltip: 'एक साथ नाम / शब्द बदलें (Find & Replace)',
                        onPressed: _openFindReplaceDialog,
                        icon: const Icon(Icons.find_replace_rounded, color: navy),
                      ),
                      IconButton(
                        tooltip: 'Refresh',
                        onPressed: _loading
                            ? null
                            : () async {
                                if (!await _confirmDiscardOrSavePending()) {
                                  return;
                                }
                                _loadPage(resetPage: false);
                              },
                        icon: const Icon(Icons.refresh_rounded, color: navy),
                      ),
                      FilledButton.icon(
                        onPressed: _exporting ? null : _exportCurrentSheet,
                        icon: _exporting
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.white),
                              )
                            : const Icon(Icons.download_rounded, size: 18),
                        label: const Text('Excel'),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      if (filterCount > 0 || _searchCtrl.text.trim().isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ActionChip(
                            avatar: const Icon(Icons.close_rounded,
                                size: 16, color: Colors.red),
                            label: const Text('फ़िल्टर हटाएं',
                                style: TextStyle(
                                    color: Colors.red,
                                    fontWeight: FontWeight.w700)),
                            onPressed: _resetAllFilters,
                          ),
                        ),
                      FilterChip(
                        avatar: const Icon(Icons.home_work_rounded, size: 16),
                        label: const Text('🏠 परिवार क्रम'),
                        selected: _familyMode,
                        onSelected: (v) {
                          setState(() => _familyMode = v);
                          _loadPage(resetPage: true);
                        },
                      ),
                      const SizedBox(width: 8),
                      FilterChip(
                        avatar: const Icon(Icons.warning_amber_rounded,
                            size: 16),
                        label: Text(_missingFieldFilter.isEmpty
                            ? 'खाली विवरण फ़िल्टर'
                            : (_missingFieldLabels[_missingFieldFilter] ??
                                _missingFieldFilter)),
                        selected: _missingFieldFilter.isNotEmpty,
                        onSelected: (_) => _pickSimpleChoice(
                          title: 'खाली जानकारी वाले मतदाता खोजें',
                          options: _missingFieldLabels,
                          current: _missingFieldFilter,
                          onSelected: (v) {
                            setState(() => _missingFieldFilter = v);
                            _loadPage(resetPage: true);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilterChip(
                        avatar: const Icon(Icons.account_balance_outlined,
                            size: 16),
                        label: Text(_samitiFilter.isEmpty
                            ? 'समिति'
                            : 'समिति: $_samitiFilter'),
                        selected: _samitiFilter.isNotEmpty,
                        onSelected: (_) async {
                          final v = await _pickDbFieldOption(
                              field: 'tehsil', title: 'समिति / तहसील चुनें');
                          if (v == null || !mounted) return;
                          setState(() {
                            if (v != _samitiFilter) {
                              _gpFilter = '';
                              _villageFilter = '';
                            }
                            _samitiFilter = v;
                          });
                          _loadPage(resetPage: true);
                        },
                      ),
                      const SizedBox(width: 8),
                      FilterChip(
                        avatar:
                            const Icon(Icons.location_city_outlined, size: 16),
                        label: Text(
                            _gpFilter.isEmpty ? 'ग्राम पंचायत' : _gpFilter),
                        selected: _gpFilter.isNotEmpty,
                        onSelected: (_) async {
                          final v = await _pickDbFieldOption(
                            field: 'gramPanchayat',
                            title: 'ग्राम पंचायत चुनें',
                            currentSamiti: _samitiFilter,
                          );
                          if (v == null || !mounted) return;
                          setState(() {
                            if (v != _gpFilter) _villageFilter = '';
                            _gpFilter = v;
                          });
                          _loadPage(resetPage: true);
                        },
                      ),
                      const SizedBox(width: 8),
                      FilterChip(
                        avatar:
                            const Icon(Icons.holiday_village_outlined, size: 16),
                        label: Text(
                            _villageFilter.isEmpty ? 'गाँव' : _villageFilter),
                        selected: _villageFilter.isNotEmpty,
                        onSelected: (_) async {
                          final v = await _pickDbFieldOption(
                            field: 'village',
                            title: 'गाँव चुनें',
                            currentSamiti: _samitiFilter,
                            currentGp: _gpFilter,
                          );
                          if (v == null || !mounted) return;
                          setState(() => _villageFilter = v);
                          _loadPage(resetPage: true);
                        },
                      ),
                      const SizedBox(width: 8),
                      FilterChip(
                        avatar: const Icon(Icons.map_outlined, size: 16),
                        label: Text(
                            _wardFilter.isEmpty ? 'वार्ड' : 'वार्ड: $_wardFilter'),
                        selected: _wardFilter.isNotEmpty,
                        onSelected: (_) async {
                          final v = await _pickDbFieldOption(
                            field: 'wardNumber',
                            title: 'वार्ड चुनें',
                            currentSamiti: _samitiFilter,
                            currentGp: _gpFilter,
                            currentVillage: _villageFilter,
                          );
                          if (v == null || !mounted) return;
                          setState(() => _wardFilter = v);
                          _loadPage(resetPage: true);
                        },
                      ),
                      const SizedBox(width: 8),
                      FilterChip(
                        avatar: const Icon(Icons.signpost_outlined, size: 16),
                        label: Text(
                            _sectionFilter.isEmpty ? 'अनुभाग' : _sectionFilter),
                        selected: _sectionFilter.isNotEmpty,
                        onSelected: (_) async {
                          final v = await _pickDbFieldOption(
                            field: 'sectionName',
                            title: 'अनुभाग चुनें',
                            currentSamiti: _samitiFilter,
                            currentGp: _gpFilter,
                            currentVillage: _villageFilter,
                            currentPart: _partCtrl.text.trim(),
                          );
                          if (v == null || !mounted) return;
                          setState(() => _sectionFilter = v);
                          _loadPage(resetPage: true);
                        },
                      ),
                      const SizedBox(width: 8),
                      FilterChip(
                        avatar:
                            const Icon(Icons.diversity_3_rounded, size: 16),
                        label: Text(
                          _casteFilter.isEmpty
                              ? 'जाति'
                              : 'जाति: $_casteFilter',
                        ),
                        selected: _casteFilter.isNotEmpty,
                        onSelected: (_) async {
                          final picked = await showCasteCascadePicker(
                            context,
                            field: 'caste',
                            title: 'जाति से फ़िल्टर करें',
                            allowCustomAdd: false,
                            clearLabel: 'सभी जातियां',
                          );
                          if (picked == null || !mounted) return;
                          setState(() {
                            if (picked != _casteFilter) {
                              _subCasteFilter = '';
                              _gotraFilter = '';
                            }
                            _casteFilter = picked;
                          });
                          _loadPage(resetPage: true);
                        },
                      ),
                      const SizedBox(width: 8),
                      FilterChip(
                        avatar: const Icon(Icons.account_tree_outlined,
                            size: 16),
                        label: Text(
                          _subCasteFilter.isEmpty
                              ? 'उपजाति'
                              : 'उपजाति: $_subCasteFilter',
                        ),
                        selected: _subCasteFilter.isNotEmpty,
                        onSelected: (_) async {
                          final picked = await showCasteCascadePicker(
                            context,
                            field: 'subCaste',
                            title: 'उपजाति से फ़िल्टर करें',
                            currentCaste: _casteFilter,
                            allowCustomAdd: false,
                            clearLabel: 'सभी उपजातियां',
                          );
                          if (picked == null || !mounted) return;
                          setState(() {
                            if (picked != _subCasteFilter) _gotraFilter = '';
                            _subCasteFilter = picked;
                          });
                          _loadPage(resetPage: true);
                        },
                      ),
                      const SizedBox(width: 8),
                      FilterChip(
                        avatar: const Icon(Icons.groups_outlined, size: 16),
                        label: Text(_gotraFilter.isEmpty
                            ? 'गोत्र'
                            : 'गोत्र: $_gotraFilter'),
                        selected: _gotraFilter.isNotEmpty,
                        onSelected: (_) async {
                          final picked = await showCasteCascadePicker(
                            context,
                            field: 'gotra',
                            title: 'गोत्र से फ़िल्टर करें',
                            currentCaste: _casteFilter,
                            currentSubCaste: _subCasteFilter,
                            allowCustomAdd: false,
                            clearLabel: 'सभी गोत्र',
                          );
                          if (picked == null || !mounted) return;
                          setState(() => _gotraFilter = picked);
                          _loadPage(resetPage: true);
                        },
                      ),
                      const SizedBox(width: 8),
                      FilterChip(
                        avatar: const Icon(Icons.copy_all_rounded, size: 16),
                        label: Text(switch (_duplicateFilter) {
                          'serial' => 'डुप्लीकेट: समान क्रमांक',
                          'epic' => 'डुप्लीकेट: समान EPIC',
                          'mobile' => 'डुप्लीकेट: समान मोबाइल',
                          'name' => 'डुप्लीकेट: समान नाम',
                          _ => 'डुप्लीकेट (क्रमांक/EPIC/मोबाइल/नाम)',
                        }),
                        selected: _duplicateFilter.isNotEmpty,
                        selectedColor: const Color(0xffFEE2E2),
                        onSelected: (_) => _pickSimpleChoice(
                          title: 'डुप्लीकेट मतदाता खोजें',
                          options: const {
                            'serial': '🔢 समान क्रमांक (एक ही भाग में डुप्लीकेट)',
                            'epic': '⚠️ समान EPIC नंबर वाले',
                            'mobile': '📞 समान मोबाइल नंबर वाले',
                            'name': '👥 समान नाम वाले',
                          },
                          current: _duplicateFilter,
                          onSelected: (v) {
                            setState(() => _duplicateFilter = v);
                            _loadPage(resetPage: true);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilterChip(
                        avatar: const Icon(Icons.wc_rounded, size: 16),
                        label: Text(_genderFilter.isEmpty
                            ? 'लिंग'
                            : (_genderLabels[_genderFilter] ?? _genderFilter)),
                        selected: _genderFilter.isNotEmpty,
                        onSelected: (_) => _pickSimpleChoice(
                          title: 'लिंग से फ़िल्टर करें',
                          options: _genderLabels,
                          current: _genderFilter,
                          onSelected: (v) {
                            setState(() => _genderFilter = v);
                            _loadPage(resetPage: true);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilterChip(
                        avatar: const Icon(Icons.flag_outlined, size: 16),
                        label: Text(_partyFilter.isEmpty
                            ? 'पार्टी'
                            : (_partyLabels[_partyFilter] ?? _partyFilter)),
                        selected: _partyFilter.isNotEmpty,
                        onSelected: (_) => _pickSimpleChoice(
                          title: 'पार्टी से फ़िल्टर करें',
                          options: _partyLabels,
                          current: _partyFilter,
                          onSelected: (v) {
                            setState(() => _partyFilter = v);
                            _loadPage(resetPage: true);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilterChip(
                        avatar: const Icon(Icons.phone_android_rounded, size: 16),
                        label: Text(_mobileFilter == 'has_mobile'
                            ? 'मोबाइल वाले'
                            : (_mobileFilter == 'no_mobile'
                                ? 'बिना मोबाइल'
                                : 'मोबाइल')),
                        selected: _mobileFilter.isNotEmpty,
                        onSelected: (_) => _pickSimpleChoice(
                          title: 'मोबाइल स्थिति से फ़िल्टर करें',
                          options: const {
                            'has_mobile': '📱 केवल मोबाइल नंबर वाले',
                            'no_mobile': '🚫 बिना मोबाइल वाले',
                          },
                          current: _mobileFilter,
                          onSelected: (v) {
                            setState(() => _mobileFilter = v);
                            _loadPage(resetPage: true);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilterChip(
                        avatar: Icon(
                          _favoriteOnly ? Icons.star : Icons.star_border,
                          size: 16,
                          color: _favoriteOnly ? orange : null,
                        ),
                        label: const Text('पसंदीदा'),
                        selected: _favoriteOnly,
                        onSelected: (v) {
                          setState(() => _favoriteOnly = v);
                          _loadPage(resetPage: true);
                        },
                      ),
                    ],
                  ),
                ),
                if (_copiedField != null)
                  Container(
                    margin: const EdgeInsets.only(top: 8),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: const Color(0xffecfdf5),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xffa7f3d0)),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.content_paste_rounded,
                            size: 16, color: Color(0xff059669)),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '📋 कॉपी: "$_copiedValue" ($_copiedLabel)',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: Color(0xff065f46),
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (_selectedIds.isNotEmpty)
                          TextButton(
                            onPressed: _pasteClipboardToSelected,
                            child: Text(
                                '${_selectedIds.length} पर पेस्ट करें'),
                          ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          onPressed: () => setState(() {
                            _copiedField = null;
                            _copiedLabel = null;
                            _copiedValue = null;
                          }),
                          icon: const Icon(Icons.close_rounded, size: 16),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
          // Sticky Draft Save + Undo / Redo + Jump-to-Last-Edited Toolbar
          if (hasDraftTools)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: const BoxDecoration(
                color: Color(0xffFFFBEB),
                border: Border(
                  bottom: BorderSide(color: Color(0xffFCD34D), width: 1.2),
                ),
              ),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    const Icon(Icons.edit_note_rounded,
                        color: Color(0xffB45309), size: 20),
                    const SizedBox(width: 6),
                    Text(
                      _pendingEdits.isNotEmpty
                          ? '${_pendingEdits.length} मतदाता एडिट (ड्राफ्ट)'
                          : 'एडिट इतिहास तैयार',
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 12.5,
                        color: Color(0xff92400E),
                      ),
                    ),
                    const SizedBox(width: 10),
                    OutlinedButton.icon(
                      onPressed: _undoStack.isEmpty ? null : _undoLastEdit,
                      icon: const Icon(Icons.undo_rounded, size: 16),
                      label: Text(
                          'Undo${_undoStack.isNotEmpty ? ' (${_undoStack.length})' : ''}'),
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        foregroundColor: navy,
                      ),
                    ),
                    const SizedBox(width: 6),
                    OutlinedButton.icon(
                      onPressed: _redoStack.isEmpty ? null : _redoLastEdit,
                      icon: const Icon(Icons.redo_rounded, size: 16),
                      label: Text(
                          'Redo${_redoStack.isNotEmpty ? ' (${_redoStack.length})' : ''}'),
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        foregroundColor: navy,
                      ),
                    ),
                    if (_lastEditedMemberId != null) ...[
                      const SizedBox(width: 6),
                      OutlinedButton.icon(
                        onPressed: _jumpToLastEdited,
                        icon: const Icon(Icons.my_location_rounded, size: 16),
                        label: const Text('अंतिम एडिट'),
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          foregroundColor: blue,
                        ),
                      ),
                    ],
                    if (_pendingEdits.isNotEmpty) ...[
                      const SizedBox(width: 10),
                      TextButton.icon(
                        onPressed: _savingDrafts
                            ? null
                            : () => _clearDraftState(restoreRows: true),
                        icon: const Icon(Icons.restore_rounded, size: 16),
                        label: const Text('सब वापस करें'),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          foregroundColor: Colors.red,
                        ),
                      ),
                      const SizedBox(width: 6),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: green,
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: _savingDrafts ? null : _saveAllDrafts,
                        icon: _savingDrafts
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.white),
                              )
                            : const Icon(Icons.save_rounded, size: 16),
                        label: Text(
                          _savingDrafts
                              ? 'सेव हो रहा है...'
                              : 'सेव करें (${_pendingEdits.length})',
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          // Spreadsheet Body
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(_error!,
                                  style: const TextStyle(color: Colors.red)),
                              const SizedBox(height: 12),
                              FilledButton(
                                onPressed: () => _loadPage(resetPage: false),
                                child: const Text('पुनः प्रयास करें'),
                              ),
                            ],
                          ),
                        ),
                      )
                    : _rows.isEmpty
                        ? const Center(
                            child: Text('इस फ़िल्टर में कोई मतदाता नहीं मिला।'),
                          )
                        : Scrollbar(
                            controller: _horizontalCtrl,
                            thumbVisibility: true,
                            child: SingleChildScrollView(
                              controller: _horizontalCtrl,
                              scrollDirection: Axis.horizontal,
                              child: SingleChildScrollView(
                                controller: _verticalCtrl,
                                child: DataTable(
                                  columnSpacing: 14,
                                  horizontalMargin: 12,
                                  dataRowMinHeight: 46,
                                  dataRowMaxHeight: 58,
                                  headingRowHeight: 42,
                                  headingRowColor: WidgetStatePropertyAll(
                                    blue.withValues(alpha: .09),
                                  ),
                                  border: TableBorder.all(
                                    color: const Color(0xffe2e8f0),
                                    width: 1,
                                  ),
                                  columns: [
                                    DataColumn(
                                      label: Checkbox(
                                        value: allSelectedOnPage,
                                        onChanged: (checked) {
                                          setState(() {
                                            if (checked == true) {
                                              _selectedIds.addAll(allPageIds);
                                            } else {
                                              _selectedIds
                                                  .removeAll(allPageIds);
                                            }
                                          });
                                        },
                                      ),
                                    ),
                                    const DataColumn(
                                        label: Text('परिवार',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('भाग',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('क्र.',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('नाम',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('पिता / पति',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('EPIC ID',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('उम्र',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('लिंग',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('मोबाइल',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('मकान नं.',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('गाँव',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('ग्राम पंचायत',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('तहसील / समिति',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('अनुभाग',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('जाति',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('उपजाति',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('गोत्र',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('पार्टी',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('पद',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('व्यवसाय',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('शिक्षा',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('टिप्पणी',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                    const DataColumn(
                                        label: Text('⭐',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w900))),
                                  ],
                                  rows: List<DataRow>.generate(_rows.length,
                                      (idx) {
                                    final r = _rows[idx];
                                    final id = '${r['_id'] ?? ''}';
                                    final isSelected = id.isNotEmpty &&
                                        _selectedIds.contains(id);
                                    final genderRaw =
                                        '${r['gender'] ?? ''}'.toLowerCase();
                                    final genderLabel =
                                        _genderLabels[genderRaw] ??
                                            (genderRaw.isEmpty
                                                ? ''
                                                : genderRaw);
                                    final partyKey =
                                        '${r['partyPreference'] ?? 'undecided'}';
                                    final partyLabel =
                                        _partyLabels[partyKey] ?? partyKey;
                                    final guardian = '${r['guardianName'] ?? r['relativeName'] ?? ''}'
                                        .trim();
                                    final isFav = r['isFavorite'] == true;
                                    final dirtyFields = _pendingEdits[id];
                                    final isRowDirty = dirtyFields != null &&
                                        dirtyFields.isNotEmpty;
                                    final isLastEdited =
                                        _lastEditedMemberId == id;
                                    bool cellDirty(String f) =>
                                        dirtyFields?.containsKey(f) == true;

                                    return DataRow(
                                      color: WidgetStatePropertyAll(
                                        isLastEdited
                                            ? const Color(0xffFEF08A)
                                                .withValues(alpha: .55)
                                            : isRowDirty
                                                ? const Color(0xffFFFBEB)
                                                : isSelected
                                                    ? blue.withValues(
                                                        alpha: .08)
                                                    : (idx.isEven
                                                        ? Colors.white
                                                        : const Color(
                                                            0xfff8fafc)),
                                      ),
                                      cells: [
                                        DataCell(
                                          Checkbox(
                                            value: isSelected,
                                            onChanged: id.isEmpty
                                                ? null
                                                : (v) {
                                                    setState(() {
                                                      if (v == true) {
                                                        _selectedIds.add(id);
                                                      } else {
                                                        _selectedIds.remove(id);
                                                      }
                                                    });
                                                  },
                                          ),
                                        ),
                                        DataCell(
                                          IconButton(
                                            tooltip: 'परिवार चुनें / देखें',
                                            icon: const Icon(
                                                Icons.home_work_outlined,
                                                size: 18,
                                                color: blue),
                                            onPressed: () =>
                                                _showFamilyRowMenu(r),
                                          ),
                                        ),
                                        DataCell(Text(
                                            '${r['partNumber'] ?? '-'}',
                                            style: const TextStyle(
                                                fontSize: 12))),
                                        _editableCell(
                                          '${r['voterSerial'] ?? ''}',
                                          maxWidth: 70,
                                          bold: true,
                                          isDirty: cellDirty('voterSerial'),
                                          onTap: () => _editTextCell(
                                            r,
                                            field: 'voterSerial',
                                            label: 'मतदाता क्रमांक',
                                            allowBulkSimilar: false,
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['name'] ?? ''}',
                                          maxWidth: 170,
                                          bold: true,
                                          isDirty: cellDirty('name'),
                                          onLongPress: () => _copyToClipboard(
                                              'name', 'नाम', r['name']),
                                          onTap: () => _editTextCell(
                                            r,
                                            field: 'name',
                                            label: 'नाम',
                                          ),
                                        ),
                                        _editableCell(
                                          guardian,
                                          maxWidth: 160,
                                          isDirty: cellDirty('guardianName'),
                                          onLongPress: () => _copyToClipboard(
                                              'guardianName',
                                              'पिता / पति',
                                              guardian),
                                          onTap: () => _editTextCell(
                                            r,
                                            field: 'guardianName',
                                            label: 'पिता / पति का नाम',
                                            initialValue: guardian,
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['voterId'] ?? ''}',
                                          maxWidth: 145,
                                          bold: true,
                                          isDirty: cellDirty('voterId'),
                                          onTap: () => _editTextCell(
                                            r,
                                            field: 'voterId',
                                            label: 'EPIC ID',
                                            allowBulkSimilar: false,
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['age'] ?? ''}',
                                          maxWidth: 65,
                                          isDirty: cellDirty('age'),
                                          onTap: () => _editTextCell(
                                            r,
                                            field: 'age',
                                            label: 'उम्र',
                                            number: true,
                                          ),
                                        ),
                                        _editableCell(
                                          genderLabel,
                                          maxWidth: 80,
                                          isDirty: cellDirty('gender'),
                                          onTap: () => _editChoiceCell(
                                            r,
                                            field: 'gender',
                                            title: 'लिंग चुनें',
                                            choices: _genderLabels,
                                            fallback: 'male',
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['mobile'] ?? ''}',
                                          maxWidth: 130,
                                          isDirty: cellDirty('mobile'),
                                          onTap: () => _editTextCell(
                                            r,
                                            field: 'mobile',
                                            label: 'मोबाइल नंबर',
                                            allowBulkSimilar: false,
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['houseNumber'] ?? ''}',
                                          maxWidth: 95,
                                          isDirty: cellDirty('houseNumber'),
                                          onLongPress: () => _copyToClipboard(
                                              'houseNumber',
                                              'मकान नं.',
                                              r['houseNumber']),
                                          onTap: () => _editTextCell(
                                            r,
                                            field: 'houseNumber',
                                            label: 'मकान नं.',
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['village'] ?? ''}',
                                          maxWidth: 140,
                                          isDirty: cellDirty('village'),
                                          onLongPress: () => _copyToClipboard(
                                              'village', 'गाँव', r['village']),
                                          onTap: () => _editDropdownFieldCell(
                                            r,
                                            field: 'village',
                                            label: 'गाँव',
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['gramPanchayat'] ?? ''}',
                                          maxWidth: 145,
                                          isDirty: cellDirty('gramPanchayat'),
                                          onLongPress: () => _copyToClipboard(
                                              'gramPanchayat',
                                              'ग्राम पंचायत',
                                              r['gramPanchayat']),
                                          onTap: () => _editDropdownFieldCell(
                                            r,
                                            field: 'gramPanchayat',
                                            label: 'ग्राम पंचायत',
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['tehsil'] ?? ''}',
                                          maxWidth: 135,
                                          isDirty: cellDirty('tehsil'),
                                          onLongPress: () => _copyToClipboard(
                                              'tehsil',
                                              'तहसील / समिति',
                                              r['tehsil']),
                                          onTap: () => _editDropdownFieldCell(
                                            r,
                                            field: 'tehsil',
                                            label: 'तहसील / समिति',
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['sectionName'] ?? ''}',
                                          maxWidth: 160,
                                          isDirty: cellDirty('sectionName'),
                                          onLongPress: () => _copyToClipboard(
                                              'sectionName',
                                              'अनुभाग',
                                              r['sectionName']),
                                          onTap: () => _editDropdownFieldCell(
                                            r,
                                            field: 'sectionName',
                                            label: 'अनुभाग',
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['caste'] ?? ''}',
                                          maxWidth: 130,
                                          isDirty: cellDirty('caste'),
                                          onLongPress: () => _copyToClipboard(
                                              'caste', 'जाति', r['caste']),
                                          onTap: () => _editCasteCell(
                                            r,
                                            field: 'caste',
                                            label: 'जाति',
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['subCaste'] ?? ''}',
                                          maxWidth: 130,
                                          isDirty: cellDirty('subCaste'),
                                          onLongPress: () => _copyToClipboard(
                                              'subCaste',
                                              'उपजाति',
                                              r['subCaste']),
                                          onTap: () => _editCasteCell(
                                            r,
                                            field: 'subCaste',
                                            label: 'उपजाति',
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['gotra'] ?? ''}',
                                          maxWidth: 120,
                                          isDirty: cellDirty('gotra'),
                                          onLongPress: () => _copyToClipboard(
                                              'gotra', 'गोत्र', r['gotra']),
                                          onTap: () => _editCasteCell(
                                            r,
                                            field: 'gotra',
                                            label: 'गोत्र',
                                          ),
                                        ),
                                        _editableCell(
                                          partyLabel,
                                          maxWidth: 135,
                                          isDirty: cellDirty('partyPreference'),
                                          onTap: () => _editChoiceCell(
                                            r,
                                            field: 'partyPreference',
                                            title: 'पार्टी पसंद चुनें',
                                            choices: _partyLabels,
                                            fallback: 'undecided',
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['organizationPost'] ?? ''}',
                                          maxWidth: 140,
                                          isDirty: cellDirty('organizationPost'),
                                          onLongPress: () => _copyToClipboard(
                                              'organizationPost',
                                              'पद',
                                              r['organizationPost']),
                                          onTap: () => _editDropdownFieldCell(
                                            r,
                                            field: 'organizationPost',
                                            label: 'पद',
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['occupation'] ?? ''}',
                                          maxWidth: 135,
                                          isDirty: cellDirty('occupation'),
                                          onLongPress: () => _copyToClipboard(
                                              'occupation',
                                              'व्यवसाय',
                                              r['occupation']),
                                          onTap: () => _editDropdownFieldCell(
                                            r,
                                            field: 'occupation',
                                            label: 'व्यवसाय',
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['education'] ?? ''}',
                                          maxWidth: 135,
                                          isDirty: cellDirty('education'),
                                          onLongPress: () => _copyToClipboard(
                                              'education',
                                              'शिक्षा',
                                              r['education']),
                                          onTap: () => _editDropdownFieldCell(
                                            r,
                                            field: 'education',
                                            label: 'शिक्षा',
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['notes'] ?? ''}',
                                          maxWidth: 180,
                                          isDirty: cellDirty('notes'),
                                          onTap: () => _editTextCell(
                                            r,
                                            field: 'notes',
                                            label: 'टिप्पणी',
                                            maxLines: 3,
                                          ),
                                        ),
                                        DataCell(
                                          IconButton(
                                            icon: Icon(
                                              isFav
                                                  ? Icons.star_rounded
                                                  : Icons.star_border_rounded,
                                              color: isFav ? orange : muted,
                                              size: 20,
                                            ),
                                            onPressed: () => _updateCell(
                                              r,
                                              {'isFavorite': !isFav},
                                            ),
                                          ),
                                        ),
                                      ],
                                    );
                                  }),
                                ),
                              ),
                            ),
                          ),
          ),
          // Sticky Selection Bulk Action Bar
          if (_selectedIds.isNotEmpty)
            Material(
              color: const Color(0xff0f172a),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        Text(
                          '${_selectedIds.length} चयनित',
                          style: const TextStyle(
                              color: Colors.white, fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(width: 10),
                        if (_copiedField != null) ...[
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                                backgroundColor: green),
                            onPressed: _pasteClipboardToSelected,
                            icon: const Icon(Icons.content_paste_rounded,
                                size: 16),
                            label: Text('पेस्ट: $_copiedLabel'),
                          ),
                          const SizedBox(width: 8),
                        ],
                        FilledButton.tonalIcon(
                          onPressed: _bulkUpdateCaste,
                          icon: const Icon(Icons.diversity_3_rounded, size: 16),
                          label: const Text('जाति बदलें'),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.tonalIcon(
                          onPressed: _bulkUpdateHouse,
                          icon: const Icon(Icons.home_work_outlined, size: 16),
                          label: const Text('मकान नं.'),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.tonalIcon(
                          onPressed: _bulkUpdateParty,
                          icon: const Icon(Icons.flag_outlined, size: 16),
                          label: const Text('पार्टी बदलें'),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: () => setState(() => _selectedIds.clear()),
                          style: TextButton.styleFrom(
                              foregroundColor: Colors.white70),
                          child: const Text('Clear'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          // Bottom Pagination Bar
          Container(
            color: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                OutlinedButton.icon(
                  onPressed: (_loading || _page <= 1)
                      ? null
                      : () async {
                          if (!await _confirmDiscardOrSavePending()) return;
                          _page--;
                          _loadPage(resetPage: false);
                        },
                  icon: const Icon(Icons.chevron_left_rounded, size: 18),
                  label: const Text('पिछला'),
                ),
                Text(
                  'पेज $_page / $_totalPages  (कुल $_total)',
                  style: const TextStyle(
                      fontSize: 12.5, fontWeight: FontWeight.w800, color: navy),
                ),
                OutlinedButton.icon(
                  onPressed: (_loading || _page >= _totalPages)
                      ? null
                      : () async {
                          if (!await _confirmDiscardOrSavePending()) return;
                          _page++;
                          _loadPage(resetPage: false);
                        },
                  icon: const Icon(Icons.chevron_right_rounded, size: 18),
                  label: const Text('अगला'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SpreadsheetEditAction {
  const _SpreadsheetEditAction({
    required this.memberId,
    required this.memberName,
    required this.field,
    required this.oldValue,
    required this.newValue,
    required this.rowIndex,
  });

  final String memberId;
  final String memberName;
  final String field;
  final dynamic oldValue;
  final dynamic newValue;
  final int rowIndex;
}
