import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:sarvam/services/hr_api_service.dart';

import 'route_details.dart';

/// A stretch with no usable GPS fixes. Travelled KM leaves it out, so the map
/// must not draw it as travelled either: no route line, no road routing.
class RouteGap {
  const RouteGap({
    required this.from,
    required this.to,
    required this.fromAt,
    required this.toAt,
    required this.meters,
  });

  final LatLng from;
  final LatLng to;
  final DateTime fromAt;
  final DateTime toAt;
  final double meters;
}

/// The gaps the server sends with a day (`routeGaps`), in time order. Entries
/// that cannot be read are skipped; an older server sends none.
List<RouteGap> parseRouteGaps(Object? json) {
  if (json is! List) return const [];
  ({LatLng position, DateTime at})? end(Object? value) {
    if (value is! Map) return null;
    final lat = value['latitude'];
    final lng = value['longitude'];
    final at = DateTime.tryParse(value['capturedAt']?.toString() ?? '');
    if (lat is! num || lng is! num || at == null) return null;
    return (position: LatLng(lat.toDouble(), lng.toDouble()), at: at);
  }

  final gaps = <RouteGap>[];
  for (final item in json.whereType<Map>()) {
    final from = end(item['from']);
    final to = end(item['to']);
    if (from == null || to == null) continue;
    final meters = item['meters'];
    gaps.add(
      RouteGap(
        from: from.position,
        to: to.position,
        fromAt: from.at,
        toAt: to.at,
        meters: meters is num ? meters.toDouble() : 0,
      ),
    );
  }
  return gaps..sort((a, b) => a.fromAt.compareTo(b.fromAt));
}

/// Splits a chronological route into the runs that were tracked. Points
/// captured inside a gap are left out. Same rule as the web map
/// (`splitRouteAtGaps`).
List<List<T>> splitRouteAtGaps<T>(
  List<T> points,
  DateTime? Function(T point) timeOf,
  List<RouteGap> gaps,
) {
  final runs = <List<T>>[];
  var run = <T>[];
  var next = 0; // the first gap not yet passed
  for (final point in points) {
    final time = timeOf(point);
    if (time != null) {
      if (next < gaps.length &&
          time.isAfter(gaps[next].fromAt) &&
          time.isBefore(gaps[next].toAt)) {
        continue;
      }
      while (next < gaps.length && !time.isBefore(gaps[next].toAt)) {
        final previous = run.isEmpty ? null : timeOf(run.last);
        if (previous != null && !previous.isAfter(gaps[next].fromAt)) {
          runs.add(run);
          run = <T>[];
        }
        next++;
      }
    }
    run.add(point);
  }
  if (run.isNotEmpty) runs.add(run);
  return runs;
}

/// The day's route as recorded by the phone, broken at the gaps.
List<List<LatLng>> rawRouteRuns(List<RouteStop> stops, List<RouteGap> gaps) =>
    splitRouteAtGaps(
      orderedVisitedRouteStops(stops),
      (stop) => stop.timestamp,
      gaps,
    ).map((run) => run.map((stop) => stop.position).toList()).toList();

List<LatLng> _latLngs(List<Map<String, double>> points) => [
  for (final p in points) LatLng(p['latitude']!, p['longitude']!),
];

/// The road-following version of the route, one line per tracked run: the
/// server's snapped path (what the web draws), otherwise each run routed on its
/// own. A run that cannot be routed keeps the recorded points. Null when
/// nothing better than the recorded points is available. `routedHere` is true
/// when the app did the routing itself.
Future<({List<List<LatLng>> runs, bool routedHere})?> loadRoadRuns({
  required List<RouteStop> stops,
  required List<RouteGap> gaps,
  String? employeeId,
  DateTime? date,
}) async {
  if (employeeId != null && date != null) {
    final snapped = await HrApiService.snappedRoute(
      employeeId: employeeId,
      date: date,
    );
    if (snapped.isNotEmpty) {
      return (runs: snapped.map(_latLngs).toList(), routedHere: false);
    }
  }
  var improved = false;
  final runs = <List<LatLng>>[];
  for (final run in rawRouteRuns(stops, gaps)) {
    var road = const <Map<String, double>>[];
    if (run.length >= 2) {
      try {
        road = await HrApiService.roadRoute([
          for (final p in run) {'latitude': p.latitude, 'longitude': p.longitude},
        ]);
      } catch (_) {
        // Keep the recorded points of this run.
      }
    }
    if (road.length >= 2) improved = true;
    runs.add(road.length >= 2 ? _latLngs(road) : run);
  }
  return improved ? (runs: runs, routedHere: true) : null;
}

/// A blue line over a white casing for every tracked run, and a dashed grey
/// line across every gap.
Set<Polyline> routePolylines(
  List<List<LatLng>> runs,
  List<RouteGap> gaps, {
  required int casingWidth,
  required int width,
  required Color color,
}) {
  Polyline line(String id, List<LatLng> points, Color color, int width, int z) =>
      Polyline(
        polylineId: PolylineId(id),
        points: points,
        color: color,
        width: width,
        geodesic: false,
        startCap: Cap.roundCap,
        endCap: Cap.roundCap,
        jointType: JointType.round,
        zIndex: z,
      );

  return {
    for (var i = 0; i < runs.length; i++)
      if (runs[i].length > 1) ...[
        line('visited_casing_$i', runs[i], Colors.white, casingWidth, 1),
        line('visited_$i', runs[i], color, width, 2),
      ],
    for (var i = 0; i < gaps.length; i++)
      Polyline(
        polylineId: PolylineId('untracked_$i'),
        points: [gaps[i].from, gaps[i].to],
        color: untrackedLineColor,
        width: 3,
        patterns: [PatternItem.dash(18), PatternItem.gap(12)],
        zIndex: 1,
      ),
  };
}

/// Colour of the dashed line across a gap.
const Color untrackedLineColor = Color(0xFF94A3B8);

/// Colour of the untracked figures beside Distance Travelled.
const Color untrackedTextColor = Color(0xFFB45309);

String untrackedKmText(double km) => '${km.toStringAsFixed(1)} km';

/// The same wording as the web: the straight line across the stretches with no
/// location, which is never part of Distance Travelled.
String untrackedSummary(double km, int stretches) {
  final count = stretches > 0
      ? ' ($stretches ${stretches == 1 ? 'stretch' : 'stretches'})'
      : '';
  return 'Untracked: ${untrackedKmText(km)} straight line$count, '
      'not included in Distance Travelled.';
}

/// Says how far the untracked stretches are.
class UntrackedNote extends StatelessWidget {
  const UntrackedNote({super.key, required this.km, this.stretches = 0});

  final double km;
  final int stretches;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 8.h),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF3C7),
        borderRadius: BorderRadius.circular(10.r),
        border: Border.all(color: const Color(0xFFFCD34D)),
      ),
      child: Text(
        untrackedSummary(km, stretches),
        style: GoogleFonts.inter(
          fontSize: 10.5.sp,
          fontWeight: FontWeight.w600,
          color: untrackedTextColor,
        ),
      ),
    );
  }
}

/// The dashed line's entry in a map legend.
class UntrackedLegend extends StatelessWidget {
  const UntrackedLegend({super.key});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < 3; i++)
          Container(
            width: 5.w,
            height: 3.h,
            margin: EdgeInsets.only(right: i < 2 ? 3.w : 0),
            color: untrackedLineColor,
          ),
        SizedBox(width: 8.w),
        Text(
          'Untracked',
          style: GoogleFonts.inter(
            fontSize: 10.5.sp,
            color: const Color(0xFF0F172A),
          ),
        ),
      ],
    );
  }
}

/// Web-parity status colours for the live employee location dot.
const Map<String, Color> trackingStatusColors = {
  'ACTIVE': Color(0xFF0CA30C),
  'IDLE': Color(0xFF7C5CD6),
  'CLIENT_VISIT': Color(0xFF2A78D6),
  'EN_ROUTE': Color(0xFFFAB219),
  'OFFLINE': Color(0xFF898781),
};

const Map<String, String> trackingStatusLabels = {
  'ACTIVE': 'Active',
  'IDLE': 'Idle',
  'CLIENT_VISIT': 'On Visit',
  'EN_ROUTE': 'Moving',
  'OFFLINE': 'Offline',
};

Color trackingStatusColor(String status) =>
    trackingStatusColors[status] ?? const Color(0xFF898781);

String trackingStatusLabel(String status) =>
    trackingStatusLabels[status] ?? 'Offline';

/// Web-parity waypoint colours (`WAYPOINT_COLOR` in LiveTrackingMap.tsx).
const Map<String, Color> eventWaypointColors = {
  'PUNCH_IN': Color(0xFF0CA30C),
  'PUNCH_OUT': Color(0xFFD6362A),
  'COLLECTION': Color(0xFFF97316),
  'CENTER_CREATED': Color(0xFF8B5CF6),
  'MEMBER_ENROLLED': Color(0xFF14B8A6),
  'CLIENT_VISIT': Color(0xFF2A78D6),
};

Color eventColorForStop(RouteStop stop) {
  final type = stop.activityType;
  if (type != null && eventWaypointColors.containsKey(type)) {
    return eventWaypointColors[type]!;
  }
  final lower = stop.title.toLowerCase();
  if (lower.contains('collection')) return eventWaypointColors['COLLECTION']!;
  if (lower.contains('center') || lower.contains('centre')) {
    return eventWaypointColors['CENTER_CREATED']!;
  }
  if (lower.contains('enroll') || lower.contains('member')) {
    return eventWaypointColors['MEMBER_ENROLLED']!;
  }
  if (lower.contains('visit')) return eventWaypointColors['CLIENT_VISIT']!;
  return milestonePinColor;
}

/// Live employee location dot matching the web's `liveDotIconUrl`: a solid
/// status-coloured dot with a white ring, plus a translucent outer halo when
/// the employee is on shift (not OFFLINE).
Future<BitmapDescriptor> liveLocationDotIcon({
  required Color color,
  required bool isLive,
}) async {
  const double size = 80;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, size, size));
  const center = Offset(size / 2, size / 2);

  if (isLive) {
    canvas.drawCircle(
      center,
      36,
      Paint()..color = color.withOpacity(0.22),
    );
    canvas.drawCircle(
      center,
      27,
      Paint()..color = color.withOpacity(0.35),
    );
  }
  canvas.drawCircle(
    center.translate(0, 2),
    19,
    Paint()
      ..color = Colors.black.withOpacity(0.24)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
  );
  canvas.drawCircle(center, 19, Paint()..color = Colors.white);
  canvas.drawCircle(center, 14, Paint()..color = color);

  final image = await recorder.endRecording().toImage(
    size.toInt(),
    size.toInt(),
  );
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return BitmapDescriptor.fromBytes(data!.buffer.asUint8List());
}

/// Teardrop map pin matching the web's `pinIconUrl(color)` for business events
/// (Punch-In, Punch-Out, Collection, Center Created, Member Enrolled, Visit).
Future<BitmapDescriptor> eventTeardropPinIcon(Color color) async {
  const double width = 64;
  const double height = 84;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, width, height));

  const cx = width / 2;
  const cy = 28.0;
  const r = 24.0;

  final path = Path()
    ..moveTo(cx, height - 4)
    ..cubicTo(cx - 8, height - 20, cx - r, cy + 16, cx - r, cy)
    ..arcToPoint(
      const Offset(cx + r, cy),
      radius: const Radius.circular(r),
      clockwise: true,
    )
    ..cubicTo(cx + r, cy + 16, cx + 8, height - 20, cx, height - 4)
    ..close();

  canvas.drawPath(
    path.shift(const Offset(0, 2)),
    Paint()
      ..color = Colors.black.withOpacity(0.26)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
  );
  canvas.drawPath(path, Paint()..color = color);
  canvas.drawCircle(const Offset(cx, cy), 9.5, Paint()..color = Colors.white);

  final image = await recorder.endRecording().toImage(
    width.toInt(),
    height.toInt(),
  );
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return BitmapDescriptor.fromBytes(data!.buffer.asUint8List());
}

Marker buildLiveLocationMarker({
  required LatLng position,
  required BitmapDescriptor icon,
  required String status,
  String? employeeName,
  int? batteryPercent,
}) {
  final statusLabel = trackingStatusLabel(status);
  final title = (employeeName != null && employeeName.trim().isNotEmpty)
      ? '${employeeName.trim()} · $statusLabel'
      : 'Live Location · $statusLabel';
  final coords =
      '${position.latitude.toStringAsFixed(6)}, ${position.longitude.toStringAsFixed(6)}';
  final snippet = batteryPercent != null
      ? 'Battery: $batteryPercent% · $coords'
      : coords;
  return Marker(
    markerId: const MarkerId('live_location'),
    position: position,
    icon: icon,
    anchor: const Offset(0.5, 0.5),
    zIndex: 4,
    infoWindow: InfoWindow(title: title, snippet: snippet),
  );
}
