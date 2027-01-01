import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:file_picker/file_picker.dart';
import 'package:go_router/go_router.dart';

import '../../../core/models/ar_capture_state.dart';
import '../../../core/services/ai_generation_service.dart';
import '../../../core/services/dataset_service.dart';
import '../../../core/services/debug_service.dart';
import '../../../shared/models/furniture_item.dart';
import '../../../shared/models/generate_room_request.dart';
import '../../../shared/providers/app_state_provider.dart';

class TestScreen extends ConsumerStatefulWidget {
  const TestScreen({super.key});

  @override
  ConsumerState<TestScreen> createState() => _TestScreenState();
}

class _TestScreenState extends ConsumerState<TestScreen> {
  bool _simulateUpload = false; // false = LiDAR mode, true = monocular simulation
  bool _isRunning = false;
  String _progressMessage = '';
  String? _error;
  List<FurnitureItem> _results = [];
  String? _depthSource;
  String? _savedPath;
  GenerationCancelToken? _cancelToken;

  // Debug log fetched from /debug/sizing-log/json after each run.
  // null = not fetched yet, [] = fetched but empty (DEBUG_SIZING not set).
  List<Map<String, dynamic>>? _debugLogs;
  bool _isSavingLog = false;

  // ── Saved session loader ────────────────────────────────────────────────
  List<ScanSession> _savedSessions = [];
  bool _loadingSessions = false;
  String? _sessionsError;
  String? _openingSessionName;
  String? _loadedSessionName;

  @override
  void initState() {
    super.initState();
    _refreshSessions();
  }

  Future<void> _refreshSessions() async {
    setState(() {
      _loadingSessions = true;
      _sessionsError = null;
    });
    try {
      final sessions = await DebugService().listSessions();
      if (mounted) setState(() => _savedSessions = sessions);
    } catch (e) {
      if (mounted) setState(() => _sessionsError = e.toString());
    } finally {
      if (mounted) setState(() => _loadingSessions = false);
    }
  }

  Future<void> _loadSession(ScanSession session) async {
    setState(() => _openingSessionName = session.scanFile);
    try {
      final service = DebugService();
      final jsonFile = await service.downloadSessionFile(session.scanFile);
      final photoName = session.photoFile;
      final photo = photoName == null
          ? null
          : await service.downloadSessionFile(photoName);
      final data = jsonDecode(await jsonFile.readAsString())
          as Map<String, dynamic>;
      if (mounted) _applySession(session.scanFile, data, photo);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Load failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _openingSessionName = null);
    }
  }

  void _applySession(String name, Map<String, dynamic> data, File? photo) {
    final scanMap = data['scan'] as Map<String, dynamic>?;
    final arMap   = data['ar_capture'] as Map<String, dynamic>?;

    if (scanMap == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Invalid session file: missing "scan" key')),
      );
      return;
    }

    // Normalise both camelCase (scan_only saves) and snake_case (full dataset saves)
    final floorPlan = scanMap['floorPlanPoints'] ?? scanMap['floor_plan_points'];
    final height    = scanMap['heightMeters']    ?? scanMap['height_m'];

    final spatialData = <String, dynamic>{
      'captureMode':     scanMap['captureMode'] ?? 'standard',
      'floorPlanPoints': floorPlan,
      'heightMeters':    height,
      'ceilingY':        scanMap['ceilingY'],
      'floorY':          scanMap['floorY'],
      'cornerCount':     scanMap['cornerCount'] ?? scanMap['corner_count'],
      'hasDepthMap':     scanMap['hasDepthMap'] ?? false,
      'hasMeshAnchors':  scanMap['hasMeshAnchors'] ?? false,
      'meshAnchors':     scanMap['meshAnchors'],
    };

    final notifier = ref.read(appStateProvider.notifier)
      ..setScanSpatialData(spatialData)
      ..setScanCompleted();

    if (arMap != null) {
      notifier.setARCaptureState(ARCaptureState.fromMap(arMap));
    }
    // The imagePath inside the JSON points at the phone that captured it, so
    // use the photo downloaded alongside the scan.
    if (photo != null) notifier.setUploadedImage(photo);

    setState(() => _loadedSessionName = name);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Loaded: $name')),
    );
  }

  Future<void> _pickPhoto() async {
    // FileType.custom opens the Files app on iOS instead of the photo library.
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png', 'heic', 'heif', 'webp'],
      allowMultiple: false,
    );
    final path = result?.files.single.path;
    if (path != null) {
      ref.read(appStateProvider.notifier).setUploadedImage(File(path));
    }
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  Future<void> _runAnalysis() async {
    final appState = ref.read(appStateProvider);
    final image = appState.uploadedImage;
    if (image == null) {
      setState(() => _error = 'No image available. Take a photo on the home screen first.');
      return;
    }

    final token = GenerationCancelToken();
    setState(() {
      _isRunning = true;
      _progressMessage = 'Starting…';
      _error = null;
      _results = [];
      _savedPath = null;
      _cancelToken = token;
      _debugLogs = null;
    });

    // Clear stale debug files so logs shown after the run are fresh.
    try { await DebugService().clearSizingLog(); } catch (_) {}

    try {
      final ar = appState.arCaptureState;
      final rawFloorPlan = appState.scanSpatialData?['floorPlanPoints'] as List?;
      final hasSpatial = !_simulateUpload && ar != null && ar.hasDepth && rawFloorPlan != null;
      final hasFloorPlan = _simulateUpload && rawFloorPlan != null;

      final parsedFloorPlan = rawFloorPlan
          ?.map((p) => Map<String, dynamic>.from(p as Map))
          .toList();

      final request = GenerateRoomRequest(
        roomType: appState.selectedRoomType?.id ?? 'living_room',
        style: appState.selectedStyle?.id ?? 'modern',
        color: appState.selectedColorOption?.id ?? 'neutral',
        imagePath: image.path,
        extrinsics: hasSpatial ? ar.extrinsics : null,
        intrinsics: hasSpatial ? ar.intrinsics : null,
        depthMapPng: hasSpatial ? ar.depthMapPng : null,
        depthMinMeters: hasSpatial ? ar.depthMinMeters : null,
        depthMaxMeters: hasSpatial ? ar.depthMaxMeters : null,
        floorPlanPoints: (hasSpatial || hasFloorPlan) ? parsedFloorPlan : null,
        roomHeightMeters: hasFloorPlan
            ? (appState.scanSpatialData?['heightMeters'] as num?)?.toDouble()
            : null,
        directSegment: true,
      );

      final response = await AIGenerationService().generateRoomWithProgress(
        request,
        cancelToken: token,
        timeout: const Duration(minutes: 15),
        onProgress: (p) {
          if (mounted) setState(() => _progressMessage = p.message.isNotEmpty ? p.message : p.stage);
        },
      );

      final items = response.furnitureSegments?.items ?? [];
      setState(() {
        _results = items;
        _depthSource = response.furnitureSegments?.depthSource;
        _isRunning = false;
        _progressMessage = '';
        _cancelToken = null;
      });

      // Fetch debug JSON logs produced during the run (empty when
      // DEBUG_SIZING is not set on the backend).
      try {
        final logs = await DebugService().fetchSizingLogJson();
        if (mounted) setState(() => _debugLogs = logs);
      } catch (_) {
        if (mounted) setState(() => _debugLogs = []);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e is GenerationCancelled ? 'Cancelled.' : e.toString();
          _isRunning = false;
          _progressMessage = '';
          _cancelToken = null;
        });
      }
    }
  }

  Future<void> _saveDebugLog() async {
    setState(() => _isSavingLog = true);
    try {
      final path = await DebugService().saveSizingLog();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Saved: ${path.split('/').last}'),
            duration: const Duration(seconds: 6),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Save failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isSavingLog = false);
    }
  }

  Future<void> _saveScanOnly() async {
    final appState = ref.read(appStateProvider);
    final scan = appState.scanSpatialData;
    final ar = appState.arCaptureState;
    if (scan == null && ar == null) return;

    try {
      final path = await DatasetService.saveSession(
        mode: 'scan_only',
        scanSummary: scan ?? {},
        arCaptureJson: ar?.toJson(),
        furniture: const [],
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Scan saved: ${path.split('/').last}')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Save failed: $e')),
        );
      }
    }
  }

  Future<void> _saveDataset() async {
    final appState = ref.read(appStateProvider);
    final scan = appState.scanSpatialData;

    final floorPlanPoints = scan?['floorPlanPoints'] as List? ?? [];
    final heightM = (scan?['heightMeters'] as num?)?.toDouble();
    final cornerCount = floorPlanPoints.length;

    double areaM2 = 0;
    if (floorPlanPoints.length >= 3) {
      // Shoelace formula on XZ floor plan points
      final pts = floorPlanPoints
          .map((p) => (p as Map<String, dynamic>))
          .toList();
      double area = 0;
      final n = pts.length;
      for (var i = 0; i < n; i++) {
        final j = (i + 1) % n;
        final xi = (pts[i]['x'] as num).toDouble();
        final zi = (pts[i]['z'] as num).toDouble();
        final xj = (pts[j]['x'] as num).toDouble();
        final zj = (pts[j]['z'] as num).toDouble();
        area += xi * zj - xj * zi;
      }
      areaM2 = (area.abs() / 2).toDouble();
      areaM2 = double.parse(areaM2.toStringAsFixed(2));
    }

    try {
      final ar = appState.arCaptureState;
      final path = await DatasetService.saveSession(
        mode: _simulateUpload ? 'estimated' : 'lidar',
        scanSummary: {
          'floor_plan_points': floorPlanPoints,
          'height_m': heightM,
          'area_m2': areaM2,
          'corner_count': cornerCount,
        },
        arCaptureJson: ar?.toJson(),
        furniture: _results,
      );
      setState(() => _savedPath = path);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Saved: $path')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Save failed: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final appState = ref.watch(appStateProvider);
    final image = appState.uploadedImage;
    final scan = appState.scanSpatialData;
    final floorPlanPoints = scan?['floorPlanPoints'] as List?;
    final heightM = (scan?['heightMeters'] as num?)?.toDouble();
    final hasScan = floorPlanPoints != null && heightM != null;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Size Extraction Test'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // ── Load a past session ──────────────────────────────────────────
          Row(
            children: [
              Expanded(child: _SectionHeader('Load Saved Session')),
              IconButton(
                tooltip: 'Refresh list',
                icon: const Icon(Icons.refresh_rounded, size: 20),
                onPressed: _loadingSessions ? null : _refreshSessions,
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (_loadingSessions)
            const Center(child: Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: CircularProgressIndicator(strokeWidth: 2),
            ))
          else if (_sessionsError != null || _savedSessions.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(
                  _sessionsError != null
                      ? 'Could not reach the backend: $_sessionsError'
                      : 'No sessions found. Add scan_N.json and '
                          'ar_photo_N.jpg files to scan_n_photo/ on the backend '
                          'machine.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            )
          else
            ..._savedSessions.map((session) {
              final name = session.scanFile;
              final isLoaded = _loadedSessionName == name;
              final isOpening = _openingSessionName == name;
              return Card(
                color: isLoaded
                    ? Theme.of(context).colorScheme.primaryContainer
                    : null,
                margin: const EdgeInsets.only(bottom: 6),
                child: ListTile(
                  dense: true,
                  leading: Icon(
                    isLoaded ? Icons.check_circle_rounded : Icons.folder_outlined,
                    color: isLoaded
                        ? Theme.of(context).colorScheme.primary
                        : null,
                  ),
                  title: Text(name, style: const TextStyle(fontSize: 13)),
                  subtitle: Text(
                    session.photoFile ?? 'No matching photo',
                    style: const TextStyle(fontSize: 11),
                  ),
                  trailing: isOpening
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : isLoaded
                          ? null
                          : const Icon(Icons.download_rounded, size: 18),
                  onTap: isLoaded || _openingSessionName != null
                      ? null
                      : () => _loadSession(session),
                ),
              );
            }),

          // Photo picker — always shown once a session is loaded
          if (_loadedSessionName != null) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _pickPhoto,
              icon: Icon(image == null
                  ? Icons.add_photo_alternate_outlined
                  : Icons.swap_horiz_rounded),
              label: Text(image == null ? 'Pick Room Photo' : 'Change Photo'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(44),
              ),
            ),
            if (image == null) ...[
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'No photo for this session — pick the room photo from Files.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.error,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ],

          const SizedBox(height: 20),
          const Divider(),
          const SizedBox(height: 8),
          // ── Step 1 — Source data ─────────────────────────────────────────
          _SectionHeader('Step 1 — Source data'),
          const SizedBox(height: 8),
          _ScanSummaryCard(image: image, scan: scan, hasScan: hasScan),
          if (hasScan || appState.arCaptureState != null) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _saveScanOnly,
              icon: const Icon(Icons.save_rounded),
              label: const Text('Save Scan Data'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(44),
              ),
            ),
          ],
          const SizedBox(height: 16),
          _SectionHeader('Step 2 — Mode'),
          const SizedBox(height: 8),
          _ModeToggle(
            simulateUpload: _simulateUpload,
            hasSpatial: appState.arCaptureState?.hasDepth == true,
            hasScan: hasScan,
            onChanged: (v) => setState(() {
              _simulateUpload = v;
              _results = [];
              _depthSource = null;
              _savedPath = null;
            }),
          ),
          const SizedBox(height: 24),
          ElevatedButton.icon(
            onPressed: (image == null || _isRunning) ? null : _runAnalysis,
            icon: _isRunning
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.play_arrow_rounded),
            label: Text(_isRunning ? 'Analysing…' : 'Run Analysis'),
            style: ElevatedButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
          ),
          if (_isRunning) ...[
            const SizedBox(height: 8),
            Text(
              _progressMessage,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 4),
            TextButton(
              onPressed: () => _cancelToken?.cancel(),
              child: const Text('Cancel'),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          if (_results.isNotEmpty) ...[
            const SizedBox(height: 24),
            _SectionHeader(
              'Results (${_results.length} items'
              '${_depthSource != null ? ' · depth: $_depthSource' : ''})',
            ),
            const SizedBox(height: 8),
            ..._results.map((item) => _FurnitureResultTile(item: item)),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: _saveDataset,
              icon: const Icon(Icons.save_alt_rounded),
              label: const Text('Save Dataset'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(44),
              ),
            ),
            if (_savedPath != null) ...[
              const SizedBox(height: 8),
              Text(
                'Saved to Files app:\nOn My iPhone › Smart Decorator',
                style: Theme.of(context).textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
            ],
          ],

          // Debug log section — shown after every run, whether or not
          // DEBUG_SIZING is set.
          if (_debugLogs != null) ...[
            const SizedBox(height: 24),
            Row(
              children: [
                Expanded(
                  child: _SectionHeader(
                    _debugLogs!.isEmpty
                        ? 'Debug Log (not available)'
                        : 'Debug Log (${_debugLogs!.length} items)',
                  ),
                ),
                if (_debugLogs!.isNotEmpty)
                  TextButton.icon(
                    onPressed: _isSavingLog ? null : _saveDebugLog,
                    icon: _isSavingLog
                        ? const SizedBox(
                            width: 14, height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.download_rounded, size: 16),
                    label: const Text('Save ZIP'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (_debugLogs!.isEmpty)
              _DebugHintCard()
            else
              ..._debugLogs!.asMap().entries.map(
                (e) => _DebugLogCard(index: e.key, entry: e.value),
              ),
          ],
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  const _SectionHeader(this.title);

  @override
  Widget build(BuildContext context) => Text(
        title,
        style: Theme.of(context)
            .textTheme
            .labelLarge
            ?.copyWith(color: Theme.of(context).colorScheme.primary),
      );
}

class _ScanSummaryCard extends StatelessWidget {
  final File? image;
  final Map<String, dynamic>? scan;
  final bool hasScan;

  const _ScanSummaryCard({
    required this.image,
    required this.scan,
    required this.hasScan,
  });

  @override
  Widget build(BuildContext context) {
    final floorPlanPoints = scan?['floorPlanPoints'] as List?;
    final heightM = (scan?['heightMeters'] as num?)?.toDouble();
    final cornerCount = floorPlanPoints?.length ?? 0;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (image != null)
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.file(image!, width: 80, height: 80, fit: BoxFit.cover),
              )
            else
              Container(
                width: 80,
                height: 80,
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.image_not_supported_outlined),
              ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    image != null ? 'Photo ready' : 'No photo — take one on home screen',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 4),
                  if (hasScan) ...[
                    Text(
                      'Height: ${heightM?.toStringAsFixed(2)} m',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    Text(
                      'Corners: $cornerCount',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ] else
                    Text(
                      'No scan data — scan the room first',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: Theme.of(context).colorScheme.error,
                          ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ModeToggle extends StatelessWidget {
  final bool simulateUpload;
  final bool hasSpatial;
  final bool hasScan;
  final ValueChanged<bool> onChanged;

  const _ModeToggle({
    required this.simulateUpload,
    required this.hasSpatial,
    required this.hasScan,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return RadioGroup<bool>(
      groupValue: simulateUpload,
      onChanged: (value) {
        if (value == false && hasSpatial) {
          onChanged(false);
        } else if (value == true && hasScan) {
          onChanged(true);
        }
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          RadioListTile<bool>(
            value: false,
            title: const Text('LiDAR mode'),
            subtitle: Text(
              hasSpatial
                  ? 'Uses real depth map + camera pose from the scan'
                  : 'Not available — requires a photo captured during scan',
            ),
            contentPadding: EdgeInsets.zero,
          ),
          RadioListTile<bool>(
            value: true,
            title: const Text('Upload simulation'),
            subtitle: Text(
              hasScan
                  ? 'Strips extrinsics/depth map, uses monocular depth + floor plan'
                  : 'Not available — requires scan data (floor plan + height)',
            ),
            contentPadding: EdgeInsets.zero,
          ),
        ],
      ),
    );
  }
}

class _FurnitureResultTile extends StatelessWidget {
  final FurnitureItem item;

  const _FurnitureResultTile({required this.item});

  @override
  Widget build(BuildContext context) {
    final d = item.dimensionsM;
    final hasSize = d != null;

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        onTap: () => context.push('/furniture-matches', extra: item),
        leading: item.cropImage.isNotEmpty
            ? ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: Image.memory(
                  base64Decode(item.cropImage.contains(',')
                      ? item.cropImage.split(',').last
                      : item.cropImage),
                  width: 56,
                  height: 56,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => const Icon(Icons.chair),
                ),
              )
            : const Icon(Icons.chair),
        title: Text(
          '${item.label}  (${(item.confidence * 100).toStringAsFixed(0)}%)',
        ),
        subtitle: hasSize
            ? Text(
                'W ${d.widthM.toStringAsFixed(2)} m  '
                'D ${d.depthM.toStringAsFixed(2)} m  '
                'H ${d.heightM.toStringAsFixed(2)} m',
              )
            : const Text('Size not computed'),
        trailing: hasSize
            ? const Icon(Icons.straighten_rounded, size: 18)
            : const Icon(Icons.help_outline_rounded, size: 18),
      ),
    );
  }
}

// ── Debug log widgets ────────────────────────────────────────────────────────

class _DebugHintCard extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.info_outline_rounded,
                size: 18, color: Theme.of(context).colorScheme.secondary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'No debug data for this run.\n'
                'Add DEBUG_SIZING=true to backend/.env and restart the server.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One card per debug JSON file (= one furniture item's sizing calculation).
class _DebugLogCard extends StatelessWidget {
  final int index;
  final Map<String, dynamic> entry;

  const _DebugLogCard({required this.index, required this.entry});

  @override
  Widget build(BuildContext context) {
    final filename = entry['filename'] as String? ?? '';
    final content = entry['content'] as Map<String, dynamic>? ?? {};
    final path = content['path'] as String? ?? '?';
    final label = content['label'] as String? ?? '';
    final result = content['result'] as Map<String, dynamic>?;
    final isLidar = path == 'lidar';

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        leading: CircleAvatar(
          radius: 14,
          backgroundColor: isLidar
              ? Colors.blue.shade100
              : Colors.orange.shade100,
          child: Text(
            '${index + 1}',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: isLidar ? Colors.blue.shade800 : Colors.orange.shade800,
            ),
          ),
        ),
        title: Text(
          label.isNotEmpty
              ? '${index + 1}. $label'
              : 'Item ${index + 1}',
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          '$path path'
          '${result != null
              ? '  ·  W ${_fmt(result['width_m'])}  D ${_fmt(result['depth_m'])}  H ${_fmt(result['height_m'])}'
              : '  ·  No result'}',
          style: const TextStyle(fontSize: 12),
        ),
        children: [
          _KeyValuesSection(content: content, isLidar: isLidar),
          const SizedBox(height: 10),
          _RawJsonSection(filename: filename, content: content),
        ],
      ),
    );
  }

  String _fmt(dynamic v) {
    if (v is num) return '${v.toStringAsFixed(3)} m';
    return '—';
  }
}

/// The most useful intermediate values, laid out for quick scanning.
class _KeyValuesSection extends StatelessWidget {
  final Map<String, dynamic> content;
  final bool isLidar;

  const _KeyValuesSection({required this.content, required this.isLidar});

  @override
  Widget build(BuildContext context) {
    final rows = <_KV>[];

    final maskShape = content['mask_shape'] as List?;
    final depthShape = content['depth_shape'] as List?;
    final depthRange = content['depth_range_m'] as List?;

    if (maskShape != null) rows.add(_KV('Mask size', '${maskShape[0]}×${maskShape[1]} px'));
    if (depthShape != null) rows.add(_KV('Depth map size', '${depthShape[0]}×${depthShape[1]} px'));
    if (depthRange != null) {
      rows.add(_KV('Depth range', '${_n(depthRange[0])} – ${_n(depthRange[1])} m'));
    }

    if (isLidar) {
      final intr = content['intrinsics_fxfycxcy'] as List?;
      final camImg = content['cam_img'] as List?;
      final angle = content['rotation_angle_deg'];
      final xSpan = content['footprint_x_span'] as List?;
      final zSpan = content['footprint_z_span'] as List?;
      final samples = content['samples'] as List?;

      if (camImg != null) rows.add(_KV('Camera image (from cx×2, cy×2)', '${_n(camImg[0])}×${_n(camImg[1])} px'));
      if (intr != null) rows.add(_KV('fx · fy · cx · cy', '${_n(intr[0])} · ${_n(intr[1])} · ${_n(intr[2])} · ${_n(intr[3])}'));
      if (angle != null) rows.add(_KV('Room rotation angle', '${_n(angle)}°'));
      if (samples != null) rows.add(_KV('Valid floor samples', '${samples.length}'));
      if (xSpan != null) rows.add(_KV('Footprint X span → width', '${_n(xSpan[0])} to ${_n(xSpan[1])} m'));
      if (zSpan != null) rows.add(_KV('Footprint Z span → depth', '${_n(zSpan[0])} to ${_n(zSpan[1])} m'));
    } else {
      final hfov = content['assumed_hfov_deg'];
      final intr = content['intrinsics_fxfycxcy'] as List?;
      final depthInMask = content['depth_in_mask'] as Map?;
      final colSpan = content['col_span'] as List?;
      final rowSpan = content['row_span'] as List?;
      final validCount = content['valid_sample_count'];
      final totalCount = content['mask_pixel_count'];

      if (hfov != null) rows.add(_KV('Assumed HFOV', '${_n(hfov)}°'));
      if (intr != null) rows.add(_KV('fx · fy · cx · cy', '${_n(intr[0])} · ${_n(intr[1])} · ${_n(intr[2])} · ${_n(intr[3])}'));
      if (validCount != null && totalCount != null) rows.add(_KV('Valid samples / mask px', '$validCount / $totalCount'));
      if (depthInMask != null) {
        rows.add(_KV('Depth in mask (min/med/max)', '${_n(depthInMask['min'])} / ${_n(depthInMask['median'])} / ${_n(depthInMask['max'])} m'));
        rows.add(_KV('Depth IQR (p25–p75)', '${_n(depthInMask['p25'])} – ${_n(depthInMask['p75'])} m'));
      }
      if (colSpan != null) rows.add(_KV('Column span → width', '${_n(colSpan[0])} – ${_n(colSpan[1])} px'));
      if (rowSpan != null) rows.add(_KV('Row span → height', '${_n(rowSpan[0])} – ${_n(rowSpan[1])} px'));
    }

    return Column(
      children: rows.map((kv) => _KVRow(kv: kv)).toList(),
    );
  }

  String _n(dynamic v) {
    if (v is double) return v.toStringAsFixed(v.abs() < 10 ? 3 : 1);
    if (v is num) return v.toString();
    return '$v';
  }
}

class _KV {
  final String key;
  final String value;
  const _KV(this.key, this.value);
}

class _KVRow extends StatelessWidget {
  final _KV kv;
  const _KVRow({required this.kv});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 5,
            child: Text(
              kv.key,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 4,
            child: Text(
              kv.value,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w600,
                  ),
              textAlign: TextAlign.right,
            ),
          ),
        ],
      ),
    );
  }
}

/// Full JSON in a monospace scrollable box with a copy button.
class _RawJsonSection extends StatelessWidget {
  final String filename;
  final Map<String, dynamic> content;

  const _RawJsonSection({required this.filename, required this.content});

  @override
  Widget build(BuildContext context) {
    final encoder = const JsonEncoder.withIndent('  ');
    final text = encoder.convert(content);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                filename,
                style: Theme.of(context).textTheme.labelSmall,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            IconButton(
              icon: const Icon(Icons.copy_rounded, size: 16),
              tooltip: 'Copy JSON',
              visualDensity: VisualDensity.compact,
              onPressed: () {
                Clipboard.setData(ClipboardData(text: text));
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Copied to clipboard'),
                    duration: Duration(seconds: 2),
                  ),
                );
              },
            ),
          ],
        ),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(8),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SelectableText(
              text,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
            ),
          ),
        ),
      ],
    );
  }
}
