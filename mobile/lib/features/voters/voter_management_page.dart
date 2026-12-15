import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../../core/api_client.dart';
import '../../core/caste_data.dart';
import '../../core/contact_actions.dart';
import '../../core/file_saver.dart';
import '../../core/offline_voter_cache.dart';
import '../../core/phone_contacts_bridge.dart';
import '../../core/picked_file_source.dart';
import '../../core/print_helper.dart';
import '../../core/theme.dart';
import '../../utils/excel_generator.dart';
import '../../widgets/image_crop_dialog.dart';
import '../../widgets/mobile_components.dart';
import '../../widgets/voice_search_field.dart';
import '../../widgets/voter_phonebook.dart'
    show voterPhotoHeaders, voterPhotoUrl;
import '../families/family_members.dart';
import 'voter_contact_actions.dart';
import 'voter_edit_page.dart';
import 'voter_spreadsheet_page.dart';
import 'bulk_anubhag_editor_page.dart';

class VoterManagementPage extends StatefulWidget {
  const VoterManagementPage({
    super.key,
    this.initialAreaId,
    this.initialAreaName,
    this.initialProfileCompletionStatus,
    this.initialVillage,
    this.initialGramPanchayat,
    this.initialPartNumber,
    this.initialTehsil,
    this.initialWard,
    this.initialMunicipality,
    this.initialPanchayatSamitiWard,
    this.initialPanchayatSamiti,
    this.initialFavoriteFilter = false,
    this.initialUpdatedBy,
    this.initialUpdatedByName,
  });

  final String? initialAreaId;
  final String? initialAreaName;
  final String? initialProfileCompletionStatus;
  final String? initialVillage;
  final String? initialGramPanchayat;
  final String? initialPartNumber;
  final String? initialTehsil;
  final String? initialWard;
  final String? initialMunicipality;
  final String? initialPanchayatSamitiWard;
  final String? initialPanchayatSamiti;
  final bool initialFavoriteFilter;
  final String? initialUpdatedBy;
  final String? initialUpdatedByName;

  @override
  State<VoterManagementPage> createState() => _VoterManagementPageState();
}

class _VoterManagementPageState extends State<VoterManagementPage>
    with WidgetsBindingObserver {
  final search = TextEditingController();
  final sectionNumber = TextEditingController();
  final boothNumber = TextEditingController();
  final location = TextEditingController();
  final village = TextEditingController();
  final pinCode = TextEditingController();
  final voterSerial = TextEditingController();
  final gramPanchayat = TextEditingController();
  final tehsil = TextEditingController();
  final municipality = TextEditingController();
  final municipalWardNumber = TextEditingController();
  final caste = TextEditingController();
  final subCaste = TextEditingController();
  final gotra = TextEditingController();
  final occupation = TextEditingController();
  final organizationPost = TextEditingController();
  final sectionName = TextEditingController();
  final assemblyNumber = TextEditingController();
  final searchFocus = FocusNode();
  final speech = SpeechToText();
  final selectedIds = <String>{};
  final selectedOptionFilters = <String, Map<String, String>>{};
  final selectedOptionLabels = <String, String>{};
  final recentFilters = <_RecentFilter>[];
  bool listening = false;
  bool showAdvancedFilters = false;
  bool favoriteOnly = false;
  int favoriteRatingFilter = 0;
  String updatedByFilter = '';
  String updatedByNameFilter = '';
  String selectedGroupId = '';
  String selectedGroupName = '';
  bool searchOptionsVisible = false;
  String gender = '';
  String verificationStatus = '';
  String profileCompletionStatus = '';
  String support = '';
  String partyPreferenceFilter = '';
  String contactTypeFilter = '';
  String rollType = 'all';
  String matchStatus = '';
  String queryMode = '';
  String nameLetter = '';
  String supplementTypeFilter = '';
  String supplementDateFilter = '';
  String isDeletedFilter = '';
  String houseFilter = '';
  String mobileFilter = ''; // '' = all, 'has_mobile' = with mobile, 'no_mobile' = without mobile
  String duplicateFilter = ''; // '' | 'serial' | 'epic' | 'mobile' | 'name'
  int _duplicateEpicVoters = 0;
  int _duplicateMobileVoters = 0;
  int _duplicateSerialVoters = 0;
  String? samitiWardFilter;
  String? samitiFilter;
  int currentPage = 1;
  final ScrollController _scrollController = ScrollController();
  late Future<Map<String, dynamic>> dashboardFuture;
  late Future<VoterPageResult> votersFuture;
  VoterPageResult? _lastVoterPageResult;
  Timer? searchDebounce;
  Timer? _autoSyncTimer;
  int _pendingDraftsCount = 0;
  static const int pageSize = 50;

  String get _defaultRollType {
    final u = api.user;
    if (u == null) return 'all';
    if (u['role'] == 'admin') return 'all';
    return u['allowedRollType'] ?? 'municipal';
  }

  void _onDataChanged() {
    _checkPendingEdits();
    _refreshInPlace();
  }

  Future<void> _checkPendingEdits() async {
    final edits = await OfflineVoterCache.getPendingEdits();
    if (mounted && _pendingDraftsCount != edits.length) {
      setState(() => _pendingDraftsCount = edits.length);
    }
  }

  Future<void> _triggerAutoSync({bool notifyIfNone = false}) async {
    if (!mounted) return;
    await _checkPendingEdits();
    final hasPending = await OfflineVoterCache.hasPendingEdits();
    if (!hasPending) {
      if (notifyIfNone && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('कोई ऑफलाइन बदलाव सिंक के लिए शेष नहीं है ✅'),
          duration: Duration(seconds: 2),
        ));
      }
      return;
    }

    final synced = await OfflineVoterCache.syncPendingEdits();
    if (synced > 0 && mounted) {
      final remaining = await OfflineVoterCache.getPendingEdits();
      setState(() {
        _pendingDraftsCount = remaining.length;
        refreshVoters();
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        backgroundColor: const Color(0xff16a34a),
        behavior: SnackBarBehavior.floating,
        content: Text(
            '🎉 $synced ऑफलाइन बदलाव लाइव सर्वर पर सुरक्षित (Sync) हो गए! ✅'),
      ));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _triggerAutoSync();
      _checkPendingEdits();
    }
  }

  void refreshVoters() {
    _checkPendingEdits();
    votersFuture = OfflineVoterCache.loadPage(
      query: filterQuery,
      page: currentPage,
      limit: pageSize,
    );
  }

  void _refreshInPlace() {
    _checkPendingEdits();
    final savedOffset = _scrollController.hasClients ? _scrollController.offset : null;
    if (mounted) setState(() {});
    OfflineVoterCache.loadPage(
      query: filterQuery,
      page: currentPage,
      limit: pageSize,
    ).then((res) {
      if (mounted) {
        setState(() {
          _lastVoterPageResult = res;
          votersFuture = Future.value(res);
        });
        if (savedOffset != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _scrollController.hasClients) {
              final maxExt = _scrollController.position.maxScrollExtent;
              _scrollController.jumpTo(savedOffset.clamp(0.0, maxExt));
            }
          });
        }
      }
    }).catchError((_) {});
  }

  void filtersChanged() => setState(() {
        _lastVoterPageResult = null;
        currentPage = 1;
        refreshVoters();
      });

  void searchChanged(String _) {
    searchDebounce?.cancel();
    setState(() {});
    searchDebounce = Timer(const Duration(milliseconds: 450), () {
      if (mounted) filtersChanged();
    });
  }

  @override
  void initState() {
    super.initState();
    searchFocus.addListener(() {
      if (mounted && searchFocus.hasFocus && !searchOptionsVisible) {
        setState(() => searchOptionsVisible = true);
      }
    });
    profileCompletionStatus = widget.initialProfileCompletionStatus ?? '';
    if (widget.initialFavoriteFilter) {
      favoriteOnly = true;
    }
    if (widget.initialUpdatedBy != null && widget.initialUpdatedBy!.isNotEmpty) {
      updatedByFilter = widget.initialUpdatedBy!;
      updatedByNameFilter = widget.initialUpdatedByName ?? 'कार्यकर्ता';
    }
    if (widget.initialVillage != null && widget.initialVillage!.isNotEmpty) {
      village.text = widget.initialVillage!;
    }
    if (widget.initialGramPanchayat != null && widget.initialGramPanchayat!.isNotEmpty) {
      gramPanchayat.text = widget.initialGramPanchayat!;
    }
    if (widget.initialPartNumber != null && widget.initialPartNumber!.isNotEmpty) {
      boothNumber.text = widget.initialPartNumber!;
    }
    if (widget.initialTehsil != null && widget.initialTehsil!.isNotEmpty) {
      tehsil.text = widget.initialTehsil!;
    }
    if (widget.initialMunicipality != null && widget.initialMunicipality!.isNotEmpty) {
      municipality.text = widget.initialMunicipality!;
    }
    if (widget.initialWard != null && widget.initialWard!.isNotEmpty) {
      municipalWardNumber.text = widget.initialWard!;
      rollType = 'municipal';
    }
    if (widget.initialPanchayatSamitiWard != null && widget.initialPanchayatSamitiWard!.isNotEmpty) {
      samitiWardFilter = widget.initialPanchayatSamitiWard!;
      rollType = 'all';
    }
    if (widget.initialPanchayatSamiti != null && widget.initialPanchayatSamiti!.isNotEmpty) {
      samitiFilter = widget.initialPanchayatSamiti!;
      if (tehsil.text.isEmpty) tehsil.text = widget.initialPanchayatSamiti!;
    }
    // Pre-populate persistent scope for restricted / scoped users if not already set
    final u = api.user;
    if (u != null && u['role'] != 'admin') {
      if (widget.initialWard == null || widget.initialWard!.isEmpty) {
        rollType = _defaultRollType;
      }
      if (samitiWardFilter == null && u['assignedSamitiWards'] is List && (u['assignedSamitiWards'] as List).isNotEmpty) {
        samitiWardFilter = (u['assignedSamitiWards'] as List).first.toString();
        if (tehsil.text.isEmpty && u['assignedSamiti'] != null) {
          tehsil.text = u['assignedSamiti'].toString();
        }
      }
      if (gramPanchayat.text.isEmpty) {
        final gps = (u['assignedGramPanchayats'] as List? ?? []).where((s) => '$s'.trim().isNotEmpty).toList();
        if (gps.length == 1) gramPanchayat.text = '${gps.first}'.trim();
      }
      if (municipalWardNumber.text.isEmpty) {
        final wards = (u['assignedWards'] as List? ?? []).where((s) => '$s'.trim().isNotEmpty).toList();
        if (wards.length == 1) municipalWardNumber.text = '${wards.first}'.trim();
      }
      if (boothNumber.text.isEmpty) {
        final parts = (u['assignedParts'] as List? ?? []).where((s) => '$s'.trim().isNotEmpty).toList();
        if (parts.length == 1) boothNumber.text = '${parts.first}'.trim();
      }
      if (village.text.isEmpty) {
        final vils = (u['assignedVillages'] as List? ?? []).where((s) => '$s'.trim().isNotEmpty).toList();
        if (vils.length == 1) village.text = '${vils.first}'.trim();
      }
    }
    dashboardFuture = api.get('/api/reports/dashboard');
    WidgetsBinding.instance.addObserver(this);
    api.dataVersion.addListener(_onDataChanged);
    _checkPendingEdits();
    _autoSyncTimer = Timer.periodic(const Duration(seconds: 12), (_) {
      _triggerAutoSync();
    });
    _triggerAutoSync();
    _loadDuplicateSummary();
    refreshVoters();
  }

  Future<void> _loadDuplicateSummary() async {
    try {
      final res = await api.get('/api/members/duplicate-summary');
      if (!mounted) return;
      setState(() {
        _duplicateEpicVoters = (res['duplicateEpicVoters'] as num?)?.toInt() ?? 0;
        _duplicateMobileVoters = (res['duplicateMobileVoters'] as num?)?.toInt() ?? 0;
        _duplicateSerialVoters = (res['duplicateSerialVoters'] as num?)?.toInt() ?? 0;
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    api.dataVersion.removeListener(_onDataChanged);
    _autoSyncTimer?.cancel();
    searchDebounce?.cancel();
    _scrollController.dispose();
    search.dispose();
    sectionNumber.dispose();
    boothNumber.dispose();
    location.dispose();
    village.dispose();
    pinCode.dispose();
    voterSerial.dispose();
    gramPanchayat.dispose();
    tehsil.dispose();
    municipality.dispose();
    municipalWardNumber.dispose();
    caste.dispose();
    subCaste.dispose();
    gotra.dispose();
    occupation.dispose();
    organizationPost.dispose();
    sectionName.dispose();
    assemblyNumber.dispose();
    searchFocus.dispose();
    speech.stop();
    super.dispose();
  }

  Map<String, String?> get filterQuery {
    final query = <String, String?>{
      'q': search.text.trim(),
      'sectionNumber': sectionNumber.text.trim(),
      'sectionName': sectionName.text.trim(),
      'partNumber': boothNumber.text.trim(),
      'assemblyNumber': assemblyNumber.text.trim(),
      'location': location.text.trim(),
      'village': village.text.trim(),
      'pinCode': pinCode.text.trim(),
      'voterSerial': voterSerial.text.trim(),
      'gramPanchayat': gramPanchayat.text.trim(),
      'tehsil': tehsil.text.trim(),
      'samiti': tehsil.text.trim(),
      if (samitiWardFilter != null && samitiWardFilter!.isNotEmpty) 'panchayatSamitiWard': samitiWardFilter!,
      if (samitiWardFilter != null && samitiWardFilter!.isNotEmpty) 'samitiWard': samitiWardFilter!,
      if (samitiFilter != null && samitiFilter!.isNotEmpty) 'panchayatSamiti': samitiFilter!,
      'municipality': municipality.text.trim(),
      'rollType': rollType,
      'matchStatus': matchStatus,
      'municipalWard': municipalWardNumber.text.trim(),
      'wardNumber': municipalWardNumber.text.trim(),
      'caste': caste.text.trim(),
      'subCaste': subCaste.text.trim(),
      'gotra': gotra.text.trim(),
      if (houseFilter.isNotEmpty) 'houseFilter': houseFilter,
      'occupation': occupation.text.trim(),
      'organizationPost': organizationPost.text.trim(),
      'contactType': api.user?['role'] == 'booth' ? 'voter' : contactTypeFilter,
      'partyPreference': partyPreferenceFilter,
      'supportLevel': support,
      'gender': gender,
      'verificationStatus': verificationStatus,
      'profileCompletionStatus': profileCompletionStatus,
      'favorite': (favoriteOnly || favoriteRatingFilter > 0) ? 'true' : '',
      if (favoriteRatingFilter > 0) 'favoriteRating': '$favoriteRatingFilter',
      if (updatedByFilter.isNotEmpty) 'updatedBy': updatedByFilter,
      if (selectedGroupId.isNotEmpty) 'groupId': selectedGroupId,
      'area': widget.initialAreaId,
      'letter': nameLetter,
      if (supplementTypeFilter.isNotEmpty) 'supplementType': supplementTypeFilter,
      if (supplementDateFilter.isNotEmpty) 'supplementDate': supplementDateFilter,
      if (isDeletedFilter.isNotEmpty) 'isDeleted': isDeletedFilter,
      if (mobileFilter == 'has_mobile') 'hasMobile': 'true',
      if (mobileFilter == 'no_mobile') 'missingMobile': 'true',
      if (duplicateFilter.isNotEmpty) 'duplicateFilter': duplicateFilter,
      if (queryMode.isNotEmpty) 'qMode': queryMode,
      if (queryMode.isEmpty && nameLetter.isNotEmpty) 'qMode': 'name',
    };
    for (final values in selectedOptionFilters.values) {
      query.addAll(values);
    }
    return query;
  }

  Future<void> toggleVoiceSearch() async {
    if (listening) {
      await speech.stop();
      if (mounted) setState(() => listening = false);
      return;
    }
    final available = await speech.initialize(
      onStatus: (status) {
        if (mounted && (status == 'done' || status == 'notListening')) {
          setState(() => listening = false);
        }
      },
      onError: (_) {
        if (mounted) setState(() => listening = false);
      },
    );
    if (!available) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('इस डिवाइस पर voice search उपलब्ध नहीं है।')),
      );
      return;
    }
    setState(() => listening = true);
    await speech.listen(
      listenOptions: SpeechListenOptions(
        localeId: 'hi_IN',
        listenMode: ListenMode.search,
        partialResults: true,
      ),
      onResult: (result) {
        search.text = result.recognizedWords;
        search.selection = TextSelection.collapsed(offset: search.text.length);
        setState(() {});
        if (result.finalResult) filtersChanged();
      },
    );
  }

  void clearFilters() {
    for (final controller in [
      search,
      sectionNumber,
      sectionName,
      boothNumber,
      assemblyNumber,
      location,
      village,
      pinCode,
      voterSerial,
      gramPanchayat,
      tehsil,
      municipality,
      municipalWardNumber,
      caste,
      subCaste,
      gotra,
      occupation,
      organizationPost,
    ]) {
      controller.clear();
    }
    setState(() {
      support = '';
      partyPreferenceFilter = '';
      gender = '';
      verificationStatus = '';
      profileCompletionStatus = '';
      favoriteOnly = false;
      favoriteRatingFilter = 0;
      updatedByFilter = '';
      updatedByNameFilter = '';
      contactTypeFilter = '';
      rollType = _defaultRollType;
      matchStatus = '';
      queryMode = '';
      nameLetter = '';
      supplementTypeFilter = '';
      supplementDateFilter = '';
      isDeletedFilter = '';
      duplicateFilter = '';
      houseFilter = '';
      mobileFilter = '';
      currentPage = 1;
      selectedIds.clear();
      selectedOptionFilters.clear();
      selectedOptionLabels.clear();
      refreshVoters();
    });
  }

  String _filterValue(String field, TextEditingController controller) =>
      selectedOptionLabels[field] ?? controller.text.trim();

  String get partVillageValue =>
      selectedOptionLabels['partVillage'] ??
      [
        if (village.text.trim().isNotEmpty) village.text.trim(),
        if (boothNumber.text.trim().isNotEmpty)
          'भाग ${boothNumber.text.trim()}',
      ].join(' · ');

  void _rememberRecentFilter(String field, String title, _FilterOption option) {
    recentFilters.removeWhere(
        (item) => item.field == field && item.label == option.label);
    recentFilters.insert(
      0,
      _RecentFilter(
        field: field,
        title: title,
        label: option.label,
        filters: option.filters,
      ),
    );
    if (recentFilters.length > 8) {
      recentFilters.removeRange(8, recentFilters.length);
    }
  }

  void _applyRecentFilter(_RecentFilter filter) => setState(() {
        if (filter.field == 'partVillage') {
          for (final field in ['village', 'partNumber', 'section']) {
            selectedOptionFilters.remove(field);
            selectedOptionLabels.remove(field);
          }
          village.text = filter.filters['village'] ?? '';
          boothNumber.text = filter.filters['partNumber'] ?? '';
          sectionNumber.clear();
          sectionName.clear();
        } else if (filter.field == 'section') {
          sectionNumber.text = filter.filters['sectionNumber'] ?? '';
          sectionName.text = filter.filters['sectionName'] ?? filter.label;
        }
        selectedOptionFilters[filter.field] = filter.filters;
        selectedOptionLabels[filter.field] = filter.label;
        currentPage = 1;
        selectedIds.clear();
        refreshVoters();
      });

  void _clearFilterText(TextEditingController controller) => setState(() {
        controller.clear();
        currentPage = 1;
        selectedIds.clear();
        refreshVoters();
      });

  void _clearSmartOrText(String field, TextEditingController controller) =>
      setState(() {
        selectedOptionFilters.remove(field);
        selectedOptionLabels.remove(field);
        controller.clear();
        currentPage = 1;
        selectedIds.clear();
        refreshVoters();
      });

// ignore: unused_element
  void _clearLocationFilters() => setState(() {
        for (final field in [
          'assembly',
          'partVillage',
          'village',
          'gramPanchayat',
          'partNumber',
          'section',
        ]) {
          selectedOptionFilters.remove(field);
          selectedOptionLabels.remove(field);
        }
        assemblyNumber.clear();
        village.clear();
        gramPanchayat.clear();
        boothNumber.clear();
        sectionNumber.clear();
        sectionName.clear();
        voterSerial.clear();
        currentPage = 1;
        selectedIds.clear();
        refreshVoters();
      });

  List<_ActiveFilterData> get activeFilterChips {
    final chips = <_ActiveFilterData>[];
    void add(String label, String value, VoidCallback onClear) {
      final clean = value.trim();
      if (clean.isEmpty) return;
      chips
          .add(_ActiveFilterData(label: label, value: clean, onClear: onClear));
    }

    add('Search', search.text, () => _clearFilterText(search));
    if (favoriteOnly) {
      add(
          'फ़िल्टर',
          '⭐ केवल फ़ेवरेट',
          () => setState(() {
                favoriteOnly = false;
                currentPage = 1;
                refreshVoters();
              }));
    }
    if (favoriteRatingFilter > 0) {
      add(
          'स्टार',
          '$favoriteRatingFilter★ पसंदीदा',
          () => setState(() {
                favoriteRatingFilter = 0;
                currentPage = 1;
                refreshVoters();
              }));
    }
    if (updatedByFilter.isNotEmpty) {
      add(
          'कार्यकर्ता',
          '👤 $updatedByNameFilter',
          () => setState(() {
                updatedByFilter = '';
                updatedByNameFilter = '';
                currentPage = 1;
                refreshVoters();
              }));
    }
    if (mobileFilter.isNotEmpty) {
      add(
          'मोबाइल',
          mobileFilter == 'has_mobile' ? '📱 केवल मोबाइल वाले' : '🚫 बिना मोबाइल वाले',
          () => setState(() {
                mobileFilter = '';
                currentPage = 1;
                selectedIds.clear();
                refreshVoters();
              }));
    }
    add(
        'Type',
        _contactTypeFilterLabel(contactTypeFilter),
        () => setState(() {
              contactTypeFilter = '';
              rollType = _defaultRollType;
              matchStatus = '';
              currentPage = 1;
              selectedIds.clear();
              refreshVoters();
            }));
    add(
        'अक्षर',
        nameLetter,
        () => setState(() {
              nameLetter = '';
              currentPage = 1;
              selectedIds.clear();
              refreshVoters();
            }));
    add(
        'पार्टी',
        _partyPreferenceLabel(partyPreferenceFilter),
        () => setState(() {
              partyPreferenceFilter = '';
              currentPage = 1;
              selectedIds.clear();
              refreshVoters();
            }));
    add(
        'लिंग',
        _genderLabel(gender),
        () => setState(() {
              gender = '';
              currentPage = 1;
              selectedIds.clear();
              refreshVoters();
            }));
    add(
        'सर्वे',
        profileCompletionStatus == 'complete'
            ? 'पूर्ण'
            : (profileCompletionStatus == 'pending' ? 'बाकी' : ''),
        () => setState(() {
              profileCompletionStatus = '';
              favoriteOnly = false;
              currentPage = 1;
              selectedIds.clear();
              refreshVoters();
            }));
    add(
        'सत्यापन',
        _verificationLabel(verificationStatus),
        () => setState(() {
              verificationStatus = '';
              profileCompletionStatus = '';
              favoriteOnly = false;
              currentPage = 1;
              selectedIds.clear();
              refreshVoters();
            }));
    add('विधानसभा', _filterValue('assembly', assemblyNumber),
        () => _clearSmartOrText('assembly', assemblyNumber));
    add('भाग / गाँव', partVillageValue, _clearPartVillageFilter);
    add('अनुभाग / मोहल्ला', _filterValue('section', sectionName),
        _clearSectionFilter);
    add('तहसील', _filterValue('tehsil', tehsil),
        () => _clearSmartOrText('tehsil', tehsil));
    add('नगर पालिका', _filterValue('municipality', municipality),
        () => _clearSmartOrText('municipality', municipality));
    add('स्थान', location.text, () => _clearFilterText(location));
    add('PIN', pinCode.text, () => _clearFilterText(pinCode));
    add('क्रम संख्या', voterSerial.text, () => _clearFilterText(voterSerial));
    add('जाति', _filterValue('caste', caste), _clearCasteFilter);
    add('उपजाति', _filterValue('subCaste', subCaste),
        () => _clearSmartOrText('subCaste', subCaste));
    add(
        'डुप्लीकेट',
        switch (duplicateFilter) {
          'serial' => 'समान क्रमांक',
          'epic' => 'समान EPIC',
          'mobile' => 'समान मोबाइल',
          'name' => 'समान नाम',
          _ => '',
        },
        () => setState(() {
              duplicateFilter = '';
              currentPage = 1;
              selectedIds.clear();
              refreshVoters();
            }));
    add('पद', _filterValue('organizationPost', organizationPost),
        () => _clearSmartOrText('organizationPost', organizationPost));
    add('Vyavsay', _filterValue('occupation', occupation),
        () => _clearSmartOrText('occupation', occupation));
    return chips;
  }

  String _contactTypeFilterLabel(String value) => switch (value) {
        'voter' => 'Matdata',
        'personal' => 'Personal',
        _ => '',
      };

  void _setContactTypeFilter(String value) => setState(() {
        contactTypeFilter = value;
        currentPage = 1;
        selectedIds.clear();
        refreshVoters();
      });

  String _partyPreferenceLabel(String value) => switch (value) {
        'congress' => 'Congress',
        'bjp' => 'BJP',
        'nota' => 'NOTA',
        'other' => 'अन्य पार्टी',
        'undecided' => 'पार्टी तय नहीं',
        _ => '',
      };

  String _genderLabel(String value) => switch (value) {
        'male' => 'पुरुष',
        'female' => 'महिला',
        'other' => 'अन्य',
        _ => '',
      };

  String _verificationLabel(String value) => switch (value) {
        'pending' => 'लंबित',
        'verified' => 'सत्यापित',
        'needs_review' => 'Review आवश्यक',
        'duplicate' => 'डुप्लीकेट',
        _ => '',
      };

  String quickSearchMode(String label) {
    final text = label.toLowerCase();
    if (text.contains('पिता') ||
        text.contains('पति') ||
        text.contains('father')) {
      return 'guardian';
    }
    if (text.contains('epic')) return 'epic';
    if (text.contains('घर') || text.contains('house')) return 'house';
    if (text.contains('मोबाइल') || text.contains('mobile')) return 'mobile';
    if (text.contains('pin')) return 'pin';
    if (text.contains('गाँव') || text.contains('village')) return 'village';
    return 'name';
  }

  void useQuickSearch(String mode) {
    final cleanMode = mode.startsWith('जैसे') ? 'नाम' : mode;
    setState(() {
      queryMode = quickSearchMode(cleanMode);
      currentPage = 1;
      selectedIds.clear();
      refreshVoters();
    });
    searchFocus.requestFocus();
  }

  String get queryModeLabel => switch (queryMode) {
        'name' => 'नाम',
        'guardian' => 'पिता/पति',
        'epic' => 'EPIC',
        'house' => 'घर',
        'mobile' => 'मोबाइल',
        'pin' => 'PIN',
        'village' => 'गाँव',
        _ => '',
      };

  Future<void> openLocationCorrection() async {
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => const _LocationCorrectionDialog(),
    );
    if (changed == true && mounted) {
      setState(() {
        currentPage = 1;
        selectedIds.clear();
        refreshVoters();
      });
    }
  }

  static const smartFieldKeys = <String, List<String>>{
    'assembly': ['assemblyNumber', 'assemblyName'],
    'partVillage': ['village', 'partNumber'],
    'village': ['village'],
    'pinCode': ['pinCode'],
    'gramPanchayat': ['gramPanchayat'],
    'tehsil': ['tehsil'],
    'municipality': ['municipality'],
    'partNumber': ['partNumber'],
    'section': ['sectionNumber', 'sectionName'],
    'caste': ['caste', 'subCaste'],
    'subCaste': ['subCaste'],
    'occupation': ['occupation'],
    'organizationPost': ['organizationPost'],
  };

  void _clearCasteFilter() {
    setState(() {
      caste.clear();
      subCaste.clear();
      for (final key in ['caste', 'subCaste']) {
        selectedOptionFilters.remove(key);
        selectedOptionLabels.remove(key);
      }
      currentPage = 1;
      selectedIds.clear();
      refreshVoters();
    });
  }

  Future<void> openSmartFilter(String field, String title) async {
    if (field == 'section' &&
        api.user?['role'] != 'booth' &&
        partVillageValue.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('पहले भाग / गाँव चुनें।')),
      );
      return;
    }
    if (field == 'subCaste' && _filterValue('caste', caste).trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('पहले जाति चुनें, फिर उसकी उपजातियाँ दिखेंगी।')),
      );
      return;
    }
    final current = Map<String, String?>.from(filterQuery);
    for (final key in smartFieldKeys[field] ?? const <String>[]) {
      current.remove(key);
    }
    for (final key in selectedOptionFilters[field]?.keys ?? const <String>[]) {
      current.remove(key);
    }
    final option = await showDialog<_FilterOption>(
      context: context,
      builder: (_) => _FilterOptionDialog(
        field: field,
        title: title,
        currentFilters: current,
      ),
    );
    if (option == null || !mounted) return;
    setState(() {
      if (field == 'partVillage') {
        for (final oldField in ['village', 'partNumber', 'section']) {
          selectedOptionFilters.remove(oldField);
          selectedOptionLabels.remove(oldField);
        }
        village.text = option.filters['village'] ?? '';
        boothNumber.text = option.filters['partNumber'] ?? '';
        sectionNumber.clear();
        sectionName.clear();
      } else if (field == 'section') {
        sectionNumber.text = option.filters['sectionNumber'] ?? '';
        sectionName.text = option.filters['sectionName'] ?? option.label;
      } else if (field == 'caste') {
        final chosenCaste = option.filters['caste'] ?? option.label;
        caste.text = chosenCaste;
        subCaste.clear();
        selectedOptionFilters.remove('subCaste');
        selectedOptionLabels.remove('subCaste');
      } else if (field == 'subCaste') {
        subCaste.text = option.filters['subCaste'] ?? option.label;
      }
      selectedOptionFilters[field] = option.filters;
      selectedOptionLabels[field] = option.label;
      _rememberRecentFilter(field, title, option);
      currentPage = 1;
      selectedIds.clear();
      refreshVoters();
    });
  }

  Future<_FilterOption?> pickFilterOption(
    String field,
    String title,
    Map<String, String?> currentFilters,
  ) =>
      showDialog<_FilterOption>(
        context: context,
        builder: (_) => _FilterOptionDialog(
          field: field,
          title: title,
          currentFilters: currentFilters,
        ),
      );

  void _clearPartVillageFilter() => setState(() {
        for (final field in [
          'partVillage',
          'village',
          'partNumber',
          'section'
        ]) {
          selectedOptionFilters.remove(field);
          selectedOptionLabels.remove(field);
        }
        village.clear();
        boothNumber.clear();
        sectionNumber.clear();
        sectionName.clear();
        voterSerial.clear();
        currentPage = 1;
        selectedIds.clear();
        refreshVoters();
      });

  void _clearSectionFilter() => setState(() {
        selectedOptionFilters.remove('section');
        selectedOptionLabels.remove('section');
        sectionNumber.clear();
        sectionName.clear();
        voterSerial.clear();
        currentPage = 1;
        selectedIds.clear();
        refreshVoters();
      });

  void clearSmartFilter(String field) {
    if (field == 'partVillage') {
      _clearPartVillageFilter();
      return;
    }
    if (field == 'section') {
      _clearSectionFilter();
      return;
    }
    if (field == 'caste') {
      _clearCasteFilter();
      return;
    }
    if (field == 'subCaste') {
      _clearSmartOrText('subCaste', subCaste);
      return;
    }
    setState(() {
      selectedOptionFilters.remove(field);
      selectedOptionLabels.remove(field);
      currentPage = 1;
      selectedIds.clear();
      refreshVoters();
    });
  }

  Future<void> openCustomPrint() async {
    final options = await showDialog<_PrintOptions>(
      context: context,
      builder: (_) => _PrintOptionsDialog(selectedCount: selectedIds.length),
    );
    if (options == null || !mounted) return;
    await printApiPdf(
      context,
      path: '/api/print/members.pdf',
      jobName: selectedIds.isEmpty ? 'फ़िल्टर किए मतदाता' : 'चयनित मतदाता',
      query: {
        ...filterQuery,
        if (selectedIds.isNotEmpty) 'ids': selectedIds.join(','),
        'fields': options.fields.join(','),
        'columns': '${options.columns}',
        'photo': '${options.photo}',
        'paperSize': options.paperSize,
        'orientation': options.orientation,
      },
    );
  }

  String _activeFiltersSummary() {
    final list = <String>[];
    if (gramPanchayat.text.trim().isNotEmpty) list.add('पंचायत: ${gramPanchayat.text.trim()}');
    if (municipalWardNumber.text.trim().isNotEmpty) list.add('वार्ड: ${municipalWardNumber.text.trim()}');
    if (boothNumber.text.trim().isNotEmpty) list.add('भाग: ${boothNumber.text.trim()}');
    if (village.text.trim().isNotEmpty) list.add('गाँव: ${village.text.trim()}');
    if (caste.text.trim().isNotEmpty) list.add('जाति: ${caste.text.trim()}');
    if (partyPreferenceFilter.isNotEmpty) list.add('पार्टी: ${_partyPreferenceLabel(partyPreferenceFilter)}');
    if (mobileFilter == 'has_mobile') list.add('📱 केवल मोबाइल वाले');
    if (mobileFilter == 'no_mobile') list.add('🚫 बिना मोबाइल वाले');
    if (favoriteOnly) list.add('⭐ पसंदीदा');
    if (search.text.trim().isNotEmpty) list.add('खोज: "${search.text.trim()}"');
    if (list.isEmpty) return 'संपूर्ण सूची';
    return list.join(' • ');
  }

  Future<void> openExcelExport() async {
    final pageItems = (_lastVoterPageResult?.items ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _ExcelExportDialog(
        selectedCount: selectedIds.length,
        currentPageCount: pageItems.length,
        totalMatching: _lastVoterPageResult?.total ?? 0,
        filterSummary: _activeFiltersSummary(),
      ),
    );
    if (result == null || !mounted) return;

    final selectedColumns = (result['columns'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? [];
    if (selectedColumns.isEmpty) return;
    final action = result['action'] as String? ?? 'download';
    final scope = result['scope'] as String? ?? 'all_filtered';
    final useSelectedOnly = scope == 'selected_only' && selectedIds.isNotEmpty;
    final useCurrentPageOnly = scope == 'current_page' && pageItems.isNotEmpty;

    final titlePrefix = useSelectedOnly
        ? 'Selected_Voters_${selectedIds.length}'
        : (useCurrentPageOnly
            ? 'Page_${currentPage}_Voters_${pageItems.length}'
            : (favoriteOnly
                ? 'Favorite_Voters_All'
                : 'Voters_${gramPanchayat.text.isNotEmpty ? gramPanchayat.text.trim() : (municipalWardNumber.text.isNotEmpty ? "Ward_${municipalWardNumber.text.trim()}" : "All_List")}'));
    final fallbackFilename = '$titlePrefix.xlsx';

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            useCurrentPageOnly
                ? 'इस पेज के ${pageItems.length} मतदाताओं का एक्सेल तैयार हो रहा है...'
                : 'पूरी सूची का एक्सेल तैयार किया जा रहा है...',
          ),
          duration: const Duration(seconds: 2),
        ),
      );
    }

    try {
      final allMembers = <Map<String, dynamic>>[];
      if (useCurrentPageOnly) {
        allMembers.addAll(pageItems);
      } else {
        final baseQuery = <String, String?>{
          ...filterQuery,
          'limit': '3000',
          'paged': 'true',
        };
        if (useSelectedOnly) {
          baseQuery['ids'] = selectedIds.join(',');
        }

        final seenIds = <String>{};
        int page = 1;
        final selectedSet = useSelectedOnly ? selectedIds.toSet() : <String>{};

        try {
          while (true) {
            final q = Map<String, String?>.from(baseQuery);
            q['page'] = '$page';
            final res = await api.getQuery('/api/members', q);
            final dynamic rawItems = res['items'] ?? res['data'];
            final List<dynamic> rawList = rawItems is List ? rawItems : (res is List ? (res as List) : const []);
            var chunk = rawList.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
            if (chunk.isEmpty) break;

            if (useSelectedOnly) {
              chunk = chunk.where((m) => selectedSet.contains(m['_id']?.toString())).toList();
            }
            for (final m in chunk) {
              final mId = '${m['_id'] ?? m['id'] ?? ''}';
              if (mId.isEmpty || seenIds.add(mId)) {
                allMembers.add(m);
              }
            }

            if (useSelectedOnly && allMembers.length >= selectedSet.length) {
              break;
            }

            final totalPages = res['pages'] is num ? (res['pages'] as num).toInt() : 1;
            final totalCount = res['total'] is num ? (res['total'] as num).toInt() : 0;
            if (page >= totalPages || (totalCount > 0 && allMembers.length >= totalCount)) {
              break;
            }
            if (chunk.length < 3000 && totalPages <= 1) break;
            page++;
          }
        } catch (_) {
          // Fallback to OfflineVoterCache if offline
          final cached = await OfflineVoterCache.load(query: filterQuery);
          for (final item in cached) {
            if (item is Map) {
              final map = Map<String, dynamic>.from(item);
              if (!useSelectedOnly || selectedSet.contains('${map['_id']}')) {
                allMembers.add(map);
              }
            }
          }
        }
      }

      if (allMembers.isEmpty) {
        throw 'कोई मतदाता रिकॉर्ड नहीं मिला';
      }

      final bytes = ExcelGenerator.createXlsx(
        members: allMembers,
        fieldKeys: selectedColumns,
        sheetName: gramPanchayat.text.isNotEmpty ? gramPanchayat.text.trim() : 'मतदाता सूची',
      );

      if (action == 'share') {
        final tempDir = await getTemporaryDirectory();
        final file = File('${tempDir.path}/$fallbackFilename');
        await file.writeAsBytes(bytes);
        await SharePlus.instance.share(
          ShareParams(
            text: '📊 मतदाता सूची एक्सेल फ़ाइल (.xlsx)',
            files: [XFile(file.path)],
            subject: 'Voter List Excel',
          ),
        );
      } else {
        await saveBytes(fallbackFilename, Uint8List.fromList(bytes));
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('✅ एक्सेल फ़ाइल डाउनलोड हो गई: $fallbackFilename (${allMembers.length} मतदाता)'),
              backgroundColor: const Color(0xff16a34a),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('एक्सेल निर्यात करने में त्रुटि: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  bool _isMemberAlreadyMissing(Object error) {
    return error.toString().toLowerCase().contains('member not found');
  }

  Future<void> recheckOcr() async {
    if (api.user?['role'] != 'admin') return;
    final selected = selectedIds.toList();
    final scope = <String, dynamic>{
      for (final key in [
        'sectionNumber',
        'sectionName',
        'partNumber',
        'assemblyNumber',
        'village',
        'gramPanchayat',
        'tehsil',
        'municipality',
        'booth',
        'ward'
      ])
        if ((filterQuery[key] ?? '').trim().isNotEmpty) key: filterQuery[key],
    };
    if (filterQuery['q'] != null && (filterQuery['q'] as String).trim().isNotEmpty) {
      scope['q'] = filterQuery['q'];
    }

    final payload = <String, dynamic>{
      if (selected.isNotEmpty) 'memberIds': selected,
      ...scope,
    };
    if (selected.isEmpty && scope.isEmpty) {
      payload['all'] = true;
    }

    final countLabel = selected.isNotEmpty
        ? '${selected.length} चयनित मतदाताओं'
        : (scope.isNotEmpty
            ? 'फ़िल्टर किए गए मतदाताओं (अधिकतम 500)'
            : 'सभी मतदाताओं (अधिकतम 500)');

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.document_scanner_outlined, color: blue, size: 44),
        title: const Text('2nd Pass OCR Re-check शुरू करें?'),
        content: Text(
          '$countLabel के सुरक्षित वोटर-कार्ड इमेज को OCR द्वारा दोबारा स्कैन किया जाएगा और EPIC/नाम/संबंध/उम्र आदि स्वतः अपडेट होंगे।\n\nइस प्रक्रिया में कुछ समय लग सकता है।',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('रद्द करें (Cancel)'),
          ),
          FilledButton.icon(
            icon: const Icon(Icons.play_arrow_rounded),
            onPressed: () => Navigator.pop(context, true),
            label: const Text('Re-check शुरू करें'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    int totalDone = 0;
    int totalFailed = 0;
    int currentProgress = 0;
    final totalTarget = selected.isNotEmpty ? selected.length : 0;
    void Function(void Function())? updateDialog;

    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => PopScope(
        canPop: false,
        child: StatefulBuilder(
          builder: (ctx, setDialogState) {
            updateDialog = setDialogState;
            final double? progressValue = (totalTarget > 0)
                ? (currentProgress / totalTarget).clamp(0.0, 1.0)
                : null;
            return AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              content: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const SizedBox(
                          width: 36,
                          height: 36,
                          child: CircularProgressIndicator(strokeWidth: 3),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Text(
                            totalTarget > 1
                                ? 'OCR Re-check: $currentProgress / $totalTarget'
                                : 'OCR Re-check जारी है...',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                          ),
                        ),
                      ],
                    ),
                    if (totalTarget > 1) ...[
                      const SizedBox(height: 14),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: progressValue,
                          minHeight: 6,
                          backgroundColor: Colors.grey.shade200,
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Text(
                      totalTarget > 1
                          ? 'वोटर कार्ड इमेज बैच में स्कैन हो रहे हैं ($currentProgress / $totalTarget)...'
                          : 'वोटर कार्ड इमेज दोबारा स्कैन हो रहे हैं। कृपया प्रतीक्षा करें...',
                      style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );

    try {
      if (selected.isNotEmpty) {
        const batchSize = 10;
        for (var i = 0; i < selected.length; i += batchSize) {
          final chunk = selected.sublist(i, (i + batchSize > selected.length) ? selected.length : i + batchSize);
          try {
            final res = await api.post('/api/members/recheck-ocr', {'memberIds': chunk});
            totalDone += (res['processed'] as num?)?.toInt() ?? 0;
            totalFailed += (res['failedCount'] ?? (res['failed'] as List?)?.length ?? 0) as int;
          } catch (err) {
            totalFailed += chunk.length;
          }
          currentProgress = i + chunk.length;
          if (updateDialog != null) {
            updateDialog!(() {});
          }
        }
      } else {
        final response = await api.post('/api/members/recheck-ocr', payload);
        totalDone = (response['processed'] as num?)?.toInt() ?? 0;
        totalFailed = (response['failedCount'] ?? (response['failed'] as List?)?.length ?? 0) as int;
      }

      final requested = totalTarget > 0 ? totalTarget : totalDone + totalFailed;

      api.notifyDataChanged();
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }

      if (!mounted) return;
      setState(() {
        selectedIds.clear();
        refreshVoters();
      });

      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          icon: Icon(
            totalDone > 0 ? Icons.check_circle_outline_rounded : Icons.info_outline_rounded,
            color: totalDone > 0 ? Colors.green : Colors.orange,
            size: 48,
          ),
          title: const Text('OCR Re-check परिणाम'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('कुल लक्षित मतदाता: $requested'),
              const SizedBox(height: 6),
              Text('✅ सफलतापूर्वक अपडेट: $totalDone',
                  style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold)),
              if (totalFailed > 0) ...[
                const SizedBox(height: 6),
                Text('⚠️ अपरिवर्तित / कार्ड इमेज अनुपलब्ध: $totalFailed',
                    style: const TextStyle(color: Colors.orange)),
              ],
            ],
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('ठीक है (OK)'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            icon: const Icon(Icons.error_outline_rounded, color: Colors.red, size: 48),
            title: const Text('OCR Re-check त्रुटि'),
            content: Text('प्रक्रिया के दौरान त्रुटि आई:\n$error'),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('बंद करें'),
              ),
            ],
          ),
        );
      }
    }
  }
  Future<void> deleteSelectedContacts() async {
    if (selectedIds.isEmpty) return;
    final ids = selectedIds.toList();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.delete_outline_rounded,
            color: Colors.red, size: 42),
        title: const Text('Delete selected contacts?'),
        content: Text(
            '${ids.length} selected contact permanently delete ho jayenge.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.delete_outline_rounded),
            label: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    var deletedCount = 0;
    final locallyRemoved = <String>[];

    try {
      final result = await api.post('/api/members/bulk-delete', {'ids': ids});
      deletedCount = (result['deletedCount'] as num?)?.toInt() ?? 0;
      final serverDeletedIds =
          (result['deletedIds'] as List?)?.map((e) => e.toString()).toList() ??
              [];
      if (serverDeletedIds.isNotEmpty) {
        locallyRemoved.addAll(serverDeletedIds);
      } else if (deletedCount > 0) {
        locallyRemoved.addAll(ids);
      }
    } catch (_) {
      try {
        final result =
            await api.deleteWithBody('/api/members/bulk', {'ids': ids});
        deletedCount = (result['deletedCount'] as num?)?.toInt() ?? 0;
        final serverDeletedIds = (result['deletedIds'] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            [];
        if (serverDeletedIds.isNotEmpty) {
          locallyRemoved.addAll(serverDeletedIds);
        } else if (deletedCount > 0) {
          locallyRemoved.addAll(ids);
        }
      } catch (_) {
        for (final id in ids) {
          try {
            await api.delete('/api/members/$id');
            locallyRemoved.add(id);
            deletedCount += 1;
          } catch (error) {
            if (_isMemberAlreadyMissing(error)) {
              locallyRemoved.add(id);
            }
          }
        }
      }
    }

    if (locallyRemoved.isNotEmpty) {
      await OfflineVoterCache.removeByIds(locallyRemoved);
    } else if (deletedCount == 0) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'कोई मतदाता delete नहीं हुआ। Admin login या delete permission जांचें।',
          ),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    api.notifyDataChanged();

    if (!mounted) return;
    setState(() {
      selectedIds.clear();
      currentPage = 1;
      refreshVoters();
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('$deletedCount मतदाता हटा दिए गए')),
    );
  }

  Future<void> deleteAll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded,
            color: Colors.red, size: 42),
        title: const Text('सभी मतदाता हटा दें?'),
        content: const Text(
          'यह सभी मतदाताओं और संबंधित परिवारों को स्थायी रूप से हटा देगा। '
          'इस कार्रवाई को वापस नहीं किया जा सकता।',
          textAlign: TextAlign.center,
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('रद्द करें')),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.delete_forever),
            label: const Text('हाँ, सभी हटाएं'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final result = await api.deleteWithBody(
        '/api/members',
        {'confirmation': 'DELETE ALL VOTERS'},
      );
      await OfflineVoterCache.clear();
      api.notifyDataChanged();
      if (!mounted) return;
      setState(() {
        selectedIds.clear();
        currentPage = 1;
        refreshVoters();
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            '${result['deletedMembers'] ?? 0} मतदाता और ${result['deletedFamilies'] ?? 0} परिवार हटा दिए गए'),
      ));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  Future<String?> _pickCasteCascadeOption({
    required String field,
    required String title,
    String currentCaste = '',
    String currentSubCaste = '',
  }) =>
      showCasteCascadePicker(
        context,
        field: field,
        title: title,
        currentCaste: currentCaste,
        currentSubCaste: currentSubCaste,
        allowClear: true,
        allowCustomAdd: false,
        clearLabel: 'सभी (फ़िल्टर हटाएं)',
      );

  Future<void> openPhoneFilters() async {
    var nextSupport = support;
    var nextGender = gender;
    var nextVerification = verificationStatus;
    var nextProfileCompletion = profileCompletionStatus;
    var nextMobileFilter = mobileFilter;
    var nextHouseFilter = houseFilter;
    var nextSupplementType = supplementTypeFilter.isNotEmpty
        ? supplementTypeFilter
        : (isDeletedFilter == 'true' ? 'deleted' : '');
    final nextSupplementDate = TextEditingController(text: supplementDateFilter);
    final nextVillage = TextEditingController(text: village.text);
    final nextBooth = TextEditingController(text: boothNumber.text);
    final nextPartVillage = TextEditingController(text: partVillageValue);
    final nextSectionNumber = TextEditingController(text: sectionNumber.text);
    final nextSectionName = TextEditingController(text: sectionName.text);
    final nextSection = TextEditingController(
      text: _filterValue('section', sectionName),
    );
    final nextPosition = TextEditingController(text: organizationPost.text);
    final nextOccupation = TextEditingController(text: occupation.text);
    final nextCaste = TextEditingController(text: caste.text);
    final nextSubCaste = TextEditingController(text: subCaste.text);
    final nextGotra = TextEditingController(text: gotra.text);
    final nextPinCode = TextEditingController(text: pinCode.text);
    final nextVoterSerial = TextEditingController(text: voterSerial.text);

    void applyPhoneFilters() => setState(() {
          support = nextSupport;
          gender = nextGender;
          verificationStatus = nextVerification;
          profileCompletionStatus = nextProfileCompletion;
          mobileFilter = nextMobileFilter;
          houseFilter = nextHouseFilter;
          if (nextSupplementType == 'addition') {
            supplementTypeFilter = 'addition';
            isDeletedFilter = 'false';
          } else if (nextSupplementType == 'deleted') {
            supplementTypeFilter = '';
            isDeletedFilter = 'true';
          } else if (nextSupplementType == 'main') {
            supplementTypeFilter = 'main';
            isDeletedFilter = 'false';
          } else {
            supplementTypeFilter = '';
            isDeletedFilter = '';
          }
          supplementDateFilter = nextSupplementDate.text.trim();
          for (final field in [
            'partVillage',
            'village',
            'partNumber',
            'section',
          ]) {
            selectedOptionFilters.remove(field);
            selectedOptionLabels.remove(field);
          }
          village.text = nextVillage.text.trim();
          boothNumber.text = nextBooth.text.trim();
          sectionNumber.text = nextSectionNumber.text.trim();
          sectionName.text = nextSectionName.text.trim();
          organizationPost.text = nextPosition.text.trim();
          occupation.text = nextOccupation.text.trim();
          caste.text = nextCaste.text.trim();
          subCaste.text = nextSubCaste.text.trim();
          gotra.text = nextGotra.text.trim();
          pinCode.text = nextPinCode.text.trim();
          // Always apply voterSerial directly — backend no longer requires location scope
          voterSerial.text = nextVoterSerial.text.trim();
          currentPage = 1;
          selectedIds.clear();
          refreshVoters();
        });

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            12,
            20,
            MediaQuery.viewInsetsOf(context).bottom + 20,
          ),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: 42,
                height: 4,
                decoration: BoxDecoration(
                  color: border,
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              const SizedBox(height: 18),
              Row(children: [
                const Expanded(
                  child: Text('मतदाता फ़िल्टर',
                      style: TextStyle(
                          color: navy,
                          fontSize: 19,
                          fontWeight: FontWeight.w900)),
                ),
                TextButton(
                  onPressed: () {
                    Navigator.pop(sheetContext);
                    clearFilters();
                  },
                  child: const Text('Reset'),
                ),
              ]),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                value: nextSupplementType,
                decoration: const InputDecoration(
                    labelText: 'नामावली / पूरक सूची (List Type)',
                    prefixIcon: Icon(Icons.menu_book_outlined)),
                items: const [
                  DropdownMenuItem(value: '', child: Text('सभी मतदाता (All)')),
                  DropdownMenuItem(value: 'main', child: Text('मूल सूची (Main Roll)')),
                  DropdownMenuItem(value: 'addition', child: Text('परिवर्धन सूची (Additions / Supp)')),
                  DropdownMenuItem(value: 'deleted', child: Text('विलोपन सूची (Deleted Voters)')),
                ],
                onChanged: (value) =>
                    setSheetState(() => nextSupplementType = value ?? ''),
              ),
              if (nextSupplementType == 'addition') ...[
                const SizedBox(height: 12),
                TextField(
                  controller: nextSupplementDate,
                  decoration: const InputDecoration(
                    labelText: 'परिवर्धन दिनांक (उदा. 07-02-2026)',
                    prefixIcon: Icon(Icons.calendar_today_outlined),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: nextSupport,
                decoration: const InputDecoration(
                    labelText: 'श्रेणी',
                    prefixIcon: Icon(Icons.groups_rounded)),
                items: const [
                  DropdownMenuItem(value: '', child: Text('सभी मतदाता')),
                  DropdownMenuItem(value: 'supporter', child: Text('समर्थक')),
                  DropdownMenuItem(value: 'neutral', child: Text('तटस्थ')),
                  DropdownMenuItem(value: 'opposite', child: Text('विरोधी')),
                  DropdownMenuItem(value: 'undecided', child: Text('अनिर्णीत')),
                ],
                onChanged: (value) =>
                    setSheetState(() => nextSupport = value ?? ''),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: nextGender,
                decoration: const InputDecoration(
                    labelText: 'लिंग', prefixIcon: Icon(Icons.person_outline)),
                items: const [
                  DropdownMenuItem(value: '', child: Text('सभी')),
                  DropdownMenuItem(value: 'male', child: Text('पुरुष')),
                  DropdownMenuItem(value: 'female', child: Text('महिला')),
                  DropdownMenuItem(value: 'other', child: Text('अन्य')),
                ],
                onChanged: (value) =>
                    setSheetState(() => nextGender = value ?? ''),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: nextMobileFilter,
                decoration: const InputDecoration(
                    labelText: 'मोबाइल नंबर स्थिति (Mobile Filter)',
                    prefixIcon: Icon(Icons.phone_android_rounded)),
                items: const [
                  DropdownMenuItem(value: '', child: Text('सभी मतदाता (All)')),
                  DropdownMenuItem(value: 'has_mobile', child: Text('📱 केवल मोबाइल नंबर वाले (With Mobile)')),
                  DropdownMenuItem(value: 'no_mobile', child: Text('🚫 बिना मोबाइल नंबर वाले (Without Mobile)')),
                ],
                onChanged: (value) =>
                    setSheetState(() => nextMobileFilter = value ?? ''),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: nextPartVillage,
                readOnly: true,
                decoration: InputDecoration(
                  labelText: 'भाग / गाँव',
                  prefixIcon: const Icon(Icons.holiday_village_outlined),
                  suffixIcon: const Icon(Icons.list_alt_rounded),
                ),
                onTap: () async {
                  final option = await pickFilterOption(
                    'partVillage',
                    'भाग / गाँव',
                    {
                      if (nextSupport.isNotEmpty) 'supportLevel': nextSupport,
                      if (nextGender.isNotEmpty) 'gender': nextGender,
                      if (nextVerification.isNotEmpty)
                        'verificationStatus': nextVerification,
                      if (gramPanchayat.text.trim().isNotEmpty)
                        'gramPanchayat': gramPanchayat.text.trim(),
                      if (samitiWardFilter != null && samitiWardFilter!.isNotEmpty)
                        'panchayatSamitiWard': samitiWardFilter!,
                      if (samitiFilter != null && samitiFilter!.isNotEmpty)
                        'panchayatSamiti': samitiFilter!,
                      if (tehsil.text.trim().isNotEmpty)
                        'tehsil': tehsil.text.trim(),
                      if (municipalWardNumber.text.trim().isNotEmpty)
                        'municipalWard': municipalWardNumber.text.trim(),
                      if (rollType.isNotEmpty)
                        'rollType': rollType,
                    },
                  );
                  if (option == null) return;
                  setSheetState(() {
                    nextPartVillage.text = option.label;
                    nextVillage.text = option.filters['village'] ?? '';
                    nextBooth.text = option.filters['partNumber'] ?? '';
                    nextSection.clear();
                    nextSectionNumber.clear();
                    nextSectionName.clear();
                    nextVoterSerial.clear();
                  });
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: nextVoterSerial,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'मतदाता क्रम संख्या',
                  hintText: 'भाग क्रमांक से खोजें',
                  prefixIcon: Icon(Icons.format_list_numbered_rounded),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: nextPinCode,
                keyboardType: TextInputType.number,
                maxLength: 6,
                decoration: const InputDecoration(
                  labelText: 'PIN नंबर',
                  prefixIcon: Icon(Icons.pin_drop_outlined),
                  counterText: '',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: nextSection,
                readOnly: true,
                decoration: InputDecoration(
                  labelText: 'अनुभाग / मोहल्ला',
                  prefixIcon: const Icon(Icons.segment_rounded),
                  suffixIcon: const Icon(Icons.list_alt_rounded),
                ),
                onTap: () async {
                  if (nextVillage.text.trim().isEmpty &&
                      nextBooth.text.trim().isEmpty) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('पहले भाग / गाँव चुनें।')),
                    );
                    return;
                  }
                  final option = await pickFilterOption(
                    'section',
                    'अनुभाग / मोहल्ला',
                    {
                      if (nextSupport.isNotEmpty) 'supportLevel': nextSupport,
                      if (nextGender.isNotEmpty) 'gender': nextGender,
                      if (nextVerification.isNotEmpty)
                        'verificationStatus': nextVerification,
                      if (nextVillage.text.trim().isNotEmpty)
                        'village': nextVillage.text.trim(),
                      if (nextBooth.text.trim().isNotEmpty)
                        'partNumber': nextBooth.text.trim(),
                    },
                  );
                  if (option == null) return;
                  setSheetState(() {
                    nextSection.text = option.label;
                    nextSectionNumber.text =
                        option.filters['sectionNumber'] ?? '';
                    nextSectionName.text = option.filters['sectionName'] ?? '';
                  });
                  applyPhoneFilters();
                  if (sheetContext.mounted) Navigator.pop(sheetContext);
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: nextPosition,
                decoration: InputDecoration(
                  labelText: 'Pad / Position',
                  prefixIcon: const Icon(Icons.badge_outlined),
                  suffixIcon: IconButton(
                    tooltip: 'Database se position chunein',
                    icon: const Icon(Icons.list_alt_rounded),
                    onPressed: () async {
                      final option = await pickFilterOption(
                          'organizationPost', 'Pad / Position', {
                        if (nextSupport.isNotEmpty) 'supportLevel': nextSupport,
                        if (nextGender.isNotEmpty) 'gender': nextGender,
                        if (nextVerification.isNotEmpty)
                          'verificationStatus': nextVerification,
                        if (nextVillage.text.trim().isNotEmpty)
                          'village': nextVillage.text.trim(),
                        if (nextBooth.text.trim().isNotEmpty)
                          'partNumber': nextBooth.text.trim(),
                      });
                      if (option == null) return;
                      setSheetState(() => nextPosition.text =
                          option.filters['organizationPost'] ?? option.label);
                    },
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: nextOccupation,
                decoration: InputDecoration(
                  labelText: 'Vyavsay',
                  prefixIcon: const Icon(Icons.work_outline),
                  suffixIcon: IconButton(
                    tooltip: 'Database se vyavsay chunein',
                    icon: const Icon(Icons.list_alt_rounded),
                    onPressed: () async {
                      final option =
                          await pickFilterOption('occupation', 'Vyavsay', {
                        if (nextSupport.isNotEmpty) 'supportLevel': nextSupport,
                        if (nextGender.isNotEmpty) 'gender': nextGender,
                        if (nextVerification.isNotEmpty)
                          'verificationStatus': nextVerification,
                        if (nextVillage.text.trim().isNotEmpty)
                          'village': nextVillage.text.trim(),
                        if (nextBooth.text.trim().isNotEmpty)
                          'partNumber': nextBooth.text.trim(),
                        if (nextPosition.text.trim().isNotEmpty)
                          'organizationPost': nextPosition.text.trim(),
                      });
                      if (option == null) return;
                      setSheetState(() => nextOccupation.text =
                          option.filters['occupation'] ?? option.label);
                    },
                  ),
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: nextVerification,
                decoration: const InputDecoration(
                    labelText: 'डेटा स्थिति',
                    prefixIcon: Icon(Icons.fact_check_outlined)),
                items: const [
                  DropdownMenuItem(value: '', child: Text('सभी')),
                  DropdownMenuItem(value: 'verified', child: Text('सत्यापित')),
                  DropdownMenuItem(
                      value: 'needs_review', child: Text('Review आवश्यक')),
                  DropdownMenuItem(value: 'pending', child: Text('लंबित')),
                ],
                onChanged: (value) =>
                    setSheetState(() => nextVerification = value ?? ''),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: nextCaste,
                readOnly: true,
                decoration: InputDecoration(
                  labelText: 'जाति (Caste)',
                  prefixIcon: const Icon(Icons.groups_2_outlined),
                  suffixIcon: nextCaste.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () => setSheetState(() {
                            nextCaste.clear();
                            nextSubCaste.clear();
                            nextGotra.clear();
                          }),
                        )
                      : const Icon(Icons.arrow_drop_down_rounded),
                ),
                onTap: () async {
                  final picked = await _pickCasteCascadeOption(
                    field: 'caste',
                    title: 'जाति चुनें',
                  );
                  if (picked != null) {
                    setSheetState(() {
                      if (nextCaste.text != picked) {
                        nextSubCaste.clear();
                        nextGotra.clear();
                      }
                      nextCaste.text = picked;
                    });
                  }
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: nextSubCaste,
                readOnly: true,
                decoration: InputDecoration(
                  labelText: nextCaste.text.isNotEmpty
                      ? 'उपजाति (${nextCaste.text})'
                      : 'उपजाति (Sub-Caste)',
                  prefixIcon: const Icon(Icons.account_tree_outlined),
                  suffixIcon: nextSubCaste.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () => setSheetState(() {
                            nextSubCaste.clear();
                            nextGotra.clear();
                          }),
                        )
                      : const Icon(Icons.arrow_drop_down_rounded),
                ),
                onTap: () async {
                  final picked = await _pickCasteCascadeOption(
                    field: 'subCaste',
                    title: nextCaste.text.isNotEmpty
                        ? '${nextCaste.text} - उपजाति चुनें'
                        : 'उपजाति चुनें',
                    currentCaste: nextCaste.text,
                  );
                  if (picked != null) {
                    setSheetState(() {
                      if (nextSubCaste.text != picked) {
                        nextGotra.clear();
                      }
                      nextSubCaste.text = picked;
                    });
                  }
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: nextGotra,
                readOnly: true,
                decoration: InputDecoration(
                  labelText: 'गोत्र (Gotra)',
                  prefixIcon: const Icon(Icons.diversity_3_outlined),
                  suffixIcon: nextGotra.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () => setSheetState(() => nextGotra.clear()),
                        )
                      : const Icon(Icons.arrow_drop_down_rounded),
                ),
                onTap: () async {
                  final picked = await _pickCasteCascadeOption(
                    field: 'gotra',
                    title: 'गोत्र चुनें',
                    currentCaste: nextCaste.text,
                    currentSubCaste: nextSubCaste.text,
                  );
                  if (picked != null) {
                    setSheetState(() => nextGotra.text = picked);
                  }
                },
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: nextHouseFilter,
                decoration: const InputDecoration(
                    labelText: 'मकान नंबर फ़िल्टर',
                    prefixIcon: Icon(Icons.home_work_outlined)),
                items: const [
                  DropdownMenuItem(value: '', child: Text('सभी')),
                  DropdownMenuItem(
                      value: 'missing', child: Text('खाली / 0 मकान नंबर')),
                ],
                onChanged: (value) =>
                    setSheetState(() => nextHouseFilter = value ?? ''),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: nextProfileCompletion,
                decoration: const InputDecoration(
                    labelText: 'सर्वे जानकारी',
                    prefixIcon: Icon(Icons.fact_check_outlined)),
                items: const [
                  DropdownMenuItem(value: '', child: Text('सभी')),
                  DropdownMenuItem(
                      value: 'pending', child: Text('जानकारी बाकी')),
                  DropdownMenuItem(
                      value: 'complete', child: Text('जानकारी पूर्ण')),
                ],
                onChanged: (value) =>
                    setSheetState(() => nextProfileCompletion = value ?? ''),
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: FilledButton.icon(
                  onPressed: () {
                    applyPhoneFilters();
                    Navigator.pop(sheetContext);
                  },
                  icon: const Icon(Icons.check_rounded),
                  label: const Text('फ़िल्टर लागू करें'),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
    nextVillage.dispose();
    nextBooth.dispose();
    nextPartVillage.dispose();
    nextSectionNumber.dispose();
    nextSectionName.dispose();
    nextSection.dispose();
    nextPosition.dispose();
    nextOccupation.dispose();
    nextCaste.dispose();
    nextSubCaste.dispose();
    nextGotra.dispose();
    nextPinCode.dispose();
    nextVoterSerial.dispose();
    nextSupplementDate.dispose();
  }

  void _showStarFilterSheet() {
    showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('पसंदीदा फ़िल्टर (Favorite Rating Filter)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ),
            ListTile(
              leading: const Icon(Icons.clear, color: Colors.grey),
              title: const Text('सभी मतदाता (फ़िल्टर हटाएं)'),
              trailing: (!favoriteOnly && favoriteRatingFilter == 0) ? const Icon(Icons.check, color: Colors.blue) : null,
              onTap: () {
                Navigator.pop(context);
                setState(() {
                  favoriteOnly = false;
                  favoriteRatingFilter = 0;
                  currentPage = 1;
                  refreshVoters();
                });
              },
            ),
            ListTile(
              leading: const Icon(Icons.star, color: orange),
              title: const Text('सभी पसंदीदा (All Favorites)'),
              trailing: (favoriteOnly && favoriteRatingFilter == 0) ? const Icon(Icons.check, color: Colors.blue) : null,
              onTap: () {
                Navigator.pop(context);
                setState(() {
                  favoriteOnly = true;
                  favoriteRatingFilter = 0;
                  currentPage = 1;
                  refreshVoters();
                });
              },
            ),
            ListTile(
              leading: const Icon(Icons.star, color: Colors.amber),
              title: const Text('★ 1-स्टार पसंदीदा'),
              trailing: favoriteRatingFilter == 1 ? const Icon(Icons.check, color: Colors.blue) : null,
              onTap: () {
                Navigator.pop(context);
                setState(() {
                  favoriteOnly = true;
                  favoriteRatingFilter = 1;
                  currentPage = 1;
                  refreshVoters();
                });
              },
            ),
            ListTile(
              leading: Row(mainAxisSize: MainAxisSize.min, children: const [Icon(Icons.star, color: Colors.amber, size: 18), Icon(Icons.star, color: Colors.amber, size: 18)]),
              title: const Text('★★ 2-स्टार पसंदीदा'),
              trailing: favoriteRatingFilter == 2 ? const Icon(Icons.check, color: Colors.blue) : null,
              onTap: () {
                Navigator.pop(context);
                setState(() {
                  favoriteOnly = true;
                  favoriteRatingFilter = 2;
                  currentPage = 1;
                  refreshVoters();
                });
              },
            ),
            ListTile(
              leading: Row(mainAxisSize: MainAxisSize.min, children: const [Icon(Icons.star, color: Colors.amber, size: 18), Icon(Icons.star, color: Colors.amber, size: 18), Icon(Icons.star, color: Colors.amber, size: 18)]),
              title: const Text('★★★ 3-स्टार पसंदीदा (VIP/परिवार)'),
              trailing: favoriteRatingFilter == 3 ? const Icon(Icons.check, color: Colors.blue) : null,
              onTap: () {
                Navigator.pop(context);
                setState(() {
                  favoriteOnly = true;
                  favoriteRatingFilter = 3;
                  currentPage = 1;
                  refreshVoters();
                });
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _showGroupFilterSheet() async {
    List<dynamic> groups = [];
    try {
      groups = await api.getGroups();
    } catch (_) {}

    if (!mounted) return;

    showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('कस्टम ग्रुप्स (Google Contacts Groups)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ),
            ListTile(
              leading: const Icon(Icons.clear, color: Colors.grey),
              title: const Text('सभी ग्रुप्स (फ़िल्टर हटाएं)'),
              trailing: selectedGroupId.isEmpty ? const Icon(Icons.check, color: Colors.blue) : null,
              onTap: () {
                Navigator.pop(context);
                setState(() {
                  selectedGroupId = '';
                  selectedGroupName = '';
                  currentPage = 1;
                  refreshVoters();
                });
              },
            ),
            const Divider(),
            if (groups.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('अभी कोई ग्रुप नहीं बना है। नीचे बटन से नया ग्रुप बनाएं।', style: TextStyle(color: Colors.grey)),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: groups.length,
                  itemBuilder: (_, i) {
                    final g = groups[i];
                    final gId = '${g['_id']}';
                    final gName = '${g['name']}';
                    final count = g['memberCount'] ?? 0;
                    final isSelected = selectedGroupId == gId;
                    return ListTile(
                      leading: const Icon(Icons.label, color: Color(0xff1A73E8)),
                      title: Text(gName),
                      subtitle: Text('$count मतदाता'),
                      trailing: isSelected ? const Icon(Icons.check, color: Colors.blue) : null,
                      onTap: () {
                        Navigator.pop(context);
                        setState(() {
                          selectedGroupId = gId;
                          selectedGroupName = gName;
                          currentPage = 1;
                          refreshVoters();
                        });
                      },
                    );
                  },
                ),
              ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.add_circle_outline, color: Color(0xff1A73E8)),
              title: const Text('+ नया ग्रुप बनाएं (Create Group)'),
              onTap: () async {
                Navigator.pop(context);
                final ctrl = TextEditingController();
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('नया ग्रुप बनाएं'),
                    content: TextField(
                      controller: ctrl,
                      autofocus: true,
                      decoration: const InputDecoration(
                        labelText: 'ग्रुप का नाम (उदा. परिवार, युवा मोर्चा)',
                        hintText: 'ग्रुप नाम लिखें',
                      ),
                    ),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('रद्द करें')),
                      FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('बनाएं')),
                    ],
                  ),
                );
                if (ok == true && ctrl.text.trim().isNotEmpty) {
                  try {
                    final res = await api.createGroup(ctrl.text.trim());
                    final newG = res['group'];
                    if (newG != null) {
                      setState(() {
                        selectedGroupId = '${newG['_id']}';
                        selectedGroupName = '${newG['name']}';
                        currentPage = 1;
                        refreshVoters();
                      });
                    }
                  } catch (e) {
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('ग्रुप बनाने में त्रुटि: $e')),
                      );
                    }
                  }
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _bulkParty() async {
    if (selectedIds.isEmpty) return;
    final selected = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${selectedIds.length} मतदाताओं की पार्टी अपडेट करें'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.back_hand, color: Color(0xff1A73E8)),
              title: const Text('✋ Congress'),
              onTap: () => Navigator.pop(ctx, 'congress'),
            ),
            ListTile(
              leading: const Icon(Icons.spa, color: Color(0xffff9933)),
              title: const Text('🪷 BJP'),
              onTap: () => Navigator.pop(ctx, 'bjp'),
            ),
            ListTile(
              leading: const Icon(Icons.cancel_outlined, color: Colors.grey),
              title: const Text('❌ NOTA'),
              onTap: () => Navigator.pop(ctx, 'nota'),
            ),
            ListTile(
              leading: const Icon(Icons.people_outline, color: Colors.teal),
              title: const Text('◆ अन्य पार्टी (Other)'),
              onTap: () => Navigator.pop(ctx, 'other'),
            ),
            ListTile(
              leading: const Icon(Icons.help_outline, color: Colors.purple),
              title: const Text('❓ पार्टी तय नहीं (Undecided)'),
              onTap: () => Navigator.pop(ctx, 'undecided'),
            ),
          ],
        ),
      ),
    );
    if (selected == null || !mounted) return;
    try {
      final res = await api.post('/api/members/bulk-party', {
        'memberIds': selectedIds.toList(),
        'partyPreference': selected,
      });
      selectedIds.clear();
      refreshVoters();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(res['message'] ?? 'पार्टी प्राथमिकता सफलतापूर्वक अपडेट की गई।'),
          backgroundColor: Colors.green,
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('त्रुटि: $e'),
          backgroundColor: Colors.red,
        ));
      }
    }
  }

  Future<void> _bulkGroup() async {
    if (selectedIds.isEmpty) return;
    try {
      final List groups = await api.getGroups();
      if (!mounted) return;
      final selectedGroupId = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('${selectedIds.length} मतदाताओं को ग्रुप में जोड़ें'),
          content: SizedBox(
            width: 360,
            child: ListView(
              shrinkWrap: true,
              children: [
                if (groups.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('कोई कस्टम ग्रुप नहीं बना है। नीचे नया ग्रुप बनाएं।'),
                  ),
                for (final g in groups)
                  ListTile(
                    leading: const Icon(Icons.label, color: Color(0xff1A73E8)),
                    title: Text('${g['name']}'),
                    subtitle: Text('${g['memberCount'] ?? 0} सदस्य'),
                    onTap: () => Navigator.pop(ctx, '${g['_id']}'),
                  ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.add_circle_outline, color: Colors.green),
                  title: const Text('+ नया ग्रुप बनाएं'),
                  onTap: () async {
                    Navigator.pop(ctx);
                    final ctrl = TextEditingController();
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (c) => AlertDialog(
                        title: const Text('नया ग्रुप बनाएं'),
                        content: TextField(
                          controller: ctrl,
                          autofocus: true,
                          decoration: const InputDecoration(
                            labelText: 'ग्रुप का नाम',
                            hintText: 'उदा. मुख्य समर्थक, वार्ड कार्यकर्ता',
                          ),
                        ),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('रद्द करें')),
                          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('बनाएं')),
                        ],
                      ),
                    );
                    if (ok == true && ctrl.text.trim().isNotEmpty) {
                      await api.createGroup(ctrl.text.trim());
                      if (mounted) _bulkGroup();
                    }
                  },
                ),
              ],
            ),
          ),
        ),
      );
      if (selectedGroupId == null || !mounted) return;
      final res = await api.post('/api/members/groups/bulk-assign', {
        'memberIds': selectedIds.toList(),
        'groupId': selectedGroupId,
        'action': 'add',
      });
      selectedIds.clear();
      refreshVoters();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(res['message'] ?? 'ग्रुप में सफलतापूर्वक जोड़ा गया।'),
          backgroundColor: Colors.green,
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('त्रुटि: $e'),
          backgroundColor: Colors.red,
        ));
      }
    }
  }

  Future<void> _bulkAnubhag() async {
    if (selectedIds.isEmpty) return;
    final anubhagCtrl = TextEditingController();
    final anubhagNoCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${selectedIds.length} मतदाताओं का अनुभाग अपडेट करें'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: anubhagCtrl,
              decoration: InputDecoration(
                labelText: 'नया अनुभाग नाम (Section Name)',
                hintText: 'उदा. मुख्य बस्ती / खारोल मोहल्ला',
                suffixIcon: IconButton(
                  icon: const Icon(Icons.list_alt_rounded),
                  tooltip: 'सुझावों में से चुनें',
                  onPressed: () async {
                    final opt = await pickFilterOption('sectionName', 'अनुभाग चुनें', {});
                    if (opt != null) anubhagCtrl.text = opt.label;
                  },
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: anubhagNoCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'अनुभाग क्रमांक (वैकल्पिक)',
                hintText: 'उदा. 1 या 2',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('रद्द करें')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('अपडेट करें')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    if (anubhagCtrl.text.trim().isEmpty && anubhagNoCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('कृपया अनुभाग नाम दर्ज करें।')));
      return;
    }
    try {
      final res = await api.post('/api/members/bulk-anubhag', {
        'memberIds': selectedIds.toList(),
        if (anubhagCtrl.text.trim().isNotEmpty) 'sectionName': anubhagCtrl.text.trim(),
        if (anubhagNoCtrl.text.trim().isNotEmpty) 'sectionNumber': anubhagNoCtrl.text.trim(),
      });
      selectedIds.clear();
      refreshVoters();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(res['message'] ?? 'अनुभाग सफलतापूर्वक अपडेट किया गया।'),
          backgroundColor: Colors.green,
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('त्रुटि: $e'),
          backgroundColor: Colors.red,
        ));
      }
    }
  }

  int _getGpTotalWards(String gpName) {
    const wardCounts = <String, int>{
      'आशाहोली': 9,
      'कलालखेड़ी': 7,
      'कोट': 9,
      'खाखरमाला': 7,
      'खेमाणा': 9,
      'गलवा': 7,
      'गल्यावड़ी': 7,
      'चारोट': 7,
      'झाड़ोल': 9,
      'थला': 9,
      'देवरिया': 7,
      'नाथड़ियास': 7,
      'नान्दशा जागीर': 11,
      'नारायणखेड़ा': 9,
      'नाहरी': 9,
      'पनोतिया': 7,
      'पालरा': 7,
      'पीथा का खेड़ा': 11,
      'बकाण': 7,
      'बागोलिया': 9,
      'बागड़': 9,
      'बोराणा': 11,
      'बोरियापुरा': 7,
      'भींटा': 11,
      'मासिंगपुरा': 7,
      'मोखुन्दा': 9,
      'रायपुर': 17,
      'सागरेव': 9,
      'सुरास': 7,
      'कोशिथल': 17,
      'कोशीथल': 17,
      'कोशिथल (सहाड़ा)': 17,
      'कोशीथल (सहाड़ा)': 17,
      'सहाड़ा': 17,
      'सहाडा': 17,
      'शहाड़ा': 17,
      'सहड़ा': 17,
      'सोनियाना': 17,
      'पोटला': 11,
      'भगवानपुरा': 11,
      'गंगापुर (ग्रामीण)': 11,
    };
    int count = wardCounts[gpName.trim()] ?? 9;
    final normalized = gpName.trim().toLowerCase();
    if (normalized.contains('कोशि') ||
        normalized.contains('कोशी') ||
        normalized.contains('kosh') ||
        normalized.contains('सहा') ||
        normalized.contains('शहा') ||
        normalized.contains('sahad') ||
        normalized.contains('shada')) {
      if (count < 17) count = 17;
    }
    final u = api.user;
    if (u != null && u['assignedWards'] is List) {
      for (final w in (u['assignedWards'] as List)) {
        final wInt = int.tryParse('$w') ?? 0;
        if (wInt > count) count = wInt;
      }
    }
    return count;
  }

  Map<String, int>? _currentScopeWardCounts;
  String _lastScopeKey = '';

  Future<void> _fetchScopeWards() async {
    final gp = gramPanchayat.text.trim();
    final vName = village.text.trim();
    if (gp.isEmpty && vName.isEmpty) {
      if (mounted && _currentScopeWardCounts != null) {
        setState(() => _currentScopeWardCounts = null);
      }
      return;
    }
    final key = '$gp::$vName';
    if (_lastScopeKey == key && _currentScopeWardCounts != null) return;
    _lastScopeKey = key;

    try {
      final res = await api.getQuery('/api/members/field-values', {
        'field': 'wardNumber',
        if (gp.isNotEmpty) 'gramPanchayat': gp,
        if (vName.isNotEmpty) 'village': vName,
        'limit': '100',
      });
      final items = res['items'] as List? ?? [];
      final Map<String, int> counts = {};
      for (final item in items) {
        if (item is Map) {
          final rawVal = '${item['value'] ?? item['label'] ?? ''}';
          final numVal = rawVal.replaceAll(RegExp(r'\D'), '').trim();
          final c = (item['count'] as num?)?.toInt() ?? 0;
          if (numVal.isNotEmpty && c > 0) {
            counts[numVal] = (counts[numVal] ?? 0) + c;
          }
        }
      }
      if (mounted) {
        setState(() {
          _currentScopeWardCounts = counts;
        });
      }
    } catch (_) {}
  }

  Widget _buildPanchayatWardSelectorStrip() {
    final gp = gramPanchayat.text.trim();
    final vName = village.text.trim();
    if (gp.isEmpty && vName.isEmpty) return const SizedBox.shrink();

    // Trigger fetch if scope changed
    if (_lastScopeKey != '$gp::$vName') {
      _fetchScopeWards();
    }

    final activeWard = municipalWardNumber.text.trim();
    final titleText = vName.isNotEmpty
        ? (gp.isNotEmpty ? 'गाँव: $vName ($gp) • वार्ड चुनें' : 'गाँव: $vName • वार्ड चुनें')
        : 'ग्राम पंचायत: $gp • वार्ड चुनें';

    final List<String> wardNumbersToShow;
    final Map<String, int> countsMap;

    if (_currentScopeWardCounts != null && _currentScopeWardCounts!.isNotEmpty) {
      countsMap = _currentScopeWardCounts!;
      wardNumbersToShow = countsMap.keys.toList()
        ..sort((a, b) => (int.tryParse(a) ?? 0).compareTo(int.tryParse(b) ?? 0));
    } else {
      countsMap = const {};
      final total = _getGpTotalWards(gp.isNotEmpty ? gp : vName);
      wardNumbersToShow = List.generate(total, (idx) => '${idx + 1}');
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xffbfdbfe)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0a1e40af),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.location_city_rounded, size: 16, color: Color(0xff2563eb)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  titleText,
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: Color(0xff1e40af)),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (activeWard.isNotEmpty)
                InkWell(
                  onTap: () {
                    setState(() {
                      municipalWardNumber.clear();
                      rollType = 'municipal';
                      currentPage = 1;
                      selectedIds.clear();
                      refreshVoters();
                    });
                  },
                  child: const Text(
                    'सभी वार्ड देखें',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Color(0xff2563eb)),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: const Text('सभी वार्ड'),
                    selected: activeWard.isEmpty,
                    onSelected: (selected) {
                      if (activeWard.isEmpty) return;
                      setState(() {
                        municipalWardNumber.clear();
                        rollType = 'municipal';
                        currentPage = 1;
                        selectedIds.clear();
                        refreshVoters();
                      });
                    },
                    selectedColor: const Color(0xff2563eb),
                    labelStyle: TextStyle(
                      color: activeWard.isEmpty ? Colors.white : const Color(0xff1e3a8a),
                      fontWeight: FontWeight.w800,
                      fontSize: 11.5,
                    ),
                    backgroundColor: const Color(0xffeff6ff),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
                ...wardNumbersToShow.map((wNum) {
                  final isSel = activeWard == wNum;
                  final count = countsMap[wNum] ?? 0;
                  final mukhyaGram = (gp.contains('भीट') || gp.contains('भींट') || vName.contains('सरेव') || vName.contains('भटे') || vName.contains('भींट') || vName.contains('जोराव') || vName.contains('रूपा')) ? const {
                    '1': 'भींटा - सेमलाट',
                    '2': 'भींटा',
                    '3': 'भींटा',
                    '4': 'सरेवडी',
                    '5': 'सरेवडी',
                    '6': 'सरेवडी का बाडीया',
                    '7': 'जोरावरपुरा',
                    '8': 'भटेवर',
                    '9': 'भटेवर',
                    '10': 'भटेवर',
                    '11': 'रूपा का खेडा',
                  }[wNum] : null;

                  final chipLabel = mukhyaGram != null
                      ? (count > 0 ? 'वार्ड $wNum: $mukhyaGram ($count)' : 'वार्ड $wNum: $mukhyaGram')
                      : (count > 0 ? 'वार्ड $wNum ($count)' : 'वार्ड $wNum');

                  return Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(chipLabel),
                      selected: isSel,
                      onSelected: (selected) {
                        setState(() {
                          municipalWardNumber.text = isSel ? '' : wNum;
                          rollType = isSel ? _defaultRollType : 'municipal';
                          currentPage = 1;
                          selectedIds.clear();
                          refreshVoters();
                        });
                      },
                      selectedColor: const Color(0xff2563eb),
                      labelStyle: TextStyle(
                        color: isSel ? Colors.white : const Color(0xff1e3a8a),
                        fontWeight: FontWeight.w800,
                        fontSize: 11.5,
                      ),
                      backgroundColor: const Color(0xffeff6ff),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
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

  Widget _buildSyncAndOfflineBanner(bool isOffline) {
    if (_pendingDraftsCount > 0) {
      return Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xfffffbeb),
          border: Border.all(color: const Color(0xfffde68a)),
          borderRadius: BorderRadius.circular(12),
          boxShadow: [
            BoxShadow(
              color: const Color(0xffd97706).withOpacity(0.08),
              blurRadius: 4,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Row(
          children: [
            const Icon(Icons.cloud_upload_outlined,
                color: Color(0xffd97706), size: 24),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$_pendingDraftsCount बदलाव ऑफलाइन सुरक्षित ⏳',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                      color: Color(0xff92400e),
                    ),
                  ),
                  const SizedBox(height: 2),
                  const Text(
                    'इंटरनेट चालू होते ही लाइव सर्वर पर अपने आप सिंक हो जाएंगे।',
                    style: TextStyle(fontSize: 11, color: Color(0xffb45309)),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            FilledButton.tonal(
              onPressed: () => _triggerAutoSync(notifyIfNone: true),
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xfffef3c7),
                foregroundColor: const Color(0xff92400e),
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('सिंक करें 🔄',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
            ),
          ],
        ),
      );
    }
    if (isOffline) {
      return Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xfff1f5f9),
          border: Border.all(color: const Color(0xffcbd5e1)),
          borderRadius: BorderRadius.circular(10),
        ),
        child: const Row(
          children: [
            Icon(Icons.wifi_off_rounded, color: Color(0xff64748b), size: 18),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'ऑफलाइन मोड सक्रिय: डिवाइस में सुरक्षित मतदाता सूची दिखाई जा रही है।',
                style: TextStyle(
                    fontSize: 12,
                    color: Color(0xff334155),
                    fontWeight: FontWeight.w500),
              ),
            ),
          ],
        ),
      );
    }
    return const SizedBox.shrink();
  }

  Widget buildPhoneBookMobile(BuildContext context) => RefreshIndicator(
        onRefresh: () async {
          await _triggerAutoSync();
          setState(refreshVoters);
          await votersFuture;
        },
        child: ListView(
          controller: _scrollController,
          key: const PageStorageKey('voter_phonebook_list'),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
          children: [
            TapRegion(
              groupId: 'search_filter_section',
              onTapOutside: (_) {
                if (searchFocus.hasFocus) {
                  searchFocus.unfocus();
                }
                if (searchOptionsVisible) {
                  setState(() => searchOptionsVisible = false);
                }
              },
              child: _EasyVoterSearchCard(
                controller: search,
                focusNode: searchFocus,
                listening: listening,
                selectedMode: queryMode,
                selectedModeLabel: queryModeLabel,
                showOptions: searchOptionsVisible,
                onChanged: searchChanged,
                onSubmitted: (_) => filtersChanged(),
                onClear: () {
                  search.clear();
                  filtersChanged();
                },
                onMic: toggleVoiceSearch,
                onQuickPick: useQuickSearch,
                mobileFilter: mobileFilter,
                onMobilePick: (val) => setState(() {
                  mobileFilter = val;
                  currentPage = 1;
                  selectedIds.clear();
                  refreshVoters();
                }),
                expandedFilters: _RollFilterStrip(
                  rollType: rollType,
                  matchStatus: matchStatus,
                  wardController: municipalWardNumber,
                  allowedRollType: _defaultRollType,
                  onChanged: (roll, match) => setState(() {
                    rollType = roll;
                    matchStatus = match;
                    currentPage = 1;
                    refreshVoters();
                  }),
                  onWardSubmitted: (_) => filtersChanged(),
                ),
              ),
            ),
            const SizedBox(height: 12),
            _PhoneCombinedFilterStrip(
              contactType: contactTypeFilter,
              showPersonal: api.user?['role'] != 'booth',
              partyPreference: partyPreferenceFilter,
              reviewSelected: verificationStatus == 'needs_review',
              incompleteSelected: profileCompletionStatus == 'pending',
              mobileFilter: mobileFilter,
              onMobileFilter: (val) => setState(() {
                mobileFilter = val;
                currentPage = 1;
                selectedIds.clear();
                refreshVoters();
              }),
              onAll: () => setState(() {
                contactTypeFilter = '';
                rollType = _defaultRollType;
                matchStatus = '';
                support = '';
                partyPreferenceFilter = '';
                verificationStatus = '';
                profileCompletionStatus = '';
                favoriteOnly = false;
                mobileFilter = '';
                currentPage = 1;
                refreshVoters();
              }),
              onAllDoubleTap: () => _setContactTypeFilter('personal'),
              onParty: (value) => setState(() {
                partyPreferenceFilter =
                    partyPreferenceFilter == value ? '' : value;
                verificationStatus = '';
                profileCompletionStatus = '';
                favoriteOnly = false;
                currentPage = 1;
                refreshVoters();
              }),
              onReview: () => setState(() {
                support = '';
                partyPreferenceFilter = '';
                profileCompletionStatus = '';
                verificationStatus =
                    verificationStatus == 'needs_review' ? '' : 'needs_review';
                currentPage = 1;
                refreshVoters();
              }),
              onIncomplete: () => setState(() {
                support = '';
                partyPreferenceFilter = '';
                verificationStatus = '';
                profileCompletionStatus =
                    profileCompletionStatus == 'pending' ? '' : 'pending';
                currentPage = 1;
                refreshVoters();
              }),
            ),
            const SizedBox(height: 10),
            if (_duplicateEpicVoters > 0) ...[
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => setState(() {
                  duplicateFilter = duplicateFilter == 'epic' ? '' : 'epic';
                  currentPage = 1;
                  selectedIds.clear();
                  refreshVoters();
                }),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  decoration: BoxDecoration(
                    color: duplicateFilter == 'epic'
                        ? const Color(0xffB91C1C)
                        : const Color(0xffFEF2F2),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: duplicateFilter == 'epic'
                          ? const Color(0xff991B1B)
                          : const Color(0xffFECACA),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        size: 20,
                        color: duplicateFilter == 'epic'
                            ? Colors.white
                            : const Color(0xffDC2626),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          duplicateFilter == 'epic'
                              ? 'समान EPIC वाले $_duplicateEpicVoters मतदाता दिख रहे हैं (हटाने हेतु टैप करें)'
                              : '$_duplicateEpicVoters मतदाताओं का EPIC नंबर समान है — सुधारने के लिए टैप करें',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                            color: duplicateFilter == 'epic'
                                ? Colors.white
                                : const Color(0xff991B1B),
                          ),
                        ),
                      ),
                      Icon(
                        duplicateFilter == 'epic'
                            ? Icons.close_rounded
                            : Icons.arrow_forward_ios_rounded,
                        size: 15,
                        color: duplicateFilter == 'epic'
                            ? Colors.white
                            : const Color(0xffDC2626),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
            ],
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _DatabaseFilterPicker(
                    label: 'जाति फ़िल्टर',
                    icon: Icons.diversity_3_rounded,
                    value: _filterValue('caste', caste),
                    onTap: () => openSmartFilter('caste', 'जाति'),
                    onClear: _clearCasteFilter,
                  ),
                  if (_filterValue('caste', caste).trim().isNotEmpty) ...[
                    const SizedBox(width: 8),
                    _DatabaseFilterPicker(
                      label: 'उपजाति फ़िल्टर',
                      icon: Icons.account_tree_outlined,
                      value: _filterValue('subCaste', subCaste),
                      onTap: () => openSmartFilter(
                        'subCaste',
                        '${_filterValue('caste', caste)} - उपजाति',
                      ),
                      onClear: () => _clearSmartOrText('subCaste', subCaste),
                    ),
                  ],
                  const SizedBox(width: 8),
                  _DatabaseFilterPicker(
                    label: 'गाँव / भाग',
                    icon: Icons.holiday_village_outlined,
                    value: partVillageValue,
                    onTap: () => openSmartFilter('partVillage', 'गाँव / भाग'),
                    onClear: _clearPartVillageFilter,
                  ),
                  const SizedBox(width: 8),
                  _DatabaseFilterPicker(
                    label: 'अनुभाग',
                    icon: Icons.alt_route_rounded,
                    value: _filterValue('sectionName', sectionName),
                    onTap: () => openSmartFilter('sectionName', 'अनुभाग'),
                    onClear: () => _clearSmartOrText('sectionName', sectionName),
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    avatar: const Icon(Icons.format_list_numbered_rounded, size: 16),
                    label: Text(_duplicateSerialVoters > 0
                        ? 'समान क्रमांक ($_duplicateSerialVoters)'
                        : 'समान क्रमांक'),
                    selected: duplicateFilter == 'serial',
                    selectedColor: const Color(0xffFEE2E2),
                    onSelected: (_) => setState(() {
                      duplicateFilter = duplicateFilter == 'serial' ? '' : 'serial';
                      currentPage = 1;
                      selectedIds.clear();
                      refreshVoters();
                    }),
                  ),
                  const SizedBox(width: 6),
                  ChoiceChip(
                    avatar: const Icon(Icons.copy_all_rounded, size: 16),
                    label: Text(_duplicateEpicVoters > 0
                        ? 'समान EPIC ($_duplicateEpicVoters)'
                        : 'समान EPIC'),
                    selected: duplicateFilter == 'epic',
                    selectedColor: const Color(0xffFEE2E2),
                    onSelected: (_) => setState(() {
                      duplicateFilter = duplicateFilter == 'epic' ? '' : 'epic';
                      currentPage = 1;
                      selectedIds.clear();
                      refreshVoters();
                    }),
                  ),
                  const SizedBox(width: 6),
                  ChoiceChip(
                    avatar: const Icon(Icons.phone_in_talk_rounded, size: 16),
                    label: Text(_duplicateMobileVoters > 0
                        ? 'समान मोबाइल ($_duplicateMobileVoters)'
                        : 'समान मोबाइल'),
                    selected: duplicateFilter == 'mobile',
                    selectedColor: const Color(0xffFEF3C7),
                    onSelected: (_) => setState(() {
                      duplicateFilter = duplicateFilter == 'mobile' ? '' : 'mobile';
                      currentPage = 1;
                      selectedIds.clear();
                      refreshVoters();
                    }),
                  ),
                  const SizedBox(width: 6),
                  ChoiceChip(
                    avatar: const Icon(Icons.person_add_alt_1_rounded, size: 16),
                    label: const Text('परिवर्धन सूची'),
                    selected: supplementTypeFilter == 'addition',
                    selectedColor: const Color(0xffDCFCE7),
                    onSelected: (_) => setState(() {
                      if (supplementTypeFilter == 'addition') {
                        supplementTypeFilter = '';
                        isDeletedFilter = '';
                      } else {
                        supplementTypeFilter = 'addition';
                        isDeletedFilter = 'false';
                      }
                      currentPage = 1;
                      selectedIds.clear();
                      refreshVoters();
                    }),
                  ),
                  const SizedBox(width: 6),
                  ChoiceChip(
                    avatar: const Icon(Icons.person_remove_alt_1_rounded, size: 16),
                    label: const Text('विलोपन सूची'),
                    selected: isDeletedFilter == 'true',
                    selectedColor: const Color(0xffFEE2E2),
                    onSelected: (_) => setState(() {
                      if (isDeletedFilter == 'true') {
                        isDeletedFilter = '';
                        supplementTypeFilter = '';
                      } else {
                        isDeletedFilter = 'true';
                        supplementTypeFilter = '';
                      }
                      currentPage = 1;
                      selectedIds.clear();
                      refreshVoters();
                    }),
                  ),
                  const SizedBox(width: 6),
                  ChoiceChip(
                    avatar: const Icon(Icons.people_outline_rounded, size: 16),
                    label: const Text('समान नाम'),
                    selected: duplicateFilter == 'name',
                    selectedColor: const Color(0xffDBEAFE),
                    onSelected: (_) => setState(() {
                      duplicateFilter = duplicateFilter == 'name' ? '' : 'name';
                      currentPage = 1;
                      selectedIds.clear();
                      refreshVoters();
                    }),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: Text(
                  api.user?['role'] == 'booth' ? 'मतदाता' : 'संपर्क',
                  style: const TextStyle(
                    color: navy,
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'जाति फ़िल्टर (Caste)',
                onPressed: () => openSmartFilter('caste', 'जाति'),
                icon: Icon(
                  Icons.diversity_3_rounded,
                  color: _filterValue('caste', caste).isNotEmpty ? const Color(0xff7c3aed) : Theme.of(context).colorScheme.primary,
                ),
              ),
              if (api.user?['role'] == 'admin')
                IconButton(
                  tooltip: 'बल्क अनुभाग सुधार',
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const BulkAnubhagEditorPage(),
                    ),
                  ).then((_) => setState(refreshVoters)),
                  icon: Icon(
                    Icons.edit_note_rounded,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              if (api.user?['role'] == 'admin')
                IconButton(
                  tooltip: '2nd Pass OCR Re-check',
                  onPressed: recheckOcr,
                  icon: Icon(Icons.document_scanner_outlined, color: Theme.of(context).colorScheme.primary),
                ),
              GestureDetector(
                onLongPress: _showStarFilterSheet,
                  child: IconButton(
                    tooltip: favoriteRatingFilter > 0
                        ? '$favoriteRatingFilter★ पसंदीदा'
                        : (favoriteOnly ? 'सभी पसंदीदा' : 'Favorites (लंबा दबाएं: 1-3★)'),
                    onPressed: () => setState(() {
                      if (favoriteRatingFilter > 0) {
                        favoriteRatingFilter = 0;
                        favoriteOnly = false;
                      } else {
                        favoriteOnly = !favoriteOnly;
                      }
                      currentPage = 1;
                      refreshVoters();
                    }),
                    icon: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          (favoriteOnly || favoriteRatingFilter > 0)
                              ? Icons.star_rounded
                              : Icons.star_border_rounded,
                          color: (favoriteOnly || favoriteRatingFilter > 0) ? orange : muted,
                        ),
                        if (favoriteRatingFilter > 0)
                          Text(
                            '$favoriteRatingFilter',
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: orange,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              IconButton(
                tooltip: selectedGroupId.isNotEmpty ? 'ग्रुप: $selectedGroupName' : 'कस्टम ग्रुप्स (Groups)',
                onPressed: _showGroupFilterSheet,
                icon: Icon(
                  selectedGroupId.isNotEmpty ? Icons.label : Icons.label_outline,
                  color: selectedGroupId.isNotEmpty ? const Color(0xff1A73E8) : muted,
                ),
              ),
              IconButton(
                tooltip: 'फ़िल्टर',
                onPressed: openPhoneFilters,
                icon: const Icon(Icons.tune_rounded, color: navy),
              ),
              IconButton(
                tooltip: 'एक्सेल शीट व्यू (तेज़ एडिट)',
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        VoterSpreadsheetPage(initialFilters: filterQuery),
                  ),
                ),
                icon: const Icon(Icons.table_chart_rounded, color: blue),
              ),
              IconButton(
                tooltip: 'नाम क्रम',
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  backgroundColor: Colors.white,
                  builder: (_) => SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: _AlphabetFilterBar(
                        selected: nameLetter,
                        onChanged: (letter) {
                          Navigator.pop(context);
                          setState(() {
                            nameLetter = letter;
                            currentPage = 1;
                            refreshVoters();
                          });
                        },
                      ),
                    ),
                  ),
                ),
                icon: const Icon(Icons.sort_by_alpha_rounded, color: navy),
              ),
              IconButton(
                tooltip: 'एक्सेल फ़ाइल डाउनलोड करें (Export Excel)',
                onPressed: openExcelExport,
                icon: const Icon(Icons.table_view_rounded, color: Color(0xff16a34a)),
              ),
            ]),
            _ActiveFilterChips(
              items: activeFilterChips,
              onClearAll: clearFilters,
              compact: true,
            ),
            _buildPanchayatWardSelectorStrip(),
            if (api.user?['role'] == 'booth')
              _DatabaseFilterPicker(
                label: 'अपने गाँव का अनुभाग',
                icon: Icons.segment_rounded,
                value: _filterValue('section', sectionName),
                onTap: () => openSmartFilter('section', 'अपने गाँव का अनुभाग'),
                onClear: _clearSectionFilter,
              ),
            _RecentFilterStrip(
              items: recentFilters,
              onTap: _applyRecentFilter,
            ),
            const SizedBox(height: 8),
            FutureBuilder<VoterPageResult>(
              future: votersFuture,
              builder: (context, snapshot) {
                if (snapshot.hasData) {
                  _lastVoterPageResult = snapshot.data;
                }
                final result = snapshot.data ?? _lastVoterPageResult;
                final isReloading = snapshot.connectionState != ConnectionState.done;
                if (result == null && isReloading) {
                  return const Padding(
                      padding: EdgeInsets.all(36),
                      child: Center(child: CircularProgressIndicator()));
                }
                if (result == null && snapshot.hasError) {
                  return _PhoneMessage(
                    icon: Icons.cloud_off_rounded,
                    title: 'डेटा लोड नहीं हुआ',
                    subtitle: '${snapshot.error}',
                    onRetry: () => setState(refreshVoters),
                  );
                }
                if (result == null) {
                  return const SizedBox.shrink();
                }
                if (result.items.isEmpty && !isReloading) {
                  final hasWard = municipalWardNumber.text.trim().isNotEmpty;
                  final wVal = municipalWardNumber.text.trim();
                  final gpVal = gramPanchayat.text.trim();
                  return Column(
                    children: [
                      _buildSyncAndOfflineBanner(result.offline),
                      _PhoneMessage(
                        icon: result.offline
                            ? Icons.wifi_off_rounded
                            : Icons.person_search_rounded,
                        title: result.offline
                            ? 'ऑफलाइन मोड: कोई सुरक्षित मतदाता नहीं मिला'
                            : 'कोई मतदाता नहीं मिला',
                        subtitle: result.offline
                            ? 'इस फ़िल्टर या खोज का डेटा फोन में पहले सेव नहीं था। इंटरनेट आने पर सूची स्वतः लोड हो जाएगी।'
                            : (hasWard
                                ? 'वार्ड $wVal में कोई मतदाता नहीं मिला। ${gpVal.isNotEmpty ? '$gpVal के सभी मतदाता देखने के लिए फ़िल्टर हटाएं।' : 'कृपया फ़िल्टर हटाकर खोजें।'}'
                                : 'नाम की spelling बदलें या फ़िल्टर हटाकर खोजें।'),
                        onRetry: clearFilters,
                      ),
                    ],
                  );
                }
                return Column(
                  children: [
                    _buildSyncAndOfflineBanner(result.offline),
                    if (isReloading)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 6),
                        child: LinearProgressIndicator(minHeight: 2.5),
                      ),
                    _PhoneContactList(
                      result: result,
                      selectedIds: selectedIds,
                      onSelectionChanged: (id, selected) => setState(() {
                        if (selected) {
                          selectedIds.add(id);
                        } else {
                          selectedIds.remove(id);
                        }
                      }),
                      onSelectPage: (ids, selected) => setState(() {
                        if (selected) {
                          selectedIds.addAll(ids);
                        } else {
                          selectedIds.removeAll(ids);
                        }
                      }),
                      onDeleteSelected: deleteSelectedContacts,
                      onBulkParty: _bulkParty,
                      onBulkGroup: _bulkGroup,
                      onBulkAnubhag: _bulkAnubhag,
                      onClearSelection: () => setState(selectedIds.clear),
                      onChanged: _refreshInPlace,
                      onPageChanged: (page) => setState(() {
                        currentPage = page;
                        selectedIds.clear();
                        refreshVoters();
                      }),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      );

  Future<void> _bulkHouse() async {
    if (selectedIds.isEmpty) return;
    final houseCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('मकान नंबर बदलें (${selectedIds.length} मतदाता)'),
        content: TextField(
          controller: houseCtrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'नया मकान नंबर',
            hintText: 'जैसे: 125 या 542 ख',
            prefixIcon: Icon(Icons.home_outlined),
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
    final newHouse = houseCtrl.text.trim();
    houseCtrl.dispose();
    if (confirmed != true || newHouse.isEmpty) return;
    try {
      await api.post('/api/members/bulk-house', {
        'memberIds': selectedIds.toList(),
        'houseNumber': newHouse,
      });
      if (!mounted) return;
      setState(() => selectedIds.clear());
      api.notifyDataChanged();
      _refreshInPlace();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('मकान नंबर "$newHouse" अपडेट हो गया')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  Future<void> _bulkCaste() async {
    if (selectedIds.isEmpty) return;
    String selectedCaste = '';
    String selectedSubCaste = '';
    String selectedGotra = '';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text('जाति / उपजाति बदलें (${selectedIds.length} मतदाता)'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('जाति (Caste)'),
                subtitle: Text(
                  selectedCaste.isEmpty ? 'टैप करके चुनें या नई जोड़ें' : selectedCaste,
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
                      ? 'टैप करके चुनें या नई जोड़ें'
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
                  selectedGotra.isEmpty ? 'टैप करके चुनें या नया जोड़ें' : selectedGotra,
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
                  if (v != null) setDlgState(() => selectedGotra = v);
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
        'memberIds': selectedIds.toList(),
        if (selectedCaste.isNotEmpty) 'caste': selectedCaste,
        if (selectedSubCaste.isNotEmpty) 'subCaste': selectedSubCaste,
        if (selectedGotra.isNotEmpty) 'gotra': selectedGotra,
      });
      await OfflineVoterCache.clear();
      if (!mounted) return;
      setState(() => selectedIds.clear());
      api.notifyDataChanged();
      _refreshInPlace();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('चयनित मतदाताओं की जाति अपडेट हो गई')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  Widget? _buildStickySelectionBar() {
    if (selectedIds.isEmpty) return null;
    return Material(
      elevation: 12,
      color: const Color(0xff0f172a),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xff2563eb),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    '${selectedIds.length} चयनित',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: _bulkHouse,
                  icon: const Icon(Icons.home_work_outlined, size: 16),
                  label: const Text('मकान नं.'),
                ),
                const SizedBox(width: 6),
                FilledButton.tonalIcon(
                  onPressed: _bulkCaste,
                  icon: const Icon(Icons.diversity_3_rounded, size: 16),
                  label: const Text('जाति'),
                ),
                const SizedBox(width: 6),
                FilledButton.tonalIcon(
                  onPressed: _bulkAnubhag,
                  icon: const Icon(Icons.map_outlined, size: 16),
                  label: const Text('अनुभाग'),
                ),
                const SizedBox(width: 6),
                FilledButton.tonalIcon(
                  onPressed: _bulkParty,
                  icon: const Icon(Icons.flag_outlined, size: 16),
                  label: const Text('पार्टी'),
                ),
                const SizedBox(width: 6),
                FilledButton.tonalIcon(
                  onPressed: _bulkGroup,
                  icon: const Icon(Icons.group_add_outlined, size: 16),
                  label: const Text('ग्रुप'),
                ),
                const SizedBox(width: 6),
                FilledButton.tonalIcon(
                  onPressed: deleteSelectedContacts,
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xff991b1b),
                    foregroundColor: Colors.white,
                  ),
                  icon: const Icon(Icons.delete_outline_rounded, size: 16),
                  label: const Text('हटाएं'),
                ),
                const SizedBox(width: 6),
                TextButton.icon(
                  onPressed: () => setState(() => selectedIds.clear()),
                  style: TextButton.styleFrom(foregroundColor: Colors.white70),
                  icon: const Icon(Icons.close_rounded, size: 16),
                  label: const Text('Clear'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final body = Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1280),
        child: buildPhoneBookMobile(context),
      ),
    );

    final canPop = Navigator.of(context).canPop();
    if (canPop) {
      final titleParts = <String>[];
      if (samitiWardFilter != null && samitiWardFilter!.isNotEmpty) {
        titleParts.add('${samitiFilter ?? ""} $samitiWardFilter'.trim());
      }
      if (gramPanchayat.text.isNotEmpty) titleParts.add('पंचायत: ${gramPanchayat.text}');
      if (municipalWardNumber.text.isNotEmpty) titleParts.add('वार्ड: ${municipalWardNumber.text}');
      if (village.text.isNotEmpty) titleParts.add('गाँव: ${village.text}');
      if (boothNumber.text.isNotEmpty) titleParts.add('भाग: ${boothNumber.text}');
      final pageTitle = titleParts.isNotEmpty ? titleParts.join(' · ') : 'मतदाता सूची';

      return Scaffold(
        backgroundColor: const Color(0xfff7f8fb),
        appBar: AppBar(
          title: Text(pageTitle, style: const TextStyle(color: navy, fontWeight: FontWeight.w900, fontSize: 16)),
          backgroundColor: Colors.white,
          foregroundColor: navy,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ),
        body: body,
        bottomNavigationBar: _buildStickySelectionBar(),
      );
    }

    return Scaffold(
      backgroundColor: const Color(0xfff7f8fb),
      body: body,
      bottomNavigationBar: _buildStickySelectionBar(),
    );
  }

  Future<void> _bulkMarkVoted() async {
    if (selectedIds.isEmpty) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('वोट मार्क करें'),
        content: Text('क्या आप चयनित ${selectedIds.length} मतदाताओं को "वोट दिया" मार्क करना चाहते हैं?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('रद्द करें')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('हाँ, मार्क करें')),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      await api.post('/api/members/bulk-vote-status', {
        'memberIds': selectedIds.toList(),
        'status': 'voted',
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${selectedIds.length} मतदाताओं को "वोट दिया" मार्क कर दिया गया।')),
        );
        setState(() {
          selectedIds.clear();
          refreshVoters();
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error: $e')),
        );
      }
    }
  }

  Future<void> _bulkPartyDialog() async {
    if (selectedIds.isEmpty) return;
    String selectedParty = 'congress';
    final confirmed = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDState) => AlertDialog(
          title: const Text('पार्टी प्राथमिकता बदलें'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('चयनित ${selectedIds.length} मतदाताओं की पार्टी चुनें:'),
              const SizedBox(height: 12),
              RadioListTile<String>(
                title: const Text('✋ Congress (कांग्रेस)'),
                value: 'congress',
                groupValue: selectedParty,
                onChanged: (v) => setDState(() => selectedParty = v!),
              ),
              RadioListTile<String>(
                title: const Text('🪷 BJP (भाजपा)'),
                value: 'bjp',
                groupValue: selectedParty,
                onChanged: (v) => setDState(() => selectedParty = v!),
              ),
              RadioListTile<String>(
                title: const Text('⚪ अन्य / निर्दलीय'),
                value: 'other',
                groupValue: selectedParty,
                onChanged: (v) => setDState(() => selectedParty = v!),
              ),
              RadioListTile<String>(
                title: const Text('❓ अनिर्णीत (Undecided)'),
                value: 'undecided',
                groupValue: selectedParty,
                onChanged: (v) => setDState(() => selectedParty = v!),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('रद्द करें')),
            FilledButton(onPressed: () => Navigator.pop(ctx, selectedParty), child: const Text('अपडेट करें')),
          ],
        ),
      ),
    );
    if (confirmed == null) return;
    try {
      await api.post('/api/members/bulk-party', {
        'memberIds': selectedIds.toList(),
        'partyPreference': confirmed,
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${selectedIds.length} मतदाताओं की पार्टी अपडेट कर दी गई।')),
        );
        setState(() {
          selectedIds.clear();
          refreshVoters();
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
      }
    }
  }

  Future<void> _bulkAnubhagDialog() async {
    if (selectedIds.isEmpty) return;
    final controller = TextEditingController();
    final confirmed = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('अनुभाग नाम अपडेट करें'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('चयनित ${selectedIds.length} मतदाताओं के लिए नया अनुभाग नाम लिखें:'),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              decoration: const InputDecoration(
                hintText: 'अनुभाग नाम (जैसे: मोहल्ला/ढाणी)',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('रद्द करें')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('अपडेट करें')),
        ],
      ),
    );
    if (confirmed == null || confirmed.isEmpty) return;
    try {
      await api.post('/api/members/bulk-anubhag', {
        'memberIds': selectedIds.toList(),
        'sectionName': confirmed,
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${selectedIds.length} मतदाताओं का अनुभाग अपडेट हो गया।')),
        );
        setState(() {
          selectedIds.clear();
          refreshVoters();
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
      }
    }
  }
}

class _ActiveFilterData {
  const _ActiveFilterData({
    required this.label,
    required this.value,
    required this.onClear,
  });

  final String label;
  final String value;
  final VoidCallback onClear;
}

class _RecentFilter {
  const _RecentFilter({
    required this.field,
    required this.title,
    required this.label,
    required this.filters,
  });

  final String field;
  final String title;
  final String label;
  final Map<String, String> filters;
}

class _RollFilterStrip extends StatelessWidget {
  const _RollFilterStrip({
    required this.rollType,
    required this.matchStatus,
    required this.wardController,
    required this.onChanged,
    required this.onWardSubmitted,
    this.allowedRollType = 'all',
  });
  final String rollType;
  final String matchStatus;
  final TextEditingController wardController;
  final void Function(String rollType, String matchStatus) onChanged;
  final ValueChanged<String> onWardSubmitted;
  final String allowedRollType;

  @override
  Widget build(BuildContext context) {
    final showAll = allowedRollType == 'all';
    final showMunicipal = allowedRollType == 'all' || allowedRollType == 'municipal';
    final showAssembly = allowedRollType == 'all' || allowedRollType == 'assembly';

    return Container(
      padding: const EdgeInsets.fromLTRB(10, 9, 10, 10),
      decoration: BoxDecoration(
          color: const Color(0xfff7f9ff),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xffdbe5f6))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.filter_alt_outlined, color: blue, size: 17),
          const SizedBox(width: 6),
          Text(
            allowedRollType == 'municipal'
                ? '🏛️ वार्ड सूची फ़िल्टर'
                : allowedRollType == 'assembly'
                    ? '🗳️ विधानसभा सूची फ़िल्टर'
                    : 'सूची फ़िल्टर',
            style: const TextStyle(color: navy, fontWeight: FontWeight.w900),
          ),
        ]),
        const SizedBox(height: 8),
        SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              if (showAll) ...[
                ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('सभी'),
                    selected: (rollType == 'all' || rollType.isEmpty) && matchStatus.isEmpty,
                    onSelected: (_) => onChanged('all', '')),
                const SizedBox(width: 6),
              ],
              if (showMunicipal) ...[
                ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('कुल वार्ड सूची'),
                    selected: (rollType == 'municipal' || rollType == 'ward' || (allowedRollType == 'municipal' && (rollType == 'all' || rollType.isEmpty))) && matchStatus.isEmpty,
                    onSelected: (_) => onChanged('municipal', '')),
                const SizedBox(width: 6),
              ],
              if (showAssembly && !showMunicipal) ...[
                ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('कुल विधानसभा सूची'),
                    selected: (rollType == 'assembly' || (allowedRollType == 'assembly' && (rollType == 'all' || rollType.isEmpty))) && matchStatus.isEmpty,
                    onSelected: (_) => onChanged('assembly', '')),
                const SizedBox(width: 6),
              ],
              ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  label: const Text('दोनों में (Matched)'),
                  selected: matchStatus == 'both',
                  onSelected: (_) => onChanged(allowedRollType == 'municipal' ? 'municipal' : (allowedRollType == 'assembly' ? 'assembly' : 'all'), 'both')),
              const SizedBox(width: 6),
              if (showMunicipal) ...[
                ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('केवल वार्ड (नए)'),
                    selected: matchStatus == 'municipal_only' || matchStatus == 'ward_only',
                    onSelected: (_) => onChanged(allowedRollType == 'municipal' ? 'municipal' : 'all', 'municipal_only')),
                const SizedBox(width: 6),
              ],
              if (showAssembly) ...[
                ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('केवल विधानसभा'),
                    selected: matchStatus == 'assembly_only',
                    onSelected: (_) => onChanged(allowedRollType == 'assembly' ? 'assembly' : 'all', 'assembly_only')),
                const SizedBox(width: 6),
              ],
              if (showMunicipal) ...[
                const SizedBox(width: 2),
                SizedBox(
                    width: 102,
                    child: TextField(
                        controller: wardController,
                        keyboardType: TextInputType.number,
                        textInputAction: TextInputAction.search,
                        onSubmitted: onWardSubmitted,
                        decoration: const InputDecoration(
                            isDense: true,
                            hintText: 'Ward नं.',
                            prefixIcon:
                                Icon(Icons.grid_view_rounded, size: 17)))),
              ],
            ])),
      ]),
    );
  }
}

class _ContactTypeFilterChips extends StatelessWidget {
  const _ContactTypeFilterChips({
    required this.selected,
    required this.onChanged,
  });

  final String selected;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    Widget chip({
      required String value,
      required String label,
      required IconData icon,
    }) {
      final isSelected = selected == value;
      return ChoiceChip(
        selected: isSelected,
        onSelected: (_) => onChanged(value),
        avatar: Icon(
          icon,
          size: 18,
          color: isSelected ? Colors.white : blue,
        ),
        label: Text(label),
        labelStyle: TextStyle(
          color: isSelected ? Colors.white : navy,
          fontWeight: FontWeight.w800,
        ),
        selectedColor: blue,
        backgroundColor: Colors.white,
        side: BorderSide(color: isSelected ? blue : border),
        showCheckmark: false,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        chip(value: '', label: 'All', icon: Icons.people_alt_rounded),
        const SizedBox(width: 8),
        chip(
          value: 'personal',
          label: 'Personal',
          icon: Icons.person_pin_circle_rounded,
        ),
      ]),
    );
  }
}

class _ActiveFilterChips extends StatelessWidget {
  const _ActiveFilterChips({
    required this.items,
    required this.onClearAll,
    this.compact = false,
  });

  final List<_ActiveFilterData> items;
  final VoidCallback onClearAll;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(top: compact ? 8 : 10, bottom: compact ? 2 : 0),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xfff8fbff),
          borderRadius: BorderRadius.circular(compact ? 18 : 20),
          border: Border.all(color: border),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.filter_alt_rounded, color: blue, size: 18),
            const SizedBox(width: 7),
            Text('${items.length} active filters',
                style: const TextStyle(
                    color: navy, fontWeight: FontWeight.w900, fontSize: 13)),
            const Spacer(),
            TextButton(
              onPressed: onClearAll,
              child: const Text('Reset all'),
            ),
          ]),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: items
                .map((item) => InputChip(
                      avatar: const Icon(Icons.check_circle_rounded,
                          color: green, size: 17),
                      label: Text('${item.label}: ${item.value}'),
                      onDeleted: item.onClear,
                      labelStyle: const TextStyle(
                          color: navy, fontWeight: FontWeight.w800),
                      backgroundColor: Colors.white,
                      side: const BorderSide(color: border),
                    ))
                .toList(),
          ),
        ]),
      ),
    );
  }
}

// ignore: unused_element
class _LocationFilterCard extends StatelessWidget {
  const _LocationFilterCard({
    required this.assembly,
    required this.partVillage,
    required this.section,
    required this.onPickAssembly,
    required this.onPickPartVillage,
    required this.onPickSection,
    required this.onClear,
  }) : compact = false;

  final String assembly;
  final String partVillage;
  final String section;
  final VoidCallback onPickAssembly;
  final VoidCallback onPickPartVillage;
  final VoidCallback onPickSection;
  final VoidCallback onClear;
  final bool compact;

  bool get hasAny =>
      assembly.trim().isNotEmpty ||
      partVillage.trim().isNotEmpty ||
      section.trim().isNotEmpty;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.only(top: compact ? 8 : 10),
        child: Container(
          width: double.infinity,
          padding: EdgeInsets.all(compact ? 12 : 14),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(compact ? 18 : 22),
            border: Border.all(
                color: hasAny ? blue.withValues(alpha: .28) : border),
            boxShadow: const [
              BoxShadow(
                color: Color(0x0c071b4b),
                blurRadius: 18,
                offset: Offset(0, 8),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: softBlue,
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: const Icon(Icons.map_rounded, color: blue, size: 20),
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'भाग / गाँव → अनुभाग / मोहल्ला',
                        style: TextStyle(
                          color: navy,
                          fontSize: 15,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'पहले भाग / गाँव चुनें, फिर उससे संबंधित अनुभाग चुनें',
                        style: TextStyle(color: muted, fontSize: 11),
                      ),
                    ],
                  ),
                ),
                if (hasAny)
                  IconButton(
                    tooltip: 'Location filter हटाएँ',
                    onPressed: onClear,
                    icon: const Icon(Icons.close_rounded, color: muted),
                  ),
              ]),
              const SizedBox(height: 11),
              LayoutBuilder(builder: (context, constraints) {
                final chipWidth = constraints.maxWidth < 520
                    ? constraints.maxWidth
                    : compact
                        ? 150.0
                        : 190.0;
                return Wrap(spacing: 8, runSpacing: 8, children: [
                  _LocationPickChip(
                    width: chipWidth,
                    label: 'विधानसभा',
                    value: assembly,
                    icon: Icons.account_balance_rounded,
                    onTap: onPickAssembly,
                  ),
                  _LocationPickChip(
                    width: chipWidth,
                    label: 'भाग / गाँव',
                    value: partVillage,
                    icon: Icons.holiday_village_rounded,
                    onTap: onPickPartVillage,
                  ),
                  _LocationPickChip(
                    width: chipWidth,
                    label: 'अनुभाग / मोहल्ला',
                    value: section,
                    icon: Icons.segment_rounded,
                    onTap: partVillage.trim().isNotEmpty
                        ? onPickSection
                        : () => ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('पहले भाग / गाँव चुनें।'),
                              ),
                            ),
                  ),
                ]);
              }),
            ],
          ),
        ),
      );
}

class _LocationPickChip extends StatelessWidget {
  const _LocationPickChip({
    required this.width,
    required this.label,
    required this.value,
    required this.icon,
    required this.onTap,
  });

  final double width;
  final String label;
  final String value;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final selected = value.trim().isNotEmpty;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        width: width,
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? softBlue : const Color(0xfff7f9ff),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
              color: selected ? blue.withValues(alpha: .35) : border),
        ),
        child: Row(children: [
          Icon(icon, color: selected ? blue : muted, size: 18),
          const SizedBox(width: 7),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: const TextStyle(color: muted, fontSize: 9.5)),
              const SizedBox(height: 2),
              Text(selected ? value : 'चुनें',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: selected ? navy : muted,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w900)),
            ]),
          ),
          const Icon(Icons.keyboard_arrow_down_rounded, color: muted, size: 18),
        ]),
      ),
    );
  }
}

class _RecentFilterStrip extends StatelessWidget {
  const _RecentFilterStrip({required this.items, required this.onTap});

  final List<_RecentFilter> items;
  final ValueChanged<_RecentFilter> onTap;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Recent filters',
            style: TextStyle(
                color: navy, fontWeight: FontWeight.w900, fontSize: 13)),
        const SizedBox(height: 7),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: items
                .map((item) => Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ActionChip(
                        avatar: const Icon(Icons.history_rounded, size: 17),
                        label: Text('${item.title}: ${item.label}'),
                        onPressed: () => onTap(item),
                      ),
                    ))
                .toList(),
          ),
        ),
      ]),
    );
  }
}

class _FilterResultSummary extends StatelessWidget {
  const _FilterResultSummary({
    required this.total,
    required this.shown,
    required this.activeFilters,
  });

  final int total;
  final int shown;
  final int activeFilters;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        decoration: BoxDecoration(
          color: const Color(0xffeef6ff),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: blue.withValues(alpha: .16)),
        ),
        child: Row(children: [
          const Icon(Icons.people_alt_rounded, color: blue, size: 20),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              activeFilters == 0
                  ? '$total मतदाता मिले'
                  : '$total मतदाता मिले • $activeFilters filter active',
              style: const TextStyle(color: navy, fontWeight: FontWeight.w900),
            ),
          ),
          Text('इस पेज: $shown',
              style:
                  const TextStyle(color: muted, fontWeight: FontWeight.w800)),
        ]),
      );
}

class _SmartSearchPanel extends StatelessWidget {
  const _SmartSearchPanel({
    required this.selectedLabels,
    required this.onPick,
    required this.onClear,
    required this.onClearAll,
  });

  final Map<String, String> selectedLabels;
  final void Function(String field, String title) onPick;
  final ValueChanged<String> onClear;
  final VoidCallback? onClearAll;

  static const fields = <_SmartFilterDef>[
    _SmartFilterDef('caste', 'जाति फ़िल्टर', Icons.groups_2_rounded),
    _SmartFilterDef('subCaste', 'उपजाति फ़िल्टर', Icons.account_tree_outlined),
    _SmartFilterDef('assembly', 'विधानसभा', Icons.account_balance_rounded),
    _SmartFilterDef('partVillage', 'भाग / गाँव', Icons.holiday_village_rounded),
    _SmartFilterDef(
        'gramPanchayat', 'ग्राम पंचायत', Icons.holiday_village_rounded),
    _SmartFilterDef('tehsil', 'तहसील', Icons.apartment_rounded),
    _SmartFilterDef('municipality', 'नगर पालिका', Icons.location_city_outlined),
    _SmartFilterDef(
        'section', 'अनुभाग / मोहल्ला', Icons.format_list_numbered_rounded),
    _SmartFilterDef('occupation', 'Vyavsay', Icons.work_rounded),
    _SmartFilterDef('organizationPost', 'संगठन पद', Icons.badge_rounded),
  ];

  @override
  Widget build(BuildContext context) => SectionCard(
        title: 'स्मार्ट खोज',
        subtitle:
            'नाम, पिता/पति का नाम, EPIC, मोबाइल या घर संख्या लिखकर तुरंत खोजें',
        icon: Icons.manage_search_rounded,
        action: onClearAll == null
            ? null
            : TextButton.icon(
                onPressed: onClearAll,
                icon: const Icon(Icons.clear_all_rounded),
                label: const Text('सभी साफ करें'),
              ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(
            spacing: 9,
            runSpacing: 9,
            children: fields
                .map((field) => _DatabaseFilterPicker(
                      label: field.label,
                      icon: field.icon,
                      value: selectedLabels[field.field],
                      onTap: () => onPick(field.field, field.label),
                      onClear: () => onClear(field.field),
                    ))
                .toList(),
          ),
          if (selectedLabels.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 7,
              runSpacing: 7,
              children: selectedLabels.entries
                  .map((entry) => InputChip(
                        avatar: const Icon(Icons.check_circle_rounded,
                            color: green, size: 18),
                        label: Text(entry.value),
                        onDeleted: () => onClear(entry.key),
                      ))
                  .toList(),
            ),
          ],
          const SizedBox(height: 10),
          const Wrap(
            spacing: 7,
            runSpacing: 7,
            children: [
              _SearchHintChip(Icons.person_search_rounded, 'मतदाता नाम'),
              _SearchHintChip(Icons.family_restroom_rounded, 'पिता/पति नाम'),
              _SearchHintChip(Icons.badge_outlined, 'EPIC'),
              _SearchHintChip(Icons.home_rounded, 'घर संख्या'),
              _SearchHintChip(Icons.phone_rounded, 'मोबाइल'),
            ],
          ),
          const SizedBox(height: 10),
          const Text(
            'Tip: “रामलाल मोहन” जैसे नाम + पिता/पति नाम साथ लिखने पर भी search चलेगा।',
            style: TextStyle(color: muted, fontSize: 12),
          ),
        ]),
      );
}

IconData _searchModeIcon(String mode) => switch (mode) {
      'name' => Icons.person_search_rounded,
      'guardian' => Icons.family_restroom_rounded,
      'epic' => Icons.badge_outlined,
      'house' => Icons.home_rounded,
      'mobile' => Icons.phone_rounded,
      'pin' => Icons.pin_drop_outlined,
      'village' => Icons.holiday_village_outlined,
      _ => Icons.search_rounded,
    };

class _EasyVoterSearchCard extends StatelessWidget {
  const _EasyVoterSearchCard(
      {required this.controller,
      required this.focusNode,
      required this.listening,
      required this.selectedMode,
      required this.selectedModeLabel,
      required this.showOptions,
      required this.onChanged,
      required this.onSubmitted,
      required this.onClear,
      required this.onMic,
      required this.onQuickPick,
      this.mobileFilter = '',
      this.onMobilePick,
      this.expandedFilters});
  final TextEditingController controller;
  final FocusNode focusNode;
  final bool listening;
  final String selectedMode;
  final String selectedModeLabel;
  final bool showOptions;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onClear;
  final VoidCallback onMic;
  final ValueChanged<String> onQuickPick;
  final String mobileFilter;
  final ValueChanged<String>? onMobilePick;
  final Widget? expandedFilters;
  @override
  Widget build(BuildContext context) => TextFieldTapRegion(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _EasyVoterSearchField(
              controller: controller,
              focusNode: focusNode,
              listening: listening,
              selectedMode: selectedMode,
              selectedModeLabel: selectedModeLabel,
              onChanged: onChanged,
              onSubmitted: onSubmitted,
              onClear: onClear,
              onMic: onMic,
              compact: true),
          if (listening) ...[
            const SizedBox(height: 8),
            const Text('सुन रहा हूँ… नाम, पिता/पति, EPIC या मोबाइल बोलें',
                style: TextStyle(
                    color: Colors.red,
                    fontSize: 12,
                    fontWeight: FontWeight.w800))
          ],
          if (showOptions) ...[
            const SizedBox(height: 10),
            _SearchHelpStrip(
                compact: true,
                selectedMode: selectedMode,
                onPick: onQuickPick,
                mobileFilter: mobileFilter,
                onMobilePick: onMobilePick),
            if (expandedFilters != null) ...[
              const SizedBox(height: 8),
              expandedFilters!
            ],
          ],
        ]),
      );
}

class _EasyVoterSearchField extends StatelessWidget {
  const _EasyVoterSearchField({
    required this.controller,
    required this.focusNode,
    required this.listening,
    required this.selectedMode,
    required this.selectedModeLabel,
    required this.onChanged,
    required this.onSubmitted,
    required this.onClear,
    required this.onMic,
    this.compact = false,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool listening;
  final String selectedMode;
  final String selectedModeLabel;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onClear;
  final VoidCallback onMic;
  final bool compact;

  @override
  Widget build(BuildContext context) => TextField(
        controller: controller,
        focusNode: focusNode,
        onChanged: onChanged,
        textInputAction: TextInputAction.search,
        onSubmitted: onSubmitted,
        style: const TextStyle(fontWeight: FontWeight.w800, color: navy),
        decoration: InputDecoration(
          hintText: selectedModeLabel.isNotEmpty
              ? '$selectedModeLabel से खोजें...'
              : compact
                  ? 'नाम, पिता/पति, EPIC, मोबाइल...'
                  : 'नाम, पिता/पति, EPIC, मोबाइल, घर, गाँव या पंचायत खोजें...',
          hintStyle: const TextStyle(color: muted, fontWeight: FontWeight.w600),
          prefixIcon: Icon(
            selectedMode.isEmpty
                ? Icons.search_rounded
                : _searchModeIcon(selectedMode),
            color: blue,
          ),
          suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
            if (controller.text.isNotEmpty)
              IconButton(
                tooltip: 'खोज साफ करें',
                onPressed: onClear,
                icon: const Icon(Icons.close_rounded),
              ),
            IconButton(
              tooltip: listening ? 'सुनना बंद करें' : 'बोलकर खोजें',
              onPressed: onMic,
              icon: Icon(
                listening ? Icons.mic_rounded : Icons.mic_none_rounded,
                color: listening ? Colors.red : blue,
              ),
            ),
          ]),
          filled: true,
          fillColor: const Color(0xfff7f9ff),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: blue, width: 1.4),
          ),
        ),
      );
}

class _SearchHelpStrip extends StatelessWidget {
  const _SearchHelpStrip({
    this.compact = false,
    this.selectedMode = '',
    this.onPick,
    this.mobileFilter = '',
    this.onMobilePick,
  });
  final bool compact;
  final String selectedMode;
  final ValueChanged<String>? onPick;
  final String mobileFilter;
  final ValueChanged<String>? onMobilePick;

  List<Widget> get chips => [
        _SearchHintChip(Icons.person_search_rounded, 'नाम',
            selected: selectedMode == 'name', onTap: onPick),
        _SearchHintChip(Icons.family_restroom_rounded, 'पिता/पति',
            selected: selectedMode == 'guardian', onTap: onPick),
        _SearchHintChip(Icons.badge_outlined, 'EPIC',
            selected: selectedMode == 'epic', onTap: onPick),
        _SearchHintChip(Icons.home_rounded, 'घर',
            selected: selectedMode == 'house', onTap: onPick),
        _SearchHintChip(Icons.phone_rounded, 'मोबाइल',
            selected: selectedMode == 'mobile', onTap: onPick),
        _SearchHintChip(Icons.holiday_village_outlined, 'गाँव',
            selected: selectedMode == 'village', onTap: onPick),
        _SearchHintChip(Icons.pin_drop_outlined, 'PIN',
            selected: selectedMode == 'pin', onTap: onPick),
        if (onMobilePick != null) ...[
          _SearchHintChip(
            Icons.phone_android_rounded,
            '📱 मोबाइल वाले',
            selected: mobileFilter == 'has_mobile',
            onTap: (_) => onMobilePick!(mobileFilter == 'has_mobile' ? '' : 'has_mobile'),
          ),
          _SearchHintChip(
            Icons.phone_disabled_rounded,
            '🚫 बिना मोबाइल',
            selected: mobileFilter == 'no_mobile',
            onTap: (_) => onMobilePick!(mobileFilter == 'no_mobile' ? '' : 'no_mobile'),
          ),
        ],
      ];

  @override
  Widget build(BuildContext context) {
    if (compact) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (var index = 0; index < chips.length; index++) ...[
            if (index > 0) const SizedBox(width: 7),
            chips[index],
          ],
        ]),
      );
    }
    return Wrap(
      spacing: 7,
      runSpacing: 7,
      children: [
        ...chips,
        _SearchHintChip(Icons.lightbulb_outline_rounded, 'जैसे: राम मोहन',
            onTap: onPick),
      ],
    );
  }
}

class _SearchHintChip extends StatelessWidget {
  const _SearchHintChip(
    this.icon,
    this.label, {
    this.selected = false,
    this.onTap,
  });
  final IconData icon;
  final String label;
  final bool selected;
  final ValueChanged<String>? onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap == null ? null : () => onTap!(label),
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
          decoration: BoxDecoration(
            color: selected ? softBlue : const Color(0xfff6f8fc),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: selected ? blue : border),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, color: selected ? blue : muted, size: 14),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: selected ? blue : navy,
                fontSize: 12,
                fontWeight: FontWeight.w800,
              ),
            ),
          ]),
        ),
      );
}

class _BoothWorkStrip extends StatelessWidget {
  const _BoothWorkStrip({
    required this.incompleteSelected,
    required this.reviewSelected,
    required this.onAll,
    required this.onIncomplete,
    required this.onReview,
  });

  final bool incompleteSelected;
  final bool reviewSelected;
  final VoidCallback onAll;
  final VoidCallback onIncomplete;
  final VoidCallback onReview;

  @override
  Widget build(BuildContext context) => Row(children: [
        Expanded(
          child: _BoothTaskButton(
            label: 'सभी',
            icon: Icons.people_alt_outlined,
            selected: !incompleteSelected && !reviewSelected,
            onTap: onAll,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _BoothTaskButton(
            label: 'जानकारी बाकी',
            icon: Icons.assignment_late_outlined,
            selected: incompleteSelected,
            onTap: onIncomplete,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _BoothTaskButton(
            label: 'Review',
            icon: Icons.fact_check_outlined,
            selected: reviewSelected,
            onTap: onReview,
          ),
        ),
      ]);
}

class _BoothTaskButton extends StatelessWidget {
  const _BoothTaskButton({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          height: 58,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            color: selected ? blue : Colors.white,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: selected ? blue : border),
          ),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(icon, size: 19, color: selected ? Colors.white : blue),
            const SizedBox(height: 4),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(label,
                  maxLines: 1,
                  style: TextStyle(
                      color: selected ? Colors.white : navy,
                      fontSize: 11,
                      fontWeight: FontWeight.w900)),
            ),
          ]),
        ),
      );
}

class _PhoneCombinedFilterStrip extends StatelessWidget {
  const _PhoneCombinedFilterStrip({
    required this.contactType,
    required this.showPersonal,
    required this.partyPreference,
    required this.reviewSelected,
    this.incompleteSelected = false,
    this.mobileFilter = '',
    this.onMobileFilter,
    required this.onAll,
    required this.onAllDoubleTap,
    required this.onParty,
    required this.onReview,
    this.onIncomplete,
  });

  final String contactType;
  final bool showPersonal;
  final String partyPreference;
  final bool reviewSelected;
  final bool incompleteSelected;
  final String mobileFilter;
  final ValueChanged<String>? onMobileFilter;
  final VoidCallback onAll;
  final VoidCallback onAllDoubleTap;
  final ValueChanged<String> onParty;
  final VoidCallback onReview;
  final VoidCallback? onIncomplete;

  @override
  Widget build(BuildContext context) {
    Widget chip({
      required String label,
      required Widget avatar,
      required Color color,
      required bool selected,
      required VoidCallback onTap,
      VoidCallback? onDoubleTap,
    }) =>
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: GestureDetector(
            onDoubleTap: onDoubleTap,
            child: ChoiceChip(
              selected: selected,
              onSelected: (_) => onTap(),
              avatar: avatar,
              label: Text(label),
              labelStyle: TextStyle(
                color: selected ? Colors.white : navy,
                fontWeight: FontWeight.w800,
              ),
              selectedColor: color,
              backgroundColor: Colors.white,
              side: BorderSide(color: selected ? color : border),
              showCheckmark: false,
            ),
          ),
        );

    Widget partyChip(String value, String label, Color color) => chip(
          label: label,
          avatar: PartyPreferenceChip(value: value, size: 24),
          color: color,
          selected: partyPreference == value,
          onTap: () => onParty(value),
        );

    final allSelected =
        contactType.isEmpty && partyPreference.isEmpty && !reviewSelected && !incompleteSelected && mobileFilter.isEmpty;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        chip(
          label: 'All',
          avatar: Icon(Icons.people_alt_rounded,
              size: 17, color: allSelected ? Colors.white : blue),
          color: blue,
          selected: allSelected,
          onTap: onAll,
          onDoubleTap: showPersonal ? onAllDoubleTap : null,
        ),
        partyChip('congress', 'Congress', green),
        partyChip('bjp', 'BJP', orange),
        partyChip('nota', 'NOTA', muted),
        partyChip('other', 'Any Party', purple),
        if (onMobileFilter != null) ...[
          chip(
            label: '📱 मोबाइल वाले',
            avatar: Icon(Icons.phone_android_rounded,
                size: 17, color: mobileFilter == 'has_mobile' ? Colors.white : const Color(0xff0284c7)),
            color: const Color(0xff0284c7),
            selected: mobileFilter == 'has_mobile',
            onTap: () => onMobileFilter!(mobileFilter == 'has_mobile' ? '' : 'has_mobile'),
          ),
          chip(
            label: '🚫 बिना मोबाइल',
            avatar: Icon(Icons.phone_disabled_rounded,
                size: 17, color: mobileFilter == 'no_mobile' ? Colors.white : const Color(0xffe11d48)),
            color: const Color(0xffe11d48),
            selected: mobileFilter == 'no_mobile',
            onTap: () => onMobileFilter!(mobileFilter == 'no_mobile' ? '' : 'no_mobile'),
          ),
        ],
        chip(
          label: 'Review',
          avatar: Icon(Icons.fact_check_rounded,
              size: 17, color: reviewSelected ? Colors.white : purple),
          color: purple,
          selected: reviewSelected,
          onTap: onReview,
        ),
        if (onIncomplete != null)
          chip(
            label: 'जानकारी बाकी',
            avatar: Icon(Icons.assignment_late_outlined,
                size: 17, color: incompleteSelected ? Colors.white : const Color(0xffd97706)),
            color: const Color(0xffd97706),
            selected: incompleteSelected,
            onTap: onIncomplete!,
          ),
      ]),
    );
  }
}

// ignore: unused_element
class _PhoneCategoryStrip extends StatelessWidget {
  const _PhoneCategoryStrip({
    required this.selected,
    required this.reviewSelected,
    required this.onChanged,
    required this.onReview,
  });

  final String selected;
  final bool reviewSelected;
  final ValueChanged<String> onChanged;
  final VoidCallback onReview;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          _PhoneCategory(
            label: 'सभी',
            icon: Icons.contacts_rounded,
            color: blue,
            selected: selected.isEmpty && !reviewSelected,
            onTap: () => onChanged(''),
          ),
          _PhoneCategory(
            label: 'समर्थक',
            icon: Icons.thumb_up_rounded,
            color: green,
            selected: selected == 'supporter',
            onTap: () => onChanged('supporter'),
          ),
          _PhoneCategory(
            label: 'तटस्थ',
            icon: Icons.people_alt_rounded,
            color: orange,
            selected: selected == 'neutral',
            onTap: () => onChanged('neutral'),
          ),
          _PhoneCategory(
            label: 'विरोधी',
            icon: Icons.trending_down_rounded,
            color: rose,
            selected: selected == 'opposite',
            onTap: () => onChanged('opposite'),
          ),
          _PhoneCategory(
            label: 'Review',
            icon: Icons.fact_check_rounded,
            color: purple,
            selected: reviewSelected,
            onTap: onReview,
          ),
        ]),
      );
}

class _PhoneCategory extends StatelessWidget {
  const _PhoneCategory({
    required this.label,
    required this.icon,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(right: 16),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(18),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
            child: Column(children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                width: 50,
                height: 50,
                decoration: BoxDecoration(
                  color: selected ? color : color.withValues(alpha: .11),
                  shape: BoxShape.circle,
                  boxShadow: selected
                      ? [
                          BoxShadow(
                              color: color.withValues(alpha: .22),
                              blurRadius: 12)
                        ]
                      : null,
                ),
                child: Icon(icon, color: selected ? Colors.white : color),
              ),
              const SizedBox(height: 6),
              Text(label,
                  style: TextStyle(
                      color: selected ? navy : muted,
                      fontSize: 11,
                      fontWeight:
                          selected ? FontWeight.w900 : FontWeight.w700)),
            ]),
          ),
        ),
      );
}

class _PhoneContactList extends StatelessWidget {
  const _PhoneContactList({
    required this.result,
    required this.selectedIds,
    required this.onSelectionChanged,
    required this.onSelectPage,
    required this.onDeleteSelected,
    required this.onBulkParty,
    required this.onBulkGroup,
    required this.onBulkAnubhag,
    required this.onClearSelection,
    required this.onChanged,
    required this.onPageChanged,
  });

  final VoterPageResult result;
  final Set<String> selectedIds;
  final void Function(String id, bool selected) onSelectionChanged;
  final void Function(Iterable<String> ids, bool selected) onSelectPage;
  final VoidCallback onDeleteSelected;
  final VoidCallback onBulkParty;
  final VoidCallback onBulkGroup;
  final VoidCallback onBulkAnubhag;
  final VoidCallback onClearSelection;
  final VoidCallback onChanged;
  final ValueChanged<int> onPageChanged;

  @override
  Widget build(BuildContext context) {
    final contacts = result.items
        .map((item) => Map<String, dynamic>.from(item as Map))
        .toList();
    String initialOf(Map<String, dynamic> voter) {
      final name = '${voter['name'] ?? ''}'.trim();
      return name.isEmpty ? '#' : name.characters.first;
    }

    final pageIds = contacts.map((voter) => '${voter['_id']}').toList();
    final allSelected =
        pageIds.isNotEmpty && pageIds.every(selectedIds.contains);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Text('${result.total} मतदाता मिले',
            style: const TextStyle(color: muted, fontSize: 12)),
      ),
      if (selectedIds.isNotEmpty)
        Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: const Color(0xffeef5ff),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: const Color(0xff1A73E8).withValues(alpha: .25)),
          ),
          child: Row(children: [
            Expanded(
              child: Text('${selectedIds.length} चयनित',
                  style: const TextStyle(
                      color: navy, fontWeight: FontWeight.w900)),
            ),
            TextButton(
              onPressed: pageIds.isEmpty
                  ? null
                  : () => onSelectPage(pageIds, !allSelected),
              child: Text(allSelected ? 'सब हटाएं' : 'सभी चुनें'),
            ),
            PopupMenuButton<String>(
              tooltip: 'बल्क एक्शन (3 Dots)',
              icon: const Icon(Icons.more_vert_rounded, color: navy),
              onSelected: (value) {
                if (value == 'party') onBulkParty();
                if (value == 'group') onBulkGroup();
                if (value == 'anubhag') onBulkAnubhag();
                if (value == 'delete') onDeleteSelected();
              },
              itemBuilder: (context) => [
                const PopupMenuItem(
                  value: 'party',
                  child: Row(children: [
                    Icon(Icons.how_to_vote_rounded, color: Color(0xff1A73E8), size: 20),
                    SizedBox(width: 10),
                    Text('1. पार्टी अपडेट करें (Bulk Party)', style: TextStyle(fontWeight: FontWeight.w700)),
                  ]),
                ),
                const PopupMenuItem(
                  value: 'group',
                  child: Row(children: [
                    Icon(Icons.group_add_rounded, color: Color(0xff0d9488), size: 20),
                    SizedBox(width: 10),
                    Text('2. कस्टम ग्रुप में जोड़ें (Add to Group)', style: TextStyle(fontWeight: FontWeight.w700)),
                  ]),
                ),
                const PopupMenuItem(
                  value: 'anubhag',
                  child: Row(children: [
                    Icon(Icons.edit_note_rounded, color: Color(0xffd97706), size: 20),
                    SizedBox(width: 10),
                    Text('3. अनुभाग नाम अपडेट (Update Anubhag)', style: TextStyle(fontWeight: FontWeight.w700)),
                  ]),
                ),
                const PopupMenuDivider(),
                const PopupMenuItem(
                  value: 'delete',
                  child: Row(children: [
                    Icon(Icons.delete_outline_rounded, color: Colors.red, size: 20),
                    SizedBox(width: 10),
                    Text('चयनित हटाएं (Delete Selected)', style: TextStyle(color: Colors.red, fontWeight: FontWeight.w700)),
                  ]),
                ),
              ],
            ),
            IconButton(
              tooltip: 'Clear',
              onPressed: onClearSelection,
              icon: const Icon(Icons.close_rounded),
            ),
          ]),
        ),
      for (var index = 0; index < contacts.length; index++) ...[
        if (index == 0 ||
            initialOf(contacts[index]) != initialOf(contacts[index - 1]))
          Padding(
            padding: EdgeInsets.only(top: index == 0 ? 8 : 18, bottom: 6),
            child: Text(
              initialOf(contacts[index]),
              style: const TextStyle(
                color: muted,
                fontSize: 13,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
        _PhoneContactTile(
          voter: contacts[index],
          selected: selectedIds.contains('${contacts[index]['_id']}'),
          selectionMode: selectedIds.isNotEmpty,
          onSelected: (selected) =>
              onSelectionChanged('${contacts[index]['_id']}', selected),
          onChanged: onChanged,
          voterList: contacts,
          currentIndex: index,
        ),
      ],
      if (result.pages > 1)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton.outlined(
              onPressed:
                  result.page > 1 ? () => onPageChanged(result.page - 1) : null,
              icon: const Icon(Icons.chevron_left_rounded),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Text('${result.page} / ${result.pages}',
                  style: const TextStyle(
                      color: navy, fontWeight: FontWeight.w900)),
            ),
            IconButton.outlined(
              onPressed: result.page < result.pages
                  ? () => onPageChanged(result.page + 1)
                  : null,
              icon: const Icon(Icons.chevron_right_rounded),
            ),
          ]),
        ),
    ]);
  }
}

class _PhoneContactTile extends StatelessWidget {
  const _PhoneContactTile({
    required this.voter,
    required this.selected,
    required this.selectionMode,
    required this.onSelected,
    required this.onChanged,
    required this.voterList,
    required this.currentIndex,
  });

  final Map<String, dynamic> voter;
  final bool selected;
  final bool selectionMode;
  final ValueChanged<bool> onSelected;
  final VoidCallback onChanged;
  final List<Map<String, dynamic>> voterList;
  final int currentIndex;

  @override
  Widget build(BuildContext context) {
    final mobile = '${voter['mobile'] ?? ''}'.trim();
    final village = '${voter['village'] ?? ''}'.trim();
    final canonicalWard = '${voter['wardNumber'] ?? ''}'.trim();
    final municipalWards = (voter['municipalWardNumbers'] as List? ?? const [])
        .map((value) => '$value')
        .join(', ');
    final ward = canonicalWard.isNotEmpty
        ? canonicalWard
        : (municipalWards.isNotEmpty
            ? municipalWards
            : (voter['ward'] is Map ? '${voter['ward']['number'] ?? ''}'.trim() : ''));
    final mukhyaGram = '${voter['mukhyaGram'] ?? ''}'.trim();
    final wardSerial = '${voter['wardVoterSerial'] ?? ''}'.trim();
    final asmSerial = '${voter['voterSerial'] ?? ''}'.trim();
    final partNo = '${voter['partNumber'] ?? ''}'.trim();
    final hasAssembly = voter['hasAssemblyMembership'] == true;
    final hasMunicipal = voter['hasMunicipalMembership'] == true;
    final place = [
      if (ward.isNotEmpty) 'वार्ड $ward',
      if (village.isNotEmpty) village,
      if (mukhyaGram.isNotEmpty && mukhyaGram != village) 'मुख्य ग्राम: $mukhyaGram',
    ].join(' · ');
    return Material(
      color: selected ? const Color(0xffeef5ff) : Colors.white,
      child: InkWell(
        onTap: () {
          if (selectionMode) {
            onSelected(!selected);
            return;
          }
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => VoterDetailPage(
                voter: voter,
                onChanged: onChanged,
                voterList: voterList,
                currentIndex: currentIndex,
              ),
            ),
          );
        },
        onLongPress: () => onSelected(!selected),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: Color(0xffedf0f5))),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (selectionMode || selected) ...[
                  Checkbox(
                    value: selected,
                    onChanged: (value) => onSelected(value ?? false),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
                _VoterPhoto(photo: voter, radius: 25),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text('${voter['name'] ?? '-'}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      color: navy,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w900)),
                            ),
                            if ((int.tryParse('${voter['favoriteRating']}') ?? (voter['isFavorite'] == true ? 1 : 0)) > 0)
                              Padding(
                                padding: const EdgeInsets.only(left: 4),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.star, color: Colors.amber, size: 15),
                                    if ((int.tryParse('${voter['favoriteRating']}') ?? 1) > 1)
                                      Text(
                                        '${int.tryParse('${voter['favoriteRating']}') ?? 1}',
                                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.amber),
                                      ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                            mobile.isEmpty
                                ? 'EPIC: ${voter['voterId'] ?? '-'}'
                                : mobile,
                            style: const TextStyle(color: muted, fontSize: 12)),
                        if ('${voter['guardianName'] ?? ''}'.trim().isNotEmpty || ('${voter['houseNumber'] ?? ''}'.trim().isNotEmpty && '${voter['houseNumber']}' != '0')) ...[
                          const SizedBox(height: 2),
                          Text(
                            [
                              if ('${voter['guardianName'] ?? ''}'.trim().isNotEmpty) 'पिता/पति: ${voter['guardianName']}',
                              if ('${voter['houseNumber'] ?? ''}'.trim().isNotEmpty && '${voter['houseNumber']}' != '0') 'म.नं.: ${voter['houseNumber']}',
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: navy, fontSize: 11, fontWeight: FontWeight.w600),
                          ),
                        ],
                        if (place.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(place,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: muted, fontSize: 11)),
                        ],
                      ]),
                ),
              ]),
              const SizedBox(height: 6),
              // Badges and action buttons row: Priority given to Ward 1st when voter has ward serial
              Row(
                children: [
                  Expanded(
                    child: Wrap(spacing: 5, runSpacing: 4, children: [
                      if (wardSerial.isNotEmpty) ...[
                        _MembershipBadge(
                          label: 'वार्ड क्र. #$wardSerial',
                          color: const Color(0xff059669),
                          isHighlighted: true,
                          icon: Icons.how_to_reg_rounded,
                        ),
                        if (ward.isNotEmpty || municipalWards.isNotEmpty)
                          _MembershipBadge(
                            label: 'वार्ड #${ward.isNotEmpty ? ward : municipalWards}',
                            color: const Color(0xff0d9488),
                          ),
                        if (hasAssembly && partNo.isNotEmpty && partNo != '0')
                          _MembershipBadge(
                            label: 'भाग #$partNo',
                            color: const Color(0xff2563eb),
                          ),
                        if (hasAssembly && asmSerial.isNotEmpty)
                          _MembershipBadge(
                            label: 'वि.स. क्र. #$asmSerial',
                            color: const Color(0xff4338ca),
                          ),
                      ] else ...[
                        if (hasAssembly && partNo.isNotEmpty && partNo != '0')
                          _MembershipBadge(
                            label: 'भाग #$partNo',
                            color: const Color(0xff2563eb),
                          ),
                        if (hasAssembly && asmSerial.isNotEmpty)
                          _MembershipBadge(
                            label: 'वि.स. क्र. #$asmSerial',
                            color: const Color(0xff4338ca),
                            isHighlighted: true,
                          ),
                        if (ward.isNotEmpty || municipalWards.isNotEmpty)
                          _MembershipBadge(
                            label: 'वार्ड #${ward.isNotEmpty ? ward : municipalWards}',
                            color: const Color(0xff059669),
                          ),
                      ],
                      if ('${voter['caste'] ?? ''}'.trim().isNotEmpty)
                        _MembershipBadge(
                          label: '${voter['caste']}'.trim(),
                          color: const Color(0xff7c3aed),
                          icon: Icons.groups_2_rounded,
                        ),
                      if (voter['groups'] is List && (voter['groups'] as List).isNotEmpty)
                        for (final g in (voter['groups'] as List).take(3))
                          _MembershipBadge(
                            label: g is Map ? '${g['name']}' : '$g',
                            color: const Color(0xff1A73E8),
                          ),
                      if (hasAssembly)
                        const _MembershipBadge(label: 'विधानसभा', color: blue),
                      if (hasMunicipal)
                        const _MembershipBadge(label: 'वार्ड सूची', color: green),
                      if (hasAssembly && !hasMunicipal)
                        const _MembershipBadge(
                            label: 'Ward सूची में नहीं', color: muted),
                      if (!['', 'undecided'].contains(
                          '${voter['partyPreference'] ?? 'undecided'}'))
                        PartyPreferenceChip(
                          value: '${voter['partyPreference'] ?? 'undecided'}',
                        ),
                      if (voter['updatedBy'] != null)
                        _MembershipBadge(
                          label: 'संपादक: ${voter['updatedBy'] is Map ? (voter['updatedBy']['name'] ?? '') : ''}',
                          color: const Color(0xff7c3aed),
                        ),
                    ]),
                  ),
                  // Action buttons
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    GestureDetector(
                      onLongPress: () async {
                        final current = int.tryParse('${voter['favoriteRating']}') ?? (voter['isFavorite'] == true ? 1 : 0);
                        final chosen = await showModalBottomSheet<int>(
                          context: context,
                          shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
                          builder: (ctx) => SafeArea(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Padding(
                                  padding: EdgeInsets.all(16),
                                  child: Text('पसंदीदा स्टार चुनें (Favorite Priority)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                                ),
                                ListTile(
                                  leading: const Icon(Icons.star_border, color: Colors.grey),
                                  title: const Text('पसंदीदा से हटाएं (0 Star)'),
                                  trailing: current == 0 ? const Icon(Icons.check, color: Colors.blue) : null,
                                  onTap: () => Navigator.pop(ctx, 0),
                                ),
                                ListTile(
                                  leading: const Icon(Icons.star, color: Colors.amber),
                                  title: const Text('★ 1 Star - सामान्य समर्थक'),
                                  trailing: current == 1 ? const Icon(Icons.check, color: Colors.blue) : null,
                                  onTap: () => Navigator.pop(ctx, 1),
                                ),
                                ListTile(
                                  leading: Row(mainAxisSize: MainAxisSize.min, children: const [Icon(Icons.star, color: Colors.amber, size: 18), Icon(Icons.star, color: Colors.amber, size: 18)]),
                                  title: const Text('★★ 2 Star - प्रमुख समर्थक / कार्यकर्ता'),
                                  trailing: current == 2 ? const Icon(Icons.check, color: Colors.blue) : null,
                                  onTap: () => Navigator.pop(ctx, 2),
                                ),
                                ListTile(
                                  leading: Row(mainAxisSize: MainAxisSize.min, children: const [Icon(Icons.star, color: Colors.amber, size: 18), Icon(Icons.star, color: Colors.amber, size: 18), Icon(Icons.star, color: Colors.amber, size: 18)]),
                                  title: const Text('★★★ 3 Star - VIP / कोर वोटर'),
                                  trailing: current == 3 ? const Icon(Icons.check, color: Colors.blue) : null,
                                  onTap: () => Navigator.pop(ctx, 3),
                                ),
                                const SizedBox(height: 8),
                              ],
                            ),
                          ),
                        );
                        if (chosen != null) {
                          final res = await api.toggleFavorite(voter['_id'], rating: chosen);
                          voter['isFavorite'] = res['isFavorite'] == true;
                          voter['favoriteRating'] = res['favoriteRating'] ?? chosen;
                          await OfflineVoterCache.merge([voter]);
                          onChanged();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(res['message'] ?? 'पसंदीदा अपडेट हो गया।'), duration: const Duration(seconds: 1)));
                          }
                        }
                      },
                      child: IconButton(
                        tooltip: voter['isFavorite'] == true
                            ? 'Favorites से हटाएं (लंबा दबाएं: 1-3★)'
                            : 'Favorites में जोड़ें (लंबा दबाएं: 1-3★)',
                        onPressed: () async {
                          final res = await api.toggleFavorite(voter['_id']);
                          voter['isFavorite'] = res['isFavorite'] == true;
                          voter['favoriteRating'] = res['favoriteRating'] ?? (voter['isFavorite'] == true ? 1 : 0);
                          await OfflineVoterCache.merge([voter]);
                          onChanged();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(res['message'] ?? (voter['isFavorite'] == true ? 'पसंदीदा में जोड़ा गया।' : 'पसंदीदा से हटाया गया।')),
                                duration: const Duration(seconds: 1),
                              ),
                            );
                          }
                        },
                        icon: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              voter['isFavorite'] == true
                                  ? Icons.star_rounded
                                  : Icons.star_border_rounded,
                              color: voter['isFavorite'] == true ? orange : muted,
                              size: 20,
                            ),
                            if ((int.tryParse('${voter['favoriteRating']}') ?? (voter['isFavorite'] == true ? 1 : 0)) > 1)
                              Text(
                                '${voter['favoriteRating']}',
                                style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: orange),
                              ),
                          ],
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                    IconButton(
                      tooltip: 'WhatsApp पर शेयर करें',
                      onPressed: () => shareVoterDetails(context, voter),
                      style: IconButton.styleFrom(
                        backgroundColor: const Color(0xffe7f9ee),
                        foregroundColor: const Color(0xff16a34a),
                      ),
                      icon: const Icon(Icons.share_rounded, size: 18),
                      visualDensity: VisualDensity.compact,
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      tooltip: 'कॉल करें',
                      onPressed:
                          mobile.isEmpty ? null : () => callNumber(context, mobile),
                      style: IconButton.styleFrom(
                        backgroundColor: const Color(0xffeaf8f0),
                        foregroundColor: green,
                      ),
                      icon: const Icon(Icons.call_rounded, size: 20),
                      visualDensity: VisualDensity.compact,
                    ),
                  ]),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MembershipBadge extends StatelessWidget {
  const _MembershipBadge({
    required this.label,
    required this.color,
    this.isHighlighted = false,
    this.icon,
  });

  final String label;
  final Color color;
  final bool isHighlighted;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Container(
        padding: EdgeInsets.symmetric(
          horizontal: isHighlighted ? 8 : 7,
          vertical: isHighlighted ? 3.5 : 3,
        ),
        decoration: BoxDecoration(
          color: isHighlighted ? color : color.withValues(alpha: .10),
          borderRadius: BorderRadius.circular(20),
          boxShadow: isHighlighted
              ? [
                  BoxShadow(
                    color: color.withValues(alpha: 0.35),
                    blurRadius: 4,
                    offset: const Offset(0, 1),
                  )
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 12, color: isHighlighted ? Colors.white : color),
              const SizedBox(width: 3),
            ],
            Text(
              label,
              style: TextStyle(
                color: isHighlighted ? Colors.white : color,
                fontSize: isHighlighted ? 11 : 10,
                fontWeight: isHighlighted ? FontWeight.w900 : FontWeight.w800,
                letterSpacing: isHighlighted ? 0.2 : 0,
              ),
            ),
          ],
        ),
      );
}

class _PhoneMessage extends StatelessWidget {
  const _PhoneMessage({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onRetry,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 18),
        child: Column(children: [
          Icon(icon, size: 48, color: blue),
          const SizedBox(height: 12),
          Text(title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  color: navy, fontSize: 16, fontWeight: FontWeight.w900)),
          const SizedBox(height: 5),
          Text(subtitle,
              textAlign: TextAlign.center,
              style: const TextStyle(color: muted, fontSize: 12)),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('फिर कोशिश करें'),
          ),
        ]),
      );
}

class _SmartFilterDef {
  const _SmartFilterDef(this.field, this.label, this.icon);
  final String field;
  final String label;
  final IconData icon;
}

class _AlphabetFilterBar extends StatelessWidget {
  const _AlphabetFilterBar({required this.selected, required this.onChanged});

  final String selected;
  final ValueChanged<String> onChanged;

  static const english = <String>[
    'A',
    'B',
    'C',
    'D',
    'E',
    'F',
    'G',
    'H',
    'I',
    'J',
    'K',
    'L',
    'M',
    'N',
    'O',
    'P',
    'Q',
    'R',
    'S',
    'T',
    'U',
    'V',
    'W',
    'X',
    'Y',
    'Z',
  ];

  static const hindi = <String>[
    'अ',
    'आ',
    'इ',
    'ई',
    'उ',
    'ऊ',
    'ए',
    'ऐ',
    'ओ',
    'औ',
    'क',
    'ख',
    'ग',
    'घ',
    'च',
    'छ',
    'ज',
    'झ',
    'ट',
    'ठ',
    'ड',
    'ढ',
    'ण',
    'त',
    'थ',
    'द',
    'ध',
    'न',
    'प',
    'फ',
    'ब',
    'भ',
    'म',
    'य',
    'र',
    'ल',
    'व',
    'श',
    'ष',
    'स',
    'ह',
  ];

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: border),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.sort_by_alpha_rounded, color: blue, size: 20),
            const SizedBox(width: 8),
            const Expanded(
              child: Text('Name starts with',
                  style: TextStyle(color: navy, fontWeight: FontWeight.w900)),
            ),
            if (selected.isNotEmpty)
              TextButton(
                  onPressed: () => onChanged(''), child: const Text('All')),
          ]),
          const SizedBox(height: 6),
          _LetterScroller(
            letters: const ['', ...english, ...hindi],
            selected: selected,
            onChanged: onChanged,
          ),
        ]),
      );
}

class _LetterScroller extends StatelessWidget {
  const _LetterScroller({
    required this.letters,
    required this.selected,
    required this.onChanged,
  });

  final List<String> letters;
  final String selected;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: letters
              .map((letter) => Padding(
                    padding: const EdgeInsets.only(right: 5),
                    child: ChoiceChip(
                      label: Text(letter.isEmpty ? 'All' : letter),
                      selected: selected == letter,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) =>
                          onChanged(selected == letter ? '' : letter),
                    ),
                  ))
              .toList(),
        ),
      );
}

class _DatabaseFilterPicker extends StatelessWidget {
  const _DatabaseFilterPicker({
    required this.label,
    required this.icon,
    required this.value,
    required this.onTap,
    required this.onClear,
  });

  final String label;
  final IconData icon;
  final String? value;
  final VoidCallback onTap;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final selected = value != null && value!.trim().isNotEmpty;
    final isMobile = MediaQuery.sizeOf(context).width < 420;
    return SizedBox(
      width: isMobile ? 175 : 205,
      child: Material(
        color: selected ? const Color(0xffedf4ff) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(13),
          side: BorderSide(color: selected ? blue : border),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(13),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
            child: Row(children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: selected ? blue.withValues(alpha: .11) : softBlue,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(icon, color: selected ? blue : muted, size: 19),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label,
                          style: const TextStyle(color: muted, fontSize: 10)),
                      const SizedBox(height: 2),
                      Text(selected ? value! : 'Database से चुनें',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: selected ? navy : muted,
                              fontSize: 12,
                              fontWeight: FontWeight.w900)),
                    ]),
              ),
              if (selected)
                IconButton(
                  tooltip: 'हटाएँ',
                  visualDensity: VisualDensity.compact,
                  onPressed: onClear,
                  icon: const Icon(Icons.close_rounded, size: 18),
                )
              else
                const Icon(Icons.arrow_drop_down_rounded, color: muted),
            ]),
          ),
        ),
      ),
    );
  }
}

String _sectionMergeKey(String value) => value
    .toLowerCase()
    .replaceAll(RegExp(r'[ऀ-ःऺ-्॑-ॗॢॣ]'), '')
    .replaceAll(RegExp(r'[^a-z0-9ऀ-ॿ]'), '');

int _sectionNameDistance(String left, String right) {
  final a = left.runes.toList();
  final b = right.runes.toList();
  var previous = List<int>.generate(b.length + 1, (index) => index);
  for (var row = 1; row <= a.length; row++) {
    final current = <int>[row];
    for (var column = 1; column <= b.length; column++) {
      current.add([
        current[column - 1] + 1,
        previous[column] + 1,
        previous[column - 1] + (a[row - 1] == b[column - 1] ? 0 : 1),
      ].reduce((left, right) => left < right ? left : right));
    }
    previous = current;
  }
  return previous[b.length];
}

bool _matchingSectionNames(String leftValue, String rightValue) {
  final left = _sectionMergeKey(leftValue);
  final right = _sectionMergeKey(rightValue);
  if (left.length < 3 || right.length < 3) return false;
  final numberPattern = RegExp(r'd+');
  final leftNumbers = numberPattern
      .allMatches(leftValue)
      .map((match) => match.group(0))
      .toList();
  final rightNumbers = numberPattern
      .allMatches(rightValue)
      .map((match) => match.group(0))
      .toList();
  if (leftNumbers.isNotEmpty &&
      rightNumbers.isNotEmpty &&
      leftNumbers.join('|') != rightNumbers.join('|')) {
    return false;
  }
  if (left == right) return true;
  final longest = left.length > right.length ? left.length : right.length;
  final shortest = left.length < right.length ? left.length : right.length;
  if ((left.contains(right) || right.contains(left)) &&
      shortest / longest >= .72) {
    return true;
  }
  final allowedDistance = (longest * .18).floor();
  return _sectionNameDistance(left, right) <
      (allowedDistance < 1 ? 2 : allowedDistance + 1);
}

class _FilterOption {
  const _FilterOption({
    required this.label,
    required this.count,
    required this.filters,
  });

  final String label;
  final int count;
  final Map<String, String> filters;

  factory _FilterOption.fromMap(Map<String, dynamic> map) => _FilterOption(
        label: '${map['label'] ?? map['value'] ?? '-'}',
        count: _number(map['count']),
        filters: Map<String, String>.from(
          (map['filters'] as Map? ?? const {}).map(
            (key, value) => MapEntry('$key', '$value'),
          ),
        ),
      );
}

class _FilterOptionDialog extends StatefulWidget {
  const _FilterOptionDialog({
    required this.field,
    required this.title,
    required this.currentFilters,
  });

  final String field;
  final String title;
  final Map<String, String?> currentFilters;

  @override
  State<_FilterOptionDialog> createState() => _FilterOptionDialogState();
}

class _FilterOptionDialogState extends State<_FilterOptionDialog> {
  final search = TextEditingController();
  final selectedForMerge = <String>{};
  bool mergeMode = false;
  bool merging = false;
  Timer? _searchDebounce;
  late Future<Map<String, dynamic>> _optionsFuture;

  // The backend applies these active filters when building the option list.
  // Only free-text search is reserved for searching option labels.
  static const _stripKeys = {'q', 'qMode'};

  Map<String, String?> get _cleanFilters {
    final cleaned = <String, String?>{};
    for (final entry in widget.currentFilters.entries) {
      if (_stripKeys.contains(entry.key)) continue;
      final val = entry.value?.trim() ?? '';
      if (val.isNotEmpty) cleaned[entry.key] = val;
    }
    return cleaned;
  }

  Future<Map<String, dynamic>> _fetchOptions(String q) {
      final params = <String, String?>{
        ..._cleanFilters,
        'field': widget.field,
        'q': q,
        'limit': '160',
      };
      debugPrint('[FilterDialog] field=${widget.field} cleanFilters=$params');
      return api.getQuery('/api/members/filter-options', params);
  }

  @override
  void initState() {
    super.initState();
    _optionsFuture = _fetchOptions('');
    search.addListener(_onSearchChanged);
  }

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) {
        setState(() {
          _optionsFuture = _fetchOptions(search.text.trim());
        });
      }
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    search.removeListener(_onSearchChanged);
    search.dispose();
    super.dispose();
  }

  Future<void> mergeSelectedSections(List<_FilterOption> options) async {
    if (selectedForMerge.length != 2 || merging) return;
    final selected = options
        .where((option) => selectedForMerge.contains(option.label))
        .toList();
    if (selected.length != 2) return;
    if (!_matchingSectionNames(selected[0].label, selected[1].label)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('केवल मिलते-जुलते अनुभाग नाम merge किए जा सकते हैं।'),
        ),
      );
      return;
    }
    final targetLabel = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('कौन-सा अनुभाग नाम रखना है?'),
        children: [
          for (final option in selected)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialogContext, option.label),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.check_circle_rounded, color: green),
                title: Text(option.label,
                    style: const TextStyle(
                        color: navy, fontWeight: FontWeight.w900)),
                subtitle: Text('${option.count} मतदाता'),
              ),
            ),
          const Divider(height: 1),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('रद्द करें'),
          ),
        ],
      ),
    );
    if (targetLabel == null || !mounted) return;
    final sourceOption =
        selected.firstWhere((option) => option.label != targetLabel);
    const allowed = {
      'assemblyNumber',
      'assemblyName',
      'gramPanchayat',
      'village',
      'partNumber',
      'sectionNumber',
      'sectionName'
    };
    final source = <String, String>{};
    for (final entry in widget.currentFilters.entries) {
      final value = entry.value?.trim() ?? '';
      if (allowed.contains(entry.key) && value.isNotEmpty) {
        source[entry.key] = value;
      }
    }
    source
      ..remove('sectionName')
      ..addAll(sourceOption.filters);
    setState(() => merging = true);
    try {
      final preview = await api.post('/api/members/bulk-location-correction', {
        'dryRun': true,
        'mergeMatchingOnly': true,
        'source': source,
        'updates': {'sectionName': targetLabel},
      });
      if (!mounted) return;
      final count = (preview['matched'] as num?)?.toInt() ?? 0;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Merge confirm करें?'),
          content: Text(
            '${sourceOption.label} के $count voters को $targetLabel में merge किया जाएगा।',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('रद्द करें'),
            ),
            FilledButton.icon(
              onPressed:
                  count == 0 ? null : () => Navigator.pop(dialogContext, true),
              icon: const Icon(Icons.merge_rounded),
              label: const Text('Merge करें'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      final result = await api.post('/api/members/bulk-location-correction', {
        'dryRun': false,
        'mergeMatchingOnly': true,
        'source': source,
        'updates': {'sectionName': targetLabel},
      });
      if (!mounted) return;
      final updated = result['updated'] ?? 0;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$updated voters merge हो गए।'),
          backgroundColor: green,
        ),
      );
      setState(() {
        selectedForMerge.clear();
        mergeMode = false;
      });
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(error.toString().replaceFirst('Exception: ', ''))),
      );
    } finally {
      if (mounted) setState(() => merging = false);
    }
  }

  Future<void> mergeSectionOption(_FilterOption option) async {
    final targetFilters = Map<String, String?>.from(widget.currentFilters)
      ..remove('q')
      ..remove('qMode');
    List<_FilterOption> available;
    try {
      final response = await api.getQuery('/api/members/filter-options', {
        ...targetFilters,
        'field': 'section',
        'q': '',
        'limit': '160',
      });
      available = List<Map<String, dynamic>>.from(
        (response['items'] as List? ?? const [])
            .map((item) => Map<String, dynamic>.from(item)),
      ).map(_FilterOption.fromMap).toList();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.toString())),
      );
      return;
    }
    if (!mounted) return;
    final targets = available
        .where((item) => item.label.trim() != option.label.trim())
        .toList();
    if (targets.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Merge करने के लिए दूसरा अनुभाग नहीं मिला।')),
      );
      return;
    }
    final next = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text('“${option.label}” को किसमें merge करें?'),
        children: [
          for (final target in targets)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialogContext, target.label),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.merge_rounded, color: green),
                title: Text(target.label,
                    style: const TextStyle(
                        color: navy, fontWeight: FontWeight.w900)),
                subtitle: Text('${target.count} मतदाता'),
              ),
            ),
          const Divider(height: 1),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('रद्द करें'),
          ),
        ],
      ),
    );
    if (next == null || next.isEmpty || next == option.label || !mounted) {
      return;
    }
    const allowed = {
      'assemblyNumber',
      'assemblyName',
      'gramPanchayat',
      'village',
      'partNumber',
      'sectionNumber',
      'sectionName'
    };
    final source = <String, String>{};
    for (final entry in widget.currentFilters.entries) {
      final value = entry.value?.trim() ?? '';
      if (allowed.contains(entry.key) && value.isNotEmpty) {
        source[entry.key] = value;
      }
    }
    source.addAll(option.filters);
    try {
      final preview = await api.post('/api/members/bulk-location-correction', {
        'dryRun': true,
        'source': source,
        'updates': {'sectionName': next},
      });
      if (!mounted) return;
      final count = (preview['matched'] as num?)?.toInt() ?? 0;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Merge confirm करें?'),
          content: Text(
              '$count voters में “${option.label}” को “$next” किया जाएगा। यह बदलाव filters, booth hierarchy और family pages में भी लागू होगा।'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('रद्द करें'),
            ),
            FilledButton(
              onPressed:
                  count == 0 ? null : () => Navigator.pop(dialogContext, true),
              child: const Text('Merge करें'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      final result = await api.post('/api/members/bulk-location-correction', {
        'dryRun': false,
        'source': source,
        'updates': {'sectionName': next},
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content:
            Text('${result['updated'] ?? 0} voters का अनुभाग merge हो गया।'),
      ));
      setState(() {});
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(error.toString().replaceFirst('Exception: ', '')),
      ));
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        titlePadding: const EdgeInsets.fromLTRB(20, 18, 12, 8),
        contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        title: Row(children: [
          Expanded(
            child: Text('${widget.title} चुनें',
                style:
                    const TextStyle(color: navy, fontWeight: FontWeight.w900)),
          ),
          if (widget.field == 'section' && api.user?['role'] == 'admin')
            TextButton.icon(
              onPressed: merging
                  ? null
                  : () => setState(() {
                        mergeMode = !mergeMode;
                        selectedForMerge.clear();
                      }),
              icon: Icon(mergeMode ? Icons.close_rounded : Icons.merge_rounded),
              label: Text(mergeMode ? 'बंद करें' : 'Merge'),
            ),
          IconButton(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close_rounded),
          ),
        ]),
        content: SizedBox(
          width: 540,
          height: MediaQuery.sizeOf(context).height * .72,
          child: Column(children: [
            TextField(
              controller: search,
              autofocus: true,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search_rounded),
                hintText: '${widget.title} search करें...',
                suffixIcon: VoiceMicSuffix(
                  controller: search,
                  onClear: () => setState(() {
                    _optionsFuture = _fetchOptions('');
                  }),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: FutureBuilder<Map<String, dynamic>>(
                future: _optionsFuture,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snapshot.hasError) {
                    return Center(
                      child: Text('${snapshot.error}',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.red)),
                    );
                  }
                  final options = List<Map<String, dynamic>>.from(
                    (snapshot.data?['items'] as List? ?? [])
                        .map((item) => Map<String, dynamic>.from(item)),
                  ).map(_FilterOption.fromMap).toList();
                  if (options.isEmpty) {
                    return const EmptyIllustration(
                      icon: Icons.search_off_rounded,
                      title: 'Matching option नहीं मिला',
                      subtitle:
                          'थोड़ा अलग शब्द type करें या manual filter use करें',
                    );
                  }
                  final selectedOptions = options
                      .where(
                          (option) => selectedForMerge.contains(option.label))
                      .toList();
                  final namesMatch = selectedOptions.length == 2 &&
                      _matchingSectionNames(
                        selectedOptions[0].label,
                        selectedOptions[1].label,
                      );
                  return Column(children: [
                    if (mergeMode)
                      Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: softBlue,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: border),
                        ),
                        child: Row(children: [
                          Expanded(
                            child: Text(
                              selectedOptions.length == 2 && !namesMatch
                                  ? 'नाम match नहीं करते'
                                  : '${selectedForMerge.length}/2 अनुभाग चुने गए',
                              style: TextStyle(
                                color:
                                    selectedOptions.length == 2 && !namesMatch
                                        ? Colors.red
                                        : navy,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                          if (merging)
                            const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          else
                            FilledButton.icon(
                              onPressed: namesMatch
                                  ? () => mergeSelectedSections(options)
                                  : null,
                              icon: const Icon(Icons.merge_rounded, size: 18),
                              label: const Text('Merge करें'),
                            ),
                        ]),
                      ),
                    Expanded(
                      child: ListView.separated(
                        itemCount: options.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (_, index) {
                          final option = options[index];
                          final selected =
                              selectedForMerge.contains(option.label);
                          void selectForMerge() {
                            if (selected) {
                              setState(
                                  () => selectedForMerge.remove(option.label));
                            } else if (selectedForMerge.length < 2) {
                              setState(
                                  () => selectedForMerge.add(option.label));
                            } else {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content:
                                      Text('Merge के लिए केवल 2 अनुभाग चुनें।'),
                                ),
                              );
                            }
                          }

                          return ListTile(
                            leading: mergeMode
                                ? Checkbox(
                                    value: selected,
                                    onChanged: merging
                                        ? null
                                        : (_) => selectForMerge(),
                                  )
                                : CircleAvatar(
                                    backgroundColor: softBlue,
                                    child: Text('${index + 1}',
                                        style: const TextStyle(
                                            color: blue,
                                            fontSize: 11,
                                            fontWeight: FontWeight.w900)),
                                  ),
                            title: Text(option.label,
                                style: const TextStyle(
                                    color: navy, fontWeight: FontWeight.w900)),
                            subtitle: Text('${option.count} मतदाता'),
                            trailing: mergeMode
                                ? null
                                : const Icon(Icons.chevron_right_rounded),
                            onTap: merging
                                ? null
                                : mergeMode
                                    ? selectForMerge
                                    : () => Navigator.pop(context, option),
                          );
                        },
                      ),
                    ),
                  ]);
                },
              ),
            ),
          ]),
        ),
      );
}

class _SearchFilter extends StatelessWidget {
  const _SearchFilter(
      {required this.controller,
      required this.label,
      required this.icon,
      required this.onChanged,
      this.onPick,
      this.enabled = true});
  final TextEditingController controller;
  final String label;
  final IconData icon;
  final ValueChanged<String> onChanged;
  final VoidCallback? onPick;
  final bool enabled;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 220,
        child: TextField(
          controller: controller,
          enabled: enabled,
          onChanged: onChanged,
          decoration: InputDecoration(
            labelText: label,
            prefixIcon: Icon(icon, size: 20),
            suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
              if (onPick != null)
                IconButton(
                  tooltip: 'List से चुनें',
                  onPressed: onPick,
                  icon: const Icon(Icons.list_alt_rounded, size: 18),
                ),
              if (controller.text.isNotEmpty)
                IconButton(
                  tooltip: 'साफ करें',
                  onPressed: () {
                    controller.clear();
                    onChanged('');
                  },
                  icon: const Icon(Icons.close, size: 18),
                ),
            ]),
          ),
        ),
      );
}

class _FilterDropdown extends StatelessWidget {
  const _FilterDropdown({
    required this.label,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final String label;
  final String value;
  final Map<String, String> items;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 180,
        child: DropdownButtonFormField<String>(
          key: ValueKey('$label-$value'),
          value: value,
          decoration: InputDecoration(labelText: label),
          items: items.entries
              .map((entry) =>
                  DropdownMenuItem(value: entry.key, child: Text(entry.value)))
              .toList(),
          onChanged: (next) => onChanged(next ?? ''),
        ),
      );
}

class _PrintOptions {
  const _PrintOptions({
    required this.fields,
    required this.columns,
    required this.photo,
    required this.paperSize,
    required this.orientation,
  });

  final Set<String> fields;
  final int columns;
  final bool photo;
  final String paperSize;
  final String orientation;
}

class _LocationCorrectionDialog extends StatefulWidget {
  const _LocationCorrectionDialog();

  @override
  State<_LocationCorrectionDialog> createState() =>
      _LocationCorrectionDialogState();
}

class _LocationCorrectionDialogState extends State<_LocationCorrectionDialog> {
  final smartQuery = TextEditingController();
  final sourceAssemblyNumber = TextEditingController();
  final sourceAssemblyName = TextEditingController();
  final sourceGramPanchayat = TextEditingController();
  final sourceVillage = TextEditingController();
  final sourcePartNumber = TextEditingController();
  final sourceSectionNumber = TextEditingController();
  final sourceSectionName = TextEditingController();

  final newAssemblyNumber = TextEditingController();
  final newAssemblyName = TextEditingController();
  final newGramPanchayat = TextEditingController();
  final newVillage = TextEditingController();
  final newPartNumber = TextEditingController();
  final newTehsil = TextEditingController();
  final newSectionNumber = TextEditingController();
  final newSectionName = TextEditingController();

  bool loading = false;
  bool advancedMode = false;
  Timer? previewDebounce;
  int? matched;
  List<Map<String, dynamic>> sample = const [];
  String? error;

  Map<String, String> get source => {
        if (!advancedMode) 'smartQuery': smartQuery.text.trim(),
        'assemblyNumber': sourceAssemblyNumber.text.trim(),
        'assemblyName': sourceAssemblyName.text.trim(),
        'gramPanchayat': sourceGramPanchayat.text.trim(),
        'village': sourceVillage.text.trim(),
        'partNumber': sourcePartNumber.text.trim(),
        'sectionNumber': sourceSectionNumber.text.trim(),
        'sectionName': sourceSectionName.text.trim(),
      }..removeWhere((_, value) => value.isEmpty);

  Map<String, String> get updates => {
        'assemblyNumber': newAssemblyNumber.text.trim(),
        'assemblyName': newAssemblyName.text.trim(),
        'gramPanchayat': newGramPanchayat.text.trim(),
        'village': newVillage.text.trim(),
        'partNumber': newPartNumber.text.trim(),
        'tehsil': newTehsil.text.trim(),
        'sectionNumber': newSectionNumber.text.trim(),
        'sectionName': newSectionName.text.trim(),
      }..removeWhere((_, value) => value.isEmpty);

  bool get validSource {
    final hasLocationKey = sourceVillage.text.trim().isNotEmpty ||
        sourceSectionName.text.trim().isNotEmpty;
    return advancedMode
        ? hasLocationKey && source.length >= 2
        : smartQuery.text.trim().length >= 2 ||
            (hasLocationKey && source.length >= 2);
  }

  int get step {
    if (matched != null) return 3;
    if (updates.isNotEmpty && validSource) return 2;
    if (validSource) return 1;
    return 0;
  }

  void clearPreview() {
    matched = null;
    sample = const [];
  }

  void schedulePreview() {
    previewDebounce?.cancel();
    if (!validSource) return;
    previewDebounce = Timer(const Duration(milliseconds: 550), () {
      if (mounted) preview(silent: true);
    });
  }

  Future<void> chooseSourceFromDatabase() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final res = await api.getQuery('/api/members/location-groups', {
        'limit': '300',
      });
      final items = List<Map<String, dynamic>>.from(
        (res['items'] as List? ?? const []).map(
          (item) => Map<String, dynamic>.from(item),
        ),
      );
      if (!mounted) return;
      final selected = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (_) => _LocationGroupPicker(items: items),
      );
      if (selected == null) return;
      final key = Map<String, dynamic>.from(selected['key'] as Map? ?? {});
      setState(() {
        advancedMode = true;
        sourceAssemblyNumber.text = "${key['assemblyNumber'] ?? ''}";
        sourceAssemblyName.text = "${key['assemblyName'] ?? ''}";
        sourceGramPanchayat.text = "${key['gramPanchayat'] ?? ''}";
        sourceVillage.text = "${key['village'] ?? ''}";
        sourcePartNumber.text = "${key['partNumber'] ?? ''}";
        sourceSectionNumber.text = "${key['sectionNumber'] ?? ''}";
        sourceSectionName.text = "${key['sectionName'] ?? ''}";
        newAssemblyNumber.text = sourceAssemblyNumber.text;
        newAssemblyName.text = sourceAssemblyName.text;
        newGramPanchayat.text = sourceGramPanchayat.text;
        newVillage.text = sourceVillage.text;
        newPartNumber.text = sourcePartNumber.text;
        newSectionNumber.text = sourceSectionNumber.text;
        newSectionName.text = sourceSectionName.text;
        clearPreview();
      });
    } catch (e) {
      setState(() => error = '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> preview({bool silent = false}) async {
    if (!validSource) {
      if (!silent) {
        setState(() => error = advancedMode
            ? 'Source में गाँव या अनुभाग के साथ विधानसभा/पंचायत/भाग में से एक और value भरें।'
            : 'Old/wrong info me kam se kam 2 letters likhein, jaise sahara bheeta ya Hier.');
      }
      return;
    }
    setState(() {
      loading = true;
      error = null;
      matched = null;
      sample = const [];
    });
    try {
      final res = await api.post('/api/members/bulk-location-correction', {
        'dryRun': true,
        'source': source,
        'updates': updates,
      });
      setState(() {
        matched = res['matched'] as int? ?? 0;
        sample = List<Map<String, dynamic>>.from(
          (res['sample'] as List? ?? const []).map(
            (item) => Map<String, dynamic>.from(item),
          ),
        );
      });
    } catch (e) {
      setState(() => error = '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> apply() async {
    if ((matched ?? 0) < 1) return;
    if (updates.isEmpty) {
      setState(
          () => error = 'Correct location me kam se kam ek field bharein.');
      return;
    }
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Correction apply karein?'),
        content: Text(
            '$matched voters update honge. Same value fields ignore honge, blank new fields old value rakhenge.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Apply')),
        ],
      ),
    );
    if (confirm != true) return;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final res = await api.post('/api/members/bulk-location-correction', {
        'dryRun': false,
        'source': source,
        'updates': updates,
      });
      if (!mounted) return;
      Navigator.pop(context, true);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(res['noChange'] == true
            ? 'Koi naya badlav nahi mila.'
            : "${res['updated'] ?? 0} voters ki location update ho gayi."),
      ));
    } catch (e) {
      setState(() => error = '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  void dispose() {
    for (final controller in [
      smartQuery,
      sourceAssemblyNumber,
      sourceAssemblyName,
      sourceGramPanchayat,
      sourceVillage,
      sourcePartNumber,
      sourceSectionNumber,
      sourceSectionName,
      newAssemblyNumber,
      newAssemblyName,
      newGramPanchayat,
      newVillage,
      newPartNumber,
      newTehsil,
      newSectionNumber,
      newSectionName,
    ]) {
      controller.dispose();
    }
    previewDebounce?.cancel();
    super.dispose();
  }

  Widget input(TextEditingController controller, String label, IconData icon,
          {String? hint, bool sourceField = false}) =>
      TextField(
        controller: controller,
        onChanged: (_) => setState(() {
          clearPreview();
          if (sourceField && !advancedMode) schedulePreview();
        }),
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          prefixIcon: Icon(icon),
          filled: true,
          fillColor: const Color(0xfff7f9ff),
        ),
      );

  Widget stepPill(int number, String label) {
    final active = step >= number;
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: active ? blue : const Color(0xffeef3ff),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(children: [
          Text('$number',
              style: TextStyle(
                  color: active ? Colors.white : navy,
                  fontWeight: FontWeight.w900)),
          const SizedBox(height: 2),
          Text(label,
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: active ? Colors.white : muted,
                  fontSize: 11,
                  fontWeight: FontWeight.w800)),
        ]),
      ),
    );
  }

  Widget card(
          {required String title,
          required IconData icon,
          required Widget child,
          String? subtitle,
          Color color = blue}) =>
      Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        margin: const EdgeInsets.only(bottom: 14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: border),
          boxShadow: const [
            BoxShadow(
                color: Color(0x0c071b4b), blurRadius: 18, offset: Offset(0, 8))
          ],
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            CircleAvatar(
                backgroundColor: color.withValues(alpha: .10),
                child: Icon(icon, color: color)),
            const SizedBox(width: 12),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(title,
                      style: const TextStyle(
                          color: navy,
                          fontSize: 18,
                          fontWeight: FontWeight.w900)),
                  if (subtitle != null) ...[
                    const SizedBox(height: 3),
                    Text(subtitle,
                        style: const TextStyle(
                            color: muted,
                            fontSize: 12,
                            fontWeight: FontWeight.w700)),
                  ],
                ])),
          ]),
          const SizedBox(height: 14),
          child,
        ]),
      );

  Widget comparisonTable() {
    const labels = {
      'assemblyNumber': 'Assembly number',
      'assemblyName': 'Assembly name',
      'gramPanchayat': 'Gram panchayat',
      'village': 'Village',
      'partNumber': 'Part / Booth',
      'sectionNumber': 'Section number',
      'sectionName': 'Section / Mohalla',
      'tehsil': 'Tehsil',
    };
    String oldValue(String key) => source[key] ?? 'Blank';
    String newValue(String key) => updates[key] ?? oldValue(key);
    final rows = labels.entries
        .where((entry) =>
            updates.containsKey(entry.key) || source.containsKey(entry.key))
        .toList();
    if (rows.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('Old vs New preview',
          style: TextStyle(color: navy, fontWeight: FontWeight.w900)),
      const SizedBox(height: 8),
      ...rows.map((entry) {
        final oldText = oldValue(entry.key);
        final newText = newValue(entry.key);
        final changed = oldText != newText;
        return Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: changed ? const Color(0xfff0fff6) : const Color(0xfff7f9ff),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
                color: changed ? green.withValues(alpha: .25) : border),
          ),
          child: Row(children: [
            Expanded(
                child: Text(entry.value,
                    style: const TextStyle(
                        color: navy, fontWeight: FontWeight.w900))),
            Expanded(
                child: Text(oldText,
                    style: const TextStyle(
                        color: muted, fontWeight: FontWeight.w700))),
            const Icon(Icons.arrow_forward_rounded, color: muted, size: 18),
            Expanded(
                child: Text(newText,
                    style: TextStyle(
                        color: changed ? green : muted,
                        fontWeight: FontWeight.w900))),
          ]),
        );
      }),
    ]);
  }

  Widget samplePreview() {
    if (matched == null) {
      return const Text(
          'Preview dabane par matched voters, sample aur current values yahan dikhenge.',
          style: TextStyle(color: muted, fontWeight: FontWeight.w700));
    }
    final currentVillages = sample
        .map((v) => "${v['village'] ?? ''}".trim())
        .where((v) => v.isNotEmpty)
        .toSet()
        .take(4)
        .join(', ');
    final currentPanchayats = sample
        .map((v) => "${v['gramPanchayat'] ?? ''}".trim())
        .where((v) => v.isNotEmpty)
        .toSet()
        .take(4)
        .join(', ');
    final currentParts = sample
        .map((v) => "${v['partNumber'] ?? ''}".trim())
        .where((v) => v.isNotEmpty)
        .toSet()
        .take(4)
        .join(', ');
    final currentSections = sample
        .map((v) => "${v['sectionName'] ?? ''}".trim())
        .where((v) => v.isNotEmpty)
        .toSet()
        .take(4)
        .join(', ');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: softBlue,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: blue.withValues(alpha: .18))),
        child: Text('$matched voters found',
            style: const TextStyle(
                color: navy, fontSize: 20, fontWeight: FontWeight.w900)),
      ),
      const SizedBox(height: 10),
      if (sample.isNotEmpty) ...[
        Wrap(spacing: 8, runSpacing: 8, children: [
          Chip(
              label: Text(
                  "Village: ${currentVillages.isEmpty ? 'Blank' : currentVillages}")),
          Chip(
              label: Text(
                  "Panchayat: ${currentPanchayats.isEmpty ? 'Blank' : currentPanchayats}")),
          Chip(
              label: Text(
                  "Part: ${currentParts.isEmpty ? 'Blank' : currentParts}")),
          Chip(
              label: Text(
                  "Section: ${currentSections.isEmpty ? 'Blank' : currentSections}")),
        ]),
        const SizedBox(height: 10),
        ...sample.take(5).map((voter) => Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                  color: const Color(0xfff7f9ff),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: border)),
              child: Row(children: [
                const CircleAvatar(
                    backgroundColor: softBlue,
                    child: Icon(Icons.person_rounded, color: blue)),
                const SizedBox(width: 10),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text("${voter['name'] ?? '-'}",
                          style: const TextStyle(
                              color: navy, fontWeight: FontWeight.w900)),
                      Text(
                          "EPIC ${voter['voterId'] ?? '-'} • घर ${voter['houseNumber'] ?? '-'}",
                          style: const TextStyle(color: muted, fontSize: 12)),
                    ])),
              ]),
            )),
      ],
      if (source.length < 3)
        Container(
          margin: const EdgeInsets.only(top: 8),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
              color: const Color(0xfffff7ed),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: orange.withValues(alpha: .28))),
          child: const Text(
              'Warning: Village alone is not unique. If result is large, add panchayat/part/assembly too.',
              style: TextStyle(color: navy, fontWeight: FontWeight.w800)),
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) => Dialog.fullscreen(
        child: Scaffold(
          backgroundColor: bg,
          appBar: AppBar(
            title: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Location Master + Bulk Correction'),
                  SizedBox(height: 2),
                  Text('Safely fix wrong OCR location',
                      style: TextStyle(color: muted, fontSize: 12)),
                ]),
            actions: [
              IconButton(
                  onPressed:
                      loading ? null : () => Navigator.pop(context, false),
                  icon: const Icon(Icons.close_rounded))
            ],
          ),
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 110),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                          gradient: const LinearGradient(
                              colors: [Color(0xff1457f5), Color(0xff2188ff)]),
                          borderRadius: BorderRadius.circular(24)),
                      child: const Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.location_on_rounded,
                                color: Colors.white, size: 34),
                            SizedBox(height: 10),
                            Text('Village alone is not unique',
                                style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 20,
                                    fontWeight: FontWeight.w900)),
                            SizedBox(height: 6),
                            Text(
                                'Best key = Assembly + Village + Part + Section/Mohalla',
                                style: TextStyle(
                                    color: Colors.white70,
                                    fontWeight: FontWeight.w700)),
                          ]),
                    ),
                    const SizedBox(height: 12),
                    Row(children: [
                      stepPill(1, 'Old info'),
                      const SizedBox(width: 8),
                      stepPill(2, 'Correct'),
                      const SizedBox(width: 8),
                      stepPill(3, 'Preview')
                    ]),
                    const SizedBox(height: 14),
                    card(
                      title: '1. Search old / wrong info',
                      subtitle: 'Example: sahara bheeta, Hier, bheeta 47',
                      icon: Icons.search_rounded,
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SegmentedButton<bool>(
                              segments: const [
                                ButtonSegment(
                                    value: false,
                                    icon: Icon(Icons.auto_fix_high_rounded),
                                    label: Text('Smart Fix')),
                                ButtonSegment(
                                    value: true,
                                    icon: Icon(Icons.vpn_key_rounded),
                                    label: Text('Safe Key')),
                              ],
                              selected: {advancedMode},
                              onSelectionChanged: (value) => setState(() {
                                advancedMode = value.first;
                                error = null;
                                clearPreview();
                              }),
                            ),
                            const SizedBox(height: 12),
                            if (!advancedMode)
                              input(smartQuery, 'Old search text',
                                  Icons.search_rounded,
                                  hint: 'sahara bheeta / Hier / bheeta',
                                  sourceField: true)
                            else ...[
                              SizedBox(
                                  width: double.infinity,
                                  child: FilledButton.icon(
                                      onPressed: loading
                                          ? null
                                          : chooseSourceFromDatabase,
                                      icon: const Icon(Icons.dataset_rounded),
                                      label: const Text(
                                          'Choose location from database'))),
                              const SizedBox(height: 12),
                              input(sourceAssemblyNumber, 'Assembly number',
                                  Icons.account_balance_outlined,
                                  sourceField: true),
                              const SizedBox(height: 10),
                              input(sourceGramPanchayat, 'Gram panchayat',
                                  Icons.holiday_village_outlined,
                                  sourceField: true),
                              const SizedBox(height: 10),
                              input(sourceVillage, 'Village / OCR text *',
                                  Icons.location_city_rounded,
                                  sourceField: true),
                              const SizedBox(height: 10),
                              input(sourcePartNumber, 'Part / Booth',
                                  Icons.how_to_vote_rounded,
                                  sourceField: true),
                              const SizedBox(height: 10),
                              input(sourceSectionNumber, 'Section number',
                                  Icons.format_list_numbered_rounded,
                                  sourceField: true),
                              const SizedBox(height: 10),
                              input(sourceSectionName, 'Section / Mohalla name',
                                  Icons.location_on_outlined,
                                  sourceField: true),
                              const SizedBox(height: 10),
                              input(sourceAssemblyName, 'Assembly name',
                                  Icons.account_balance_rounded,
                                  sourceField: true),
                            ],
                          ]),
                    ),
                    card(
                      title: '2. Fill correct information',
                      subtitle:
                          'Fill only fields you want to change/add. Same value is allowed.',
                      icon: Icons.edit_location_alt_rounded,
                      color: green,
                      child: Column(children: [
                        input(newGramPanchayat, 'New gram panchayat',
                            Icons.holiday_village_outlined),
                        const SizedBox(height: 10),
                        input(newVillage, 'New village',
                            Icons.location_city_rounded),
                        const SizedBox(height: 10),
                        input(newPartNumber, 'New part / booth',
                            Icons.how_to_vote_rounded),
                        const SizedBox(height: 10),
                        input(newSectionNumber, 'New section number',
                            Icons.format_list_numbered_rounded),
                        const SizedBox(height: 10),
                        input(newSectionName, 'New section / Mohalla name',
                            Icons.location_on_outlined),
                        const SizedBox(height: 10),
                        input(newTehsil, 'New tehsil / block',
                            Icons.apartment_rounded),
                        const SizedBox(height: 10),
                        input(newAssemblyNumber, 'New assembly number',
                            Icons.account_balance_outlined),
                        const SizedBox(height: 10),
                        input(newAssemblyName, 'New assembly name',
                            Icons.account_balance_rounded),
                        const SizedBox(height: 14),
                        comparisonTable(),
                      ]),
                    ),
                    if (error != null)
                      Container(
                        width: double.infinity,
                        margin: const EdgeInsets.only(bottom: 14),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                            color: const Color(0xfffff1f2),
                            borderRadius: BorderRadius.circular(16),
                            border:
                                Border.all(color: rose.withValues(alpha: .22))),
                        child: Text(error!,
                            style: const TextStyle(
                                color: rose, fontWeight: FontWeight.w900)),
                      ),
                    card(
                        title: '3. Preview affected voters',
                        subtitle: 'Check count and sample before Apply.',
                        icon: Icons.visibility_rounded,
                        color: purple,
                        child: samplePreview()),
                  ]),
            ),
          ),
          bottomNavigationBar: SafeArea(
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
              decoration: const BoxDecoration(color: Colors.white, boxShadow: [
                BoxShadow(
                    color: Color(0x14071b4b),
                    blurRadius: 18,
                    offset: Offset(0, -8))
              ]),
              child: Row(children: [
                Expanded(
                    child: OutlinedButton.icon(
                        onPressed: loading ? null : () => preview(),
                        icon: loading
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.visibility_outlined),
                        label: const Text('Preview'))),
                const SizedBox(width: 10),
                Expanded(
                    child: FilledButton.icon(
                        onPressed: loading || matched == null || matched == 0
                            ? null
                            : apply,
                        icon: const Icon(Icons.done_all_rounded),
                        label: const Text('Apply correction'))),
              ]),
            ),
          ),
        ),
      );
}

class _LocationGroupPicker extends StatefulWidget {
  const _LocationGroupPicker({required this.items});
  final List<Map<String, dynamic>> items;

  @override
  State<_LocationGroupPicker> createState() => _LocationGroupPickerState();
}

class _LocationGroupPickerState extends State<_LocationGroupPicker> {
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _searchCtrl.text.trim().toLowerCase();
    final items = widget.items.where((item) {
      final label = "${item['label'] ?? ''}".toLowerCase();
      return query.isEmpty || label.contains(query);
    }).toList();
    return AlertDialog(
      title: const Text('Choose source location'),
      content: SizedBox(
        width: 620,
        height: 560,
        child: Column(children: [
          TextField(
            controller: _searchCtrl,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search_rounded),
              hintText: 'Search village, panchayat, assembly or part...',
              suffixIcon: VoiceMicSuffix(
                controller: _searchCtrl,
                onChanged: (_) => setState(() {}),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: items.isEmpty
                ? const Center(child: Text('No location group found'))
                : ListView.separated(
                    itemCount: items.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (_, index) {
                      final item = items[index];
                      final count = item['count'] ?? 0;
                      return InkWell(
                        onTap: () => Navigator.pop(context, item),
                        borderRadius: BorderRadius.circular(16),
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: border)),
                          child: Row(children: [
                            const CircleAvatar(
                                backgroundColor: softBlue,
                                child: Icon(Icons.location_on_rounded,
                                    color: blue)),
                            const SizedBox(width: 12),
                            Expanded(
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                  Text("${item['label'] ?? '-'}",
                                      style: const TextStyle(
                                          color: navy,
                                          fontWeight: FontWeight.w900)),
                                  const SizedBox(height: 3),
                                  Text('$count voters',
                                      style: const TextStyle(
                                          color: muted, fontSize: 12)),
                                ])),
                            const Icon(Icons.chevron_right_rounded,
                                color: muted),
                          ]),
                        ),
                      );
                    },
                  ),
          ),
        ]),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('Close'))
      ],
    );
  }
}

class _PrintOptionsDialog extends StatefulWidget {
  const _PrintOptionsDialog({required this.selectedCount});
  final int selectedCount;

  @override
  State<_PrintOptionsDialog> createState() => _PrintOptionsDialogState();
}

class _PrintOptionsDialogState extends State<_PrintOptionsDialog> {
  static const availableFields = <String, String>{
    'name': 'Name',
    'voterId': 'EPIC',
    'mobile': 'Mobile',
    'altMobile': 'Alt mobile',
    'guardianName': 'Father / Husband',
    'relationType': 'Relation',
    'age': 'Age',
    'gender': 'Gender',
    'houseNumber': 'House No.',
    'address': 'Address',
    'village': 'Village',
    'gramPanchayat': 'Gram Panchayat',
    'tehsil': 'Tehsil',
    'municipality': 'Municipality',
    'caste': 'Caste',
    'subCaste': 'Sub caste',
    'occupation': 'Occupation',
    'education': 'Education',
    'organizationPost': 'Org Post',
    'supportLevel': 'Support',
    'assembly': 'Assembly',
    'partNumber': 'Part / Booth',
    'section': 'Section',
    'booth': 'Booth',
    'ward': 'Ward',
  };

  static const fieldCategories = <String, List<String>>{
    'identity': [
      'name',
      'voterId',
      'guardianName',
      'relationType',
      'age',
      'gender'
    ],
    'contact': ['mobile', 'altMobile', 'address', 'houseNumber'],
    'location': [
      'village',
      'gramPanchayat',
      'tehsil',
      'municipality',
      'assembly',
      'partNumber',
      'section',
      'booth',
      'ward'
    ],
    'profile': [
      'caste',
      'subCaste',
      'occupation',
      'education',
      'organizationPost',
      'supportLevel'
    ],
  };

  static const fieldCategoryLabels = <String, String>{
    'identity': 'Identity',
    'contact': 'Contact',
    'location': 'Location',
    'profile': 'Profile',
  };

  final selectedFields = <String>{
    'name',
    'voterId',
    'guardianName',
    'mobile',
    'houseNumber',
    'village',
    'gramPanchayat',
    'section',
  };
  int columns = 2;
  bool photo = true;
  String paperSize = 'A4';
  String orientation = 'portrait';
  String fieldCategory = 'identity';

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.selectedCount > 0
            ? 'Print ${widget.selectedCount} selected voters'
            : 'Print filtered voters'),
        content: SizedBox(
          width: 650,
          child: SingleChildScrollView(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Printed details',
                  style: TextStyle(fontWeight: FontWeight.w900, color: navy)),
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: fieldCategoryLabels.entries
                      .map((entry) => Padding(
                            padding: const EdgeInsets.only(right: 7),
                            child: ChoiceChip(
                              label: Text(entry.value),
                              selected: fieldCategory == entry.key,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) =>
                                  setState(() => fieldCategory = entry.key),
                            ),
                          ))
                      .toList(),
                ),
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xfff7f9fd),
                  border: Border.all(color: border),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: (fieldCategories[fieldCategory] ?? const <String>[])
                      .map((field) => FilterChip(
                            label: Text(availableFields[field] ?? field),
                            selected: selectedFields.contains(field),
                            visualDensity: VisualDensity.compact,
                            onSelected: (selected) => setState(() {
                              if (selected) {
                                selectedFields.add(field);
                              } else {
                                selectedFields.remove(field);
                              }
                            }),
                          ))
                      .toList(),
                ),
              ),
              const SizedBox(height: 8),
              Text('${selectedFields.length} fields selected',
                  style: const TextStyle(color: muted, fontSize: 12)),
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: selectedFields
                      .take(6)
                      .map((field) => Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: InputChip(
                              label: Text(availableFields[field] ?? field),
                              visualDensity: VisualDensity.compact,
                              onDeleted: () =>
                                  setState(() => selectedFields.remove(field)),
                            ),
                          ))
                      .toList(),
                ),
              ),
              const Divider(height: 28),
              Wrap(spacing: 12, runSpacing: 12, children: [
                SizedBox(
                  width: 150,
                  child: DropdownButtonFormField<int>(
                    value: columns,
                    decoration: const InputDecoration(labelText: 'Cards / row'),
                    items: const [
                      DropdownMenuItem(value: 1, child: Text('1 card')),
                      DropdownMenuItem(value: 2, child: Text('2 cards')),
                      DropdownMenuItem(value: 3, child: Text('3 cards')),
                    ],
                    onChanged: (value) => setState(() => columns = value ?? 2),
                  ),
                ),
                SizedBox(
                  width: 140,
                  child: DropdownButtonFormField<String>(
                    value: paperSize,
                    decoration: const InputDecoration(labelText: 'Paper'),
                    items: const [
                      DropdownMenuItem(value: 'A4', child: Text('A4')),
                      DropdownMenuItem(value: 'A3', child: Text('A3')),
                      DropdownMenuItem(value: 'LETTER', child: Text('Letter')),
                    ],
                    onChanged: (value) =>
                        setState(() => paperSize = value ?? 'A4'),
                  ),
                ),
                SizedBox(
                  width: 160,
                  child: DropdownButtonFormField<String>(
                    value: orientation,
                    decoration: const InputDecoration(labelText: 'Direction'),
                    items: const [
                      DropdownMenuItem(
                          value: 'portrait', child: Text('Portrait')),
                      DropdownMenuItem(
                          value: 'landscape', child: Text('Landscape')),
                    ],
                    onChanged: (value) =>
                        setState(() => orientation = value ?? 'portrait'),
                  ),
                ),
                FilterChip(
                  avatar: const Icon(Icons.photo_outlined, size: 18),
                  label: const Text('Photo'),
                  selected: photo,
                  onSelected: (value) => setState(() => photo = value),
                ),
              ]),
            ]),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton.icon(
            onPressed: selectedFields.isEmpty
                ? null
                : () => Navigator.pop(
                      context,
                      _PrintOptions(
                        fields: Set.of(selectedFields),
                        columns: columns,
                        photo: photo,
                        paperSize: paperSize,
                        orientation: orientation,
                      ),
                    ),
            icon: const Icon(Icons.print),
            label: const Text('Print'),
          ),
        ],
      );
}

class _ExcelExportDialog extends StatefulWidget {
  const _ExcelExportDialog({
    required this.selectedCount,
    this.currentPageCount = 0,
    this.totalMatching = 0,
    required this.filterSummary,
  });

  final int selectedCount;
  final int currentPageCount;
  final int totalMatching;
  final String filterSummary;

  @override
  State<_ExcelExportDialog> createState() => _ExcelExportDialogState();
}

class _ExcelExportDialogState extends State<_ExcelExportDialog> {
  static const availableFields = <String, Map<String, String>>{
    'voterSerial': {'label': 'वि.स. क्रमांक (Serial)', 'cat': 'मुख्य'},
    'wardVoterSerial': {'label': 'वार्ड क्रमांक (Ward Serial)', 'cat': 'मुख्य'},
    'voterId': {'label': 'EPIC / वोटर आईडी', 'cat': 'मुख्य'},
    'name': {'label': 'मतदाता का नाम (Name)', 'cat': 'मुख्य'},
    'guardianName': {'label': 'पिता / पति का नाम (Guardian)', 'cat': 'व्यक्तिगत'},
    'relationType': {'label': 'संबंध (Relation)', 'cat': 'व्यक्तिगत'},
    'age': {'label': 'उम्र (Age)', 'cat': 'व्यक्तिगत'},
    'gender': {'label': 'लिंग (Gender)', 'cat': 'व्यक्तिगत'},
    'mobile': {'label': 'मोबाइल नंबर (Mobile)', 'cat': 'संपर्क'},
    'altMobile': {'label': 'वैकल्पिक मोबाइल', 'cat': 'संपर्क'},
    'houseNumber': {'label': 'मकान संख्या (House No)', 'cat': 'पता'},
    'village': {'label': 'गाँव / मजरा (Village)', 'cat': 'पता'},
    'wardNumber': {'label': 'वार्ड संख्या (Ward No)', 'cat': 'पता'},
    'partNumber': {'label': 'भाग संख्या (Part/Booth)', 'cat': 'पता'},
    'gramPanchayat': {'label': 'ग्राम पंचायत (Panchayat)', 'cat': 'पता'},
    'tehsil': {'label': 'तहसील / समिति', 'cat': 'पता'},
    'municipality': {'label': 'नगर पालिका', 'cat': 'पता'},
    'caste': {'label': 'जाति (Caste)', 'cat': 'विवरण'},
    'subCaste': {'label': 'उपजाति (Sub-Caste)', 'cat': 'विवरण'},
    'occupation': {'label': 'व्यवसाय (Occupation)', 'cat': 'विवरण'},
    'education': {'label': 'शिक्षा (Education)', 'cat': 'विवरण'},
    'organizationPost': {'label': 'संगठन पद (Post)', 'cat': 'विवरण'},
    'supportLevel': {'label': 'समर्थन स्तर (Support)', 'cat': 'राजनीतिक'},
    'partyPreference': {'label': 'पार्टी रुझान (Party)', 'cat': 'राजनीतिक'},
    'isFavorite': {'label': 'पसंदीदा (⭐ Favorite)', 'cat': 'राजनीतिक'},
    'favoriteRating': {'label': 'स्टार रेटिंग (Rating)', 'cat': 'राजनीतिक'},
    'sectionName': {'label': 'अनुभाग (Section)', 'cat': 'पता'},
    'address': {'label': 'पता (Address)', 'cat': 'पता'},
  };

  static const defaultSelected = <String>{
    'voterSerial',
    'wardVoterSerial',
    'voterId',
    'name',
    'guardianName',
    'relationType',
    'age',
    'gender',
    'houseNumber',
    'village',
    'wardNumber',
    'partNumber',
    'gramPanchayat',
    'mobile',
    'caste',
    'supportLevel',
    'partyPreference',
  };

  late final Set<String> selectedFields;
  String currentCat = 'सभी';
  late String exportScope;

  @override
  void initState() {
    super.initState();
    selectedFields = Set<String>.from(defaultSelected);
    // Default to exporting ALL matching records when 0 or full page (50) is selected
    exportScope = (widget.selectedCount > 0 && widget.selectedCount < 50)
        ? 'selected_only'
        : 'all_filtered';
  }

  @override
  Widget build(BuildContext context) {
    final categories = ['सभी', 'मुख्य', 'व्यक्तिगत', 'संपर्क', 'पता', 'विवरण', 'राजनीतिक'];
    final displayedEntries = availableFields.entries.where((e) {
      if (currentCat == 'सभी') return true;
      return e.value['cat'] == currentCat;
    }).toList();

    return AlertDialog(
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: const Color(0xff16a34a).withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Icon(Icons.table_view_rounded, color: Color(0xff16a34a), size: 24),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.selectedCount > 0
                      ? 'चयनित ${widget.selectedCount} मतदाताओं का Excel'
                      : 'मतदाता सूची Excel डाउनलोड (.xlsx)',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                ),
                Text(
                  widget.filterSummary,
                  style: const TextStyle(fontSize: 11, color: muted, fontWeight: FontWeight.normal),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 650,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.selectedCount > 0 || widget.currentPageCount > 0) ...[
                Container(
                  padding: const EdgeInsets.all(10),
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xfff0fdf4),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xffbbf7d0)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'निर्यात का दायरा (Export Scope):',
                        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12, color: navy),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          ChoiceChip(
                            label: Text(
                              '📊 संपूर्ण फ़िल्टर सूची (${widget.totalMatching > 0 ? "${widget.totalMatching} " : "सभी "}मतदाता)',
                            ),
                            selected: exportScope == 'all_filtered',
                            selectedColor: const Color(0xffdcfce7),
                            onSelected: (_) => setState(() => exportScope = 'all_filtered'),
                          ),
                          if (widget.currentPageCount > 0)
                            ChoiceChip(
                              label: Text('📄 केवल यह पेज (${widget.currentPageCount} मतदाता)'),
                              selected: exportScope == 'current_page',
                              selectedColor: const Color(0xffe0f2fe),
                              onSelected: (_) => setState(() => exportScope = 'current_page'),
                            ),
                          if (widget.selectedCount > 0)
                            ChoiceChip(
                              label: Text('☑️ केवल चयनित (${widget.selectedCount} मतदाता)'),
                              selected: exportScope == 'selected_only',
                              selectedColor: softBlue,
                              onSelected: (_) => setState(() => exportScope = 'selected_only'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'कॉलम चुनें (${selectedFields.length}/${availableFields.length}):',
                    style: const TextStyle(fontWeight: FontWeight.w700, color: navy, fontSize: 13),
                  ),
                  Wrap(
                    spacing: 4,
                    children: [
                      TextButton(
                        onPressed: () {
                          setState(() {
                            selectedFields.clear();
                            selectedFields.addAll(['name', 'mobile', 'partyPreference', 'wardNumber', 'voterSerial', 'gramPanchayat']);
                          });
                        },
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                        child: const Text('📱 केवल मोबाइल+पार्टी', style: TextStyle(fontWeight: FontWeight.bold)),
                      ),
                      TextButton(
                        onPressed: () {
                          setState(() {
                            if (selectedFields.length == availableFields.length) {
                              selectedFields.clear();
                              selectedFields.addAll(['name', 'voterId', 'voterSerial', 'wardNumber']);
                            } else {
                              selectedFields.addAll(availableFields.keys);
                            }
                          });
                        },
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                        child: Text(selectedFields.length == availableFields.length ? 'न्यूनतम रखें' : 'सभी चुनें'),
                      ),
                      TextButton(
                        onPressed: () {
                          setState(() {
                            selectedFields.clear();
                            selectedFields.addAll(defaultSelected);
                          });
                        },
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                        child: const Text('डिफ़ॉल्ट'),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: categories.map((cat) {
                    final isSel = currentCat == cat;
                    return Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(cat),
                        selected: isSel,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(() => currentCat = cat),
                      ),
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 10),
              Container(
                decoration: BoxDecoration(
                  color: const Color(0xfff8fafc),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: border),
                ),
                constraints: const BoxConstraints(maxHeight: 280),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: displayedEntries.length,
                  itemBuilder: (ctx, i) {
                    final entry = displayedEntries[i];
                    final key = entry.key;
                    final isChecked = selectedFields.contains(key);
                    return CheckboxListTile(
                      dense: true,
                      value: isChecked,
                      activeColor: const Color(0xff16a34a),
                      title: Text(entry.value['label'] ?? key, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                      subtitle: Text('श्रेणी: ${entry.value['cat']}', style: const TextStyle(fontSize: 10, color: muted)),
                      onChanged: (val) {
                        setState(() {
                          if (val == true) {
                            selectedFields.add(key);
                          } else {
                            if (selectedFields.length > 1) selectedFields.remove(key);
                          }
                        });
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('रद्द करें'),
        ),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: const Color(0xff16a34a),
            side: const BorderSide(color: Color(0xff16a34a)),
          ),
          onPressed: selectedFields.isEmpty
              ? null
              : () => Navigator.pop(context, {
                    'columns': selectedFields.toList(),
                    'action': 'share',
                    'scope': exportScope,
                  }),
          icon: const Icon(Icons.share_rounded, size: 18),
          label: const Text('शेयर करें'),
        ),
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: const Color(0xff16a34a)),
          onPressed: selectedFields.isEmpty
              ? null
              : () => Navigator.pop(context, {
                    'columns': selectedFields.toList(),
                    'action': 'download',
                    'scope': exportScope,
                  }),
          icon: const Icon(Icons.file_download_rounded),
          label: const Text('Excel डाउनलोड करें'),
        ),
      ],
    );
  }
}

class VoterTable extends StatelessWidget {
  const VoterTable({
    super.key,
    required this.items,
    required this.refresh,
    required this.onDeleteAll,
    required this.onDeleteSelected,
    required this.total,
    required this.page,
    required this.pages,
    required this.pageSize,
    required this.onPageChanged,
    required this.selectedIds,
    required this.onSelectionChanged,
    required this.onSelectPage,
  });

  final List<Map<String, dynamic>> items;
  final VoidCallback refresh;
  final VoidCallback onDeleteAll;
  final VoidCallback onDeleteSelected;
  final int total;
  final int page;
  final int pages;
  final int pageSize;
  final ValueChanged<int> onPageChanged;
  final Set<String> selectedIds;
  final void Function(String id, bool selected) onSelectionChanged;
  final void Function(Iterable<String> ids, bool selected) onSelectPage;

  @override
  Widget build(BuildContext context) {
    final mobile = MediaQuery.sizeOf(context).width < 700;
    final start = total == 0 ? 0 : ((page - 1) * pageSize) + 1;
    final end = ((page - 1) * pageSize) + items.length;
    final pageIds = items.map((item) => '${item['_id']}').toList();
    final allPageSelected =
        pageIds.isNotEmpty && pageIds.every(selectedIds.contains);
    void openProfile(Map<String, dynamic> voter) => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => VoterDetailPage(
              voter: voter,
              onChanged: refresh,
              voterList: items,
              currentIndex: items.indexOf(voter),
            ),
          ),
        );
    return SectionCard(
      title: 'मतदाता सूची ($start-$end / $total)',
      subtitle: selectedIds.isEmpty
          ? 'रिकॉर्ड खोलने के लिए card पर tap करें'
          : '${selectedIds.length} मतदाता चयनित',
      icon: Icons.groups_rounded,
      action: Wrap(spacing: 8, runSpacing: 8, children: [
        if (selectedIds.isNotEmpty) ...[
          FilledButton.icon(
            onPressed: onDeleteSelected,
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            icon: const Icon(Icons.delete_outline_rounded),
            label: const Text('Delete selected'),
          ),
          OutlinedButton.icon(
            onPressed: () => onSelectPage(selectedIds.toList(), false),
            icon: const Icon(Icons.close_rounded),
            label: const Text('Clear'),
          ),
        ],
        OutlinedButton.icon(
          onPressed: pageIds.isEmpty
              ? null
              : () => onSelectPage(pageIds, !allPageSelected),
          icon: const Icon(Icons.library_add_check_outlined),
          label: Text(
              allPageSelected ? 'इस पेज का चयन हटाएँ' : 'इस पेज के सभी चुनें'),
        ),
        if (api.user?['role'] == 'admin')
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
                foregroundColor: Colors.red,
                side: const BorderSide(color: Colors.red)),
            onPressed: onDeleteAll,
            icon: const Icon(Icons.delete_forever),
            label: const Text('सभी मतदाता हटाएं'),
          ),
      ]),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (mobile)
          items.isEmpty
              ? const EmptyIllustration(
                  icon: Icons.search_off_rounded,
                  title: 'कोई मतदाता नहीं मिला',
                  subtitle:
                      'नाम, पिता/पति का नाम, EPIC, मोबाइल या घर संख्या से खोजें',
                )
              : Column(
                  children: items
                      .asMap()
                      .entries
                      .map((entry) => _VoterRow(
                            index: ((page - 1) * pageSize) + entry.key,
                            member: entry.value,
                            selected:
                                selectedIds.contains('${entry.value['_id']}'),
                            onSelected: (selected) => onSelectionChanged(
                                '${entry.value['_id']}', selected),
                            selectionMode: selectedIds.isNotEmpty,
                            refresh: refresh,
                            voterList: items,
                            currentIndex: entry.key,
                          ))
                      .toList())
        else
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
                columns: const [
                  DataColumn(label: Text('फोटो')),
                  DataColumn(label: Text('नाम')),
                  DataColumn(label: Text('पिता / पति')),
                  DataColumn(label: Text('मोबाइल')),
                  DataColumn(label: Text('वोटर आईडी')),
                  DataColumn(label: Text('घर नं.')),
                  DataColumn(label: Text('गाँव')),
                  DataColumn(label: Text('समर्थन स्तर')),
                  DataColumn(label: Text('कार्रवाई')),
                ],
                rows: items
                    .map((m) => DataRow(
                          selected: selectedIds.contains('${m['_id']}'),
                          onSelectChanged: (selected) => onSelectionChanged(
                              '${m['_id']}', selected ?? false),
                          cells: [
                            DataCell(
                              _VoterPhoto(photo: m, radius: 20),
                              onTap: () => openProfile(m),
                            ),
                            DataCell(Text(m['name'] ?? '-'),
                                onTap: () => openProfile(m)),
                            DataCell(Text(m['guardianName'] ?? '-'),
                                onTap: () => openProfile(m)),
                            DataCell(
                                Row(mainAxisSize: MainAxisSize.min, children: [
                                  Text('${m['mobile'] ?? '-'}'),
                                  IconButton(
                                    tooltip: 'कॉल करें',
                                    onPressed: () => callNumber(
                                        context, '${m['mobile'] ?? ''}'),
                                    icon: const Icon(Icons.call,
                                        color: Colors.green),
                                  ),
                                ]),
                                onTap: () => openProfile(m)),
                            DataCell(Text('${m['voterId'] ?? '-'}'),
                                onTap: () => openProfile(m)),
                            DataCell(Text('${m['houseNumber'] ?? '-'}'),
                                onTap: () => openProfile(m)),
                            DataCell(Text('${m['village'] ?? '-'}'),
                                onTap: () => openProfile(m)),
                            DataCell(
                                Chip(
                                    label: Text(
                                        '${m['supportLevel'] ?? 'undecided'}')),
                                onTap: () => openProfile(m)),
                            DataCell(Row(children: [
                              IconButton(
                                  tooltip: 'देखें',
                                  onPressed: () => Navigator.push(
                                      context,
                                      MaterialPageRoute(
                                          builder: (_) => VoterDetailPage(
                                              voter: m, onChanged: refresh))),
                                  icon: const Icon(Icons.visibility,
                                      color: blue)),
                              IconButton(
                                  tooltip: 'संपादित करें',
                                  onPressed: () => Navigator.push(
                                      context,
                                      MaterialPageRoute(
                                          builder: (_) => VoterEditPage(
                                              voter: m,
                                              onSaved: refresh,
                                              voterList: items,
                                              currentIndex: items.indexOf(m)))),
                                  icon: const Icon(Icons.edit, color: blue)),
                              IconButton(
                                  tooltip: 'हटाएं',
                                  onPressed: () async {
                                    final id = '${m['_id']}';
                                    await api.delete('/api/members/$id');
                                    await OfflineVoterCache.removeByIds([id]);
                                    refresh();
                                  },
                                  icon: const Icon(Icons.delete_outline,
                                      color: Colors.red)),
                            ])),
                          ],
                        ))
                    .toList()),
          ),
        const SizedBox(height: 12),
        _PaginationBar(page: page, pages: pages, onChanged: onPageChanged),
      ]),
    );
  }
}

class _PaginationBar extends StatelessWidget {
  const _PaginationBar({
    required this.page,
    required this.pages,
    required this.onChanged,
  });

  final int page;
  final int pages;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    if (pages <= 1) return const SizedBox.shrink();
    final numbers = <int>{1, pages};
    for (var i = page - 2; i <= page + 2; i++) {
      if (i >= 1 && i <= pages) numbers.add(i);
    }
    final sorted = numbers.toList()..sort();

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        IconButton.outlined(
          tooltip: 'पिछला पृष्ठ',
          onPressed: page <= 1 ? null : () => onChanged(page - 1),
          icon: const Icon(Icons.chevron_left),
        ),
        const SizedBox(width: 6),
        for (var i = 0; i < sorted.length; i++) ...[
          if (i > 0 && sorted[i] - sorted[i - 1] > 1)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 6),
              child: Text('...', style: TextStyle(color: muted)),
            ),
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: SizedBox(
              width: 42,
              height: 38,
              child: sorted[i] == page
                  ? FilledButton(
                      onPressed: null,
                      style: FilledButton.styleFrom(
                        disabledBackgroundColor: blue,
                        disabledForegroundColor: Colors.white,
                      ),
                      child: Text('${sorted[i]}'),
                    )
                  : OutlinedButton(
                      onPressed: () => onChanged(sorted[i]),
                      child: Text('${sorted[i]}'),
                    ),
            ),
          ),
        ],
        IconButton.outlined(
          tooltip: 'अगला पृष्ठ',
          onPressed: page >= pages ? null : () => onChanged(page + 1),
          icon: const Icon(Icons.chevron_right),
        ),
      ]),
    );
  }
}

class _VoterRow extends StatelessWidget {
  const _VoterRow({
    required this.index,
    required this.member,
    required this.selected,
    required this.onSelected,
    required this.selectionMode,
    required this.refresh,
    required this.voterList,
    required this.currentIndex,
  });
  final int index;
  final Map<String, dynamic> member;
  final bool selected;
  final ValueChanged<bool> onSelected;
  final bool selectionMode;
  final VoidCallback refresh;
  final List<Map<String, dynamic>> voterList;
  final int currentIndex;

  @override
  Widget build(BuildContext context) {
    final name = '${member['name'] ?? '-'}';
    final isPersonal = member['contactType'] == 'personal';
    final epic = '${member['voterId'] ?? ''}'.trim();
    final identityText = isPersonal
        ? 'Personal contact'
        : epic.isEmpty
            ? 'EPIC not available'
            : 'EPIC: $epic';
    final guardian = '${member['guardianName'] ?? ''}'.trim();
    final mobile = '${member['mobile'] ?? ''}'.trim();
    final rawCaste = '${member['caste'] ?? ''}'.trim();
    final rawSubCaste = '${member['subCaste'] ?? ''}'.trim();
    final caste = rawSubCaste.isNotEmpty && rawSubCaste != rawCaste && rawSubCaste != 'सामान्य'
        ? '$rawCaste ($rawSubCaste)'
        : rawCaste;
    final house = '${member['houseNumber'] ?? '-'}';
    final place = [
      '${member['village'] ?? ''}'.trim(),
      '${member['gramPanchayat'] ?? ''}'.trim(),
    ].where((v) => v.isNotEmpty && v != '-').join(' · ');

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: selected ? const Color(0xfff0f6ff) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
              color: selected ? blue.withValues(alpha: .45) : border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () {
            if (selectionMode) {
              onSelected(!selected);
              return;
            }
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) =>
                    VoterDetailPage(voter: member, onChanged: refresh),
              ),
            );
          },
          onLongPress: () => onSelected(!selected),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Checkbox(
                  value: selected,
                  onChanged: (value) => onSelected(value ?? false),
                  visualDensity: VisualDensity.compact,
                ),
                _VoterPhoto(photo: member, radius: 24),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 3),
                            decoration: BoxDecoration(
                              color: softBlue,
                              borderRadius: BorderRadius.circular(9),
                            ),
                            child: Text('#${index + 1}',
                                style: const TextStyle(
                                    color: blue,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w900)),
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: navy,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w900)),
                          ),
                          if (caste.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: const Color(0xfffef3c7),
                                borderRadius: BorderRadius.circular(7),
                                border: Border.all(
                                    color: const Color(0xfff59e0b).withValues(alpha: 0.5)),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.people_alt_rounded,
                                      size: 11, color: Color(0xffb45309)),
                                  const SizedBox(width: 4),
                                  Text(
                                    caste,
                                    style: const TextStyle(
                                      color: Color(0xff92400e),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          if (member['_offlineDraft'] == true) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: const Color(0xfffef2f2),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: const Color(0xfff87171)),
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.hourglass_top_rounded,
                                      size: 10, color: Color(0xffdc2626)),
                                  SizedBox(width: 2),
                                  Text(
                                    'ड्राफ्ट ⏳',
                                    style: TextStyle(
                                      color: Color(0xffdc2626),
                                      fontSize: 10,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ]),
                        const SizedBox(height: 5),
                        Text(
                            guardian.isEmpty
                                ? 'पिता/पति: उपलब्ध नहीं'
                                : 'पिता/पति: $guardian',
                            style: const TextStyle(
                                color: navy,
                                fontSize: 12,
                                fontWeight: FontWeight.w800)),
                        const SizedBox(height: 4),
                        Row(children: [
                          Icon(
                            isPersonal
                                ? Icons.person_pin_circle_outlined
                                : Icons.badge_outlined,
                            size: 14,
                            color: isPersonal ? purple : muted,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(identityText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    color: isPersonal ? purple : muted,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800)),
                          ),
                        ]),
                        const SizedBox(height: 6),
                        Wrap(spacing: 6, runSpacing: 6, children: [
                          _InfoPill(Icons.home_rounded, 'घर $house'),
                          if (caste.isNotEmpty)
                            _InfoPill(Icons.groups_2_rounded, caste),
                          if (api.user?['role'] == 'admin' &&
                              member['verificationStatus'] == 'needs_review')
                            const _InfoPill(Icons.fact_check_outlined,
                                '\u091c\u093e\u0901\u091a \u0906\u0935\u0936\u094d\u092f\u0915'),
                          if (place.isNotEmpty)
                            _InfoPill(Icons.location_on_rounded, place),
                          if (mobile.isNotEmpty)
                            _InfoPill(Icons.phone_rounded, mobile),
                          if (member['updatedBy'] != null)
                            _InfoPill(
                              Icons.edit_note_rounded,
                              'संपादक: ${member['updatedBy'] is Map ? (member['updatedBy']['name'] ?? member['updatedBy']['username'] ?? '') : (member['updatedByName'] ?? '')}',
                            ),
                        ]),
                      ]),
                ),
                PopupMenuButton<String>(
                  onSelected: (action) async {
                    if (action == 'view') {
                      Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => VoterDetailPage(
                                  voter: member, onChanged: refresh)));
                    } else if (action == 'edit') {
                      Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => VoterEditPage(
                                  voter: member,
                                  onSaved: refresh,
                                  voterList: voterList,
                                  currentIndex: currentIndex)));
                    } else if (action == 'delete') {
                      final id = '${member['_id']}';
                      await api.delete('/api/members/$id');
                      await OfflineVoterCache.removeByIds([id]);
                      refresh();
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'view', child: Text('देखें')),
                    PopupMenuItem(value: 'edit', child: Text('संपादित करें')),
                    PopupMenuItem(value: 'delete', child: Text('हटाएं')),
                  ],
                ),
              ]),
              const SizedBox(height: 10),
              Row(children: [
                PartyPreferenceChip(
                  value: '${member['partyPreference'] ?? 'undecided'}',
                ),
                const Spacer(),
                GestureDetector(
                  onLongPress: () async {
                    final current = int.tryParse('${member['favoriteRating']}') ?? (member['isFavorite'] == true ? 1 : 0);
                    final chosen = await showModalBottomSheet<int>(
                      context: context,
                      backgroundColor: Colors.transparent,
                      builder: (ctx) => Container(
                        padding: const EdgeInsets.all(20),
                        decoration: const BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text('पसंदीदा रेटिंग (प्राथमिकता) चुनें',
                                style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
                            const SizedBox(height: 16),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                              children: [
                                OutlinedButton(
                                  onPressed: () => Navigator.pop(ctx, 0),
                                  child: const Text('हटाएं (0)'),
                                ),
                                for (int s = 1; s <= 3; s++)
                                  ElevatedButton.icon(
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: current == s ? orange : Colors.amber.shade50,
                                      foregroundColor: current == s ? Colors.white : Colors.amber.shade900,
                                    ),
                                    onPressed: () => Navigator.pop(ctx, s),
                                    icon: const Icon(Icons.star, size: 16),
                                    label: Text('$s ★'),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                    if (chosen != null) {
                      try {
                        final res = await api.toggleFavorite('${member['_id']}', rating: chosen);
                        member['isFavorite'] = res['isFavorite'] == true;
                        member['favoriteRating'] = res['favoriteRating'] ?? (member['isFavorite'] == true ? 1 : 0);
                        if (res['member'] is Map) {
                          await OfflineVoterCache.merge([res['member']]);
                        }
                        refresh();
                      } catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('पसंदीदा अपडेट नहीं हुआ: $e'), backgroundColor: Colors.red),
                          );
                        }
                      }
                    }
                  },
                  child: IconButton.filledTonal(
                    tooltip: member['isFavorite'] == true
                        ? 'Favorites से हटाएं (दबाकर रखें रेटिंग के लिए)'
                        : 'Favorites में जोड़ें',
                    onPressed: () async {
                      final current = int.tryParse('${member['favoriteRating']}') ?? (member['isFavorite'] == true ? 1 : 0);
                      final next = current == 0 ? 1 : 0;
                      try {
                        final res = await api.toggleFavorite('${member['_id']}', rating: next);
                        member['isFavorite'] = res['isFavorite'] == true;
                        member['favoriteRating'] = res['favoriteRating'] ?? (member['isFavorite'] == true ? 1 : 0);
                        if (res['member'] is Map) {
                          await OfflineVoterCache.merge([res['member']]);
                        }
                        refresh();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(res['message'] ?? (member['isFavorite'] == true ? 'पसंदीदा में जोड़ा गया।' : 'पसंदीदा से हटाया गया।')),
                              duration: const Duration(seconds: 1),
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                        }
                      } catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('पसंदीदा अपडेट नहीं हुआ: $e'), backgroundColor: Colors.red),
                          );
                        }
                      }
                    },
                    icon: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          member['isFavorite'] == true
                              ? Icons.star_rounded
                              : Icons.star_border_rounded,
                          color: member['isFavorite'] == true ? orange : muted,
                          size: 19,
                        ),
                        if ((int.tryParse('${member['favoriteRating']}') ?? (member['isFavorite'] == true ? 1 : 0)) > 1)
                          Text(
                            '${member['favoriteRating']}',
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                              color: orange,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                IconButton.filledTonal(
                  tooltip: 'कॉल करें',
                  onPressed:
                      mobile.isEmpty ? null : () => callNumber(context, mobile),
                  icon: const Icon(Icons.call_rounded, color: green, size: 19),
                ),
                const SizedBox(width: 6),
                IconButton.filledTonal(
                  tooltip: 'संपादित करें',
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => VoterEditPage(
                        voter: member,
                        onSaved: refresh,
                        voterList: voterList,
                        currentIndex: currentIndex,
                      ),
                    ),
                  ),
                  icon: const Icon(Icons.edit_rounded, color: blue, size: 19),
                ),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}

class _InfoPill extends StatelessWidget {
  const _InfoPill(this.icon, this.text);
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: const Color(0xfff6f8fc),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: border),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, color: muted, size: 13),
          const SizedBox(width: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: Text(text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    color: muted, fontSize: 11, fontWeight: FontWeight.w700)),
          ),
        ]),
      );
}

class _VoterPhoto extends StatelessWidget {
  const _VoterPhoto({required this.photo, required this.radius});
  final dynamic photo;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final url = voterPhotoUrl(photo);
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: radius * 2,
        height: radius * 2,
        color: const Color(0xffeef3ff),
        child: url.isEmpty
            ? const Icon(Icons.person, color: muted)
            : Image.network(
                url,
                headers: voterPhotoHeaders(url),
                fit: BoxFit.contain,
                alignment: Alignment.center,
                errorBuilder: (_, __, ___) =>
                    const Icon(Icons.person, color: muted),
              ),
      ),
    );
  }
}

class VoterCardImageSection extends StatefulWidget {
  const VoterCardImageSection({super.key, required this.voter});
  final Map<String, dynamic> voter;

  @override
  State<VoterCardImageSection> createState() => _VoterCardImageSectionState();
}

class _VoterCardImageSectionState extends State<VoterCardImageSection> {
  int _selectedTab = 0; // 0: Ward Card, 1: Assembly Card, 2: Both Cards

  @override
  void initState() {
    super.initState();
    final voter = widget.voter;
    final source = voter['sourceDocument'];
    final sourceMap = source is Map ? source : const {};
    final hasWardImg = '${voter['wardCardImage'] ?? sourceMap['wardCardImage'] ?? ''}'.trim().isNotEmpty;
    final hasAsmImg = '${voter['ocrCardImage'] ?? sourceMap['ocrCardImage'] ?? voter['cardImage'] ?? sourceMap['cardImage'] ?? ''}'.trim().isNotEmpty;
    final hasWard = hasWardImg ||
        '${voter['wardNumber'] ?? ''}'.trim().isNotEmpty ||
        '${voter['wardVoterSerial'] ?? ''}'.trim().isNotEmpty;
    _selectedTab = hasWardImg ? 0 : (hasAsmImg ? 1 : (hasWard ? 0 : 1));
  }

  void _openZoomDialog(BuildContext context, String imageUrl, String title) {
    if (imageUrl.isEmpty) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(12),
        child: Stack(
          alignment: Alignment.topRight,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Container(
                color: Colors.black87,
                padding: const EdgeInsets.all(12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                      margin: const EdgeInsets.only(bottom: 8),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        title,
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14),
                      ),
                    ),
                    Flexible(
                      child: InteractiveViewer(
                        minScale: 0.8,
                        maxScale: 6.0,
                        child: Center(
                          child: Image.network(
                            imageUrl,
                            headers: voterPhotoHeaders(imageUrl),
                            fit: BoxFit.contain,
                            errorBuilder: (_, __, ___) => const Center(
                              child: Text('कार्ड इमेज लोड नहीं हो सकी',
                                  style: TextStyle(color: Colors.white70, fontSize: 14)),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(8.0),
              child: CircleAvatar(
                backgroundColor: Colors.black54,
                child: IconButton(
                  icon: const Icon(Icons.close, color: Colors.white),
                  onPressed: () => Navigator.pop(ctx),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSingleCardBox({
    required BuildContext context,
    required String title,
    required String badgeText,
    required Color badgeBg,
    required Color badgeColor,
    required String cardPath,
    required IconData icon,
    required List<String> footerDetails,
    required Widget digitalFallback,
    double height = 230,
  }) {
    final url = cardPath.isNotEmpty ? voterPhotoUrl(cardPath) : '';
    final hasImg = url.isNotEmpty;

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xfff8fafc),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: badgeBg.withOpacity(0.35), width: 1.2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header Bar
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: badgeBg.withOpacity(0.12),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(11)),
            ),
            child: Row(
              children: [
                Icon(icon, size: 16, color: badgeColor),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5, color: badgeColor),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: badgeColor,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    badgeText,
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 11),
                  ),
                ),
              ],
            ),
          ),

          // Card Content
          if (hasImg)
            GestureDetector(
              onTap: () => _openZoomDialog(context, url, '$title - $badgeText'),
              child: Container(
                height: height,
                width: double.infinity,
                color: Colors.white,
                child: Stack(
                  alignment: Alignment.bottomRight,
                  children: [
                    InteractiveViewer(
                      minScale: 1,
                      maxScale: 4,
                      child: Center(
                        child: Image.network(
                          url,
                          headers: voterPhotoHeaders(url),
                          fit: BoxFit.contain,
                          alignment: Alignment.center,
                          errorBuilder: (_, __, ___) => digitalFallback,
                        ),
                      ),
                    ),
                    Container(
                      margin: const EdgeInsets.all(8),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.65),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.zoom_in, color: Colors.white, size: 14),
                          SizedBox(width: 4),
                          Text('ज़ूम हेतु टैप करें', style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            SizedBox(
              height: height,
              width: double.infinity,
              child: digitalFallback,
            ),

          // Footer Details Chips
          if (footerDetails.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: const BoxDecoration(
                color: Color(0xfff1f5f9),
                borderRadius: BorderRadius.vertical(bottom: Radius.circular(11)),
              ),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: footerDetails.map((f) => Text(
                  f,
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Color(0xff334155)),
                )).toList(),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildDigitalSlipView({
    required String headerTitle,
    required Color headerColor,
    required String serialBoxLabel,
    required String serialBoxValue,
    required String epicValue,
    required Map<String, dynamic> voter,
  }) {
    final name = '${voter['name'] ?? '-'} ${voter['surname'] ?? ''}'.trim();
    final guardian = '${voter['guardianName'] ?? voter['relativeName'] ?? '-'}'.trim();
    final house = '${voter['houseNumber'] ?? '-'}'.trim();
    final age = '${voter['age'] ?? '-'}'.trim();
    final gender = '${voter['gender'] ?? '-'}'.trim();
    final gp = '${voter['gramPanchayat'] ?? ''}'.trim();
    final vil = '${voter['village'] ?? ''}'.trim();

    return Container(
      color: Colors.white,
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: headerColor.withOpacity(0.1),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    headerTitle,
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11, color: headerColor),
                  ),
                ),
                Text(
                  epicValue.isNotEmpty ? epicValue : '-',
                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 11, color: navy),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: headerColor.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: headerColor.withOpacity(0.3)),
                ),
                child: Column(
                  children: [
                    Text(serialBoxLabel, style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.bold, color: headerColor)),
                    const SizedBox(height: 2),
                    Text(serialBoxValue, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: headerColor)),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('नाम: $name', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: navy)),
                    const SizedBox(height: 3),
                    Text('पिता/पति: $guardian', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 11.5, color: Color(0xff334155))),
                    const SizedBox(height: 3),
                    Text('मकान नं.: $house  ·  आयु: $age  ·  लिंग: $gender', style: const TextStyle(fontSize: 11, color: muted)),
                    if (vil.isNotEmpty || gp.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text('स्थान: ${[vil, gp].where((s) => s.isNotEmpty).join(' · ')}', style: const TextStyle(fontSize: 10.5, color: muted)),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final voter = widget.voter;
    String firstNonEmpty(List<dynamic> values) {
      for (final v in values) {
        final s = '${v ?? ''}'.trim();
        if (s.isNotEmpty) return s;
      }
      return '';
    }

    final source = voter['sourceDocument'];
    final sourceMap = source is Map ? source : const {};
    final wardCard = firstNonEmpty([
      voter['wardCardImage'],
      sourceMap['wardCardImage'],
    ]);
    final asmCard = firstNonEmpty([
      voter['ocrCardImage'],
      sourceMap['ocrCardImage'],
      voter['cardImage'],
      sourceMap['cardImage'],
    ]);

    final wardSerial = '${voter['wardVoterSerial'] ?? ''}'.trim();
    final asmSerial = '${voter['voterSerial'] ?? ''}'.trim();
    final partNo = '${voter['partNumber'] ?? ''}'.trim();
    final rawWard = '${voter['wardNumber'] ?? ''}'.trim();
    final epic = '${voter['voterId'] ?? ''}'.trim();

    // Effective ward image path
    final effectiveWardCard = wardCard.isNotEmpty
        ? wardCard
        : ((rawWard.isNotEmpty || wardSerial.isNotEmpty)
            ? firstNonEmpty([
                voter['cardImage'],
                voter['ocrCardImage'],
                sourceMap['cardImage'],
                sourceMap['ocrCardImage'],
              ])
            : '');

    // Effective assembly image path
    final effectiveAsmCard = asmCard.isNotEmpty ? asmCard : wardCard;

    final hasAnyCard = effectiveWardCard.isNotEmpty || effectiveAsmCard.isNotEmpty || rawWard.isNotEmpty || partNo.isNotEmpty;
    if (!hasAnyCard) return const SizedBox.shrink();

    final wardBadge = 'वार्ड #${rawWard.isNotEmpty ? rawWard : '-'}${wardSerial.isNotEmpty ? ' • क्र. #$wardSerial' : ''}';
    final asmBadge = 'भाग #${partNo.isNotEmpty ? partNo : '-'}${asmSerial.isNotEmpty ? ' • क्र. #$asmSerial' : ''}';

    final wardFooter = [
      if (rawWard.isNotEmpty) 'वार्ड: $rawWard',
      if (wardSerial.isNotEmpty) 'मतदाता क्र.: $wardSerial',
      if ('${voter['gramPanchayat'] ?? ''}'.trim().isNotEmpty) 'पं.: ${voter['gramPanchayat']}',
      if ('${voter['village'] ?? ''}'.trim().isNotEmpty) 'गाँव: ${voter['village']}',
    ];

    final asmFooter = [
      if (partNo.isNotEmpty) 'भाग नं.: $partNo',
      if (asmSerial.isNotEmpty) 'वि.स. क्र.: $asmSerial',
      if (epic.isNotEmpty) 'EPIC: $epic',
      if ('${voter['sectionName'] ?? ''}'.trim().isNotEmpty) 'अनुभाग: ${voter['sectionName']}',
    ];

    final wardCardWidget = _buildSingleCardBox(
      context: context,
      title: 'वार्ड मतदाता पर्ची 🗳️',
      badgeText: wardBadge,
      badgeBg: const Color(0xff059669),
      badgeColor: const Color(0xff059669),
      cardPath: effectiveWardCard,
      icon: Icons.how_to_reg_rounded,
      footerDetails: wardFooter,
      digitalFallback: _buildDigitalSlipView(
        headerTitle: 'राज्य निर्वाचन आयोग राजस्थान | वार्ड पर्ची',
        headerColor: const Color(0xff059669),
        serialBoxLabel: 'वार्ड क्रमांक',
        serialBoxValue: wardSerial.isNotEmpty ? wardSerial : '-',
        epicValue: epic,
        voter: voter,
      ),
    );

    final asmCardWidget = _buildSingleCardBox(
      context: context,
      title: 'विधानसभा मतदाता पर्ची 🏛️',
      badgeText: asmBadge,
      badgeBg: const Color(0xff2563eb),
      badgeColor: const Color(0xff2563eb),
      cardPath: effectiveAsmCard,
      icon: Icons.account_balance_rounded,
      footerDetails: asmFooter,
      digitalFallback: _buildDigitalSlipView(
        headerTitle: 'भारत निर्वाचन आयोग | विधानसभा पर्ची',
        headerColor: const Color(0xff2563eb),
        serialBoxLabel: 'वि.स. क्रमांक',
        serialBoxValue: asmSerial.isNotEmpty ? asmSerial : '-',
        epicValue: epic,
        voter: voter,
      ),
    );

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.document_scanner_outlined, color: blue, size: 20),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'मतदाता कार्ड पर्ची (Voter Cards)',
                  style: TextStyle(fontWeight: FontWeight.w900, color: navy, fontSize: 14.5),
                ),
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ChoiceChip(
                      label: const Text('वार्ड पर्ची', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                      selected: _selectedTab == 0,
                      selectedColor: const Color(0xff059669),
                      labelStyle: TextStyle(color: _selectedTab == 0 ? Colors.white : const Color(0xff065f46)),
                      onSelected: (val) => setState(() => _selectedTab = 0),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    const SizedBox(width: 4),
                    ChoiceChip(
                      label: const Text('विधानसभा', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                      selected: _selectedTab == 1,
                      selectedColor: const Color(0xff2563eb),
                      labelStyle: TextStyle(color: _selectedTab == 1 ? Colors.white : const Color(0xff1e3a8a)),
                      onSelected: (val) => setState(() => _selectedTab = 1),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    const SizedBox(width: 4),
                    ChoiceChip(
                      label: const Text('दोनों कार्ड 👥', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                      selected: _selectedTab == 2,
                      selectedColor: const Color(0xff7c3aed),
                      labelStyle: TextStyle(color: _selectedTab == 2 ? Colors.white : const Color(0xff5b21b6)),
                      onSelected: (val) => setState(() => _selectedTab = 2),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Display selected card(s)
          if (_selectedTab == 0)
            wardCardWidget
          else if (_selectedTab == 1)
            asmCardWidget
          else
            LayoutBuilder(
              builder: (ctx, constraints) {
                if (constraints.maxWidth >= 600) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: wardCardWidget),
                      const SizedBox(width: 12),
                      Expanded(child: asmCardWidget),
                    ],
                  );
                } else {
                  return Column(
                    children: [
                      wardCardWidget,
                      const SizedBox(height: 12),
                      asmCardWidget,
                    ],
                  );
                }
              },
            ),
        ],
      ),
    );
  }
}

class VoterDetailPage extends StatefulWidget {
  const VoterDetailPage({
    super.key,
    required this.voter,
    required this.onChanged,
    this.voterList,
    this.currentIndex,
  });
  final Map<String, dynamic> voter;
  final VoidCallback onChanged;
  final List<Map<String, dynamic>>? voterList;
  final int? currentIndex;

  @override
  State<VoterDetailPage> createState() => _VoterDetailPageState();
}

class _VoterDetailPageState extends State<VoterDetailPage> {
  late Map<String, dynamic> voter;

  @override
  void initState() {
    super.initState();
    voter = Map<String, dynamic>.from(widget.voter);
  }

  Future<void> _refreshProfile() async {
    final id = '${voter['_id'] ?? ''}'.trim();
    if (id.isEmpty) {
      widget.onChanged();
      return;
    }
    try {
      final updated = await api.get('/api/members/$id');
      if (mounted) {
        setState(() => voter = Map<String, dynamic>.from(updated));
      }
      final list = widget.voterList;
      if (list != null && widget.currentIndex != null && widget.currentIndex! >= 0 && widget.currentIndex! < list.length) {
        list[widget.currentIndex!] = Map<String, dynamic>.from(updated);
      }
      widget.onChanged();
    } catch (_) {
      widget.onChanged();
    }
  }

  Future<void> _toggleFavorite() async {
    final current = int.tryParse('${voter['favoriteRating']}') ?? (voter['isFavorite'] == true ? 1 : 0);
    final next = current == 0 ? 1 : 0;
    try {
      final res = await api.toggleFavorite('${voter['_id']}', rating: next);
      if (mounted) {
        setState(() {
          voter['isFavorite'] = res['isFavorite'] == true;
          voter['favoriteRating'] = res['favoriteRating'] ?? (voter['isFavorite'] == true ? 1 : 0);
        });
        widget.onChanged();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res['message'] ?? (voter['isFavorite'] == true ? 'पसंदीदा में जोड़ा गया।' : 'पसंदीदा से हटाया गया।')),
            duration: const Duration(seconds: 1),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      if (res['member'] is Map) {
        await OfflineVoterCache.merge([res['member']]);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('पसंदीदा अपडेट नहीं हुआ: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _showRatingPicker() async {
    final current = int.tryParse('${voter['favoriteRating']}') ?? (voter['isFavorite'] == true ? 1 : 0);
    final chosen = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        padding: const EdgeInsets.all(20),
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('पसंदीदा रेटिंग (प्राथमिकता) चुनें',
                style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                OutlinedButton(
                  onPressed: () => Navigator.pop(ctx, 0),
                  child: const Text('हटाएं (0)'),
                ),
                for (int s = 1; s <= 3; s++)
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: current == s ? orange : Colors.amber.shade50,
                      foregroundColor: current == s ? Colors.white : Colors.amber.shade900,
                    ),
                    onPressed: () => Navigator.pop(ctx, s),
                    icon: const Icon(Icons.star, size: 16),
                    label: Text('$s ★'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
    if (chosen != null) {
      try {
        final res = await api.toggleFavorite('${voter['_id']}', rating: chosen);
        if (mounted) {
          setState(() {
            voter['isFavorite'] = res['isFavorite'] == true;
            voter['favoriteRating'] = res['favoriteRating'] ?? (voter['isFavorite'] == true ? 1 : 0);
          });
          widget.onChanged();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(res['message'] ?? (voter['isFavorite'] == true ? 'पसंदीदा रेटिंग अपडेट हुई।' : 'पसंदीदा से हटाया गया।')),
              duration: const Duration(seconds: 1),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        if (res['member'] is Map) {
          await OfflineVoterCache.merge([res['member']]);
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('पसंदीदा अपडेट नहीं हुआ: $e'), backgroundColor: Colors.red),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isBoothManager = api.user?['role'] == 'booth';
    final mobile = '${voter['mobile'] ?? ''}'.trim();
    final place = [
      '${voter['village'] ?? ''}'.trim(),
      '${voter['gramPanchayat'] ?? ''}'.trim(),
    ].where((value) => value.isNotEmpty).join(', ');
    final hasAssembly = voter['hasAssemblyMembership'] == true;
    final hasMunicipal = voter['hasMunicipalMembership'] == true;
    final rawWards = (voter['municipalWardNumbers'] as List? ?? const [])
        .map((value) => '$value')
        .where((value) => value.trim().isNotEmpty)
        .toList();
    if (rawWards.isEmpty && '${voter['wardNumber'] ?? ''}'.trim().isNotEmpty) {
      rawWards.add('${voter['wardNumber']}'.trim());
    }
    final municipalWards = rawWards.join(', ');
    final rollStatus = hasAssembly && hasMunicipal
        ? 'विधानसभा + वार्ड सूची'
        : hasMunicipal
            ? 'केवल वार्ड सूची'
            : 'केवल विधानसभा सूची';
    final rawGender = '${voter['gender'] ?? ''}'.trim().toLowerCase();
    final genderLabel = rawGender == 'male' || rawGender == 'm'
        ? 'पुरुष'
        : rawGender == 'female' || rawGender == 'f'
            ? 'महिला'
            : rawGender == 'other' || rawGender == 'o'
                ? 'अन्य'
                : (voter['gender'] ?? '-');
    final rawVoterId = '${voter['voterId'] ?? ''}'.trim();
    final displayVoterId = (rawVoterId.startsWith('WARD') && rawVoterId.contains('_'))
        ? 'वार्ड क्रमांक ${voter['wardVoterSerial'] ?? voter['voterSerial'] ?? '-'}'
        : rawVoterId.isEmpty ? '-' : rawVoterId;
    return Scaffold(
      backgroundColor: const Color(0xfff7f8fb),
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: navy,
        elevation: 0,
        title: const Text('मतदाता प्रोफाइल',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
        centerTitle: true,
        actions: [
          GestureDetector(
            onLongPress: _showRatingPicker,
            child: IconButton(
              tooltip: voter['isFavorite'] == true
                  ? 'Favorites से हटाएं (दबाकर रेटिंग बदलें)'
                  : 'Favorites में जोड़ें',
              onPressed: _toggleFavorite,
              icon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    voter['isFavorite'] == true
                        ? Icons.star_rounded
                        : Icons.star_border_rounded,
                    color: voter['isFavorite'] == true ? orange : null,
                  ),
                  if ((int.tryParse('${voter['favoriteRating']}') ?? (voter['isFavorite'] == true ? 1 : 0)) > 1)
                    Text(
                      '${voter['favoriteRating']}',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w900,
                        color: orange,
                      ),
                    ),
                ],
              ),
            ),
          ),
          PopupMenuButton<String>(
            onSelected: (action) {
              if (action == 'print') {
                printApiPdf(context,
                    path: '/api/export/members/${voter['_id']}.pdf',
                    jobName: 'मतदाता प्रोफाइल');
              } else if (action == 'edit') {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => VoterEditPage(
                      voter: voter,
                      onSaved: _refreshProfile,
                      voterList: widget.voterList,
                      currentIndex: widget.currentIndex,
                    ),
                  ),
                );
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'edit', child: Text('संपादित करें')),
              if (!isBoothManager)
                const PopupMenuItem(
                    value: 'print', child: Text('प्रोफाइल प्रिंट करें')),
            ],
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 36),
        children: [
          Center(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: _VoterPhoto(photo: voter, radius: 55),
            ),
          ),
          const SizedBox(height: 12),
          Text('${voter['name'] ?? '-'}',
              textAlign: TextAlign.center,
              style: const TextStyle(
                  color: navy, fontSize: 23, fontWeight: FontWeight.w900)),
          const SizedBox(height: 7),
          Center(
            child: PartyPreferenceChip(
              value: '${voter['partyPreference'] ?? 'undecided'}',
            ),
          ),
          const SizedBox(height: 20),
          Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            _ProfileAction(
              icon: Icons.call_rounded,
              label: 'Call',
              color: green,
              onTap: () => callNumber(context, mobile),
            ),
            _ProfileAction(
              icon: Icons.chat_rounded,
              label: 'WhatsApp',
              color: const Color(0xff25d366),
              onTap: () => openWhatsApp(context, mobile,
                  message: 'नमस्ते ${voter['name'] ?? ''}'),
            ),
            _ProfileAction(
              icon: Icons.edit_rounded,
              label: 'Edit',
              color: blue,
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => VoterEditPage(
                    voter: voter,
                    onSaved: _refreshProfile,
                    voterList: widget.voterList,
                    currentIndex: widget.currentIndex,
                  ),
                ),
              ),
            ),
            _ProfileAction(
              icon: Icons.location_on_rounded,
              label: 'Map',
              color: const Color(0xffea4335),
              onTap: () {
                final mapUrl = (voter['googleMapUrl'] ?? '').toString().trim();
                if (mapUrl.isNotEmpty) {
                  launchMapLocation(context, mapUrl);
                } else {
                  final searchParts = [
                    voter['houseNumber'],
                    voter['address'],
                    voter['location'],
                    voter['village'],
                    voter['gramPanchayat'],
                    voter['tehsil'],
                    'Rajasthan',
                  ]
                      .where((p) => p != null && p.toString().trim().isNotEmpty)
                      .map((p) => p.toString().trim())
                      .toList();
                  final q = searchParts.take(3).join(', ');
                  if (q.isNotEmpty) {
                    launchMapLocation(context,
                        'https://www.google.com/maps/search/?api=1&query=${Uri.encodeComponent(q)}');
                  } else {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('लोकेशन या पता उपलब्ध नहीं है।')),
                    );
                  }
                }
              },
            ),
            _ProfileAction(
              icon: Icons.share_rounded,
              label: 'Share',
              color: const Color(0xff16a34a),
              onTap: () => shareVoterDetails(context, voter),
            ),
            if (!isBoothManager)
              _ProfileAction(
                icon: Icons.print_rounded,
                label: 'Print',
                color: purple,
                onTap: () => printApiPdf(context,
                    path: '/api/export/members/${voter['_id']}.pdf',
                    jobName: 'मतदाता प्रोफाइल'),
              ),
          ]),
          const SizedBox(height: 22),
          _ProfileCard(children: [
            _ProfileInfoRow(
                icon: Icons.phone_rounded,
                title: mobile.isEmpty ? 'मोबाइल उपलब्ध नहीं' : mobile,
                subtitle: PhoneContactsBridge.lookupPhonebookName(mobile) != null
                    ? 'मोबाइल नंबर (📱 फ़ोनबुक नाम: ${PhoneContactsBridge.lookupPhonebookName(mobile)})'
                    : 'मोबाइल नंबर'),
            _ProfileInfoRow(
                icon: Icons.badge_outlined,
                title: displayVoterId,
                subtitle: 'EPIC नंबर'),
            _ProfileInfoRow(
                icon: Icons.how_to_reg_rounded,
                title: (municipalWards.isNotEmpty ? municipalWards : ('${voter['wardNumber'] ?? ''}'.trim().isNotEmpty ? '${voter['wardNumber']}'.trim() : '-')) == '-'
                    ? 'वार्ड अनुपलब्ध'
                    : 'वार्ड #${municipalWards.isNotEmpty ? municipalWards : voter['wardNumber']}${('${voter['wardVoterSerial'] ?? ''}'.trim().isNotEmpty) ? '  ·  मतदाता क्रमांक #${voter['wardVoterSerial']}' : ''}',
                subtitle: 'वार्ड विवरण (वार्ड संख्या व क्रमांक)'),
            _ProfileInfoRow(
                icon: Icons.account_balance_rounded,
                title: '${voter['partNumber'] ?? ''}'.trim().isEmpty
                    ? 'भाग अनुपलब्ध'
                    : 'भाग #${voter['partNumber']}${('${voter['voterSerial'] ?? ''}'.trim().isNotEmpty) ? '  ·  मतदाता क्रमांक #${voter['voterSerial']}' : ''}',
                subtitle: 'विधानसभा विवरण (भाग व क्रमांक)'),
            _ProfileInfoRow(
                icon: Icons.how_to_vote_outlined,
                title: rollStatus,
                subtitle: 'नामावली स्थिति'),
            _ProfileInfoRow(
                icon: Icons.location_on_rounded,
                title: place.isEmpty ? '${voter['address'] ?? '-'}' : place,
                subtitle: (voter['googleMapUrl'] ?? '').toString().trim().isNotEmpty
                    ? 'Google Maps लोकेशन सेट है'
                    : 'पता / क्षेत्र',
                trailing: (voter['googleMapUrl'] ?? '').toString().trim().isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.directions_rounded, color: Color(0xffea4335), size: 22),
                        tooltip: 'Google Maps में नेविगेट करें',
                        onPressed: () => launchMapLocation(context, '${voter['googleMapUrl']}'),
                      )
                    : null,
                onTap: () {
                  final mapUrl = (voter['googleMapUrl'] ?? '').toString().trim();
                  if (mapUrl.isNotEmpty) {
                    launchMapLocation(context, mapUrl);
                  }
                }),
            _ProfileInfoRow(
                icon: Icons.cake_outlined,
                title:
                    '${voter['age'] ?? '-'} वर्ष · $genderLabel',
                subtitle: 'उम्र / लिंग'),
            _ProfileInfoRow(
                icon: Icons.family_restroom_rounded,
                title: '${voter['guardianName'] ?? '-'}',
                subtitle: 'पिता / पति का नाम',
                last: true),
          ]),
          const SizedBox(height: 18),
          VoterCardImageSection(voter: voter),
          _ProfileSection(
              title: 'पूरी जानकारी', child: DetailList(voter: voter)),
          const SizedBox(height: 12),
          _ProfileSection(
            title: 'परिवार',
            child: FamilyMembers(voter: voter, onChanged: _refreshProfile),
          ),
          const SizedBox(height: 12),
          _ProfileSection(
            title: 'नोट्स और संपर्क',
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${voter['notes'] ?? 'कोई टिप्पणी नहीं'}',
                  style: const TextStyle(color: muted)),
              const SizedBox(height: 12),
              VoterContactActions(voter: voter),
            ]),
          ),
        ],
      ),
    );
  }
}

class _ProfileAction extends StatelessWidget {
  const _ProfileAction({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Column(children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: color.withValues(alpha: .10),
                border: Border.all(color: color.withValues(alpha: .20)),
              ),
              child: Icon(icon, color: color, size: 22),
            ),
            const SizedBox(height: 6),
            Text(label,
                style: const TextStyle(
                    color: navy, fontSize: 11, fontWeight: FontWeight.w700)),
          ]),
        ),
      );
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: border),
        ),
        child: Column(children: children),
      );
}

class _ProfileInfoRow extends StatelessWidget {
  const _ProfileInfoRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.trailing,
    this.onTap,
    this.last = false,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final rowContent = Container(
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: BoxDecoration(
        border: last
            ? null
            : const Border(bottom: BorderSide(color: Color(0xffedf0f5))),
      ),
      child: Row(children: [
        Icon(icon, color: muted, size: 21),
        const SizedBox(width: 14),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title,
                style: const TextStyle(
                    color: navy, fontSize: 14, fontWeight: FontWeight.w800)),
            const SizedBox(height: 2),
            Text(subtitle,
                style: const TextStyle(color: muted, fontSize: 11)),
          ]),
        ),
        if (trailing != null) trailing!,
      ]),
    );
    if (onTap != null) {
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: rowContent,
      );
    }
    return rowContent;
  }
}

class _ProfileSection extends StatelessWidget {
  const _ProfileSection({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: border),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title,
              style: const TextStyle(
                  color: navy, fontSize: 16, fontWeight: FontWeight.w900)),
          const SizedBox(height: 10),
          child,
        ]),
      );
}

String _ocrReviewLabels(dynamic raw) {
  if (raw is! List) return '-';
  const labels = {
    'name_missing_or_invalid':
        '\u0928\u093e\u092e \u0938\u094d\u092a\u0937\u094d\u091f \u0928\u0939\u0940\u0902',
    'voter_id_missing_or_invalid':
        'EPIC \u0917\u0932\u0924 \u092f\u093e \u0917\u093e\u092f\u092c',
    'house_number_missing_or_invalid':
        '\u0918\u0930 \u0938\u0902\u0916\u094d\u092f\u093e \u0917\u0932\u0924 \u092f\u093e \u0917\u093e\u092f\u092c',
    'age_missing_or_invalid':
        '\u0909\u092e\u094d\u0930 \u0917\u0932\u0924 \u092f\u093e \u0917\u093e\u092f\u092c',
    'gender_missing': '\u0932\u093f\u0902\u0917 \u0917\u093e\u092f\u092c',
    'guardian_missing_or_invalid':
        '\u092a\u093f\u0924\u093e/\u092a\u0924\u093f \u0915\u093e \u0928\u093e\u092e \u0938\u094d\u092a\u0937\u094d\u091f \u0928\u0939\u0940\u0902',
    'low_confidence': '\u0915\u092e OCR confidence',
  };
  return raw.map((value) => labels['$value'] ?? '$value').join(', ');
}

String _locationSnapshotText(dynamic raw) {
  if (raw is! Map) return '-';
  final parts = [
    raw['tehsil'],
    raw['gramPanchayat'],
    raw['village'],
  ]
      .map((value) => '$value'.trim())
      .where((value) => value.isNotEmpty && value != 'null')
      .toList();
  final pin = '${raw['pinCode'] ?? ''}'.trim();
  if (pin.isNotEmpty) parts.add('PIN $pin');
  final section = '${raw['sectionName'] ?? ''}'.trim();
  if (parts.isEmpty && section.isNotEmpty) parts.add(section);
  return parts.isEmpty ? '-' : parts.join(' > ');
}

class DetailList extends StatelessWidget {
  const DetailList({super.key, required this.voter});
  final Map voter;

  String _join(Iterable<dynamic> values, [String separator = ' / ']) => values
      .map((value) => '${value ?? ''}'.trim())
      .where((value) => value.isNotEmpty && value != '-')
      .join(separator);

  @override
  Widget build(BuildContext context) => Column(children: [
        info('नाम', voter['name']),
        info('मतदाता पहचान पत्र (EPIC)', voter['voterId']),
        info('पिता / पति का नाम', voter['guardianName']),
        info('घर संख्या', voter['houseNumber']),
        info('उम्र / लिंग', _join([voter['age'], voter['gender']])),
        info('जन्म तिथि', formatMonthDay(voter['dob'])),
        info('मोबाइल', voter['mobile']),
        info('वैकल्पिक मोबाइल', voter['altMobile']),
        info('पता', voter['address']),
        info('गाँव', voter['village']),
        info('ग्राम पंचायत', voter['gramPanchayat']),
        info('तहसील / ब्लॉक', voter['tehsil']),
        info('PIN', voter['pinCode']),
        info('नगर पालिका', voter['municipality']),
        info('जाति', voter['caste']),
        info('उपजाति', voter['subCaste']),
        info('व्यवसाय', voter['occupation']),
        info('शिक्षा', voter['education']),
        info(
            'कार्य-स्थान',
            _join([
              voter['workplaceVillage'],
              voter['workplaceCity'],
              voter['workplaceState']
            ], ', ')),
        info('जीवनसाथी', voter['spouseName']),
        info('विवाह वर्षगांठ', formatMonthDay(voter['anniversary'])),
        info(
            'विवाह संबंध स्थान',
            _join([
              voter['marriageVillage'],
              voter['marriageCity'],
              voter['marriageState']
            ], ', ')),
        info('संगठन पद', voter['organizationPost']),
        if (voter['hasAssemblyMembership'] == true) ...[
          info('विधानसभा',
              _join([voter['assemblyNumber'], voter['assemblyName']], ' - ')),
          info(
              'भाग / अनुभाग',
              _join([
                voter['partNumber'],
                voter['sectionNumber'],
                voter['sectionName']
              ])),
        ],
        if (voter['hasMunicipalMembership'] == true || voter['ward'] != null || voter['wardNumber'] != null)
          info(
              'वार्ड',
              '${voter['wardNumber'] ?? ''}'.trim().isNotEmpty
                  ? '${voter['wardNumber']}'.trim()
                  : ((voter['municipalWardNumbers'] as List? ?? const []).isNotEmpty
                      ? (voter['municipalWardNumbers'] as List).join(', ')
                      : (voter['ward'] is Map ? '${voter['ward']?['number'] ?? ''}'.trim() : ''))),
        info(
            'सर्वे स्थिति',
            voter['profileCompletionStatus'] == 'complete'
                ? 'जानकारी पूर्ण'
                : 'जानकारी बाकी'),
        if (api.user?['role'] == 'admin')
          info(
              'OCR validation',
              voter['ocrValidationPassed'] == true
                  ? 'नियमों से सत्यापित'
                  : 'पुनः जाँच आवश्यक'),
        if (api.user?['role'] == 'admin')
          info('OCR confidence', voter['ocrConfidence']),
        if (api.user?['role'] == 'admin')
          info('House confidence', voter['houseNumberConfidence']),
        if (api.user?['role'] == 'admin')
          info('Location confidence', voter['locationMatchConfidence']),
        if (api.user?['role'] == 'admin')
          info('Raw location',
              _locationSnapshotText(voter['locationResolution']?['raw'])),
        if (api.user?['role'] == 'admin')
          info('Suggested location',
              _locationSnapshotText(voter['locationResolution']?['suggested'])),
        if (api.user?['role'] == 'admin')
          info('Verified location',
              _locationSnapshotText(voter['locationResolution']?['verified'])),
        if (api.user?['role'] == 'admin')
          info('Location status', voter['locationResolution']?['status']),
        if (api.user?['role'] == 'admin' &&
            voter['ocrReviewReasons'] is List &&
            (voter['ocrReviewReasons'] as List).isNotEmpty)
          info('Review reasons', _ocrReviewLabels(voter['ocrReviewReasons'])),
        if (voter['updatedBy'] != null)
          info('संपादक / अपडेटकर्ता', voter['updatedBy'] is Map ? (voter['updatedBy']['name'] ?? voter['updatedBy']['username']) : voter['updatedByName']),
        if (voter['createdBy'] != null)
          info('निर्माता (Created By)', voter['createdBy'] is Map ? (voter['createdBy']['name'] ?? voter['createdBy']['username']) : voter['createdByName']),
        ..._extraDetails(voter['extraDetails']),
      ]);

  List<Widget> _extraDetails(dynamic details) {
    if (details is! List) return const [];
    return details
        .whereType<Map>()
        .where((item) =>
            '${item['label'] ?? ''}'.trim().isNotEmpty &&
            '${item['value'] ?? ''}'.trim().isNotEmpty)
        .map((item) => info('${item['label']}', item['value']))
        .toList();
  }

  Widget info(String key, dynamic value) {
    final text = '${value ?? ''}'.trim();
    if (text.isEmpty || text == '-') return const SizedBox.shrink();
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text(key, style: const TextStyle(color: Color(0xff63708a))),
      subtitle: Text(text, style: const TextStyle(fontWeight: FontWeight.w800)),
    );
  }
}

class VoterForm extends StatefulWidget {
  const VoterForm({super.key, this.voter, required this.onSaved});
  final Map<String, dynamic>? voter;
  final VoidCallback onSaved;

  @override
  State<VoterForm> createState() => _VoterFormState();
}

class _VoterFormState extends State<VoterForm> {
  final ctrls = <String, TextEditingController>{};
  String partyPreference = 'undecided';
  String gender = '';
  String contactType = 'voter';
  PlatformFile? selectedPhoto;
  bool saving = false;
  String? formError;

  bool get isPersonal => contactType == 'personal';
  bool get canChooseType =>
      api.user?['role'] == 'admin' && widget.voter == null;

  @override
  void initState() {
    super.initState();
    for (final f in [
      'name',
      'guardianName',
      'age',
      'dob',
      'mobile',
      'altMobile',
      'voterId',
      'houseNumber',
      'address',
      'occupation',
      'education',
      'notes',
      'ward',
      'booth'
    ]) {
      ctrls[f] =
          TextEditingController(text: initialFormValue(f, widget.voter?[f]));
    }
    partyPreference = widget.voter?['partyPreference'] ?? 'undecided';
    gender = '${widget.voter?['gender'] ?? ''}';
    contactType = '${widget.voter?['contactType'] ?? 'voter'}';
  }

  Future<void> save() async {
    if (saving) return;
    if (ctrls['name']!.text.trim().isEmpty) {
      showError('Name is required.');
      return;
    }
    if (isPersonal &&
        ctrls['mobile']!.text.trim().isEmpty &&
        ctrls['address']!.text.trim().isEmpty) {
      showError('Personal contact ke liye mobile ya address me se ek bharein.');
      return;
    }
    setState(() {
      saving = true;
      formError = null;
    });
    final body = <String, dynamic>{
      for (final e in ctrls.entries) e.key: e.value.text.trim(),
      'gender': gender,
      'partyPreference': partyPreference,
      'contactType': contactType,
    };
    for (final dateKey in ['dob']) {
      final original = widget.voter?[dateKey];
      final originalText = original == null ? '' : '$original'.trim();
      if ('${body[dateKey] ?? ''}'.trim().isEmpty && originalText.isEmpty) {
        body.remove(dateKey);
      }
    }
    if (ctrls['voterId']!.text.trim().isEmpty) {
      body.remove('voterId');
    }
    try {
      if (selectedPhoto != null) {
        await api.uploadFile(
          widget.voter == null
              ? '/api/members'
              : '/api/members/${widget.voter!['_id']}',
          method: widget.voter == null ? 'POST' : 'PUT',
          filename: selectedPhoto!.name,
          fileField: 'photo',
          filePath: pickedFilePath(selectedPhoto!),
          bytes: pickedFileBytes(selectedPhoto!),
          fields: body.map((key, value) => MapEntry(key, '$value')),
        );
      } else if (widget.voter == null) {
        await api.post('/api/members', body);
      } else {
        await api.put('/api/members/${widget.voter!['_id']}', body);
      }
      PhoneContactsBridge.autoSaveVoterToPhone(body);
      widget.onSaved();
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(isPersonal
                ? 'Personal contact saved.'
                : 'Matdata contact saved.')),
      );
    } catch (e) {
      showError('$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> pickPhoto() async {
    final croppedFile = await pickAndCropImage(
      context,
      title: 'मतदाता फ़ोटो क्रॉप करें',
      circular: true,
      targetAspectRatio: 1.0,
    );
    if (croppedFile == null || !mounted) return;
    setState(() => selectedPhoto = croppedFile);
  }

  void showError(String message) {
    if (mounted) setState(() => formError = message);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  void dispose() {
    for (final controller in ctrls.values) {
      controller.dispose();
    }
    super.dispose();
  }

  String initialFormValue(String key, dynamic value) {
    if (value == null) return '';
    final text = '$value';
    final parsed = DateTime.tryParse(text);
    if (key == 'dob' && parsed != null) {
      return DateFormat('MM-dd').format(parsed.toLocal());
    }
    return text;
  }

  DateTime monthDayInitial(String key) {
    final text = ctrls[key]?.text.trim() ?? '';
    final parts = text.split('-');
    if (parts.length == 2) {
      final month = int.tryParse(parts[0]);
      final day = int.tryParse(parts[1]);
      if (month != null && day != null) return DateTime(2000, month, day);
    }
    final parsed = DateTime.tryParse(text);
    return parsed == null
        ? DateTime(2000, DateTime.now().month, DateTime.now().day)
        : DateTime(2000, parsed.month, parsed.day);
  }

  Future<DateTime?> pickMonthDay(String key, String label) async {
    var selected = monthDayInitial(key);
    return showDialog<DateTime>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, setDialogState) {
        final days = DateUtils.getDaysInMonth(2000, selected.month);
        return AlertDialog(
          title: Text(label),
          content: SizedBox(
            width: 360,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              DropdownButtonFormField<int>(
                value: selected.month,
                decoration: const InputDecoration(labelText: 'महीना'),
                items: List.generate(12, (i) => i + 1)
                    .map((month) => DropdownMenuItem(
                          value: month,
                          child: Text(DateFormat('MMMM')
                              .format(DateTime(2000, month, 1))),
                        ))
                    .toList(),
                onChanged: (month) => setDialogState(() {
                  if (month == null) return;
                  final maxDay = DateUtils.getDaysInMonth(2000, month);
                  selected =
                      DateTime(2000, month, selected.day.clamp(1, maxDay));
                }),
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: 240,
                child: GridView.count(
                  crossAxisCount: 7,
                  mainAxisSpacing: 6,
                  crossAxisSpacing: 6,
                  children: List.generate(days, (i) {
                    final day = i + 1;
                    final picked = day == selected.day;
                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => setDialogState(
                          () => selected = DateTime(2000, selected.month, day)),
                      child: Container(
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: picked ? blue : const Color(0xfff3f6fb),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text('$day',
                            style: TextStyle(
                                color: picked ? Colors.white : navy,
                                fontWeight: FontWeight.w800)),
                      ),
                    );
                  }),
                ),
              ),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(context, selected),
                child: const Text('Select')),
          ],
        );
      }),
    );
  }

  Widget monthDayField(String key, {IconData? icon}) => TextField(
        controller: ctrls[key],
        readOnly: true,
        decoration: InputDecoration(
          labelText: voterFieldLabel(key),
          helperText: 'सिर्फ तारीख और महीना चुनें — year नहीं',
          prefixIcon: icon == null ? null : Icon(icon),
          suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
            if (ctrls[key]!.text.isNotEmpty)
              IconButton(
                onPressed: () => setState(() => ctrls[key]!.clear()),
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            const Padding(
              padding: EdgeInsets.only(right: 8),
              child: Icon(Icons.calendar_month_outlined),
            ),
          ]),
        ),
        onTap: () async {
          final picked = await pickMonthDay(key, voterFieldLabel(key));
          if (picked != null) {
            setState(
                () => ctrls[key]!.text = DateFormat('MM-dd').format(picked));
          }
        },
      );
  Widget photoPicker() {
    final bytes = selectedPhoto?.bytes;
    return Center(
      child: InkWell(
        onTap: saving ? null : pickPhoto,
        borderRadius: BorderRadius.circular(70),
        child: Column(children: [
          Stack(clipBehavior: Clip.none, children: [
            Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xffeef2f8),
                border: Border.all(color: Colors.white, width: 4),
                boxShadow: const [
                  BoxShadow(
                      color: Color(0x17071b4b),
                      blurRadius: 18,
                      offset: Offset(0, 8))
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: bytes != null
                  ? Image.memory(bytes, fit: BoxFit.cover)
                  : widget.voter != null
                      ? _VoterPhoto(photo: widget.voter, radius: 48)
                      : Icon(
                          isPersonal
                              ? Icons.person_pin_circle_outlined
                              : Icons.camera_alt_rounded,
                          color: muted,
                          size: 34),
            ),
            Positioned(
              right: -2,
              bottom: 2,
              child: Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                    color: blue,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 3)),
                child: const Icon(Icons.add_a_photo_rounded,
                    color: Colors.white, size: 15),
              ),
            ),
          ]),
          const SizedBox(height: 8),
          Text(
              selectedPhoto == null
                  ? 'Add photo'
                  : '${selectedPhoto!.name} ? tap to change',
              textAlign: TextAlign.center,
              style: const TextStyle(
                  color: muted, fontSize: 12, fontWeight: FontWeight.w700)),
        ]),
      ),
    );
  }

  Widget formField(String key,
          {IconData? icon,
          TextInputType? keyboardType,
          bool required = false,
          String? helperText}) =>
      TextField(
        controller: ctrls[key],
        keyboardType: keyboardType,
        decoration: InputDecoration(
          labelText: '${voterFieldLabel(key)}${required ? ' *' : ''}',
          prefixIcon: icon == null ? null : Icon(icon),
          helperText: helperText,
        ),
      );

  Widget genderOption(String value, String label, IconData icon) => Expanded(
        child: InkWell(
          onTap: () => setState(() => gender = value),
          borderRadius: BorderRadius.circular(14),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: BoxDecoration(
                color: gender == value ? softBlue : Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: gender == value ? blue : border)),
            child: Column(children: [
              Icon(icon, color: gender == value ? blue : muted),
              const SizedBox(height: 4),
              Text(label,
                  style: TextStyle(
                      color: gender == value ? blue : navy,
                      fontSize: 12,
                      fontWeight: FontWeight.w800)),
            ]),
          ),
        ),
      );

  Widget typeCard(String value, IconData icon, String title, String subtitle) {
    final selected = contactType == value;
    return Expanded(
      child: InkWell(
        onTap: canChooseType ? () => setState(() => contactType = value) : null,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
              color: selected ? softBlue : Colors.white,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: selected ? blue : border)),
          child: Row(children: [
            CircleAvatar(
                backgroundColor: selected ? blue : const Color(0xffeef3ff),
                child: Icon(icon,
                    color: selected ? Colors.white : muted, size: 20)),
            const SizedBox(width: 10),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(title,
                      style: TextStyle(
                          color: selected ? blue : navy,
                          fontWeight: FontWeight.w900)),
                  const SizedBox(height: 2),
                  Text(subtitle,
                      style: const TextStyle(
                          color: muted,
                          fontSize: 11,
                          fontWeight: FontWeight.w700)),
                ])),
          ]),
        ),
      ),
    );
  }

  Widget contactTypeSelector() =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Contact type',
            style: TextStyle(color: navy, fontWeight: FontWeight.w900)),
        const SizedBox(height: 8),
        Row(children: [
          typeCard('voter', Icons.badge_rounded, 'Matdata', 'EPIC required'),
          const SizedBox(width: 10),
          typeCard('personal', Icons.person_pin_circle_outlined, 'Personal',
              'EPIC optional'),
        ]),
        if (isPersonal) ...[
          const SizedBox(height: 8),
          const Text(
              'Personal contact voter count/print me default include nahi hoga.',
              style: TextStyle(
                  color: muted, fontSize: 11, fontWeight: FontWeight.w700)),
        ],
      ]);

  List<Widget> formChildren() => [
        photoPicker(),
        const SizedBox(height: 18),
        if (api.user?['role'] == 'admin') ...[
          contactTypeSelector(),
          const SizedBox(height: 14)
        ],
        if (formError != null) ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
                color: const Color(0xfffff1f3),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: rose.withValues(alpha: .25))),
            child: Text(formError!,
                style: const TextStyle(
                    color: navy, fontSize: 12, fontWeight: FontWeight.w800)),
          ),
          const SizedBox(height: 12),
        ],
        formField('name', icon: Icons.person_outline, required: true),
        const SizedBox(height: 12),
        formField('guardianName', icon: Icons.family_restroom_outlined),
        const SizedBox(height: 12),
        formField('houseNumber', icon: Icons.home_outlined),
        const SizedBox(height: 12),
        const Text('Gender',
            style: TextStyle(color: navy, fontWeight: FontWeight.w900)),
        const SizedBox(height: 8),
        Row(children: [
          genderOption('male', 'Male', Icons.male_rounded),
          const SizedBox(width: 9),
          genderOption('female', 'Female', Icons.female_rounded),
          const SizedBox(width: 9),
          genderOption('other', 'Other', Icons.person_outline_rounded),
        ]),
        const SizedBox(height: 12),
        formField('age',
            icon: Icons.cake_outlined,
            keyboardType: TextInputType.number,
            required: !isPersonal),
        const SizedBox(height: 12),
        monthDayField('dob', icon: Icons.calendar_today_outlined),
        const SizedBox(height: 12),
        formField('mobile',
            icon: Icons.phone_outlined, keyboardType: TextInputType.phone),
        const SizedBox(height: 12),
        formField('altMobile',
            icon: Icons.phone_android_outlined,
            keyboardType: TextInputType.phone),
        const SizedBox(height: 12),
        formField('voterId',
            icon: isPersonal ? Icons.badge_outlined : Icons.badge_rounded,
            required: false,
            helperText: 'यदि उपलब्ध हो तो EPIC दर्ज करें (उदा. ABC1234567)'),
        const SizedBox(height: 12),
        formField('address', icon: Icons.location_on_outlined),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          value: partyPreference,
          decoration: const InputDecoration(
              labelText: 'पार्टी', prefixIcon: Icon(Icons.how_to_vote)),
          items: const [
            DropdownMenuItem(value: 'congress', child: Text('✋ Congress')),
            DropdownMenuItem(value: 'bjp', child: Text('🪷 BJP')),
            DropdownMenuItem(value: 'nota', child: Text('NOTA')),
            DropdownMenuItem(value: 'other', child: Text('◆ अन्य पार्टी')),
            DropdownMenuItem(value: 'undecided', child: Text('पार्टी तय नहीं')),
          ],
          onChanged: (v) => setState(() => partyPreference = v ?? 'undecided'),
        ),
        const SizedBox(height: 12),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('More information',
              style: TextStyle(color: navy, fontWeight: FontWeight.w900)),
          children: [
            formField('occupation', icon: Icons.work_outline),
            const SizedBox(height: 12),
            formField('education', icon: Icons.school_outlined),
            const SizedBox(height: 12),
            formField('notes', icon: Icons.notes_outlined),
            const SizedBox(height: 12),
            formField('ward', icon: Icons.location_city_outlined),
            const SizedBox(height: 12),
            formField('booth', icon: Icons.how_to_vote_outlined),
          ],
        ),
      ];

  @override
  Widget build(BuildContext context) {
    final mobile = MediaQuery.sizeOf(context).width < 700;
    final title = widget.voter == null ? 'Add new contact' : 'Edit contact';
    final subtitle = isPersonal
        ? 'Save personal contact without EPIC'
        : 'Save matdata contact';
    final form = ListView(
        padding: EdgeInsets.fromLTRB(16, mobile ? 12 : 18, 16, 22),
        shrinkWrap: !mobile,
        children: formChildren());
    if (mobile) {
      return Dialog.fullscreen(
        child: Scaffold(
          backgroundColor: const Color(0xfff7f8fb),
          appBar: AppBar(
            backgroundColor: Colors.white,
            foregroundColor: navy,
            elevation: 0,
            leading: IconButton(
                onPressed: saving ? null : () => Navigator.pop(context),
                icon: const Icon(Icons.arrow_back_rounded)),
            title:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title,
                  style: const TextStyle(
                      fontSize: 17, fontWeight: FontWeight.w900)),
              Text(subtitle,
                  style: const TextStyle(color: muted, fontSize: 11)),
            ]),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: FilledButton.icon(
                  onPressed: saving ? null : save,
                  icon: saving
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.save_rounded, size: 18),
                  label: const Text('Save'),
                ),
              )
            ],
          ),
          body: form,
        ),
      );
    }
    return AlertDialog(
      title: Text(title),
      content: SizedBox(width: 520, height: 680, child: form),
      actions: [
        TextButton(
            onPressed: saving ? null : () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton.icon(
            onPressed: saving ? null : save,
            icon: saving
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.save),
            label: Text(saving ? 'Saving...' : 'Save')),
      ],
    );
  }
}

String formatMonthDay(dynamic value) {
  final parsed = DateTime.tryParse('$value');
  if (parsed == null) return '-';
  return DateFormat('dd MMMM').format(parsed.toLocal());
}

String voterFieldLabel(String key) =>
    {
      'name': 'नाम',
      'guardianName': 'पिता / पति का नाम',
      'age': 'उम्र',
      'dob': 'जन्म तिथि',
      'gender': 'लिंग',
      'mobile': 'मोबाइल नंबर',
      'altMobile': 'वैकल्पिक मोबाइल',
      'voterId': 'मतदाता पहचान पत्र (EPIC)',
      'houseNumber': 'घर संख्या',
      'address': 'पता',
      'occupation': 'व्यवसाय',
      'education': 'शिक्षा',
      'notes': 'टिप्पणी',
      'ward': 'वार्ड ID',
      'booth': 'बूथ ID',
    }[key] ??
    key;

int _supportCount(Map data, String key) => (data['support'] as List? ?? [])
    .where((e) => e['_id'] == key)
    .fold<int>(0, (sum, e) => sum + ((e['count'] ?? 0) as num).toInt());

int _number(dynamic value) =>
    value is num ? value.toInt() : int.tryParse('$value') ?? 0;
