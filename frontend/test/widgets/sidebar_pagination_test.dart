import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_app/data/database_service.dart';
import 'package:flutter_app/main.dart';
import 'package:flutter_app/services/proxy_discovery_service.dart';
import 'package:flutter_app/services/settings_service.dart';
import 'package:flutter_app/services/supabase_management_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakePaginatedDatabaseService implements DatabaseService {
  _FakePaginatedDatabaseService({
    required this.tournaments,
    this.searchRows = const [],
    this.throwOnceOnOffset,
    this.alwaysThrowOffsets = const {},
    this.blockOffset20,
  });

  List<Map<String, dynamic>> tournaments;
  final List<Map<String, dynamic>> searchRows;
  int? throwOnceOnOffset;
  Set<int> alwaysThrowOffsets;
  Completer<void>? blockOffset20;
  final List<int> requestedOffsets = [];

  @override
  Future<void> initialize() async {}

  @override
  Future<List<Map<String, dynamic>>> fetchTournaments({
    int limit = 20,
    int offset = 0,
  }) async {
    requestedOffsets.add(offset);
    final snapshot = tournaments;
    if (offset == 20 && blockOffset20 != null) {
      await blockOffset20!.future;
    }
    if (throwOnceOnOffset == offset) {
      throwOnceOnOffset = null;
      throw Exception('Simulated pagination failure at offset $offset');
    }
    if (alwaysThrowOffsets.contains(offset)) {
      throw Exception('Simulated pagination failure at offset $offset');
    }
    if (offset >= snapshot.length) return [];
    final end = (offset + limit < snapshot.length)
        ? offset + limit
        : snapshot.length;
    return snapshot.sublist(offset, end);
  }

  @override
  Future<List<Map<String, dynamic>>> fetchTournamentMatches(
    String tournamentName,
    int year,
  ) async => [];

  @override
  Future<List<Map<String, dynamic>>> searchMatches(
    String query, {
    int limit = 50,
  }) async => searchRows;

  @override
  Future<List<Map<String, dynamic>>> fetchTournamentSchedule() async => [];
}

Map<String, dynamic> _tournamentRow(String name, {int year = 2026}) => {
  'id': '${name}_$year',
  'name': name,
  'year': year,
  'match_count': 3,
  'last_upload': '2026-12-10T10:00:00Z',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Sidebar tournament pagination auto-fill', () {
    late DatabaseService origDb;

    setUp(() {
      origDb = DatabaseService.instance;
      filterController.customDataFetcher = null;
      filterController.reset();
      SupabaseManagementService.resetWebOAuthTestingHooks();
      ProxyDiscoveryService.instance.resetForTest();
      SettingsService.instance.customSettingsPath = null;
      SettingsService.instance.webStorageOverride = {};
    });

    tearDown(() {
      DatabaseService.instance = origDb;
      filterController.customDataFetcher = null;
      filterController.reset();
      SupabaseManagementService.resetWebOAuthTestingHooks();
      ProxyDiscoveryService.instance.resetForTest();
      SettingsService.instance.webStorageOverride = null;
      SettingsService.instance.customSettingsPath = null;
    });

    testWidgets(
      'Tall Web viewport auto-loads next page when Youth filtering leaves 10 Senior tournaments',
      (tester) async {
        SupabaseManagementService.isWebRuntime = () => true;
        tester.view.physicalSize = const Size(1280, 1440);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final rows = <Map<String, dynamic>>[
          for (var i = 0; i < 10; i++) _tournamentRow('WTT Contender $i'),
          for (var i = 0; i < 10; i++) _tournamentRow('WTT Youth Contender $i'),
          for (var i = 10; i < 20; i++) _tournamentRow('WTT Contender $i'),
          for (var i = 10; i < 20; i++)
            _tournamentRow('WTT Youth Contender $i'),
          for (var i = 20; i < 25; i++) _tournamentRow('WTT Contender $i'),
        ];
        final fakeDb = _FakePaginatedDatabaseService(tournaments: rows);
        DatabaseService.instance = fakeDb;

        await filterController.fetchData();
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: SizedBox(width: 320, child: Sidebar())),
          ),
        );
        await tester.pumpAndSettle();

        expect(fakeDb.requestedOffsets, containsAll(<int>[0, 20]));
        expect(
          filterController.availableTournaments.length,
          greaterThanOrEqualTo(20),
        );
      },
    );

    testWidgets(
      'Toggling a type filter auto-loads additional pages when visible tournaments underfill viewport',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final rows = <Map<String, dynamic>>[
          for (var i = 0; i < 19; i++) _tournamentRow('WTT Feeder $i'),
          _tournamentRow('WTT Champions 0'),
          _tournamentRow('WTT Champions 1'),
          _tournamentRow('WTT Champions 2'),
          for (var i = 19; i < 37; i++) _tournamentRow('WTT Feeder $i'),
        ];
        final fakeDb = _FakePaginatedDatabaseService(tournaments: rows);
        DatabaseService.instance = fakeDb;

        await filterController.fetchData();
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: SizedBox(width: 320, child: Sidebar())),
          ),
        );
        await tester.pumpAndSettle();

        expect(fakeDb.requestedOffsets, equals(<int>[0]));

        filterController.toggleType(TournamentType.champions);
        await tester.pumpAndSettle();

        expect(fakeDb.requestedOffsets, contains(20));
        expect(filterController.availableTournaments.length, 3);
      },
    );

    testWidgets(
      'Compact viewport with overflowing initial page waits for scroll before loading page 2',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final rows = <Map<String, dynamic>>[
          for (var i = 0; i < 40; i++) _tournamentRow('WTT Contender $i'),
        ];
        final fakeDb = _FakePaginatedDatabaseService(tournaments: rows);
        DatabaseService.instance = fakeDb;

        await filterController.fetchData();
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: SizedBox(width: 320, child: Sidebar())),
          ),
        );
        await tester.pumpAndSettle();

        expect(fakeDb.requestedOffsets, equals(<int>[0]));
        expect(find.text('WTT Contender 20'), findsNothing);

        await tester.drag(
          find.byType(SingleChildScrollView),
          const Offset(0, -1200),
        );
        await tester.pumpAndSettle();

        expect(fakeDb.requestedOffsets, contains(20));
        expect(find.text('WTT Contender 20'), findsOneWidget);
      },
    );

    testWidgets(
      'Auto-fill stops on fetch error without retry spin and recovers on refresh',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1440);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final rows = <Map<String, dynamic>>[
          for (var i = 0; i < 10; i++) _tournamentRow('WTT Contender $i'),
          for (var i = 0; i < 10; i++) _tournamentRow('WTT Youth Contender $i'),
          for (var i = 10; i < 30; i++) _tournamentRow('WTT Contender $i'),
        ];
        final fakeDb = _FakePaginatedDatabaseService(
          tournaments: rows,
          throwOnceOnOffset: 20,
        );
        DatabaseService.instance = fakeDb;

        await filterController.fetchData();
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: SizedBox(width: 320, child: Sidebar())),
          ),
        );
        await tester.pumpAndSettle();

        expect(fakeDb.requestedOffsets.where((o) => o == 20).length, 1);
        expect(filterController.lastLoadMoreFailed, isTrue);

        await filterController.fetchData();
        await tester.pumpAndSettle();

        expect(filterController.lastLoadMoreFailed, isFalse);
        expect(
          filterController.availableTournaments.length,
          greaterThanOrEqualTo(20),
        );
      },
    );

    testWidgets(
      'loadMoreTournaments uses raw fetched row offset after search merges extra tournaments',
      (tester) async {
        final rows = <Map<String, dynamic>>[
          for (var i = 0; i < 40; i++) _tournamentRow('WTT Contender $i'),
        ];
        final fakeDb = _FakePaginatedDatabaseService(
          tournaments: rows,
          searchRows: [
            {
              'id': 'm_extra_1',
              'tournament': 'WTT Smash Extra',
              'year': 2026,
              'team_a': 'Player A',
              'team_b': 'Player B',
              'upload_date': '2026-12-01T10:00:00Z',
              'youtube_id': 'yt_extra',
              'is_doubles': false,
              'day': 'Day 1',
            },
          ],
        );
        DatabaseService.instance = fakeDb;

        final controller = FilterController();
        addTearDown(controller.dispose);
        await controller.fetchData();
        expect(controller.allTournaments.length, 20);

        controller.setSearchQuery('Extra');
        await tester.pump(const Duration(milliseconds: 300));
        expect(controller.allTournaments.length, 21);

        controller.setSearchQuery('');
        await controller.loadMoreTournaments();

        expect(fakeDb.requestedOffsets, equals(<int>[0, 20]));
      },
    );

    testWidgets(
      'Scroll does not retry after fetch error or while search query is active',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final rows = <Map<String, dynamic>>[
          for (var i = 0; i < 40; i++) _tournamentRow('WTT Contender $i'),
        ];
        final fakeDb = _FakePaginatedDatabaseService(
          tournaments: rows,
          alwaysThrowOffsets: {20},
        );
        DatabaseService.instance = fakeDb;

        await filterController.fetchData();
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: SizedBox(width: 320, child: Sidebar())),
          ),
        );
        await tester.pumpAndSettle();

        await tester.drag(
          find.byType(SingleChildScrollView),
          const Offset(0, -1200),
        );
        await tester.pumpAndSettle();
        expect(filterController.lastLoadMoreFailed, isTrue);
        expect(fakeDb.requestedOffsets.where((o) => o == 20).length, 1);

        // Additional scrolls after failure must not retry in a loop.
        await tester.drag(
          find.byType(SingleChildScrollView),
          const Offset(0, -400),
        );
        await tester.pumpAndSettle();
        expect(fakeDb.requestedOffsets.where((o) => o == 20).length, 1);

        // Reset failure state, then verify scrolling during active search does not paginate.
        fakeDb.alwaysThrowOffsets = {};
        fakeDb.requestedOffsets.clear();
        await filterController.fetchData();
        filterController.setSearchQuery('Contender');
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        await tester.drag(
          find.byType(SingleChildScrollView),
          const Offset(0, -1200),
        );
        await tester.pumpAndSettle();
        expect(fakeDb.requestedOffsets, equals(<int>[0]));
      },
    );

    testWidgets(
      'In-flight loadMoreTournaments result is discarded when fetchData refreshes',
      (tester) async {
        final initialRows = <Map<String, dynamic>>[
          for (var i = 0; i < 40; i++) _tournamentRow('Old Tournament $i'),
        ];
        final freshRows = <Map<String, dynamic>>[
          for (var i = 0; i < 5; i++) _tournamentRow('Fresh Tournament $i'),
        ];
        final gate = Completer<void>();
        final fakeDb = _FakePaginatedDatabaseService(
          tournaments: initialRows,
          blockOffset20: gate,
        );
        DatabaseService.instance = fakeDb;

        await filterController.fetchData();
        expect(filterController.allTournaments.length, 20);

        final staleLoadMore = filterController.loadMoreTournaments();
        expect(filterController.isLoadingMoreTournaments, isTrue);

        fakeDb.tournaments = freshRows;
        await filterController.fetchData();
        expect(filterController.allTournaments.length, 5);
        expect(filterController.isLoadingMoreTournaments, isFalse);

        gate.complete();
        await staleLoadMore;

        expect(filterController.allTournaments.length, 5);
        expect(
          filterController.allTournaments.every(
            (t) => t.name.startsWith('Fresh Tournament'),
          ),
          isTrue,
        );
        expect(filterController.isLoadingMoreTournaments, isFalse);
        expect(filterController.hasMoreTournaments, isFalse);
      },
    );

    testWidgets(
      'Failed fetchData sets lastLoadMoreFailed and does not cascade into loadMoreTournaments',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1440);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final rows = <Map<String, dynamic>>[
          for (var i = 0; i < 40; i++) _tournamentRow('WTT Contender $i'),
        ];
        final fakeDb = _FakePaginatedDatabaseService(tournaments: rows);
        DatabaseService.instance = fakeDb;

        await filterController.fetchData();
        expect(filterController.hasMoreTournaments, isTrue);

        fakeDb.alwaysThrowOffsets = {0};
        fakeDb.requestedOffsets.clear();
        await filterController.fetchData();

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: SizedBox(width: 320, child: Sidebar())),
          ),
        );
        await tester.pumpAndSettle();

        expect(filterController.lastLoadMoreFailed, isTrue);
        expect(fakeDb.requestedOffsets, isNot(contains(20)));
      },
    );
  });
}
