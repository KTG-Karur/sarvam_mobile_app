import 'dart:async';

import 'package:sarvam/theme/app_colors.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:sarvam/services/enrollment_api_service.dart';

/// Which "slot" an economic-activity-type→activity cascade belongs to — the
/// web app renders this exact cascade 3 independent times (client, spouse,
/// co-applicant), each with its own selection state.
enum EaScope { client, spouse, coApplicant }

/// Remote-lookup state (centers, groups, products, economic activities, ...)
/// + the cascading-dropdown invalidation logic + the enrollment-validation
/// required-field config + identity-uniqueness/IFSC/pincode side effects.
mixin EnrollmentLookupsMixin on GetxController {
  EnrollmentApiService get api;

  // Implemented by the main controller class.
  Future<String> currentBranchId();

  // Overridden by EnrollmentRenewalMixin (mixed in after this one on
  // ClientEnrollmentController, so its getter wins) — no OTP on a renewal
  // (guide: "No OTP for renewal loans"). Defaults to false for any other
  // class mixing this in without renewal support (e.g.
  // MemberUpdateController), which never reads [otpLocksFields] anyway.
  bool get renewalMode => false;

  // Referenced from the main controller class (all fields declared there).
  Rxn<String> get memberGroupStatus;
  Rxn<String> get requestedCenterId;
  Rxn<String> get requestedGroupId;
  Rxn<String> get economicActivityTypeId;
  Rxn<String> get economicActivityId;
  Rxn<String> get spouseEconomicActivityTypeId;
  Rxn<String> get spouseEconomicActivityId;
  Rxn<String> get coApplicantEconomicActivityTypeId;
  Rxn<String> get coApplicantEconomicActivityId;
  Rxn<String> get requestedLoanProductTypeId;
  Rxn<String> get requestedLoanProductId;
  RxString get requestedLoanFrequency;
  Rxn<String> get requestedLoanPurposeTypeId;
  Rxn<String> get requestedLoanPurposeId;
  Rxn<Map<String, dynamic>> get selectedProduct;
  TextEditingController get dobCtrl;
  TextEditingController get fatherNameCtrl;
  Rxn<String> get gender;
  TextEditingController get permanentAddressCtrl;
  TextEditingController get pancardNoCtrl;
  TextEditingController get votersIdNoCtrl;
  TextEditingController get pincodeCtrl;
  TextEditingController get postOfficeCtrl;
  TextEditingController get stateCtrl;
  TextEditingController get districtCtrl;
  TextEditingController get ifscCodeCtrl;
  TextEditingController get bankNameCtrl;
  TextEditingController get bankBranchCtrl;
  RxBool get isFetchingIfsc;
  RxBool get ifscLocked;
  RxString get ifscLookupAddress;
  RxList<String> get postOfficeOptions;
  RxBool get isFetchingPincode;
  TextEditingController get mobileNumberCtrl;
  TextEditingController get otherIdNoCtrl;
  TextEditingController get clientNameCtrl;
  TextEditingController get lastNameCtrl;
  RxBool get highmarkConsent;
  Rxn<Map<String, dynamic>> get highmarkReport;
  RxBool get isRunningCreditCheck;
  RxBool get isLoadingLatestReport;

  final approvedCenters = <dynamic>[].obs;
  final groupsForCenter = <dynamic>[].obs;
  final loanProductTypes = <dynamic>[].obs;
  final productsForBranch = <dynamic>[].obs;
  final isLoadingProducts = false.obs;
  final productsLoadMessage = RxnString();
  final loanPurposeTypes = <dynamic>[].obs;
  final loanPurposesForType = <dynamic>[].obs;
  final economicActivityTypes = <dynamic>[].obs;
  final economicActivitiesForType = <dynamic>[].obs;
  final spouseEconomicActivitiesForType = <dynamic>[].obs;
  final coApplicantEconomicActivitiesForType = <dynamic>[].obs;
  final RxMap<String, bool> requiredFieldMap = <String, bool>{}.obs;

  // Member mobile OTP (mobile-app-member-otp.pdf). `otpRequired` comes from
  // the same /api/enrollment-validation call that fills [requiredFieldMap]
  // (fieldKey "memberMobileOtp") — re-read every time the enrolment screen
  // opens, per the guide. `otpVerified` covers both "already verified
  // within 30 days" (checked on load / on a mobile-number change) and
  // "verified just now in this session".
  final RxBool otpRequired = false.obs;
  final RxBool otpVerified = false.obs;
  final RxBool otpSending = false.obs;
  final RxBool otpVerifying = false.obs;
  final RxnString otpError = RxnString();
  final RxInt otpResendSecondsLeft = 0.obs;
  Timer? _otpResendTimer;
  // The mobile number the current otpVerified==true actually applies to —
  // changing the field must ask again (guide: "If the mobile number is
  // changed, verify again").
  String? _otpVerifiedForMobile;

  /// True while the OTP gate should block everything on the Member Details
  /// tab except the mobile number field itself and the OTP controls.
  bool get otpLocksFields =>
      otpRequired.value && !renewalMode && !otpVerified.value;

  Future<void> onMobileNumberChanged(String value) async {
    final mobile = value.trim();
    if (mobile != _otpVerifiedForMobile) {
      otpVerified.value = false;
      otpError.value = null;
    }
    if (!otpRequired.value || renewalMode) return;
    if (mobile.length != 10) return;
    try {
      final verified = await api.isMobileOtpVerified(mobile);
      if (verified) {
        otpVerified.value = true;
        _otpVerifiedForMobile = mobile;
      }
    } catch (e) {
      debugPrint('isMobileOtpVerified failed: $e');
    }
  }

  Future<void> sendMobileOtp() async {
    final mobile = mobileNumberCtrl.text.trim();
    if (mobile.length != 10) {
      otpError.value = 'Enter a valid 10-digit mobile number';
      return;
    }
    otpSending.value = true;
    otpError.value = null;
    try {
      await api.sendMobileOtp(mobile);
      _startResendCooldown();
    } on EnrollmentApiException catch (e) {
      otpError.value = e.message;
    } catch (e) {
      otpError.value = 'Could not send OTP. Please try again.';
    } finally {
      otpSending.value = false;
    }
  }

  Future<bool> verifyMobileOtp(String otp) async {
    final mobile = mobileNumberCtrl.text.trim();
    otpVerifying.value = true;
    otpError.value = null;
    try {
      await api.verifyMobileOtp(mobile, otp);
      otpVerified.value = true;
      _otpVerifiedForMobile = mobile;
      return true;
    } on EnrollmentApiException catch (e) {
      otpError.value = e.message;
      return false;
    } catch (e) {
      otpError.value = 'Could not verify OTP. Please try again.';
      return false;
    } finally {
      otpVerifying.value = false;
    }
  }

  void _startResendCooldown() {
    _otpResendTimer?.cancel();
    otpResendSecondsLeft.value = 30;
    _otpResendTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (otpResendSecondsLeft.value <= 1) {
        otpResendSecondsLeft.value = 0;
        timer.cancel();
      } else {
        otpResendSecondsLeft.value--;
      }
    });
  }

  void disposeOtpTimer() => _otpResendTimer?.cancel();

  static const Map<String, String> _webToMobileFieldKeys = {
    'coApplicantRelation': 'nomineeRelation',
    'coApplicantName': 'nomineeName',
    'coApplicantMobileNumber': 'nomineePhoneNumber',
    'coApplicantGender': 'nomineeGender',
    'coApplicantDob': 'nomineeDateOfBirth',
    'coApplicantAge': 'nomineeAge',
  };

  static const Set<String> _defaultRequiredFields = {
    'mobileNumber',
    'firstName',
    'lastName',
    'otherIdNo',
    'dateOfBirth',
    'gender',
    'permanentAddress',
    'pincode',
    'postOffice',
    'state',
    'district',
    'country',
    'economicActivityTypeId',
    'economicActivityId',
    'maritalStatus',
    'monthlyFamilyIncome',
    'ifscCode',
    'bankAcNo',
    'bankName',
    'requestedCenterId',
    'requestedLoanProductId',
    'nomineeName',
    'nomineePhoneNumber',
    'nomineeRelation',
    'nomineeGender',
    'nomineeDateOfBirth',
  };

  bool isRequired(String fieldKey, {bool? defaultValue}) {
    if (requiredFieldMap.containsKey(fieldKey)) {
      return requiredFieldMap[fieldKey] ?? false;
    }
    for (final entry in _webToMobileFieldKeys.entries) {
      if (entry.value == fieldKey && requiredFieldMap.containsKey(entry.key)) {
        return requiredFieldMap[entry.key] ?? false;
      }
    }
    return defaultValue ?? _defaultRequiredFields.contains(fieldKey);
  }

  Future<void> loadStaticLookups() async {
    await Future.wait([
      _loadApprovedCenters(),
      _loadLoanProductTypes(),
      _loadLoanPurposeTypes(),
      _loadEconomicActivityTypes(),
      _loadRequiredFieldMap(),
    ]);
  }

  Future<void> _loadRequiredFieldMap() async {
    try {
      final rows = await api.getEnrollmentValidationConfig();
      final map = <String, bool>{};
      for (final row in rows) {
        if (row is Map && row['fieldKey'] != null) {
          final k = row['fieldKey'].toString();
          final val = row['isRequired'] == true;
          map[k] = val;
          final mobileKey = _webToMobileFieldKeys[k];
          if (mobileKey != null) {
            map[mobileKey] = val;
          }
        }
      }
      requiredFieldMap.assignAll(map);
      otpRequired.value = map['memberMobileOtp'] ?? true;
      if (otpRequired.value && !renewalMode) {
        final mobile = mobileNumberCtrl.text.trim();
        if (mobile.length == 10) {
          unawaited(onMobileNumberChanged(mobile));
        }
      }
    } catch (e) {
      debugPrint('Failed to load enrollment validation config: $e');
    }
  }

  Future<void> _loadApprovedCenters() async {
    try {
      approvedCenters.assignAll(await api.getApprovedCenters());
    } catch (e) {
      debugPrint('Failed to load centers: $e');
    }
  }

  Future<void> _loadLoanProductTypes() async {
    try {
      loanProductTypes.assignAll(await api.getLoanProductTypes());
    } catch (e) {
      debugPrint('Failed to load loan product types: $e');
    }
  }

  Future<void> _loadLoanPurposeTypes() async {
    try {
      loanPurposeTypes.assignAll(await api.getLoanPurposeTypes());
    } catch (e) {
      debugPrint('Failed to load loan purpose types: $e');
    }
  }

  Future<void> _loadEconomicActivityTypes() async {
    try {
      economicActivityTypes.assignAll(await api.getEconomicActivityTypes());
    } catch (e) {
      debugPrint('Failed to load economic activity types: $e');
    }
  }

  /// Centers filtered to zero-client only when starting a brand new center.
  List<dynamic> get filteredCenters {
    if (memberGroupStatus.value != 'NEW_CENTER_NEW_MEMBER') {
      return approvedCenters;
    }
    return approvedCenters
        .where((c) => (c is Map ? (c['clientCount'] ?? 0) : 0) == 0)
        .toList();
  }

  /// Groups filtered to zero-member only when starting a brand new center.
  List<dynamic> get filteredGroups {
    if (memberGroupStatus.value != 'NEW_CENTER_NEW_MEMBER') {
      return groupsForCenter;
    }
    return groupsForCenter
        .where((g) => (g is Map ? (g['memberCount'] ?? 0) : 0) == 0)
        .toList();
  }

  /// Products filtered client-side by the chosen product type + frequency
  /// (the `/api/products` endpoint has no server-side filter for either).
  List<dynamic> get filteredProducts {
    return productsForBranch.where((p) {
      if (p is! Map) return false;
      final typeId =
          p['loanProductTypeId'] ?? (p['loanProductType'] is Map ? p['loanProductType']['id'] : null);
      final matchesType = requestedLoanProductTypeId.value == null ||
          typeId == requestedLoanProductTypeId.value;
      final matchesFrequency = (p['frequency']?.toString().toLowerCase()) ==
          requestedLoanFrequency.value.toLowerCase();
      return matchesType && matchesFrequency;
    }).toList();
  }

  void onMemberGroupStatusChanged(String? status) {
    memberGroupStatus.value = status;
    requestedCenterId.value = null;
    requestedGroupId.value = null;
    groupsForCenter.clear();
  }

  Future<void> onCenterChanged(String? centerId) async {
    requestedCenterId.value = centerId;
    requestedGroupId.value = null;
    groupsForCenter.clear();
    if (centerId == null || centerId.isEmpty) return;
    try {
      groupsForCenter.assignAll(await api.getGroupsForCenter(centerId));
    } catch (e) {
      debugPrint('Failed to load groups for center: $e');
    }
  }

  Future<void> loadProductsForBranch(String branchId) async {
    if (branchId.isEmpty) return;
    try {
      productsForBranch.assignAll(await api.getProducts(branchId));
    } catch (e) {
      debugPrint('Failed to load products: $e');
    }
  }

  /// Why the Loan Product dropdown has nothing to pick, in words an FDO can
  /// act on — `null` while there are options. The dropdown itself silently
  /// ignores taps when empty, which read as "unable to select".
  String? get loanProductEmptyReason {
    if (isLoadingProducts.value) return 'Loading loan products…';
    if (filteredProducts.isNotEmpty) return null;
    if (productsLoadMessage.value != null) return productsLoadMessage.value;
    if (productsForBranch.isNotEmpty) {
      return 'No ${requestedLoanFrequency.value} products for this product '
          'type in your branch. Try another frequency or product type.';
    }
    return null;
  }

  /// (Re)loads the branch's product list. The one-shot load at startup can
  /// come back empty (slow network, expired token, branch id not saved yet)
  /// and was never retried, leaving the dropdown dead for the whole session.
  Future<void> ensureProductsLoaded({bool force = false}) async {
    if (isLoadingProducts.value) return;
    if (!force && productsForBranch.isNotEmpty) return;
    isLoadingProducts.value = true;
    productsLoadMessage.value = null;
    try {
      final branchId = await currentBranchId();
      if (branchId.isEmpty) {
        productsLoadMessage.value =
            'Your branch could not be determined. Please log out and log in again.';
        return;
      }
      final list = await api.getProducts(branchId);
      productsForBranch.assignAll(list);
      if (list.isEmpty) {
        productsLoadMessage.value =
            'No loan products are available for your branch. Check your '
            'connection and tap to retry; if it persists, ask admin to map '
            'products to this branch (Branch Product Map).';
      }
    } catch (e) {
      debugPrint('Failed to load products: $e');
      productsLoadMessage.value = 'Could not load loan products. Tap to retry.';
    } finally {
      isLoadingProducts.value = false;
    }
  }

  void onLoanProductTypeChanged(String? typeId) {
    requestedLoanProductTypeId.value = typeId;
    requestedLoanProductId.value = null;
    selectedProduct.value = null;
  }

  void onLoanProductSelected(String? productId) {
    requestedLoanProductId.value = productId;
    if (productId == null) {
      selectedProduct.value = null;
      return;
    }
    Map<String, dynamic>? match;
    for (final p in filteredProducts) {
      if (p is Map && '${p['id']}' == productId) {
        match = Map<String, dynamic>.from(p);
        break;
      }
    }
    selectedProduct.value = match;
  }

  /// Mirrors `computeTenureMonths` in `ClientEnrollmentForm.tsx` — must stay
  /// numerically identical to the web app's display value.
  int computeTenureMonths(int numberOfDues, String frequency) {
    final freq = frequency.toLowerCase();
    if (freq == 'weekly') return (numberOfDues / 4.33).ceil();
    if (freq == 'biweekly') return (numberOfDues / 2.17).ceil();
    if (freq == 'daily') return (numberOfDues / 30).ceil();
    if (freq == 'quarterly') return numberOfDues * 3;
    return numberOfDues;
  }

  Future<void> onLoanPurposeTypeChanged(String? typeId) async {
    requestedLoanPurposeTypeId.value = typeId;
    requestedLoanPurposeId.value = null;
    loanPurposesForType.clear();
    if (typeId == null || typeId.isEmpty) return;
    try {
      loanPurposesForType.assignAll(await api.getLoanPurposes(typeId));
    } catch (e) {
      debugPrint('Failed to load loan purposes: $e');
    }
  }

  Future<void> onEconomicActivityTypeChanged(
    String? typeId, {
    required EaScope scope,
  }) async {
    switch (scope) {
      case EaScope.client:
        economicActivityTypeId.value = typeId;
        economicActivityId.value = null;
        economicActivitiesForType.clear();
        break;
      case EaScope.spouse:
        spouseEconomicActivityTypeId.value = typeId;
        spouseEconomicActivityId.value = null;
        spouseEconomicActivitiesForType.clear();
        break;
      case EaScope.coApplicant:
        coApplicantEconomicActivityTypeId.value = typeId;
        coApplicantEconomicActivityId.value = null;
        coApplicantEconomicActivitiesForType.clear();
        break;
    }
    if (typeId == null || typeId.isEmpty) return;
    try {
      final activities = await api.getEconomicActivities(typeId);
      switch (scope) {
        case EaScope.client:
          economicActivitiesForType.assignAll(activities);
          break;
        case EaScope.spouse:
          spouseEconomicActivitiesForType.assignAll(activities);
          break;
        case EaScope.coApplicant:
          coApplicantEconomicActivitiesForType.assignAll(activities);
          break;
      }
    } catch (e) {
      debugPrint('Failed to load economic activities: $e');
    }
  }

  Future<void> onPincodeChanged(String pincode) async {
    if (pincode.length != 6) {
      if (pincode.isEmpty) {
        postOfficeOptions.clear();
        postOfficeCtrl.clear();
        stateCtrl.clear();
        districtCtrl.clear();
      }
      return;
    }
    isFetchingPincode.value = true;
    try {
      final result = await api.lookupPincode(pincode);
      final status = result?['Status']?.toString();
      if (result == null || status != 'Success') {
        postOfficeOptions.clear();
        return;
      }
      final offices = result['PostOffice'];
      if (offices is List && offices.isNotEmpty) {
        postOfficeOptions.assignAll(
          offices.map((o) => (o as Map)['Name'].toString()),
        );
        // Automatically set the first post office name when pincode is entered/changed.
        final first = offices.first as Map;
        final name = first['Name']?.toString() ?? '';
        final state = first['State']?.toString() ?? '';
        final district = first['District']?.toString() ?? '';

        postOfficeCtrl.text = name;
        stateCtrl.text = state;
        districtCtrl.text = district;
        
        // Force UI update
        postOfficeCtrl.selection = TextSelection.fromPosition(TextPosition(offset: name.length));
      }
    } catch (e) {
      debugPrint('Pincode lookup failed: $e');
    } finally {
      isFetchingPincode.value = false;
    }
  }

  Future<void> onIfscChanged(String rawCode) async {
    final code = rawCode.trim().toUpperCase();
    final isValidFormat = RegExp(r'^[A-Z]{4}0[A-Z0-9]{6}$').hasMatch(code);
    if (!isValidFormat) {
      ifscLocked.value = false;
      ifscLookupAddress.value = '';
      return;
    }
    isFetchingIfsc.value = true;
    try {
      final result = await api.lookupIfsc(code);
      if (result != null) {
        bankNameCtrl.text = result['bankName']?.toString() ?? '';
        bankBranchCtrl.text = result['branchName']?.toString() ?? '';
        ifscLookupAddress.value = result['address']?.toString() ?? '';
        ifscLocked.value = true;
      } else {
        ifscLocked.value = false;
        ifscLookupAddress.value = '';
      }
    } catch (e) {
      ifscLocked.value = false;
      ifscLookupAddress.value = '';
      debugPrint('IFSC lookup failed: $e');
    } finally {
      isFetchingIfsc.value = false;
    }
  }

  Future<void> checkUnique(
    String fieldKey,
    String field,
    String side,
    String value, {
    String? sibling,
  }) async {
    if (value.trim().isEmpty) return;
    try {
      final result = await api.checkIdentityUniqueness(
        field: field,
        value: value.trim(),
        side: side,
        siblingValue: sibling,
      );
      if (result['isDuplicate'] == true) {
        Get.snackbar(
          'Duplicate $fieldKey',
          result['message']?.toString() ?? 'This value is already in use.',
          backgroundColor: Colors.orange,
          colorText: Colors.white,
        );
      }
    } catch (e) {
      debugPrint('Uniqueness check failed for $fieldKey: $e');
    }
  }

  Future<void> loadLatestHighmarkIfAny() async {
    final aadhaar = otherIdNoCtrl.text.trim();
    if (aadhaar.length != 12) return;
    isLoadingLatestReport.value = true;
    try {
      highmarkReport.value = await api.getLatestHighmarkReport(aadhaar);
    } catch (e) {
      debugPrint('Failed to load latest Highmark report: $e');
    } finally {
      isLoadingLatestReport.value = false;
    }
  }

  Future<void> runCreditCheck() async {
    if (!highmarkConsent.value) {
      Get.snackbar(
        'Consent Required',
        'Client consent is required before running a credit check.',
        backgroundColor: Colors.orange,
        colorText: Colors.white,
      );
      return;
    }
    final aadhaar = otherIdNoCtrl.text.trim();
    final phone = mobileNumberCtrl.text.trim();
    final firstName = clientNameCtrl.text.trim();
    final lastName = lastNameCtrl.text.trim();
    final dob = dobCtrl.text.trim();
    final fatherName = fatherNameCtrl.text.trim();
    final genderVal = gender.value;
    final pan = pancardNoCtrl.text.trim();
    final voterId = votersIdNoCtrl.text.trim();
    final addressLine = permanentAddressCtrl.text.trim();
    final city = districtCtrl.text.trim();
    final state = stateCtrl.text.trim();
    final pin = pincodeCtrl.text.trim().replaceAll(RegExp(r'\D'), '');

    if (firstName.isEmpty) {
      Get.snackbar(
        'First Name Required',
        'Please enter the client\'s First Name on Tab 1 before running credit check.',
        backgroundColor: Colors.orange,
        colorText: Colors.white,
      );
      return;
    }
    if (aadhaar.length != 12 || phone.length < 10) {
      Get.snackbar(
        'Missing Details',
        'A valid 12-digit Aadhaar and mobile number are required to run a credit check.',
        backgroundColor: Colors.orange,
        colorText: Colors.white,
      );
      return;
    }

    if (dob.isEmpty) {
      Get.snackbar(
        'DOB Required',
        'Please enter the client\'s Date of Birth on Tab 1 before running credit check.',
        backgroundColor: Colors.orange,
        colorText: Colors.white,
      );
      return;
    }

    final stateCode = _getStateCode(state);
    if (addressLine.isEmpty || city.isEmpty || stateCode == null || pin.length != 6) {
      Get.snackbar(
        'Complete Address Required',
        'A complete address (House No, City, valid State, and 6-digit Pincode) is required on Tab 1.',
        backgroundColor: Colors.orange,
        colorText: Colors.white,
      );
      return;
    }

    isRunningCreditCheck.value = true;
    try {
      final payload = <String, dynamic>{
        'firstName': firstName,
        'lastName': lastName.isEmpty ? firstName : lastName,
        'aadhaar': aadhaar,
        'phone': phone,
        'consentObtained': true,
        'dob': dob,
        'address': {
          'line': addressLine.length > 150 ? addressLine.substring(0, 150) : addressLine,
          'city': city.length > 50 ? city.substring(0, 50) : city,
          'state': stateCode,
          'pin': pin,
        },
      };

      if (genderVal != null) {
        final g = _mapGender(genderVal);
        if (g != null) payload['gender'] = g;
      }
      if (pan.isNotEmpty) payload['pan'] = pan.toUpperCase();
      if (voterId.isNotEmpty) payload['voterId'] = voterId;
      if (fatherName.isNotEmpty) payload['fatherName'] = fatherName;

      highmarkReport.value = await api.runHighmarkCheck(payload);
      Get.snackbar(
        'Credit Check Complete',
        'Highmark report retrieved successfully.',
        backgroundColor: AppColors.primary,
        colorText: Colors.white,
      );
    } catch (e) {
      Get.snackbar(
        'Credit Check Failed',
        'Failed to run credit check: $e',
        backgroundColor: Colors.redAccent,
        colorText: Colors.white,
      );
    } finally {
      isRunningCreditCheck.value = false;
    }
  }

  static const Map<String, String> _stateCodeMap = {
    'andhra pradesh': 'AP',
    'arunachal pradesh': 'AR',
    'assam': 'AS',
    'bihar': 'BR',
    'chhattisgarh': 'CG',
    'goa': 'GA',
    'gujarat': 'GJ',
    'haryana': 'HR',
    'himachal pradesh': 'HP',
    'jammu and kashmir': 'JK',
    'jammu & kashmir': 'JK',
    'jharkhand': 'JH',
    'karnataka': 'KA',
    'kerala': 'KL',
    'madhya pradesh': 'MP',
    'maharashtra': 'MH',
    'manipur': 'MN',
    'meghalaya': 'ML',
    'mizoram': 'MZ',
    'nagaland': 'NL',
    'odisha': 'OR',
    'orissa': 'OR',
    'punjab': 'PB',
    'rajasthan': 'RJ',
    'sikkim': 'SK',
    'tamil nadu': 'TN',
    'tamilnadu': 'TN',
    'telangana': 'TS',
    'tripura': 'TR',
    'uttarakhand': 'UK',
    'uttar pradesh': 'UP',
    'west bengal': 'WB',
    'andaman and nicobar islands': 'AN',
    'andaman & nicobar islands': 'AN',
    'chandigarh': 'CH',
    'dadra and nagar haveli': 'DN',
    'daman and diu': 'DD',
    'dadra and nagar haveli and daman and diu': 'DD',
    'delhi': 'DL',
    'nct of delhi': 'DL',
    'new delhi': 'DL',
    'lakshadweep': 'LD',
    'puducherry': 'PY',
    'pondicherry': 'PY',
    'ladakh': 'LA',
  };

  String? _getStateCode(String? state) {
    if (state == null || state.trim().isEmpty) return null;
    final s = state.trim();
    final upper = s.toUpperCase();
    final validCodes = _stateCodeMap.values.toSet()..add('OD');
    if (upper.length == 2 && validCodes.contains(upper)) return upper;
    return _stateCodeMap[s.toLowerCase()];
  }

  String? _mapGender(String? g) {
    if (g == null) return null;
    final val = g.trim().toLowerCase();
    if (val == 'male' || val == 'm') return 'M';
    if (val == 'female' || val == 'f') return 'F';
    if (val == 'other' || val == 'o' || val == 'transgender') return 'O';
    return null;
  }
}
