import 'package:sarvam/theme/app_colors.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:sarvam/controller/client_enrollment_controller.dart';
import 'package:sarvam/view/FDO/new_member_create/tabs/co_applicant_tab.dart';
import 'package:sarvam/view/FDO/new_member_create/tabs/credit_check_tab.dart';
import 'package:sarvam/view/FDO/new_member_create/tabs/kyc_details_tab.dart';
import 'package:sarvam/view/FDO/new_member_create/tabs/loan_details_tab.dart';
import 'package:sarvam/view/FDO/new_member_create/tabs/member_details_tab.dart';
import 'package:sarvam/view/FDO/new_member_create/tabs/other_details_tab.dart';
import 'package:sarvam/view/FDO/new_member_create/widgets/enrollment_field_widgets.dart';

final _green = AppColors.primary;

class NewMemberCreate extends StatefulWidget {
  const NewMemberCreate({super.key});

  @override
  State<NewMemberCreate> createState() => _NewMemberCreateState();
}

class _NewMemberCreateState extends State<NewMemberCreate> {
  // Always start from a clean controller. Reusing a previously-registered
  // instance let stale state (credit-check result/consent/in-flight flag,
  // form fields, draft id) from a prior enrollment session bleed into a new
  // one — e.g. a completed Highmark report or a still-`true` in-flight flag
  // from a client the FDO abandoned mid-flow would make the next client's
  // "Run Credit Check" tap look like it did nothing. Draft resumption
  // (phone copy or saved draft) still works via `loadDraftIfExists()`.
  final ClientEnrollmentController controller = _freshEnrollmentController();

  static ClientEnrollmentController _freshEnrollmentController() {
    if (Get.isRegistered<ClientEnrollmentController>()) {
      Get.delete<ClientEnrollmentController>(force: true);
    }
    return Get.put(ClientEnrollmentController());
  }

  static const _steps = [
    ('Member Details', Icons.shield_outlined),
    ('Credit Check', Icons.verified_user_outlined),
    ('Other Details', Icons.description_outlined),
    ('Co-Applicant', Icons.group_outlined),
    ('Loan Details', Icons.credit_card_outlined),
    ('KYC Details', Icons.badge_outlined),
  ];

  @override
  Widget build(BuildContext context) => PopScope(
    onPopInvokedWithResult: (didPop, result) {
      if (didPop && result != true) {
        controller.autoSaveLocally();
      }
    },
    child: Scaffold(
      backgroundColor: const Color(0xFFF4FBF6),
      body: SafeArea(
        child: Column(
          children: [
            _header(),
            _stepsBar(),
            Expanded(
              child: Obx(
                () => SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _renewalPanel(),
                      _stepContent(),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: _actions(),
    ),
  );

  Widget _stepContent() {
    switch (controller.currentStep.value) {
      case 1:
        return CreditCheckTab(controller: controller);
      case 2:
        return OtherDetailsTab(controller: controller);
      case 3:
        return CoApplicantTab(controller: controller);
      case 4:
        return LoanDetailsTab(controller: controller);
      case 5:
        return KycDetailsTab(controller: controller);
      default:
        return MemberDetailsTab(controller: controller);
    }
  }

  Widget _header() => Container(
    padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
    decoration: BoxDecoration(
      color: Color(0xFFF8FFFA),
      border: Border(top: BorderSide(color: _green, width: 4)),
    ),
    child: Row(
      children: [
        Container(
          width: 43,
          height: 43,
          decoration: BoxDecoration(
            color: _green,
            borderRadius: BorderRadius.circular(12),
            boxShadow: const [
              BoxShadow(color: Color(0x3300843D), blurRadius: 8, offset: Offset(0, 3)),
            ],
          ),
          child: const Icon(Icons.person_add_alt_1_rounded, color: Colors.white, size: 24),
        ),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Member Enrollment',
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: Color(0xFF064524)),
              ),
              const SizedBox(height: 3),
              Obx(() {
                if (controller.isAutoSaving.value) {
                  return Row(
                    children: [
                      SizedBox(
                        width: 10,
                        height: 10,
                        child: CircularProgressIndicator(strokeWidth: 1.5, color: _green),
                      ),
                      SizedBox(width: 5),
                      Text(
                        'Saving draft...',
                        style: TextStyle(fontSize: 10.5, color: _green, fontWeight: FontWeight.w600),
                      ),
                    ],
                  );
                }
                if (controller.localSaveFailed.value) {
                  return const Text(
                    'Autosave failed. Tap Save Draft.',
                    style: TextStyle(fontSize: 10.5, color: Colors.redAccent, fontWeight: FontWeight.w600),
                  );
                }
                final savedAt = controller.lastAutoSavedAt.value;
                if (savedAt != null) {
                  final timeStr =
                      "${savedAt.hour.toString().padLeft(2, '0')}:${savedAt.minute.toString().padLeft(2, '0')}";
                  return Row(
                    children: [
                      Icon(Icons.phone_android, size: 12, color: _green),
                      const SizedBox(width: 4),
                      Text(
                        'Saved on this phone at $timeStr',
                        style: const TextStyle(
                          fontSize: 10.5,
                          color: Color(0xFF347151),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  );
                }
                return const Text(
                  'Create new member enrollment with KYC verification',
                  style: TextStyle(fontSize: 10.5, color: Color(0xFF347151)),
                );
              }),
            ],
          ),
        ),
        IconButton(
          onPressed: () => Navigator.maybePop(context),
          icon: const Icon(Icons.close, size: 19, color: Color(0xFF286044)),
        ),
      ],
    ),
  );

  /// "Loan Type" dropdown ("Member Enrollment (New)" / "Renewal Loan") +,
  /// when Renewal is picked, the Center → Group → Member picker that drives
  /// [ClientEnrollmentController.loadRenewalPrefill] — mirrors the amber
  /// "Renewal Loan — select the existing member" panel on the web app's
  /// `ClientEnrollmentForm`.
  Widget _renewalPanel() => Obx(() {
    final renewal = controller.renewalMode;
    return Container(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: EnrollmentSelectField(
                  label: 'Loan Type',
                  value: controller.loanType.value,
                  options: const ['MEMBER_ENROLLMENT', 'RENEWAL_LOAN'],
                  labelBuilder: (v) =>
                      v == 'RENEWAL_LOAN' ? 'Renewal Loan' : 'Member Enrollment (New)',
                  onChanged: controller.onLoanTypeChanged,
                  required: true,
                ),
              ),
              if (renewal && controller.rnPrefilled.value) ...[
                const SizedBox(width: 8),
                Container(
                  margin: const EdgeInsets.only(bottom: 13),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xFFD1FAE5),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: const Color(0xFF6EE7B7)),
                  ),
                  child: const Text(
                    '● Renewal — details fetched',
                    style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800, color: Color(0xFF065F46)),
                  ),
                ),
              ],
            ],
          ),
          if (renewal)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              margin: const EdgeInsets.only(bottom: 4),
              decoration: BoxDecoration(
                color: const Color(0xFFFFFBEB),
                border: Border.all(color: const Color(0xFFFCD34D)),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.groups_2_outlined, size: 15, color: Color(0xFFB45309)),
                      SizedBox(width: 6),
                      Text(
                        'RENEWAL LOAN — SELECT THE EXISTING MEMBER',
                        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: Color(0xFF92400E)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  EnrollmentSelectField(
                    label: 'Center',
                    value: controller.rnCenterId.value,
                    options: enrollmentIdOptions(controller.approvedCenters),
                    labelBuilder: enrollmentIdLabelBuilder(controller.approvedCenters),
                    onChanged: controller.onRnCenterChanged,
                    required: true,
                  ),
                  EnrollmentSelectField(
                    label: 'Group',
                    value: controller.rnGroupId.value,
                    options: controller.rnGroupOptions.map((g) => g['id']!).toList(),
                    labelBuilder: (id) => controller.rnGroupOptions
                        .firstWhere((g) => g['id'] == id, orElse: () => {'label': id})['label']!,
                    onChanged: controller.rnCenterId.value == null ? (_) {} : controller.onRnGroupChanged,
                    enabled: controller.rnCenterId.value != null,
                  ),
                  EnrollmentSelectField(
                    label: 'Member',
                    value: controller.rnMemberId.value,
                    options: enrollmentIdOptions(controller.rnEligibleMembers),
                    labelBuilder: (id) {
                      Map? m;
                      for (final e in controller.rnEligibleMembers) {
                        if (e is Map && e['id']?.toString() == id) {
                          m = e;
                          break;
                        }
                      }
                      if (m == null) return id;
                      final flags = <String>[
                        if (m['isDefaultMember'] == true) '🚫',
                        if (m['hasGroup'] == false) '⚠',
                      ].join(' ');
                      return '${m['clientId'] ?? ''} - ${m['name'] ?? ''} $flags'.trim();
                    },
                    onChanged: (v) {
                      if (v == null) return;
                      controller.rnMemberId.value = v;
                      controller.loadRenewalPrefill(v);
                    },
                    enabled: controller.rnCenterId.value != null && !controller.rnLoadingPrefill.value,
                  ),
                  Text(
                    controller.rnLoadingPrefill.value
                        ? 'Loading member details…'
                        : controller.rnPrefilled.value
                            ? 'Fetched — review every tab; edit address, co-applicant, Loan Details and house KYC, then submit for BM approval.'
                            : 'Pick Center, Group and Member — all tabs auto-fill from the last approved record.',
                    style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: Color(0xFF92400E)),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  });

  Widget _stepsBar() => Obx(
    () => Container(
      height: 76,
      padding: const EdgeInsets.fromLTRB(8, 10, 8, 7),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(bottom: BorderSide(color: Color(0xFFC8E5D2))),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: List.generate(_steps.length, (index) {
          final isActive = index == controller.currentStep.value;
          final isComplete = index < controller.currentStep.value;
          return Expanded(
            child: InkWell(
              onTap: () {
                if (index > 0 && controller.otpLocksFields) {
                  Get.snackbar(
                    'Mobile Number Not Verified',
                    'Please verify the mobile number with OTP before continuing.',
                    backgroundColor: Colors.orange,
                    colorText: Colors.white,
                  );
                  return;
                }
                controller.autoSaveLocally();
                controller.currentStep.value = index;
              },
              borderRadius: BorderRadius.circular(10),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Container(
                          height: 2,
                          color: index == 0
                              ? Colors.transparent
                              : isComplete || isActive
                              ? _green
                              : const Color(0xFFC8E5D2),
                        ),
                      ),
                      Container(
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          color: isActive || isComplete ? _green : const Color(0xFFF0FAF4),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: isActive || isComplete ? _green : const Color(0xFFA9D7B9),
                          ),
                        ),
                        child: Icon(
                          isComplete ? Icons.check_rounded : _steps[index].$2,
                          size: 13,
                          color: isActive || isComplete ? Colors.white : const Color(0xFF39845A),
                        ),
                      ),
                      Expanded(
                        child: Container(
                          height: 2,
                          color: index == _steps.length - 1
                              ? Colors.transparent
                              : isComplete
                              ? _green
                              : const Color(0xFFC8E5D2),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    _steps[index].$1,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 8.5,
                      color: isActive ? _green : const Color(0xFF5A8069),
                      fontWeight: isActive ? FontWeight.w800 : FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          );
        }),
      ),
    ),
  );

  Widget _actions() => Obx(
    () => Container(
      height: 76,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: Color(0xFFBFE5CC))),
      ),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton(
              onPressed: controller.currentStep.value == 0
                  ? () => Navigator.maybePop(context)
                  : () => controller.currentStep.value--,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(44),
                foregroundColor: const Color(0xFF14713C),
                side: const BorderSide(color: Color(0xFF9BD5AF)),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              child: Text(
                controller.currentStep.value == 0 ? 'Cancel' : 'Previous',
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ),
          ),
          const SizedBox(width: 7),
          Expanded(
            flex: 2,
            child: OutlinedButton.icon(
              onPressed: controller.isAutoSaving.value ? null : controller.saveDraft,
              icon: const Icon(Icons.save_outlined, size: 16),
              label: const Text('Save Draft', overflow: TextOverflow.ellipsis),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(44),
                foregroundColor: const Color(0xFFB87500),
                side: const BorderSide(color: Color(0xFFFFCE5A)),
                textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
            ),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: FilledButton(
              onPressed: controller.isLoading.value ? null : _next,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(44),
                backgroundColor: _green,
                padding: const EdgeInsets.symmetric(horizontal: 5),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              child: controller.isLoading.value
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          controller.currentStep.value == _steps.length - 1 ? 'Submit' : 'Next',
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(width: 3),
                        Icon(
                          controller.currentStep.value == _steps.length - 1
                              ? Icons.check_circle_outline
                              : Icons.arrow_forward,
                          size: 16,
                        ),
                      ],
                    ),
            ),
          ),
        ],
      ),
    ),
  );

  Future<void> _next() async {
    if (controller.otpLocksFields) {
      Get.snackbar(
        'Mobile Number Not Verified',
        'Please verify the mobile number with OTP before continuing.',
        backgroundColor: Colors.orange,
        colorText: Colors.white,
      );
      return;
    }
    controller.autoSaveLocally();
    if (controller.currentStep.value < _steps.length - 1) {
      controller.currentStep.value++;
      return;
    }
    final success = controller.renewalMode
        ? await controller.submitRenewal()
        : await controller.submitEnrollment();
    if (success && mounted) {
      Navigator.of(context).pop(true);
    }
  }
}
