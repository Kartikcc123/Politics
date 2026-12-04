import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/caste_data.dart';
import '../../core/file_saver.dart';
import '../../core/offline_voter_cache.dart';
import '../../core/theme.dart';
import '../../utils/excel_generator.dart';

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

  final _searchCtrl = TextEditingController();
  final _partCtrl = TextEditingController();
  final _horizontalCtrl = ScrollController();

  Timer? _debounce;
  bool _loading = true;
  bool _exporting = false;
  String? _error;

  String _casteFilter = '';
  String _subCasteFilter = '';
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
    _casteFilter = (widget.initialFilters['caste'] ?? '').trim();
    _subCasteFilter = (widget.initialFilters['subCaste'] ?? '').trim();
    _loadPage(resetPage: false);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    _partCtrl.dispose();
    _horizontalCtrl.dispose();
    super.dispose();
  }

  Map<String, String?> _buildQuery({int? page, int? limit}) {
    final q = <String, String?>{
      ...widget.initialFilters,
      'paged': 'true',
      'page': '${page ?? _page}',
      'limit': '${limit ?? _pageSize}',
    };
    final searchText = _searchCtrl.text.trim();
    if (searchText.isNotEmpty) {
      q['q'] = searchText;
    } else {
      q.remove('q');
    }
    final partText = _partCtrl.text.trim();
    if (partText.isNotEmpty) {
      q['partNumber'] = partText;
    } else {
      q.remove('partNumber');
    }
    if (_casteFilter.isNotEmpty) {
      q['caste'] = _casteFilter;
    } else {
      q.remove('caste');
    }
    if (_subCasteFilter.isNotEmpty) {
      q['subCaste'] = _subCasteFilter;
    } else {
      q.remove('subCaste');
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
      final total = res['total'] is num ? (res['total'] as num).toInt() : list.length;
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

  Future<void> _updateCell(
    Map<String, dynamic> row,
    Map<String, dynamic> updates,
  ) async {
    final id = '${row['_id'] ?? ''}'.trim();
    if (id.isEmpty) return;
    try {
      await api.put('/api/members/$id', updates);
      await OfflineVoterCache.clear();
      api.notifyDataChanged();
      if (!mounted) return;
      setState(() {
        for (final entry in updates.entries) {
          row[entry.key] = entry.value;
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('सेल अपडेट हो गया'),
          duration: Duration(milliseconds: 1100),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('अपडेट त्रुटि: $e')),
      );
    }
  }

  Future<void> _editTextCell(
    Map<String, dynamic> row, {
    required String field,
    required String label,
    bool number = false,
    int maxLines = 1,
  }) async {
    final ctrl = TextEditingController(text: '${row[field] ?? ''}');
    final saved = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('$label एडिट करें'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: maxLines,
          keyboardType: number ? TextInputType.number : TextInputType.text,
          decoration: InputDecoration(
            labelText: label,
            border: const OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('रद्द करें'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('सेव करें'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (saved == null) return;
    final dynamic value = number ? (int.tryParse(saved) ?? saved) : saved;
    await _updateCell(row, {field: value});
  }

  Future<void> _editCasteCell(
    Map<String, dynamic> row, {
    required String field,
    required String label,
  }) async {
    final currentCaste = '${row['caste'] ?? ''}'.trim();
    final currentSub = '${row['subCaste'] ?? ''}'.trim();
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
    await _updateCell(row, updates);
  }

  Future<void> _editPartyCell(Map<String, dynamic> row) async {
    final current = '${row['partyPreference'] ?? 'undecided'}'.trim();
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('पार्टी पसंद चुनें'),
        children: _partyLabels.entries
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
    await _updateCell(row, {'partyPreference': picked});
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
                  selectedCaste.isEmpty ? 'टैप करके चुनें या जोड़ें' : selectedCaste,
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
                  selectedGotra.isEmpty ? 'टैप करके चुनें या जोड़ें' : selectedGotra,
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

  Future<void> _exportCurrentSheet() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final exportMembers = <Map<String, dynamic>>[];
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

      if (exportMembers.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('एक्सपोर्ट करने के लिए कोई डेटा नहीं मिला।')),
          );
        }
        return;
      }

      const fields = [
        'partNumber',
        'voterSerial',
        'name',
        'relativeName',
        'voterId',
        'age',
        'gender',
        'mobile',
        'houseNumber',
        'caste',
        'subCaste',
        'gotra',
        'partyPreference',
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
    double maxWidth = 170,
    bool bold = false,
    String? subtitle,
  }) {
    final text = value.trim().isEmpty ? '—' : value.trim();
    return DataCell(
      ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth, minWidth: 55),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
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
                        fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
                        color: text == '—' ? muted : navy,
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
              const Icon(Icons.edit_outlined, size: 12, color: Color(0xff94a3b8)),
            ],
          ),
        ),
      ),
      onTap: onTap,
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

    return Scaffold(
      backgroundColor: const Color(0xfff8fafc),
      appBar: AppBar(
        title: const Text('एक्सेल शीट व्यू (तेज़ सर्च व एडिट)'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading ? null : () => _loadPage(resetPage: false),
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
          // Top Excel-style Search & Quick Filter Bar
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
                          hintText: 'नाम, पिता/पति, EPIC, मोबाइल, मकान नं. खोजें…',
                          prefixIcon: const Icon(Icons.search_rounded, size: 20),
                          suffixIcon: _searchCtrl.text.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.clear_rounded, size: 18),
                                  onPressed: () {
                                    _searchCtrl.clear();
                                    _loadPage(resetPage: true);
                                  },
                                )
                              : null,
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 90,
                      child: TextField(
                        controller: _partCtrl,
                        keyboardType: TextInputType.number,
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
                  ],
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      FilterChip(
                        avatar: const Icon(Icons.diversity_3_rounded, size: 16),
                        label: Text(
                          _casteFilter.isEmpty
                              ? 'जाति फ़िल्टर'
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
                            _casteFilter = picked;
                            if (picked.isEmpty) _subCasteFilter = '';
                          });
                          _loadPage(resetPage: true);
                        },
                      ),
                      const SizedBox(width: 8),
                      FilterChip(
                        avatar: const Icon(Icons.account_tree_outlined, size: 16),
                        label: Text(
                          _subCasteFilter.isEmpty
                              ? 'उपजाति फ़िल्टर'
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
                          setState(() => _subCasteFilter = picked);
                          _loadPage(resetPage: true);
                        },
                      ),
                      const SizedBox(width: 10),
                      const Text(
                        '💡 किसी भी सेल पर टैप करके सीधे एडिट करें',
                        style: TextStyle(fontSize: 11.5, color: muted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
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
                              Text(_error!, style: const TextStyle(color: Colors.red)),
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
                                              _selectedIds.removeAll(allPageIds);
                                            }
                                          });
                                        },
                                      ),
                                    ),
                                    const DataColumn(label: Text('भाग', style: TextStyle(fontWeight: FontWeight.w900))),
                                    const DataColumn(label: Text('क्र.', style: TextStyle(fontWeight: FontWeight.w900))),
                                    const DataColumn(label: Text('नाम / अभिभावक', style: TextStyle(fontWeight: FontWeight.w900))),
                                    const DataColumn(label: Text('EPIC ID', style: TextStyle(fontWeight: FontWeight.w900))),
                                    const DataColumn(label: Text('उम्र/लिंग', style: TextStyle(fontWeight: FontWeight.w900))),
                                    const DataColumn(label: Text('मोबाइल', style: TextStyle(fontWeight: FontWeight.w900))),
                                    const DataColumn(label: Text('मकान नं.', style: TextStyle(fontWeight: FontWeight.w900))),
                                    const DataColumn(label: Text('जाति', style: TextStyle(fontWeight: FontWeight.w900))),
                                    const DataColumn(label: Text('उपजाति', style: TextStyle(fontWeight: FontWeight.w900))),
                                    const DataColumn(label: Text('गोत्र', style: TextStyle(fontWeight: FontWeight.w900))),
                                    const DataColumn(label: Text('पार्टी', style: TextStyle(fontWeight: FontWeight.w900))),
                                    const DataColumn(label: Text('टिप्पणी', style: TextStyle(fontWeight: FontWeight.w900))),
                                  ],
                                  rows: List<DataRow>.generate(_rows.length, (idx) {
                                    final r = _rows[idx];
                                    final id = '${r['_id'] ?? ''}';
                                    final isSelected =
                                        id.isNotEmpty && _selectedIds.contains(id);
                                    final genderRaw = '${r['gender'] ?? ''}'.toLowerCase();
                                    final genderShort = genderRaw == 'female'
                                        ? 'म'
                                        : (genderRaw == 'male' ? 'पु' : genderRaw);
                                    final partyKey = '${r['partyPreference'] ?? 'undecided'}';
                                    final partyLabel = _partyLabels[partyKey] ?? partyKey;

                                    return DataRow(
                                      color: WidgetStatePropertyAll(
                                        isSelected
                                            ? blue.withValues(alpha: .08)
                                            : (idx.isEven
                                                ? Colors.white
                                                : const Color(0xfff8fafc)),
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
                                        DataCell(Text('${r['partNumber'] ?? '-'}',
                                            style: const TextStyle(fontSize: 12))),
                                        _editableCell(
                                          '${r['voterSerial'] ?? ''}',
                                          maxWidth: 70,
                                          bold: true,
                                          onTap: () => _editTextCell(
                                            r,
                                            field: 'voterSerial',
                                            label: 'मतदाता क्रमांक',
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['name'] ?? ''}',
                                          subtitle: '${r['relativeName'] ?? ''}',
                                          maxWidth: 190,
                                          bold: true,
                                          onTap: () => _editTextCell(
                                            r,
                                            field: 'name',
                                            label: 'नाम',
                                          ),
                                        ),
                                        DataCell(Text('${r['voterId'] ?? '-'}',
                                            style: const TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600))),
                                        _editableCell(
                                          '${r['age'] ?? '-'} / $genderShort',
                                          maxWidth: 85,
                                          onTap: () => _editTextCell(
                                            r,
                                            field: 'age',
                                            label: 'उम्र',
                                            number: true,
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['mobile'] ?? ''}',
                                          maxWidth: 130,
                                          onTap: () => _editTextCell(
                                            r,
                                            field: 'mobile',
                                            label: 'मोबाइल नंबर',
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['houseNumber'] ?? ''}',
                                          maxWidth: 95,
                                          onTap: () => _editTextCell(
                                            r,
                                            field: 'houseNumber',
                                            label: 'मकान नं.',
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['caste'] ?? ''}',
                                          maxWidth: 130,
                                          onTap: () => _editCasteCell(
                                            r,
                                            field: 'caste',
                                            label: 'जाति',
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['subCaste'] ?? ''}',
                                          maxWidth: 130,
                                          onTap: () => _editCasteCell(
                                            r,
                                            field: 'subCaste',
                                            label: 'उपजाति',
                                          ),
                                        ),
                                        _editableCell(
                                          '${r['gotra'] ?? ''}',
                                          maxWidth: 120,
                                          onTap: () => _editCasteCell(
                                            r,
                                            field: 'gotra',
                                            label: 'गोत्र',
                                          ),
                                        ),
                                        _editableCell(
                                          partyLabel,
                                          maxWidth: 135,
                                          onTap: () => _editPartyCell(r),
                                        ),
                                        _editableCell(
                                          '${r['notes'] ?? ''}',
                                          maxWidth: 180,
                                          onTap: () => _editTextCell(
                                            r,
                                            field: 'notes',
                                            label: 'टिप्पणी',
                                            maxLines: 3,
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
                  child: Row(
                    children: [
                      Text(
                        '${_selectedIds.length} चयनित',
                        style: const TextStyle(
                            color: Colors.white, fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(width: 10),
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
                      const Spacer(),
                      TextButton(
                        onPressed: () => setState(() => _selectedIds.clear()),
                        style:
                            TextButton.styleFrom(foregroundColor: Colors.white70),
                        child: const Text('Clear'),
                      ),
                    ],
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
                      : () {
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
                      : () {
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
