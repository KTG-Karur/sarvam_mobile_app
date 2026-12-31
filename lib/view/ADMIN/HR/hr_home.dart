import 'package:sarvam/theme/app_colors.dart';
// ignore_for_file: deprecated_member_use

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sarvam/constant/roles.dart';
import 'package:sarvam/services/hr_api_service.dart';
import 'package:sarvam/services/permission_service.dart';
import 'package:sarvam/view/ADMIN/HR/apply_leave_flow.dart';
import 'package:sarvam/view/ADMIN/HR/claim_pages.dart';
import 'package:sarvam/view/ADMIN/HR/company_policies_page.dart';
import 'package:sarvam/view/ADMIN/HR/my_leave_pages.dart';
import 'package:sarvam/view/ADMIN/HR/permission_pages.dart';
import 'package:sarvam/view/ADMIN/HR/regularization_pages.dart';
import 'package:sarvam/view/FDO/performance/my_performance.dart';
import 'package:sarvam/view/FDO/profile/my_profile.dart';
import 'package:sarvam/services/face_biometric_service.dart';
import 'package:sarvam/view/auth/punch_method_screen.dart';
import 'package:sarvam/view/auth/role_home_router.dart';
import 'package:sarvam/widgets/punch_out_dialog.dart';

import 'attendance_status.dart';
import 'employee_id_card.dart';
import 'live_tracking.dart';

/// HrHome — the HR module's landing screen (reached from every role home's
/// "HRM" entry, and the home screen itself for AppRole.headOffice roles —
/// see resolveHomeScreen). Shows quick-access tiles into the HR
/// sub-modules, a punch-in/out card and a footer banner.
class HrHome extends StatefulWidget {
  const HrHome({super.key});

  @override
  State<HrHome> createState() => _HrHomeState();
}

class _HrHomeState extends State<HrHome> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  // ── Colors ────────────────────────────────────────────────────────────────
  static const _darkText = Color(0xFF0F172A);
  static const _muted = Color(0xFF64748B);
  static final _greenAccent = AppColors.primary;
  static const _yellowText = Color(0xFFB45309);
  static final _lightGreenBg = AppColors.primaryTint;
  static const _lightYellowBg = Color(0xFFFFF8E1);
  static const _borderColor = Color(0xFFE2E8F0);

  late final AnimationController _ctrl;
  late final Animation<double> _fade;
  late final Animation<Offset> _slide;

  String _fullName = '';
  String _role = 'Field Officer';

  // Today's attendance (mirrors the server via the face attendance API).
  bool _attendanceLoading = true;
  bool _punchedIn = false;
  bool _punchedOut = false;
  bool _isWorkingDay = true;
  String? _attendanceStatus;
  String? _attendanceMessage;
  String _punchInTime = '';
  String _punchOutTime = '';

  // Apply Claim / My Claims tiles (guide 1.1's permission table — both keyed
  // off the SAME page, '/dashboard/hr/claim/apply', but two DIFFERENT ticks):
  //   "My Claims" (the list)              → tick: view
  //   "New claim, edit, cancel" (Apply)   → tick: add
  // Both default to SHOWN when the map is null or the page isn't listed, and
  // hide only on an explicit false for their own tick — NOT PageAccess.can,
  // which refuses users whose permissions aren't configured at all.
  //
  // Admin always bypasses both (guide 1.1 ticks "Admin: Yes" on every row),
  // independent of any stored page-permission value — confirmed against the
  // web's own `usePermission()` hook (app/hooks/usePermission.ts), which
  // returns true for every permission check when `isAdmin`, regardless of
  // the raw `pagePermissions` map or Head-Office status. Without this, an
  // Admin whose role carries a stale explicit `false` here (e.g. saved
  // before this page existed) would see tiles hidden on mobile while the
  // identical page works fine for them on the web.
  bool _hideApplyClaim = false;
  bool _hideMyClaims = false;

  // Claim Approval (guide 1.1) — the ONE row in that table whose default is
  // the opposite of the other Claim Management rows: HIDE when the map is
  // null or the page isn't listed, show only on an explicit `view` tick
  // (Admin always bypasses, same as the others).
  bool _showClaimApproval = false;

  // Claim Revert (guide 6.6/1.1) — its own page, needs BOTH view and
  // approve explicitly ticked (confirmed against the web's own
  // `canRevertOn()`/`userHasPageAction()` in app/lib/hr/revert.ts and
  // extra-action-guard.ts — `requireView` defaults true there).
  bool _showClaimRevert = false;

  Future<void> _refreshClaimAccess() async {
    final role = await RoleScope.current();
    final grant = PermissionService.pagePermissions?['/dashboard/hr/claim/apply'];
    final approvalGrant = PermissionService.pagePermissions?['/dashboard/hr/claim/approval'];
    final revertGrant = PermissionService.pagePermissions?['/dashboard/hr/claim/revert'];
    if (role == AppRole.admin) {
      if (mounted && (_hideApplyClaim || _hideMyClaims || !_showClaimApproval || !_showClaimRevert)) {
        setState(() {
          _hideApplyClaim = false;
          _hideMyClaims = false;
          _showClaimApproval = true;
          _showClaimRevert = true;
        });
      }
      return;
    }
    final hideApply = grant != null && grant['add'] != true;
    final hideMyClaims = grant != null && grant['view'] != true;
    final showApproval = approvalGrant != null && approvalGrant['view'] == true;
    final showRevert = revertGrant != null && revertGrant['view'] == true && revertGrant['approve'] == true;
    if (mounted &&
        (hideApply != _hideApplyClaim ||
            hideMyClaims != _hideMyClaims ||
            showApproval != _showClaimApproval ||
            showRevert != _showClaimRevert)) {
      setState(() {
        _hideApplyClaim = hideApply;
        _hideMyClaims = hideMyClaims;
        _showClaimApproval = showApproval;
        _showClaimRevert = showRevert;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );
    _fade = CurvedAnimation(parent: _ctrl, curve: Curves.easeOut);
    _slide = Tween<Offset>(
      begin: const Offset(0, 0.06),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic));
    _ctrl.forward();
    _loadProfile();
    _loadAttendance();
    _refreshClaimAccess();
    PermissionService.changes.addListener(_refreshClaimAccess);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Refresh attendance when app returns to foreground to ensure
      // date-rollovers and cron job updates are reflected.
      _loadAttendance();
    }
  }

  Future<void> _loadAttendance() async {
    final prefs = await SharedPreferences.getInstance();
    final today = todayDateKey();

    // 1. Date Validation: If local prefs are for a previous day, roll them over
    // before checking server or rendering. This prevents stale yesterday-data
    // from showing up during network lag.
    final localInDate = prefs.getString(kPunchInDateKey);
    if (localInDate != null && localInDate != today) {
      await rolloverAttendanceForNewDay(prefs);
    }

    final serverInfo = await FaceBiometricService.fetchServerAttendanceInfo();
    // reconcilePunchPrefs internally handles rollover too, but we did it above
    // for immediate consistency.
    await reconcilePunchPrefs(prefs, serverInfo);
    if (!mounted) return;

    final out = serverInfo?.punchedOut ?? hasPunchedOutToday(prefs);
    final inn = serverInfo != null
        ? (serverInfo.present || serverInfo.punchedIn)
        : hasPunchedInToday(prefs);

    final punchedOut = out;
    final punchedIn = inn || out;
    bool effectivePunchedOut = punchedOut;
    bool effectivePunchedIn = punchedIn;

    // 2. Strict Server Authority: Only fall back to local punch time if
    // the local record is actually for today.
    String pInTime = (serverInfo?.punchInTime != null && serverInfo!.punchInTime!.isNotEmpty)
        ? serverInfo.punchInTime!
        : (prefs.getString(kPunchInDateKey) == today ? (prefs.getString(kPunchInTimeKey) ?? '') : '');

    String pOutTime = (serverInfo?.punchOutTime != null && serverInfo!.punchOutTime!.isNotEmpty)
        ? serverInfo.punchOutTime!
        : (prefs.getString(kPunchOutDateKey) == today ? (prefs.getString(kPunchOutTimeKey) ?? '') : '');

    // If punched in or punched out, but punch times are not in prefs or serverInfo
    // (e.g. fresh reinstall or app update), fetch from HrApiService.trackingDetail.
    if ((effectivePunchedIn && pInTime.isEmpty) || (effectivePunchedOut && pOutTime.isEmpty) || (effectivePunchedIn && pOutTime.isEmpty)) {
      try {
        final id = prefs.getString('userId') ?? prefs.getString('employeeId') ?? '';
        if (id.isNotEmpty) {
          final detail = await HrApiService.trackingDetail(
            employeeId: id,
            date: DateTime.now(),
          );
          final rawIn = detail['punchIn'];
          final rawOut = detail['punchOut'];
          if (rawIn != null && pInTime.isEmpty) {
            final dtIn = DateTime.tryParse(rawIn.toString())?.toLocal();
            if (dtIn != null) {
              pInTime = formatPunchTime(dtIn);
              await prefs.setString(kPunchInTimeKey, pInTime);
            }
          }
          if (rawOut != null && pOutTime.isEmpty) {
            final dtOut = DateTime.tryParse(rawOut.toString())?.toLocal();
            if (dtOut != null) {
              pOutTime = formatPunchTime(dtOut);
              await prefs.setString(kPunchOutTimeKey, pOutTime);
              effectivePunchedOut = true;
            }
          }
        }
      } catch (e) {
        if (kDebugMode) debugPrint('Fallback trackingDetail punch error: $e');
      }
    }

    if (!mounted) return;
    setState(() {
      _punchedOut = effectivePunchedOut;
      _punchedIn = effectivePunchedIn || effectivePunchedOut;
      _isWorkingDay = serverInfo?.isWorkingDay ?? true;
      _attendanceStatus = serverInfo?.status ?? prefs.getString(kPunchStatusKey);
      _attendanceMessage =
          serverInfo != null && !serverInfo.faceAttendanceAllowed
          ? (serverInfo.accessMessage ?? 'Attendance is disabled for today.')
          : null;
      _punchInTime = pInTime;
      _punchOutTime = pOutTime;
      _attendanceLoading = false;
    });
    if (hasUnconfirmedLocalPunch(prefs, serverInfo != null) &&
        (ModalRoute.of(context)?.isCurrent ?? false)) {
      showAttendanceUnconfirmedNotice(() => _loadAttendance());
    }
  }

  Future<void> _onPunchTap() async {
    if (_attendanceLoading || _punchedOut || !_isWorkingDay) return;
    if (_punchedIn) {
      await PunchOutDialog.show(context);
    } else {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => const PunchMethodScreen(isPunchOut: false),
        ),
      );
    }
    if (mounted) _loadAttendance();
  }

  Future<void> _loadProfile() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      final firstName = prefs.getString('firstName') ?? '';
      final lastName = prefs.getString('lastName') ?? '';
      _fullName = '$firstName $lastName'.trim();
      _role =
          prefs.getString('rbacRoleName') ??
          prefs.getString('role') ??
          'Field Officer';
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    PermissionService.changes.removeListener(_refreshClaimAccess);
    _ctrl.dispose();
    super.dispose();
  }

  String get _greeting {
    final hour = DateTime.now().hour;
    if (hour < 12) return 'GOOD MORNING';
    if (hour < 17) return 'GOOD AFTERNOON';
    return 'GOOD EVENING';
  }

  String get _dateText {
    const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final now = DateTime.now();
    return '${weekdays[now.weekday - 1]}, ${now.day} ${months[now.month - 1]} ${now.year}';
  }

  void _openWithSlideTransition(Widget page) {
    Navigator.of(context).push(
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 350),
        pageBuilder: (_, animation, __) => page,
        transitionsBuilder: (_, animation, __, child) {
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0.05, 0),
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

  void _comingSoon(String label) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$label — coming soon'),
        backgroundColor: _greenAccent,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10.r),
        ),
        duration: const Duration(seconds: 1),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Column(
          children: [
            _buildHeader(),
            Expanded(
              child: FadeTransition(
                opacity: _fade,
                child: SlideTransition(
                  position: _slide,
                  child: SingleChildScrollView(
                    padding: EdgeInsets.symmetric(
                      horizontal: 20.w,
                      vertical: 16.h,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildHeroBanner(),
                        SizedBox(height: 20.h),
                        _buildPunchCard(),
                        SizedBox(height: 20.h),
                        _buildQuickActionsGrid(),
                        SizedBox(height: 20.h),
                        _buildFooterBanner(),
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
      bottomNavigationBar: _buildBottomNavBar(context),
    );
  }

  // ── Header Widget ──────────────────────────────────────────────────────────
  Widget _buildHeader() {
    return Container(
      padding: EdgeInsets.fromLTRB(20.w, 10.h, 20.w, 14.h),
      color: Colors.white,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Image.asset(
                  'assets/icon/Sarvam_01.png',
                  width: 155.w,
                  height: 54.h,
                  fit: BoxFit.contain,
                  alignment: Alignment.centerLeft,
                ),
                SizedBox(height: 2.h),
                Text(
                  'SARVAM MICROFINANCE ERP',
                  style: GoogleFonts.inter(
                    fontSize: 8.5.sp,
                    letterSpacing: 2.0,
                    color: _muted,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          Stack(
            clipBehavior: Clip.none,
            children: [
              Icon(Icons.notifications_rounded, size: 28.sp, color: _darkText),
              Positioned(
                right: 1,
                top: 0,
                child: Container(
                  width: 9.w,
                  height: 9.w,
                  decoration: const BoxDecoration(
                    color: Colors.amber,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(width: 12.w),
          GestureDetector(
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const MyProfile()),
            ),
            child: Column(
              children: [
                CircleAvatar(
                  radius: 22.r,
                  backgroundColor: const Color(0xFFE2E8F0),
                  backgroundImage: const AssetImage('assets/icon/profile.png'),
                ),
                SizedBox(height: 3.h),
                Text(
                  'Hi, ${_fullName.isEmpty ? 'there' : _fullName.split(' ').first}',
                  style: GoogleFonts.inter(
                    fontSize: 10.sp,
                    fontWeight: FontWeight.w600,
                    color: _darkText,
                  ),
                ),
                Text(
                  _role,
                  style: GoogleFonts.inter(fontSize: 8.5.sp, color: _muted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Hero Banner ────────────────────────────────────────────────────────────
  Widget _buildHeroBanner() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(20.r),
      child: AspectRatio(
        aspectRatio: 1600 / 600,
        child: Stack(
          children: [
            Positioned.fill(
              child: Image.asset(
                'assets/images/home_banner_top.png',
                fit: BoxFit.cover,
                filterQuality: FilterQuality.high,
              ),
            ),
            Positioned(
              left: 20.w,
              bottom: 15.h,
              child: Row(
                children: [
                  Icon(
                    Icons.event_available_rounded,
                    color: _greenAccent,
                    size: 18.sp,
                  ),
                  SizedBox(width: 7.w),
                  Text(
                    _dateText,
                    style: GoogleFonts.inter(
                      fontSize: 12.sp,
                      fontWeight: FontWeight.w600,
                      color: _darkText,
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

  // ── Quick Actions Grid ─────────────────────────────────────────────────────
  Widget _buildQuickActionsGrid() {
    final actions = [
      _QuickAction(
        Icons.location_on_rounded,
        'Live Tracking',
        _lightGreenBg,
        _greenAccent,
      ),
      _QuickAction(
        Icons.fingerprint_rounded,
        'Attendance',
        _lightYellowBg,
        _yellowText,
      ),
      _QuickAction(
        Icons.calendar_month_rounded,
        'Apply Leave',
        _lightGreenBg,
        _greenAccent,
      ),
      _QuickAction(
        Icons.description_rounded,
        'My Leave',
        _lightYellowBg,
        _yellowText,
      ),
      _QuickAction(
        Icons.more_time_rounded,
        'Apply Permission',
        _lightGreenBg,
        _greenAccent,
      ),
      _QuickAction(
        Icons.timelapse_rounded,
        'My Permission',
        _lightYellowBg,
        _yellowText,
      ),
      _QuickAction(
        Icons.edit_calendar_rounded,
        'Apply Regularization',
        _lightGreenBg,
        _greenAccent,
      ),
      _QuickAction(
        Icons.fact_check_rounded,
        'My Regularization',
        _lightYellowBg,
        _yellowText,
      ),
      _QuickAction(
        Icons.business_center_rounded,
        'Company\nPolicies',
        _lightGreenBg,
        _greenAccent,
      ),
      _QuickAction(
        Icons.speed_rounded,
        'My Performance',
        _lightYellowBg,
        _yellowText,
      ),
      if (!_hideApplyClaim)
        _QuickAction(
          Icons.receipt_long_rounded,
          'Apply Claim',
          _lightGreenBg,
          _greenAccent,
        ),
      if (!_hideMyClaims)
        _QuickAction(
          Icons.request_quote_rounded,
          'My Claims',
          _lightYellowBg,
          _yellowText,
        ),
      if (_showClaimApproval)
        _QuickAction(
          Icons.fact_check_rounded,
          'Claim Approval',
          _lightGreenBg,
          _greenAccent,
        ),
      if (_showClaimRevert)
        _QuickAction(
          Icons.undo_rounded,
          'Claim Revert',
          _lightYellowBg,
          _yellowText,
        ),
    ];

    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: actions.length,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 12.h,
        crossAxisSpacing: 12.w,
        childAspectRatio: 1.03,
      ),
      itemBuilder: (context, index) {
        final item = actions[index];
        return _StaggeredTile(
          index: index,
          controller: _ctrl,
          child: Material(
            color: item.bg,
            borderRadius: BorderRadius.circular(14.r),
            child: InkWell(
              borderRadius: BorderRadius.circular(14.r),
              onTap: () {
                final label = item.label.replaceAll('\n', ' ');
                if (label == 'Apply Leave') {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const ApplyLeavePage(),
                    ),
                  );
                  return;
                }
                if (label == 'My Leave') {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const MyLeaveRequestsPage(),
                    ),
                  );
                  return;
                }
                if (label == 'Company Policies') {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const CompanyPoliciesPage(),
                    ),
                  );
                  return;
                }
                if (label == 'Apply Permission') {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const ApplyPermissionPage(),
                    ),
                  );
                  return;
                }
                if (label == 'My Permission') {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const MyPermissionPage(),
                    ),
                  );
                  return;
                }
                if (label == 'Apply Regularization') {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const ApplyRegularizationPage(),
                    ),
                  );
                  return;
                }
                if (label == 'My Regularization') {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const MyRegularizationPage(),
                    ),
                  );
                  return;
                }
                if (label == 'Live Tracking') {
                  _openWithSlideTransition(const LiveTracking());
                  return;
                }
                if (label == 'Attendance') {
                  _openWithSlideTransition(const AttendanceStatus());
                  return;
                }
                if (label == 'My Performance') {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const MyPerformance(),
                    ),
                  );
                  return;
                }
                if (label == 'Apply Claim') {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const ApplyClaimPage(),
                    ),
                  );
                  return;
                }
                if (label == 'My Claims') {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const MyClaimsPage(),
                    ),
                  );
                  return;
                }
                if (label == 'Claim Approval') {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const ClaimApprovalPage(),
                    ),
                  );
                  return;
                }
                if (label == 'Claim Revert') {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const ClaimRevertPage(),
                    ),
                  );
                  return;
                }
                _comingSoon(label);
              },
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(item.icon, color: item.color, size: 28.sp),
                  SizedBox(height: 8.h),
                  Text(
                    item.label,
                    textAlign: TextAlign.center,
                    style: GoogleFonts.inter(
                      fontSize: 11.sp,
                      fontWeight: FontWeight.w600,
                      color: _darkText,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  // ── Punch In / Punch Out Card ──────────────────────────────────────────────
  Widget _buildPunchCard() {
    final dayStatus = resolveAttendanceDayStatus(
      isWorkingDay: _isWorkingDay,
      punchedInToday: _punchedIn && !_punchedOut,
      punchedOutToday: _punchedOut,
      serverStatus: _attendanceStatus,
    );
    final statusText = attendanceStatusLabel(
      dayStatus,
      serverStatus: _attendanceStatus,
    );
    final finished =
        dayStatus == AttendanceDayStatus.completed ||
        dayStatus == AttendanceDayStatus.holiday;
    final blocked = _attendanceMessage != null && !_punchedIn;
    final isPunchOut = _punchedIn && !_punchedOut;

    final String buttonLabel;
    final IconData buttonIcon;
    final Color buttonColor;
    if (dayStatus == AttendanceDayStatus.holiday) {
      buttonLabel = 'Holiday / Off';
      buttonIcon = Icons.beach_access_rounded;
      buttonColor = _muted;
    } else if (_punchedOut) {
      buttonLabel = 'Punch-Out Done';
      buttonIcon = Icons.check_circle_outline_rounded;
      buttonColor = _greenAccent;
    } else if (isPunchOut) {
      buttonLabel = 'Punch Out';
      buttonIcon = Icons.logout_rounded;
      buttonColor = const Color(0xFFDC2626);
    } else {
      buttonLabel = 'Punch In';
      buttonIcon = Icons.login_rounded;
      buttonColor = _greenAccent;
    }

    return Container(
      padding: EdgeInsets.all(16.w),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16.r),
        border: Border.all(color: _borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.fingerprint_rounded, color: _greenAccent, size: 20.sp),
              SizedBox(width: 8.w),
              Expanded(
                child: Text(
                  "Today's Attendance",
                  style: GoogleFonts.inter(
                    fontSize: 14.sp,
                    fontWeight: FontWeight.w700,
                    color: _darkText,
                  ),
                ),
              ),
              if (_attendanceLoading)
                SizedBox(
                  width: 16.w,
                  height: 16.w,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: _greenAccent,
                  ),
                )
              else
                Container(
                  padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 4.h),
                  decoration: BoxDecoration(
                    color: finished ? _lightGreenBg : _lightYellowBg,
                    borderRadius: BorderRadius.circular(20.r),
                  ),
                  child: Text(
                    statusText,
                    style: GoogleFonts.inter(
                      fontSize: 10.5.sp,
                      fontWeight: FontWeight.w600,
                      color: finished ? _greenAccent : _yellowText,
                    ),
                  ),
                ),
            ],
          ),
          SizedBox(height: 14.h),
          Row(
            children: [
              Expanded(
                child: _punchTimeTile(
                  'Punch In',
                  _punchedIn && _punchInTime.isNotEmpty ? _punchInTime : '--:--',
                  Icons.login_rounded,
                ),
              ),
              SizedBox(width: 12.w),
              Expanded(
                child: _punchTimeTile(
                  'Punch Out',
                  _punchedOut && _punchOutTime.isNotEmpty
                      ? _punchOutTime
                      : '--:--',
                  Icons.logout_rounded,
                ),
              ),
            ],
          ),
          if (_attendanceMessage != null) ...[
            SizedBox(height: 10.h),
            Text(
              _attendanceMessage!,
              style: GoogleFonts.inter(
                fontSize: 10.5.sp,
                color: const Color(0xFFDC2626),
              ),
            ),
          ],
          SizedBox(height: 14.h),
          SizedBox(
            width: double.infinity,
            height: 44.h,
            child: ElevatedButton.icon(
              onPressed: (_attendanceLoading || finished || blocked)
                  ? null
                  : _onPunchTap,
              icon: Icon(buttonIcon, size: 18.sp),
              label: Text(
                buttonLabel,
                style: GoogleFonts.inter(
                  fontSize: 13.sp,
                  fontWeight: FontWeight.w700,
                ),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: buttonColor,
                foregroundColor: Colors.white,
                disabledBackgroundColor: buttonColor.withOpacity(0.55),
                disabledForegroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12.r),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _punchTimeTile(String label, String time, IconData icon) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 10.h),
      decoration: BoxDecoration(
        color: _lightGreenBg,
        borderRadius: BorderRadius.circular(12.r),
      ),
      child: Row(
        children: [
          Icon(icon, color: _greenAccent, size: 18.sp),
          SizedBox(width: 8.w),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: GoogleFonts.inter(fontSize: 10.sp, color: _muted),
                ),
                SizedBox(height: 2.h),
                Text(
                  time,
                  style: GoogleFonts.inter(
                    fontSize: 12.5.sp,
                    fontWeight: FontWeight.w700,
                    color: _darkText,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Recent Updates List ────────────────────────────────────────────────────
  Widget _buildRecentUpdates() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              'Recent Updates',
              style: GoogleFonts.inter(
                fontSize: 16.sp,
                fontWeight: FontWeight.w700,
                color: _darkText,
              ),
            ),
            const Spacer(),
          ],
        ),
        SizedBox(height: 12.h),
        Container(
          padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 8.h),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16.r),
            border: Border.all(color: _borderColor),
          ),
          child: const Column(
            children: [
              _UpdateRow(
                Icons.flight_rounded,
                'Leave request submitted',
                '2 days ago',
                Color(0xFF059669),
              ),
              Divider(height: 1),
              _UpdateRow(
                Icons.description_rounded,
                'Policy updated',
                '3 days ago',
                Color(0xFFFBBF24),
              ),
              Divider(height: 1),
              _UpdateRow(
                Icons.bar_chart_rounded,
                'Performance goal assigned',
                '5 days ago',
                Color(0xFF059669),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ── Footer Banner ──────────────────────────────────────────────────────────
  Widget _buildFooterBanner() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(16.r),
      child: SizedBox(
        height: 92.h,
        child: Image.asset(
          'assets/images/home_banner_bttom.png',
          fit: BoxFit.fill,
          filterQuality: FilterQuality.high,
        ),
      ),
    );
  }

  // ── Bottom Navigation Bar ──────────────────────────────────────────────────
  Widget _buildBottomNavBar(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: _borderColor, width: 1)),
      ),
      child: BottomNavigationBar(
        currentIndex: 0,
        selectedItemColor: _greenAccent,
        unselectedItemColor: _muted,
        showUnselectedLabels: true,
        type: BottomNavigationBarType.fixed,
        elevation: 0,
        backgroundColor: Colors.transparent,
        selectedLabelStyle: GoogleFonts.inter(
          fontSize: 11.sp,
          fontWeight: FontWeight.w600,
        ),
        unselectedLabelStyle: GoogleFonts.inter(
          fontSize: 11.sp,
          fontWeight: FontWeight.w500,
        ),
        onTap: (index) {
          if (index == 0) return;
          if (index == 1) {
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => const MyLeaveRequestsPage(),
              ),
            );
          } else if (index == 2) {
            Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const EmployeeIdCardPage()),
            );
          } else {
            Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const MyProfile()),
            );
          }
        },
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.home_rounded),
            label: 'Home',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.calendar_today_rounded),
            label: 'Leave',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.badge_rounded),
            label: 'ID Card',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.person_rounded),
            label: 'Profile',
          ),
        ],
      ),
    );
  }
}

class _QuickAction {
  final IconData icon;
  final String label;
  final Color bg;
  final Color color;
  const _QuickAction(this.icon, this.label, this.bg, this.color);
}

class _UpdateRow extends StatelessWidget {
  const _UpdateRow(this.icon, this.title, this.time, this.color);

  final IconData icon;
  final String title;
  final String time;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 9.h),
      child: Row(
        children: [
          Container(
            width: 38.w,
            height: 38.w,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(10.r),
            ),
            child: Icon(icon, color: Colors.white, size: 20.sp),
          ),
          SizedBox(width: 12.w),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: GoogleFonts.inter(
                    fontSize: 11.5.sp,
                    fontWeight: FontWeight.w600,
                    color: _HrHomeState._darkText,
                  ),
                ),
                SizedBox(height: 3.h),
                Text(
                  time,
                  style: GoogleFonts.inter(
                    fontSize: 10.sp,
                    color: _HrHomeState._muted,
                  ),
                ),
              ],
            ),
          ),
          Icon(
            Icons.chevron_right_rounded,
            color: _HrHomeState._muted,
            size: 20.sp,
          ),
        ],
      ),
    );
  }
}

/// Staggers each grid tile's entrance off the shared [controller] — later
/// tiles start fading/scaling in slightly after earlier ones.
class _StaggeredTile extends StatelessWidget {
  const _StaggeredTile({
    required this.index,
    required this.controller,
    required this.child,
  });

  final int index;
  final AnimationController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final start = (index * 0.08).clamp(0.0, 0.6);
    final end = (start + 0.4).clamp(0.0, 1.0);
    final curved = CurvedAnimation(
      parent: controller,
      curve: Interval(start, end, curve: Curves.easeOutCubic),
    );
    return FadeTransition(
      opacity: curved,
      child: ScaleTransition(
        scale: Tween<double>(begin: 0.85, end: 1).animate(curved),
        child: child,
      ),
    );
  }
}
