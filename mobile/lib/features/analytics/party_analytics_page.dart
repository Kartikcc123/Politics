import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/contact_actions.dart';
import '../../core/theme.dart';
import '../../widgets/voice_search_field.dart';

class PartyAnalyticsPage extends StatefulWidget {
  const PartyAnalyticsPage({super.key});

  @override
  State<PartyAnalyticsPage> createState() => _PartyAnalyticsPageState();
}

class _PartyAnalyticsPageState extends State<PartyAnalyticsPage>
    with SingleTickerProviderStateMixin, AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  late final TabController _tabController;
  Timer? _analyticsSyncDebounce;
  bool _ignoreNextDataEvent = false;

  // Tab 1: Analytics & Projection state
  String groupBy = 'gramPanchayat';
  String search = '';
  final searchController = TextEditingController();
  bool loading = true;
  String? errorMsg;
  Map<String, dynamic> totals = {};
  List<Map<String, dynamic>> breakdown = [];

  // Tab 2: Polling-Day Booth Checklist state
  final TextEditingController _checkSearchCtrl = TextEditingController();
  Timer? _checkDebounce;
  List<Map<String, dynamic>> _parts = [];
  String _selectedPart = '';
  String _voteFilter = 'all'; // all | pending | voted | pending_congress | absent
  bool _gridMode = false;
  bool _loadingParts = false;
  bool _loadingVoters = false;
  List<Map<String, dynamic>> _boothVoters = [];
  int _boothTotal = 0;
  final Set<String> _savingIds = {};

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    api.dataVersion.addListener(_onExternalDataChanged);
    _fetchAnalytics();
    _fetchParts();
  }

  void _onExternalDataChanged() {
    if (_ignoreNextDataEvent) {
      _ignoreNextDataEvent = false;
      return;
    }
    _scheduleSilentAnalyticsSync();
  }

  void _scheduleSilentAnalyticsSync() {
    _analyticsSyncDebounce?.cancel();
    _analyticsSyncDebounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) {
        _fetchAnalytics(silent: true);
      }
    });
  }

  @override
  void dispose() {
    api.dataVersion.removeListener(_onExternalDataChanged);
    _analyticsSyncDebounce?.cancel();
    _checkDebounce?.cancel();
    _tabController.dispose();
    searchController.dispose();
    _checkSearchCtrl.dispose();
    super.dispose();
  }

  int _toInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse('${v ?? 0}') ?? 0;
  }

  Future<void> _fetchAnalytics({bool silent = false}) async {
    if (!silent) {
      setState(() {
        loading = true;
        errorMsg = null;
      });
    }
    try {
      final res = await api.get('/api/members/party-analytics?groupBy=$groupBy');
      if (!mounted) return;
      setState(() {
        totals = Map<String, dynamic>.from(res['totals'] ?? {});
        breakdown = List<Map<String, dynamic>>.from(
          (res['breakdown'] as List? ?? []).map((e) => Map<String, dynamic>.from(e)),
        );
        loading = false;
        errorMsg = null;
      });
    } catch (e) {
      if (!mounted) return;
      if (!silent) {
        setState(() {
          errorMsg = e.toString().replaceFirst('Exception: ', '');
          loading = false;
        });
      }
    }
  }

  Future<void> _fetchParts() async {
    setState(() => _loadingParts = true);
    try {
      final res = await api.get('/api/members/field-values?field=partNumber&limit=300');
      final raw = List<Map<String, dynamic>>.from(
        (res['items'] as List? ?? []).map((e) => Map<String, dynamic>.from(e)),
      );
      raw.sort((a, b) {
        final an = int.tryParse('${a['value'] ?? ''}') ?? 999999;
        final bn = int.tryParse('${b['value'] ?? ''}') ?? 999999;
        if (an != bn) return an.compareTo(bn);
        return '${a['value']}'.compareTo('${b['value']}');
      });
      if (!mounted) return;
      setState(() {
        _parts = raw;
        if (_selectedPart.isEmpty && raw.isNotEmpty) {
          _selectedPart = '${raw.first['value'] ?? ''}';
        }
        _loadingParts = false;
      });
      if (_selectedPart.isNotEmpty) {
        _fetchBoothVoters();
      }
    } catch (_) {
      if (mounted) setState(() => _loadingParts = false);
    }
  }

  Future<void> _fetchBoothVoters() async {
    setState(() => _loadingVoters = true);
    try {
      final query = <String, String>{
        'paged': 'true',
        'limit': '250',
      };
      if (_selectedPart.isNotEmpty) {
        query['partNumber'] = _selectedPart;
      }
      if (_voteFilter == 'voted' || _voteFilter == 'pending' || _voteFilter == 'absent') {
        query['voteStatus'] = _voteFilter;
      } else if (_voteFilter == 'pending_congress') {
        query['voteStatus'] = 'pending';
        query['partyPreference'] = 'congress';
      }
      final qText = _checkSearchCtrl.text.trim();
      if (qText.isNotEmpty) {
        query['q'] = qText;
      }
      final qs = Uri(queryParameters: query).query;
      final res = await api.get('/api/members?$qs');
      final items = List<Map<String, dynamic>>.from(
        (res['items'] as List? ?? []).map((e) => Map<String, dynamic>.from(e)),
      );
      items.sort((a, b) {
        final as = int.tryParse('${a['voterSerial'] ?? ''}') ?? 999999;
        final bs = int.tryParse('${b['voterSerial'] ?? ''}') ?? 999999;
        return as.compareTo(bs);
      });
      if (!mounted) return;
      setState(() {
        _boothVoters = items;
        _boothTotal = _toInt(res['total']);
        _loadingVoters = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingVoters = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('मतदाता लोड करने में त्रुटि: $e')),
      );
    }
  }

  void _onChecklistSearchChanged(String _) {
    _checkDebounce?.cancel();
    _checkDebounce = Timer(const Duration(milliseconds: 350), _fetchBoothVoters);
  }

  Future<void> _updateVoteStatus(
    Map<String, dynamic> voter,
    String nextStatus, {
    String? partyPreference,
  }) async {
    final id = '${voter['_id'] ?? ''}'.trim();
    if (id.isEmpty || _savingIds.contains(id)) return;

    final prevStatus = '${voter['voteStatus'] ?? 'pending'}';
    final prevParty = '${voter['partyPreference'] ?? ''}';

    setState(() {
      _savingIds.add(id);
      voter['voteStatus'] = nextStatus;
      if (partyPreference != null) {
        voter['partyPreference'] = partyPreference;
      }
    });

    try {
      await api.post('/api/members/bulk-vote-status', {
        'memberIds': [id],
        'status': nextStatus,
        if (partyPreference != null && partyPreference.isNotEmpty)
          'partyPreference': partyPreference,
      });
      _ignoreNextDataEvent = true;
      api.notifyDataChanged();
      _scheduleSilentAnalyticsSync();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        voter['voteStatus'] = prevStatus;
        voter['partyPreference'] = prevParty;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('अपडेट असफल रहा: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _savingIds.remove(id));
      }
    }
  }

  Future<void> _showQuickVoteSheet(Map<String, dynamic> voter) async {
    final name = '${voter['fullName'] ?? voter['name'] ?? 'मतदाता'}';
    final serial = '${voter['voterSerial'] ?? '-'}';
    var currentStatus = '${voter['voteStatus'] ?? 'pending'}';
    if (currentStatus.isEmpty) currentStatus = 'pending';
    var currentParty = '${voter['partyPreference'] ?? 'undecided'}';
    if (currentParty.isEmpty) currentParty = 'undecided';

    await showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  CircleAvatar(
                    radius: 18,
                    backgroundColor: const Color(0xffEFF6FF),
                    child: Text(
                      '#$serial',
                      style: const TextStyle(
                        color: blue,
                        fontWeight: FontWeight.w900,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          style: const TextStyle(
                            color: navy,
                            fontWeight: FontWeight.w900,
                            fontSize: 16,
                          ),
                        ),
                        if ('${voter['relativeName'] ?? ''}'.isNotEmpty)
                          Text(
                            'पिता/पति: ${voter['relativeName']}',
                            style: const TextStyle(color: muted, fontSize: 12),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              const Text(
                '1. मतदान स्थिति (Vote Status):',
                style: TextStyle(fontWeight: FontWeight.w800, color: navy, fontSize: 13),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('✅ वोट पड़ा (Voted)'),
                    selected: currentStatus == 'voted',
                    selectedColor: const Color(0xffDCFCE7),
                    onSelected: (_) {
                      Navigator.pop(ctx);
                      _updateVoteStatus(voter, 'voted', partyPreference: currentParty);
                    },
                  ),
                  ChoiceChip(
                    label: const Text('⬜ बाकी (Pending)'),
                    selected: currentStatus == 'pending',
                    selectedColor: const Color(0xffFEF3C7),
                    onSelected: (_) {
                      Navigator.pop(ctx);
                      _updateVoteStatus(voter, 'pending', partyPreference: currentParty);
                    },
                  ),
                  ChoiceChip(
                    label: const Text('❌ अनुपस्थित (Absent)'),
                    selected: currentStatus == 'absent',
                    selectedColor: const Color(0xffFEE2E2),
                    onSelected: (_) {
                      Navigator.pop(ctx);
                      _updateVoteStatus(voter, 'absent', partyPreference: currentParty);
                    },
                  ),
                ],
              ),
              const SizedBox(height: 14),
              const Text(
                '2. समर्थित पार्टी (वोट अनुमान के लिए):',
                style: TextStyle(fontWeight: FontWeight.w800, color: navy, fontSize: 13),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _partyOptionChip(
                    ctx,
                    voter,
                    label: '✋ कांग्रेस',
                    value: 'congress',
                    selected: currentParty == 'congress',
                    color: green,
                    onPick: () {
                      Navigator.pop(ctx);
                      _updateVoteStatus(voter, 'voted', partyPreference: 'congress');
                    },
                  ),
                  _partyOptionChip(
                    ctx,
                    voter,
                    label: '🪷 भाजपा',
                    value: 'bjp',
                    selected: currentParty == 'bjp',
                    color: orange,
                    onPick: () {
                      Navigator.pop(ctx);
                      _updateVoteStatus(voter, 'voted', partyPreference: 'bjp');
                    },
                  ),
                  _partyOptionChip(
                    ctx,
                    voter,
                    label: '🟡 अन्य',
                    value: 'other',
                    selected: currentParty == 'other',
                    color: const Color(0xffD97706),
                    onPick: () {
                      Navigator.pop(ctx);
                      _updateVoteStatus(voter, 'voted', partyPreference: 'other');
                    },
                  ),
                  _partyOptionChip(
                    ctx,
                    voter,
                    label: '⚪ अनिर्णीत',
                    value: 'undecided',
                    selected: currentParty == 'undecided',
                    color: muted,
                    onPick: () {
                      Navigator.pop(ctx);
                      _updateVoteStatus(voter, currentStatus, partyPreference: 'undecided');
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _partyOptionChip(
    BuildContext ctx,
    Map<String, dynamic> voter, {
    required String label,
    required String value,
    required bool selected,
    required Color color,
    required VoidCallback onPick,
  }) {
    return ActionChip(
      avatar: selected ? Icon(Icons.check_circle, size: 16, color: color) : null,
      label: Text(
        label,
        style: TextStyle(
          color: selected ? color : navy,
          fontWeight: FontWeight.w800,
        ),
      ),
      backgroundColor: selected ? color.withValues(alpha: 0.12) : const Color(0xffF8FAFC),
      side: BorderSide(color: selected ? color : border),
      onPressed: onPick,
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Scaffold(
      backgroundColor: const Color(0xffF8FAFC),
      body: Column(
        children: [
          Container(
            color: Colors.white,
            child: TabBar(
              controller: _tabController,
              labelColor: const Color(0xff1E40AF),
              unselectedLabelColor: muted,
              indicatorColor: const Color(0xff1E40AF),
              indicatorWeight: 3,
              labelStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
              tabs: const [
                Tab(text: '📊 गणना व जीत अनुमान'),
                Tab(text: '✅ मतदान टिक (Booth Tick)'),
              ],
            ),
          ),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _buildAnalyticsTab(),
                _buildPollingChecklistTab(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ===========================================================================
  // TAB 1: SURVEY + POLLING-DAY PRE-RESULT PROJECTION
  // ===========================================================================
  Widget _buildAnalyticsTab() {
    final filtered = search.trim().isEmpty
        ? breakdown
        : breakdown
            .where((item) => '${item['name']}'
                .toLowerCase()
                .contains(search.trim().toLowerCase()))
            .toList();

    return RefreshIndicator(
      onRefresh: _fetchAnalytics,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 100),
        children: [
          _buildPreResultHeroCard(),
          const SizedBox(height: 12),
          _buildScopeChips(),
          const SizedBox(height: 12),
          _buildAnalyticsSearchBar(),
          const SizedBox(height: 14),
          if (loading)
            const Padding(
              padding: EdgeInsets.all(40),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (errorMsg != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    Text(errorMsg!, style: const TextStyle(color: Colors.red)),
                    const SizedBox(height: 10),
                    FilledButton(
                      onPressed: _fetchAnalytics,
                      child: const Text('पुनः प्रयास करें'),
                    ),
                  ],
                ),
              ),
            )
          else if (filtered.isEmpty)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(40),
                child: Text('कोई डेटा नहीं मिला', style: TextStyle(color: muted)),
              ),
            )
          else
            ...filtered.map(_buildBreakdownCard),
        ],
      ),
    );
  }

  Widget _buildPreResultHeroCard() {
    final total = _toInt(totals['totalVoters']);
    final cong = _toInt(totals['congress']);
    final bjp = _toInt(totals['bjp']);
    final other = _toInt(totals['other']);
    final und = _toInt(totals['undecided']);

    final voted = _toInt(totals['voted']);
    final votedCong = _toInt(totals['votedCongress']);
    final votedBjp = _toInt(totals['votedBjp']);
    final votedOther = _toInt(totals['votedOther']);
    final pendingCong = _toInt(totals['pendingCongress']);
    final pendingBjp = _toInt(totals['pendingBjp']);
    final pendingVotes = _toInt(totals['pendingVotes']);
    final projectedLead = _toInt(totals['projectedLead']);
    final votedPct = totals['votedPercent'] ?? 0;

    final String leadBadgeText;
    final Color leadBadgeBg;
    if (voted == 0) {
      leadBadgeText = 'मतदान टिक शुरू करें — लाइव बढ़त यहाँ दिखेगी';
      leadBadgeBg = const Color(0xff334155);
    } else if (projectedLead > 0) {
      leadBadgeText = 'अनुमानित बढ़त: ✋ कांग्रेस +$projectedLead वोट आगे';
      leadBadgeBg = const Color(0xff15803D);
    } else if (projectedLead < 0) {
      leadBadgeText = 'अनुमानित बढ़त: 🪷 भाजपा +${projectedLead.abs()} वोट आगे';
      leadBadgeBg = const Color(0xffC2410C);
    } else {
      leadBadgeText = '⚖️ दोनों प्रमुख दल बराबरी पर ($votedCong - $votedBjp)';
      leadBadgeBg = const Color(0xff1D4ED8);
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xff0F172A), Color(0xff1E3A8A)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: const Color(0xff1E3A8A).withValues(alpha: 0.22),
            blurRadius: 14,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'परिणाम से पहले लाइव अनुमान',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 17,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'कुल मतदाता: $total • वोट डले: $voted ($votedPct%)',
                      style: const TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                  ],
                ),
              ),
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white.withValues(alpha: 0.16),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                ),
                onPressed: () => _tabController.animateTo(1),
                icon: const Icon(Icons.fact_check_rounded, size: 16),
                label: const Text('टिक करें', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: total > 0 ? (voted / total).clamp(0.0, 1.0) : 0,
              minHeight: 7,
              backgroundColor: Colors.white.withValues(alpha: 0.15),
              valueColor: const AlwaysStoppedAnimation<Color>(Color(0xff34D399)),
            ),
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: leadBadgeBg,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              leadBadgeText,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w900,
                fontSize: 13,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _statBox(
                '✋ कांग्रेस डले',
                '$votedCong',
                'सर्वे $cong • बाकी $pendingCong',
                const Color(0xff22C55E),
              ),
              const SizedBox(width: 8),
              _statBox(
                '🪷 भाजपा डले',
                '$votedBjp',
                'सर्वे $bjp • बाकी $pendingBjp',
                const Color(0xffF97316),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _statBox(
                '🟡 अन्य डले',
                '$votedOther',
                'सर्वे $other',
                const Color(0xffFACC15),
              ),
              const SizedBox(width: 8),
              _statBox(
                '⏳ वोट बाकी',
                '$pendingVotes',
                'अनिर्णीत सर्वे $und',
                const Color(0xff94A3B8),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _statBox(String label, String val, String sub, Color dot) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    label,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              val,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w900,
              ),
            ),
            Text(
              sub,
              style: const TextStyle(color: Colors.white60, fontSize: 10.5),
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildScopeChips() {
    const scopes = [
      ('gramPanchayat', 'ग्राम पंचायत'),
      ('village', 'गाँव अनुसार'),
      ('ward', 'वार्ड अनुसार'),
      ('partNumber', 'भाग / बूथ'),
    ];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: scopes.map((s) {
          final active = groupBy == s.$1;
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              label: Text(s.$2),
              selected: active,
              selectedColor: const Color(0xff1E40AF),
              labelStyle: TextStyle(
                color: active ? Colors.white : navy,
                fontWeight: FontWeight.w700,
              ),
              onSelected: (val) {
                if (val && groupBy != s.$1) {
                  setState(() => groupBy = s.$1);
                  _fetchAnalytics();
                }
              },
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildAnalyticsSearchBar() {
    final hint = switch (groupBy) {
      'village' => 'गाँव का नाम खोजें...',
      'ward' => 'वार्ड खोजें...',
      'partNumber' => 'भाग / बूथ संख्या खोजें...',
      _ => 'ग्राम पंचायत खोजें...',
    };
    return TextField(
      controller: searchController,
      onChanged: (v) => setState(() => search = v),
      decoration: InputDecoration(
        hintText: hint,
        prefixIcon: const Icon(Icons.search_rounded, color: muted),
        suffixIcon: VoiceMicSuffix(
          controller: searchController,
          onChanged: (v) => setState(() => search = v),
          onClear: () => setState(() => search = ''),
        ),
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: border),
        ),
      ),
    );
  }

  Widget _buildBreakdownCard(Map<String, dynamic> item) {
    final name = '${item['name'] ?? 'अन्य'}';
    final tot = _toInt(item['totalVoters']);
    final cong = _toInt(item['congress']);
    final bjp = _toInt(item['bjp']);
    final other = _toInt(item['other']);
    final und = _toInt(item['undecided']);

    final voted = _toInt(item['voted']);
    final votedCong = _toInt(item['votedCongress']);
    final votedBjp = _toInt(item['votedBjp']);
    final pendingCong = _toInt(item['pendingCongress']);
    final lead = _toInt(item['projectedLead']);
    final votedPct = item['votedPercent'] ?? 0;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    groupBy == 'partNumber' ? 'भाग / बूथ $name' : name,
                    style: const TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w800,
                      color: navy,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: voted > 0
                        ? (lead >= 0
                            ? const Color(0xffDCFCE7)
                            : const Color(0xffFFEDD5))
                        : const Color(0xffEFF6FF),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Text(
                    voted > 0
                        ? (lead > 0
                            ? 'डले $voted ($votedPct%) • ✋+$lead'
                            : (lead < 0
                                ? 'डले $voted ($votedPct%) • 🪷+${lead.abs()}'
                                : 'डले $voted ($votedPct%) • बराबरी'))
                        : '$tot मतदाता',
                    style: TextStyle(
                      color: voted > 0
                          ? (lead >= 0
                              ? const Color(0xff15803D)
                              : const Color(0xffC2410C))
                          : const Color(0xff1E40AF),
                      fontWeight: FontWeight.w800,
                      fontSize: 11.5,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            // Polling progress bar
            if (tot > 0) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: SizedBox(
                  height: 9,
                  child: Row(
                    children: [
                      if (cong > 0)
                        Expanded(
                          flex: cong,
                          child: Container(color: const Color(0xff16A34A)),
                        ),
                      if (bjp > 0)
                        Expanded(
                          flex: bjp,
                          child: Container(color: const Color(0xffEA580C)),
                        ),
                      if (other > 0)
                        Expanded(
                          flex: other,
                          child: Container(color: const Color(0xffEAB308)),
                        ),
                      if (und > 0)
                        Expanded(
                          flex: und,
                          child: Container(color: const Color(0xffE2E8F0)),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 9),
            ],
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _miniPill('✋ कांग्रेस: $cong (डले $votedCong)', const Color(0xff16A34A)),
                _miniPill('🪷 भाजपा: $bjp (डले $votedBjp)', const Color(0xffEA580C)),
                _miniPill('🟡 अन्य: $other', const Color(0xffCA8A04)),
                if (pendingCong > 0)
                  _miniPill('⭐ बाकी समर्थक: $pendingCong', const Color(0xff2563EB)),
              ],
            ),
            if (groupBy == 'partNumber' && name != 'अन्य / अनिर्दिष्ट') ...[
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: OutlinedButton.icon(
                  onPressed: () {
                    setState(() {
                      _selectedPart = name;
                      _voteFilter = 'pending';
                    });
                    _tabController.animateTo(1);
                    _fetchBoothVoters();
                  },
                  icon: const Icon(Icons.fact_check_outlined, size: 16),
                  label: const Text('इस बूथ की टिक सूची खोलें'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _miniPill(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  // ===========================================================================
  // TAB 2: POLLING-DAY BOOTH TICK CHECKLIST (PAPER SLIP REPLACEMENT)
  // ===========================================================================
  Widget _buildPollingChecklistTab() {
    final votedInList =
        _boothVoters.where((v) => '${v['voteStatus'] ?? ''}' == 'voted').length;
    final pendingInList = _boothVoters.length - votedInList;

    return Column(
      children: [
        // Top Booth Picker + Live Tally + View Toggle
        Container(
          color: Colors.white,
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: const Color(0xffF8FAFC),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: border),
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          isExpanded: true,
                          value: _parts.any((p) => '${p['value']}' == _selectedPart)
                              ? _selectedPart
                              : '',
                          hint: Text(
                            _loadingParts ? 'भाग लोड हो रहे हैं...' : 'भाग / बूथ चुनें',
                            style: const TextStyle(fontSize: 13),
                          ),
                          items: [
                            const DropdownMenuItem<String>(
                              value: '',
                              child: Text('सभी भाग / बूथ', style: TextStyle(fontWeight: FontWeight.w700)),
                            ),
                            ..._parts.map((p) {
                              final val = '${p['value'] ?? ''}';
                              final cnt = _toInt(p['count']);
                              return DropdownMenuItem<String>(
                                value: val,
                                child: Text(
                                  'भाग नं. $val ($cnt मतदाता)',
                                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                                ),
                              );
                            }),
                          ],
                          onChanged: (val) {
                            setState(() => _selectedPart = val ?? '');
                            _fetchBoothVoters();
                          },
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(
                        value: false,
                        icon: Icon(Icons.view_list_rounded, size: 18),
                      ),
                      ButtonSegment(
                        value: true,
                        icon: Icon(Icons.grid_view_rounded, size: 18),
                      ),
                    ],
                    selected: {_gridMode},
                    onSelectionChanged: (s) => setState(() => _gridMode = s.first),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // Voice Search inside checklist
              TextField(
                controller: _checkSearchCtrl,
                onChanged: _onChecklistSearchChanged,
                onSubmitted: (_) => _fetchBoothVoters(),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'नाम, क्रमांक (S.No), EPIC या मोबाइल खोजें...',
                  prefixIcon: const Icon(Icons.search_rounded, size: 20, color: muted),
                  suffixIcon: VoiceMicSuffix(
                    controller: _checkSearchCtrl,
                    onChanged: _onChecklistSearchChanged,
                    onClear: _fetchBoothVoters,
                  ),
                  filled: true,
                  fillColor: const Color(0xffF8FAFC),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: border),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: border),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              // Filter chips + Quick summary
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _filterChip('all', 'सभी ($_boothTotal)'),
                    _filterChip('pending', '⬜ बाकी'),
                    _filterChip('voted', '✅ वोट पड़ा'),
                    _filterChip('pending_congress', '⭐ बाकी समर्थक'),
                    _filterChip('absent', '❌ अनुपस्थित'),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Text(
                    'इस सूची में: ✅ $votedInList वोट पड़े • ⬜ $pendingInList बाकी',
                    style: const TextStyle(
                      color: navy,
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                    ),
                  ),
                  const Spacer(),
                  const Text(
                    'टैप = तुरंत टिक • लॉन्ग-प्रेस = पार्टी बदलें',
                    style: TextStyle(color: muted, fontSize: 10.5),
                  ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: _loadingVoters
              ? const Center(child: CircularProgressIndicator())
              : _boothVoters.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.fact_check_outlined, size: 48, color: muted),
                          const SizedBox(height: 8),
                          const Text('इस फ़िल्टर में कोई मतदाता नहीं मिला',
                              style: TextStyle(color: muted)),
                          const SizedBox(height: 10),
                          OutlinedButton.icon(
                            onPressed: _fetchBoothVoters,
                            icon: const Icon(Icons.refresh_rounded),
                            label: const Text('रिफ़्रेश करें'),
                          ),
                        ],
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _fetchBoothVoters,
                      child: _gridMode
                          ? _buildSerialNumberGrid()
                          : _buildVoterChecklistList(),
                    ),
        ),
      ],
    );
  }

  Widget _filterChip(String value, String label) {
    final selected = _voteFilter == value;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ChoiceChip(
        label: Text(label, style: const TextStyle(fontSize: 12)),
        selected: selected,
        selectedColor: const Color(0xff1E40AF),
        labelStyle: TextStyle(
          color: selected ? Colors.white : navy,
          fontWeight: FontWeight.w700,
        ),
        visualDensity: VisualDensity.compact,
        onSelected: (ok) {
          if (ok && _voteFilter != value) {
            setState(() => _voteFilter = value);
            _fetchBoothVoters();
          }
        },
      ),
    );
  }

  Widget _buildSerialNumberGrid() {
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 100),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 5,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
        childAspectRatio: 1.05,
      ),
      itemCount: _boothVoters.length,
      itemBuilder: (_, idx) {
        final v = _boothVoters[idx];
        final serial = '${v['voterSerial'] ?? (idx + 1)}';
        final name = '${v['fullName'] ?? v['name'] ?? ''}';
        final status = '${v['voteStatus'] ?? 'pending'}';
        final party = '${v['partyPreference'] ?? ''}';
        final isVoted = status == 'voted';
        final isAbsent = status == 'absent';

        final bg = isVoted
            ? const Color(0xff16A34A)
            : (isAbsent ? const Color(0xffFEE2E2) : Colors.white);
        final fg = isVoted
            ? Colors.white
            : (isAbsent ? const Color(0xffB91C1C) : navy);

        return InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _updateVoteStatus(v, isVoted ? 'pending' : 'voted'),
          onLongPress: () => _showQuickVoteSheet(v),
          child: Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isVoted
                    ? const Color(0xff15803D)
                    : (party == 'congress'
                        ? const Color(0xff22C55E)
                        : border),
                width: party == 'congress' && !isVoted ? 1.8 : 1,
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  serial,
                  style: TextStyle(
                    color: fg,
                    fontWeight: FontWeight.w900,
                    fontSize: 15,
                  ),
                ),
                Text(
                  name.split(' ').first,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isVoted ? Colors.white.withValues(alpha: 0.9) : muted,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildVoterChecklistList() {
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 100),
      itemCount: _boothVoters.length,
      itemBuilder: (_, idx) {
        final v = _boothVoters[idx];
        final serial = '${v['voterSerial'] ?? (idx + 1)}';
        final name = '${v['fullName'] ?? v['name'] ?? 'मतदाता'}';
        final rel = '${v['relativeName'] ?? ''}';
        final mobile = '${v['mobile'] ?? ''}'.trim();
        final status = '${v['voteStatus'] ?? 'pending'}';
        final party = '${v['partyPreference'] ?? ''}';
        final isVoted = status == 'voted';
        final isAbsent = status == 'absent';

        return Card(
          margin: const EdgeInsets.only(bottom: 8),
          color: isVoted ? const Color(0xffF0FDF4) : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: isVoted ? const Color(0xff86EFAC) : border,
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => _updateVoteStatus(v, isVoted ? 'pending' : 'voted'),
            onLongPress: () => _showQuickVoteSheet(v),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  // Tick badge
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: isVoted
                          ? const Color(0xff16A34A)
                          : (isAbsent
                              ? const Color(0xffFEE2E2)
                              : const Color(0xffEFF6FF)),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    alignment: Alignment.center,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          isVoted
                              ? Icons.check_rounded
                              : (isAbsent
                                  ? Icons.close_rounded
                                  : Icons.check_box_outline_blank_rounded),
                          size: 16,
                          color: isVoted
                              ? Colors.white
                              : (isAbsent ? const Color(0xffDC2626) : blue),
                        ),
                        Text(
                          '#$serial',
                          style: TextStyle(
                            color: isVoted
                                ? Colors.white
                                : (isAbsent ? const Color(0xffDC2626) : navy),
                            fontWeight: FontWeight.w900,
                            fontSize: 10.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                name,
                                style: TextStyle(
                                  color: navy,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 14.5,
                                  decoration: isVoted
                                      ? TextDecoration.none
                                      : TextDecoration.none,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (party == 'congress')
                              const Text('✋', style: TextStyle(fontSize: 13))
                            else if (party == 'bjp')
                              const Text('🪷', style: TextStyle(fontSize: 13)),
                          ],
                        ),
                        if (rel.isNotEmpty)
                          Text(
                            'पिता/पति: $rel',
                            style: const TextStyle(color: muted, fontSize: 12),
                            overflow: TextOverflow.ellipsis,
                          ),
                        Text(
                          [
                            if ('${v['village'] ?? ''}'.isNotEmpty) '${v['village']}',
                            if ('${v['houseNumber'] ?? ''}'.isNotEmpty)
                              'मकान ${v['houseNumber']}',
                            if (mobile.isNotEmpty) '📞 $mobile',
                          ].join(' • '),
                          style: const TextStyle(color: muted, fontSize: 11.5),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  if (mobile.isNotEmpty && !isVoted) ...[
                    IconButton(
                      tooltip: 'कॉल करें',
                      icon: const Icon(Icons.call_rounded, color: green, size: 20),
                      visualDensity: VisualDensity.compact,
                      onPressed: () => callNumber(context, mobile),
                    ),
                    IconButton(
                      tooltip: 'वोट के लिए WhatsApp याद दिलाएं',
                      icon: const Icon(Icons.chat_rounded, color: Color(0xff15803D), size: 20),
                      visualDensity: VisualDensity.compact,
                      onPressed: () => openWhatsApp(
                        context,
                        mobile,
                        recipientName: name,
                        message:
                            'नमस्ते $name जी, कृपया आज अपने मतदान केंद्र (भाग ${_selectedPart.isNotEmpty ? _selectedPart : (v['partNumber'] ?? '')}, क्रमांक $serial) पर जाकर अपना कीमती वोट अवश्य डालें। धन्यवाद!',
                      ),
                    ),
                  ],
                  IconButton(
                    tooltip: 'पार्टी / स्थिति बदलें',
                    icon: const Icon(Icons.more_vert_rounded, color: muted, size: 19),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _showQuickVoteSheet(v),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
