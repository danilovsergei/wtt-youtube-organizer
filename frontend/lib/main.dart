import 'dart:async';
import 'services/settings_service.dart';
import 'services/log_service.dart';
import 'services/app_update_service.dart';
import 'services/playback_progress_service.dart';
import 'services/user_database_sync_service.dart';
import 'services/supabase_management_service.dart';
import 'services/proxy_discovery_service.dart';
import 'services/stream_policy_service.dart';
import 'widgets/app_updates_dialog.dart';
import 'widgets/diagnostics_screen.dart';
import 'widgets/cloud_sync_screen.dart';
import 'widgets/filters_dialog.dart';
import 'widgets/linked_devices_screen.dart';
import 'widgets/tv_focusable.dart';
import 'widgets/tv_text_field_navigation_scope.dart';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'fullscreen/fullscreen_service.dart';
import 'data/database_service.dart';
import 'data/local_database.dart';
import 'video/ytdlp/ytdlp_service.dart';
import 'video/ytdlp/test_ytdlp.dart';
import 'video/video_player_service.dart';
import 'video/web_youtube_bridge.dart';

import 'package:media_kit/media_kit.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';

Future<void> main([List<String>? args]) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb) {
    await LogService.instance.initialize();
  }
  LogService.instance.installGlobalErrorHandlers();
  // Cap image cache to 15MB to prevent Android TV LowMemoryKiller (LMK) eviction
  PaintingBinding.instance.imageCache.maximumSizeBytes = 15 * 1024 * 1024;
  PaintingBinding.instance.imageCache.maximumSize = 30;
  if (!kIsWeb) {
    if (!isPlayStoreBuildRuntime()) {
      MediaKit.ensureInitialized();
    }
    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      await windowManager.ensureInitialized();
      WindowOptions windowOptions = const WindowOptions(
        size: Size(1280, 720),
        center: true,
      );
      windowManager.waitUntilReadyToShow(windowOptions, () async {
        await windowManager.show();
        await windowManager.focus();
      });
    }
  }

  final cliArgs = args ?? const <String>[];
  const isHermeticEnv = bool.fromEnvironment('HERMETIC', defaultValue: false);
  final useLocalDb = isHermeticEnv || cliArgs.contains('--local-db') || cliArgs.contains('--hermetic');

  if (useLocalDb) {
    DatabaseService.instance = LocalDatabaseService();
    YtDlpService.instance = TestYtDlpService();
  }

  await DatabaseService.instance.initialize();
  await filterController.loadSettings();
  await PlaybackProgressService.instance.loadProgress();
  await UserDatabaseSyncService.instance.initialize();
  unawaited(StreamPolicyService.instance.initialize());
  if (!isPlayStoreBuildRuntime()) {
    unawaited(ProxyDiscoveryService.instance.initialize());
  }
  runApp(const WttApp());
  filterController.fetchData();
}

class WttApp extends StatefulWidget {
  const WttApp({super.key});

  @override
  State<WttApp> createState() => _WttAppState();
}

class _WttAppState extends State<WttApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!isPlayStoreBuildRuntime()) {
      ProxyDiscoveryService.instance.onAppLifecycleStateChanged(state);
    }
  }

  @override
  void reassemble() {
    super.reassemble();
    // Refresh data on hot reload to handle potential code/model changes
    filterController.fetchData();
  }

  @override
  Widget build(BuildContext context) {
    return TvTextFieldNavigationScope(
      child: MaterialApp(
        title: _appDisplayTitle(),
        debugShowCheckedModeBanner: false,
        theme: _buildTheme(Brightness.light),
        darkTheme: _buildTheme(Brightness.dark),
        themeMode: ThemeMode.dark, // Default to dark as per mock
        builder: TvTextFieldNavigationScope.wrapAppChild,
        home: const MainScreen(),
      ),
    );
  }

  ThemeData _buildTheme(Brightness brightness) {
    final baseTheme = brightness == Brightness.dark
        ? ThemeData.dark()
        : ThemeData.light();
    return baseTheme.copyWith(
      scaffoldBackgroundColor: const Color(0xFF101922),
      colorScheme: baseTheme.colorScheme.copyWith(
        primary: const Color(0xFF0D7FF2),
        secondary: const Color(0xFF0D7FF2),
        surface: const Color(0xFF182634),
        onSurface: Colors.white,
      ),
      textTheme: GoogleFonts.splineSansTextTheme(
        baseTheme.textTheme,
      ).apply(bodyColor: Colors.white, displayColor: Colors.white),
      iconTheme: const IconThemeData(color: Colors.white),
    );
  }
}

// --- Data Models & Mock Data ---

enum TournamentType {
  champions('Champions'),
  contender('Contender'),
  feeder('Feeder'),
  smash('Smash'),
  youthContender('Youth');

  final String label;
  const TournamentType(this.label);
}

Widget _buildLivePillBadge(Key key) {
  return Container(
    key: key,
    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
    decoration: BoxDecoration(
      color: const Color(0xFFE53935),
      borderRadius: BorderRadius.circular(4),
    ),
    child: const Text(
      'LIVE',
      style: TextStyle(
        color: Colors.white,
        fontSize: 9,
        fontWeight: FontWeight.bold,
        letterSpacing: 0.5,
      ),
    ),
  );
}

class Tournament {
  final String id;
  final String name;
  final int year;
  final TournamentType type;
  final String location;
  final bool hasLive;

  const Tournament({
    required this.id,
    required this.name,
    required this.year,
    required this.type,
    required this.location,
    this.hasLive = false,
  });
}

class Match {
  final String id;
  final String title;
  final String tournamentId;
  final String date;
  final String time;
  final String imageUrl;
  final String tag;
  final String views;
  final String day;
  final String stage;
  final int stageOrder;
  final bool isBroadcastMatch;
  final DateTime? uploadDate;
  final String? youtubeId;
  final int? offsetSeconds;
  final int? durationSeconds;
  final int? session;
  final DateTime? effectiveTimestamp;
  final bool isLive;
  final int? startSq;

  const Match({
    required this.id,
    required this.title,
    required this.tournamentId,
    required this.date,
    required this.time,
    required this.imageUrl,
    required this.tag,
    required this.day,
    this.stage = '',
    this.stageOrder = 1,
    this.isBroadcastMatch = false,
    this.views = '',
    this.uploadDate,
    this.youtubeId,
    this.offsetSeconds,
    this.durationSeconds,
    this.session,
    this.effectiveTimestamp,
    this.isLive = false,
    this.startSq,
  });

  String get durationFormatted {
    if (durationSeconds == null || durationSeconds! <= 0) return '';
    final totalMinutes = (durationSeconds! / 60).round();
    if (totalMinutes < 60) {
      return '${totalMinutes}m';
    }
    final hours = totalMinutes ~/ 60;
    final minutes = totalMinutes % 60;
    if (minutes == 0) return '${hours}h';
    return '${hours}h ${minutes.toString().padLeft(2, '0')}m';
  }
}

class FilterController extends ChangeNotifier {
  List<Tournament> _allTournaments = [];
  List<Match> _allMatches = [];
  bool _isLoading = true;
  bool _isLoadingMoreTournaments = false;
  bool _hasMoreTournaments = false;
  int _fetchedTournamentOffset = 0;
  int _fetchGeneration = 0;
  bool _lastLoadMoreFailed = false;
  bool _isLoadingTournamentMatches = false;
  final Set<String> _loadedTournamentIds = {};
  static const int _tournamentPageSize = 20;

  bool get isLoadingMoreTournaments => _isLoadingMoreTournaments;
  bool get hasMoreTournaments => _hasMoreTournaments;
  bool get lastLoadMoreFailed => _lastLoadMoreFailed;
  bool get isLoadingTournamentMatches => _isLoadingTournamentMatches;

  Set<TournamentType> _selectedTypes = {};
  String _selectedTournamentId = '';
  Set<String>? _expandedDayKeys; // Tracks expanded days: "tournamentId_day"
  String _searchQuery = '';
  bool _showSingles = true;
  bool _showDoubles = false;
  Match? _selectedMatch;
  bool _hasUserSelectedMatch = false;
  bool get hasUserSelectedMatch => _hasUserSelectedMatch;
  void markMatchSelected() {
    _hasUserSelectedMatch = true;
    notifyListeners();
  }

  Set<String> get _safeExpandedDayKeys => _expandedDayKeys ??= {};

  List<Tournament> get allTournaments => _allTournaments;
  List<Match> get allMatches => _allMatches;
  bool get isLoading => _isLoading;

  Set<TournamentType> get selectedTypes => _selectedTypes;
  String get selectedTournamentId => _selectedTournamentId;
  String get searchQuery => _searchQuery;
  bool get showSingles => _showSingles;
  bool get showDoubles => _showDoubles;
  bool get hasCustomFilters =>
      _selectedTypes.isNotEmpty || !_showSingles || _showDoubles;

  Match get selectedMatch {
    if (_selectedMatch != null) return _selectedMatch!;
    final filtered = filteredMatches;
    return filtered.isNotEmpty ? filtered.first : _allMatches.firstOrNull ?? const Match(
      id: 'placeholder',
      title: 'Loading...',
      tournamentId: '',
      date: '',
      time: '',
      imageUrl: '',
      tag: '',
      day: '',
    );
  }

  void setDebugData(List<Tournament> tournaments, List<Match> matches) {
    _fetchGeneration++;
    _allTournaments = tournaments;
    _allMatches = matches;
    _isLoading = false;
    _isLoadingMoreTournaments = false;
    _hasMoreTournaments = false;
    _fetchedTournamentOffset = 0;
    _lastLoadMoreFailed = false;
    notifyListeners();
  }

  bool isDayExpanded(String tournamentId, String day) {
    if (_searchQuery.trim().isNotEmpty) {
      final matches = filteredMatches;
      if (matches.length == 1 &&
          matches.first.tournamentId == tournamentId &&
          matches.first.day == day) {
        return true;
      }
    }
    return _safeExpandedDayKeys.contains('${tournamentId}_$day');
  }

  void toggleDay(String tournamentId, String day) {
    final key = '${tournamentId}_$day';
    if (_safeExpandedDayKeys.contains(key)) {
      _safeExpandedDayKeys.remove(key);
    } else {
      _safeExpandedDayKeys.add(key);
    }
    notifyListeners();
  }

  void toggleShowSingles() {
    _showSingles = !_showSingles;
    notifyListeners();
  }

  void toggleShowDoubles() {
    _showDoubles = !_showDoubles;
    notifyListeners();
  }

  Future<List<Map<String, dynamic>>> Function()? customDataFetcher;

  void _parseTournamentRows(List<Map<String, dynamic>> rows, {bool append = false}) {
    final List<Tournament> list = append ? [..._allTournaments] : [];
    for (final r in rows) {
      final name = r['name'] as String? ?? r['tournament'] as String? ?? 'Unknown';
      final year = r['year'] as int? ?? DateTime.now().year;
      final key = '${name}_$year';
      final isRowLive = r['has_live'] == true || r['is_live'] == true;
      final existingIdx = list.indexWhere((t) => t.id == key);
      if (existingIdx < 0) {
        list.add(Tournament(
          id: key,
          name: name,
          year: year,
          type: _inferType(name),
          location: '',
          hasLive: isRowLive,
        ));
      } else if (isRowLive && !list[existingIdx].hasLive) {
        final prev = list[existingIdx];
        list[existingIdx] = Tournament(
          id: prev.id,
          name: prev.name,
          year: prev.year,
          type: prev.type,
          location: prev.location,
          hasLive: true,
        );
      }
    }
    _allTournaments = list;
  }

  void _parseMatchRows(List<Map<String, dynamic>> rows) {
    for (final row in rows) {
      final tName = row['tournament'] as String? ?? 'Unknown Tournament';
      final tYear = row['year'] as int? ?? DateTime.now().year;
      final tKey = '${tName}_$tYear';

      DateTime matchTime;
      try {
        matchTime = row['upload_date'] != null
            ? DateTime.parse(row['upload_date'] as String)
            : DateTime.now();
      } catch (e) {
        matchTime = DateTime.now();
      }

      final youtubeId = (row['youtube_id'] ?? row['video_id']) as String?;
      final imageUrl = (youtubeId != null && youtubeId.isNotEmpty)
          ? 'https://img.youtube.com/vi/$youtubeId/hqdefault.jpg'
          : '';

      String day = 'Unknown Day';
      if (row['day'] != null && (row['day'] as String).isNotEmpty) {
        day = row['day'] as String;
      }
      final uploadDate = row['upload_date'] != null
          ? DateTime.tryParse(row['upload_date'] as String)
          : null;
      final effectiveTimestamp = row['effective_timestamp'] != null
          ? DateTime.tryParse(row['effective_timestamp'] as String)
          : uploadDate;
      final offsetSeconds = row['video_offset_seconds'] as int?;
      final durationSeconds = row['duration_seconds'] as int?;
      final session = row['session'] as int?;
      final id = (row['match_id'] ?? row['id'])?.toString() ??
          (youtubeId != null ? '${youtubeId}_${offsetSeconds ?? 0}' : 'm_${_allMatches.length}');

      if (!_allMatches.any((m) => m.id == id && m.tournamentId == tKey)) {
        _allMatches.add(Match(
          id: id,
          title: _formatMatchTitle(row),
          tournamentId: tKey,
          date:
              '${matchTime.year}-${matchTime.month.toString().padLeft(2, '0')}-${matchTime.day.toString().padLeft(2, '0')}',
          time: row['match_time'] as String? ?? '00:00',
          imageUrl: imageUrl,
          tag: row['is_doubles'] == true ? 'Doubles' : 'Singles',
          day: day,
          stage: (row['stage'] as String?)?.isNotEmpty == true
              ? row['stage'] as String
              : ((row['wtt_round'] as String?)?.isNotEmpty == true
                  ? row['wtt_round'] as String
                  : ''),
          stageOrder: row['stage_order'] as int? ?? 1,
          isBroadcastMatch: row['is_broadcast_match'] == true,
          views: '0',
          uploadDate: uploadDate,
          youtubeId: youtubeId,
          offsetSeconds: offsetSeconds,
          durationSeconds: durationSeconds,
          session: session,
          effectiveTimestamp: effectiveTimestamp,
          isLive: row['is_live'] == true || row['live_status'] == 'is_live',
          startSq: (row['start_sq'] as num?)?.toInt(),
        ));
      }
    }
  }

  void _parseScheduleRows(List<dynamic> response) {
    final Map<String, Tournament> tournamentsMap = {};
    final List<Match> matches = [];

    int matchCounter = 0;

    for (final row in response) {
      final tName = row['tournament'] as String? ?? 'Unknown Tournament';
      final tYear = row['year'] as int? ?? DateTime.now().year;
      final tKey = '${tName}_$tYear';

      final rowIsLive = row['is_live'] == true || row['live_status'] == 'is_live';
      final tourneyHasLive = row['has_live'] == true || rowIsLive;
      if (!tournamentsMap.containsKey(tKey)) {
        tournamentsMap[tKey] = Tournament(
          id: tKey,
          name: tName,
          year: tYear,
          type: _inferType(tName),
          location: 'Unknown Location',
          hasLive: tourneyHasLive,
        );
      } else if (tourneyHasLive && !tournamentsMap[tKey]!.hasLive) {
        final prev = tournamentsMap[tKey]!;
        tournamentsMap[tKey] = Tournament(
          id: prev.id,
          name: prev.name,
          year: prev.year,
          type: prev.type,
          location: prev.location,
          hasLive: true,
        );
      }

      DateTime matchTime;
      try {
        matchTime = row['upload_date'] != null
            ? DateTime.parse(row['upload_date'] as String)
            : DateTime.now();
      } catch (e) {
        matchTime = DateTime.now();
      }

      final youtubeId = (row['youtube_id'] ?? row['video_id']) as String?;
      final imageUrl = (youtubeId != null && youtubeId.isNotEmpty)
          ? 'https://img.youtube.com/vi/$youtubeId/hqdefault.jpg'
          : 'https://via.placeholder.com/320x180';

      String day = 'Unknown Day';
      if (row['day'] != null && (row['day'] as String).isNotEmpty) {
        day = row['day'] as String;
      }
      final uploadDate = row['upload_date'] != null
          ? DateTime.tryParse(row['upload_date'] as String)
          : null;
      final effectiveTimestamp = row['effective_timestamp'] != null
          ? DateTime.tryParse(row['effective_timestamp'] as String)
          : uploadDate;
      final offsetSeconds = row['video_offset_seconds'] as int?;
      final durationSeconds = row['duration_seconds'] as int?;
      final session = row['session'] as int?;

      final matchId = (row['match_id'] ?? row['id'])?.toString() ??
          (youtubeId != null ? '${youtubeId}_${offsetSeconds ?? 0}' : 'm_${matchCounter++}');

      matches.add(Match(
        id: matchId,
        title: _formatMatchTitle(row),
        tournamentId: tKey,
        date:
            '${matchTime.year}-${matchTime.month.toString().padLeft(2, '0')}-${matchTime.day.toString().padLeft(2, '0')}',
        time: row['match_time'] as String? ?? '00:00',
        imageUrl: imageUrl,
        tag: row['is_doubles'] == true ? 'Doubles' : 'Singles',
        day: day,
        stage: (row['stage'] as String?)?.isNotEmpty == true
            ? row['stage'] as String
            : ((row['wtt_round'] as String?)?.isNotEmpty == true
                ? row['wtt_round'] as String
                : ''),
        stageOrder: row['stage_order'] as int? ?? 1,
        isBroadcastMatch: row['is_broadcast_match'] == true,
        views: '0',
        uploadDate: uploadDate,
        youtubeId: youtubeId,
        offsetSeconds: offsetSeconds,
        durationSeconds: durationSeconds,
        session: session,
        effectiveTimestamp: effectiveTimestamp,
        isLive: rowIsLive,
        startSq: (row['start_sq'] as num?)?.toInt(),
      ));
    }

    _allTournaments = tournamentsMap.values.toList();
    _allMatches = matches;

    if (_allMatches.isNotEmpty && _selectedMatch == null) {
      _selectedMatch = _allMatches.first;
    }
  }

  Future<void> fetchData() async {
    final gen = ++_fetchGeneration;
    _isLoading = true;
    _isLoadingMoreTournaments = false;
    _lastLoadMoreFailed = false;
    notifyListeners();
    try {
      if (customDataFetcher != null) {
        final List<dynamic> response = await customDataFetcher!();
        if (gen != _fetchGeneration) return;
        _parseScheduleRows(response);
        _hasMoreTournaments = false;
        _fetchedTournamentOffset = 0;
      } else {
        final rows = await DatabaseService.instance.fetchTournaments(
          limit: _tournamentPageSize,
          offset: 0,
        );
        if (gen != _fetchGeneration) return;
        _parseTournamentRows(rows, append: false);
        _fetchedTournamentOffset = rows.length;
        _hasMoreTournaments = rows.length == _tournamentPageSize;

        // Reset loaded tournaments cache on refresh so fresh match data is retrieved
        final previouslyLoaded = Set<String>.from(_loadedTournamentIds);
        _loadedTournamentIds.clear();

        final toReload = Set<String>.from(previouslyLoaded);
        if (_selectedTournamentId.isNotEmpty) {
          toReload.add(_selectedTournamentId);
        }

        for (final tId in toReload) {
          final tournament = _allTournaments.firstWhere(
            (t) => t.id == tId,
            orElse: () => const Tournament(
              id: '',
              name: '',
              year: 0,
              type: TournamentType.contender,
              location: '',
            ),
          );

          if (tournament.name.isNotEmpty) {
            final matchRows = await DatabaseService.instance.fetchTournamentMatches(
              tournament.name,
              tournament.year,
            );
            if (gen != _fetchGeneration) return;
            _allMatches.removeWhere((m) => m.tournamentId == tId);
            _parseMatchRows(matchRows);
            _loadedTournamentIds.add(tId);
          }
        }

        if (_selectedMatch != null) {
          final stillExists = _allMatches.firstWhere(
            (m) => m.id == _selectedMatch!.id,
            orElse: () => _allMatches.isNotEmpty ? _allMatches.first : _selectedMatch!,
          );
          _selectedMatch = stillExists;
        }
      }
    } catch (e) {
      if (gen != _fetchGeneration) return;
      _lastLoadMoreFailed = true;
      debugPrint('Error fetching tournaments: $e');
    } finally {
      if (gen == _fetchGeneration) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadMoreTournaments() async {
    if (_isLoading ||
        _isLoadingMoreTournaments ||
        !_hasMoreTournaments ||
        customDataFetcher != null) {
      return;
    }
    final gen = _fetchGeneration;
    _isLoadingMoreTournaments = true;
    _lastLoadMoreFailed = false;
    notifyListeners();
    try {
      final rows = await DatabaseService.instance.fetchTournaments(
        limit: _tournamentPageSize,
        offset: _fetchedTournamentOffset,
      );
      if (gen != _fetchGeneration) return;
      _parseTournamentRows(rows, append: true);
      _fetchedTournamentOffset += rows.length;
      _hasMoreTournaments = rows.length == _tournamentPageSize;
    } catch (e) {
      if (gen != _fetchGeneration) return;
      _lastLoadMoreFailed = true;
      debugPrint('Error loading more tournaments: $e');
    } finally {
      if (gen == _fetchGeneration) {
        _isLoadingMoreTournaments = false;
        notifyListeners();
      }
    }
  }
  
  TournamentType _inferType(String name) {
    final lower = name.toLowerCase();
    if (lower.contains('youth')) return TournamentType.youthContender;
    if (lower.contains('champion')) return TournamentType.champions;
    if (lower.contains('feeder')) return TournamentType.feeder;
    if (name.contains('Smash')) return TournamentType.smash;
    if (name.contains('Contender')) return TournamentType.contender;
    return TournamentType.contender;
  }

  String _formatMatchTitle(Map<String, dynamic> row) {
    final teamA = row['team_a'] as String?;
    final teamB = row['team_b'] as String?;
    if (teamA != null && teamB != null) {
      return '$teamA vs $teamB';
    }
    return row['video_title'] as String? ?? 'Unknown Match';
  }

  int _selectionNonce = 0;
  int get selectionNonce => _selectionNonce;
  final FocusNode currentMatchFocusNode = FocusNode();
  final FocusNode playButtonFocusNode = FocusNode();
  final FocusNode fullscreenButtonFocusNode = FocusNode();
  final FocusNode progressBarFocusNode = FocusNode();
  final FocusNode returnFullscreenFocusNode = FocusNode();

  final ValueNotifier<int> showControlsTrigger = ValueNotifier<int>(0);

  void showControls({int seconds = 5}) {
    showControlsTrigger.value++;
    notifyListeners();
  }

  void enterFullscreen() {
    if (_hasUserSelectedMatch) {
      isFullscreenNotifier.value = true;
    }
  }

  void focusCurrentMatch() {
    final matchCtx = currentMatchFocusNode.context;
    if (matchCtx != null && matchCtx.mounted) {
      currentMatchFocusNode.requestFocus();
    } else if (returnFullscreenFocusNode.context?.mounted == true) {
      returnFullscreenFocusNode.requestFocus();
    }
  }

  void _focusControlNode(FocusNode node) {
    showControls(seconds: 5);
    try {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        node.requestFocus();
      });
    } catch (_) {
      node.requestFocus();
    }
  }

  void focusPlayButton() => _focusControlNode(playButtonFocusNode);

  void focusFullscreenButton() => _focusControlNode(fullscreenButtonFocusNode);

  void focusProgressBar() => _focusControlNode(progressBarFocusNode);

  void selectMatch(Match match, {bool autoFullscreen = true}) {
    _hasUserSelectedMatch = true;
    _selectedMatch = match;
    _selectionNonce++;
    if (_selectedTournamentId != match.tournamentId) {
      selectTournament(match.tournamentId);
    }
    final groupKey = match.session != null ? '${match.day} - Round ${match.session}' : match.day;
    _safeExpandedDayKeys.add('${match.tournamentId}_$groupKey');
    _safeExpandedDayKeys.add('${match.tournamentId}_${match.day}');
    if (match.stage.isNotEmpty) {
      _safeExpandedDayKeys.add('${match.tournamentId}_${match.stage}');
    }
    if (autoFullscreen) {
      isFullscreenNotifier.value = true;
    }
    notifyListeners();
  }

  Future<void> selectTournament(String tournamentId) async {
    _autoNavigatedBySearch = false;
    if (_selectedTournamentId == tournamentId) {
      _selectedTournamentId = '';
      _expandedDayKeys?.clear();
      notifyListeners();
      return;
    }

    _selectedTournamentId = tournamentId;
    _expandedDayKeys?.clear();

    final hasMatches = _allMatches.any((m) => m.tournamentId == tournamentId);
    if (tournamentId.isNotEmpty &&
        !hasMatches &&
        !_loadedTournamentIds.contains(tournamentId) &&
        customDataFetcher == null) {
      _isLoadingTournamentMatches = true;
      notifyListeners();

      try {
        final tournament = _allTournaments.firstWhere(
          (t) => t.id == tournamentId,
          orElse: () => const Tournament(
            id: '',
            name: '',
            year: 0,
            type: TournamentType.contender,
            location: '',
          ),
        );

        if (tournament.name.isNotEmpty) {
          final matchRows = await DatabaseService.instance.fetchTournamentMatches(
            tournament.name,
            tournament.year,
          );
          _parseMatchRows(matchRows);
          _loadedTournamentIds.add(tournamentId);
        }
      } catch (e) {
        debugPrint('Error loading tournament matches: $e');
      } finally {
        _isLoadingTournamentMatches = false;
        notifyListeners();
      }
    } else {
      notifyListeners();
    }
  }

  Future<void> loadSettings() async {
    final names = await SettingsService.instance.loadSelectedTournamentTypeNames();
    if (names.isNotEmpty) {
      final types = <TournamentType>{};
      for (final type in TournamentType.values) {
        if (names.contains(type.name)) {
          types.add(type);
        }
      }
      _selectedTypes = types;
    }

    notifyListeners();
  }

  void _persistSelectedTypes() {
    final names = _selectedTypes.map((t) => t.name).toSet();
    SettingsService.instance.saveSelectedTournamentTypeNames(names);
  }

  void toggleType(TournamentType type) {
    if (_selectedTypes.contains(type)) {
      _selectedTypes.remove(type);
    } else {
      _selectedTypes.add(type);
    }
    _lastLoadMoreFailed = false;
    _persistSelectedTypes();
    notifyListeners();
  }

  static List<String> _tokenizeQuery(String query) {
    return query
        .toLowerCase()
        .trim()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
  }

  static bool _tokenMatchesText(String token, String text) {
    if (token.isEmpty) return true;
    final t = token.toLowerCase();
    final words = text.toLowerCase().split(RegExp(r'[^a-z0-9]+'));
    return words.any((w) => w.contains(t));
  }

  bool _tournamentMatchesSearch(Tournament tournament, String query) {
    final tokens = _tokenizeQuery(query);
    if (tokens.isEmpty) return true;

    final tournText = '${tournament.name} ${tournament.location}'.toLowerCase();
    final tournMatchesAll = tokens.every((t) => _tokenMatchesText(t, tournText));
    if (tournMatchesAll) return true;

    return _allMatches.any((m) {
      if (m.tournamentId != tournament.id) return false;
      final matchTypeFilter = (m.tag == 'Singles' && _showSingles) ||
                              (m.tag == 'Doubles' && _showDoubles);
      if (!matchTypeFilter) return false;

      final matchText = '${m.title} $tournText'.toLowerCase();
      return tokens.every((t) => _tokenMatchesText(t, matchText));
    });
  }

  Timer? _searchDebounce;
  bool _autoNavigatedBySearch = false;

  void setSearchQuery(String query) {
    _searchQuery = query;
    _searchDebounce?.cancel();

    final q = query.trim();
    if (q.isNotEmpty) {
      _updateSelectionForSearch();

      if (customDataFetcher == null) {
        _searchDebounce = Timer(const Duration(milliseconds: 250), () async {
          try {
            final rows = await DatabaseService.instance.searchMatches(q);
            if (rows.isNotEmpty) {
              _mergeSearchResults(rows);
            }
          } catch (e) {
            debugPrint('Error searching matches: $e');
          }
        });
      }
    } else {
      if (_autoNavigatedBySearch) {
        _selectedTournamentId = '';
        _autoNavigatedBySearch = false;
      }
    }
    notifyListeners();
  }

  void _updateSelectionForSearch() {
    final q = _searchQuery.trim();
    if (q.isEmpty) return;

    final matching = filteredMatches;
    if (matching.length == 1) {
      final single = matching.first;
      _selectedTournamentId = single.tournamentId;
      _selectedMatch = single;
      _autoNavigatedBySearch = true;
    } else {
      _selectedTournamentId = '';
      _autoNavigatedBySearch = false;
    }
  }

  void _mergeSearchResults(List<Map<String, dynamic>> rows) {
    bool hasNewData = false;
    for (final row in rows) {
      final tName = row['tournament'] as String? ?? 'Unknown Tournament';
      final year = row['year'] as int? ?? 2026;
      final tKey = '${tName}_$year';

      final rowIsLive = row['is_live'] == true || row['live_status'] == 'is_live';
      final tourneyHasLive = row['has_live'] == true || rowIsLive;
      final existingIdx = _allTournaments.indexWhere((t) => t.id == tKey);
      if (existingIdx < 0) {
        final tType = _inferType(tName);
        _allTournaments.add(Tournament(
          id: tKey,
          name: tName,
          year: year,
          type: tType,
          location: row['location'] as String? ?? '',
          hasLive: tourneyHasLive,
        ));
        hasNewData = true;
      } else if (tourneyHasLive && !_allTournaments[existingIdx].hasLive) {
        final prev = _allTournaments[existingIdx];
        _allTournaments[existingIdx] = Tournament(
          id: prev.id,
          name: prev.name,
          year: prev.year,
          type: prev.type,
          location: prev.location,
          hasLive: true,
        );
        hasNewData = true;
      }

      final youtubeId = (row['youtube_id'] ?? row['video_id']) as String?;
      final offsetSeconds = row['video_offset_seconds'] as int?;
      final matchId = (row['match_id'] ?? row['id'])?.toString() ??
          (youtubeId != null ? '${youtubeId}_${offsetSeconds ?? 0}' : 'm_${row.hashCode}');

      if (!_allMatches.any((m) => m.id == matchId)) {
        final uploadDate = row['upload_date'] != null
            ? DateTime.tryParse(row['upload_date'] as String)
            : null;
        final effectiveTimestamp = row['effective_timestamp'] != null
            ? DateTime.tryParse(row['effective_timestamp'] as String)
            : uploadDate;

        _allMatches.add(Match(
          id: matchId,
          title: _formatMatchTitle(row),
          tournamentId: tKey,
          date: uploadDate?.toIso8601String().split('T').first ?? '',
          time: row['match_time'] as String? ?? '00:00',
          imageUrl: (youtubeId != null && youtubeId.isNotEmpty)
              ? 'https://img.youtube.com/vi/$youtubeId/hqdefault.jpg'
              : 'https://via.placeholder.com/320x180',
          tag: row['is_doubles'] == true ? 'Doubles' : 'Singles',
          day: (row['day'] as String?)?.isNotEmpty == true ? row['day'] as String : 'Unknown Day',
          stage: (row['stage'] as String?)?.isNotEmpty == true
              ? row['stage'] as String
              : ((row['wtt_round'] as String?)?.isNotEmpty == true
                  ? row['wtt_round'] as String
                  : ''),
          stageOrder: row['stage_order'] as int? ?? 1,
          isBroadcastMatch: row['is_broadcast_match'] == true,
          views: '0',
          uploadDate: uploadDate,
          youtubeId: youtubeId,
          offsetSeconds: offsetSeconds,
          durationSeconds: row['duration_seconds'] as int?,
          session: row['session'] as int?,
          effectiveTimestamp: effectiveTimestamp,
          isLive: rowIsLive,
          startSq: (row['start_sq'] as num?)?.toInt(),
        ));
        hasNewData = true;
      }
    }

    if (hasNewData) {
      _updateSelectionForSearch();
      notifyListeners();
    }
  }

  void resetFilters() {
    if (!hasCustomFilters) return;
    _selectedTypes = {};
    _showSingles = true;
    _showDoubles = false;
    _lastLoadMoreFailed = false;
    _persistSelectedTypes();
    notifyListeners();
  }

  void reset() {
    _selectedTypes = {};
    _selectedTournamentId = '';
    _expandedDayKeys?.clear();
    _showSingles = true;
    _showDoubles = false;
    _searchQuery = '';
    _selectedMatch = null;
    _hasUserSelectedMatch = false;
    _lastLoadMoreFailed = false;
    _persistSelectedTypes();
    notifyListeners();
  }

  List<Match> getMatchesForTournament(String tournamentId) {
    final tokens = _tokenizeQuery(_searchQuery);
    final tournament = _allTournaments.firstWhere(
      (t) => t.id == tournamentId,
      orElse: () => const Tournament(
        id: '',
        name: '',
        year: 0,
        type: TournamentType.contender,
        location: '',
      ),
    );
    final tournText = '${tournament.name} ${tournament.location}'.toLowerCase();
    final tournMatchesAllTokens =
        tokens.isNotEmpty && tokens.every((t) => _tokenMatchesText(t, tournText));

    return _allMatches
        .where((m) => m.tournamentId == tournamentId)
        .where(
          (m) =>
              (m.tag == 'Singles' && _showSingles) ||
              (m.tag == 'Doubles' && _showDoubles),
        )
        .where((m) {
          if (tokens.isEmpty) return true;
          if (tournMatchesAllTokens) return true;
          final matchText = '${m.title} $tournText'.toLowerCase();
          return tokens.every((t) => _tokenMatchesText(t, matchText));
        })
        .toList();
  }

  List<Match> get filteredMatches {
    final tokens = _tokenizeQuery(_searchQuery);
    return _allMatches.where((match) {
      final tournament = _allTournaments.firstWhere(
        (t) => t.id == match.tournamentId,
        orElse: () => const Tournament(
          id: '',
          name: '',
          year: 0,
          type: TournamentType.contender,
          location: '',
        ),
      );

      final bool typeMatch;
      if (tournament.type == TournamentType.youthContender) {
        typeMatch = _selectedTypes.contains(TournamentType.youthContender);
      } else {
        typeMatch =
            _selectedTypes.isEmpty || _selectedTypes.contains(tournament.type);
      }
      final tournamentMatch =
          tokens.isNotEmpty ||
          _selectedTournamentId.isEmpty ||
          _selectedTournamentId == match.tournamentId;
      final bool searchMatch;
      if (tokens.isEmpty) {
        searchMatch = true;
      } else {
        final combined = '${match.title} ${tournament.name} ${tournament.location}'.toLowerCase();
        searchMatch = tokens.every((t) => _tokenMatchesText(t, combined));
      }
      
      final matchTypeFilter = (match.tag == 'Singles' && _showSingles) ||
                              (match.tag == 'Doubles' && _showDoubles);

      return typeMatch && tournamentMatch && searchMatch && matchTypeFilter;
    }).toList();
  }

  List<Tournament> get availableTournaments {
    final query = _searchQuery.trim().toLowerCase();
    return _allTournaments.where((tournament) {
      final bool typeMatch;
      if (tournament.type == TournamentType.youthContender) {
        typeMatch = _selectedTypes.contains(TournamentType.youthContender);
      } else {
        typeMatch =
            _selectedTypes.isEmpty || _selectedTypes.contains(tournament.type);
      }
      final searchMatch = _tournamentMatchesSearch(tournament, query);
      return typeMatch && searchMatch;
    }).toList();
  }
}

final filterController = FilterController();
final ValueNotifier<bool> isFullscreenNotifier = ValueNotifier(false);
final ValueNotifier<bool> isBrowserFullscreenNotifier = ValueNotifier(false);

bool Function() isPlayStoreBuildRuntime = () =>
    AppUpdateService.isPlayStoreBuild;

// --- Main Layout ---

bool _isWebUi() => SupabaseManagementService.isWebRuntime();

bool _isPlayStoreBuildUi() => isPlayStoreBuildRuntime();

bool _isAndroidPlatformUi() =>
    !_isWebUi() && defaultTargetPlatform == TargetPlatform.android;

String _appDisplayTitle() {
  if (_isPlayStoreBuildUi()) return 'TT Match Organizer';
  if (_isWebUi()) return 'WTT Organizer';
  return 'TT Organizer Hosted';
}

bool _isPhoneLandscapeSize(Size size) =>
    size.width > size.height && size.shortestSide < 500;

bool _isPortraitMobileSize(Size size) =>
    size.width < 768 && size.height > size.width;

bool isWideDesktopOrTvSize(Size size) =>
    size.width >= 768 && !_isPhoneLandscapeSize(size);

void _enterMobileLandscapeFullscreen() {
  if (!kIsWeb &&
      (Platform.isAndroid || Platform.isIOS) &&
      !Platform.environment.containsKey('FLUTTER_TEST')) {
    FullscreenService.toggleFullscreen(
      (v) => isFullscreenNotifier.value = v,
      currentFullscreen: false,
    );
    return;
  }
  isFullscreenNotifier.value = true;
}

bool _isAndroidYoutubeIframeActive() {
  if (!_isAndroidPlatformUi()) return false;
  if (_isPlayStoreBuildUi()) return true;
  return !ProxyDiscoveryService.instance.isAutoDiscoveryEnabled;
}

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @visibleForTesting
  static void openQuickMenu(BuildContext context) =>
      _MainScreenState.openTvQuickMenu(context);

  @override
  State<MainScreen> createState() => _MainScreenState();
}

void _toggleAppFullscreen() {
  FullscreenService.toggleFullscreen(
    (isFullscreen) {
      isFullscreenNotifier.value = isFullscreen;
      isBrowserFullscreenNotifier.value = FullscreenService.isBrowserFullscreen;
    },
    currentFullscreen: isFullscreenNotifier.value,
  );
}

void _exitAppFullscreen() {
  FullscreenService.exitFullscreen((_) {
    isFullscreenNotifier.value = false;
    isBrowserFullscreenNotifier.value = false;
  });
}

class _MainScreenState extends State<MainScreen> {
  double _sidebarWidth = 320;
  final ValueNotifier<bool> _resizingNotifier = ValueNotifier(false);
  final GlobalKey _videoHeroKey = GlobalKey();

  bool _isRefreshing = false;
  bool _mobileBrowseOverride = false;
  int _lastSelectionNonce = 0;
  bool _wasPhoneLandscape = false;
  bool _hasInitializedOrientation = false;
  bool _isCurrentRoute = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final isCurrentRoute = ModalRoute.isCurrentOf(context) ?? true;
    _isCurrentRoute = isCurrentRoute;
    final isPhoneLandscape = _isPhoneLandscapeSize(MediaQuery.sizeOf(context));
    if (!_hasInitializedOrientation) {
      _hasInitializedOrientation = true;
      _wasPhoneLandscape = isPhoneLandscape;
      return;
    }
    if (isPhoneLandscape == _wasPhoneLandscape) return;
    _wasPhoneLandscape = isPhoneLandscape;
    if (!isCurrentRoute) return;
    if (filterController.hasUserSelectedMatch && !_mobileBrowseOverride) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            !_isCurrentRoute ||
            !filterController.hasUserSelectedMatch ||
            _mobileBrowseOverride) {
          return;
        }
        final currentSize = MediaQuery.sizeOf(context);
        if (_isPhoneLandscapeSize(currentSize)) {
          _enterMobileLandscapeFullscreen();
        } else if (currentSize.height > currentSize.width &&
            isFullscreenNotifier.value) {
          _handleExitFullscreen();
        }
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _lastSelectionNonce = filterController.selectionNonce;
    filterController.addListener(_onFilterControllerChanged);
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
    isFullscreenNotifier.addListener(_onFullscreenChanged);
    FullscreenService.attachFullscreenListener((isActive) {
      isBrowserFullscreenNotifier.value = isActive;
      if (!isActive && isFullscreenNotifier.value) {
        isFullscreenNotifier.value = false;
      }
    });
    if (kIsWeb) {
      final pendingOAuth =
          SupabaseManagementService.consumePendingWebOAuthCallback();
      if (pendingOAuth != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => CloudSyncScreen(
                initialWebOAuthResult: pendingOAuth,
              ),
            ),
          );
        });
      }
    }
  }

  void _onFilterControllerChanged() {
    var shouldRebuild = false;
    if (filterController.selectionNonce != _lastSelectionNonce) {
      _lastSelectionNonce = filterController.selectionNonce;
      if (_mobileBrowseOverride) {
        _mobileBrowseOverride = false;
        shouldRebuild = true;
      }
    }
    if (!filterController.hasUserSelectedMatch && _mobileBrowseOverride) {
      _mobileBrowseOverride = false;
      shouldRebuild = true;
    }
    if (shouldRebuild && mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    filterController.removeListener(_onFilterControllerChanged);
    FullscreenService.detachFullscreenListener();
    isFullscreenNotifier.removeListener(_onFullscreenChanged);
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    _resizingNotifier.dispose();
    super.dispose();
  }

  void _handleFullscreenToggle() => _toggleAppFullscreen();

  void _handleExitFullscreen() => _exitAppFullscreen();

  void _onFullscreenChanged() {
    if (!isFullscreenNotifier.value) {
      if (mounted &&
          _isPhoneLandscapeSize(MediaQuery.sizeOf(context)) &&
          filterController.hasUserSelectedMatch &&
          !_mobileBrowseOverride) {
        setState(() => _mobileBrowseOverride = true);
      }
      filterController.showControls(seconds: 5);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        filterController.focusCurrentMatch();
      });
    }
  }

  bool _handleKeyEvent(KeyEvent event) {
    if (event is KeyDownEvent) {
      final isF5 = event.logicalKey == LogicalKeyboardKey.f5;
      final isCtrlR = event.logicalKey == LogicalKeyboardKey.keyR &&
          (HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed);
      if (isF5 || isCtrlR) {
        _triggerRefresh();
        return true;
      }

      final isMenuKey = event.logicalKey == LogicalKeyboardKey.contextMenu ||
          event.logicalKey == LogicalKeyboardKey.settings;
      if (isMenuKey && !_isWebUi()) {
        openTvQuickMenu(context);
        return true;
      }

      final isFKey = event.logicalKey == LogicalKeyboardKey.keyF ||
          event.logicalKey.keyLabel.toLowerCase() == 'f';
      if (isFKey &&
          !HardwareKeyboard.instance.isControlPressed &&
          !HardwareKeyboard.instance.isMetaPressed &&
          !HardwareKeyboard.instance.isAltPressed) {
        final focusWidget = FocusManager.instance.primaryFocus?.context?.widget;
        final isEditingText = focusWidget is EditableText;
        if (!isEditingText) {
          _handleFullscreenToggle();
          return true;
        }
      }
    }
    return false;
  }

  static void _showProxyConfigDialog(BuildContext context) {
    final proxy = ProxyDiscoveryService.instance;
    final hostController = TextEditingController(text: proxy.serverHost ?? '');
    final portController = TextEditingController(text: '${proxy.serverHttpPort}');
    bool isTesting = false;
    String? testResult;
    bool showInstallCompanionOption = false;
    bool showLaunchCompanionOption = false;
    bool isInstallingServer = false;
    double serverInstallProgress = 0.0;
    String serverInstallStatus = '';

    showDialog(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (context, setState) {

          Future<void> probeServer(String host, int port) async {
            setState(() {
              isTesting = true;
              testResult = 'Probing $host:$port...';
              showInstallCompanionOption = false;
              showLaunchCompanionOption = false;
            });

            if (host == '127.0.0.1') {
              final bool isInstalled = await proxy.isServerCompanionAppInstalled();
              if (!isInstalled) {
                setState(() {
                  isTesting = false;
                  testResult = 'WTT Server companion app is not installed on this phone.';
                  showInstallCompanionOption = true;
                });
                return;
              }

              bool success = await proxy.setCustomServer(host, port);

              if (!success) {
                try {
                  for (final iface in await NetworkInterface.list()) {
                    for (final addr in iface.addresses) {
                      if (!addr.isLoopback && addr.type == InternetAddressType.IPv4) {
                        setState(() {
                          testResult = 'Probing device IP ${addr.address}:$port...';
                        });
                        if (await proxy.setCustomServer(addr.address, port)) {
                          success = true;
                          hostController.text = addr.address;
                          break;
                        }
                      }
                    }
                    if (success) break;
                  }
                } catch (_) {}
              }

              setState(() {
                isTesting = false;
                if (success) {
                  testResult = 'Connected successfully to local WTT Server (${hostController.text}:$port)!';
                  showInstallCompanionOption = false;
                  showLaunchCompanionOption = false;
                } else {
                  testResult = 'WTT Server is installed on your phone, but it is currently stopped or unreachable on port $port.';
                  showLaunchCompanionOption = true;
                }
              });
              if (success) {
                Future.delayed(const Duration(milliseconds: 600), () {
                  if (dialogCtx.mounted) Navigator.of(dialogCtx).pop();
                });
              }
              return;
            }

            final success = await proxy.setCustomServer(host, port);
            setState(() {
              isTesting = false;
              testResult = success
                  ? 'Connected successfully to ${proxy.serverHostname ?? host}!'
                  : 'Connection failed to $host:$port. Verify server is running on PC.';
              showInstallCompanionOption = false;
              showLaunchCompanionOption = false;
            });
            if (success) {
              Future.delayed(const Duration(milliseconds: 600), () {
                if (dialogCtx.mounted) Navigator.of(dialogCtx).pop();
              });
            }
          }

          return AlertDialog(
            backgroundColor: const Color(0xFF1E293B),
            title: const Text('Streaming Server Connection', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Select where your WTT Streaming Server is running:',
                    style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Quick Switch Presets:',
                    style: TextStyle(color: Color(0xFF38BDF8), fontSize: 12, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.phone_android_rounded, size: 16),
                          label: const Text('Phone (Local)'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF38BDF8),
                            side: const BorderSide(color: Color(0xFF0284C7)),
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                          onPressed: isTesting ? null : () {
                            hostController.text = '127.0.0.1';
                            portController.text = '8080';
                            probeServer('127.0.0.1', 8080);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.desktop_windows_rounded, size: 16),
                          label: const Text('Home PC'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF38BDF8),
                            side: const BorderSide(color: Color(0xFF0284C7)),
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                          onPressed: isTesting ? null : () async {
                            setState(() {
                              isTesting = true;
                              testResult = 'Scanning local network for WTT Streaming Server...';
                              showInstallCompanionOption = false;
                              showLaunchCompanionOption = false;
                            });
                            final found = await proxy.discoverServer();
                            if (!dialogCtx.mounted) return;
                            if (found && proxy.serverHost != null) {
                              final discoveredHost = proxy.serverHost!;
                              final discoveredPort = proxy.serverHttpPort;
                              hostController.text = discoveredHost;
                              portController.text = '$discoveredPort';
                              await probeServer(discoveredHost, discoveredPort);
                            } else {
                              setState(() {
                                isTesting = false;
                                testResult = 'No WTT Streaming Server found on your local network. Enter the server IP manually below.';
                              });
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                  if (testResult != null) ...[
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: testResult!.startsWith('Connected')
                              ? const Color(0xFF10B981)
                              : (testResult!.contains('stopped') ? const Color(0xFFF59E0B) : const Color(0xFFEF4444)),
                          width: 1,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                testResult!.startsWith('Connected')
                                    ? Icons.check_circle_rounded
                                    : (testResult!.contains('stopped') ? Icons.warning_amber_rounded : Icons.info_outline_rounded),
                                color: testResult!.startsWith('Connected')
                                    ? const Color(0xFF10B981)
                                    : (testResult!.contains('stopped') ? const Color(0xFFFBBF24) : const Color(0xFFF87171)),
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  testResult!,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                    color: testResult!.startsWith('Connected')
                                        ? const Color(0xFF10B981)
                                        : (testResult!.contains('stopped') ? const Color(0xFFFBBF24) : const Color(0xFFFCA5A5)),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (showLaunchCompanionOption) ...[
                            const SizedBox(height: 10),
                            ElevatedButton.icon(
                              icon: const Icon(Icons.rocket_launch_rounded, size: 16),
                              label: const Text('Launch WTT Server App'),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF0D7FF2),
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 10),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                              ),
                              onPressed: () async {
                                await proxy.launchServerCompanionApp();
                                for (int i = 0; i < 8; i++) {
                                  await Future.delayed(const Duration(milliseconds: 500));
                                  if (await proxy.isLocalhostServerRunning()) {
                                    probeServer('127.0.0.1', 8080);
                                    return;
                                  }
                                }
                              },
                            ),
                          ],
                          if (showInstallCompanionOption) ...[
                            const SizedBox(height: 10),
                            if (isInstallingServer) ...[
                              LinearProgressIndicator(
                                value: serverInstallProgress > 0 ? serverInstallProgress : null,
                                backgroundColor: const Color(0xFF1E293B),
                                valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFF0D7FF2)),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                serverInstallStatus.isNotEmpty ? serverInstallStatus : 'Installing WTT Server...',
                                textAlign: TextAlign.center,
                                style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                              ),
                            ] else ...[
                              ElevatedButton.icon(
                                icon: const Icon(Icons.download_rounded, size: 16),
                                label: const Text('Install Companion Server (APK)'),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF0D7FF2),
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(vertical: 10),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                ),
                                onPressed: () async {
                                  final proxyUrl = proxy.getProxyServerApkDownloadUrl();
                                  if (proxyUrl == null) {
                                    await AppUpdateService.instance.launchDownload(
                                      proxy.getServerInstallGuideUrl(),
                                    );
                                    return;
                                  }
                                  setState(() {
                                    isInstallingServer = true;
                                    serverInstallProgress = 0.0;
                                    serverInstallStatus = 'Downloading Server APK...';
                                  });
                                  try {
                                    await AppUpdateService.instance.downloadAndInstallUpdate(
                                      proxyUrl,
                                      targetApkName: 'wtt-server.apk',
                                      onProgress: (p, s) {
                                        setState(() {
                                          serverInstallProgress = p;
                                          serverInstallStatus = s;
                                        });
                                      },
                                    );
                                  } catch (e) {
                                    setState(() {
                                      isInstallingServer = false;
                                      testResult = 'Install error: $e';
                                    });
                                  }
                                },
                              ),
                              const SizedBox(height: 6),
                              TextButton.icon(
                                icon: const Icon(Icons.open_in_browser_rounded, size: 14),
                                label: const Text('View Release & Guide on GitHub'),
                                style: TextButton.styleFrom(
                                  foregroundColor: const Color(0xFF94A3B8),
                                  padding: EdgeInsets.zero,
                                ),
                                onPressed: () {
                                  AppUpdateService.instance.launchDownload(
                                    proxy.getServerInstallGuideUrl(),
                                  );
                                },
                              ),
                            ],
                          ],
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 18),
                  const Divider(color: Color(0xFF334155), height: 1),
                  const SizedBox(height: 14),
                  const Text(
                    'Manual IP / Custom Port:',
                    style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12, fontWeight: FontWeight.w500),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: hostController,
                    style: const TextStyle(color: Colors.white),
                    decoration: const InputDecoration(
                      labelText: 'Server IP / Host',
                      labelStyle: TextStyle(color: Color(0xFF0D7FF2)),
                      hintText: 'e.g. 192.168.x.x',
                      hintStyle: TextStyle(color: Colors.grey),
                      enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: Color(0xFF334155))),
                      focusedBorder: OutlineInputBorder(borderSide: BorderSide(color: Color(0xFF0D7FF2))),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: portController,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(color: Colors.white),
                    decoration: const InputDecoration(
                      labelText: 'HTTP Port',
                      labelStyle: TextStyle(color: Color(0xFF0D7FF2)),
                      hintText: '8080',
                      hintStyle: TextStyle(color: Colors.grey),
                      enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: Color(0xFF334155))),
                      focusedBorder: OutlineInputBorder(borderSide: BorderSide(color: Color(0xFF0D7FF2))),
                    ),
                  ),
              ],
            ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogCtx).pop(),
                child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0D7FF2)),
                onPressed: isTesting ? null : () async {
                  setState(() {
                    isTesting = true;
                    testResult = 'Probing server...';
                  });
                  final port = int.tryParse(portController.text.trim()) ?? 8080;
                  final success = await proxy.setCustomServer(hostController.text.trim(), port);
                  setState(() {
                    isTesting = false;
                    testResult = success
                        ? 'Connected successfully to ${proxy.serverHostname ?? hostController.text}!'
                        : 'Connection failed. Verify server is running.';
                  });
                  if (success) {
                    Future.delayed(const Duration(milliseconds: 600), () {
                      if (dialogCtx.mounted) Navigator.of(dialogCtx).pop();
                    });
                  }
                },
                child: Text(isTesting ? 'Testing...' : 'Test & Save', style: const TextStyle(color: Colors.white)),
              ),
            ],
          );
        },
      ),
    ).whenComplete(() {
      hostController.dispose();
      portController.dispose();
    });
  }

  static void _showAppUpdatesDialog(BuildContext context) {
    unawaited(showWttAppUpdatesDialog(context).catchError((_) {}));
  }

  static void openTvQuickMenu(BuildContext context) {
    final isWeb = _isWebUi();
    final isPlayStoreBuild = _isPlayStoreBuildUi();
    final shouldShowProxySettings = !isWeb && !isPlayStoreBuild;
    // Defense-in-depth: hide native-only items on Web and Play Store builds.
    if (shouldShowProxySettings &&
        (!_isAndroidPlatformUi() || ProxyDiscoveryService.instance.isAutoDiscoveryEnabled)) {
      unawaited(ProxyDiscoveryService.instance.ensureBestServer(allowAutoStartLocal: false));
    }
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E293B),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) {
        return SafeArea(
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
              child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.menu_rounded, color: Color(0xFF0D7FF2), size: 22),
                    const SizedBox(width: 10),
                    const Text(
                      'Quick Menu',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                    const Spacer(),
                    if (!isWeb &&
                        isWideDesktopOrTvSize(
                          MediaQuery.sizeOf(sheetContext),
                        ))
                      Text(
                        'TV Remote Menu',
                        style: TextStyle(fontSize: 11, color: Colors.grey[500]),
                      ),
                  ],
                ),
                const SizedBox(height: 16),

                // 1. Cloud Sync
                ListenableBuilder(
                  listenable: UserDatabaseSyncService.instance,
                  builder: (context, _) {
                    final syncService = UserDatabaseSyncService.instance;
                    final status = syncService.status;
                    final isConnected = syncService.isConnected;

                    final Color statusColor;
                    final Widget statusIcon;
                    final String statusSubtitle;

                    switch (status) {
                      case SyncStatus.paused:
                        statusColor = const Color(0xFFF59E0B);
                        statusIcon = const Icon(Icons.pause_circle_filled_rounded, color: Color(0xFFF59E0B), size: 20);
                        statusSubtitle = 'Paused (Action Required)';
                        break;
                      case SyncStatus.error:
                        statusColor = const Color(0xFFF87171);
                        statusIcon = const Icon(Icons.error_outline_rounded, color: Color(0xFFF87171), size: 20);
                        statusSubtitle = 'Sync Error';
                        break;
                      case SyncStatus.syncing:
                        statusColor = const Color(0xFF38BDF8);
                        statusIcon = const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF38BDF8)),
                        );
                        statusSubtitle = 'Syncing...';
                        break;
                      case SyncStatus.idle:
                        if (isConnected) {
                          statusColor = const Color(0xFF10B981);
                          statusIcon = const Icon(Icons.cloud_done, color: Color(0xFF10B981), size: 20);
                          statusSubtitle = 'Connected to Supabase';
                        } else {
                          statusColor = Colors.grey[500]!;
                          statusIcon = Icon(Icons.cloud_queue, color: Colors.grey[400], size: 20);
                          statusSubtitle = 'Offline / Local only';
                        }
                        break;
                      case SyncStatus.disconnected:
                        statusColor = Colors.grey[500]!;
                        statusIcon = Icon(Icons.cloud_queue, color: Colors.grey[400], size: 20);
                        statusSubtitle = 'Offline / Local only';
                        break;
                    }

                    return TvFocusable(
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        Navigator.of(context).push(
                          MaterialPageRoute(builder: (_) => const CloudSyncScreen()),
                        );
                      },
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      borderRadius: BorderRadius.circular(8),
                      child: Row(
                        children: [
                          statusIcon,
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    const Text(
                                      'Cloud Sync',
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.white,
                                      ),
                                    ),
                                    if (status == SyncStatus.paused) ...[
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFFF59E0B).withValues(alpha: 0.2),
                                          borderRadius: BorderRadius.circular(4),
                                          border: Border.all(color: const Color(0xFFF59E0B), width: 0.8),
                                        ),
                                        child: const Text(
                                          'PAUSED',
                                          style: TextStyle(
                                            color: Color(0xFFF59E0B),
                                            fontSize: 9,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  statusSubtitle,
                                  style: TextStyle(fontSize: 12, color: statusColor),
                                ),
                              ],
                            ),
                          ),
                          const Icon(Icons.arrow_forward_ios, size: 14, color: Colors.grey),
                        ],
                      ),
                    );
                  },
                ),
                const SizedBox(height: 8),

                // 2. Linked Devices
                TvFocusable(
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const LinkedDevicesScreen()),
                    );
                  },
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  borderRadius: BorderRadius.circular(8),
                  child: const Row(
                    children: [
                      Icon(Icons.devices_rounded, color: Color(0xFF818CF8), size: 20),
                      SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Linked Devices',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Link TV, phone, or PC via 6-digit code or QR',
                              style: TextStyle(fontSize: 12, color: Color(0xFF94A3B8)),
                            ),
                          ],
                        ),
                      ),
                      Icon(Icons.arrow_forward_ios, size: 14, color: Colors.grey),
                    ],
                  ),
                ),
                const SizedBox(height: 8),

                // 3. Home Streaming Proxy (GitHub/desktop native only)
                if (shouldShowProxySettings) ...[
                  ListenableBuilder(
                    listenable: ProxyDiscoveryService.instance,
                    builder: (context, _) {
                      final proxy = ProxyDiscoveryService.instance;
                      final isEnabled = proxy.isAutoDiscoveryEnabled;
                      final availability = proxy.availability;

                      final Color statusColor;
                      final Widget statusIcon;
                      final String statusSubtitle;

                      if (!isEnabled) {
                        if (_isAndroidPlatformUi()) {
                          statusColor = const Color(0xFF94A3B8);
                          statusIcon = const Icon(Icons.smart_display_rounded, color: Color(0xFF94A3B8), size: 20);
                          statusSubtitle = 'Off • Built-in YouTube WebView player';
                        } else {
                          statusColor = proxy.isLocalhostActive ? const Color(0xFF38BDF8) : Colors.grey[500]!;
                          statusIcon = Icon(Icons.wifi_tethering_off, color: Colors.grey[400], size: 20);
                          statusSubtitle = proxy.isLocalhostActive
                              ? 'On-Device Server (127.0.0.1:${proxy.effectiveLocalPort})'
                              : 'Disabled';
                        }
                      } else if (availability == StreamingServerAvailability.connectedLan || proxy.isVerifiedOnLAN) {
                        statusColor = const Color(0xFF10B981);
                        statusIcon = const Icon(Icons.wifi_tethering, color: Color(0xFF10B981), size: 20);
                        final host = proxy.serverHostname ?? proxy.serverHost ?? 'server';
                        statusSubtitle = 'Connected to $host (${proxy.serverHost}:${proxy.serverHttpPort})';
                      } else if (availability == StreamingServerAvailability.connectedLocalhost) {
                        statusColor = const Color(0xFF38BDF8);
                        statusIcon = const Icon(Icons.phone_android_rounded, color: Color(0xFF38BDF8), size: 20);
                        statusSubtitle = 'On-Device Server (127.0.0.1:${proxy.effectiveLocalPort})';
                      } else if (availability == StreamingServerAvailability.startingLocalhost) {
                        statusColor = const Color(0xFF38BDF8);
                        statusIcon = const Icon(Icons.sync_rounded, color: Color(0xFF38BDF8), size: 20);
                        statusSubtitle = 'Starting local streaming server...';
                      } else if (availability == StreamingServerAvailability.checking) {
                        statusColor = const Color(0xFF38BDF8);
                        statusIcon = const Icon(Icons.sync_rounded, color: Color(0xFF38BDF8), size: 20);
                        statusSubtitle = 'Checking streaming server...';
                      } else if (availability == StreamingServerAvailability.installedNotRunning) {
                        statusColor = const Color(0xFFF59E0B);
                        statusIcon = const Icon(Icons.wifi_tethering_error_rounded, color: Color(0xFFF59E0B), size: 20);
                        statusSubtitle = 'Away from home LAN • Local server stopped';
                      } else {
                        statusColor = const Color(0xFFF59E0B);
                        statusIcon = const Icon(Icons.wifi_tethering_error_rounded, color: Color(0xFFF59E0B), size: 20);
                        statusSubtitle = proxy.isAndroidPlatform
                            ? 'Away from home LAN • Local server not installed'
                            : 'Away from home LAN';
                      }

                      return TvFocusable(
                        key: const Key('quick_menu_proxy_button'),
                        onTap: () {
                          _showProxyConfigDialog(context);
                        },
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        borderRadius: BorderRadius.circular(8),
                        child: Row(
                          children: [
                            statusIcon,
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      const Flexible(
                                        child: Text(
                                          'Home Streaming Proxy',
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.bold,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                        decoration: BoxDecoration(
                                          color: (isEnabled ? const Color(0xFF10B981) : Colors.grey[600]!).withValues(alpha: 0.2),
                                          borderRadius: BorderRadius.circular(4),
                                          border: Border.all(color: isEnabled ? const Color(0xFF10B981) : Colors.grey[600]!, width: 0.8),
                                        ),
                                        child: Text(
                                          isEnabled ? 'AUTO' : 'OFF',
                                          style: TextStyle(
                                            color: isEnabled ? const Color(0xFF10B981) : Colors.grey[400],
                                            fontSize: 9,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    statusSubtitle,
                                    style: TextStyle(fontSize: 12, color: statusColor),
                                  ),
                                ],
                              ),
                            ),
                            Switch(
                              value: isEnabled,
                              onChanged: (val) => proxy.setAutoDiscoveryEnabled(val),
                              activeColor: const Color(0xFF0D7FF2),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 8),
                ],

                // 4. Diagnostics & Logs
                TvFocusable(
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const DiagnosticsScreen()),
                    );
                  },
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  borderRadius: BorderRadius.circular(8),
                  child: const Row(
                    children: [
                      Icon(Icons.terminal_rounded, color: Color(0xFF0D7FF2), size: 20),
                      SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Diagnostics & Logs',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Inspect playback and sync health',
                              style: TextStyle(fontSize: 12, color: Color(0xFF94A3B8)),
                            ),
                          ],
                        ),
                      ),
                      Icon(Icons.arrow_forward_ios, size: 14, color: Colors.grey),
                    ],
                  ),
                ),
                const SizedBox(height: 8),

                // Playback Loading Timeout & App Updates (GitHub/desktop native only)
                if (shouldShowProxySettings) ...[
                  ListenableBuilder(
                    listenable: ProxyDiscoveryService.instance,
                    builder: (context, _) {
                      final showTimeout =
                          !_isAndroidPlatformUi() ||
                          ProxyDiscoveryService.instance.isAutoDiscoveryEnabled;
                      if (!showTimeout) return const SizedBox.shrink();
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: TvFocusable(
                          key: const Key('quick_menu_timeout_button'),
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            _showLoadingTimeoutDialog(context);
                          },
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          borderRadius: BorderRadius.circular(8),
                          child: const Row(
                            children: [
                              Icon(
                                Icons.timer_outlined,
                                color: Color(0xFF38BDF8),
                                size: 20,
                              ),
                              SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Playback Loading Timeout',
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.white,
                                      ),
                                    ),
                                    SizedBox(height: 2),
                                    Text(
                                      'Configure maximum wait time for streams (default 15s)',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Color(0xFF94A3B8),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Icon(
                                Icons.arrow_forward_ios,
                                size: 14,
                                color: Colors.grey,
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),

                  // App Updates & Releases
                  TvFocusable(
                    key: const Key('quick_menu_updates_button'),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      _showAppUpdatesDialog(context);
                    },
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    borderRadius: BorderRadius.circular(8),
                    child: const Row(
                      children: [
                        Icon(Icons.system_update_rounded, color: Color(0xFF38BDF8), size: 20),
                        SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'App Updates & Releases',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                              SizedBox(height: 2),
                              Text(
                                'Check GitHub Releases & local server builds',
                                style: TextStyle(fontSize: 12, color: Color(0xFF94A3B8)),
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.arrow_forward_ios, size: 14, color: Colors.grey),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                ],

                // 4. Refresh Data
                TvFocusable(
                  key: const Key('quick_menu_refresh_button'),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _MainScreenState.triggerRefresh(context);
                  },
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    borderRadius: BorderRadius.circular(8),
                    child: const Row(
                      children: [
                        Icon(Icons.refresh_rounded, color: Color(0xFF10B981), size: 20),
                        SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Refresh Matches',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                              SizedBox(height: 2),
                              Text(
                                'Reload latest tournaments and matches',
                                style: TextStyle(fontSize: 12, color: Color(0xFF94A3B8)),
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.arrow_forward_ios, size: 14, color: Colors.grey),
                      ],
                    ),
                  ),
                  if (!isWeb)
                    FutureBuilder<AppVersionDetails>(
                      future: AppUpdateService.instance.getVersionDetails(),
                      builder: (context, snapshot) {
                        if (!snapshot.hasData) return const SizedBox.shrink();
                        return Padding(
                          padding: const EdgeInsets.only(top: 12, bottom: 4),
                          child: Text(
                            key: const Key('quick_menu_version_label'),
                            snapshot.data!.displayString,
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 11, color: Colors.grey[500], letterSpacing: 0.3),
                          ),
                        );
                      },
                    ),
              ],
            ),
          ),
        ),
        );
      },
    );
  }

  static void _showLoadingTimeoutDialog(BuildContext context) async {
    final currentTimeout = await SettingsService.instance.loadPlaybackLoadingTimeoutSeconds();
    if (!context.mounted) return;

    final options = [
      (10, '10 seconds (Fast connection)'),
      (15, '15 seconds (Recommended / Default)'),
      (20, '20 seconds (Mobile / Slow proxy)'),
      (30, '30 seconds (High latency)'),
      (45, '45 seconds (Maximum patience)'),
    ];

    print("DEBUG: showDialog about to run"); showDialog(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            backgroundColor: const Color(0xFF1E293B),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: const BorderSide(color: Color(0xFF334155), width: 1.5),
            ),
            title: const Row(
              children: [
                Icon(Icons.timer_outlined, color: Color(0xFF38BDF8), size: 24),
                SizedBox(width: 10),
                Text(
                  'Playback Loading Timeout',
                  style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
                ),
              ],
            ),
            content: SizedBox(
              width: 380,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Select how long the player should wait for stream manifests and video initialization before automatically dismissing the loading screen:',
                    style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13, height: 1.4),
                  ),
                  const SizedBox(height: 16),
                  ...options.map((opt) {
                    final seconds = opt.$1;
                    final label = opt.$2;
                    final isSelected = seconds == currentTimeout;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () async {
                          await SettingsService.instance.savePlaybackLoadingTimeoutSeconds(seconds);
                          if (dialogCtx.mounted) Navigator.of(dialogCtx).pop();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('⏱️ Playback loading timeout set to ${seconds}s.'),
                                backgroundColor: const Color(0xFF10B981),
                                duration: const Duration(seconds: 3),
                              ),
                            );
                          }
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          decoration: BoxDecoration(
                            color: isSelected ? const Color(0xFF0F172A) : Colors.transparent,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: isSelected ? const Color(0xFF38BDF8) : const Color(0xFF334155),
                              width: isSelected ? 1.5 : 1,
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                isSelected ? Icons.radio_button_checked : Icons.radio_button_off,
                                color: isSelected ? const Color(0xFF38BDF8) : const Color(0xFF64748B),
                                size: 18,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  label,
                                  style: TextStyle(
                                    color: isSelected ? Colors.white : const Color(0xFFCBD5E1),
                                    fontSize: 13,
                                    fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogCtx).pop(),
                child: const Text('Close', style: TextStyle(color: Color(0xFF94A3B8))),
              ),
            ],
          );
        },
      ),
    );
  }

  static void triggerRefresh(BuildContext context) {
    context.findAncestorStateOfType<_MainScreenState>()?._triggerRefresh();
  }

  Future<void> _triggerRefresh() async {
    if (_isRefreshing || !mounted) return;
    _isRefreshing = true;

    bool dialogOpen = true;
    print("DEBUG: showDialog about to run"); showDialog(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext dialogContext) {
        return PopScope(
          canPop: false,
          child: Dialog(
            backgroundColor: const Color(0xFF182634),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: const BorderSide(color: Color(0xFF223547)),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: const [
                  SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      valueColor: AlwaysStoppedAnimation<Color>(Color(0xFF0D7FF2)),
                    ),
                  ),
                  SizedBox(width: 16),
                  Text(
                    "Refreshing...",
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ).then((_) {
      dialogOpen = false;
    });

    try {
      await Future.wait([
        filterController.fetchData(),
        Future.delayed(const Duration(milliseconds: 350)),
      ]);
    } catch (e) {
      debugPrint("Error during F5 refresh: ");
    } finally {
      if (dialogOpen && mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      _isRefreshing = false;
    }
  }



  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final isDesktop = isWideDesktopOrTvSize(size);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (TvTextFieldNavigationScope.exitFocusedTextField()) {
          return;
        }
        if (isFullscreenNotifier.value || isBrowserFullscreenNotifier.value) {
          _handleExitFullscreen();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            filterController.focusCurrentMatch();
          });
          return;
        }
        final showPlayerOnMobileNow =
            !isDesktop &&
            filterController.hasUserSelectedMatch &&
            !_mobileBrowseOverride;
        if (showPlayerOnMobileNow) {
          setState(() => _mobileBrowseOverride = true);
          return;
        }
        if (filterController.selectedTournamentId.isNotEmpty) {
          filterController.selectTournament('');
          return;
        }
        SystemNavigator.pop();
      },
      child: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.f5): _triggerRefresh,
          const SingleActivator(LogicalKeyboardKey.keyR, control: true): _triggerRefresh,
          const SingleActivator(LogicalKeyboardKey.escape, includeRepeats: false): () {
            if (TvTextFieldNavigationScope.exitFocusedTextField()) {
              return;
            }
            if (isFullscreenNotifier.value || isBrowserFullscreenNotifier.value) {
              _handleExitFullscreen();
              WidgetsBinding.instance.addPostFrameCallback((_) {
                filterController.focusCurrentMatch();
              });
              return;
            }
            final showPlayerOnMobileNow =
                !isDesktop &&
                filterController.hasUserSelectedMatch &&
                !_mobileBrowseOverride;
            if (showPlayerOnMobileNow) {
              setState(() => _mobileBrowseOverride = true);
              return;
            }
            if (filterController.selectedTournamentId.isNotEmpty) {
              filterController.selectTournament('');
            }
          },
        },
        child: ListenableBuilder(
      listenable: filterController,
      builder: (context, _) {
        if (filterController.isLoading && filterController.allTournaments.isEmpty) {
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        }
        final showPlayerOnMobile =
            !isDesktop &&
            filterController.hasUserSelectedMatch &&
            !_mobileBrowseOverride;

        return ValueListenableBuilder<bool>(
          valueListenable: isFullscreenNotifier,
          builder: (context, isFullscreen, _) {
            return Scaffold(
              backgroundColor: isFullscreen ? Colors.black : Theme.of(context).scaffoldBackgroundColor,
              body: SafeArea(
                top: !isFullscreen,
                bottom: false,
                left: !isFullscreen,
                right: !isFullscreen,
                child: Stack(
                  children: [
                    Row(
                    children: [
                      if (isDesktop && !isFullscreen) ...[
                        SizedBox(width: _sidebarWidth, child: const Sidebar()),
                        MouseRegion(
                          cursor: SystemMouseCursors.resizeColumn,
                          child: GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            onHorizontalDragStart: (_) => _resizingNotifier.value = true,
                            onHorizontalDragUpdate: (details) {
                              setState(() {
                                _sidebarWidth += details.delta.dx;
                                if (_sidebarWidth < 250) _sidebarWidth = 250;
                                if (_sidebarWidth > 600) _sidebarWidth = 600;
                              });
                            },
                            onHorizontalDragEnd: (_) => _resizingNotifier.value = false,
                            onHorizontalDragCancel: () => _resizingNotifier.value = false,
                            child: Container(width: 12, color: Colors.transparent),
                          ),
                        ),
                      ],
                      Expanded(
                        child: Column(
                          children: [
                            if (!isDesktop && !isFullscreen)
                              MobileHeader(
                                onRefresh: _triggerRefresh,
                                showBackToTournaments: showPlayerOnMobile,
                                onBackToTournaments: () {
                                  setState(() => _mobileBrowseOverride = true);
                                },
                              ),
                            if (!isDesktop &&
                                !isFullscreen &&
                                !showPlayerOnMobile)
                              Expanded(
                                child: Sidebar(
                                  showHeader: false,
                                  onRefresh: () => filterController.fetchData(),
                                  onResumeMatch: () {
                                    final isPortraitMobile =
                                        _isPortraitMobileSize(
                                          MediaQuery.sizeOf(context),
                                        );
                                    setState(
                                      () => _mobileBrowseOverride = false,
                                    );
                                    if (!isPortraitMobile) {
                                      _enterMobileLandscapeFullscreen();
                                    }
                                  },
                                ),
                              )
                            else
                              Expanded(
                                child: RefreshIndicator(
                                  color: const Color(0xFF0D7FF2),
                                  backgroundColor: const Color(0xFF182634),
                                  onRefresh: () async {
                                    await filterController.fetchData();
                                  },
                                  notificationPredicate: (notification) =>
                                      !isFullscreen,
                                  child: SingleChildScrollView(
                                    physics: isFullscreen
                                        ? const NeverScrollableScrollPhysics()
                                        : const AlwaysScrollableScrollPhysics(),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        if (isFullscreen)
                                          Container(
                                            height: MediaQuery.of(
                                              context,
                                            ).size.height,
                                            width: MediaQuery.of(
                                              context,
                                            ).size.width,
                                            color: Colors.black,
                                            child: Center(
                                              child: AspectRatio(
                                                aspectRatio: 16 / 9,
                                                child: VideoHero(
                                                  key: _videoHeroKey,
                                                  resizingNotifier:
                                                      _resizingNotifier,
                                                ),
                                              ),
                                            ),
                                          )
                                        else
                                          VideoHero(
                                            key: _videoHeroKey,
                                            resizingNotifier: _resizingNotifier,
                                          ),
                                        if (!isFullscreen) const MatchDetails(),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  ValueListenableBuilder<bool>(
                    valueListenable: _resizingNotifier,
                    builder: (context, isResizing, child) {
                      if (!isResizing) return const SizedBox.shrink();
                      return Positioned.fill(
                        child: PointerInterceptor(child: Container(color: Colors.transparent)),
                      );
                    },
                  ),
                ],
              ),
            ),
            );
          },
        );
      },
    ),
  ),
    );
  }
}

// --- Components ---

Widget _buildMenuSyncAlertDot() {
  return ListenableBuilder(
    listenable: UserDatabaseSyncService.instance,
    builder: (context, _) {
      final status = UserDatabaseSyncService.instance.status;
      if (status != SyncStatus.paused && status != SyncStatus.error) {
        return const SizedBox.shrink();
      }
      final color = status == SyncStatus.paused
          ? const Color(0xFFF59E0B)
          : const Color(0xFFF87171);
      final label = status == SyncStatus.paused
          ? 'Cloud sync paused'
          : 'Cloud sync error';
      return Semantics(
        label: label,
        child: Container(
          key: const Key('menu_sync_alert_dot'),
          width: 8,
          height: 8,
          margin: const EdgeInsets.only(left: 5),
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
      );
    },
  );
}

Widget _buildHeaderMenuButton(
  BuildContext context, {
  required Key key,
  required EdgeInsetsGeometry padding,
  double minHeight = 0,
}) {
  final child = Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const Icon(Icons.menu_rounded, color: Color(0xFF38BDF8), size: 16),
      const SizedBox(width: 5),
      const Text(
        'Menu',
        style: TextStyle(
          color: Colors.white,
          fontSize: 13,
          fontWeight: FontWeight.bold,
        ),
      ),
      _buildMenuSyncAlertDot(),
    ],
  );
  return TvFocusable(
    key: key,
    onTap: () => _MainScreenState.openTvQuickMenu(context),
    borderRadius: BorderRadius.circular(8),
    normalBackgroundColor: const Color(0xFF182634),
    normalBorderColor: const Color(0xFF0D7FF2),
    padding: padding,
    child: minHeight > 0
        ? ConstrainedBox(
            constraints: BoxConstraints(minHeight: minHeight),
            child: Center(child: child),
          )
        : child,
  );
}

class MobileHeader extends StatelessWidget {
  final VoidCallback? onRefresh;
  final bool showBackToTournaments;
  final VoidCallback? onBackToTournaments;

  const MobileHeader({
    super.key,
    this.onRefresh,
    this.showBackToTournaments = false,
    this.onBackToTournaments,
  });

  @override
  Widget build(BuildContext context) {
    final backLabel = filterController.selectedTournamentId.isNotEmpty
        ? 'Matches'
        : 'Tournaments';
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF101922),
        border: Border(bottom: BorderSide(color: Color(0xFF223649))),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            children: [
              Expanded(
                child: showBackToTournaments
                    ? Align(
                        alignment: Alignment.centerLeft,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 48),
                          child: InkWell(
                            key: const Key('mobile_back_to_tournaments_button'),
                            onTap: onBackToTournaments,
                            borderRadius: BorderRadius.circular(8),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 10,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.arrow_back_rounded,
                                    color: Color(0xFF38BDF8),
                                    size: 20,
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      backLabel,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 15,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      )
                    : Row(
                        children: [
                          SvgPicture.asset(
                            'assets/app_icon.svg',
                            width: 24,
                            height: 24,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              _appDisplayTitle(),
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.splineSans(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Refresh',
                    onPressed: onRefresh,
                    icon: const Icon(Icons.refresh, color: Colors.white),
                  ),
                  if (!_isWebUi()) ...[
                    const SizedBox(width: 4),
                    _buildHeaderMenuButton(
                      context,
                      key: const Key('mobile_header_menu_button'),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      minHeight: 48,
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class Sidebar extends StatefulWidget {
  final bool showHeader;
  final Future<void> Function()? onRefresh;
  final VoidCallback? onResumeMatch;

  const Sidebar({
    super.key,
    this.showHeader = true,
    this.onRefresh,
    this.onResumeMatch,
  });

  @override
  State<Sidebar> createState() => _SidebarState();
}

class _SidebarState extends State<Sidebar> {
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _firstTournamentFocusNode = FocusNode(
    debugLabel: 'first_tournament_item',
  );
  bool _fillCheckScheduled = false;
  bool _hasRequestedInitialTournamentFocus = false;

  @override
  void initState() {
    super.initState();
    _searchController.text = filterController.searchQuery;
    _scrollController.addListener(_onScroll);
    filterController.addListener(_scheduleViewportFillCheck);
    _scheduleViewportFillCheck();
  }

  void _onScroll() => _checkViewportFill();

  void _scheduleViewportFillCheck() {
    if (_fillCheckScheduled || !mounted) return;
    _fillCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fillCheckScheduled = false;
      if (!mounted) return;
      _checkViewportFill();
      _maybeFocusFirstTournamentOnTv();
    });
  }

  void _maybeFocusFirstTournamentOnTv() {
    if (_hasRequestedInitialTournamentFocus) return;
    if (!isWideDesktopOrTvSize(MediaQuery.sizeOf(context))) return;
    if (filterController.isLoading ||
        filterController.selectedTournamentId.isNotEmpty ||
        filterController.hasUserSelectedMatch ||
        filterController.availableTournaments.isEmpty ||
        TvTextFieldNavigationScope.focusedEditableText() != null) {
      return;
    }
    if (_firstTournamentFocusNode.context?.mounted == true) {
      _hasRequestedInitialTournamentFocus = true;
      _firstTournamentFocusNode.requestFocus();
    }
  }

  void _checkViewportFill() {
    if (filterController.selectedTournamentId.isNotEmpty ||
        filterController.searchQuery.trim().isNotEmpty ||
        filterController.isLoading ||
        filterController.isLoadingMoreTournaments ||
        !filterController.hasMoreTournaments ||
        filterController.lastLoadMoreFailed ||
        !_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    if (!position.hasContentDimensions) return;
    if (position.pixels >= position.maxScrollExtent - 200) {
      filterController.loadMoreTournaments();
    }
  }

  @override
  void dispose() {
    filterController.removeListener(_scheduleViewportFillCheck);
    _firstTournamentFocusNode.dispose();
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: filterController,
      builder: (context, _) {
        final selectedTournamentId = filterController.selectedTournamentId;
        final isDetailView = selectedTournamentId.isNotEmpty;
        final VoidCallback? jumpRightToFullscreen = filterController.hasUserSelectedMatch
            ? () => filterController.focusFullscreenButton()
            : null;

        final scrollContent = SingleChildScrollView(
          controller: _scrollController,
          physics: widget.onRefresh != null
              ? const AlwaysScrollableScrollPhysics()
              : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
                      // Search
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: TextField(
                          controller: _searchController,
                          onChanged:
                              (value) => filterController.setSearchQuery(value),
                          decoration: InputDecoration(
                            hintText: 'Search tournaments, players...',
                            hintStyle: TextStyle(
                              color: Colors.grey[400],
                              fontSize: 14,
                            ),
                            prefixIcon: Icon(
                              Icons.search,
                              color: Colors.grey[400],
                              size: 20,
                            ),
                            suffixIcon: filterController.searchQuery.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.clear, color: Colors.grey, size: 18),
                                    onPressed: () {
                                      _searchController.clear();
                                      filterController.setSearchQuery('');
                                    },
                                  )
                                : null,
                            filled: true,
                            fillColor: const Color(0xFF182634),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                              borderSide: const BorderSide(
                                color: Color(0xFF223649),
                              ),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                              borderSide: const BorderSide(
                                color: Color(0xFF223649),
                              ),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                              borderSide: const BorderSide(
                                color: Color(0xFF0D7FF2),
                                width: 2,
                              ),
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 0,
                            ),
                          ),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                          ),
                        ),
                      ),

                      if (!isDetailView) ...[
                        // Web utility bar (Web hides the native Quick Menu)
                        if (_isWebUi())
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 4,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: ListenableBuilder(
                                    listenable:
                                        UserDatabaseSyncService.instance,
                                    builder: (context, _) {
                                      final syncService =
                                          UserDatabaseSyncService.instance;
                                      final status = syncService.status;
                                      final isConnected =
                                          syncService.isConnected;
                                      final Color badgeColor;
                                      final IconData badgeIcon;
                                      final String badgeText;

                                      switch (status) {
                                        case SyncStatus.paused:
                                          badgeColor = const Color(0xFFF59E0B);
                                          badgeIcon =
                                              Icons.pause_circle_filled_rounded;
                                          badgeText = 'PAUSED';
                                          break;
                                        case SyncStatus.error:
                                          badgeColor = const Color(0xFFF87171);
                                          badgeIcon =
                                              Icons.error_outline_rounded;
                                          badgeText = 'Error';
                                          break;
                                        case SyncStatus.syncing:
                                          badgeColor = const Color(0xFF38BDF8);
                                          badgeIcon = Icons.sync;
                                          badgeText = 'Syncing';
                                          break;
                                        case SyncStatus.idle:
                                          badgeColor = isConnected
                                              ? const Color(0xFF10B981)
                                              : Colors.grey[500]!;
                                          badgeIcon = isConnected
                                              ? Icons.cloud_done
                                              : Icons.cloud_queue;
                                          badgeText =
                                              isConnected ? 'Sync' : 'Offline';
                                          break;
                                        case SyncStatus.disconnected:
                                          badgeColor = Colors.grey[500]!;
                                          badgeIcon = Icons.cloud_queue;
                                          badgeText = 'Offline';
                                          break;
                                      }

                                      return TvFocusable(
                                        onTap: () {
                                          Navigator.of(context).push(
                                            MaterialPageRoute(
                                              builder: (_) =>
                                                  const CloudSyncScreen(),
                                            ),
                                          );
                                        },
                                        borderRadius: BorderRadius.circular(8),
                                        normalBackgroundColor:
                                            const Color(0xFF182634),
                                        normalBorderColor:
                                            status == SyncStatus.paused
                                                ? const Color(0xFFF59E0B)
                                                : const Color(0xFF223649),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 8,
                                        ),
                                        child: Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            Icon(
                                              badgeIcon,
                                              size: 14,
                                              color: badgeColor,
                                            ),
                                            const SizedBox(width: 4),
                                            Flexible(
                                              child: Text(
                                                badgeText,
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.bold,
                                                  color: badgeColor,
                                                ),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: TvFocusable(
                                    onTap: () {
                                      Navigator.of(context).push(
                                        MaterialPageRoute(
                                          builder: (_) =>
                                              const LinkedDevicesScreen(),
                                        ),
                                      );
                                    },
                                    borderRadius: BorderRadius.circular(8),
                                    normalBackgroundColor:
                                        const Color(0xFF182634),
                                    normalBorderColor:
                                        const Color(0xFF223649),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 8,
                                    ),
                                    child: const Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Icon(
                                          Icons.devices_rounded,
                                          size: 14,
                                          color: Color(0xFF818CF8),
                                        ),
                                        SizedBox(width: 4),
                                        Flexible(
                                          child: Text(
                                            'Link Device',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.bold,
                                              color: Color(0xFF818CF8),
                                            ),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                TvFocusable(
                                  key: const Key('sidebar_web_logs_button'),
                                  onTap: () {
                                    Navigator.of(context).push(
                                      MaterialPageRoute(
                                        builder: (_) =>
                                            const DiagnosticsScreen(),
                                      ),
                                    );
                                  },
                                  onRight: jumpRightToFullscreen,
                                  borderRadius: BorderRadius.circular(8),
                                  normalBackgroundColor:
                                      const Color(0xFF182634),
                                  normalBorderColor: const Color(0xFF223649),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 8,
                                  ),
                                  child: const Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.terminal_rounded,
                                        size: 14,
                                        color: Color(0xFF38BDF8),
                                      ),
                                      SizedBox(width: 4),
                                      Text(
                                        'Logs',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.bold,
                                          color: Color(0xFF38BDF8),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),

                        // --- LIST VIEW (Single Filters Button + Tournament List) ---
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const SizedBox(height: 4),
                              TvFocusable(
                                key: const Key('sidebar_filters_button'),
                                onRight: jumpRightToFullscreen,
                                onTap: () => showWttFiltersDialog(context),
                                borderRadius: BorderRadius.circular(8),
                                normalBackgroundColor: const Color(0xFF182634),
                                normalBorderColor:
                                    filterController.hasCustomFilters
                                        ? const Color(0xFF0D7FF2)
                                        : const Color(0xFF223649),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                                child: Row(
                                  children: [
                                    const Icon(
                                      Icons.tune_rounded,
                                      size: 18,
                                      color: Color(0xFF38BDF8),
                                    ),
                                    const SizedBox(width: 8),
                                    const Text(
                                      'Filters',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.white,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        buildFilterSummary(filterController),
                                        textAlign: TextAlign.right,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 11,
                                          color: Color(0xFF94A3B8),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    const Icon(
                                      Icons.chevron_right_rounded,
                                      size: 18,
                                      color: Color(0xFF94A3B8),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 16),
                              const Text(
                                'Tournaments',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: Colors.grey,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 8),
                              if (filterController.availableTournaments.isEmpty) ...[
                                Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 8),
                                  child: Text(
                                    filterController.searchQuery.isNotEmpty
                                        ? 'No tournaments found matching "${filterController.searchQuery}"'
                                        : 'No tournaments available',
                                    style: TextStyle(color: Colors.grey[400], fontSize: 12),
                                  ),
                                ),
                              ],
                              ...filterController.availableTournaments
                                  .asMap()
                                  .entries
                                  .map((entry) {
                                final index = entry.key;
                                final tournament = entry.value;
                                return TvFocusable(
                                  focusNode: index == 0
                                      ? _firstTournamentFocusNode
                                      : null,
                                  autoFocus:
                                      index == 0 &&
                                      isWideDesktopOrTvSize(
                                        MediaQuery.sizeOf(context),
                                      ),
                                  onRight: jumpRightToFullscreen,
                                  margin: const EdgeInsets.only(bottom: 6),
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 12,
                                    horizontal: 12,
                                  ),
                                  borderRadius: BorderRadius.circular(8),
                                  normalBackgroundColor: const Color(0xFF182634),
                                  normalBorderColor: const Color(0xFF223649),
                                  onTap:
                                      () => filterController.selectTournament(
                                        tournament.id,
                                      ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          tournament.name,
                                          style: const TextStyle(
                                            fontSize: 13,
                                            color: Colors.white,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      if (tournament.hasLive) ...[
                                        const SizedBox(width: 6),
                                        _buildLivePillBadge(Key('tournament_live_badge_${tournament.id}')),
                                      ],
                                      const SizedBox(width: 4),
                                      const Icon(
                                        Icons.chevron_right,
                                        size: 16,
                                        color: Color(0xFF0D7FF2),
                                      ),
                                    ],
                                  ),
                                );
                              }),
                              if (filterController.isLoadingMoreTournaments)
                                const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 16),
                                  child: Center(
                                    child: SizedBox(
                                      width: 24,
                                      height: 24,
                                      child: CircularProgressIndicator(strokeWidth: 2.5),
                                    ),
                                  ),
                                ),
                              SizedBox(
                                height:
                                    20 + MediaQuery.paddingOf(context).bottom,
                              ),
                            ],
                          ),
                        ),
                      ] else ...[
                        // --- DETAIL VIEW (Back Button + Matches) ---
                        if (filterController.isLoadingTournamentMatches)
                          const Padding(
                            padding: EdgeInsets.all(32),
                            child: Center(child: CircularProgressIndicator()),
                          )
                        else
                          Builder(
                          builder: (context) {
                            final tournament =
                                filterController.allTournaments.firstWhere(
                                  (t) => t.id == selectedTournamentId,
                                  orElse:
                                      () => const Tournament(
                                        id: '',
                                        name: 'Unknown',
                                        year: 0,
                                        type: TournamentType.contender,
                                        location: '',
                                      ),
                                );

                            final matches =
                                filterController.getMatchesForTournament(
                                  tournament.id,
                                );

                            // Group matches by canonical stage (e.g. Final, Semi-Final, Quarter-Final, R16, R32)
                            final Map<String, List<Match>> matchesByDay = {};
                            for (var m in matches) {
                              final groupKey = m.stage.isNotEmpty
                                  ? m.stage
                                  : (m.session != null ? '${m.day} - Round ${m.session}' : m.day);
                              matchesByDay.putIfAbsent(groupKey, () => []).add(m);
                            }

                            // Sort groups by stageOrder descending (Finals at top down to Group Stage / Qualifying), then by date
                            final sortedDays = matchesByDay.keys.toList()
                              ..sort((a, b) {
                                final matchesA = matchesByDay[a]!;
                                final matchesB = matchesByDay[b]!;

                                final orderA = matchesA.map((m) => m.stageOrder).reduce((curr, next) => curr > next ? curr : next);
                                final orderB = matchesB.map((m) => m.stageOrder).reduce((curr, next) => curr > next ? curr : next);

                                if (orderA != orderB) {
                                  return orderB.compareTo(orderA);
                                }

                                DateTime? getMaxDate(List<Match> mList) {
                                  final dates = mList
                                      .map((m) => m.effectiveTimestamp)
                                      .whereType<DateTime>();
                                  if (dates.isEmpty) return null;
                                  return dates.reduce((curr, next) =>
                                      curr.isAfter(next) ? curr : next);
                                }

                                final dateA = getMaxDate(matchesA);
                                final dateB = getMaxDate(matchesB);

                                int dateCompare = 0;
                                if (dateA != null && dateB != null) {
                                  dateCompare = dateB.compareTo(dateA);
                                } else if (dateA == null && dateB != null) {
                                  dateCompare = 1;
                                } else if (dateB == null && dateA != null) {
                                  dateCompare = -1;
                                }

                                if (dateCompare != 0) return dateCompare;

                                final sessionA = matchesA.first.session ?? 0;
                                final sessionB = matchesB.first.session ?? 0;

                                return sessionB.compareTo(sessionA);
                              });

                            return Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  TvFocusable(
                                    margin: const EdgeInsets.only(bottom: 8),
                                    onRight: jumpRightToFullscreen,
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 8,
                                      horizontal: 8,
                                    ),
                                    borderRadius: BorderRadius.circular(6),
                                    onTap:
                                        () => filterController.selectTournament(
                                          '',
                                        ), // Go back
                                    child: const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.arrow_back,
                                          size: 16,
                                          color: Color(0xFF38BDF8),
                                        ),
                                        SizedBox(width: 8),
                                        Flexible(
                                          child: Text(
                                            'Back to Tournaments',
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: Color(0xFF38BDF8),
                                              fontSize: 12,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    tournament.name,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  const SizedBox(height: 16),
                                  if (matches.isEmpty)
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 16,
                                      ),
                                      child: Text(
                                        filterController.searchQuery.isNotEmpty
                                            ? 'No matches found matching "${filterController.searchQuery}"'
                                            : 'No matches found for current filters.',
                                        style: TextStyle(
                                          color: Colors.grey[400],
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                  FocusTraversalGroup(
                                    policy: WidgetOrderTraversalPolicy(),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        ...sortedDays.asMap().entries.map((dayEntry) {
                                          final dayIndex = dayEntry.key;
                                          final day = dayEntry.value;
                                          final dayMatches = matchesByDay[day]!;
                                          final isDayExpanded =
                                              filterController.isDayExpanded(
                                                tournament.id,
                                                day,
                                              );

                                          return Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              TvFocusable(
                                                autoFocus: dayIndex == 0,
                                                onRight: jumpRightToFullscreen,
                                                margin: const EdgeInsets.only(bottom: 4),
                                                padding: const EdgeInsets.symmetric(
                                                  vertical: 8,
                                                  horizontal: 6,
                                                ),
                                                borderRadius: BorderRadius.circular(6),
                                                onTap:
                                                    () => filterController.toggleDay(
                                                      tournament.id,
                                                      day,
                                                    ),
                                                child: Row(
                                                  children: [
                                                    Icon(
                                                      isDayExpanded
                                                          ? Icons
                                                              .keyboard_arrow_down
                                                          : Icons
                                                              .keyboard_arrow_right,
                                                      size: 18,
                                                      color: const Color(0xFF0D7FF2),
                                                    ),
                                                    const SizedBox(width: 8),
                                                    Expanded(
                                                      child: Text(
                                                        day,
                                                        style: const TextStyle(
                                                          color: Colors.white,
                                                          fontSize: 13,
                                                          fontWeight: FontWeight.bold,
                                                        ),
                                                        overflow: TextOverflow.ellipsis,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              if (isDayExpanded)
                                                ...dayMatches.asMap().entries.map((entry) {
                                                  final index = entry.key;
                                                  final match = entry.value;
                                                  final isMatchSelected =
                                                      filterController
                                                          .selectedMatch
                                                          .id ==
                                                      match.id;
                                                  return ListenableBuilder(
                                                    listenable: PlaybackProgressService.instance,
                                                    builder: (context, _) {
                                                      final progressRatio = PlaybackProgressService.instance.getProgressRatio(
                                                        matchId: match.id,
                                                        defaultOffsetSeconds: match.offsetSeconds ?? 0,
                                                        matchDurationSeconds: match.durationSeconds,
                                                        youtubeId: match.youtubeId,
                                                      );
                                                      return TvFocusable(
                                                        focusNode: isMatchSelected ? filterController.currentMatchFocusNode : null,
                                                        onRight: isMatchSelected
                                                            ? () => filterController.focusPlayButton()
                                                            : jumpRightToFullscreen,
                                                        margin: const EdgeInsets.only(bottom: 4),
                                                        padding: const EdgeInsets.symmetric(
                                                          vertical: 8,
                                                          horizontal: 8,
                                                        ),
                                                        borderRadius: BorderRadius.circular(6),
                                                        autoFocus: index == 0,
                                                        normalBackgroundColor: isMatchSelected
                                                            ? const Color(0xFF182634)
                                                            : Colors.transparent,
                                                        normalBorderColor: isMatchSelected
                                                            ? const Color(0xFF0D7FF2)
                                                            : Colors.transparent,
                                                        onTap: () {
                                                          final size = MediaQuery.sizeOf(context);
                                                          final isPortrait = _isPortraitMobileSize(size);
                                                          final isPhoneLand = _isPhoneLandscapeSize(size);
                                                          if (isPhoneLand) {
                                                            filterController.selectMatch(
                                                              match,
                                                              autoFullscreen: false,
                                                            );
                                                            _enterMobileLandscapeFullscreen();
                                                          } else {
                                                            filterController.selectMatch(
                                                              match,
                                                              autoFullscreen: !isPortrait,
                                                            );
                                                          }
                                                        },
                                                        child: Padding(
                                                          padding: const EdgeInsets.only(left: 14),
                                                          child: Column(
                                                            crossAxisAlignment: CrossAxisAlignment.start,
                                                            children: [
                                                              Row(
                                                                children: [
                                                                  Icon(
                                                                    (isMatchSelected && filterController.hasUserSelectedMatch)
                                                                        ? Icons.play_circle_filled
                                                                        : Icons.play_circle_outline,
                                                                    size: 16,
                                                                    color: isMatchSelected
                                                                        ? const Color(0xFF0D7FF2)
                                                                        : Colors.grey[400],
                                                                  ),
                                                                  const SizedBox(width: 8),
                                                                  Expanded(
                                                                    child: Text(
                                                                      match.title,
                                                                      style: TextStyle(
                                                                        fontSize: 12,
                                                                        color: isMatchSelected
                                                                            ? Colors.white
                                                                            : Colors.grey[300],
                                                                        fontWeight: isMatchSelected
                                                                            ? FontWeight.bold
                                                                            : FontWeight.normal,
                                                                      ),
                                                                      overflow:
                                                                          TextOverflow
                                                                              .ellipsis,
                                                                    ),
                                                                  ),
                                                                  if (match.isLive) ...[
                                                                    const SizedBox(width: 6),
                                                                    _buildLivePillBadge(Key('match_live_badge_${match.id}')),
                                                                  ],
                                                                  if (isMatchSelected && filterController.hasUserSelectedMatch) ...[
                                                                    const SizedBox(width: 6),
                                                                    Container(
                                                                      key: Key('match_playing_badge_${match.id}'),
                                                                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                                                                      decoration: BoxDecoration(
                                                                        color: const Color(0xFF0D7FF2).withValues(alpha: 0.22),
                                                                        borderRadius: BorderRadius.circular(4),
                                                                        border: Border.all(
                                                                          color: const Color(0xFF64B5F6).withValues(alpha: 0.6),
                                                                          width: 0.8,
                                                                        ),
                                                                      ),
                                                                      child: const Row(
                                                                        mainAxisSize: MainAxisSize.min,
                                                                        children: [
                                                                          Icon(Icons.graphic_eq_rounded, size: 11, color: Color(0xFF64B5F6)),
                                                                          SizedBox(width: 3),
                                                                          Text(
                                                                            'Playing',
                                                                            style: TextStyle(
                                                                              fontSize: 10,
                                                                              fontWeight: FontWeight.bold,
                                                                              color: Color(0xFF64B5F6),
                                                                            ),
                                                                          ),
                                                                        ],
                                                                      ),
                                                                    ),
                                                                  ],
                                                                  if (progressRatio != null) ...[
                                                                    const SizedBox(width: 6),
                                                                    Container(
                                                                      key: Key('match_progress_badge_${match.id}'),
                                                                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                                                                      decoration: BoxDecoration(
                                                                        color: const Color(0xFF0D7FF2).withValues(alpha: 0.18),
                                                                        borderRadius: BorderRadius.circular(4),
                                                                        border: Border.all(
                                                                          color: const Color(0xFF0D7FF2).withValues(alpha: 0.5),
                                                                          width: 0.8,
                                                                        ),
                                                                      ),
                                                                      child: Text(
                                                                        '${(progressRatio * 100).round()}%',
                                                                        style: const TextStyle(
                                                                          fontSize: 10,
                                                                          fontWeight: FontWeight.w600,
                                                                          color: Color(0xFF64B5F6),
                                                                        ),
                                                                      ),
                                                                    ),
                                                                  ],
                                                                ],
                                                              ),
                                                              if (progressRatio != null) ...[
                                                                const SizedBox(height: 5),
                                                                ClipRRect(
                                                                  borderRadius: BorderRadius.circular(2),
                                                                  child: LinearProgressIndicator(
                                                                    key: Key('match_progress_bar_${match.id}'),
                                                                    value: progressRatio,
                                                                    minHeight: 2.5,
                                                                    backgroundColor: Colors.white.withValues(alpha: 0.12),
                                                                    valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFF0D7FF2)),
                                                                  ),
                                                                ),
                                                              ],
                                                            ],
                                                          ),
                                                        ),
                                                      );
                                                    },
                                                  );
                                                }),
                                            ],
                                          );
                                        }),
                                      ],
                                    ),
                                  ),
                                  SizedBox(
                                    height:
                                        20 +
                                        MediaQuery.paddingOf(context).bottom,
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                );

        return Container(
          decoration: BoxDecoration(
            color: const Color(0xFF101922).withValues(alpha: 0.95),
            border: widget.showHeader
                ? const Border(right: BorderSide(color: Color(0xFF223649)))
                : null,
          ),
          child: SafeArea(
            top: widget.showHeader,
            bottom: false,
            child: Column(
              children: [
                if (widget.showHeader)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    decoration: const BoxDecoration(
                      border: Border(
                        bottom: BorderSide(color: Color(0xFF223649)),
                      ),
                    ),
                    child: Row(
                      children: [
                        SvgPicture.asset(
                          'assets/app_icon.svg',
                          width: 28,
                          height: 28,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _appDisplayTitle(),
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.splineSans(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (_isWebUi())
                          Tooltip(
                            message: 'Refresh matches (F5 / Ctrl+R)',
                            child: Material(
                              color: const Color(0xFF182634),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                                side:
                                    const BorderSide(color: Color(0xFF223649)),
                              ),
                              child: InkWell(
                                key: const Key('sidebar_web_refresh_button'),
                                mouseCursor: SystemMouseCursors.click,
                                borderRadius: BorderRadius.circular(8),
                                onTap: () {
                                  Scaffold.maybeOf(context)?.closeDrawer();
                                  _MainScreenState.triggerRefresh(context);
                                },
                                child: const Padding(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 6,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.refresh_rounded,
                                        color: Color(0xFF38BDF8),
                                        size: 16,
                                      ),
                                      SizedBox(width: 5),
                                      Text(
                                        'Refresh',
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontSize: 13,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          )
                        else
                          _buildHeaderMenuButton(
                            context,
                            key: const Key('sidebar_logo_menu_button'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                          ),
                      ],
                    ),
                  ),
                if (filterController.hasUserSelectedMatch)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                    child: TvFocusable(
                      key: const Key('sidebar_return_fullscreen_banner'),
                      focusNode: filterController.returnFullscreenFocusNode,
                      autoFocus: false,
                      onRight: () => filterController.focusFullscreenButton(),
                      borderRadius: BorderRadius.circular(8),
                      normalBackgroundColor: const Color(0xFF13293D),
                      normalBorderColor:
                          const Color(0xFF0D7FF2).withValues(alpha: 0.6),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      onTap: () {
                        Scaffold.maybeOf(context)?.closeDrawer();
                        if (widget.onResumeMatch != null) {
                          widget.onResumeMatch!();
                        } else {
                          filterController.enterFullscreen();
                        }
                      },
                      child: Row(
                        children: [
                          const Icon(
                            Icons.play_circle_filled,
                            color: Color(0xFF0D7FF2),
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _isPortraitMobileSize(
                                        MediaQuery.sizeOf(context),
                                      )
                                      ? 'NOW PLAYING • RESUME'
                                      : 'NOW PLAYING • FULLSCREEN',
                                  style: const TextStyle(
                                    color: Color(0xFF64B5F6),
                                    fontSize: 9,
                                    fontWeight: FontWeight.bold,
                                    letterSpacing: 0.7,
                                  ),
                                ),
                                const SizedBox(height: 1),
                                Text(
                                  filterController.selectedMatch.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          Icon(
                            _isPortraitMobileSize(MediaQuery.sizeOf(context))
                                ? Icons.play_arrow_rounded
                                : Icons.fullscreen_rounded,
                            color: Colors.white,
                            size: 20,
                          ),
                        ],
                      ),
                    ),
                  ),
                Expanded(
                  child: NotificationListener<ScrollMetricsNotification>(
                    onNotification: (notification) {
                      if (notification.depth != 0) return false;
                      _scheduleViewportFillCheck();
                      return false;
                    },
                    child: widget.onRefresh != null
                        ? RefreshIndicator(
                            color: const Color(0xFF0D7FF2),
                            backgroundColor: const Color(0xFF182634),
                            onRefresh: widget.onRefresh!,
                            child: scrollContent,
                          )
                        : scrollContent,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class VideoHero extends StatefulWidget {
  final ValueNotifier<bool>? resizingNotifier;

  const VideoHero({super.key, this.resizingNotifier});

  @override
  State<VideoHero> createState() => _VideoHeroState();
}

class _VideoHeroState extends State<VideoHero> {
  void _handleFullscreenToggle() => _toggleAppFullscreen();

  void _handleExitFullscreen() => _exitAppFullscreen();

  @override
  void initState() {
    super.initState();
    FullscreenService.registerGlobalHotkey(_handleFullscreenToggle);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        filterController,
        ProxyDiscoveryService.instance,
      ]),
      builder: (context, _) {
        if (!filterController.hasUserSelectedMatch) {
          final proxy = ProxyDiscoveryService.instance;
          final bool isProxyOff = !proxy.isAutoDiscoveryEnabled && !proxy.isLocalhostActive;
          final bool isAndroidWithoutServer =
              proxy.isAndroidPlatform && !proxy.hasActiveStreamingServer;
          final availability = proxy.availability;
          final bool isBusyStartingOrChecking =
              proxy.isStartingLocalServer || proxy.isCheckingServer;

          if (!_isWebUi() &&
              !_isAndroidYoutubeIframeActive() &&
              (isProxyOff || isAndroidWithoutServer)) {
            return AspectRatio(
              aspectRatio: 16 / 9,
              child: Container(
                key: const Key('cold_start_banner'),
                decoration: BoxDecoration(
                  color: const Color(0xFF0F172A),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                        color: (isProxyOff ? const Color(0xFFF59E0B) : const Color(0xFF0D7FF2)).withValues(alpha: 0.3),
                        width: 1.5,
                      ),
                    ),
                    padding: const EdgeInsets.all(20),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 480),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: (isProxyOff ? const Color(0xFFF59E0B) : const Color(0xFF0D7FF2)).withValues(alpha: 0.15),
                                shape: BoxShape.circle,
                              ),
                              child: isBusyStartingOrChecking
                                  ? const SizedBox(
                                      width: 36,
                                      height: 36,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 3,
                                        color: Color(0xFF38BDF8),
                                      ),
                                    )
                                  : Icon(
                                      isProxyOff ? Icons.wifi_off_rounded : Icons.dns_rounded,
                                      size: 40,
                                      color: isProxyOff ? const Color(0xFFFBBF24) : const Color(0xFF38BDF8),
                                    ),
                            ),
                            const SizedBox(height: 14),
                            Text(
                              isProxyOff
                                  ? 'Streaming Proxy Disabled'
                                  : proxy.isCheckingServer
                                      ? 'Checking Streaming Server...'
                                      : proxy.isStartingLocalServer
                                          ? 'Starting Local Streaming Server...'
                                          : availability == StreamingServerAvailability.installedNotRunning
                                              ? 'Local Streaming Server Stopped'
                                              : 'Streaming Server Required',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 17,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 0.5,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              isProxyOff
                                  ? 'Matches cannot play while Home Streaming Proxy is disabled.'
                                  : proxy.isCheckingServer
                                      ? 'Detecting Home LAN proxy or on-device streaming server...'
                                      : proxy.isStartingLocalServer
                                          ? 'Away from home Wi-Fi — starting the WTT Server companion app on your phone...'
                                          : availability == StreamingServerAvailability.installedNotRunning
                                              ? 'Away from home Wi-Fi. Start your installed phone server or retry home Wi-Fi detection.'
                                              : 'A companion streaming server is required for local playback on mobile network.',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(height: 18),
                            if (isProxyOff) ...[
                              ElevatedButton.icon(
                                icon: const Icon(Icons.power_settings_new_rounded, size: 18),
                                label: const Text('Enable Home Streaming Proxy'),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF0D7FF2),
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                ),
                                onPressed: () {
                                  ProxyDiscoveryService.instance.setAutoDiscoveryEnabled(true);
                                },
                              ),
                            ] else if (!isBusyStartingOrChecking) ...[
                              if (availability == StreamingServerAvailability.installedNotRunning) ...[
                                ElevatedButton.icon(
                                  icon: const Icon(Icons.rocket_launch_rounded, size: 18),
                                  label: const Text('Start Local Server'),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFF0D7FF2),
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                  ),
                                  onPressed: () async {
                                    final nextStatus = await ProxyDiscoveryService.instance
                                        .ensureBestServer(allowAutoStartLocal: true);
                                    if (nextStatus == StreamingServerAvailability.installedNotRunning) {
                                      await ProxyDiscoveryService.instance.launchServerCompanionApp();
                                    }
                                  },
                                ),
                                const SizedBox(height: 10),
                                OutlinedButton.icon(
                                  icon: const Icon(Icons.wifi_find_rounded, size: 18),
                                  label: const Text('Retry Home Wi-Fi Detection'),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: const Color(0xFF38BDF8),
                                    side: const BorderSide(color: Color(0xFF0284C7)),
                                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                  ),
                                  onPressed: () {
                                    ProxyDiscoveryService.instance.ensureBestServer();
                                  },
                                ),
                              ] else ...[
                                ElevatedButton.icon(
                                  icon: const Icon(Icons.open_in_browser_rounded, size: 18),
                                  label: const Text('Install Companion Server (GitHub Releases)'),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFF0D7FF2),
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                  ),
                                  onPressed: () {
                                    AppUpdateService.instance.launchDownload(
                                      proxy.getServerInstallGuideUrl(),
                                    );
                                  },
                                ),
                                const SizedBox(height: 10),
                                OutlinedButton.icon(
                                  icon: const Icon(Icons.wifi_find_rounded, size: 18),
                                  label: const Text('Retry Home Wi-Fi Detection'),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: const Color(0xFF38BDF8),
                                    side: const BorderSide(color: Color(0xFF0284C7)),
                                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                  ),
                                  onPressed: () {
                                    ProxyDiscoveryService.instance.ensureBestServer();
                                  },
                                ),
                              ],
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              }

              return AspectRatio(
                aspectRatio: 16 / 9,
                child: Container(
                  key: const Key('cold_start_banner'),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F172A),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: const Color(0xFF1E293B),
                      width: 1,
                    ),
                  ),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1E293B).withValues(alpha: 0.6),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.play_circle_outline_rounded,
                            size: 48,
                            color: Color(0xFF0D7FF2),
                          ),
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'Select match to start playing',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.5,
                          ),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'Choose a tournament and match from the sidebar',
                          style: TextStyle(
                            color: Color(0xFF94A3B8),
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
        }

        final match = filterController.selectedMatch;
        return ValueListenableBuilder<bool>(
          valueListenable: isBrowserFullscreenNotifier,
          builder: (context, isBrowserFullscreen, _) {
            return VideoPlayerWidget.create(
              key: const Key('main_video_player'),
              resizingNotifier: widget.resizingNotifier,
              matchId: match.id,
              youtubeId: match.youtubeId,
              imageUrl: match.imageUrl,
              offsetSeconds: match.offsetSeconds ?? 0,
              matchDurationSeconds: match.durationSeconds,
              isLive: match.isLive,
              startSq: match.startSq,
              onDoubleTap: _handleFullscreenToggle,
              autoPlay: true,
              isFullscreen: isFullscreenNotifier.value,
              isBrowserFullscreen: isBrowserFullscreen,
              onBack: _handleExitFullscreen,
              useIframePlayer: _isAndroidYoutubeIframeActive(),
            );
          },
        );
      },
    );
  }
}

class MatchDetails extends StatelessWidget {
  const MatchDetails({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: filterController,
      builder: (context, _) {
        if (!filterController.hasUserSelectedMatch) {
          return const SizedBox.shrink();
        }
        final match = filterController.selectedMatch;
        final tournament = filterController.allTournaments.firstWhere(
          (t) => t.id == match.tournamentId,
          orElse: () => const Tournament(
              id: '',
              name: 'Unknown',
              year: 0,
              type: TournamentType.contender,
              location: ''),
        );

        final isMobile = !isWideDesktopOrTvSize(MediaQuery.sizeOf(context));
        final pad = isMobile ? 16.0 : 24.0;
        final bottomInset = MediaQuery.paddingOf(context).bottom;
        return Padding(
          padding: EdgeInsets.fromLTRB(pad, pad, pad, pad + bottomInset),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 1. Tag & Tournament Header
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0D7FF2).withValues(alpha: 0.2),
                      border: Border.all(
                        color: const Color(0xFF0D7FF2).withValues(alpha: 0.3),
                      ),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      match.tag,
                      style: const TextStyle(
                        color: Color(0xFF0D7FF2),
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 1,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      tournament.location.isNotEmpty
                          ? '${tournament.name} • ${tournament.location}'
                          : tournament.name,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.grey[400],
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // 2. Main Match Title
              Text(
                match.title,
                style: GoogleFonts.splineSans(
                  fontSize: isMobile ? 20 : 26,
                  fontWeight: FontWeight.bold,
                  height: 1.15,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 16),

              // 3. YouTube-style Description Card
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFF182634),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFF223649)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Stats / Meta Chips
                    Wrap(
                      spacing: 20,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (match.isBroadcastMatch)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF59E0B).withOpacity(0.15),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: const Color(0xFFF59E0B), width: 1),
                            ),
                            child: const Text(
                              'Broadcast Match',
                              style: TextStyle(
                                color: Color(0xFFF59E0B),
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        if (match.views.isNotEmpty)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.visibility, size: 16, color: Colors.grey[400]),
                              const SizedBox(width: 6),
                              Text(
                                '${match.views} views',
                                style: TextStyle(
                                  color: Colors.grey[300],
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        if (match.date.isNotEmpty)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.calendar_today, size: 15, color: Colors.grey[400]),
                              const SizedBox(width: 6),
                              Text(
                                match.date,
                                style: TextStyle(
                                  color: Colors.grey[300],
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        if (match.durationFormatted.isNotEmpty)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.timer_outlined, size: 16, color: Color(0xFF0D7FF2)),
                              const SizedBox(width: 6),
                              Text(
                                match.durationFormatted,
                                style: const TextStyle(
                                  color: Color(0xFF0D7FF2),
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                  fontFamily: 'monospace',
                                ),
                              ),
                            ],
                          ),
                        if (match.day.isNotEmpty)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.sports_tennis, size: 16, color: Colors.grey[400]),
                              const SizedBox(width: 6),
                              Text(
                                match.session != null
                                    ? '${match.day} • Session ${match.session}'
                                    : match.day,
                                style: TextStyle(
                                  color: Colors.grey[300],
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    const Divider(color: Color(0xFF223649), height: 1),
                    const SizedBox(height: 14),

                    // Detailed Match Breakdown
                    Text(
                      'Tournament: ${tournament.name} (${tournament.year})\n'
                      'Location: ${tournament.location.isNotEmpty ? tournament.location : "International"}\n'
                      'Round: ${match.day}${match.session != null ? " • Session ${match.session}" : ""}'
                      '${match.time.isNotEmpty ? " • Scheduled Time: ${match.time}" : ""}',
                      style: TextStyle(
                        color: Colors.grey[300],
                        height: 1.6,
                        fontSize: 14,
                      ),
                    ),
                    if (match.youtubeId != null &&
                        match.youtubeId!.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Builder(
                        builder: (context) {
                          final youtubeId = match.youtubeId!;
                          final offset = match.offsetSeconds ?? 0;
                          final youtubeUri = buildYoutubeWatchUri(
                            youtubeId,
                            offset,
                          );
                          final displayUrl = offset > 0
                              ? 'https://youtu.be/$youtubeId?t=$offset'
                              : 'https://youtu.be/$youtubeId';
                          return Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 4,
                            runSpacing: 2,
                            children: [
                              Text(
                                'YouTube Video:',
                                style: TextStyle(
                                  color: Colors.grey[300],
                                  height: 1.6,
                                  fontSize: 14,
                                ),
                              ),
                              MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: Semantics(
                                  link: true,
                                  child: TvFocusable(
                                    key: const Key(
                                      'match_details_youtube_link',
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 4,
                                    ),
                                    borderRadius: BorderRadius.circular(6),
                                    normalBackgroundColor: Colors.transparent,
                                    normalBorderColor: Colors.transparent,
                                    focusedBackgroundColor: const Color(
                                      0xFF0D7FF2,
                                    ).withValues(alpha: 0.2),
                                    focusedBorderColor: const Color(0xFF38BDF8),
                                    onTap: () =>
                                        _openMatchYoutubeLink(youtubeUri),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Flexible(
                                          child: Text(
                                            displayUrl,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: Color(0xFF38BDF8),
                                              fontSize: 14,
                                              decoration:
                                                  TextDecoration.underline,
                                              decorationColor: Color(
                                                0xFF38BDF8,
                                              ),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 4),
                                        const Icon(
                                          Icons.open_in_new_rounded,
                                          size: 14,
                                          color: Color(0xFF38BDF8),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

void _openMatchYoutubeLink(Uri uri) {
  LogService.instance.log('[MATCH_DETAILS] Opening external YouTube URL: $uri');
  unawaited(
    launchUrl(uri, mode: LaunchMode.externalApplication)
        .then((launched) {
          if (!launched) {
            LogService.instance.log(
              '[MATCH_DETAILS] launchUrl returned false for $uri',
            );
          }
        })
        .catchError((Object e) {
          LogService.instance.log('[MATCH_DETAILS] Failed to launch $uri: $e');
        }),
  );
}

