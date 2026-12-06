import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/api_client.dart';
import '../../core/theme.dart';

class DesktopFolderSyncCard extends StatefulWidget {
  const DesktopFolderSyncCard({super.key, this.onCompleted});

  final VoidCallback? onCompleted;

  @override
  State<DesktopFolderSyncCard> createState() => _DesktopFolderSyncCardState();
}

class _DesktopFolderSyncCardState extends State<DesktopFolderSyncCard> {
  static const _prefFolderKey = 'desktop_sync_folder_v1';
  static const _prefPartsKey = 'desktop_sync_parts_v1';

  final _pathCtrl = TextEditingController();
  final _partsCtrl = TextEditingController(text: 'all');

  bool get _isWindows => !kIsWeb && Platform.isWindows;

  // Local Windows direct run state
  bool _runningLocal = false;
  String _localStatusText = '';
  int _fileIndex = 0;
  int _totalFiles = 0;
  int _pageIndex = 0;
  int _totalPages = 0;
  int _totalSynced = 0;
  Process? _proc;

  // Windows background Watch Worker state
  bool _watchingDesktop = false;
  String _watchStatusText = '';
  Process? _watchProc;

  // Remote Queue Job state (Mobile & Desktop)
  bool _submittingJob = false;
  Map<String, dynamic>? _activeJob;
  String _lastCompletedJobId = '';
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    _initPrefsAndJobs();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _proc?.kill();
    _watchProc?.kill();
    _pathCtrl.dispose();
    _partsCtrl.dispose();
    super.dispose();
  }

  Future<void> _initPrefsAndJobs() async {
    final prefs = await SharedPreferences.getInstance();
    final savedFolder = prefs.getString(_prefFolderKey);
    final savedParts = prefs.getString(_prefPartsKey);
    if (!mounted) return;
    if (savedFolder != null && savedFolder.isNotEmpty) {
      _pathCtrl.text = savedFolder;
    }
    if (savedParts != null && savedParts.isNotEmpty) {
      _partsCtrl.text = savedParts;
    }
    await _refreshJobs();
  }

  Future<void> _savePrefs() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefFolderKey, _pathCtrl.text.trim());
    await prefs.setString(
      _prefPartsKey,
      _partsCtrl.text.trim().isEmpty ? 'all' : _partsCtrl.text.trim(),
    );
  }

  String? _resolveScriptPath() {
    if (!_isWindows) return null;
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final candidates = [
      '$exeDir\\ocr_bundle\\desktop_folder_sync.py',
      '$exeDir\\desktop_folder_sync.py',
      'C:\\Users\\pc\\Downloads\\Politics-main\\Politics-main\\backend\\python\\desktop_folder_sync.py',
      '${Directory.current.path}\\..\\backend\\python\\desktop_folder_sync.py',
      '${Directory.current.path}\\backend\\python\\desktop_folder_sync.py',
    ];
    for (final c in candidates) {
      if (File(c).existsSync()) return c;
    }
    return null;
  }

  String _resolvePythonCommand() {
    if (!_isWindows) return 'python';
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final bundledPy = '$exeDir\\ocr_bundle\\python\\python.exe';
    if (File(bundledPy).existsSync()) return bundledPy;
    return 'python';
  }

  Future<void> _browseFolder() async {
    if (!_isWindows) return;
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: 'PDF फ़ोल्डर चुनें (जैसे Final Publication 21.02.2026)',
    );
    if (dir != null && dir.isNotEmpty) {
      setState(() => _pathCtrl.text = dir);
      await _savePrefs();
    }
  }

  Future<void> _refreshJobs() async {
    if (api.token == null || api.token!.isEmpty) return;
    try {
      final res = await api.get('/api/import/desktop-sync-jobs');
      if (!mounted) return;
      final jobs = List<Map<String, dynamic>>.from(
        (res['jobs'] as List? ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map)),
      );
      if (jobs.isEmpty) {
        _stopPolling();
        return;
      }
      final latest = jobs.first;
      final status = (latest['status'] ?? '').toString();
      final jobId = (latest['_id'] ?? latest['id'] ?? '').toString();
      final prevStatus = (_activeJob?['status'] ?? '').toString();
      setState(() => _activeJob = latest);

      if (status == 'queued' || status == 'pending' || status == 'running') {
        _ensurePolling();
      } else {
        _stopPolling();
        if (status == 'completed' &&
            (prevStatus == 'queued' || prevStatus == 'pending' || prevStatus == 'running') &&
            jobId.isNotEmpty &&
            jobId != _lastCompletedJobId) {
          _lastCompletedJobId = jobId;
          widget.onCompleted?.call();
        }
      }
    } catch (_) {}
  }

  void _ensurePolling() {
    if (_pollTimer != null && _pollTimer!.isActive) return;
    _pollTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      _refreshJobs();
    });
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  Future<void> _queueRemoteJob() async {
    final targetPath = _pathCtrl.text.trim();
    if (targetPath.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('कृपया Desktop फ़ोल्डर या PDF का path डालें।')),
      );
      return;
    }
    final parts =
        _partsCtrl.text.trim().isEmpty ? 'all' : _partsCtrl.text.trim();
    await _savePrefs();
    setState(() => _submittingJob = true);
    try {
      final res = await api.post('/api/import/desktop-sync-jobs', {
        'folderPath': targetPath,
        'partsFilter': parts,
      });
      if (!mounted) return;
      final job = res['job'] is Map
          ? Map<String, dynamic>.from(res['job'] as Map)
          : res;
      setState(() => _activeJob = job);
      _ensurePolling();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Job भेजने में समस्या: $e')),
      );
    } finally {
      if (mounted) setState(() => _submittingJob = false);
    }
  }

  Future<void> _cancelRemoteJob() async {
    final jobId = (_activeJob?['_id'] ?? _activeJob?['id'] ?? '').toString();
    if (jobId.isEmpty) return;
    try {
      final res = await api.patch(
        '/api/import/desktop-sync-jobs/$jobId',
        {'status': 'cancelled'},
      );
      if (!mounted) return;
      final job = res['job'] is Map
          ? Map<String, dynamic>.from(res['job'] as Map)
          : res;
      setState(() => _activeJob = job);
      _stopPolling();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('रोकने में समस्या: $e')),
      );
    }
  }

  Future<void> _toggleWatchWorker() async {
    if (_watchingDesktop) {
      _watchProc?.kill();
      setState(() {
        _watchingDesktop = false;
        _watchProc = null;
        _watchStatusText = 'Mobile listener बंद कर दिया गया।';
      });
      return;
    }
    final scriptPath = _resolveScriptPath();
    if (scriptPath == null) {
      setState(() => _watchStatusText = 'desktop_folder_sync.py नहीं मिला।');
      return;
    }
    final token = api.token;
    if (token == null || token.isEmpty) {
      setState(() => _watchStatusText = 'कृपया पहले लॉगिन करें।');
      return;
    }
    try {
      final proc = await Process.start(
        _resolvePythonCommand(),
        [
          scriptPath,
          '--watch',
          '--base-url',
          api.baseUrl,
          '--token',
          token,
        ],
        runInShell: false,
      );
      _watchProc = proc;
      setState(() {
        _watchingDesktop = true;
        _watchStatusText = 'Laptop Watch Worker चालू है — Mobile से आने वाले folder jobs अपने आप चलेंगे।';
      });
      proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        if (!mounted || line.trim().isEmpty) return;
        try {
          final ev = jsonDecode(line) as Map<String, dynamic>;
          final type = ev['type'];
          setState(() {
            if (type == 'job_claimed') {
              _watchStatusText = '📥 Mobile Job मिला: ${ev['folderPath']}';
            } else if (type == 'page_done') {
              _watchStatusText =
                  '⚙️ [${ev['fileIndex']}/${ev['totalFiles']}] पेज ${ev['page']}/${ev['totalPages']} (${ev['synced'] ?? 0} मतदाता)';
            } else if (type == 'job_completed') {
              _watchStatusText =
                  '✅ Mobile Job पूरा (${ev['synced'] ?? 0} मतदाता)। अगला job सुन रहा है…';
              widget.onCompleted?.call();
            } else if (type == 'error' || type == 'file_error') {
              _watchStatusText = '⚠️ ${ev['message']}';
            }
          });
        } catch (_) {}
      });
      final code = await proc.exitCode;
      if (!mounted) return;
      setState(() {
        _watchingDesktop = false;
        _watchProc = null;
        if (code != 0 && !_watchStatusText.startsWith('⚠️')) {
          _watchStatusText = 'Watch Worker कोड $code के साथ बंद हुआ।';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _watchingDesktop = false;
        _watchProc = null;
        _watchStatusText = 'Watch Error: $e';
      });
    }
  }

  Future<void> _startLocalSync() async {
    final targetPath = _pathCtrl.text.trim();
    if (targetPath.isEmpty) {
      setState(() => _localStatusText = 'कृपया फ़ोल्डर या PDF का path डालें।');
      return;
    }
    await _savePrefs();
    final scriptPath = _resolveScriptPath();
    if (scriptPath == null) {
      setState(() => _localStatusText = 'desktop_folder_sync.py नहीं मिला।');
      return;
    }
    final token = api.token;
    if (token == null || token.isEmpty) {
      setState(() => _localStatusText = 'कृपया पहले लॉगिन करें।');
      return;
    }

    setState(() {
      _runningLocal = true;
      _fileIndex = 0;
      _totalFiles = 0;
      _pageIndex = 0;
      _totalPages = 0;
      _totalSynced = 0;
      _localStatusText = 'Laptop CPU पर PDF स्कैन शुरू हो रहा है…';
    });

    try {
      final proc = await Process.start(
        _resolvePythonCommand(),
        [
          scriptPath,
          '--path',
          targetPath,
          '--base-url',
          api.baseUrl,
          '--token',
          token,
          '--parts',
          _partsCtrl.text.trim().isEmpty ? 'all' : _partsCtrl.text.trim(),
        ],
        runInShell: false,
      );
      _proc = proc;

      proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        if (!mounted || line.trim().isEmpty) return;
        try {
          final ev = jsonDecode(line) as Map<String, dynamic>;
          final type = ev['type'];
          setState(() {
            if (type == 'scan_done') {
              _totalFiles = (ev['totalFiles'] as num?)?.toInt() ?? 0;
              _localStatusText = 'कुल $_totalFiles PDF मिलीं। OCR शुरू हो रहा है…';
            } else if (type == 'file_start') {
              _fileIndex = (ev['fileIndex'] as num?)?.toInt() ?? 0;
              _totalFiles = (ev['totalFiles'] as num?)?.toInt() ?? _totalFiles;
              _pageIndex = 0;
              _totalPages = (ev['totalPages'] as num?)?.toInt() ?? 0;
              _localStatusText =
                  '[$_fileIndex/$_totalFiles] ${ev['file']} पढ़ा जा रहा है…';
            } else if (type == 'page_done') {
              _pageIndex = (ev['page'] as num?)?.toInt() ?? _pageIndex;
              _totalPages = (ev['totalPages'] as num?)?.toInt() ?? _totalPages;
              _localStatusText =
                  '[$_fileIndex/$_totalFiles] पेज $_pageIndex/$_totalPages पूरा (${ev['synced'] ?? 0} मतदाता भेजे गए)';
            } else if (type == 'file_done') {
              _totalSynced += (ev['synced'] as num?)?.toInt() ?? 0;
              _localStatusText =
                  '✅ ${ev['file']} पूरा (${ev['synced']} मतदाता सेव)';
            } else if (type == 'file_error' || type == 'error') {
              _localStatusText = '⚠️ ${ev['message']}';
            } else if (type == 'all_done') {
              _localStatusText =
                  '🎉 पूरा! कुल $_totalFiles PDF से $_totalSynced मतदाता VPS पर सेव हो गए।';
            }
          });
        } catch (_) {}
      });

      final code = await proc.exitCode;
      if (!mounted) return;
      setState(() {
        _runningLocal = false;
        _proc = null;
        if (code != 0 && !_localStatusText.startsWith('⚠️')) {
          _localStatusText = 'प्रक्रिया कोड $code के साथ बंद हुई।';
        }
      });
      if (code == 0) widget.onCompleted?.call();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _runningLocal = false;
        _proc = null;
        _localStatusText = 'Error: $e';
      });
    }
  }

  Widget _buildActiveJobBanner() {
    final job = _activeJob;
    if (job == null) return const SizedBox.shrink();
    final status = (job['status'] ?? '').toString();
    final totalFiles = (job['totalFiles'] as num?)?.toInt() ?? 0;
    final fileIndex = ((job['currentFileIndex'] ?? job['fileIndex']) as num?)?.toInt() ?? 0;
    final totalPages = (job['totalPages'] as num?)?.toInt() ?? 0;
    final pageIndex = ((job['currentPage'] ?? job['pageIndex']) as num?)?.toInt() ?? 0;
    final syncedCount = ((job['totalSynced'] ?? job['syncedCount']) as num?)?.toInt() ?? 0;
    final statusMessage = (job['message'] ?? job['statusMessage'] ?? '').toString();
    final errorMsg = status == 'failed'
        ? (job['error'] ?? job['message'] ?? '').toString()
        : (job['error'] ?? '').toString();
    final isQueued = status == 'queued' || status == 'pending';
    final isActive = isQueued || status == 'running';

    Color badgeColor = blue;
    String badgeLabel = status;
    if (isQueued) {
      badgeColor = Colors.orange;
      badgeLabel = 'Desktop की प्रतीक्षा';
    } else if (status == 'running') {
      badgeColor = blue;
      badgeLabel = 'Desktop CPU चल रहा है';
    } else if (status == 'completed') {
      badgeColor = green;
      badgeLabel = 'पूरा हुआ';
    } else if (status == 'failed') {
      badgeColor = Colors.red;
      badgeLabel = 'त्रुटि';
    } else if (status == 'cancelled') {
      badgeColor = muted;
      badgeLabel = 'रद्द';
    }

    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: badgeColor.withValues(alpha: .07),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: badgeColor.withValues(alpha: .28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: .15),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  badgeLabel,
                  style: TextStyle(
                    color: badgeColor,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  (job['folderPath'] ?? '').toString(),
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: navy,
                  ),
                ),
              ),
              if (isActive)
                IconButton(
                  tooltip: 'रद्द करें',
                  visualDensity: VisualDensity.compact,
                  onPressed: _cancelRemoteJob,
                  icon: const Icon(Icons.stop_circle_outlined,
                      color: Colors.red, size: 20),
                )
              else
                IconButton(
                  tooltip: 'Refresh',
                  visualDensity: VisualDensity.compact,
                  onPressed: _refreshJobs,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                ),
            ],
          ),
          if (statusMessage.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              statusMessage,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: status == 'failed' ? Colors.red : navy,
              ),
            ),
          ],
          if (errorMsg.isNotEmpty && errorMsg != statusMessage) ...[
            const SizedBox(height: 4),
            Text(
              errorMsg,
              style: const TextStyle(fontSize: 12, color: Colors.red),
            ),
          ],
          if (status == 'running' && totalPages > 0) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: (pageIndex / totalPages).clamp(0, 1).toDouble(),
            ),
            const SizedBox(height: 4),
            Text(
              'PDF $fileIndex/$totalFiles • पेज $pageIndex/$totalPages • कुल सेव: $syncedCount मतदाता',
              style: const TextStyle(fontSize: 11, color: muted),
            ),
          ] else if (syncedCount > 0) ...[
            const SizedBox(height: 4),
            Text(
              'कुल सेव: $syncedCount मतदाता',
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: green,
              ),
            ),
          ],
          if (isQueued) ...[
            const SizedBox(height: 6),
            const Text(
              'टिप: अपने Laptop/Desktop पर ऐप में "Watch Worker" चालू रखें (या desktop_folder_sync.py --watch चलाएं), यह अपने आप उठकर सारा डेटा VPS पर अपलोड कर देगा।',
              style: TextStyle(fontSize: 11, color: muted),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final remoteActive = _activeJob != null &&
        ((_activeJob!['status'] == 'queued') ||
            (_activeJob!['status'] == 'pending') ||
            (_activeJob!['status'] == 'running'));

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: blue.withValues(alpha: .25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.bolt_rounded, color: blue),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Desktop Fast Folder Sync (Laptop CPU)',
                  style: TextStyle(
                    color: navy,
                    fontSize: 15,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              if (_isWindows)
                OutlinedButton.icon(
                  onPressed: _toggleWatchWorker,
                  icon: Icon(
                    _watchingDesktop
                        ? Icons.hearing_rounded
                        : Icons.desktop_windows_rounded,
                    size: 16,
                    color: _watchingDesktop ? green : blue,
                  ),
                  label: Text(
                    _watchingDesktop ? 'Watch चालू है' : 'Watch Worker',
                    style: TextStyle(
                      fontSize: 12,
                      color: _watchingDesktop ? green : blue,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            _isWindows
                ? 'यहाँ से पूरे फ़ोल्डर को Laptop CPU से स्कैन करें, या Watch Worker चालू करके Mobile से फ़ोल्डर अपलोड कमांड चलाएं।'
                : 'यहाँ अपने Laptop/Desktop का फ़ोल्डर Path डालकर यहीं से शुरू करें — आपका Desktop CPU सारे PDF का OCR करके डेटा सीधे VPS पर अपलोड कर देगा।',
            style: const TextStyle(color: muted, fontSize: 12),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _pathCtrl,
                  enabled: !_runningLocal && !_submittingJob,
                  decoration: const InputDecoration(
                    labelText: 'Desktop Folder या PDF Path',
                    hintText:
                        r'C:\Users\pc\Downloads\Final Publication 21.02.2026',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              if (_isWindows) ...[
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: _runningLocal ? null : _browseFolder,
                  icon: const Icon(Icons.folder_open_rounded),
                  label: const Text('Browse'),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              SizedBox(
                width: 145,
                child: TextField(
                  controller: _partsCtrl,
                  enabled: !_runningLocal && !_submittingJob,
                  decoration: const InputDecoration(
                    labelText: 'भाग (Parts)',
                    hintText: 'all या 185,186',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              if (_isWindows)
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _runningLocal ? null : _startLocalSync,
                    icon: Icon(_runningLocal
                        ? Icons.hourglass_top_rounded
                        : Icons.play_arrow_rounded),
                    label: Text(_runningLocal
                        ? 'Laptop OCR चल रहा है…'
                        : 'यहीं Fast Sync चलाएं'),
                  ),
                )
              else
                Expanded(
                  child: FilledButton.icon(
                    onPressed:
                        (_submittingJob || remoteActive) ? null : _queueRemoteJob,
                    icon: Icon(_submittingJob
                        ? Icons.hourglass_top_rounded
                        : Icons.rocket_launch_rounded),
                    label: Text(
                      remoteActive
                          ? 'Desktop पर काम चल रहा है…'
                          : 'Desktop CPU पर शुरू करें',
                    ),
                  ),
                ),
              if (_runningLocal) ...[
                const SizedBox(width: 8),
                IconButton(
                  tooltip: 'रोकें',
                  onPressed: () {
                    _proc?.kill();
                    setState(() {
                      _runningLocal = false;
                      _localStatusText = 'रोक दिया गया।';
                    });
                  },
                  icon: const Icon(Icons.stop_circle_outlined, color: Colors.red),
                ),
              ],
            ],
          ),
          if (_runningLocal && _totalPages > 0) ...[
            const SizedBox(height: 10),
            LinearProgressIndicator(
              value: (_pageIndex / _totalPages).clamp(0, 1).toDouble(),
            ),
          ],
          if (_localStatusText.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              _localStatusText,
              style: const TextStyle(
                color: navy,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          if (_watchStatusText.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              _watchStatusText,
              style: const TextStyle(
                color: green,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          _buildActiveJobBanner(),
        ],
      ),
    );
  }
}
