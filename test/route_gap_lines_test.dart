import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:sarvam/services/hr_api_service.dart';
import 'package:sarvam/view/ADMIN/HR/route_details.dart';
import 'package:sarvam/view/ADMIN/HR/route_lines.dart';

DateTime at(int minute) => DateTime.utc(2026, 12, 5, 4, minute);

Map<String, Object> gapJson(int from, int to) => {
  'from': {'latitude': 11.0 + from / 1000, 'longitude': 77.0, 'capturedAt': at(from).toIso8601String()},
  'to': {'latitude': 11.0 + to / 1000, 'longitude': 77.0, 'capturedAt': at(to).toIso8601String()},
  'meters': 4200,
};

RouteStop stop(int minute) => RouteStop(
  label: '$minute',
  time: '',
  title: 'Location Update',
  address: '',
  status: VisitStatus.visited,
  position: LatLng(11.0 + minute / 1000, 77.0),
  timestamp: at(minute),
);

void main() {
  List<List<int>> split(List<int> minutes, List<Map<String, Object>> gaps) =>
      splitRouteAtGaps<int>(minutes, at, parseRouteGaps(gaps));

  group('untracked gaps', () {
    test('are read from the server in time order, skipping broken ones', () {
      final gaps = parseRouteGaps([gapJson(30, 40), {'from': null}, 'x', gapJson(5, 20)]);
      expect(gaps.map((g) => g.fromAt.minute), [5, 30]);
      expect(gaps.first.meters, 4200);
      expect(parseRouteGaps(null), isEmpty);
    });

    test('break the route', () {
      expect(split([1, 2, 3, 20, 21], [gapJson(3, 20)]), [
        [1, 2, 3],
        [20, 21],
      ]);
    });

    test('hide points captured inside them', () {
      expect(split([1, 3, 9, 20, 21], [gapJson(3, 20)]), [
        [1, 3],
        [20, 21],
      ]);
    });

    test('several gaps, and one before any point', () {
      expect(split([1, 5, 10, 15, 30], [gapJson(1, 5), gapJson(10, 15)]), [
        [1],
        [5, 10],
        [15, 30],
      ]);
      expect(split([30, 31], [gapJson(1, 5)]), [
        [30, 31],
      ]);
    });

    test('a route without gaps stays whole', () {
      expect(split([1, 2, 3], []), [
        [1, 2, 3],
      ]);
      expect(split([], [gapJson(1, 5)]), isEmpty);
    });

    test('are drawn dashed, and never as part of the route line', () {
      final gaps = parseRouteGaps([gapJson(3, 20)]);
      final runs = rawRouteRuns([stop(1), stop(3), stop(20), stop(21)], gaps);
      final lines = routePolylines(runs, gaps, casingWidth: 8, width: 5, color: Colors.blue);
      final untracked = lines.singleWhere((l) => l.polylineId.value == 'untracked_0');
      expect(untracked.patterns, isNotEmpty);
      final solid = lines.where((l) => l.polylineId.value.startsWith('visited'));
      expect(solid, hasLength(4)); // two runs, each with its casing
      for (final line in solid) {
        final crosses = line.points.contains(stop(3).position) && line.points.contains(stop(20).position);
        expect(crosses, isFalse);
      }
    });
  });

  group('untracked figures', () {
    test('are worded like the web', () {
      expect(
        untrackedSummary(123.46, 5),
        'Untracked: 123.5 km straight line (5 stretches), not included in Distance Travelled.',
      );
      expect(untrackedSummary(4, 1), contains('4.0 km straight line (1 stretch),'));
      expect(untrackedSummary(4, 0), contains('4.0 km straight line, not included'));
    });

    testWidgets('are shown in the note and the map legend', (tester) async {
      await tester.pumpWidget(
        ScreenUtilInit(
          designSize: const Size(390, 844),
          builder: (_, __) => const MaterialApp(
            home: Scaffold(
              body: Column(
                children: [UntrackedNote(km: 12.3, stretches: 2), UntrackedLegend()],
              ),
            ),
          ),
        ),
      );
      expect(find.textContaining('12.3 km straight line (2 stretches)'), findsOneWidget);
      expect(find.text('Untracked'), findsOneWidget);
    });
  });

  group('server snapped route', () {
    final a = {'latitude': 11.0, 'longitude': 77.0};
    final b = {'latitude': 11.1, 'longitude': 77.1};

    test('keeps one line per tracked run', () {
      final runs = HrApiService.snappedRuns({
        'snappedSegments': [
          [a, b],
          [b],
          [b, a],
        ],
        'snappedPath': [a, b, b, b, a],
      });
      expect(runs, hasLength(2));
    });

    test('reads the single path of an older server', () {
      expect(HrApiService.snappedRuns({'snappedPath': [a, b]}), hasLength(1));
      expect(HrApiService.snappedRuns({'snappedPath': null}), isEmpty);
      expect(HrApiService.snappedRuns('x'), isEmpty);
    });
  });
}
