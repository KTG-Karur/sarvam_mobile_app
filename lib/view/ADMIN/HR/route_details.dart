import 'package:sarvam/theme/app_colors.dart';
// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import 'full_route_map.dart';
import 'route_lines.dart';

enum VisitStatus { completed, visited, pending }

class RouteStop {
  final String label; // 'Start', '1', '2' ...
  final String time; // '09:05 AM' or '--:--'
  final String title;
  final String address;
  final VisitStatus status;
  final LatLng position;
  final DateTime? timestamp;
  final String? activityType;
  final bool suspect;

  const RouteStop({
    required this.label,
    required this.time,
    required this.title,
    required this.address,
    required this.status,
    required this.position,
    this.timestamp,
    this.activityType,
    this.suspect = false,
  });
}

/// Sanitizes the tracking path before it reaches either map. The server sends
/// timestamps, but sorting here as well prevents an out-of-order response from
/// producing cross-map/spaghetti segments. Exact duplicate GPS readings and
/// invalid coordinates are never rendered as route vertices.
List<RouteStop> orderedVisitedRouteStops(List<RouteStop> stops) {
  final indexed = stops
      .asMap()
      .entries
      .where((entry) {
        final point = entry.value.position;
        return !entry.value.suspect &&
            entry.value.status != VisitStatus.pending &&
            point.latitude >= -90 && point.latitude <= 90 &&
            point.longitude >= -180 && point.longitude <= 180 &&
            !(point.latitude == 0 && point.longitude == 0);
      })
      .toList()
    ..sort((a, b) {
      final aTime = a.value.timestamp;
      final bTime = b.value.timestamp;
      if (aTime == null && bTime == null) return a.key.compareTo(b.key);
      if (aTime == null) return 1;
      if (bTime == null) return -1;
      final comparison = aTime.compareTo(bTime);
      return comparison == 0 ? a.key.compareTo(b.key) : comparison;
    });
  final seen = <String>{};
  return indexed
      .map((entry) => entry.value)
      .where((stop) => seen.add(
            '${stop.position.latitude.toStringAsFixed(6)},'
            '${stop.position.longitude.toStringAsFixed(6)}',
          ))
      .toList();
}

/// The stops worth a pin on the map: everything except the punch pair (which
/// have their own IN/OUT pins) and the background "Location Update"
/// breadcrumbs (which only draw the route line). Numbered 1.. in order so the
/// pins match the numbers in the Location Details list.
List<RouteStop> milestoneStops(List<RouteStop> stops) {
  var number = 0;
  return [
    for (final s in stops)
      if (s.title != 'Location Update' &&
          s.title != 'Punch-In' &&
          s.title != 'Punch-Out' &&
          s.label != 'Start' &&
          s.label != 'End')
        RouteStop(
          label: '${++number}',
          time: s.time,
          title: s.title,
          address: s.address,
          status: s.status,
          position: s.position,
          timestamp: s.timestamp,
          activityType: s.activityType,
          suspect: s.suspect,
        ),
  ];
}

/// Round map badge — white ring, soft shadow, bold label. Used for the
/// IN / OUT pins and the numbered milestone pins.
Future<BitmapDescriptor> roundBadgePin({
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

/// Orange used for milestone (visit / collection / centre) pins and legends.
const Color milestonePinColor = Color(0xFFF97316);

/// RouteDetails — shows a single day's field-visit route on a Google Map
/// (start marker, numbered visited/pending stops, polyline path) plus a
/// location-by-location breakdown. Reached by tapping "View Route" on a
/// LiveTracking day card.
class RouteDetails extends StatefulWidget {
  const RouteDetails({
    super.key,
    required this.dateLabel,
    required this.isToday,
    required this.inProgress,
    required this.punchInTime,
    required this.distanceKm,
    required this.totalDuration,
    required this.stops,
    this.employeeId,
    this.employeeName,
    this.date,
    this.trackingAccess = 'FULL',
    this.locationsVisited,
    this.gaps = const [],
    this.untrackedKm = 0,
    this.untrackedStretches = 0,
    this.lastLocation,
    this.currentStatus = 'OFFLINE',
    this.lastBatteryPercent,
  });

  /// Places actually worked that day (client visits + centres collected from +
  /// centres created + members enrolled) — the same number the day card shows.
  /// Null falls back to counting the milestone stops in [stops]. Never the
  /// number of GPS points.
  final int? locationsVisited;

  /// Server decision for the map: FULL = show it; LIMITED = the role has no
  /// mobile Live Tracking permission; LOCATION_OFF = phone location was off.
  /// Anything other than FULL replaces the Google map with a message — the
  /// rest of the screen (stats, stop details, summary) is unchanged.
  final String trackingAccess;

  /// With [employeeId] and [date] the map draws the same server-snapped route
  /// as the web; without them it falls back to routing the points itself.
  final String? employeeId;
  final String? employeeName;
  final DateTime? date;
  final String dateLabel;
  final bool isToday;
  final bool inProgress;
  final String punchInTime;
  final double distanceKm;
  final String totalDuration;
  final List<RouteStop> stops;

  /// Stretches with no recorded location, and their straight-line length.
  final List<RouteGap> gaps;
  final double untrackedKm;
  final int untrackedStretches;

  /// Live/last known location and status from the server (shown as the live dot
  /// on the map, matching the web's LiveTrackingMap).
  final LatLng? lastLocation;
  final String currentStatus;
  final int? lastBatteryPercent;

  @override
  State<RouteDetails> createState() => _RouteDetailsState();
}

class _RouteDetailsState extends State<RouteDetails>
    with SingleTickerProviderStateMixin {
  static const _darkText = Color(0xFF0F172A);
  static const _muted = Color(0xFF64748B);
  static final _greenAccent = AppColors.primary;
  static final _greenLight = AppColors.primaryTint;
  static const _amber = Color(0xFFF59E0B);
  static const _amberLight = Color(0xFFFEF3C7);
  static const _borderColor = Color(0xFFE2E8F0);
  static const _slateGrey = Color(0xFF64748B);
  static const _routeBlue = Color(0xFF1565FF);

  late final AnimationController _ctrl;
  late final Animation<double> _fade;
  late final Animation<Offset> _slide;

  GoogleMapController? _mapController;
  MapType _mapType = MapType.normal;
  List<List<LatLng>> _routeRuns = const [];
  final Map<String, BitmapDescriptor> _stopIcons = {};
  BitmapDescriptor? _punchInIcon;
  BitmapDescriptor? _punchOutIcon;
  BitmapDescriptor? _liveIcon;

  Future<void> _prepareStopIcons() async {
    if (!_mapAllowed) return;
    _punchInIcon = await eventTeardropPinIcon(
      eventWaypointColors['PUNCH_IN']!,
    );
    _punchOutIcon = await eventTeardropPinIcon(
      eventWaypointColors['PUNCH_OUT']!,
    );
    if (widget.lastLocation != null) {
      _liveIcon = await liveLocationDotIcon(
        color: trackingStatusColor(widget.currentStatus),
        isLive: widget.currentStatus != 'OFFLINE',
      );
    }
    final colorIcons = <Color, BitmapDescriptor>{};
    for (final stop in milestoneStops(widget.stops)) {
      final color = eventColorForStop(stop);
      colorIcons[color] ??= await eventTeardropPinIcon(color);
      _stopIcons[stop.label] = colorIcons[color]!;
    }
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    unawaited(_prepareStopIcons());
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 750),
    );
    _fade = CurvedAnimation(parent: _ctrl, curve: Curves.easeOut);
    _slide = Tween<Offset>(
      begin: const Offset(0, 0.06),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic));
    _ctrl.forward();
    // Auto-tracking points immediately form the visible route line so there
    // is no delay while the road-snapping API responds.
    _routeRuns = rawRouteRuns(widget.stops, widget.gaps);
    // No map shown = no road-route / road-snap requests either.
    if (_mapAllowed) unawaited(_loadRoadRoute());
  }

  bool get _mapAllowed => widget.trackingAccess == 'FULL';

  Future<void> _loadRoadRoute() async {
    final road = await loadRoadRuns(
      stops: widget.stops,
      gaps: widget.gaps,
      employeeId: widget.employeeId,
      date: widget.date,
    );
    // Otherwise the recorded points already on screen stay.
    if (!mounted || road == null) return;
    setState(() => _routeRuns = road.runs);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _mapController?.dispose();
    super.dispose();
  }

  int get _visitedCount =>
      widget.locationsVisited ?? milestoneStops(widget.stops).length;

  Future<void> _fitBounds() async {
    final controller = _mapController;
    if (controller == null) return;
    final points = <LatLng>[
      for (final s in widget.stops) s.position,
      if (widget.lastLocation != null) widget.lastLocation!,
    ];
    if (points.isEmpty) return;
    if (points.length == 1) {
      await Future.delayed(const Duration(milliseconds: 250));
      if (!mounted) return;
      await controller.animateCamera(
        CameraUpdate.newLatLngZoom(points.first, 15),
      );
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
    await Future.delayed(const Duration(milliseconds: 250));
    if (!mounted) return;
    await controller.animateCamera(
      CameraUpdate.newLatLngBounds(
        LatLngBounds(
          southwest: LatLng(minLat, minLng),
          northeast: LatLng(maxLat, maxLng),
        ),
        60,
      ),
    );
  }

  BitmapDescriptor _iconFor(VisitStatus status, {bool isPunchOut = false}) {
    if (isPunchOut) {
      return BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRed);
    }
    return BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueGreen);
  }

  Set<Marker> _buildMarkers() {
    final markers = <Marker>{};

    if (widget.lastLocation != null) {
      markers.add(
        buildLiveLocationMarker(
          position: widget.lastLocation!,
          icon: _liveIcon ??
              BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure),
          status: widget.currentStatus,
          employeeName: widget.employeeName,
          batteryPercent: widget.lastBatteryPercent,
        ),
      );
    }

    if (widget.stops.isEmpty) return markers;

    // Auto-tracking points form the route line ONLY and are never rendered as pins.
    // Punch-in, punch-out, and discrete business events are rendered as pins.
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
        position: punchIn.position,
        icon: _punchInIcon ?? _iconFor(punchIn.status),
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
            position: punchOut.position,
            icon: _punchOutIcon ?? _iconFor(punchOut.status, isPunchOut: true),
            anchor: const Offset(0.5, 1.0),
            zIndex: 2,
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
      final snippet = stop.suspect
          ? '${stop.time} · Location looks wrong'
          : '${stop.time} · ${stop.address}';
      markers.add(
        Marker(
          markerId: MarkerId('stop_${stop.label}'),
          position: stop.position,
          icon: _stopIcons[stop.label] ??
              BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueOrange),
          anchor: const Offset(0.5, 1.0),
          zIndex: 2,
          infoWindow: InfoWindow(title: stop.title, snippet: snippet),
        ),
      );
    }
    return markers;
  }

  // Blue line over a white casing, matching the full-screen route map.
  Set<Polyline> _buildPolylines() => routePolylines(
    _routeRuns,
    widget.gaps,
    casingWidth: 8,
    width: 5,
    color: _routeBlue,
  );

  void _openFullRouteMap() {
    Navigator.of(context).push(
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 350),
        pageBuilder: (_, animation, __) => FullRouteMap(
          dateLabel: widget.dateLabel,
          inProgress: widget.inProgress,
          distanceKm: widget.distanceKm,
          totalDuration: widget.totalDuration,
          stops: widget.stops,
          employeeId: widget.employeeId,
          employeeName: widget.employeeName,
          date: widget.date,
          locationsVisited: widget.locationsVisited,
          gaps: widget.gaps,
          untrackedKm: widget.untrackedKm,
          untrackedStretches: widget.untrackedStretches,
          lastLocation: widget.lastLocation,
          currentStatus: widget.currentStatus,
          lastBatteryPercent: widget.lastBatteryPercent,
        ),
        transitionsBuilder: (_, animation, __, child) {
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.05),
                end: Offset.zero,
              ).animate(
                CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
              ),
              child: child,
            ),
          );
        },
      ),
    );
  }

  void _toggleMapType() {
    setState(() {
      _mapType = _mapType == MapType.normal ? MapType.satellite : MapType.normal;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      body: SafeArea(
        child: Column(
          children: [
            _buildHeader(context),
            Expanded(
              child: FadeTransition(
                opacity: _fade,
                child: SlideTransition(
                  position: _slide,
                  child: SingleChildScrollView(
                    padding: EdgeInsets.symmetric(horizontal: 16.w),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(height: 4.h),
                        _buildDateBar(),
                        SizedBox(height: 12.h),
                        _buildStatsRow(),
                        if (widget.untrackedKm > 0) ...[
                          SizedBox(height: 10.h),
                          UntrackedNote(
                            km: widget.untrackedKm,
                            stretches: widget.untrackedStretches,
                          ),
                        ],
                        SizedBox(height: 14.h),
                        _buildMapCard(),
                        SizedBox(height: 20.h),
                        _buildLocationDetails(),
                        SizedBox(height: 14.h),
                        _buildSummaryBar(),
                        SizedBox(height: 16.h),
                        if (_mapAllowed) _buildViewFullRouteButton(),
                        SizedBox(height: 20.h),
                      ],
                    ),
                  ),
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
      padding: EdgeInsets.fromLTRB(12.w, 10.h, 20.w, 14.h),
      color: Colors.white,
      child: Row(
        children: [
          IconButton(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: Icon(Icons.arrow_back_rounded, color: _darkText, size: 20.sp),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Route Details',
                  style: GoogleFonts.inter(
                    fontSize: 17.sp,
                    fontWeight: FontWeight.w700,
                    color: _darkText,
                  ),
                ),
                Text(
                  'View your travel route and visited locations',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.inter(fontSize: 9.5.sp, color: _muted),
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

  // ── Date + status bar ───────────────────────────────────────────────────
  Widget _buildDateBar() {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 12.h),
      decoration: BoxDecoration(
        color: _greenLight,
        borderRadius: BorderRadius.circular(14.r),
      ),
      child: Row(
        children: [
          Icon(Icons.calendar_month_rounded, color: _greenAccent, size: 20.sp),
          SizedBox(width: 10.w),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.dateLabel,
                  style: GoogleFonts.inter(
                    fontSize: 14.sp,
                    fontWeight: FontWeight.w700,
                    color: _darkText,
                  ),
                ),
                if (widget.isToday)
                  Text(
                    'Today',
                    style: GoogleFonts.inter(fontSize: 10.5.sp, color: _muted),
                  ),
              ],
            ),
          ),
          _StatusPill(
            label: widget.inProgress ? 'In Progress' : 'Completed',
            color: widget.inProgress ? _amber : _greenAccent,
            bg: widget.inProgress ? _amberLight : Colors.white,
            animate: widget.inProgress,
          ),
        ],
      ),
    );
  }

  // ── Stat mini-cards ─────────────────────────────────────────────────────
  Widget _buildStatsRow() {
    final items = [
      _StatItem(
        Icons.location_on_rounded,
        _greenAccent,
        '$_visitedCount',
        'Locations Visited',
      ),
      _StatItem(
        Icons.route_rounded,
        _greenAccent,
        '${widget.distanceKm} km',
        'Distance Travelled',
      ),
      _StatItem(
        Icons.access_time_filled_rounded,
        _greenAccent,
        widget.punchInTime,
        'Punch-In Time',
      ),
      _StatItem(
        Icons.flag_rounded,
        widget.inProgress ? _amber : _greenAccent,
        widget.inProgress ? 'In Progress' : 'Completed',
        'Route Status',
      ),
    ];
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: items.length,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 10.h,
        crossAxisSpacing: 10.w,
        childAspectRatio: 2.0,
      ),
      itemBuilder: (context, index) {
        final item = items[index];
        return _StaggeredEntry(
          index: index,
          controller: _ctrl,
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 8.h),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12.r),
              border: Border.all(color: _borderColor),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(item.icon, color: item.color, size: 14.sp),
                SizedBox(width: 8.w),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        item.value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.inter(
                          fontSize: 13.sp,
                          fontWeight: FontWeight.w800,
                          color: _darkText,
                          height: 1.1,
                        ),
                      ),
                      Text(
                        item.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.inter(
                          fontSize: 9.sp,
                          color: _muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // ── Map card ────────────────────────────────────────────────────────────
  /// Replaces the Google map (the SDK is never created) when the map is not allowed.
  Widget _buildMapNotAllowedCard() {
    final notAllowed = widget.trackingAccess != 'LOCATION_OFF';
    return Container(
      height: 220.h,
      width: double.infinity,
      padding: EdgeInsets.symmetric(horizontal: 20.w),
      decoration: BoxDecoration(
        color: _amberLight,
        borderRadius: BorderRadius.circular(16.r),
        border: Border.all(color: _amber.withOpacity(0.5)),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            notAllowed ? Icons.lock_outline_rounded : Icons.location_off_rounded,
            color: _amber,
            size: 34.sp,
          ),
          SizedBox(height: 10.h),
          Text(
            notAllowed ? 'Map not allowed' : 'Location is off',
            style: GoogleFonts.inter(
              fontSize: 14.sp,
              fontWeight: FontWeight.w700,
              color: _darkText,
            ),
          ),
          SizedBox(height: 6.h),
          Text(
            notAllowed
                ? 'The live tracking map is not allowed for your role. '
                    'Please contact your administrator.'
                : 'Location was turned off on your phone, so there is no route '
                    'to show. Turn location on (Allow all the time) and try again.',
            textAlign: TextAlign.center,
            style: GoogleFonts.inter(fontSize: 10.5.sp, color: _muted),
          ),
        ],
      ),
    );
  }

  Widget _buildMapCard() {
    if (!_mapAllowed) return _buildMapNotAllowedCard();
    return ClipRRect(
      borderRadius: BorderRadius.circular(16.r),
      child: SizedBox(
        height: 340.h,
        child: Stack(
          children: [
            Positioned.fill(
              child: GoogleMap(
                initialCameraPosition: CameraPosition(
                  target: widget.stops.isNotEmpty
                      ? widget.stops.first.position
                      : (widget.lastLocation ?? const LatLng(11.0168, 76.9558)),
                  zoom: 12.5,
                ),
                mapType: _mapType,
                onMapCreated: (controller) {
                  _mapController = controller;
                  _fitBounds();
                },
                markers: _buildMarkers(),
                polylines: _buildPolylines(),
                myLocationButtonEnabled: false,
                zoomControlsEnabled: false,
                compassEnabled: false,
              ),
            ),
            Positioned(
              top: 10.h,
              left: 10.w,
              child: _buildMapTypeToggle(),
            ),
            Positioned(top: 10.h, right: 10.w, child: _buildLegend()),
            Positioned(
              bottom: 12.h,
              right: 12.w,
              child: Column(
                children: [
                  Material(
                    color: Colors.white,
                    shape: const CircleBorder(),
                    elevation: 3,
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: _openFullRouteMap,
                      child: Padding(
                        padding: EdgeInsets.all(9.w),
                        child: Icon(
                          Icons.open_in_full_rounded,
                          color: _greenAccent,
                          size: 16.sp,
                        ),
                      ),
                    ),
                  ),
                  SizedBox(height: 8.h),
                  Material(
                    color: Colors.white,
                    shape: const CircleBorder(),
                    elevation: 3,
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: _fitBounds,
                      child: Padding(
                        padding: EdgeInsets.all(9.w),
                        child: Icon(
                          Icons.my_location_rounded,
                          color: _greenAccent,
                          size: 18.sp,
                        ),
                      ),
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

  Widget _buildMapTypeToggle() {
    return Container(
      padding: EdgeInsets.all(3.w),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10.r),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.12),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          _toggleChip(
            icon: Icons.map_rounded,
            label: 'Map View',
            selected: _mapType == MapType.normal,
            onTap: () {
              if (_mapType != MapType.normal) _toggleMapType();
            },
          ),
          _toggleChip(
            icon: Icons.satellite_alt_rounded,
            label: 'Satellite',
            selected: _mapType == MapType.satellite,
            onTap: () {
              if (_mapType != MapType.satellite) _toggleMapType();
            },
          ),
        ],
      ),
    );
  }

  Widget _toggleChip({
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Material(
      color: selected ? _greenAccent : Colors.transparent,
      borderRadius: BorderRadius.circular(8.r),
      child: InkWell(
        borderRadius: BorderRadius.circular(8.r),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 7.h),
          child: Row(
            children: [
              Icon(
                icon,
                size: 14.sp,
                color: selected ? Colors.white : _darkText,
              ),
              SizedBox(width: 5.w),
              Text(
                label,
                style: GoogleFonts.inter(
                  fontSize: 11.sp,
                  fontWeight: FontWeight.w600,
                  color: selected ? Colors.white : _darkText,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLegend() {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 8.h),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10.r),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.12),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.lastLocation != null) ...[
            _legendRow(
              trackingStatusColor(widget.currentStatus),
              'Live (${trackingStatusLabel(widget.currentStatus)})',
            ),
            SizedBox(height: 4.h),
          ],
          _legendRow(eventWaypointColors['PUNCH_IN']!, 'Punch In'),
          SizedBox(height: 4.h),
          _legendRow(eventWaypointColors['PUNCH_OUT']!, 'Punch Out'),
          SizedBox(height: 4.h),
          _legendRow(eventWaypointColors['COLLECTION']!, 'Collection'),
          SizedBox(height: 4.h),
          _legendRow(eventWaypointColors['CENTER_CREATED']!, 'Center Created'),
          SizedBox(height: 4.h),
          _legendRow(eventWaypointColors['MEMBER_ENROLLED']!, 'Member Enrolled'),
          SizedBox(height: 4.h),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 12.w,
                height: 3.h,
                decoration: BoxDecoration(
                  color: _routeBlue,
                  borderRadius: BorderRadius.circular(2.r),
                ),
              ),
              SizedBox(width: 6.w),
              Text(
                'Route',
                style: GoogleFonts.inter(fontSize: 10.5.sp, color: _darkText),
              ),
            ],
          ),
          if (widget.gaps.isNotEmpty) ...[
            SizedBox(height: 4.h),
            const UntrackedLegend(),
          ],
        ],
      ),
    );
  }

  Widget _legendRow(Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 9.w,
          height: 9.w,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        SizedBox(width: 6.w),
        Text(
          label,
          style: GoogleFonts.inter(fontSize: 10.5.sp, color: _darkText),
        ),
      ],
    );
  }

  // ── Location Details list ───────────────────────────────────────────────
  /// Background "Location Update" breadcrumbs only exist to draw the route
  /// line; the list shows the meaningful stops (punch-in/out, visits,
  /// collections...), renumbered so the sequence has no gaps.
  List<RouteStop> get _detailStops {
    final milestones = widget.stops
        .where((s) => s.title != 'Location Update')
        .toList();
    var number = 0;
    return milestones.map((s) {
      if (s.label == 'Start' || s.label == 'End') return s;
      number++;
      return RouteStop(
        label: '$number',
        time: s.time,
        title: s.title,
        address: s.address,
        status: s.status,
        position: s.position,
        timestamp: s.timestamp,
      );
    }).toList();
  }

  Widget _buildLocationDetails() {
    final details = _detailStops;
    final completed = details.where((s) => s.status != VisitStatus.pending).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              'Location Details',
              style: GoogleFonts.inter(
                fontSize: 15.sp,
                fontWeight: FontWeight.w700,
                color: _darkText,
              ),
            ),
            const Spacer(),
            Text(
              '$completed of ${details.length} completed',
              style: GoogleFonts.inter(
                fontSize: 11.5.sp,
                fontWeight: FontWeight.w700,
                color: _greenAccent,
              ),
            ),
          ],
        ),
        SizedBox(height: 10.h),
        ...details.asMap().entries.map((e) {
          final index = e.key;
          final stop = e.value;
          final isLast = index == details.length - 1;
          return _StaggeredEntry(
            index: index,
            controller: _ctrl,
            child: _buildStopRow(stop, isLast: isLast),
          );
        }),
      ],
    );
  }

  Widget _buildStopRow(RouteStop stop, {required bool isLast}) {
    final isPending = stop.status == VisitStatus.pending;
    final circleColor = isPending ? _slateGrey : _greenAccent;
    return Container(
      margin: EdgeInsets.only(bottom: 4.h),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            children: [
              Container(
                width: 30.w,
                height: 30.w,
                decoration: BoxDecoration(
                  color: circleColor,
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Text(
                  stop.label,
                  style: GoogleFonts.inter(
                    fontSize: stop.label == 'Start' ? 8.5.sp : 12.sp,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
              if (!isLast)
                Container(width: 2, height: 46.h, color: _borderColor),
            ],
          ),
          SizedBox(width: 12.w),
          Expanded(
            child: Container(
              margin: EdgeInsets.only(bottom: 14.h),
              padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 10.h),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12.r),
                border: Border.all(color: _borderColor),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          stop.time,
                          style: GoogleFonts.inter(
                            fontSize: 10.sp,
                            fontWeight: FontWeight.w600,
                            color: _muted,
                          ),
                        ),
                        SizedBox(height: 2.h),
                        Text(
                          stop.title,
                          style: GoogleFonts.inter(
                            fontSize: 13.sp,
                            fontWeight: FontWeight.w700,
                            color: _darkText,
                          ),
                        ),
                        SizedBox(height: 2.h),
                        Row(
                          children: [
                            Icon(
                              Icons.location_on_rounded,
                              size: 10.sp,
                              color: _muted,
                            ),
                            SizedBox(width: 3.w),
                            Expanded(
                              child: Text(
                                stop.address,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.inter(
                                  fontSize: 10.5.sp,
                                  color: _muted,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  SizedBox(width: 8.w),
                  _statusChip(stop.status),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusChip(VisitStatus status) {
    final isPending = status == VisitStatus.pending;
    final label = status == VisitStatus.completed
        ? 'Completed'
        : (isPending ? 'Pending' : 'Visited');
    final color = isPending ? _amber : _greenAccent;
    final bg = isPending ? _amberLight : _greenLight;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 9.w, vertical: 5.h),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(20.r),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isPending ? Icons.access_time_rounded : Icons.check_rounded,
            size: 10.sp,
            color: color,
          ),
          SizedBox(width: 4.w),
          Text(
            label,
            style: GoogleFonts.inter(
              fontSize: 10.sp,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  // ── Summary bar ─────────────────────────────────────────────────────────
  Widget _buildSummaryBar() {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 14.h),
      decoration: BoxDecoration(
        color: _greenLight,
        borderRadius: BorderRadius.circular(14.r),
      ),
      child: Row(
        children: [
          Expanded(
            child: _summaryItem(
              Icons.route_rounded,
              '${widget.distanceKm} km',
              'Distance Travelled',
            ),
          ),
          if (widget.untrackedKm > 0)
            Expanded(
              child: _summaryItem(
                Icons.wrong_location_rounded,
                untrackedKmText(widget.untrackedKm),
                'Untracked',
              ),
            ),
          Expanded(
            child: _summaryItem(
              Icons.access_time_filled_rounded,
              widget.totalDuration,
              'Total Duration',
            ),
          ),
          Expanded(
            child: _summaryItem(
              Icons.location_on_rounded,
              '$_visitedCount',
              'Locations Visited',
            ),
          ),
        ],
      ),
    );
  }

  Widget _summaryItem(IconData icon, String value, String label) {
    return Column(
      children: [
        Icon(icon, color: _greenAccent, size: 16.sp),
        SizedBox(height: 4.h),
        Text(
          value,
          style: GoogleFonts.inter(
            fontSize: 13.sp,
            fontWeight: FontWeight.w800,
            color: _darkText,
          ),
        ),
        Text(
          label,
          textAlign: TextAlign.center,
          style: GoogleFonts.inter(fontSize: 9.sp, color: _muted),
        ),
      ],
    );
  }

  // ── View full route CTA ─────────────────────────────────────────────────
  Widget _buildViewFullRouteButton() {
    return SizedBox(
      width: double.infinity,
      child: Material(
        color: _greenAccent,
        borderRadius: BorderRadius.circular(14.r),
        child: InkWell(
          borderRadius: BorderRadius.circular(14.r),
          onTap: _openFullRouteMap,
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 14.h),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.map_rounded, color: Colors.white, size: 18.sp),
                SizedBox(width: 8.w),
                Text(
                  'View Full Route on Map',
                  style: GoogleFonts.inter(
                    fontSize: 13.5.sp,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StatItem {
  final IconData icon;
  final Color color;
  final String value;
  final String label;
  const _StatItem(this.icon, this.color, this.value, this.label);
}

class _StatusPill extends StatefulWidget {
  const _StatusPill({
    required this.label,
    required this.color,
    required this.bg,
    required this.animate,
  });

  final String label;
  final Color color;
  final Color bg;
  final bool animate;

  @override
  State<_StatusPill> createState() => _StatusPillState();
}

class _StatusPillState extends State<_StatusPill>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    );
    if (widget.animate) _pulseCtrl.repeat(reverse: true);
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 8.h),
      decoration: BoxDecoration(
        color: widget.bg,
        borderRadius: BorderRadius.circular(20.r),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.animate)
            FadeTransition(
              opacity: Tween<double>(
                begin: 0.4,
                end: 1,
              ).animate(_pulseCtrl),
              child: Icon(
                Icons.access_time_filled_rounded,
                size: 12.sp,
                color: widget.color,
              ),
            )
          else
            Icon(Icons.check_circle_rounded, size: 12.sp, color: widget.color),
          SizedBox(width: 5.w),
          Text(
            widget.label,
            style: GoogleFonts.inter(
              fontSize: 11.5.sp,
              fontWeight: FontWeight.w700,
              color: widget.color,
            ),
          ),
        ],
      ),
    );
  }
}

/// Staggers each row/card's entrance — later items start fading/sliding in
/// slightly after earlier ones.
class _StaggeredEntry extends StatelessWidget {
  const _StaggeredEntry({
    required this.index,
    required this.controller,
    required this.child,
  });

  final int index;
  final AnimationController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final start = (0.1 + index * 0.08).clamp(0.0, 0.7);
    final end = (start + 0.4).clamp(0.0, 1.0);
    final curved = CurvedAnimation(
      parent: controller,
      curve: Interval(start, end, curve: Curves.easeOutCubic),
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.08),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      ),
    );
  }
}
