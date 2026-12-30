import 'package:sarvam/theme/app_colors.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:sarvam/controller/client_enrollment/enrollment_lookups.dart';
import 'package:sarvam/controller/client_enrollment/enrollment_uploads.dart';
import 'package:sarvam/services/enrollment_api_service.dart';
import 'package:sarvam/services/enrollment_local_draft_store.dart';

/// Draft save/restore. Like the web form, typing is autosaved on this phone only
/// ([EnrollmentLocalDraftStore]); `POST /api/clients/draft` runs only from the Save
/// Draft button. The draft body is intentionally flatter than the
/// final-submit body (no requestedCenterId/requestedGroupId/
/// memberGroupStatus/co-applicant-economic-activity fields exist in the
/// backend's draft schema, and the co-applicant phone key there is
/// `nomineePhone`, not `nomineePhoneNumber`) — this mirrors the web app's
/// own draft/submit asymmetry rather than "fixing" it.
mixin EnrollmentDraftMixin on GetxController {
  EnrollmentApiService get api;
  RxMap<String, EnrollmentDocState> get kycDocuments;
  Rxn<String> get draftDbId;

  // Draft save/restore is a "New Member enrollment" concept only — Renewal
  // Loan mode fills these same controllers from an already-approved member's
  // record (see EnrollmentRenewalMixin.loadRenewalPrefill), and without this
  // guard the autosave below would store that renewal data as if it were a
  // fresh in-progress enrollment, and a stale New Member draft for the same mobile number
  // could overwrite the renewal prefill on load. Renewal mode has no draft
  // concept on the web app either.
  bool get renewalMode;

  final isAutoSaving = false.obs;
  final isRestoringDraft = false.obs;
  String? _lastCheckedMobile;
  final lastAutoSavedAt = Rxn<DateTime>();
  /// The last autosave on this phone failed, so only Save Draft protects the data.
  final localSaveFailed = false.obs;
  final _localDrafts = EnrollmentLocalDraftStore();
  Timer? _autoSaveTimer;

  /// Form content already stored (on the phone or the server); equal content is not saved again.
  String? _lastStoredContent;
  bool _submitted = false;

  TextEditingController get mobileNumberCtrl;
  TextEditingController get clientNameCtrl;
  TextEditingController get lastNameCtrl;
  TextEditingController get emailCtrl;
  TextEditingController get dobCtrl;
  TextEditingController get ageCtrl;
  Rxn<String> get gender;
  Rxn<String> get caste;
  Rxn<String> get community;
  Rxn<String> get religion;
  Rxn<String> get qualification;
  Rxn<String> get maritalStatus;
  Rxn<String> get houseStatus;
  TextEditingController get fatherNameCtrl;
  TextEditingController get motherNameCtrl;
  TextEditingController get noOfChildrenCtrl;
  TextEditingController get permanentAddressCtrl;
  TextEditingController get pincodeCtrl;
  TextEditingController get postOfficeCtrl;
  TextEditingController get districtCtrl;
  TextEditingController get stateCtrl;
  TextEditingController get countryCtrl;
  RxString get latitude;
  RxString get longitude;
  Rxn<String> get economicActivityTypeId;
  Rxn<String> get economicActivityId;
  TextEditingController get monthlyFamilyIncomeCtrl;
  TextEditingController get monthlyFamilyExpenseCtrl;
  TextEditingController get spouseNameCtrl;
  TextEditingController get spouseDobCtrl;
  TextEditingController get spouseMobileNumberCtrl;
  Rxn<String> get spouseGender;
  Rxn<String> get spouseEconomicActivityTypeId;
  Rxn<String> get spouseEconomicActivityId;
  TextEditingController get ifscCodeCtrl;
  TextEditingController get bankAcNoCtrl;
  TextEditingController get retypeBankAcNoCtrl;
  TextEditingController get bankNameCtrl;
  TextEditingController get bankBranchCtrl;
  Rxn<String> get bankAccountType;
  TextEditingController get votersIdNoCtrl;
  TextEditingController get caVoterIdNoCtrl;
  TextEditingController get otherIdNoCtrl;
  TextEditingController get caOtherIdNoCtrl;
  TextEditingController get pancardNoCtrl;
  TextEditingController get caPancardNoCtrl;
  TextEditingController get smartCardNoCtrl;
  TextEditingController get nomineeNameCtrl;
  Rxn<String> get nomineeRelation;
  TextEditingController get nomineePhoneNumberCtrl;
  Rxn<String> get nomineeGender;
  TextEditingController get nomineeDateOfBirthCtrl;
  TextEditingController get nomineeAgeCtrl;
  Rxn<String> get coApplicantEconomicActivityTypeId;
  Rxn<String> get coApplicantEconomicActivityId;
  Future<void> onEconomicActivityTypeChanged(
    String? typeId, {
    required EaScope scope,
  });
  Rxn<String> get memberGroupStatus;
  Rxn<String> get requestedCenterId;
  Rxn<String> get requestedGroupId;
  Future<void> onCenterChanged(String? centerId);
  void onLoanProductSelected(String? productId);
  Future<void> onLoanPurposeTypeChanged(String? typeId);
  Rxn<String> get requestedLoanProductId;
  Rxn<String> get requestedLoanProductTypeId;
  RxString get requestedLoanFrequency;
  Rxn<String> get requestedLoanPurposeTypeId;
  Rxn<String> get requestedLoanPurposeId;

  String _formatDob(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    final clean = raw.split('T').first.trim();
    if (clean.contains('-')) {
      final parts = clean.split('-');
      if (parts.length == 3 && parts[0].length == 4) {
        return '${parts[2].padLeft(2, '0')}-${parts[1].padLeft(2, '0')}-${parts[0]}';
      }
    }
    return clean;
  }

  String? _formatDateForApi(String? text) {
    if (text == null || text.trim().isEmpty) return null;
    final str = text.trim();
    final dmy = RegExp(r'^(\d{1,2})[-/](\d{1,2})[-/](\d{4})$');
    final match = dmy.firstMatch(str);
    if (match != null) {
      final day = match.group(1)!.padLeft(2, '0');
      final month = match.group(2)!.padLeft(2, '0');
      final year = match.group(3)!;
      return '$year-$month-$day';
    }
    return str;
  }

  Map<String, dynamic> _buildDraftBody() {
    return {
      'mobileNumber': mobileNumberCtrl.text.trim(),
      'firstName': clientNameCtrl.text.trim(),
      'lastName': lastNameCtrl.text.trim(),
      'email': emailCtrl.text.trim(),
      'dateOfBirth': _formatDateForApi(dobCtrl.text),
      'age': ageCtrl.text.trim(),
      'gender': gender.value,
      'caste': caste.value,
      'community': community.value,
      'religion': religion.value,
      'qualification': qualification.value,
      'maritalStatus': maritalStatus.value,
      'houseStatus': houseStatus.value,
      'fatherName': fatherNameCtrl.text.trim(),
      'motherName': motherNameCtrl.text.trim(),
      'noOfChildren': noOfChildrenCtrl.text.trim(),
      'permanentAddress': permanentAddressCtrl.text.trim(),
      'pincode': pincodeCtrl.text.trim(),
      'postOffice': postOfficeCtrl.text.trim(),
      'district': districtCtrl.text.trim(),
      'state': stateCtrl.text.trim(),
      'country': countryCtrl.text.trim(),
      'latitude': latitude.value,
      'longitude': longitude.value,
      'economicActivityTypeId': economicActivityTypeId.value,
      'economicActivityId': economicActivityId.value,
      'monthlyFamilyIncome': monthlyFamilyIncomeCtrl.text.trim(),
      'monthlyFamilyExpense': monthlyFamilyExpenseCtrl.text.trim(),
      'spouseName': spouseNameCtrl.text.trim(),
      'spouseDob': _formatDateForApi(spouseDobCtrl.text),
      'spouseMobileNumber': spouseMobileNumberCtrl.text.trim(),
      'spouseGender': spouseGender.value,
      'spouseEconomicActivityTypeId': spouseEconomicActivityTypeId.value,
      'spouseEconomicActivityId': spouseEconomicActivityId.value,
      'ifscCode': ifscCodeCtrl.text.trim(),
      'bankAcNo': bankAcNoCtrl.text.trim(),
      'retypeBankAcNo': retypeBankAcNoCtrl.text.trim(),
      'bankName': bankNameCtrl.text.trim(),
      'bankBranch': bankBranchCtrl.text.trim(),
      'bankAccountType': bankAccountType.value,
      'votersIdNo': votersIdNoCtrl.text.trim(),
      'caVoterIdNo': caVoterIdNoCtrl.text.trim(),
      'otherIdNo': otherIdNoCtrl.text.trim(),
      'caOtherIdNo': caOtherIdNoCtrl.text.trim(),
      'pancardNo': pancardNoCtrl.text.trim(),
      'caPancardNo': caPancardNoCtrl.text.trim(),
      'smartCardNo': smartCardNoCtrl.text.trim(),
      'nomineeName': nomineeNameCtrl.text.trim(),
      'nomineeRelation': nomineeRelation.value,
      'nomineePhone': nomineePhoneNumberCtrl.text.trim(),
      'nomineeGender': nomineeGender.value,
      'nomineeDateOfBirth': _formatDateForApi(nomineeDateOfBirthCtrl.text),
      'nomineeAge': nomineeAgeCtrl.text.trim(),
      'coApplicantEconomicActivityTypeId':
          coApplicantEconomicActivityTypeId.value,
      'coApplicantEconomicActivityId': coApplicantEconomicActivityId.value,
      'memberGroupStatus': memberGroupStatus.value,
      'requestedCenterId': requestedCenterId.value,
      'requestedGroupId': requestedGroupId.value,
      'requestedLoanProductId': requestedLoanProductId.value,
      'requestedLoanProductTypeId': requestedLoanProductTypeId.value,
      'requestedLoanFrequency': requestedLoanFrequency.value,
      'requestedLoanPurposeTypeId': requestedLoanPurposeTypeId.value,
      'requestedLoanPurposeId': requestedLoanPurposeId.value,
      'kycDocuments': kycDocuments.entries
          .where((e) => e.value.isUploaded)
          .map(
            (e) => {
              'documentType': e.key,
              'fileUrl': e.value.fileUrl,
              'fileName': e.value.fileName,
              'fileSize': e.value.fileSize,
              'mimeType': e.value.mimeType,
            },
          )
          .toList(),
      if (draftDbId.value != null) 'existingClientId': draftDbId.value,
    };
  }

  void scheduleAutoSave() {
    if (renewalMode || isRestoringDraft.value) return;
    final mobile = mobileNumberCtrl.text.trim();

    // If we just hit 10 digits and haven't checked for a draft yet,
    // trigger the load immediately instead of scheduling a save.
    if (mobile.length == 10 && mobile != _lastCheckedMobile) {
      loadDraftIfExists();
      return;
    }

    if (mobile.length < 10) return;
    _autoSaveTimer?.cancel();
    _autoSaveTimer = Timer(const Duration(milliseconds: 600), autoSaveLocally);
  }

  /// Saves the form on this phone only. Never calls the server.
  Future<void> autoSaveLocally() async {
    _autoSaveTimer?.cancel();
    if (renewalMode || isRestoringDraft.value || _submitted || isClosed) return;
    final mobile = mobileNumberCtrl.text.trim();
    if (mobile.length < 10) return;
    // Read the form before the first await: the screen may be closing.
    final body = _buildDraftBody();
    final content = jsonEncode(body);
    if (content == _lastStoredContent) return;
    try {
      await _localDrafts.save(mobile, body);
      _lastStoredContent = content;
      lastAutoSavedAt.value = DateTime.now();
      localSaveFailed.value = false;
    } catch (e) {
      localSaveFailed.value = true;
      debugPrint('Local draft save failed: $e');
    }
  }

  void startAutoSaveListeners() {
    final textCtrls = [
      mobileNumberCtrl,
      clientNameCtrl,
      lastNameCtrl,
      emailCtrl,
      dobCtrl,
      fatherNameCtrl,
      motherNameCtrl,
      noOfChildrenCtrl,
      permanentAddressCtrl,
      pincodeCtrl,
      postOfficeCtrl,
      districtCtrl,
      stateCtrl,
      monthlyFamilyIncomeCtrl,
      monthlyFamilyExpenseCtrl,
      spouseNameCtrl,
      spouseDobCtrl,
      spouseMobileNumberCtrl,
      ifscCodeCtrl,
      bankAcNoCtrl,
      retypeBankAcNoCtrl,
      votersIdNoCtrl,
      caVoterIdNoCtrl,
      otherIdNoCtrl,
      caOtherIdNoCtrl,
      pancardNoCtrl,
      caPancardNoCtrl,
      smartCardNoCtrl,
      nomineeNameCtrl,
      nomineePhoneNumberCtrl,
      nomineeDateOfBirthCtrl,
    ];
    for (final ctrl in textCtrls) {
      ctrl.addListener(scheduleAutoSave);
    }

    final rxnVars = [
      gender,
      caste,
      community,
      religion,
      qualification,
      maritalStatus,
      houseStatus,
      economicActivityTypeId,
      economicActivityId,
      spouseGender,
      spouseEconomicActivityTypeId,
      spouseEconomicActivityId,
      coApplicantEconomicActivityTypeId,
      coApplicantEconomicActivityId,
      bankAccountType,
      nomineeRelation,
      nomineeGender,
      memberGroupStatus,
      requestedCenterId,
      requestedGroupId,
      requestedLoanProductId,
      requestedLoanProductTypeId,
      requestedLoanPurposeTypeId,
      requestedLoanPurposeId,
    ];
    for (final rxn in rxnVars) {
      ever(rxn, (_) => scheduleAutoSave());
    }

    ever(kycDocuments, (_) => scheduleAutoSave());
  }

  void cancelAutoSaveTimers() {
    _autoSaveTimer?.cancel();
  }

  /// Save Draft button: the only place that writes the draft to the server.
  Future<void> saveDraft() async {
    if (renewalMode || isRestoringDraft.value || isAutoSaving.value) return;
    final mobile = mobileNumberCtrl.text.trim();
    if (mobile.length < 10) {
      Get.snackbar(
        'Mobile number required',
        'Enter at least a 10-digit mobile number before saving a draft.',
        backgroundColor: Colors.orange,
        colorText: Colors.white,
      );
      return;
    }
    isAutoSaving.value = true;
    try {
      // On the phone first, so a failed request loses nothing.
      await autoSaveLocally();
      final body = _buildDraftBody();
      final sent = _contentWithoutId(body);
      final result = await api.saveDraft(body);
      final id = result?['id']?.toString();
      if (id == null) throw Exception('No reply from the server');
      if (!isClosed) {
        draftDbId.value = id;
        final current = _buildDraftBody();
        if (_contentWithoutId(current) == sent) {
          _autoSaveTimer?.cancel();
          _lastStoredContent = jsonEncode(current);
          lastAutoSavedAt.value = null;
          localSaveFailed.value = false;
          await _removeLocalDraft(mobile);
        } else {
          // Edited while the request was running: those edits are not on the server.
          await autoSaveLocally();
        }
      }
      Get.snackbar(
        'Draft Saved',
        'Your progress has been saved as a draft.',
        backgroundColor: AppColors.primary,
        colorText: Colors.white,
      );
    } catch (e) {
      Get.snackbar(
        'Draft Save Failed',
        'Failed to save draft: $e',
        backgroundColor: Colors.redAccent,
        colorText: Colors.white,
      );
    } finally {
      isAutoSaving.value = false;
    }
  }

  String _contentWithoutId(Map<String, dynamic> body) =>
      jsonEncode({...body}..remove('existingClientId'));

  Future<void> _removeLocalDraft(String mobile) async {
    try {
      await _localDrafts.remove(mobile);
    } catch (e) {
      debugPrint('Local draft remove failed: $e');
    }
  }

  Future<EnrollmentLocalDraft?> _loadLocalDraft(String mobile) async {
    try {
      return await _localDrafts.load(mobile);
    } catch (e) {
      debugPrint('Local draft load failed: $e');
      return null;
    }
  }

  /// Both copies exist: the saved draft may have been changed on the web since, so the officer picks.
  Future<bool> _askUsePhoneCopy(DateTime savedAt) async {
    String two(int n) => n.toString().padLeft(2, '0');
    final when =
        '${two(savedAt.day)}-${two(savedAt.month)}-${savedAt.year} ${two(savedAt.hour)}:${two(savedAt.minute)}';
    final usePhone = await Get.dialog<bool>(
      // Not Get.back(): with a snackbar showing it closes that instead of the dialog.
      Builder(
        builder: (context) => AlertDialog(
          title: const Text('Unsaved changes found'),
          content: Text(
            'This phone has changes for this member from $when that were not saved with Save Draft. '
            'Which copy do you want to continue with?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Saved draft'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('This phone'),
            ),
          ],
        ),
      ),
      barrierDismissible: false,
    );
    return usePhone ?? true;
  }

  Future<void> loadDraftIfExists() async {
    if (renewalMode || isRestoringDraft.value) return;
    final mobile = mobileNumberCtrl.text.trim();
    if (mobile.length < 10) {
      _lastCheckedMobile = null;
      return;
    }
    if (mobile == _lastCheckedMobile) return;
    var nothingToRestore = false;

    try {
      isRestoringDraft.value = true;
      _lastCheckedMobile = mobile;

      // Cancel any pending auto-save to prevent overwriting with empty data
      _autoSaveTimer?.cancel();

      final local = await _loadLocalDraft(mobile);
      Map<String, dynamic>? saved;
      try {
        saved = await api.loadDraft(mobile);
      } catch (e) {
        if (local == null) rethrow;
        debugPrint('Saved draft not reachable, using the phone copy: $e');
      }
      if (isClosed) return;

      final usePhone =
          local != null &&
          (saved == null || await _askUsePhoneCopy(local.savedAt));
      if (isClosed) return;
      final draft = usePhone ? local.body : saved;
      if (draft == null) {
        nothingToRestore = true;
        return;
      }
      if (local != null && !usePhone) await _removeLocalDraft(mobile);

      // Always the server's id. Without one (offline, or the draft was deleted) the
      // server finds or creates the draft by mobile number.
      draftDbId.value = (saved?['id'] ?? saved?['dbId'])?.toString();
      clientNameCtrl.text =
          draft['firstName']?.toString() ?? clientNameCtrl.text;
      lastNameCtrl.text = draft['lastName']?.toString() ?? lastNameCtrl.text;
      emailCtrl.text = draft['email']?.toString() ?? emailCtrl.text;
      final dobVal = (draft['dateOfBirth'] ?? draft['dob'])?.toString();
      if (dobVal != null && dobVal.isNotEmpty) {
        dobCtrl.text = _formatDob(dobVal);
      }
      String? matchOption(List<String> options, String? val) {
        if (val == null || val.trim().isEmpty) return null;
        final clean = val.trim();
        if (options.contains(clean)) return clean;
        final lower = clean.toLowerCase();
        for (final opt in options) {
          if (opt.toLowerCase() == lower) return opt;
        }
        return clean;
      }

      gender.value = draft['gender']?.toString() ?? gender.value;
      caste.value = draft['caste']?.toString() ?? caste.value;
      community.value = draft['community']?.toString() ?? community.value;
      religion.value = draft['religion']?.toString() ?? religion.value;
      qualification.value =
          draft['qualification']?.toString() ?? qualification.value;
      final rawMarital = draft['maritalStatus']?.toString();
      if (rawMarital != null && rawMarital.isNotEmpty) {
        maritalStatus.value =
            matchOption([
              'Single',
              'Married',
              'Divorced',
              'Widowed',
            ], rawMarital) ??
            rawMarital;
      }
      houseStatus.value = draft['houseStatus']?.toString() ?? houseStatus.value;
      fatherNameCtrl.text =
          draft['fatherName']?.toString() ?? fatherNameCtrl.text;
      motherNameCtrl.text =
          draft['motherName']?.toString() ?? motherNameCtrl.text;
      noOfChildrenCtrl.text =
          draft['noOfChildren']?.toString() ?? noOfChildrenCtrl.text;
      permanentAddressCtrl.text =
          draft['permanentAddress']?.toString() ?? permanentAddressCtrl.text;
      pincodeCtrl.text = draft['pincode']?.toString() ?? pincodeCtrl.text;
      postOfficeCtrl.text =
          draft['postOffice']?.toString() ?? postOfficeCtrl.text;
      districtCtrl.text = draft['district']?.toString() ?? districtCtrl.text;
      stateCtrl.text = draft['state']?.toString() ?? stateCtrl.text;
      countryCtrl.text = draft['country']?.toString() ?? countryCtrl.text;

      final lat =
          (draft['latitude'] ?? draft['lat'] ?? draft['location']?['latitude'])
              ?.toString();
      if (lat != null && lat.isNotEmpty && lat != 'null') {
        latitude.value = lat;
      }
      final lng =
          (draft['longitude'] ??
                  draft['lng'] ??
                  draft['location']?['longitude'])
              ?.toString();
      if (lng != null && lng.isNotEmpty && lng != 'null') {
        longitude.value = lng;
      }

      final savedClientEaId = draft['economicActivityId']?.toString();
      economicActivityTypeId.value =
          draft['economicActivityTypeId']?.toString() ??
          economicActivityTypeId.value;
      if (economicActivityTypeId.value != null &&
          economicActivityTypeId.value!.isNotEmpty) {
        await onEconomicActivityTypeChanged(
          economicActivityTypeId.value,
          scope: EaScope.client,
        );
      }
      if (savedClientEaId != null && savedClientEaId.isNotEmpty) {
        economicActivityId.value = savedClientEaId;
      }

      monthlyFamilyIncomeCtrl.text =
          draft['monthlyFamilyIncome']?.toString() ??
          monthlyFamilyIncomeCtrl.text;
      monthlyFamilyExpenseCtrl.text =
          draft['monthlyFamilyExpense']?.toString() ??
          monthlyFamilyExpenseCtrl.text;
      spouseNameCtrl.text =
          draft['spouseName']?.toString() ?? spouseNameCtrl.text;

      final spouseDobVal = (draft['spouseDob'] ?? draft['spouseDateOfBirth'])
          ?.toString();
      if (spouseDobVal != null && spouseDobVal.isNotEmpty) {
        spouseDobCtrl.text = _formatDob(spouseDobVal);
      }

      spouseMobileNumberCtrl.text =
          draft['spouseMobileNumber']?.toString() ??
          spouseMobileNumberCtrl.text;
      spouseGender.value =
          draft['spouseGender']?.toString() ?? spouseGender.value;

      final savedSpouseEaId = draft['spouseEconomicActivityId']?.toString();
      spouseEconomicActivityTypeId.value =
          draft['spouseEconomicActivityTypeId']?.toString() ??
          spouseEconomicActivityTypeId.value;
      if (spouseEconomicActivityTypeId.value != null &&
          spouseEconomicActivityTypeId.value!.isNotEmpty) {
        await onEconomicActivityTypeChanged(
          spouseEconomicActivityTypeId.value,
          scope: EaScope.spouse,
        );
      }
      if (savedSpouseEaId != null && savedSpouseEaId.isNotEmpty) {
        spouseEconomicActivityId.value = savedSpouseEaId;
      }

      ifscCodeCtrl.text = draft['ifscCode']?.toString() ?? ifscCodeCtrl.text;
      bankAcNoCtrl.text = draft['bankAcNo']?.toString() ?? bankAcNoCtrl.text;
      retypeBankAcNoCtrl.text =
          draft['retypeBankAcNo']?.toString() ??
          draft['bankAcNo']?.toString() ??
          retypeBankAcNoCtrl.text;
      bankNameCtrl.text = draft['bankName']?.toString() ?? bankNameCtrl.text;
      bankBranchCtrl.text =
          draft['bankBranch']?.toString() ?? bankBranchCtrl.text;
      bankAccountType.value =
          draft['bankAccountType']?.toString() ?? bankAccountType.value;
      votersIdNoCtrl.text =
          draft['votersIdNo']?.toString() ?? votersIdNoCtrl.text;
      caVoterIdNoCtrl.text =
          draft['caVoterIdNo']?.toString() ?? caVoterIdNoCtrl.text;
      otherIdNoCtrl.text = draft['otherIdNo']?.toString() ?? otherIdNoCtrl.text;
      caOtherIdNoCtrl.text =
          draft['caOtherIdNo']?.toString() ?? caOtherIdNoCtrl.text;
      pancardNoCtrl.text = draft['pancardNo']?.toString() ?? pancardNoCtrl.text;
      caPancardNoCtrl.text =
          draft['caPancardNo']?.toString() ?? caPancardNoCtrl.text;
      smartCardNoCtrl.text =
          draft['smartCardNo']?.toString() ?? smartCardNoCtrl.text;
      nomineeNameCtrl.text =
          draft['nomineeName']?.toString() ?? nomineeNameCtrl.text;
      nomineeRelation.value =
          draft['nomineeRelation']?.toString() ?? nomineeRelation.value;
      nomineePhoneNumberCtrl.text =
          draft['nomineePhone']?.toString() ?? nomineePhoneNumberCtrl.text;
      nomineeGender.value =
          draft['nomineeGender']?.toString() ?? nomineeGender.value;

      final nomineeDobVal = (draft['nomineeDateOfBirth'] ?? draft['nomineeDob'])
          ?.toString();
      if (nomineeDobVal != null && nomineeDobVal.isNotEmpty) {
        nomineeDateOfBirthCtrl.text = _formatDob(nomineeDobVal);
      }
      nomineeAgeCtrl.text =
          draft['nomineeAge']?.toString() ?? nomineeAgeCtrl.text;

      final savedCoAppEaId = draft['coApplicantEconomicActivityId']?.toString();
      coApplicantEconomicActivityTypeId.value =
          draft['coApplicantEconomicActivityTypeId']?.toString() ??
          coApplicantEconomicActivityTypeId.value;
      if (coApplicantEconomicActivityTypeId.value != null &&
          coApplicantEconomicActivityTypeId.value!.isNotEmpty) {
        await onEconomicActivityTypeChanged(
          coApplicantEconomicActivityTypeId.value,
          scope: EaScope.coApplicant,
        );
      }
      if (savedCoAppEaId != null && savedCoAppEaId.isNotEmpty) {
        coApplicantEconomicActivityId.value = savedCoAppEaId;
      }

      memberGroupStatus.value =
          draft['memberGroupStatus']?.toString() ??
          draft['groupStatus']?.toString() ??
          memberGroupStatus.value;
      final centerId = (draft['requestedCenterId'] ?? draft['centerId'])
          ?.toString();
      if (centerId != null && centerId.isNotEmpty && centerId != 'null') {
        requestedCenterId.value = centerId;
        await onCenterChanged(centerId);
      }
      final groupId = (draft['requestedGroupId'] ?? draft['groupId'])
          ?.toString();
      if (groupId != null && groupId.isNotEmpty && groupId != 'null') {
        requestedGroupId.value = groupId;
      }

      requestedLoanProductTypeId.value =
          draft['requestedLoanProductTypeId']?.toString() ??
          requestedLoanProductTypeId.value;
      requestedLoanFrequency.value =
          draft['requestedLoanFrequency']?.toString() ??
          requestedLoanFrequency.value;
      requestedLoanProductId.value =
          draft['requestedLoanProductId']?.toString() ??
          requestedLoanProductId.value;
      if (requestedLoanProductId.value != null &&
          requestedLoanProductId.value!.isNotEmpty) {
        onLoanProductSelected(requestedLoanProductId.value);
      }
      requestedLoanPurposeTypeId.value =
          draft['requestedLoanPurposeTypeId']?.toString() ??
          requestedLoanPurposeTypeId.value;
      if (requestedLoanPurposeTypeId.value != null &&
          requestedLoanPurposeTypeId.value!.isNotEmpty) {
        await onLoanPurposeTypeChanged(requestedLoanPurposeTypeId.value);
      }
      requestedLoanPurposeId.value =
          draft['requestedLoanPurposeId']?.toString() ??
          requestedLoanPurposeId.value;

      final docs = draft['kycDocuments'];
      if (docs is List) {
        for (final doc in docs) {
          if (doc is! Map) continue;
          final type = doc['documentType']?.toString();
          final fileUrl = doc['fileUrl']?.toString();
          if (type == null || fileUrl == null || fileUrl.isEmpty) continue;
          kycDocuments[type] = EnrollmentDocState(
            fileUrl: fileUrl,
            fileName: doc['fileName']?.toString(),
            fileSize: doc['fileSize'] is int ? doc['fileSize'] as int : null,
            mimeType: doc['mimeType']?.toString(),
          );
        }
      }

      _lastStoredContent = jsonEncode(_buildDraftBody());
      Get.snackbar(
        'Draft Restored',
        usePhone
            ? 'Unsaved changes on this phone were restored. Tap Save Draft to save them.'
            : 'A saved draft for this mobile number was restored.',
        backgroundColor: AppColors.primary,
        colorText: Colors.white,
      );
    } catch (e) {
      debugPrint('Failed to load draft: $e');
    } finally {
      isRestoringDraft.value = false;
      // Keep what was typed while the lookup was running.
      if (nothingToRestore) scheduleAutoSave();
    }
  }

  Future<void> deleteDraftAfterSubmit() async {
    _submitted = true;
    _autoSaveTimer?.cancel();
    await _removeLocalDraft(mobileNumberCtrl.text.trim());
    final id = draftDbId.value;
    if (id == null) return;
    try {
      await api.deleteDraft(id);
    } catch (e) {
      debugPrint('Failed to delete draft after submit: $e');
    }
  }
}
