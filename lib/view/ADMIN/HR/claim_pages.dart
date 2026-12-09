import 'dart:async';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:sarvam/theme/app_colors.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:sarvam/constant/page_access.dart';
import 'package:sarvam/constant/roles.dart';
import 'package:sarvam/services/hr_api_service.dart';
import 'package:sarvam/widgets/searchable_dropdown.dart';
import 'package:sarvam/services/tracking_service.dart';
// Reuse the same status colours as Regularization/Permission — Claim adds
// Partially Approved, which neither of those has.

// ─────────────────────────────────────────────────────────────────────────────
// Claim Management — employee expense claims, including fuel claims. Apply +
// My Claims, built the same way as Permission (see
// docs/claim_management_mobile_integration_guide.pdf, section 8).
//   GET  /api/hr/claims                    own claims (+ applied for others)
//   GET  /api/payroll/claim-types          the types to choose from
//   GET  /api/payroll/fuel-types           fuel types and their rate per km
//   POST /api/hr/claims/check              live preview, nothing saved
//   POST /api/hr/claims/apply              submit
//   POST /api/hr/claims/{id}/cancel
// The server enforces every rule (blocked dates, document requirements,
// monthly limits, approval flow); the app calls check (4.2) and shows what
// it returns rather than repeating the rules itself.
//
// Phase 1 only: Apply, My Claims, details, documents, cancel. Edit, apply for
// another employee, Claim Approval and Revert are phase 2 — deferred, see
// docs/claim_management_progress.md.
// ─────────────────────────────────────────────────────────────────────────────

final _green = AppColors.primary;
const _navy = Color(0xFF0F172A);
const _muted = Color(0xFF64748B);
const _border = Color(0xFFE2E8F0);
const _bg = Color(0xFFF8FAFC);

PreferredSizeWidget _claimAppBar(
  BuildContext context,
  String title, {
  List<Widget>? actions,
}) {
  return AppBar(
    backgroundColor: Colors.white,
    elevation: 0,
    surfaceTintColor: Colors.white,
    leading: IconButton(
      icon: Icon(Icons.arrow_back_ios_new_rounded, size: 20.sp, color: _navy),
      onPressed: () => Navigator.of(context).maybePop(),
    ),
    titleSpacing: 0,
    title: Text(
      title,
      style: TextStyle(fontSize: 18.sp, fontWeight: FontWeight.w800, color: _navy),
    ),
    actions: actions,
  );
}

/// Amounts arrive as either a number or text (guide 1.2 — the claim list
/// returns numbers, but a saved claim from submit/edit/approve/reject
/// returns them as text). Accept both rather than assuming one shape.
double? _parseAmount(dynamic value) {
  if (value == null) return null;
  return double.tryParse('$value');
}

String _money(double? amount) =>
    amount == null ? '—' : '₹${amount.toStringAsFixed(2)}';

// ─────────────────────────────────────────────────────────────────────────────
// Status (own enum — Regularization/Permission have no Partially Approved)
// ─────────────────────────────────────────────────────────────────────────────

enum ClaimStatus { pending, approved, partiallyApproved, rejected, cancelled }

extension ClaimStatusX on ClaimStatus {
  static ClaimStatus fromApi(String? raw) => switch (raw?.toUpperCase()) {
        'APPROVED' => ClaimStatus.approved,
        'PARTIALLY_APPROVED' => ClaimStatus.partiallyApproved,
        'REJECTED' => ClaimStatus.rejected,
        'CANCELLED' => ClaimStatus.cancelled,
        _ => ClaimStatus.pending,
      };

  String get label => switch (this) {
        ClaimStatus.pending => 'Pending',
        ClaimStatus.approved => 'Approved',
        ClaimStatus.partiallyApproved => 'Partially Approved',
        ClaimStatus.rejected => 'Rejected',
        ClaimStatus.cancelled => 'Cancelled',
      };

  Color get fg => switch (this) {
        ClaimStatus.pending => const Color(0xFFB45309),
        ClaimStatus.approved => AppColors.primary,
        ClaimStatus.partiallyApproved => const Color(0xFF2563EB),
        ClaimStatus.rejected => const Color(0xFFDC2626),
        ClaimStatus.cancelled => const Color(0xFF64748B),
      };

  Color get bg => switch (this) {
        ClaimStatus.pending => const Color(0xFFFEF3C7),
        ClaimStatus.approved => const Color(0xFFDCFCE7),
        ClaimStatus.partiallyApproved => const Color(0xFFDBEAFE),
        ClaimStatus.rejected => const Color(0xFFFEE2E2),
        ClaimStatus.cancelled => const Color(0xFFF1F5F9),
      };
}

enum ClaimLineStatus { pending, approved, rejected }

ClaimLineStatus _lineStatusFromApi(String? raw) => switch (raw?.toUpperCase()) {
      'APPROVED' => ClaimLineStatus.approved,
      'REJECTED' => ClaimLineStatus.rejected,
      _ => ClaimLineStatus.pending,
    };

// ─────────────────────────────────────────────────────────────────────────────
// Models (section 5.1 — the list object IS the detail, no separate call)
// ─────────────────────────────────────────────────────────────────────────────

class ClaimAttachment {
  final String id;
  final String fileName;
  final String? mimeType;
  final int? fileSize;
  final bool isKmProof;

  const ClaimAttachment({
    required this.id,
    required this.fileName,
    this.mimeType,
    this.fileSize,
    this.isKmProof = false,
  });

  factory ClaimAttachment.fromJson(Map<String, dynamic> json) => ClaimAttachment(
        id: json['id']?.toString() ?? '',
        fileName: json['fileName']?.toString() ?? 'Document',
        mimeType: json['mimeType']?.toString(),
        fileSize: (json['fileSize'] as num?)?.toInt(),
        isKmProof: json['isKmProof'] == true,
      );
}

class ClaimLine {
  final String id;
  final ClaimLineStatus status;
  final String fromYmd;
  final String toYmd;
  final double? amount;
  final double? approvedAmount;
  final String? amountChangeReason;
  final String? description;
  final String claimTypeName;
  final bool isFuelClaim;
  final String? fuelType;
  final double? ratePerKm;
  final double? trackedKm;
  final double? extraKm;
  final double? distanceKm;
  final bool manualKm;
  final String? extraKmReason;
  final double? rejectedExtraKm;
  final String? extraKmRejectReason;
  final String? rejectReason;
  final bool exceedsLimit;
  final int leaveDaysInRange;
  final List<dynamic> leaveDays;
  final List<ClaimAttachment> attachments;

  const ClaimLine({
    required this.id,
    required this.status,
    required this.fromYmd,
    required this.toYmd,
    this.amount,
    this.approvedAmount,
    this.amountChangeReason,
    this.description,
    required this.claimTypeName,
    this.isFuelClaim = false,
    this.fuelType,
    this.ratePerKm,
    this.trackedKm,
    this.extraKm,
    this.distanceKm,
    this.manualKm = false,
    this.extraKmReason,
    this.rejectedExtraKm,
    this.extraKmRejectReason,
    this.rejectReason,
    this.exceedsLimit = false,
    this.leaveDaysInRange = 0,
    this.leaveDays = const [],
    this.attachments = const [],
  });

  /// Payable for a line that is not rejected (guide 5.1): the approver's own
  /// amount when they allowed less, otherwise the raised amount.
  double? get payable => status == ClaimLineStatus.rejected ? 0 : (approvedAmount ?? amount);

  factory ClaimLine.fromJson(Map<String, dynamic> json) {
    final claimType = json['claimType'];
    return ClaimLine(
      id: json['id']?.toString() ?? '',
      status: _lineStatusFromApi(json['status']?.toString()),
      fromYmd: json['fromYmd']?.toString() ?? '',
      toYmd: json['toYmd']?.toString() ?? '',
      amount: _parseAmount(json['amount']),
      approvedAmount: _parseAmount(json['approvedAmount']),
      amountChangeReason: json['amountChangeReason']?.toString(),
      description: json['description']?.toString(),
      claimTypeName: claimType is Map
          ? (claimType['claimType']?.toString() ?? 'Claim')
          : 'Claim',
      isFuelClaim: claimType is Map && claimType['isFuelClaim'] == true,
      fuelType: json['fuelType']?.toString(),
      ratePerKm: _parseAmount(json['ratePerKm']),
      trackedKm: _parseAmount(json['trackedKm']),
      extraKm: _parseAmount(json['extraKm']),
      distanceKm: _parseAmount(json['distanceKm']),
      manualKm: json['manualKm'] == true,
      extraKmReason: json['extraKmReason']?.toString(),
      rejectedExtraKm: _parseAmount(json['rejectedExtraKm']),
      extraKmRejectReason: json['extraKmRejectReason']?.toString(),
      rejectReason: json['rejectReason']?.toString(),
      exceedsLimit: json['exceedsLimit'] == true,
      leaveDaysInRange: (json['leaveDaysInRange'] as num?)?.toInt() ?? 0,
      leaveDays: (json['leaveDays'] as List?) ?? const [],
      attachments: (json['attachments'] as List?)
              ?.whereType<Map>()
              .map((e) => ClaimAttachment.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          const [],
    );
  }
}

class ClaimItem {
  final String id;
  final String claimNumber;
  final ClaimStatus status;
  final double? totalAmount;
  final double? approvedAmount;
  final String? remarks;
  final String? decisionRemarks;
  final DateTime? appliedAt;
  final DateTime? decidedAt;
  final bool editable;
  final String? stageName;
  final int? stageNumber;
  final int? totalStages;
  final bool canAct;
  final String? appliedById;
  final String? employeeId;
  final String? employeeName;
  final List<ClaimLine> lines;

  const ClaimItem({
    required this.id,
    required this.claimNumber,
    required this.status,
    this.totalAmount,
    this.approvedAmount,
    this.remarks,
    this.decisionRemarks,
    this.appliedAt,
    this.decidedAt,
    this.editable = false,
    this.stageName,
    this.stageNumber,
    this.totalStages,
    this.canAct = false,
    this.appliedById,
    this.employeeId,
    this.employeeName,
    this.lines = const [],
  });

  /// Flags shown on an approval queue card (guide 6.1).
  bool get hasOverLimitLine => lines.any((l) => l.exceedsLimit);
  bool get hasAddedKm => lines.any((l) => (l.extraKm ?? 0) > 0);
  bool get hasLeaveDays => lines.any((l) => l.leaveDays.isNotEmpty || l.leaveDaysInRange > 0);

  factory ClaimItem.fromJson(Map<String, dynamic> json) {
    final approval = json['approval'];
    final employee = json['employee'];
    return ClaimItem(
      id: json['id']?.toString() ?? '',
      claimNumber: json['claimNumber']?.toString() ?? '',
      status: ClaimStatusX.fromApi(json['status']?.toString()),
      totalAmount: _parseAmount(json['totalAmount']),
      approvedAmount: _parseAmount(json['approvedAmount']),
      remarks: json['remarks']?.toString(),
      decisionRemarks: json['decisionRemarks']?.toString(),
      appliedAt: DateTime.tryParse(json['appliedAt']?.toString() ?? '')?.toLocal(),
      decidedAt: DateTime.tryParse(json['decidedAt']?.toString() ?? '')?.toLocal(),
      editable: json['editable'] == true,
      stageName: approval is Map ? approval['stageName']?.toString() : null,
      stageNumber: approval is Map ? (approval['stageNumber'] as num?)?.toInt() : null,
      totalStages: approval is Map ? (approval['totalStages'] as num?)?.toInt() : null,
      canAct: approval is Map && approval['canAct'] == true,
      appliedById: json['appliedById']?.toString(),
      employeeId: employee is Map ? employee['id']?.toString() : null,
      employeeName: employee is Map
          ? '${employee['firstName'] ?? ''} ${employee['lastName'] ?? ''}'.trim()
          : null,
      lines: (json['items'] as List?)
              ?.whereType<Map>()
              .map((e) => ClaimLine.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          const [],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Apply Claim — step 4 of the guide's build order: normal (non-fuel) claim
// types only. Fuel claims (step 5 — tracked km, server-computed amount) are
// not yet wired: the claim-type picker below filters `isFuelClaim` out until
// that step lands, rather than showing a half-built fuel form.
// ─────────────────────────────────────────────────────────────────────────────

const _boxDecoration = BoxDecoration(
  color: Colors.white,
  borderRadius: BorderRadius.all(Radius.circular(12)),
  border: Border.fromBorderSide(BorderSide(color: _border)),
);

Widget _fieldLabel(String text) => Padding(
      padding: EdgeInsets.only(bottom: 6.h),
      child: Text(text, style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w700, color: _navy)),
    );

class _LineFile {
  _LineFile({required this.fileKey, required this.fileName, this.uploading = false});
  String fileKey;
  String fileName;
  bool uploading;
}

class _LineDraft {
  String? claimTypeId;
  Map<String, dynamic>? claimType;
  DateTime? fromDate;
  DateTime? toDate;
  final TextEditingController amountCtrl = TextEditingController();
  final TextEditingController descriptionCtrl = TextEditingController();
  final List<_LineFile> files = [];
  Map<String, dynamic>? blockedDates;
  List<String> errors = const [];
  List<String> warnings = const [];

  // Fuel (guide 2.2 / 4.2/4.3's fuel-only fields).
  String? fuelTypeId;
  Map<String, dynamic>? fuelType;
  final TextEditingController distanceKmCtrl = TextEditingController(); // autoTrackingKm: false only
  bool showExtraKm = false; // "Add missing km" — autoTrackingKm: true only
  final TextEditingController extraKmCtrl = TextEditingController();
  final TextEditingController extraKmReasonCtrl = TextEditingController();
  final List<_LineFile> extraKmFiles = [];
  /// The most recent check (4.2) evaluation for this line — fuel amount,
  /// rate, tracked-km day table and leave chips all come from here, never
  /// computed on the phone.
  Map<String, dynamic>? eval;

  bool get isFuel => claimType?['isFuelClaim'] == true;
  bool get isManualKm => isFuel && claimType?['autoTrackingKm'] == false;
  bool get isDateRange => claimType?['dateRange'] != false;
  bool get documentRequired => claimType?['documentRequired'] == true;
  double? get amountLimit => (claimType?['amountLimit'] as num?)?.toDouble();

  double? get computedAmount => _parseAmount(eval?['computedAmount']);
  double? get ratePerKm => _parseAmount(eval?['ratePerKm']) ?? _parseAmount(fuelType?['ratePerKm']);
  double? get trackedKm => _parseAmount(eval?['trackedKm']);
  List<dynamic> get trackedDays => (eval?['trackedDays'] as List?) ?? const [];
  List<dynamic> get leaveDays => (eval?['leaveDays'] as List?) ?? const [];

  double get amount => isFuel ? (computedAmount ?? 0) : (double.tryParse(amountCtrl.text.trim()) ?? 0);

  bool get _extraKmSatisfied =>
      !showExtraKm || ((double.tryParse(extraKmCtrl.text.trim()) ?? 0) > 0 && extraKmFiles.isNotEmpty);

  bool get isComplete {
    if (claimTypeId == null || fromDate == null || toDate == null) return false;
    if (!isFuel) return amount > 0 && (!documentRequired || files.isNotEmpty);
    if (fuelTypeId == null) return false;
    if (isManualKm) {
      final km = double.tryParse(distanceKmCtrl.text.trim()) ?? 0;
      return km > 0 && (!documentRequired || files.isNotEmpty);
    }
    // Tracked km: needs at least one check back (so the server-computed
    // amount is known) and, if "Add missing km" is on, a reason + proof.
    return eval != null && _extraKmSatisfied && (!documentRequired || files.isNotEmpty);
  }

  void dispose() {
    amountCtrl.dispose();
    descriptionCtrl.dispose();
    distanceKmCtrl.dispose();
    extraKmCtrl.dispose();
    extraKmReasonCtrl.dispose();
  }
}

class ApplyClaimPage extends StatefulWidget {
  const ApplyClaimPage({super.key, this.editId});

  /// Set to edit an existing (still-pending, not-yet-acted-on) claim instead
  /// of creating a new one (guide 5.3, phase 2).
  final String? editId;

  @override
  State<ApplyClaimPage> createState() => _ApplyClaimPageState();
}

class _ApplyClaimPageState extends State<ApplyClaimPage> {
  final _remarksCtrl = TextEditingController();
  final _lines = <_LineDraft>[_LineDraft()];

  bool _loadingTypes = true;
  String? _loadError;
  List<Map<String, dynamic>> _claimTypes = const [];
  List<Map<String, dynamic>> _fuelTypes = const [];
  String? _fuelWindowHint;

  bool _submitting = false;
  bool _checking = false;
  Timer? _debounce;
  int _checkSeq = 0;

  bool get _isEditing => widget.editId != null;

  // Apply for another employee (guide 3.6, 1.1): default HIDDEN, unlike the
  // view/add ticks elsewhere in Claim Management — only shown when the user
  // holds `edit` on /dashboard/hr/claim/apply or `approve` on
  // /dashboard/hr/claim/approval (Admin always bypasses). Confirmed against
  // the web's own `canActorApplyForEmployee()` (app/lib/permissions/guards.ts).
  bool _canApplyForOthers = false;
  String? _selectedEmployeeId; // null = myself
  String? _selectedEmployeeName;
  bool _employeeLocked = false; // true while editing — the employee can't be changed (5.3)

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _remarksCtrl.dispose();
    for (final line in _lines) {
      line.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loadingTypes = true;
      _loadError = null;
    });
    // Fuel km is read from Live Tracking on the server; a fuel claim raised
    // right after a busy day needs today's pings uploaded first (guide 8.6).
    await TrackingService.flushNow();
    try {
      final results = await Future.wait([
        HrApiService.claimTypes(),
        HrApiService.fuelTypes(),
        HrApiService.fuelClaimConfig(),
        _checkCanApplyForOthers(),
        if (_isEditing) HrApiService.getClaim(widget.editId!),
      ]);
      if (!mounted) return;
      final types = (results[0] as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .where((t) => t['isActive'] == true)
          .toList();
      final fuelTypes = (results[1] as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .where((t) => t['isActive'] == true)
          .toList();
      final config = results[2] as Map<String, dynamic>;
      final canApplyForOthers = results[3] as bool;
      final edit = _isEditing ? results[4] as Map<String, dynamic> : null;

      if (edit != null) {
        _employeeLocked = true;
        _selectedEmployeeId = edit['employeeId']?.toString();
        _selectedEmployeeName = edit['employeeName']?.toString();
        _remarksCtrl.text = edit['remarks']?.toString() ?? '';
        final lines = (edit['lines'] as List?)?.whereType<Map>().toList() ?? const [];
        if (lines.isNotEmpty) {
          for (final old in _lines) {
            old.dispose();
          }
          _lines.clear();
          for (final rawLine in lines) {
            final line = _LineDraft();
            final claimTypeId = rawLine['claimTypeId']?.toString();
            line.claimTypeId = claimTypeId;
            line.claimType = types.firstWhere(
              (t) => t['id']?.toString() == claimTypeId,
              orElse: () => const {},
            );
            if (line.claimType!.isEmpty) line.claimType = null;
            final fuelTypeId = rawLine['fuelTypeId']?.toString();
            if (fuelTypeId != null) {
              line.fuelTypeId = fuelTypeId;
              line.fuelType = fuelTypes.firstWhere(
                (t) => t['id']?.toString() == fuelTypeId,
                orElse: () => const {},
              );
              if (line.fuelType!.isEmpty) line.fuelType = null;
            }
            line.fromDate = DateTime.tryParse(rawLine['fromDate']?.toString() ?? '');
            line.toDate = DateTime.tryParse(rawLine['toDate']?.toString() ?? '');
            if (!line.isFuel) {
              line.amountCtrl.text = rawLine['amount']?.toString() ?? '';
            } else if (line.isManualKm) {
              line.distanceKmCtrl.text = rawLine['distanceKm']?.toString() ?? '';
            } else {
              final extraKm = _parseAmount(rawLine['extraKm']);
              if (extraKm != null && extraKm > 0) {
                line.showExtraKm = true;
                line.extraKmCtrl.text = '$extraKm';
                line.extraKmReasonCtrl.text = rawLine['extraKmReason']?.toString() ?? '';
              }
            }
            line.descriptionCtrl.text = rawLine['description']?.toString() ?? '';
            final attachments = (rawLine['attachments'] as List?)?.whereType<Map>() ?? const [];
            for (final a in attachments) {
              final file = _LineFile(
                fileKey: a['fileKey']?.toString() ?? '',
                fileName: a['fileName']?.toString() ?? 'Document',
              );
              if (a['isKmProof'] == true) {
                line.extraKmFiles.add(file);
              } else {
                line.files.add(file);
              }
            }
            _lines.add(line);
          }
        }
      }

      setState(() {
        _claimTypes = types;
        _fuelTypes = fuelTypes;
        _fuelWindowHint = _buildFuelWindowHint(config);
        _canApplyForOthers = canApplyForOthers;
        _loadingTypes = false;
      });
      if (_isEditing) {
        // Blocked dates need claimId to not clash with itself (3.4); fetch
        // each line's once reference data (and the line itself) is ready.
        for (final line in _lines) {
          if (line.claimTypeId != null) _refreshBlockedDates(line);
        }
        _scheduleCheck();
      }
    } on HrApiException catch (e) {
      if (mounted) setState(() { _loadError = e.message; _loadingTypes = false; });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadError = _isEditing ? 'Could not load this claim.' : 'Could not load claim types.';
          _loadingTypes = false;
        });
      }
    }
  }

  /// mobile-app-corrections.pdf, correction 8.1: apply-for-others is now
  /// gated on its own `applyForOthers` tick — the apply page's Edit tick
  /// and the approval page's Approve tick no longer grant it.
  Future<bool> _checkCanApplyForOthers() =>
      PageAccess.hasExtra(PagePaths.claimApply, 'applyForOthers');

  Future<void> _refreshBlockedDates(_LineDraft line) async {
    if (line.claimTypeId == null) return;
    try {
      final blocked = await HrApiService.claimBlockedDates(
        line.claimTypeId!,
        employeeId: _selectedEmployeeId,
        claimId: widget.editId,
      );
      if (mounted) setState(() => line.blockedDates = blocked);
    } catch (_) {
      // The date picker still works without the block list; the server
      // enforces the rule regardless (check/submit will surface it).
    }
  }

  /// Hint text only (guide 3.3) — the date picker itself is driven by the
  /// server's blocked-dates response (3.4), not this.
  String? _buildFuelWindowHint(Map<String, dynamic> config) {
    switch (config['claimWindow']?.toString()) {
      case 'WEEKLY':
        return 'Fuel claims are limited to the current week.';
      case 'LAST_N_DAYS':
        final days = (config['windowDays'] as num?)?.toInt();
        return days == null ? null : 'Fuel claims are limited to the last $days day(s).';
      default:
        return null;
    }
  }

  double get _total => _lines.fold(0, (sum, l) => sum + l.amount);

  bool get _canSubmit =>
      !_submitting &&
      !_checking &&
      !_lines.any((l) => l.files.any((f) => f.uploading) || l.extraKmFiles.any((f) => f.uploading)) &&
      _lines.isNotEmpty &&
      _lines.every((l) => l.isComplete && l.errors.isEmpty);

  void _scheduleCheck() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 500), _runCheck);
  }

  Future<void> _runCheck() async {
    final seq = ++_checkSeq;
    final payloadLines = _lines.map((l) {
      final addingKm = l.isFuel && !l.isManualKm && l.showExtraKm;
      return {
        'claimTypeId': l.claimTypeId,
        'fuelTypeId': l.isFuel ? l.fuelTypeId : null,
        'fromDate': l.fromDate == null ? null : _ymd(l.fromDate!),
        'toDate': l.toDate == null ? null : _ymd(l.toDate!),
        'amount': l.isFuel ? 0 : l.amount,
        'distanceKm': l.isManualKm ? double.tryParse(l.distanceKmCtrl.text.trim()) : null,
        'extraKm': addingKm ? double.tryParse(l.extraKmCtrl.text.trim()) : null,
        'extraKmReason': addingKm ? l.extraKmReasonCtrl.text.trim() : null,
        'attachmentCount': l.files.length,
        'extraKmAttachmentCount': addingKm ? l.extraKmFiles.length : 0,
      };
    }).toList();
    if (payloadLines.every((l) => l['claimTypeId'] == null)) return;
    setState(() => _checking = true);
    try {
      final results = await HrApiService.checkClaim(
        payloadLines,
        employeeId: _selectedEmployeeId,
        claimId: widget.editId,
      );
      if (!mounted || seq != _checkSeq) return;
      setState(() {
        for (var i = 0; i < _lines.length && i < results.length; i++) {
          final eval = results[i];
          if (eval is! Map) continue;
          _lines[i].errors = (eval['errors'] as List?)?.map((e) => '$e').toList() ?? const [];
          _lines[i].warnings = (eval['warnings'] as List?)?.map((e) => '$e').toList() ?? const [];
          _lines[i].eval = Map<String, dynamic>.from(eval);
        }
        _checking = false;
      });
    } catch (_) {
      if (mounted && seq == _checkSeq) setState(() => _checking = false);
    }
  }

  String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  void _addLine() {
    if (_lines.length >= 50) return;
    setState(() => _lines.add(_LineDraft()));
  }

  void _removeLine(int index) {
    setState(() {
      _lines[index].dispose();
      _lines.removeAt(index);
    });
    _scheduleCheck();
  }

  Future<void> _pickClaimType(_LineDraft line, String? typeId) async {
    final type = _claimTypes.firstWhere(
      (t) => t['id']?.toString() == typeId,
      orElse: () => const {},
    );
    setState(() {
      line.claimTypeId = typeId;
      line.claimType = type.isEmpty ? null : type;
      line.fromDate = null;
      line.toDate = null;
      line.blockedDates = null;
      line.eval = null;
      line.fuelTypeId = null;
      line.fuelType = null;
      line.showExtraKm = false;
      line.distanceKmCtrl.clear();
      line.extraKmCtrl.clear();
      line.extraKmReasonCtrl.clear();
      line.extraKmFiles.clear();
    });
    if (typeId == null) return;
    await _refreshBlockedDates(line);
    _scheduleCheck();
  }

  void _pickFuelType(_LineDraft line, String? fuelTypeId) {
    final fuelType = _fuelTypes.firstWhere(
      (t) => t['id']?.toString() == fuelTypeId,
      orElse: () => const {},
    );
    setState(() {
      line.fuelTypeId = fuelTypeId;
      line.fuelType = fuelType.isEmpty ? null : fuelType;
    });
    _scheduleCheck();
  }

  void _toggleExtraKm(_LineDraft line, bool value) {
    setState(() {
      line.showExtraKm = value;
      if (!value) {
        line.extraKmCtrl.clear();
        line.extraKmReasonCtrl.clear();
        line.extraKmFiles.clear();
      }
    });
    _scheduleCheck();
  }

  bool _pickingEmployee = false;

  Future<void> _pickEmployee() async {
    // Opening the sheet awaited an API call first, so a second tap while it
    // was still in flight (no visible feedback yet) opened a second sheet.
    // Guard re-entry, and show the sheet immediately with its own loading
    // state instead of waiting on the network before it even appears.
    if (_pickingEmployee) return;
    _pickingEmployee = true;

    List<Map<String, dynamic>> employees = const [];
    bool loading = true;
    String? error;
    void Function(void Function())? sheetSetState;

    unawaited(() async {
      try {
        final raw = await HrApiService.applyForOthersEmployees();
        final prefs = await SharedPreferences.getInstance();
        final selfId = prefs.getString('userId');
        employees = raw
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            // The signed-in user is already covered by "Myself" above —
            // don't show them a second time in the Other Employee list.
            .where((e) => e['id']?.toString() != selfId)
            .toList();
      } on HrApiException catch (e) {
        error = e.message;
      } catch (_) {
        error = 'Could not load employees.';
      }
      loading = false;
      sheetSetState?.call(() {});
    }());

    final picked = await showModalBottomSheet<Map<String, dynamic>?>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        var query = '';
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            sheetSetState = setSheetState;
            final filtered = query.isEmpty
                ? employees
                : employees.where((e) {
                    final name = '${e['firstName'] ?? ''} ${e['lastName'] ?? ''}'.toLowerCase();
                    final code = (e['employeeId']?.toString() ?? '').toLowerCase();
                    return name.contains(query.toLowerCase()) || code.contains(query.toLowerCase());
                  }).toList();
            return SafeArea(
              child: Padding(
                padding: EdgeInsets.only(
                  left: 16.w,
                  right: 16.w,
                  top: 16.h,
                  bottom: MediaQuery.of(ctx).viewInsets.bottom + 16.h,
                ),
                child: SizedBox(
                  height: 500.h,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Select employee', style: TextStyle(fontSize: 15.sp, fontWeight: FontWeight.w800, color: _navy)),
                      SizedBox(height: 10.h),
                      Container(
                        decoration: _boxDecoration,
                        child: TextField(
                          onChanged: (v) => setSheetState(() => query = v),
                          decoration: InputDecoration(
                            hintText: 'Search name or employee id',
                            prefixIcon: const Icon(Icons.search),
                            border: InputBorder.none,
                            contentPadding: EdgeInsets.all(12.w),
                          ),
                        ),
                      ),
                      SizedBox(height: 10.h),
                      Expanded(
                        child: loading
                            ? Center(child: CircularProgressIndicator(color: _green))
                            : error != null
                                ? Center(child: Text(error!, style: TextStyle(color: _muted)))
                                : ListView(
                                    children: [
                                      ListTile(
                                        leading: Icon(Icons.person_rounded, color: _green),
                                        title: const Text('Myself'),
                                        onTap: () => Navigator.of(ctx).pop(<String, dynamic>{}),
                                      ),
                                      for (final e in filtered)
                                        ListTile(
                                          leading: Icon(Icons.person_outline_rounded, color: _green),
                                          title: Text('${e['firstName'] ?? ''} ${e['lastName'] ?? ''}'.trim()),
                                          subtitle: Text(e['employeeId']?.toString() ?? ''),
                                          onTap: () => Navigator.of(ctx).pop(e),
                                        ),
                                    ],
                                  ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
    _pickingEmployee = false;
    if (picked == null) return;
    final newId = picked.isEmpty ? null : picked['id']?.toString();
    if (newId == _selectedEmployeeId) return;
    // Switching employee clears files and dates on every line (guide 7.2).
    setState(() {
      _selectedEmployeeId = newId;
      _selectedEmployeeName = picked.isEmpty
          ? null
          : '${picked['firstName'] ?? ''} ${picked['lastName'] ?? ''}'.trim();
      for (final line in _lines) {
        line.fromDate = null;
        line.toDate = null;
        line.blockedDates = null;
        line.eval = null;
        line.files.clear();
        line.extraKmFiles.clear();
      }
    });
    _scheduleCheck();
  }

  bool _isBlocked(_LineDraft line, DateTime day) {
    final blocked = line.blockedDates;
    if (blocked == null) return false;
    final minYmd = blocked['minYmd']?.toString();
    final maxYmd = blocked['maxYmd']?.toString();
    final ymd = _ymd(day);
    if (minYmd != null && ymd.compareTo(minYmd) < 0) return true;
    if (maxYmd != null && ymd.compareTo(maxYmd) > 0) return true;
    final days = blocked['days'];
    if (days is Map && days.containsKey(ymd)) return true;
    return false;
  }

  Future<void> _pickDate(_LineDraft line, {required bool isFrom}) async {
    final blocked = line.blockedDates;
    final maxYmd = blocked?['maxYmd']?.toString();
    final lastDate = maxYmd != null ? (DateTime.tryParse(maxYmd) ?? DateTime.now().add(const Duration(days: 365))) : DateTime.now().add(const Duration(days: 365));
    final firstDate = DateTime.now().subtract(const Duration(days: 365));
    final initial = (isFrom ? line.fromDate : line.toDate) ??
        (isFrom ? line.fromDate ?? DateTime.now() : line.fromDate ?? DateTime.now());
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isBefore(firstDate) || initial.isAfter(lastDate) ? DateTime.now() : initial,
      firstDate: firstDate,
      lastDate: lastDate,
      selectableDayPredicate: (day) => !_isBlocked(line, day),
      helpText: isFrom ? 'Select the start date' : 'Select the end date',
    );
    if (picked == null) return;
    setState(() {
      if (isFrom) {
        line.fromDate = picked;
        if (!line.isDateRange || line.toDate == null || line.toDate!.isBefore(picked)) {
          line.toDate = picked;
        }
      } else {
        line.toDate = picked;
      }
    });
    _scheduleCheck();
  }

  Future<void> _pickFile(_LineDraft line, {List<_LineFile>? into}) async {
    final target = into ?? line.files;
    if (target.length >= 10) {
      _toast('Up to 10 files per line.', error: true);
      return;
    }
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Wrap(
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Camera'),
              onTap: () => Navigator.of(ctx).pop('camera'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Gallery'),
              onTap: () => Navigator.of(ctx).pop('gallery'),
            ),
            ListTile(
              leading: const Icon(Icons.insert_drive_file_outlined),
              title: const Text('PDF / JPG / PNG file'),
              onTap: () => Navigator.of(ctx).pop('file'),
            ),
          ],
        ),
      ),
    );
    if (choice == null) return;

    Uint8List? bytes;
    String? filename;
    if (choice == 'file') {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png'],
        withData: true,
      );
      final picked = result?.files.single;
      if (picked == null) return;
      bytes = picked.bytes;
      if (bytes == null && picked.path != null) {
        final file = io.File(picked.path!);
        if (await file.exists()) bytes = await file.readAsBytes();
      }
      filename = picked.name;
    } else {
      final picked = await ImagePicker().pickImage(
        source: choice == 'camera' ? ImageSource.camera : ImageSource.gallery,
        maxWidth: 1920,
        maxHeight: 1920,
        imageQuality: 80,
      );
      if (picked == null) return;
      bytes = await picked.readAsBytes();
      filename = picked.name.toLowerCase().endsWith('.heic')
          ? '${picked.name.substring(0, picked.name.length - 5)}.jpg'
          : picked.name;
    }
    if (bytes == null) return;
    if (bytes.length > 5 * 1024 * 1024) {
      _toast('Each file must be 5 MB or smaller', error: true);
      return;
    }

    final placeholder = _LineFile(fileKey: '', fileName: filename, uploading: true);
    setState(() => target.add(placeholder));
    try {
      final result = await HrApiService.uploadClaimProof(bytes, filename);
      if (!mounted) return;
      setState(() {
        placeholder.fileKey = result['fileKey']?.toString() ?? '';
        placeholder.fileName = result['fileName']?.toString() ?? filename!;
        placeholder.uploading = false;
      });
      _scheduleCheck();
    } on HrApiException catch (e) {
      if (mounted) {
        setState(() => target.remove(placeholder));
        _toast(e.message, error: true);
      }
    } catch (_) {
      if (mounted) {
        setState(() => target.remove(placeholder));
        _toast('Upload failed. Please try again.', error: true);
      }
    }
  }

  void _removeFile(List<_LineFile> target, _LineFile file) {
    setState(() => target.remove(file));
    _scheduleCheck();
  }

  void _toast(String text, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: error ? const Color(0xFFDC2626) : _green,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _submit() async {
    if (!_canSubmit) return;
    setState(() => _submitting = true);
    final payload = {
      'employeeId': _selectedEmployeeId,
      'remarks': _remarksCtrl.text.trim(),
      'lines': _lines.map((l) {
        final addingKm = l.isFuel && !l.isManualKm && l.showExtraKm;
        return {
          'claimTypeId': l.claimTypeId,
          if (l.isFuel) 'fuelTypeId': l.fuelTypeId,
          'fromDate': _ymd(l.fromDate!),
          'toDate': _ymd(l.toDate!),
          // Fuel amount is computed and saved by the server; 0 is ignored.
          'amount': l.isFuel ? 0 : l.amount,
          // autoTrackingKm: true reads km from Live Tracking — never send
          // distanceKm then, per guide 4.3.
          if (l.isManualKm) 'distanceKm': double.tryParse(l.distanceKmCtrl.text.trim()),
          if (l.isFuel && !l.isManualKm) 'extraKm': addingKm ? double.tryParse(l.extraKmCtrl.text.trim()) : null,
          if (l.isFuel && !l.isManualKm) 'extraKmReason': addingKm ? l.extraKmReasonCtrl.text.trim() : null,
          if (l.isFuel && !l.isManualKm)
            'extraKmAttachments': addingKm
                ? l.extraKmFiles
                    .where((f) => f.fileKey.isNotEmpty)
                    .map((f) => {'fileKey': f.fileKey, 'fileName': f.fileName})
                    .toList()
                : <Map<String, String>>[],
          'description': l.descriptionCtrl.text.trim(),
          'attachments': l.files
              .where((f) => f.fileKey.isNotEmpty)
              .map((f) => {'fileKey': f.fileKey, 'fileName': f.fileName})
              .toList(),
        };
      }).toList(),
    };
    try {
      final result = _isEditing
          ? await HrApiService.editClaim(widget.editId!, payload)
          : await HrApiService.applyClaim(payload);
      if (!mounted) return;
      final message = result['message']?.toString() ?? (_isEditing ? 'Claim updated' : 'Claim submitted');
      if (_isEditing) {
        // Line ids change after an edit (guide 5.3) — tell the caller
        // (My Claims / claim details) to reload rather than trying to
        // merge the response back into what it already has.
        Navigator.of(context).pop(true);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message), backgroundColor: _green, behavior: SnackBarBehavior.floating),
        );
      } else {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const MyClaimsPage()),
        );
        // Posted after the route swap so it survives the navigation.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(message), backgroundColor: _green, behavior: SnackBarBehavior.floating),
          );
        });
      }
    } on HrApiException catch (e) {
      if (!mounted) return;
      final data = e.data;
      if (data is List) {
        setState(() {
          for (var i = 0; i < _lines.length && i < data.length; i++) {
            final eval = data[i];
            if (eval is Map) {
              _lines[i].errors = (eval['errors'] as List?)?.map((x) => '$x').toList() ?? const [];
              _lines[i].warnings = (eval['warnings'] as List?)?.map((x) => '$x').toList() ?? const [];
              _lines[i].eval = Map<String, dynamic>.from(eval);
            }
          }
        });
      }
      _toast(e.message, error: true);
    } catch (_) {
      _toast('Could not submit the claim. Please try again.', error: true);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      appBar: _claimAppBar(
        context,
        _isEditing ? 'Edit Claim' : 'Apply Claim',
        actions: _isEditing
            ? null
            : [
          TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const MyClaimsPage()),
            ),
            child: Text(
              'My Requests',
              style: TextStyle(color: _green, fontWeight: FontWeight.w700, fontSize: 13.sp),
            ),
          ),
        ],
      ),
      body: _loadingTypes
          ? Center(child: CircularProgressIndicator(color: _green))
          : _loadError != null
              ? Center(
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 32.w),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.cloud_off_rounded, size: 44.sp, color: const Color(0xFFCBD5E1)),
                        SizedBox(height: 10.h),
                        Text(_loadError!, textAlign: TextAlign.center, style: TextStyle(fontSize: 13.sp, color: _muted)),
                        TextButton(onPressed: _load, child: const Text('Retry')),
                      ],
                    ),
                  ),
                )
              : GestureDetector(
                  onTap: () => FocusScope.of(context).unfocus(),
                  child: ListView(
                    padding: EdgeInsets.fromLTRB(16.w, 14.h, 16.w, 28.h),
                    children: [
                      Container(
                        padding: EdgeInsets.all(12.w),
                        decoration: BoxDecoration(color: AppColors.primaryTint, borderRadius: BorderRadius.circular(12.r)),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.info_outline_rounded, color: _green, size: 18.sp),
                            SizedBox(width: 8.w),
                            Expanded(
                              child: Text(
                                'Raise a claim for an expense, e.g. mobile recharge. '
                                'It goes for approval; you can cancel it while it is still pending.',
                                style: TextStyle(fontSize: 11.5.sp, color: const Color(0xFF14532D), height: 1.35),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (_fuelWindowHint != null) ...[
                        SizedBox(height: 8.h),
                        Container(
                          padding: EdgeInsets.all(10.w),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFF8E6),
                            borderRadius: BorderRadius.circular(10.r),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.local_gas_station_rounded, size: 16, color: Color(0xFFE65100)),
                              SizedBox(width: 8.w),
                              Expanded(
                                child: Text(
                                  _fuelWindowHint!,
                                  style: const TextStyle(fontSize: 11, color: Color(0xFFE65100)),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (_canApplyForOthers || _employeeLocked) ...[
                        SizedBox(height: 16.h),
                        _fieldLabel('Employee'),
                        _employeeLocked
                            ? Container(
                                width: double.infinity,
                                padding: EdgeInsets.all(12.w),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFF1F5F9),
                                  borderRadius: BorderRadius.circular(12.r),
                                  border: Border.all(color: _border),
                                ),
                                child: Text(
                                  _selectedEmployeeName ?? 'Myself',
                                  style: TextStyle(fontSize: 13.sp, color: _navy),
                                ),
                              )
                            : InkWell(
                                borderRadius: BorderRadius.circular(12.r),
                                onTap: _pickEmployee,
                                child: Container(
                                  height: 46.h,
                                  padding: EdgeInsets.symmetric(horizontal: 12.w),
                                  decoration: _boxDecoration,
                                  child: Row(
                                    children: [
                                      Icon(Icons.person_outline_rounded, size: 16.sp, color: _green),
                                      SizedBox(width: 8.w),
                                      Expanded(
                                        child: Text(
                                          _selectedEmployeeName ?? 'Myself',
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(fontSize: 12.5.sp, color: _navy, fontWeight: FontWeight.w600),
                                        ),
                                      ),
                                      Icon(Icons.expand_more_rounded, size: 18.sp, color: _muted),
                                    ],
                                  ),
                                ),
                              ),
                      ],
                      SizedBox(height: 16.h),
                      for (var i = 0; i < _lines.length; i++) ...[
                        _lineCard(i),
                        SizedBox(height: 12.h),
                      ],
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: _addLine,
                          icon: Icon(Icons.add_circle_outline, color: _green, size: 18.sp),
                          label: Text('Add line', style: TextStyle(color: _green, fontWeight: FontWeight.w700, fontSize: 13.sp)),
                        ),
                      ),
                      SizedBox(height: 10.h),
                      _fieldLabel('Remarks (optional)'),
                      Container(
                        decoration: _boxDecoration,
                        child: TextField(
                          controller: _remarksCtrl,
                          maxLines: 3,
                          maxLength: 500,
                          textCapitalization: TextCapitalization.sentences,
                          style: TextStyle(fontSize: 13.sp, color: _navy),
                          decoration: InputDecoration(
                            hintText: 'e.g. December first week',
                            hintStyle: TextStyle(fontSize: 12.5.sp, color: _muted),
                            border: InputBorder.none,
                            counterText: '',
                            contentPadding: EdgeInsets.all(12.w),
                          ),
                        ),
                      ),
                      SizedBox(height: 10.h),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('Total', style: TextStyle(fontSize: 13.sp, fontWeight: FontWeight.w700, color: _navy)),
                          Text(_money(_total), style: TextStyle(fontSize: 16.sp, fontWeight: FontWeight.w800, color: _navy)),
                        ],
                      ),
                      SizedBox(height: 18.h),
                      SizedBox(
                        height: 48.h,
                        child: ElevatedButton(
                          onPressed: _canSubmit ? _submit : null,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: _green,
                            disabledBackgroundColor: _green.withValues(alpha: 0.5),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12.r)),
                            elevation: 0,
                          ),
                          child: _submitting
                              ? SizedBox(width: 20.w, height: 20.w, child: const CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white))
                              : Text(_isEditing ? 'Save Changes' : 'Submit Claim', style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w800, color: Colors.white)),
                        ),
                      ),
                    ],
                  ),
                ),
    );
  }

  Widget _lineCard(int index) {
    final line = _lines[index];
    final dateFmt = DateFormat('dd MMM yyyy');
    return Container(
      padding: EdgeInsets.all(14.w),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14.r), border: Border.all(color: _border)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('Line ${index + 1}', style: TextStyle(fontSize: 13.sp, fontWeight: FontWeight.w800, color: _navy)),
              ),
              if (_lines.length > 1)
                IconButton(
                  onPressed: () => _removeLine(index),
                  icon: Icon(Icons.delete_outline_rounded, size: 20.sp, color: const Color(0xFFDC2626)),
                  tooltip: 'Remove line',
                  visualDensity: VisualDensity.compact,
                ),
            ],
          ),
          _fieldLabel('Claim type'),
          SearchableDropdownField<String>(
            label: 'Claim Type',
            placeholder: 'Select claim type',
            value: line.claimTypeId,
            options: _claimTypes
                .map((t) => DropdownOption(
                      value: t['id']?.toString() ?? '',
                      label: t['claimType']?.toString() ?? '',
                    ))
                .toList(),
            onChanged: (v) => _pickClaimType(line, v),
          ),
          if (line.amountLimit != null) ...[
            SizedBox(height: 4.h),
            Text('Limit ₹${line.amountLimit!.toStringAsFixed(0)}/month', style: TextStyle(fontSize: 11.sp, color: _muted)),
          ],
          SizedBox(height: 12.h),
          if (line.isDateRange) ...[
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _fieldLabel('From'),
                      _datePickerTile(line.fromDate, dateFmt, () => _pickDate(line, isFrom: true)),
                    ],
                  ),
                ),
                SizedBox(width: 12.w),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _fieldLabel('To'),
                      _datePickerTile(line.toDate, dateFmt, () => _pickDate(line, isFrom: false)),
                    ],
                  ),
                ),
              ],
            ),
          ] else ...[
            _fieldLabel('Date'),
            _datePickerTile(line.fromDate, dateFmt, () => _pickDate(line, isFrom: true)),
          ],
          if (line.blockedDates?['minReason'] != null) ...[
            SizedBox(height: 6.h),
            Text(
              line.blockedDates!['minReason'].toString(),
              style: TextStyle(fontSize: 10.5.sp, color: _muted),
            ),
          ],
          SizedBox(height: 12.h),
          if (line.isFuel) ...[
            _fieldLabel('Fuel type'),
            SearchableDropdownField<String>(
              label: 'Fuel Type',
              placeholder: 'Select fuel type',
              value: line.fuelTypeId,
              options: _fuelTypes
                  .map((t) => DropdownOption(
                        value: t['id']?.toString() ?? '',
                        label:
                            '${t['fuelType'] ?? ''} · ₹${_parseAmount(t['ratePerKm'])?.toStringAsFixed(2) ?? '-'}/km',
                      ))
                  .toList(),
              onChanged: (v) => _pickFuelType(line, v),
            ),
            SizedBox(height: 12.h),
            if (line.isManualKm) ...[
              _fieldLabel('Distance (km)'),
              Container(
                decoration: _boxDecoration,
                child: TextField(
                  controller: line.distanceKmCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) {
                    setState(() {});
                    _scheduleCheck();
                  },
                  style: TextStyle(fontSize: 13.sp, color: _navy),
                  decoration: InputDecoration(
                    hintText: '0',
                    hintStyle: TextStyle(fontSize: 12.5.sp, color: _muted),
                    border: InputBorder.none,
                    contentPadding: EdgeInsets.all(12.w),
                  ),
                ),
              ),
              SizedBox(height: 12.h),
            ] else ...[
              if (line.trackedDays.isNotEmpty) ...[
                _trackedDaysTable(line),
                SizedBox(height: 10.h),
              ],
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Add missing km',
                      style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w700, color: _navy),
                    ),
                  ),
                  Switch(
                    value: line.showExtraKm,
                    activeThumbColor: _green,
                    onChanged: line.fuelTypeId == null ? null : (v) => _toggleExtraKm(line, v),
                  ),
                ],
              ),
              if (line.showExtraKm) ...[
                _fieldLabel('Missing km'),
                Container(
                  decoration: _boxDecoration,
                  child: TextField(
                    controller: line.extraKmCtrl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (_) {
                      setState(() {});
                      _scheduleCheck();
                    },
                    style: TextStyle(fontSize: 13.sp, color: _navy),
                    decoration: InputDecoration(
                      hintText: '0',
                      hintStyle: TextStyle(fontSize: 12.5.sp, color: _muted),
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.all(12.w),
                    ),
                  ),
                ),
                SizedBox(height: 10.h),
                _fieldLabel('Reason'),
                Container(
                  decoration: _boxDecoration,
                  child: TextField(
                    controller: line.extraKmReasonCtrl,
                    maxLines: 2,
                    maxLength: 500,
                    textCapitalization: TextCapitalization.sentences,
                    onChanged: (_) => _scheduleCheck(),
                    style: TextStyle(fontSize: 13.sp, color: _navy),
                    decoration: InputDecoration(
                      hintText: 'e.g. Phone was off on the return trip',
                      hintStyle: TextStyle(fontSize: 12.5.sp, color: _muted),
                      border: InputBorder.none,
                      counterText: '',
                      contentPadding: EdgeInsets.all(12.w),
                    ),
                  ),
                ),
                SizedBox(height: 10.h),
                _fieldLabel('Proof for missing km'),
                Wrap(
                  spacing: 8.w,
                  runSpacing: 8.h,
                  children: [
                    ...line.extraKmFiles.map((f) => _fileChip(line.extraKmFiles, f)),
                    _addFileButton(() => _pickFile(line, into: line.extraKmFiles)),
                  ],
                ),
                if (line.extraKmFiles.isEmpty) ...[
                  SizedBox(height: 6.h),
                  const Text(
                    'Attach a proof for the added km (photo, map screenshot, bill…)',
                    style: TextStyle(fontSize: 11, color: Color(0xFFDC2626)),
                  ),
                ],
              ],
              SizedBox(height: 10.h),
            ],
            if (line.leaveDays.isNotEmpty) ...[
              _leaveChips(line),
              SizedBox(height: 10.h),
            ],
            _fieldLabel('Amount (₹)'),
            Container(
              width: double.infinity,
              padding: EdgeInsets.all(12.w),
              decoration: BoxDecoration(
                color: const Color(0xFFF1F5F9),
                borderRadius: BorderRadius.circular(12.r),
                border: Border.all(color: _border),
              ),
              child: Text(
                _money(line.computedAmount),
                style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w800, color: _navy),
              ),
            ),
            SizedBox(height: 12.h),
          ] else ...[
            _fieldLabel('Amount (₹)'),
            Container(
              decoration: _boxDecoration,
              child: TextField(
                controller: line.amountCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                onChanged: (_) {
                  setState(() {});
                  _scheduleCheck();
                },
                style: TextStyle(fontSize: 13.sp, color: _navy),
                decoration: InputDecoration(
                  hintText: '0',
                  hintStyle: TextStyle(fontSize: 12.5.sp, color: _muted),
                  border: InputBorder.none,
                  contentPadding: EdgeInsets.all(12.w),
                ),
              ),
            ),
            SizedBox(height: 12.h),
          ],
          _fieldLabel('Description (optional)'),
          Container(
            decoration: _boxDecoration,
            child: TextField(
              controller: line.descriptionCtrl,
              maxLines: 2,
              maxLength: 500,
              textCapitalization: TextCapitalization.sentences,
              style: TextStyle(fontSize: 13.sp, color: _navy),
              decoration: InputDecoration(
                border: InputBorder.none,
                counterText: '',
                contentPadding: EdgeInsets.all(12.w),
              ),
            ),
          ),
          SizedBox(height: 12.h),
          _fieldLabel(line.documentRequired ? 'Documents (required)' : 'Documents (optional)'),
          Wrap(
            spacing: 8.w,
            runSpacing: 8.h,
            children: [
              ...line.files.map((f) => _fileChip(line.files, f)),
              _addFileButton(() => _pickFile(line)),
            ],
          ),
          if (line.errors.isNotEmpty) ...[
            SizedBox(height: 10.h),
            for (final e in line.errors)
              Padding(
                padding: EdgeInsets.only(bottom: 4.h),
                child: Text(e, style: const TextStyle(fontSize: 11.5, color: Color(0xFFDC2626))),
              ),
          ],
          if (line.warnings.isNotEmpty) ...[
            SizedBox(height: line.errors.isEmpty ? 10.h : 0),
            for (final w in line.warnings)
              Padding(
                padding: EdgeInsets.only(top: 4.h),
                child: Text(w, style: const TextStyle(fontSize: 11.5, color: Color(0xFFB45309))),
              ),
          ],
        ],
      ),
    );
  }

  Widget _datePickerTile(DateTime? date, DateFormat fmt, VoidCallback onTap) {
    return InkWell(
      borderRadius: BorderRadius.circular(12.r),
      onTap: onTap,
      child: Container(
        height: 46.h,
        padding: EdgeInsets.symmetric(horizontal: 12.w),
        decoration: _boxDecoration,
        child: Row(
          children: [
            Icon(Icons.calendar_today_rounded, size: 16.sp, color: _green),
            SizedBox(width: 8.w),
            Expanded(
              child: Text(
                date == null ? 'Select' : fmt.format(date),
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5.sp, color: date == null ? _muted : _navy, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _fileChip(List<_LineFile> target, _LineFile file) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 8.h),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(8.r),
        border: Border.all(color: _border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (file.uploading)
            SizedBox(width: 14.w, height: 14.w, child: const CircularProgressIndicator(strokeWidth: 2))
          else
            Icon(Icons.description_outlined, size: 16.sp, color: _green),
          SizedBox(width: 6.w),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 110.w),
            child: Text(
              file.fileName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5.sp, fontWeight: FontWeight.w600, color: _navy),
            ),
          ),
          if (!file.uploading) ...[
            SizedBox(width: 4.w),
            InkWell(
              onTap: () => _removeFile(target, file),
              child: Icon(Icons.close_rounded, size: 14.sp, color: _muted),
            ),
          ],
        ],
      ),
    );
  }

  Widget _addFileButton(VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8.r),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 8.h),
        decoration: BoxDecoration(
          color: AppColors.primaryTint,
          borderRadius: BorderRadius.circular(8.r),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.add_rounded, size: 16.sp, color: _green),
            SizedBox(width: 4.w),
            Text('Add file', style: TextStyle(fontSize: 11.5.sp, fontWeight: FontWeight.w700, color: _green)),
          ],
        ),
      ),
    );
  }

  /// Live Tracking km by day for a fuel line (guide 4.2's `trackedDays`) —
  /// mirrors the web's own `TrackedDaysTable` (date, raw vs counted km, and
  /// why a day didn't count).
  Widget _trackedDaysTable(_LineDraft line) {
    final days = line.trackedDays.whereType<Map>().toList();
    final counted = days.fold<double>(0, (s, d) => s + (_parseAmount(d['km']) ?? 0));
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: _border),
        borderRadius: BorderRadius.circular(10.r),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Container(
            width: double.infinity,
            color: AppColors.primaryTint,
            padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 6.h),
            child: Row(
              children: [
                Icon(Icons.map_outlined, size: 14.sp, color: _green),
                SizedBox(width: 6.w),
                Expanded(
                  child: Text(
                    'Live Tracking km by day',
                    style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.w700, color: _green),
                  ),
                ),
                Text('${days.length} day(s)', style: TextStyle(fontSize: 10.5.sp, color: _muted)),
              ],
            ),
          ),
          for (final d in days) _trackedDayRow(d),
          Container(
            width: double.infinity,
            color: const Color(0xFFF8FAFC),
            padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 8.h),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Counted for this claim', style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.w700, color: _navy)),
                Text('${counted.toStringAsFixed(1)} km', style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.w800, color: _navy)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static const _dayNoteLabel = {
    'LEAVE': 'On leave — not counted',
    'NO_ATTENDANCE': 'No attendance — not counted',
    'PERMISSION': 'Permission time left out',
  };

  Widget _trackedDayRow(Map day) {
    final ymd = day['ymd']?.toString() ?? '';
    final km = _parseAmount(day['km']) ?? 0;
    final rawKm = _parseAmount(day['rawKm']) ?? 0;
    final note = day['note']?.toString();
    final label = note == null ? null : _dayNoteLabel[note];
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 6.h),
      decoration: const BoxDecoration(border: Border(top: BorderSide(color: _border))),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Text(ymd, style: TextStyle(fontSize: 11.sp, color: _navy)),
          ),
          Expanded(
            flex: 2,
            child: Text('${rawKm.toStringAsFixed(1)} km', textAlign: TextAlign.right, style: TextStyle(fontSize: 11.sp, color: _muted)),
          ),
          Expanded(
            flex: 2,
            child: Text(
              '${km.toStringAsFixed(1)} km',
              textAlign: TextAlign.right,
              style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.w700, color: km > 0 ? _green : _muted),
            ),
          ),
          if (label != null)
            Expanded(
              flex: 3,
              child: Padding(
                padding: EdgeInsets.only(left: 6.w),
                child: Text(
                  label,
                  textAlign: TextAlign.right,
                  style: const TextStyle(fontSize: 10, color: Color(0xFFB45309)),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Leave days overlapping the line's dates (guide 4.2's `leaveDays`),
  /// mirroring the web's `LeaveChips`.
  Widget _leaveChips(_LineDraft line) {
    final days = line.leaveDays.whereType<Map>().toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Leave days in these dates', style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.w700, color: const Color(0xFFB45309))),
        SizedBox(height: 6.h),
        Wrap(
          spacing: 6.w,
          runSpacing: 6.h,
          children: days.map((d) {
            final blocksFuel = d['blocksFuel'] == true;
            final isHalfDay = d['isHalfDay'] == true;
            final red = blocksFuel && !isHalfDay;
            return Container(
              padding: EdgeInsets.symmetric(horizontal: 8.w, vertical: 4.h),
              decoration: BoxDecoration(
                color: red ? const Color(0xFFFEE2E2) : const Color(0xFFFFF8E6),
                borderRadius: BorderRadius.circular(20.r),
                border: Border.all(color: red ? const Color(0xFFFCA5A5) : const Color(0xFFFFE0B2)),
              ),
              child: Text(
                '${d['ymd'] ?? ''} · ${d['leaveType'] ?? ''}${isHalfDay ? ' (½)' : ''}',
                style: TextStyle(fontSize: 10.sp, color: red ? const Color(0xFFB91C1C) : const Color(0xFFB45309)),
              ),
            );
          }).toList(),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// My Claims
// ─────────────────────────────────────────────────────────────────────────────

class MyClaimsPage extends StatefulWidget {
  const MyClaimsPage({super.key});

  @override
  State<MyClaimsPage> createState() => _MyClaimsPageState();
}

class _MyClaimsPageState extends State<MyClaimsPage> {
  List<ClaimItem> _items = const [];
  bool _loading = true;
  String? _error;
  String _filter = 'All';
  String? _cancellingId;

  static const _filters = [
    'All',
    'Pending',
    'Approved',
    'Partially Approved',
    'Rejected',
    'Cancelled',
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final raw = await HrApiService.myClaims();
      final items = raw
          .whereType<Map>()
          .map((e) => ClaimItem.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      if (!mounted) return;
      setState(() {
        _items = items;
        _error = null;
        _loading = false;
      });
    } on HrApiException catch (e) {
      if (mounted) setState(() { _error = e.message; _loading = false; });
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'Could not load your claims. Pull down to retry.';
          _loading = false;
        });
      }
    }
  }

  List<ClaimItem> get _visible =>
      _filter == 'All' ? _items : _items.where((e) => e.status.label == _filter).toList();

  int _count(String f) => f == 'All' ? _items.length : _items.where((e) => e.status.label == f).length;

  Future<void> _cancel(ClaimItem item) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14.r)),
        title: Text('Cancel claim?', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15.sp)),
        content: Text(
          'Cancel claim ${item.claimNumber}? The dates become free again.',
          style: TextStyle(fontSize: 12.5.sp, color: _muted),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Keep')),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Cancel claim', style: TextStyle(color: Color(0xFFDC2626), fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    setState(() => _cancellingId = item.id);
    try {
      final message = await HrApiService.cancelClaim(item.id);
      if (!mounted) return;
      _toast(message);
      await _load();
    } on HrApiException catch (e) {
      if (mounted) _toast(e.message, error: true);
    } catch (_) {
      if (mounted) _toast('Could not cancel the claim. Please try again.', error: true);
    } finally {
      if (mounted) setState(() => _cancellingId = null);
    }
  }

  void _toast(String text, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: error ? const Color(0xFFDC2626) : _green,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _openApply() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ApplyClaimPage()));
    if (mounted) _load();
  }

  Future<void> _openDetails(ClaimItem item) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => ClaimDetailsPage(claim: item)),
    );
    if (changed == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      appBar: _claimAppBar(
        context,
        'My Claims',
        actions: [
          IconButton(
            tooltip: 'Apply',
            icon: Icon(Icons.add_circle_rounded, color: _green, size: 24.sp),
            onPressed: _openApply,
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            color: Colors.white,
            padding: EdgeInsets.fromLTRB(16.w, 0, 16.w, 12.h),
            child: Text(
              'Track your expense and fuel claims',
              style: TextStyle(fontSize: 13.sp, color: _muted, fontWeight: FontWeight.w500),
            ),
          ),
          SizedBox(height: 12.h),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 16.w),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: _filters.map(_chip).toList()),
            ),
          ),
          SizedBox(height: 12.h),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _body() {
    if (_loading) return Center(child: CircularProgressIndicator(color: _green));
    if (_error != null && _items.isEmpty) return _message(Icons.cloud_off_rounded, _error!);
    final items = _visible;
    if (items.isEmpty) {
      return _message(
        Icons.receipt_long_outlined,
        _filter == 'All' ? 'No claims yet' : 'No $_filter claims',
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      color: _green,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(16.w, 4.h, 16.w, 24.h),
        itemCount: items.length,
        separatorBuilder: (_, __) => SizedBox(height: 10.h),
        itemBuilder: (context, i) => _ClaimCard(
          item: items[i],
          cancelling: _cancellingId == items[i].id,
          onTap: () => _openDetails(items[i]),
          onCancel: () => _cancel(items[i]),
        ),
      ),
    );
  }

  Widget _message(IconData icon, String text) {
    return RefreshIndicator(
      onRefresh: _load,
      color: _green,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(height: 120.h),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 48.sp, color: const Color(0xFFCBD5E1)),
                SizedBox(height: 10.h),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: 32.w),
                  child: Text(
                    text,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w600, color: _muted),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _chip(String label) {
    final selected = _filter == label;
    return Padding(
      padding: EdgeInsets.only(right: 8.w),
      child: GestureDetector(
        onTap: () => setState(() => _filter = label),
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 8.h),
          decoration: BoxDecoration(
            color: selected ? _green : Colors.white,
            borderRadius: BorderRadius.circular(20.r),
            border: Border.all(color: selected ? _green : _border),
          ),
          child: Text(
            '$label (${_count(label)})',
            style: TextStyle(fontSize: 12.5.sp, fontWeight: FontWeight.w700, color: selected ? Colors.white : _muted),
          ),
        ),
      ),
    );
  }
}

class _ClaimCard extends StatelessWidget {
  const _ClaimCard({
    required this.item,
    required this.onTap,
    required this.onCancel,
    this.cancelling = false,
  });

  final ClaimItem item;
  final VoidCallback onTap;
  final VoidCallback onCancel;
  final bool cancelling;

  @override
  Widget build(BuildContext context) {
    final fmtStamp = DateFormat('dd MMM yyyy, hh:mm a');
    final typeNames = item.lines.map((l) => l.claimTypeName).toSet().join(', ');
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14.r),
      child: Container(
        padding: EdgeInsets.all(14.w),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14.r),
          border: Border.all(color: _border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    item.claimNumber,
                    style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w800, color: _navy),
                  ),
                ),
                Container(
                  padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 4.h),
                  decoration: BoxDecoration(color: item.status.bg, borderRadius: BorderRadius.circular(20.r)),
                  child: Text(
                    item.status.label,
                    style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.w800, color: item.status.fg),
                  ),
                ),
              ],
            ),
            if (typeNames.isNotEmpty) ...[
              SizedBox(height: 8.h),
              Text(
                typeNames,
                style: TextStyle(fontSize: 12.5.sp, fontWeight: FontWeight.w600, color: _navy),
              ),
            ],
            SizedBox(height: 8.h),
            Wrap(
              spacing: 14.w,
              runSpacing: 6.h,
              children: [
                _fact(Icons.payments_rounded, 'Total ${_money(item.totalAmount)}'),
                if (item.approvedAmount != null)
                  _fact(Icons.verified_rounded, 'Approved ${_money(item.approvedAmount)}'),
              ],
            ),
            if (item.status == ClaimStatus.pending && item.stageName != null) ...[
              SizedBox(height: 8.h),
              Text(
                'Waiting for: ${item.stageName} (${item.stageNumber ?? 1} of ${item.totalStages ?? 1})',
                style: TextStyle(fontSize: 11.5.sp, fontWeight: FontWeight.w700, color: const Color(0xFFB45309)),
              ),
            ],
            if (item.decisionRemarks != null && item.decisionRemarks!.trim().isNotEmpty) ...[
              SizedBox(height: 8.h),
              Text('Remarks: ${item.decisionRemarks}', style: TextStyle(fontSize: 11.5.sp, color: _muted)),
            ],
            if (item.appliedAt != null) ...[
              SizedBox(height: 6.h),
              Text('Applied ${fmtStamp.format(item.appliedAt!)}', style: TextStyle(fontSize: 10.5.sp, color: _muted)),
            ],
            if (item.status == ClaimStatus.pending) ...[
              SizedBox(height: 10.h),
              Align(
                alignment: Alignment.centerRight,
                child: OutlinedButton.icon(
                  onPressed: cancelling ? null : onCancel,
                  icon: cancelling
                      ? SizedBox(
                          width: 14.w,
                          height: 14.w,
                          child: const CircularProgressIndicator(strokeWidth: 2, color: Color(0xFFDC2626)),
                        )
                      : Icon(Icons.close_rounded, size: 16.sp, color: const Color(0xFFDC2626)),
                  label: Text(
                    'Cancel claim',
                    style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w700, color: const Color(0xFFDC2626)),
                  ),
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Color(0xFFFCA5A5)),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10.r)),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _fact(IconData icon, String text) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14.sp, color: _green),
          SizedBox(width: 5.w),
          Flexible(child: Text(text, style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w600, color: _navy))),
        ],
      );
}

// ─────────────────────────────────────────────────────────────────────────────
// Claim Details — opened from the My Claims card. Every line, fuel km,
// documents (5.2), rejection and reduction reasons, cancel (5.4).
// ─────────────────────────────────────────────────────────────────────────────

class ClaimDetailsPage extends StatefulWidget {
  const ClaimDetailsPage({super.key, required this.claim});

  final ClaimItem claim;

  @override
  State<ClaimDetailsPage> createState() => _ClaimDetailsPageState();
}

class _ClaimDetailsPageState extends State<ClaimDetailsPage> {
  bool _cancelling = false;
  bool _changed = false;

  Future<void> _cancel() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14.r)),
        title: Text('Cancel claim?', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15.sp)),
        content: Text(
          'Cancel claim ${widget.claim.claimNumber}? The dates become free again.',
          style: TextStyle(fontSize: 12.5.sp, color: _muted),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Keep')),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Cancel claim', style: TextStyle(color: Color(0xFFDC2626), fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    setState(() => _cancelling = true);
    try {
      final message = await HrApiService.cancelClaim(widget.claim.id);
      if (!mounted) return;
      _changed = true;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), backgroundColor: _green, behavior: SnackBarBehavior.floating),
      );
      Navigator.of(context).pop(true);
    } on HrApiException catch (e) {
      if (mounted) _toastError(e.message);
    } catch (_) {
      if (mounted) _toastError('Could not cancel the claim. Please try again.');
    } finally {
      if (mounted) setState(() => _cancelling = false);
    }
  }

  void _toastError(String text) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), backgroundColor: const Color(0xFFDC2626), behavior: SnackBarBehavior.floating),
    );
  }

  Future<void> _edit() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => ApplyClaimPage(editId: widget.claim.id)),
    );
    if (changed == true) {
      _changed = true;
      if (mounted) Navigator.of(context).pop(true);
    }
  }

  Future<void> _openDocument(ClaimAttachment attachment) async {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    try {
      final result = await HrApiService.claimAttachment(widget.claim.id, attachment.id);
      final url = result['url']?.toString();
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop();
      if (url == null || url.isEmpty) {
        _toastError('Could not open the document.');
        return;
      }
      final isPdf = (attachment.mimeType ?? '').contains('pdf') ||
          attachment.fileName.toLowerCase().endsWith('.pdf');
      if (isPdf) {
        final uri = Uri.parse(url);
        if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
          if (mounted) _toastError('Could not open the document.');
        }
        return;
      }
      if (!mounted) return;
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => _ImagePreviewScreen(url: url, title: attachment.fileName),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop();
      _toastError('Could not open the document.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final claim = widget.claim;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Scaffold(
        backgroundColor: _bg,
        appBar: _claimAppBar(context, claim.claimNumber),
        body: ListView(
          padding: EdgeInsets.fromLTRB(16.w, 14.h, 16.w, 28.h),
          children: [
            _summaryCard(claim),
            SizedBox(height: 16.h),
            Text('Lines', style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w800, color: _navy)),
            SizedBox(height: 10.h),
            for (final line in claim.lines) ...[
              _lineCard(line),
              SizedBox(height: 10.h),
            ],
            if (claim.editable) ...[
              SizedBox(height: 10.h),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _edit,
                  icon: Icon(Icons.edit_outlined, color: _green),
                  label: Text(
                    'Edit claim',
                    style: TextStyle(fontSize: 13.sp, fontWeight: FontWeight.w700, color: _green),
                  ),
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(color: _green),
                    padding: EdgeInsets.symmetric(vertical: 12.h),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10.r)),
                  ),
                ),
              ),
            ],
            if (claim.status == ClaimStatus.pending) ...[
              SizedBox(height: 10.h),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _cancelling ? null : _cancel,
                  icon: _cancelling
                      ? SizedBox(
                          width: 16.w,
                          height: 16.w,
                          child: const CircularProgressIndicator(strokeWidth: 2, color: Color(0xFFDC2626)),
                        )
                      : const Icon(Icons.close_rounded, color: Color(0xFFDC2626)),
                  label: Text(
                    'Cancel claim',
                    style: TextStyle(fontSize: 13.sp, fontWeight: FontWeight.w700, color: const Color(0xFFDC2626)),
                  ),
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Color(0xFFFCA5A5)),
                    padding: EdgeInsets.symmetric(vertical: 12.h),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10.r)),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _summaryCard(ClaimItem claim) {
    final fmtStamp = DateFormat('dd MMM yyyy, hh:mm a');
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(14.w),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14.r), border: Border.all(color: _border)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(claim.claimNumber, style: TextStyle(fontSize: 16.sp, fontWeight: FontWeight.w800, color: _navy)),
              ),
              Container(
                padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 4.h),
                decoration: BoxDecoration(color: claim.status.bg, borderRadius: BorderRadius.circular(20.r)),
                child: Text(claim.status.label, style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.w800, color: claim.status.fg)),
              ),
            ],
          ),
          SizedBox(height: 12.h),
          Row(
            children: [
              Expanded(child: _statTile('Total', _money(claim.totalAmount))),
              Expanded(child: _statTile('Approved', _money(claim.approvedAmount))),
            ],
          ),
          if (claim.status == ClaimStatus.pending && claim.stageName != null) ...[
            SizedBox(height: 10.h),
            Text(
              'Waiting for: ${claim.stageName} (${claim.stageNumber ?? 1} of ${claim.totalStages ?? 1})',
              style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w700, color: const Color(0xFFB45309)),
            ),
          ],
          if (claim.remarks != null && claim.remarks!.trim().isNotEmpty) ...[
            SizedBox(height: 10.h),
            Text('Remarks: ${claim.remarks}', style: TextStyle(fontSize: 12.sp, color: _navy)),
          ],
          if (claim.decisionRemarks != null && claim.decisionRemarks!.trim().isNotEmpty) ...[
            SizedBox(height: 8.h),
            Text('Decision remarks: ${claim.decisionRemarks}', style: TextStyle(fontSize: 12.sp, color: _muted)),
          ],
          if (claim.appliedAt != null) ...[
            SizedBox(height: 8.h),
            Text('Applied ${fmtStamp.format(claim.appliedAt!)}', style: TextStyle(fontSize: 11.sp, color: _muted)),
          ],
          if (claim.decidedAt != null) ...[
            SizedBox(height: 4.h),
            Text('Decided ${fmtStamp.format(claim.decidedAt!)}', style: TextStyle(fontSize: 11.sp, color: _muted)),
          ],
        ],
      ),
    );
  }

  Widget _statTile(String label, String value) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 10.5.sp, color: _muted)),
          SizedBox(height: 2.h),
          Text(value, style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w800, color: _navy)),
        ],
      );

  Widget _lineCard(ClaimLine line) {
    final lineStatusLabel = switch (line.status) {
      ClaimLineStatus.approved => 'Approved',
      ClaimLineStatus.rejected => 'Rejected',
      ClaimLineStatus.pending => 'Pending',
    };
    final lineStatusColor = switch (line.status) {
      ClaimLineStatus.approved => AppColors.primary,
      ClaimLineStatus.rejected => const Color(0xFFDC2626),
      ClaimLineStatus.pending => const Color(0xFFB45309),
    };
    final documents = line.attachments.where((a) => !a.isKmProof).toList();
    final kmProofs = line.attachments.where((a) => a.isKmProof).toList();
    return Container(
      padding: EdgeInsets.all(14.w),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14.r), border: Border.all(color: _border)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(line.claimTypeName, style: TextStyle(fontSize: 13.5.sp, fontWeight: FontWeight.w800, color: _navy)),
              ),
              Container(
                padding: EdgeInsets.symmetric(horizontal: 8.w, vertical: 3.h),
                decoration: BoxDecoration(
                  color: lineStatusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6.r),
                ),
                child: Text(lineStatusLabel, style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.w800, color: lineStatusColor)),
              ),
            ],
          ),
          SizedBox(height: 6.h),
          Text(
            line.fromYmd == line.toYmd ? line.fromYmd : '${line.fromYmd} – ${line.toYmd}',
            style: TextStyle(fontSize: 12.sp, color: _muted),
          ),
          SizedBox(height: 8.h),
          Wrap(
            spacing: 14.w,
            runSpacing: 6.h,
            children: [
              _fact(Icons.payments_rounded, 'Amount ${_money(line.amount)}'),
              if (line.approvedAmount != null)
                _fact(Icons.verified_rounded, 'Approved ${_money(line.approvedAmount)}'),
            ],
          ),
          if (line.isFuelClaim) ...[
            SizedBox(height: 8.h),
            Wrap(
              spacing: 14.w,
              runSpacing: 6.h,
              children: [
                if (line.fuelType != null) _fact(Icons.local_gas_station_rounded, line.fuelType!),
                if (line.distanceKm != null) _fact(Icons.route_rounded, '${line.distanceKm!.toStringAsFixed(1)} km'),
                if (line.ratePerKm != null) _fact(Icons.speed_rounded, '₹${line.ratePerKm!.toStringAsFixed(2)}/km'),
              ],
            ),
            if (!line.manualKm && line.trackedKm != null) ...[
              SizedBox(height: 6.h),
              Text(
                'Tracked ${line.trackedKm!.toStringAsFixed(1)} km'
                '${(line.extraKm ?? 0) > 0 ? ' + ${line.extraKm!.toStringAsFixed(1)} km added' : ''}',
                style: TextStyle(fontSize: 11.5.sp, color: _muted),
              ),
            ],
            if (line.extraKmReason != null && line.extraKmReason!.trim().isNotEmpty) ...[
              SizedBox(height: 4.h),
              Text('Added km reason: ${line.extraKmReason}', style: TextStyle(fontSize: 11.5.sp, color: _muted)),
            ],
            if (line.rejectedExtraKm != null) ...[
              SizedBox(height: 4.h),
              Text(
                'Added km rejected (${line.rejectedExtraKm!.toStringAsFixed(1)} km)'
                '${line.extraKmRejectReason != null ? ': ${line.extraKmRejectReason}' : ''}',
                style: TextStyle(fontSize: 11.5.sp, color: const Color(0xFFDC2626)),
              ),
            ],
          ],
          if (line.description != null && line.description!.trim().isNotEmpty) ...[
            SizedBox(height: 8.h),
            Text(line.description!, style: TextStyle(fontSize: 12.sp, color: _navy, height: 1.35)),
          ],
          if (line.exceedsLimit) ...[
            SizedBox(height: 8.h),
            _warningChip('Over the monthly limit'),
          ],
          if (line.leaveDaysInRange > 0) ...[
            SizedBox(height: 8.h),
            _warningChip('${line.leaveDaysInRange} leave day(s) in range'),
          ],
          if (line.status == ClaimLineStatus.rejected && line.rejectReason != null) ...[
            SizedBox(height: 8.h),
            Text('Rejected: ${line.rejectReason}', style: TextStyle(fontSize: 12.sp, color: const Color(0xFFDC2626))),
          ],
          if (line.amountChangeReason != null && line.amountChangeReason!.trim().isNotEmpty) ...[
            SizedBox(height: 8.h),
            Text('Amount reduced: ${line.amountChangeReason}', style: TextStyle(fontSize: 12.sp, color: const Color(0xFFB45309))),
          ],
          if (documents.isNotEmpty) ...[
            SizedBox(height: 10.h),
            Text('Documents', style: TextStyle(fontSize: 11.5.sp, fontWeight: FontWeight.w700, color: _muted)),
            SizedBox(height: 6.h),
            Wrap(spacing: 8.w, runSpacing: 8.h, children: documents.map(_documentChip).toList()),
          ],
          if (kmProofs.isNotEmpty) ...[
            SizedBox(height: 10.h),
            Text('Added-km proof', style: TextStyle(fontSize: 11.5.sp, fontWeight: FontWeight.w700, color: _muted)),
            SizedBox(height: 6.h),
            Wrap(spacing: 8.w, runSpacing: 8.h, children: kmProofs.map(_documentChip).toList()),
          ],
        ],
      ),
    );
  }

  Widget _warningChip(String text) => Container(
        padding: EdgeInsets.symmetric(horizontal: 8.w, vertical: 4.h),
        decoration: BoxDecoration(color: const Color(0xFFFFF8E6), borderRadius: BorderRadius.circular(6.r)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.warning_amber_rounded, size: 14, color: Color(0xFFE65100)),
            SizedBox(width: 6.w),
            Text(text, style: const TextStyle(fontSize: 11, color: Color(0xFFE65100))),
          ],
        ),
      );

  Widget _documentChip(ClaimAttachment attachment) {
    return InkWell(
      onTap: () => _openDocument(attachment),
      borderRadius: BorderRadius.circular(8.r),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 8.h),
        decoration: BoxDecoration(
          color: const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(8.r),
          border: Border.all(color: _border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.description_outlined, size: 16.sp, color: _green),
            SizedBox(width: 6.w),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: 140.w),
              child: Text(
                attachment.fileName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5.sp, fontWeight: FontWeight.w600, color: _navy),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _fact(IconData icon, String text) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14.sp, color: _green),
          SizedBox(width: 5.w),
          Flexible(child: Text(text, style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w600, color: _navy))),
        ],
      );
}

class _ImagePreviewScreen extends StatelessWidget {
  const _ImagePreviewScreen({required this.url, required this.title});

  final String url;
  final String title;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: Text(title),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
      ),
      body: Center(
        child: InteractiveViewer(
          child: Image.network(
            url,
            fit: BoxFit.contain,
            errorBuilder: (_, __, ___) => const Text(
              'Could not load image.',
              style: TextStyle(color: Colors.white),
            ),
            loadingBuilder: (context, child, progress) {
              if (progress == null) return child;
              return const CircularProgressIndicator(color: Colors.white);
            },
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Claim Approval (phase 2, guide section 6) — default HIDDEN unlike Apply
// Claim/My Claims: only shown when the user holds `view` on
// /dashboard/hr/claim/approval (Admin always bypasses). Not needed for
// claims to actually get approved — that already works on the web — this
// only brings the same action into the app.
// ─────────────────────────────────────────────────────────────────────────────

class ClaimApprovalPage extends StatefulWidget {
  const ClaimApprovalPage({super.key});

  @override
  State<ClaimApprovalPage> createState() => _ClaimApprovalPageState();
}

class _ClaimApprovalPageState extends State<ClaimApprovalPage> {
  List<ClaimItem> _items = const [];
  List<Map<String, dynamic>> _branches = const [];
  bool _loading = true;
  String? _error;
  String _status = 'PENDING';
  String? _branchId;
  String? _currentUserId;
  bool _isAdmin = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    _currentUserId = prefs.getString('userId');
    _isAdmin = await RoleScope.current() == AppRole.admin;
    try {
      final raw = await HrApiService.permittedBranches();
      _branches = raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (_) {
      // Branch filter is a convenience; the queue still loads without it.
    }
    await _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final raw = await HrApiService.claimApprovalQueue(status: _status, branchId: _branchId);
      final items = raw.whereType<Map>().map((e) => ClaimItem.fromJson(Map<String, dynamic>.from(e))).toList();
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } on HrApiException catch (e) {
      if (mounted) setState(() { _error = e.message; _loading = false; });
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'Could not load the approval queue. Pull down to retry.';
          _loading = false;
        });
      }
    }
  }

  bool _canAct(ClaimItem item) {
    if (item.status != ClaimStatus.pending || !item.canAct) return false;
    if (_isAdmin) return true;
    return item.appliedById != _currentUserId;
  }

  Future<void> _openDetail(ClaimItem item) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ClaimApprovalDetailPage(claim: item, canAct: _canAct(item)),
      ),
    );
    if (changed == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      appBar: _claimAppBar(context, 'Claim Approval'),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            color: Colors.white,
            padding: EdgeInsets.fromLTRB(16.w, 0, 16.w, 12.h),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(child: _statusChip('PENDING', 'Pending')),
                    SizedBox(width: 8.w),
                    Expanded(child: _statusChip('HISTORY', 'History')),
                  ],
                ),
                if (_branches.isNotEmpty) ...[
                  SizedBox(height: 10.h),
                  SearchableDropdownField<String?>(
                    label: 'Branch',
                    placeholder: 'All branches',
                    value: _branchId,
                    options: [
                      const DropdownOption(value: null, label: 'All branches'),
                      for (final b in _branches)
                        DropdownOption(
                          value: b['id']?.toString(),
                          label: '${b['name'] ?? ''}',
                        ),
                    ],
                    onChanged: (v) {
                      setState(() => _branchId = v);
                      _load();
                    },
                  ),
                ],
              ],
            ),
          ),
          SizedBox(height: 12.h),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _statusChip(String value, String label) {
    final selected = _status == value;
    return GestureDetector(
      onTap: () {
        setState(() => _status = value);
        _load();
      },
      child: Container(
        padding: EdgeInsets.symmetric(vertical: 8.h),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? _green : Colors.white,
          borderRadius: BorderRadius.circular(20.r),
          border: Border.all(color: selected ? _green : _border),
        ),
        child: Text(label, style: TextStyle(fontSize: 12.5.sp, fontWeight: FontWeight.w700, color: selected ? Colors.white : _muted)),
      ),
    );
  }

  Widget _body() {
    if (_loading) return Center(child: CircularProgressIndicator(color: _green));
    if (_error != null && _items.isEmpty) return _message(Icons.cloud_off_rounded, _error!);
    if (_items.isEmpty) {
      return _message(
        Icons.fact_check_outlined,
        _status == 'PENDING' ? 'Nothing waiting for your approval' : 'No claims yet',
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      color: _green,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(16.w, 4.h, 16.w, 24.h),
        itemCount: _items.length,
        separatorBuilder: (_, __) => SizedBox(height: 10.h),
        itemBuilder: (context, i) => _ApprovalCard(
          item: _items[i],
          canAct: _canAct(_items[i]),
          onTap: () => _openDetail(_items[i]),
        ),
      ),
    );
  }

  Widget _message(IconData icon, String text) {
    return RefreshIndicator(
      onRefresh: _load,
      color: _green,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(height: 120.h),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 48.sp, color: const Color(0xFFCBD5E1)),
                SizedBox(height: 10.h),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: 32.w),
                  child: Text(text, textAlign: TextAlign.center, style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w600, color: _muted)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ApprovalCard extends StatelessWidget {
  const _ApprovalCard({required this.item, required this.canAct, required this.onTap});

  final ClaimItem item;
  final bool canAct;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fmtStamp = DateFormat('dd MMM yyyy, hh:mm a');
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14.r),
      child: Container(
        padding: EdgeInsets.all(14.w),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14.r), border: Border.all(color: _border)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${item.claimNumber} — ${item.employeeName ?? ''}',
                    style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w800, color: _navy),
                  ),
                ),
                Container(
                  padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 4.h),
                  decoration: BoxDecoration(color: item.status.bg, borderRadius: BorderRadius.circular(20.r)),
                  child: Text(item.status.label, style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.w800, color: item.status.fg)),
                ),
              ],
            ),
            SizedBox(height: 8.h),
            Text('Total ${_money(item.totalAmount)}', style: TextStyle(fontSize: 12.5.sp, fontWeight: FontWeight.w700, color: _navy)),
            if (item.hasOverLimitLine || item.hasAddedKm || item.hasLeaveDays) ...[
              SizedBox(height: 8.h),
              Wrap(
                spacing: 6.w,
                runSpacing: 6.h,
                children: [
                  if (item.hasOverLimitLine) _flagChip('Over limit', const Color(0xFFFEE2E2), const Color(0xFFB91C1C)),
                  if (item.hasAddedKm) _flagChip('Km added', const Color(0xFFFFF8E6), const Color(0xFFE65100)),
                  if (item.hasLeaveDays) _flagChip('Leave days', const Color(0xFFFEF3C7), const Color(0xFFB45309)),
                ],
              ),
            ],
            if (item.status == ClaimStatus.pending) ...[
              SizedBox(height: 8.h),
              Text(
                canAct
                    ? 'Tap to review'
                    : 'Awaiting ${item.stageName ?? 'approval'} (${item.stageNumber ?? 1}/${item.totalStages ?? 1})',
                style: TextStyle(fontSize: 11.5.sp, fontWeight: FontWeight.w700, color: canAct ? _green : const Color(0xFFB45309)),
              ),
            ],
            if (item.appliedAt != null) ...[
              SizedBox(height: 6.h),
              Text('Applied ${fmtStamp.format(item.appliedAt!)}', style: TextStyle(fontSize: 10.5.sp, color: _muted)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _flagChip(String text, Color bg, Color fg) => Container(
        padding: EdgeInsets.symmetric(horizontal: 8.w, vertical: 4.h),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20.r)),
        child: Text(text, style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.w700, color: fg)),
      );
}

// ─────────────────────────────────────────────────────────────────────────────
// Claim Approval — review one claim: approve (whole or partial amounts),
// reject the whole claim, reject one line, or reject just its added km.
// ─────────────────────────────────────────────────────────────────────────────

class ClaimApprovalDetailPage extends StatefulWidget {
  const ClaimApprovalDetailPage({super.key, required this.claim, required this.canAct});

  final ClaimItem claim;
  final bool canAct;

  @override
  State<ClaimApprovalDetailPage> createState() => _ClaimApprovalDetailPageState();
}

class _ClaimApprovalDetailPageState extends State<ClaimApprovalDetailPage> {
  bool _busy = false;

  void _toast(String text, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), backgroundColor: error ? const Color(0xFFDC2626) : _green, behavior: SnackBarBehavior.floating),
    );
  }

  Future<void> _approve() async {
    final pendingLines = widget.claim.lines.where((l) => l.status == ClaimLineStatus.pending).toList();
    final controllers = {for (final l in pendingLines) l.id: TextEditingController(text: (l.amount ?? 0).toStringAsFixed(2))};
    final remarksCtrl = TextEditingController();
    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: EdgeInsets.only(
            left: 16.w,
            right: 16.w,
            top: 16.h,
            bottom: MediaQuery.of(ctx).viewInsets.bottom + 16.h,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Approve claim', style: TextStyle(fontSize: 15.sp, fontWeight: FontWeight.w800, color: _navy)),
              SizedBox(height: 4.h),
              Text(
                'Reduce a line\'s amount only if it should be paid less than raised.',
                style: TextStyle(fontSize: 11.5.sp, color: _muted),
              ),
              SizedBox(height: 12.h),
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: 260.h),
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      for (final l in pendingLines) ...[
                        Row(
                          children: [
                            Expanded(child: Text(l.claimTypeName, style: TextStyle(fontSize: 12.5.sp, color: _navy))),
                            SizedBox(
                              width: 100.w,
                              child: TextField(
                                controller: controllers[l.id],
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: InputDecoration(
                                  prefixText: '₹ ',
                                  isDense: true,
                                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8.r)),
                                ),
                              ),
                            ),
                          ],
                        ),
                        SizedBox(height: 8.h),
                      ],
                    ],
                  ),
                ),
              ),
              _fieldLabel('Remarks (required if an amount changes)'),
              Container(
                decoration: _boxDecoration,
                child: TextField(
                  controller: remarksCtrl,
                  maxLines: 2,
                  maxLength: 500,
                  decoration: InputDecoration(border: InputBorder.none, counterText: '', contentPadding: EdgeInsets.all(12.w)),
                ),
              ),
              SizedBox(height: 12.h),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => Navigator.of(ctx).pop(true),
                  style: ElevatedButton.styleFrom(backgroundColor: _green, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12.r))),
                  child: const Text('Approve', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (confirmed != true) return;

    final amounts = <Map<String, dynamic>>[];
    for (final l in pendingLines) {
      final typed = double.tryParse(controllers[l.id]!.text.trim()) ?? (l.amount ?? 0);
      if (typed != (l.amount ?? 0)) amounts.add({'itemId': l.id, 'amount': typed});
    }
    setState(() => _busy = true);
    try {
      final result = await HrApiService.approveClaim(
        widget.claim.id,
        remarks: remarksCtrl.text.trim().isEmpty ? null : remarksCtrl.text.trim(),
        amounts: amounts.isEmpty ? null : amounts,
      );
      if (!mounted) return;
      _toast(result['message']?.toString() ?? 'Claim approved');
      Navigator.of(context).pop(true);
    } on HrApiException catch (e) {
      if (mounted) _toast(e.message, error: true);
    } catch (_) {
      if (mounted) _toast('Could not approve the claim. Please try again.', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _askReason(String title, {int minLength = 3}) {
    final ctrl = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14.r)),
        title: Text(title, style: TextStyle(fontSize: 15.sp, fontWeight: FontWeight.w800)),
        content: TextField(
          controller: ctrl,
          maxLines: 3,
          maxLength: 500,
          decoration: const InputDecoration(hintText: 'Reason'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          TextButton(
            onPressed: () {
              if (ctrl.text.trim().length < minLength) return;
              Navigator.of(ctx).pop(ctrl.text.trim());
            },
            child: const Text('Confirm', style: TextStyle(color: Color(0xFFDC2626), fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }

  Future<void> _rejectWhole() async {
    final reason = await _askReason('Reject claim');
    if (reason == null) return;
    setState(() => _busy = true);
    try {
      final result = await HrApiService.rejectClaim(widget.claim.id, reason);
      if (!mounted) return;
      _toast(result['message']?.toString() ?? 'Claim rejected');
      Navigator.of(context).pop(true);
    } on HrApiException catch (e) {
      if (mounted) _toast(e.message, error: true);
    } catch (_) {
      if (mounted) _toast('Could not reject the claim. Please try again.', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rejectLine(ClaimLine line) async {
    final reason = await _askReason('Reject this line');
    if (reason == null) return;
    setState(() => _busy = true);
    try {
      final result = await HrApiService.rejectClaimLine(widget.claim.id, line.id, reason);
      if (!mounted) return;
      _toast(result['message']?.toString() ?? 'Claim line rejected');
      Navigator.of(context).pop(true);
    } on HrApiException catch (e) {
      if (mounted) _toast(e.message, error: true);
    } catch (_) {
      if (mounted) _toast('Could not reject the line. Please try again.', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rejectKm(ClaimLine line) async {
    final reason = await _askReason('Reject the added km');
    if (reason == null) return;
    setState(() => _busy = true);
    try {
      final result = await HrApiService.rejectClaimLineKm(widget.claim.id, line.id, reason);
      if (!mounted) return;
      _toast(result['message']?.toString() ?? 'Added km rejected');
      Navigator.of(context).pop(true);
    } on HrApiException catch (e) {
      if (mounted) _toast(e.message, error: true);
    } catch (_) {
      if (mounted) _toast('Could not reject the added km. Please try again.', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final claim = widget.claim;
    return Scaffold(
      backgroundColor: _bg,
      appBar: _claimAppBar(context, '${claim.claimNumber} — ${claim.employeeName ?? ''}'),
      body: AbsorbPointer(
        absorbing: _busy,
        child: ListView(
          padding: EdgeInsets.fromLTRB(16.w, 14.h, 16.w, 28.h),
          children: [
            Container(
              width: double.infinity,
              padding: EdgeInsets.all(14.w),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14.r), border: Border.all(color: _border)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Total ${_money(claim.totalAmount)}', style: TextStyle(fontSize: 16.sp, fontWeight: FontWeight.w800, color: _navy)),
                  if (claim.remarks != null && claim.remarks!.trim().isNotEmpty) ...[
                    SizedBox(height: 8.h),
                    Text('Remarks: ${claim.remarks}', style: TextStyle(fontSize: 12.sp, color: _navy)),
                  ],
                ],
              ),
            ),
            SizedBox(height: 16.h),
            Text('Lines', style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w800, color: _navy)),
            SizedBox(height: 10.h),
            for (final line in claim.lines) ...[
              _approvalLineCard(line),
              SizedBox(height: 10.h),
            ],
            if (widget.canAct) ...[
              SizedBox(height: 10.h),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _busy ? null : _rejectWhole,
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: Color(0xFFFCA5A5)),
                        padding: EdgeInsets.symmetric(vertical: 12.h),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10.r)),
                      ),
                      child: Text('Reject claim', style: TextStyle(fontSize: 13.sp, fontWeight: FontWeight.w700, color: const Color(0xFFDC2626))),
                    ),
                  ),
                  SizedBox(width: 10.w),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _busy ? null : _approve,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _green,
                        padding: EdgeInsets.symmetric(vertical: 12.h),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10.r)),
                      ),
                      child: const Text('Approve', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _approvalLineCard(ClaimLine line) {
    final canActOnLine = widget.canAct && line.status == ClaimLineStatus.pending;
    final canRejectKm = canActOnLine && (line.extraKm ?? 0) > 0 && (line.trackedKm ?? 0) > 0;
    return Container(
      padding: EdgeInsets.all(14.w),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14.r), border: Border.all(color: _border)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(line.claimTypeName, style: TextStyle(fontSize: 13.5.sp, fontWeight: FontWeight.w800, color: _navy))),
              Text(_money(line.amount), style: TextStyle(fontSize: 13.sp, fontWeight: FontWeight.w700, color: _navy)),
            ],
          ),
          SizedBox(height: 4.h),
          Text(
            line.fromYmd == line.toYmd ? line.fromYmd : '${line.fromYmd} – ${line.toYmd}',
            style: TextStyle(fontSize: 12.sp, color: _muted),
          ),
          if (line.isFuelClaim && (line.extraKm ?? 0) > 0) ...[
            SizedBox(height: 6.h),
            Text(
              'Tracked ${line.trackedKm?.toStringAsFixed(1) ?? '-'} km + ${line.extraKm!.toStringAsFixed(1)} km added',
              style: TextStyle(fontSize: 11.5.sp, color: _muted),
            ),
            if (line.extraKmReason != null) Text('Reason: ${line.extraKmReason}', style: TextStyle(fontSize: 11.5.sp, color: _muted)),
          ],
          if (line.exceedsLimit) ...[
            SizedBox(height: 8.h),
            _warningChip('Over the monthly limit'),
          ],
          if (line.leaveDays.isNotEmpty || line.leaveDaysInRange > 0) ...[
            SizedBox(height: 8.h),
            _warningChip('${line.leaveDays.isNotEmpty ? line.leaveDays.length : line.leaveDaysInRange} leave day(s) in range'),
          ],
          if (canActOnLine) ...[
            SizedBox(height: 10.h),
            Row(
              children: [
                TextButton.icon(
                  onPressed: _busy ? null : () => _rejectLine(line),
                  icon: const Icon(Icons.close_rounded, size: 16, color: Color(0xFFDC2626)),
                  label: Text('Reject line', style: TextStyle(fontSize: 12.sp, color: const Color(0xFFDC2626))),
                ),
                if (canRejectKm)
                  TextButton.icon(
                    onPressed: _busy ? null : () => _rejectKm(line),
                    icon: const Icon(Icons.route_outlined, size: 16, color: Color(0xFFB45309)),
                    label: Text('Reject added km', style: TextStyle(fontSize: 12.sp, color: const Color(0xFFB45309))),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _warningChip(String text) => Container(
        padding: EdgeInsets.symmetric(horizontal: 8.w, vertical: 4.h),
        decoration: BoxDecoration(color: const Color(0xFFFFF8E6), borderRadius: BorderRadius.circular(6.r)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.warning_amber_rounded, size: 14, color: Color(0xFFE65100)),
            SizedBox(width: 6.w),
            Text(text, style: const TextStyle(fontSize: 11, color: Color(0xFFE65100))),
          ],
        ),
      );
}

// ─────────────────────────────────────────────────────────────────────────────
// Claim Revert (phase 2, guide section 6.6) — optional even within phase 2;
// a SEPARATE page/permission from Claim Approval. Default HIDDEN; needs BOTH
// view and approve ticked on /dashboard/hr/claim/revert (confirmed against
// the web's own canRevertOn()/userHasPageAction(), which requires both — not
// just approve). Undoes an already-decided APPROVED/PARTIALLY_APPROVED
// claim: REOPEN (back to pending, approval restarts) or CANCEL (dates free
// again). Refused on one's own claim (checked by employeeId, not who
// applied it) unless Admin, and if already paid through payroll.
// ─────────────────────────────────────────────────────────────────────────────

class ClaimRevertPage extends StatefulWidget {
  const ClaimRevertPage({super.key});

  @override
  State<ClaimRevertPage> createState() => _ClaimRevertPageState();
}

class _ClaimRevertPageState extends State<ClaimRevertPage> {
  List<ClaimItem> _items = const [];
  bool _loading = true;
  String? _error;
  String? _currentUserId;
  bool _isAdmin = false;
  String? _revertingId;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    _currentUserId = prefs.getString('userId');
    _isAdmin = await RoleScope.current() == AppRole.admin;
    await _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final raw = await HrApiService.claimApprovalQueue(status: 'HISTORY');
      final items = raw
          .whereType<Map>()
          .map((e) => ClaimItem.fromJson(Map<String, dynamic>.from(e)))
          .where((c) => c.status == ClaimStatus.approved || c.status == ClaimStatus.partiallyApproved)
          .toList();
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } on HrApiException catch (e) {
      if (mounted) setState(() { _error = e.message; _loading = false; });
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'Could not load approved claims. Pull down to retry.';
          _loading = false;
        });
      }
    }
  }

  bool _canRevert(ClaimItem item) => _isAdmin || item.employeeId != _currentUserId;

  Future<void> _revert(ClaimItem item) async {
    String mode = 'REOPEN';
    final reasonCtrl = TextEditingController();
    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SafeArea(
          child: Padding(
            padding: EdgeInsets.only(
              left: 16.w,
              right: 16.w,
              top: 16.h,
              bottom: MediaQuery.of(ctx).viewInsets.bottom + 16.h,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Revert ${item.claimNumber}', style: TextStyle(fontSize: 15.sp, fontWeight: FontWeight.w800, color: _navy)),
                SizedBox(height: 12.h),
                Row(
                  children: [
                    Expanded(
                      child: RadioListTile<String>(
                        value: 'REOPEN',
                        groupValue: mode,
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text('Reopen', style: TextStyle(fontSize: 13.sp)),
                        onChanged: (v) => setSheetState(() => mode = v!),
                      ),
                    ),
                    Expanded(
                      child: RadioListTile<String>(
                        value: 'CANCEL',
                        groupValue: mode,
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text('Cancel', style: TextStyle(fontSize: 13.sp)),
                        onChanged: (v) => setSheetState(() => mode = v!),
                      ),
                    ),
                  ],
                ),
                Text(
                  mode == 'REOPEN'
                      ? 'Sends it back to pending — approval starts again from the first stage.'
                      : 'Cancels the claim — its dates become free to claim again.',
                  style: TextStyle(fontSize: 11.sp, color: _muted),
                ),
                SizedBox(height: 12.h),
                _fieldLabel('Reason (5+ characters)'),
                Container(
                  decoration: _boxDecoration,
                  child: TextField(
                    controller: reasonCtrl,
                    maxLines: 2,
                    maxLength: 500,
                    decoration: InputDecoration(border: InputBorder.none, counterText: '', contentPadding: EdgeInsets.all(12.w)),
                  ),
                ),
                SizedBox(height: 12.h),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () {
                      if (reasonCtrl.text.trim().length < 5) return;
                      Navigator.of(ctx).pop(true);
                    },
                    style: ElevatedButton.styleFrom(backgroundColor: _green, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12.r))),
                    child: Text(mode == 'REOPEN' ? 'Reopen claim' : 'Cancel claim', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (confirmed != true) return;
    if (reasonCtrl.text.trim().length < 5) return;

    setState(() => _revertingId = item.id);
    try {
      final result = await HrApiService.revertClaim(item.id, mode: mode, reason: reasonCtrl.text.trim());
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(result['message']?.toString() ?? 'Claim reverted'), backgroundColor: _green, behavior: SnackBarBehavior.floating),
      );
      _load();
    } on HrApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message), backgroundColor: const Color(0xFFDC2626), behavior: SnackBarBehavior.floating),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not revert the claim. Please try again.'), backgroundColor: Color(0xFFDC2626), behavior: SnackBarBehavior.floating),
        );
      }
    } finally {
      if (mounted) setState(() => _revertingId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      appBar: _claimAppBar(context, 'Claim Revert'),
      body: _loading
          ? Center(child: CircularProgressIndicator(color: _green))
          : _error != null && _items.isEmpty
              ? _message(Icons.cloud_off_rounded, _error!)
              : _items.isEmpty
                  ? _message(Icons.undo_rounded, 'No approved claims to revert')
                  : RefreshIndicator(
                      onRefresh: _load,
                      color: _green,
                      child: ListView.separated(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: EdgeInsets.fromLTRB(16.w, 14.h, 16.w, 24.h),
                        itemCount: _items.length,
                        separatorBuilder: (_, __) => SizedBox(height: 10.h),
                        itemBuilder: (context, i) {
                          final item = _items[i];
                          final canRevert = _canRevert(item);
                          return Container(
                            padding: EdgeInsets.all(14.w),
                            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14.r), border: Border.all(color: _border)),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        '${item.claimNumber} — ${item.employeeName ?? ''}',
                                        style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w800, color: _navy),
                                      ),
                                    ),
                                    Container(
                                      padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 4.h),
                                      decoration: BoxDecoration(color: item.status.bg, borderRadius: BorderRadius.circular(20.r)),
                                      child: Text(item.status.label, style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.w800, color: item.status.fg)),
                                    ),
                                  ],
                                ),
                                SizedBox(height: 8.h),
                                Text('Total ${_money(item.totalAmount)} · Approved ${_money(item.approvedAmount)}', style: TextStyle(fontSize: 12.5.sp, color: _navy)),
                                SizedBox(height: 10.h),
                                if (canRevert)
                                  SizedBox(
                                    width: double.infinity,
                                    child: OutlinedButton.icon(
                                      onPressed: _revertingId == item.id ? null : () => _revert(item),
                                      icon: _revertingId == item.id
                                          ? SizedBox(width: 14.w, height: 14.w, child: const CircularProgressIndicator(strokeWidth: 2))
                                          : Icon(Icons.undo_rounded, size: 16.sp, color: _green),
                                      label: Text('Revert', style: TextStyle(fontSize: 12.5.sp, fontWeight: FontWeight.w700, color: _green)),
                                      style: OutlinedButton.styleFrom(
                                        side: BorderSide(color: _green),
                                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10.r)),
                                      ),
                                    ),
                                  )
                                else
                                  Text('You cannot revert your own claim', style: TextStyle(fontSize: 11.sp, color: _muted)),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
    );
  }

  Widget _message(IconData icon, String text) {
    return RefreshIndicator(
      onRefresh: _load,
      color: _green,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(height: 120.h),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 48.sp, color: const Color(0xFFCBD5E1)),
                SizedBox(height: 10.h),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: 32.w),
                  child: Text(text, textAlign: TextAlign.center, style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w600, color: _muted)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
