import 'package:sarvam/theme/app_colors.dart';
// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import 'route_details.dart';
import 'route_lines.dart';

/// FullRouteMap — a full-screen, edge-to-edge map view of a day's route with
/// punch-in/punch-out markers and a route polyline. Auto-tracking points are
/// used exclusively to draw the route and never rendered as map markers.
/// Reached from RouteDetails' "View Full Route on Map" button.
class FullRouteMap extends StatefulWidget {
  const FullRouteMap({
    super.key,
    required this.dateLabel,
    required this.inProgress,
    required this.distanceKm,
    required this.totalDuration,
    required this.stops,
    this.employeeId,
    this.employeeName,
    this.date,
    this.locationsVisited,
    this.gaps = const [],
    this.untrackedKm = 0,
    this.untrackedStretches = 0,
    this.lastLocation,
    this.currentStatus = 'OFFLINE',
    this.lastBatteryPercent,
  });

  /// Places actually worked that day; see RouteDetails.locationsVisited.
  final int? locationsVisited;

  /// With [employeeId] and [date] the map draws the same server-snapped route
  /// as the web; without them it falls back to routing the points itself.
  final String? employeeId;
  final String? employeeName;
  final DateTime? date;
  final String dateLabel;
  final bool inProgress;
  final double distanceKm;
  final String totalDuration;
  final List<RouteStop> stops;

  /// Stretches with no recorded location, and their straight-line length.
  final List<RouteGap> gaps;
  final double untrackedKm;
  final int untrackedStretches;

  /// Live/last known location and status from the server.
  final LatLng? lastLocation;
  final String currentStatus;
  final int? lastBatteryPercent;

  @override
  State<FullRouteMap> createState() => _FullRouteMapState();
}

class _FullRouteMapState extends State<FullRouteMap>
    with TickerProviderStateMixin {
  static const _darkText = Color(0xFF0F172A);
  static const _muted = Color(0xFF64748B);
  static final _greenAccent = AppColors.primary;
  static const _amber = Color(0xFFF59E0B);
  static const _slateGrey = Color(0xFF64748B);
  static const _outRed = Color(0xFFE5202E);
  static const _routeBlue = Color(0xFF1565FF);

  late final AnimationController _entranceCtrl;
  late final Animation<double> _fade;

  GoogleMapController? _mapController;
  MapType _mapType = MapType.normal;
  List<List<LatLng>> _routeRuns = const [];
  bool _roadSnapped = false;

  /// Once the route is snapped to roads, pin IN/OUT on the line itself: the
  /// raw punch fix is often a few metres inside a building.
  LatLng _pinPosition(LatLng raw, {required bool isEnd}) {
    if (!_roadSnapped || _routeRuns.isEmpty) return raw;
    return isEnd ? _routeRuns.last.last : _routeRuns.first.first;
  }

  final Map<String, BitmapDescriptor> _bitmapCache = {};
  bool _bitmapsReady = false;

  List<List<LatLng>>? _arrowSource;
  Set<Marker> _arrowCache = const {};

  Offset? _endLabelOffset;

  @override
  void initState() {
    super.initState();
    _entranceCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
    );
    _fade = CurvedAnimation(parent: _entranceCtrl, curve: Curves.easeOut);
    _entranceCtrl.forward();
    // Auto-tracking coordinates immediately form the visible route line
    _routeRuns = rawRouteRuns(widget.stops, widget.gaps);
    _prepareBitmaps();
    unawaited(_loadRoadRoute());
  }

  Future<void> _loadRoadRoute() async {
    final road = await loadRoadRuns(
      stops: widget.stops,
      gaps: widget.gaps,
      employeeId: widget.employeeId,
      date: widget.date,
    );
    // Otherwise the recorded points already on screen stay.
    if (!mounted || road == null) return;
    setState(() {
      // With the server's path the IN / OUT pins stay on the real punch points
      // (as on the web).
      _roadSnapped = road.routedHere;
      _routeRuns = road.runs;
    });
  }

  @override
  void dispose() {
    _entranceCtrl.dispose();
    _mapController?.dispose();
    super.dispose();
  }

  int get _visitedCount =>
      widget.locationsVisited ?? milestoneStops(widget.stops).length;

  // ── Custom marker bitmap generation ────────────────────────────────────
  /// Round badge (white ring, soft shadow, bold label) — the IN / OUT pin.
  Future<BitmapDescriptor> _badgePin({
    required String label,
    required Color color,
  }) async {
    const double size = 110;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, size, size));
    const center = Offset(size / 2, size / 2);
    const radius = size / 2 - 12;

    canvas.drawCircle(
      center.translate(0, 3),
      radius + 6,
      Paint()
        ..color = Colors.black.withOpacity(0.28)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
    );
    canvas.drawCircle(center, radius + 6, Paint()..color = Colors.white);
    canvas.drawCircle(center, radius, Paint()..color = color);

    final textPainter = TextPainter(
      text: TextSpan(
        text: label,
        style: const TextStyle(
          fontSize: 34,
          fontWeight: FontWeight.w800,
          color: Colors.white,
          fontFamily: 'Roboto',
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    textPainter.paint(
      canvas,
      Offset(center.dx - textPainter.width / 2, center.dy - textPainter.height / 2),
    );

    final image = await recorder.endRecording().toImage(size.toInt(), size.toInt());
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return BitmapDescriptor.fromBytes(data!.buffer.asUint8List());
  }

  /// White chevron pointing north; markers rotate it to the travel bearing.
  Future<BitmapDescriptor> _arrowIcon() async {
    const double size = 44;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, size, size));
    final chevron = Path()
      ..moveTo(size * 0.2, size * 0.62)
      ..lineTo(size * 0.5, size * 0.32)
      ..lineTo(size * 0.8, size * 0.62);
    canvas.drawPath(
      chevron,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    final image = await recorder.endRecording().toImage(size.toInt(), size.toInt());
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return BitmapDescriptor.fromBytes(data!.buffer.asUint8List());
  }

  Future<void> _prepareBitmaps() async {
    if (widget.stops.isEmpty && widget.lastLocation == null) {
      if (mounted) setState(() => _bitmapsReady = true);
      return;
    }
    if (widget.lastLocation != null) {
      _bitmapCache['live_location'] = await liveLocationDotIcon(
        color: trackingStatusColor(widget.currentStatus),
        isLive: widget.currentStatus != 'OFFLINE',
      );
    }
    if (widget.stops.isNotEmpty) {
      _bitmapCache['punch_in'] =
          await eventTeardropPinIcon(eventWaypointColors['PUNCH_IN']!);
      _bitmapCache['punch_out'] =
          await eventTeardropPinIcon(eventWaypointColors['PUNCH_OUT']!);
      _bitmapCache['arrow'] = await _arrowIcon();
      final colorIcons = <Color, BitmapDescriptor>{};
      for (final stop in milestoneStops(widget.stops)) {
        final color = eventColorForStop(stop);
        colorIcons[color] ??= await eventTeardropPinIcon(color);
        _bitmapCache['stop_${stop.label}'] = colorIcons[color]!;
      }
    }
    if (mounted) setState(() => _bitmapsReady = true);
  }

  /// Direction arrows spread along the path. Spacing scales with route length
  /// so short routes still get a few arrows and long ones don't get crowded.
  Set<Marker> _arrowMarkers(List<List<LatLng>> runs) {
    if (!identical(runs, _arrowSource)) {
      _arrowSource = runs;
      _arrowCache = {
        for (var i = 0; i < runs.length; i++) ..._computeArrowMarkers(i, runs[i]),
      };
    }
    return _arrowCache;
  }

  Set<Marker> _computeArrowMarkers(int run, List<LatLng> points) {
    final icon = _bitmapCache['arrow'];
    if (icon == null || points.length < 2) return const {};

    var total = 0.0;
    for (var i = 1; i < points.length; i++) {
      total += Geolocator.distanceBetween(
        points[i - 1].latitude,
        points[i - 1].longitude,
        points[i].latitude,
        points[i].longitude,
      );
    }
    final spacing = (total / 12).clamp(60.0, 400.0);

    final markers = <Marker>{};
    var sinceLast = spacing / 2;
    for (var i = 1; i < points.length; i++) {
      final a = points[i - 1];
      final b = points[i];
      final segment = Geolocator.distanceBetween(
        a.latitude,
        a.longitude,
        b.latitude,
        b.longitude,
      );
      if (segment < 1) continue;
      sinceLast += segment;
      if (sinceLast < spacing) continue;
      sinceLast = 0;
      markers.add(
        Marker(
          markerId: MarkerId('arrow_${run}_$i'),
          position: LatLng(
            (a.latitude + b.latitude) / 2,
            (a.longitude + b.longitude) / 2,
          ),
          icon: icon,
          rotation: Geolocator.bearingBetween(
            a.latitude,
            a.longitude,
            b.latitude,
            b.longitude,
          ),
          flat: true,
          anchor: const Offset(0.5, 0.5),
          zIndex: 1,
          consumeTapEvents: false,
        ),
      );
    }
    return markers;
  }

  BitmapDescriptor _bitmapFor(RouteStop stop, bool isEnd) {
    final key = isEnd ? 'punch_out' : 'punch_in';
    return _bitmapCache[key] ??
        BitmapDescriptor.defaultMarkerWithHue(
          isEnd ? BitmapDescriptor.hueRed : BitmapDescriptor.hueGreen,
        );
  }

  Set<Marker> _buildMarkers() {
    final markers = <Marker>{..._arrowMarkers(_routeRuns)};

    if (widget.lastLocation != null) {
      final liveIcon = _bitmapCache['live_location'];
      if (liveIcon != null) {
        markers.add(
          buildLiveLocationMarker(
            position: widget.lastLocation!,
            icon: liveIcon,
            status: widget.currentStatus,
            employeeName: widget.employeeName,
            batteryPercent: widget.lastBatteryPercent,
          ),
        );
      }
    }

    if (widget.stops.isEmpty) return markers;

    // Auto-tracking locations supply the polyline only. Showing a pin for
    // every 50m breadcrumb makes the map unreadable, so retain pins for
    // punch-in, punch-out, and discrete business events.
    RouteStop? punchIn;
    for (final s in widget.stops) {
      if (s.activityType == 'PUNCH_IN' ||
          s.title.toLowerCase().contains('punch-in') ||
          s.label == 'Start') {
        punchIn = s;
        break;
      }
    }
    punchIn ??= widget.stops.first;
    markers.add(
      Marker(
        markerId: const MarkerId('punch_in'),
        position: _pinPosition(punchIn.position, isEnd: false),
        icon: _bitmapFor(punchIn, false),
        anchor: const Offset(0.5, 1.0),
        zIndex: 2,
        infoWindow: InfoWindow(
          title: 'Punch-In',
          snippet: '${punchIn.time} · ${punchIn.address}',
        ),
      ),
    );

    if (!widget.inProgress && widget.stops.length > 1) {
      RouteStop? punchOut;
      for (final s in widget.stops.reversed) {
        if (s.activityType == 'PUNCH_OUT' ||
            s.title.toLowerCase().contains('punch-out') ||
            s.label == 'End') {
          punchOut = s;
          break;
        }
      }
      if (punchOut != null) {
        markers.add(
          Marker(
            markerId: const MarkerId('punch_out'),
            position: _pinPosition(punchOut.position, isEnd: true),
            icon: _bitmapFor(punchOut, true),
            anchor: const Offset(0.5, 1.0),
            zIndex: 3,
            infoWindow: InfoWindow(
              title: 'Punch-Out',
              snippet: '${punchOut.time} · ${punchOut.address}',
            ),
          ),
        );
      }
    }

    // Visits, collections, centre creation, enrolments — coloured by event type
    // matching the web map.
    for (final stop in milestoneStops(widget.stops)) {
      final icon = _bitmapCache['stop_${stop.label}'];
      if (icon == null) continue;
      final snippet = stop.suspect
          ? '${stop.time} · Location looks wrong'
          : '${stop.time} · ${stop.address}';
      markers.add(
        Marker(
          markerId: MarkerId('stop_${stop.label}'),
          position: stop.position,
          icon: icon,
          anchor: const Offset(0.5, 1.0),
          zIndex: 2.5,
          infoWindow: InfoWindow(title: stop.title, snippet: snippet),
        ),
      );
    }
    return markers;
  }

  // A wider white casing under the blue line keeps the route legible on both
  // the map and satellite layers.
  Set<Polyline> _buildPolylines() => routePolylines(
    _routeRuns,
    widget.gaps,
    casingWidth: 10,
    width: 7,
    color: _routeBlue,
  );

  Future<void> _fitBounds() async {
    final controller = _mapController;
    if (controller == null) return;
    final points = <LatLng>[
      for (final s in widget.stops) s.position,
      if (widget.lastLocation != null) widget.lastLocation!,
    ];
    if (points.isEmpty) return;
    if (points.length == 1) {
      await controller.animateCamera(
        CameraUpdate.newLatLngZoom(points.first, 15),
      );
      await _updateOverlayPositions();
      return;
    }
    double minLat = points.first.latitude;
    double maxLat = minLat;
    double minLng = points.first.longitude;
    double maxLng = minLng;
    for (final p in points) {
      minLat = minLat < p.latitude ? minLat : p.latitude;
      maxLat = maxLat > p.latitude ? maxLat : p.latitude;
      minLng = minLng < p.longitude ? minLng : p.longitude;
      maxLng = maxLng > p.longitude ? maxLng : p.longitude;
    }
    await controller.animateCamera(
      CameraUpdate.newLatLngBounds(
        LatLngBounds(
          southwest: LatLng(minLat, minLng),
          northeast: LatLng(maxLat, maxLng),
        ),
        70,
      ),
    );
    await _updateOverlayPositions();
  }

  Future<void> _updateOverlayPositions() async {
    final controller = _mapController;
    if (controller == null || widget.stops.isEmpty || !mounted) return;
    final dpr = MediaQuery.of(context).devicePixelRatio;

    Future<Offset> toOffset(LatLng pos) async {
      final sc = await controller.getScreenCoordinate(pos);
      return Offset(sc.x / dpr, sc.y / dpr);
    }

    final end = !widget.inProgress && widget.stops.length > 1
        ? await toOffset(_pinPosition(widget.stops.last.position, isEnd: true))
        : null;
    if (!mounted) return;
    setState(() => _endLabelOffset = end);
  }

  void _toggleMapType(MapType type) {
    if (_mapType == type) return;
    setState(() => _mapType = type);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Column(
          children: [
            _buildHeader(context),
            _buildStatsBar(),
            if (widget.untrackedKm > 0)
              Padding(
                padding: EdgeInsets.fromLTRB(14.w, 0, 14.w, 10.h),
                child: UntrackedNote(
                  km: widget.untrackedKm,
                  stretches: widget.untrackedStretches,
                ),
              ),
            Expanded(
              child: FadeTransition(
                opacity: _fade,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: _bitmapsReady
                          ? GoogleMap(
                              initialCameraPosition: CameraPosition(
                                target: widget.stops.isNotEmpty
                                    ? widget.stops.first.position
                                    : (widget.lastLocation ??
                                        const LatLng(11.1271, 78.6569)),
                                zoom: 11.5,
                              ),
                              mapType: _mapType,
                              markers: _buildMarkers(),
                              polylines: _buildPolylines(),
                              myLocationButtonEnabled: false,
                              zoomControlsEnabled: false,
                              compassEnabled: false,
                              onMapCreated: (controller) async {
                                _mapController = controller;
                                await _fitBounds();
                              },
                              onCameraIdle: _updateOverlayPositions,
                            )
                          : const Center(child: CircularProgressIndicator()),
                    ),
                    if (_endLabelOffset != null)
                      _floatingLabel(
                        _endLabelOffset!,
                        'End',
                        _slateGrey,
                        dx: 26,
                      ),
                    Positioned(top: 12.h, left: 12.w, child: _buildLegend()),
                    Positioned(
                      top: 12.h,
                      right: 12.w,
                      child: _buildMapTypeSegment(),
                    ),
                    Positioned(
                      right: 12.w,
                      top: 66.h,
                      child: _circleButton(
                        icon: Icons.my_location_rounded,
                        onTap: _fitBounds,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Header ──────────────────────────────────────────────────────────────
  Widget _buildHeader(BuildContext context) {
    return Container(
      padding: EdgeInsets.fromLTRB(12.w, 10.h, 20.w, 12.h),
      color: Colors.white,
      child: Row(
        children: [
          IconButton(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: Icon(Icons.arrow_back_rounded, color: _darkText, size: 22.sp),
          ),
          Container(
            width: 34.w,
            height: 34.w,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _greenAccent.withOpacity(0.1),
              borderRadius: BorderRadius.circular(10.r),
            ),
            child: Icon(Icons.route_rounded, color: _greenAccent, size: 18.sp),
          ),
          SizedBox(width: 10.w),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Full Route on Map',
                  style: GoogleFonts.inter(
                    fontSize: 17.sp,
                    fontWeight: FontWeight.w700,
                    color: _darkText,
                  ),
                ),
                Text(
                  widget.dateLabel,
                  style: GoogleFonts.inter(fontSize: 11.sp, color: _muted),
                ),
              ],
            ),
          ),
          SizedBox(width: 8.w),
          Image.asset(
            'assets/icon/Sarvam_01.png',
            width: 100.w,
            height: 38.h,
            fit: BoxFit.contain,
            alignment: Alignment.centerRight,
          ),
        ],
      ),
    );
  }

  // ── Stats bar ───────────────────────────────────────────────────────────
  Widget _buildStatsBar() {
    return FadeTransition(
      opacity: _fade,
      child: Container(
        margin: EdgeInsets.fromLTRB(14.w, 0, 14.w, 10.h),
        padding: EdgeInsets.symmetric(horizontal: 8.w, vertical: 10.h),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14.r),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.06),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Row(
          children: [
            Expanded(
              child: _statCell(
                Icons.location_on_rounded,
                _greenAccent,
                '$_visitedCount',
                'Locations Visited',
              ),
            ),
            Expanded(
              child: _statCell(
                Icons.route_rounded,
                _greenAccent,
                '${widget.distanceKm} km',
                'Distance Travelled',
              ),
            ),
            Expanded(
              child: _statCell(
                Icons.access_time_filled_rounded,
                _greenAccent,
                widget.totalDuration,
                'Total Duration',
              ),
            ),
            Expanded(
              child: _statCell(
                Icons.flag_rounded,
                widget.inProgress ? _amber : _greenAccent,
                widget.inProgress ? 'In Progress' : 'Completed',
                'Route Status',
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statCell(IconData icon, Color color, String value, String label) {
    return Column(
      children: [
        Icon(icon, color: color, size: 18.sp),
        SizedBox(height: 5.h),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: GoogleFonts.inter(
            fontSize: 12.sp,
            fontWeight: FontWeight.w800,
            color: _darkText,
          ),
        ),
        Text(
          label,
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: GoogleFonts.inter(fontSize: 8.sp, color: _muted),
        ),
      ],
    );
  }

  // ── Legend ──────────────────────────────────────────────────────────────
  Widget _buildLegend() {
    return FadeTransition(
      opacity: _fade,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 10.h),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12.r),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.12),
              blurRadius: 8,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.lastLocation != null) ...[
              _legendDotRow(
                trackingStatusColor(widget.currentStatus),
                'Live (${trackingStatusLabel(widget.currentStatus)})',
              ),
              SizedBox(height: 6.h),
            ],
            _legendDotRow(eventWaypointColors['PUNCH_IN']!, 'Punch In'),
            SizedBox(height: 6.h),
            _legendDotRow(eventWaypointColors['PUNCH_OUT']!, 'Punch Out'),
            SizedBox(height: 6.h),
            _legendDotRow(eventWaypointColors['COLLECTION']!, 'Collection'),
            SizedBox(height: 6.h),
            _legendDotRow(
              eventWaypointColors['CENTER_CREATED']!,
              'Center Created',
            ),
            SizedBox(height: 6.h),
            _legendDotRow(
              eventWaypointColors['MEMBER_ENROLLED']!,
              'Member Enrolled',
            ),
            SizedBox(height: 6.h),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 24.w,
                  height: 4.h,
                  decoration: BoxDecoration(
                    color: _routeBlue,
                    borderRadius: BorderRadius.circular(4.r),
                  ),
                ),
                SizedBox(width: 8.w),
                Text(
                  'Route Path',
                  style: GoogleFonts.inter(fontSize: 10.5.sp, color: _darkText),
                ),
              ],
            ),
            if (widget.gaps.isNotEmpty) ...[
              SizedBox(height: 6.h),
              const UntrackedLegend(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _legendDotRow(Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10.w,
          height: 10.w,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        SizedBox(width: 8.w),
        Text(label, style: GoogleFonts.inter(fontSize: 10.5.sp, color: _darkText)),
      ],
    );
  }

  // ── Map type segmented control ─────────────────────────────────────────
  Widget _buildMapTypeSegment() {
    final isNormal = _mapType == MapType.normal;
    return FadeTransition(
      opacity: _fade,
      child: Container(
        padding: EdgeInsets.all(3.w),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(30.r),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.12),
              blurRadius: 8,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Stack(
          children: [
            AnimatedAlign(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              alignment: isNormal ? Alignment.centerLeft : Alignment.centerRight,
              child: Container(
                width: 78.w,
                height: 30.h,
                decoration: BoxDecoration(
                  color: _greenAccent,
                  borderRadius: BorderRadius.circular(24.r),
                ),
              ),
            ),
            Row(
              children: [
                _segmentLabel('Map', isNormal, () => _toggleMapType(MapType.normal)),
                _segmentLabel(
                  'Satellite',
                  !isNormal,
                  () => _toggleMapType(MapType.satellite),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _segmentLabel(String label, bool selected, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 78.w,
        height: 30.h,
        alignment: Alignment.center,
        child: Text(
          label,
          style: GoogleFonts.inter(
            fontSize: 11.5.sp,
            fontWeight: FontWeight.w700,
            color: selected ? Colors.white : _darkText,
          ),
        ),
      ),
    );
  }

  Widget _circleButton({required IconData icon, required VoidCallback onTap}) {
    return Material(
      color: Colors.white,
      shape: const CircleBorder(),
      elevation: 3,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.all(10.w),
          child: Icon(icon, color: _greenAccent, size: 18.sp),
        ),
      ),
    );
  }

  // ── Floating labels + pulsing current-location ring ────────────────────
  Widget _floatingLabel(Offset anchor, String text, Color color, {double dx = 0}) {
    return Positioned(
      left: anchor.dx + dx,
      top: anchor.dy - 13.h,
      child: IgnorePointer(
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 8.w, vertical: 4.h),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(20.r),
            border: Border.all(color: color.withOpacity(0.4)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.1),
                blurRadius: 4,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Text(
            text,
            style: GoogleFonts.inter(
              fontSize: 10.sp,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ),
      ),
    );
  }

}
