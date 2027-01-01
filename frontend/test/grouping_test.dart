import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_app/main.dart';

void main() {
  final mockTournaments = [
    const Tournament(
      id: 't1',
      name: 'WTT Champions Test',
      year: 2026,
      type: TournamentType.champions,
      location: 'Test Location',
    ),
  ];

  final mockMatches = [
    Match(
      id: 'm1',
      title: 'Match 1',
      tournamentId: 't1',
      date: '2026-01-15',
      time: '20:00',
      imageUrl: '',
      tag: 'Singles',
      day: 'Day 1',
      session: 1,
      effectiveTimestamp: DateTime.parse('2026-01-18T10:00:00Z'), // Latest timestamp (Day 1 streamed last)
    ),
    Match(
      id: 'm2',
      title: 'Match 2',
      tournamentId: 't1',
      date: '2026-01-15',
      time: '21:00',
      imageUrl: '',
      tag: 'Singles',
      day: 'Q Day 1',
      session: 2,
      effectiveTimestamp: DateTime.parse('2026-01-14T11:00:00Z'), // Second Oldest
    ),
    Match(
      id: 'm3',
      title: 'Match 3',
      tournamentId: 't1',
      date: '2026-01-15',
      time: '22:00',
      imageUrl: '',
      tag: 'Singles',
      day: 'Q Day 1',
      session: 3,
      effectiveTimestamp: DateTime.parse('2026-01-14T11:00:00Z'), // Ties with m2, but has higher session
    ),
    Match(
      id: 'm4',
      title: 'Match 4',
      tournamentId: 't1',
      date: '2026-01-16',
      time: '18:00',
      imageUrl: '',
      tag: 'Singles',
      day: 'Q Day 2',
      session: 1,
      effectiveTimestamp: DateTime.parse('2026-01-12T10:00:00Z'), // Oldest (Streamed before everything)
    ),
    Match(
      id: 'm5',
      title: 'Match 5',
      tournamentId: 't1',
      date: '2026-01-16',
      time: '19:00',
      imageUrl: '',
      tag: 'Singles',
      day: 'Day 4 Finals',
      session: 1,
      effectiveTimestamp: DateTime.parse('2026-01-16T10:00:00Z'), // Middle
    ),
  ];

  setUp(() {
    filterController.setDebugData(mockTournaments, mockMatches);
  });

  testWidgets('Groups matches by effective timestamp and session, sorting properly', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(const WttApp());
    await tester.pump();

    // Select tournament
    final tournamentFinder = find.text('WTT Champions Test').first;
    expect(tournamentFinder, findsOneWidget);
    await tester.tap(tournamentFinder);
    await tester.pump();

    // Verify all group headers are present
    expect(find.text('Day 1 - Round 1'), findsOneWidget);
    expect(find.text('Day 4 Finals - Round 1'), findsOneWidget);
    expect(find.text('Q Day 1 - Round 3'), findsOneWidget);
    expect(find.text('Q Day 1 - Round 2'), findsOneWidget);
    expect(find.text('Q Day 2 - Round 1'), findsOneWidget);

    // Verify ordering by their vertical positions. Descending by effectiveTimestamp
    // 1. Day 1 (2026-01-18)
    // 2. Day 4 Finals (2026-01-16)
    // 3. Q Day 1 - Round 3 (2026-01-14) (Tie, but higher session)
    // 4. Q Day 1 - Round 2 (2026-01-14)
    // 5. Q Day 2 (2026-01-12)
    final dyDay1 = tester.getTopLeft(find.text('Day 1 - Round 1')).dy;
    final dyDay4 = tester.getTopLeft(find.text('Day 4 Finals - Round 1')).dy;
    final dyQDay1R3 = tester.getTopLeft(find.text('Q Day 1 - Round 3')).dy;
    final dyQDay1R2 = tester.getTopLeft(find.text('Q Day 1 - Round 2')).dy;
    final dyQDay2 = tester.getTopLeft(find.text('Q Day 2 - Round 1')).dy;

    expect(dyDay1 < dyDay4, isTrue, reason: 'Day 1 should be before Day 4 Finals');
    expect(dyDay4 < dyQDay1R3, isTrue, reason: 'Day 4 Finals should be before Q Day 1 - Round 3');
    expect(dyQDay1R3 < dyQDay1R2, isTrue, reason: 'Q Day 1 - Round 3 should be before Q Day 1 - Round 2');
    expect(dyQDay1R2 < dyQDay2, isTrue, reason: 'Q Day 1 - Round 2 should be before Q Day 2');
  });


  testWidgets('Groups matches by canonical stage and stageOrder, positioning Final at top and rendering Broadcast Match chip', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final stageMatches = [
      Match(
        id: 'stage_f',
        title: 'Final Match',
        tournamentId: 't1',
        date: '2026-08-16',
        time: '18:00',
        imageUrl: '',
        tag: 'Singles',
        day: 'Day 7',
        stage: 'Final',
        stageOrder: 8,
        effectiveTimestamp: DateTime.parse('2026-08-16T18:00:00Z'),
      ),
      Match(
        id: 'stage_sf',
        title: 'Semifinal Match',
        tournamentId: 't1',
        date: '2026-08-15',
        time: '18:00',
        imageUrl: '',
        tag: 'Singles',
        day: 'Day 6',
        stage: 'Semi-Final',
        stageOrder: 7,
        effectiveTimestamp: DateTime.parse('2026-08-15T18:00:00Z'),
      ),
      Match(
        id: 'stage_qf',
        title: 'Quarterfinal Match',
        tournamentId: 't1',
        date: '2026-08-14',
        time: '18:00',
        imageUrl: '',
        tag: 'Singles',
        day: 'Day 5',
        stage: 'Quarter-Final',
        stageOrder: 6,
        effectiveTimestamp: DateTime.parse('2026-08-14T18:00:00Z'),
      ),
      Match(
        id: 'stage_r32',
        title: 'Broadcast Unmatched Match',
        tournamentId: 't1',
        date: '2026-08-13',
        time: '18:00',
        imageUrl: '',
        tag: 'Singles',
        day: 'Day 4',
        stage: 'Round of 32',
        stageOrder: 4,
        isBroadcastMatch: true,
        effectiveTimestamp: DateTime.parse('2026-08-13T18:00:00Z'),
      ),
    ];

    filterController.setDebugData(mockTournaments, stageMatches);

    await tester.pumpWidget(const WttApp());
    await tester.pump();

    // Select tournament
    final tournamentFinder = find.text('WTT Champions Test').first;
    expect(tournamentFinder, findsOneWidget);
    await tester.tap(tournamentFinder);
    await tester.pump();

    // Verify all stage group headers are displayed
    expect(find.text('Final'), findsOneWidget);
    expect(find.text('Semi-Final'), findsOneWidget);
    expect(find.text('Quarter-Final'), findsOneWidget);
    expect(find.text('Round of 32'), findsOneWidget);

    // Verify ordering by vertical positions (stage_order descending: 8 -> 7 -> 6 -> 4)
    final dyFinal = tester.getTopLeft(find.text('Final')).dy;
    final dySemi = tester.getTopLeft(find.text('Semi-Final')).dy;
    final dyQuarter = tester.getTopLeft(find.text('Quarter-Final')).dy;
    final dyR32 = tester.getTopLeft(find.text('Round of 32')).dy;

    expect(dyFinal < dySemi, isTrue, reason: 'Final (order 8) must appear above Semi-Final (order 7)');
    expect(dySemi < dyQuarter, isTrue, reason: 'Semi-Final (order 7) must appear above Quarter-Final (order 6)');
    expect(dyQuarter < dyR32, isTrue, reason: 'Quarter-Final (order 6) must appear above Round of 32 (order 4)');

    // Expand Round of 32 and verify the inferred match is listed, then render MatchDetails without auto-fullscreen
    await tester.tap(find.text('Round of 32'));
    await tester.pump();
    expect(find.text('Broadcast Unmatched Match'), findsOneWidget);

    addTearDown(() => isFullscreenNotifier.value = false);
    filterController.selectMatch(stageMatches.last, autoFullscreen: false);
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: MatchDetails())));
    await tester.pump();
    expect(find.text('Broadcast Match'), findsOneWidget);
  });
}
