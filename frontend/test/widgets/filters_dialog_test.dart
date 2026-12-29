import 'package:flutter/material.dart';
import 'package:flutter_app/data/database_service.dart';
import 'package:flutter_app/data/local_database.dart';
import 'package:flutter_app/main.dart';
import 'package:flutter_app/services/settings_service.dart';
import 'package:flutter_app/services/supabase_management_service.dart';
import 'package:flutter_app/widgets/filters_dialog.dart';
import 'package:flutter_app/widgets/tv_focusable.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final sampleTournaments = [
    const Tournament(
      id: 't_2024',
      name: 'WTT Contender Legacy 2024',
      year: 2024,
      type: TournamentType.contender,
      location: 'Doha',
    ),
    const Tournament(
      id: 't_2027',
      name: 'WTT Champions Future 2027',
      year: 2027,
      type: TournamentType.champions,
      location: 'Tokyo',
    ),
  ];

  final sampleMatches = [
    const Match(
      id: 'm_singles',
      title: 'Player A vs Player B',
      tournamentId: 't_2027',
      date: '2027-01-10',
      time: '19:00',
      imageUrl: '',
      tag: 'Singles',
      day: 'Day 1',
    ),
    const Match(
      id: 'm_doubles',
      title: 'Pair A vs Pair B',
      tournamentId: 't_2027',
      date: '2027-01-10',
      time: '20:00',
      imageUrl: '',
      tag: 'Doubles',
      day: 'Day 1',
    ),
  ];

  setUp(() {
    SettingsService.instance.customSettingsPath = null;
    SettingsService.instance.webStorageOverride = {};
    DatabaseService.instance = LocalDatabaseService(initialData: const []);
    SupabaseManagementService.isWebRuntime = () => false;
    filterController.reset();
    filterController.setDebugData(sampleTournaments, sampleMatches);
  });

  tearDown(() {
    filterController.reset();
    SupabaseManagementService.resetWebOAuthTestingHooks();
    SettingsService.instance.webStorageOverride = null;
    SettingsService.instance.customSettingsPath = null;
  });

  test('availableTournaments includes all years with no year filter', () {
    final ids = filterController.availableTournaments.map((t) => t.id).toList();
    expect(ids, containsAll(['t_2024', 't_2027']));
  });

  test('buildFilterSummary formats match and tournament type summaries', () {
    expect(buildFilterSummary(filterController), 'Singles • All senior');

    filterController.toggleShowDoubles();
    expect(
      buildFilterSummary(filterController),
      'Singles & Doubles • All senior',
    );

    filterController.toggleType(TournamentType.champions);
    expect(
      buildFilterSummary(filterController),
      'Singles & Doubles • Champions',
    );

    filterController.toggleType(TournamentType.smash);
    expect(buildFilterSummary(filterController), 'Singles & Doubles • 2 types');

    filterController.toggleShowSingles();
    expect(buildFilterSummary(filterController), 'Doubles • 2 types');

    filterController.toggleShowDoubles();
    expect(buildFilterSummary(filterController), 'No matches • 2 types');
  });

  testWidgets(
    'Sidebar replaces inline chips and Year filters with one Filters button opening vertical TV dialog',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Sidebar())),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.byType(FilterChip), findsNothing);
      expect(find.text('2026'), findsNothing);
      expect(find.text('2025'), findsNothing);

      final filtersBtn = find.byKey(const Key('sidebar_filters_button'));
      expect(filtersBtn, findsOneWidget);
      expect(find.text('Singles • All senior'), findsOneWidget);

      await tester.tap(filtersBtn);
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TvFocusable),
        ),
        findsNWidgets(9), // Singles, Doubles, 5 TournamentTypes, Reset, Done
      );
      expect(find.byKey(const Key('filter_row_singles')), findsOneWidget);
      expect(find.byKey(const Key('filter_row_doubles')), findsOneWidget);
      for (final type in TournamentType.values) {
        expect(find.byKey(Key('filter_row_type_${type.name}')), findsOneWidget);
      }
      expect(find.text('Year'), findsNothing);

      // Verify TV 540dp viewport keeps Done button visible without overflow
      tester.view.physicalSize = const Size(960, 540);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const Key('filters_dialog_done_button')),
        findsOneWidget,
      );
      expect(
        tester
            .getRect(find.byKey(const Key('filters_dialog_done_button')))
            .bottom,
        lessThanOrEqualTo(540),
      );
    },
  );

  testWidgets(
    'Filters dialog toggles types, resets filters without clearing search or selected match, and closes on Done',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      filterController.setSearchQuery('Champions');
      filterController.selectMatch(sampleMatches.first);
      filterController.selectTournament('');
      isFullscreenNotifier.value = false;

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Sidebar())),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('sidebar_filters_button')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('filter_row_singles')));
      await tester.pump();
      expect(
        find.text('Select Singles or Doubles to see matches'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('filter_row_singles')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('filter_row_doubles')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('filter_row_type_champions')));
      await tester.pump();

      expect(filterController.showDoubles, isTrue);
      expect(filterController.selectedTypes, {TournamentType.champions});
      expect(filterController.hasCustomFilters, isTrue);

      await tester.tap(find.byKey(const Key('filters_dialog_reset_button')));
      await tester.pump();

      expect(filterController.showSingles, isTrue);
      expect(filterController.showDoubles, isFalse);
      expect(filterController.selectedTypes, isEmpty);
      expect(filterController.hasCustomFilters, isFalse);
      expect(filterController.searchQuery, 'Champions');
      expect(filterController.hasUserSelectedMatch, isTrue);
      expect(filterController.selectedMatch.id, 'm_singles');

      await tester.tap(find.byKey(const Key('filters_dialog_done_button')));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
    },
  );

  testWidgets(
    'FiltersDialog attaches ScrollController to Scrollbar on Linux desktop without throwing',
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Sidebar())),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('sidebar_filters_button')));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final dialogScrollbar = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byWidgetPredicate(
          (w) => w is Scrollbar && w.thumbVisibility == true,
        ),
      );
      expect(dialogScrollbar, findsOneWidget);
      final scrollbarWidget = tester.widget<Scrollbar>(dialogScrollbar);
      expect(scrollbarWidget.controller, isNotNull);
      expect(scrollbarWidget.controller!.hasClients, isTrue);

      await tester.tap(find.byKey(const Key('filter_row_doubles')));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(filterController.showDoubles, isTrue);
    },
  );

  testWidgets(
    'FiltersDialog does not auto-focus Singles on landscape phone (915x412)',
    (tester) async {
      tester.view.physicalSize = const Size(915, 412);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Sidebar())),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('sidebar_filters_button')));
      await tester.pumpAndSettle();

      final singlesElement = tester.element(
        find.byKey(const Key('filter_row_singles')),
      );
      final primaryFocusContext = FocusManager.instance.primaryFocus?.context;
      final isFocusInsideSingles =
          primaryFocusContext != null &&
          (primaryFocusContext == singlesElement ||
              find
                  .descendant(
                    of: find.byKey(const Key('filter_row_singles')),
                    matching: find.byElementPredicate(
                      (e) => e == primaryFocusContext,
                    ),
                  )
                  .evaluate()
                  .isNotEmpty);
      expect(isFocusInsideSingles, isFalse);
    },
  );
}
