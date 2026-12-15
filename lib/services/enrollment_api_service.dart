import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sarvam/constant/api.dart';
import 'package:sarvam/services/api_client.dart';

/// Thrown by [EnrollmentApiService] methods on a non-success response;
/// callers decide how to surface [message] (snackbar, inline field error...).
class EnrollmentApiException implements Exception {
  EnrollmentApiException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Owns every HTTP call the Member Enrollment feature needs (lookups,
/// uniqueness checks, IFSC/pincode, Highmark credit check, KYC upload,
/// enrollment submit, drafts). Kept separate from the GetX controller so the
/// controller file isn't also a ~15-endpoint HTTP client.
class EnrollmentApiService {
  EnrollmentApiService(this._client);

  final ApiClient _client;

  Future<String> _authToken() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('accessToken') ?? '';
  }

  Map<String, String> _authHeaders(String token) => {
    'Authorization': 'Bearer $token',
    'Content-Type': 'application/json',
  };

  /// Unwraps `{success, data, message}`; throws [EnrollmentApiException] with
  /// the backend's message/error when `success` isn't true.
  dynamic _unwrap(Response response) {
    dynamic body = response.body;
    if (body is String) {
      final trimmed = body.trim();
      if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
        try {
          body = jsonDecode(trimmed);
        } catch (_) {}
      }
    }
    if (body is Map && body['success'] == true) {
      return body['data'];
    }
    String message =
        'Request failed${response.statusCode != null ? ' (${response.statusCode})' : ''}';
    if (body is Map) {
      final msg = body['message'] ?? body['error'];
      final details = body['details'];
      if (details is List && details.isNotEmpty) {
        final detailMsgs = details
            .map(
              (d) => d is Map
                  ? (d['message'] ?? (d['path'] is List ? d['path'].join('.') : ''))
                  : d.toString(),
            )
            .where((s) => s.toString().trim().isNotEmpty)
            .join('; ');
        message = '${msg ?? 'Validation Failed'}: $detailMsgs';
      } else if (msg != null) {
        message = msg.toString();
      }
    }
    throw EnrollmentApiException(message);
  }

  /// Resolves a stored KYC `fileUrl` to something actually viewable. New
  /// uploads store a bare, private-GCS-bucket object key (see
  /// `kyc-storage.ts`'s `fileUrl: key`), which `Image.network` can never
  /// load directly — this mints a short-lived signed URL for it. A legacy
  /// `http(s)://` value (pre-GCS-migration Supabase URLs) is already
  /// viewable and is returned unchanged.
  Future<String?> resolveFileUrl(String rawUrlOrKey) async {
    if (rawUrlOrKey.isEmpty) return null;
    if (rawUrlOrKey.startsWith('http://') || rawUrlOrKey.startsWith('https://')) {
      return rawUrlOrKey;
    }
    try {
      final token = await _authToken();
      _client.timeout = const Duration(seconds: 15);
      final response = await _client.get(
        Api.signedUrl(rawUrlOrKey),
        headers: _authHeaders(token),
      );
      final data = _unwrap(response);
      return data is Map ? data['url']?.toString() : null;
    } catch (e) {
      debugPrint('resolveFileUrl error ($rawUrlOrKey): $e');
      return null;
    }
  }

  /// `GET /api/clients/{clientId}/ongoing-loans` — active loans the selected
  /// client already has, surfaced as a warning before a renewal is created.
  Future<List<dynamic>> getOngoingLoans(String clientId) =>
      _getList("${Api.clientsUrl}/$clientId/ongoing-loans");

  /// `GET /api/clients/{clientId}/loans` — comprehensive loan information
  /// including granular arrear and balance details (parity with web dashboard).
  Future<List<dynamic>> getLoans(String clientId) async {
    try {
      final token = await _authToken();
      _client.timeout = const Duration(seconds: 20);
      final response = await _client.get(
        "${Api.clientsUrl}/$clientId/loans",
        headers: _authHeaders(token),
      );
      if (response.statusCode == 404) return <dynamic>[];
      final data = _unwrap(response);
      if (data is Map && data['loans'] is List) {
        return data['loans'];
      }
      return data is List ? data : <dynamic>[];
    } catch (e) {
      debugPrint("EnrollmentApiService getLoans error ($clientId): $e");
      return <dynamic>[];
    }
  }

  Future<List<dynamic>> _getList(String url) async {
    try {
      debugPrint("GET (List): $url");
      final token = await _authToken();
      _client.timeout = const Duration(seconds: 20);
      final response = await _client.get(url, headers: _authHeaders(token));
      if (response.statusCode == 404) return <dynamic>[];
      final data = _unwrap(response);
      return data is List ? data : <dynamic>[];
    } catch (e) {
      debugPrint("EnrollmentApiService _getList error ($url): $e");
      return <dynamic>[];
    }
  }

  Future<Map<String, dynamic>?> _getMap(String url) async {
    try {
      debugPrint("EnrollmentApiService GET (Map): $url");
      final token = await _authToken();
      _client.timeout = const Duration(seconds: 20);
      final response = await _client.get(url, headers: _authHeaders(token));
      debugPrint("EnrollmentApiService Response (${response.statusCode}): ${response.body.length > 200 ? response.body.substring(0, 200) + '...' : response.body}");
      if (response.statusCode == 404) {
        debugPrint("GET (Map) 404 Not Found: $url");
        return null;
      }
      final data = _unwrap(response);
      return data is Map ? Map<String, dynamic>.from(data) : null;
    } catch (e) {
      debugPrint("EnrollmentApiService _getMap error ($url): $e");
      return null;
    }
  }

  // ---------------------------------------------------------------------
  // Lookups
  // ---------------------------------------------------------------------

  Future<List<dynamic>> getApprovedCenters() {
    final url = "${Api.centersUrl}?status=APPROVED&includeInactive=false";
    debugPrint("Member Group Status (Centers) URL: $url");
    return _getList(url);
  }

  Future<List<dynamic>> getGroupsForCenter(
    String centerId, {
    bool availableOnly = true,
  }) async {
    if (centerId.isEmpty) return <dynamic>[];
    final url = "${Api.groupsUrl}?centerId=$centerId&includeInactive=false"
        "${availableOnly ? '&availableOnly=true' : ''}";
    debugPrint("Member Group Status (Groups) URL: $url");
    final availableGroups = await _getList(url);
    if (availableGroups.isNotEmpty || !availableOnly) return availableGroups;
    // Fallback: fetch all active groups in center regardless of spare capacity
    final fallbackUrl = "${Api.groupsUrl}?centerId=$centerId&includeInactive=false";
    debugPrint("Member Group Status (Groups Fallback) URL: $fallbackUrl");
    return _getList(fallbackUrl);
  }

  /// `GET /api/clients` — pass [noCenter] for Tab 1's "awaiting center
  /// assignment" roster, or [centerId] for Tab 2's "clients already in this
  /// center" roster (Center & Group Assignment feature, BM only). Unlike the
  /// other list endpoints, `data` here is `{clients: [...], pagination}`,
  /// not a bare array, so this can't reuse `_getList` as-is.
  Future<List<dynamic>> getClients({
    bool noCenter = false,
    String? centerId,
  }) async {
    try {
      final params = <String>['includeInactive=false', 'pageSize=1000'];
      if (noCenter) params.add('noCenter=true');
      if (centerId != null && centerId.isNotEmpty) params.add('centerId=$centerId');

      final token = await _authToken();
      _client.timeout = const Duration(seconds: 20);
      final response = await _client.get(
        "${Api.clientsUrl}?${params.join('&')}",
        headers: _authHeaders(token),
      );
      if (response.statusCode == 404) return <dynamic>[];
      final data = _unwrap(response);
      final clients = data is Map ? data['clients'] : null;
      return clients is List ? clients : <dynamic>[];
    } catch (e) {
      debugPrint("EnrollmentApiService getClients error: $e");
      return <dynamic>[];
    }
  }

  Future<List<dynamic>> getLoanProductTypes() =>
      _getList("${Api.loanProductTypesUrl}?includeInactive=false");

  Future<List<dynamic>> getProducts(String branchId) {
    if (branchId.isEmpty) return Future.value(<dynamic>[]);
    return _getList("${Api.productsUrl}?branchId=$branchId");
  }

  Future<List<dynamic>> getLoanPurposeTypes() =>
      _getList("${Api.loanPurposeTypesUrl}?includeInactive=false");

  Future<List<dynamic>> getLoanPurposes(String purposeTypeId) {
    if (purposeTypeId.isEmpty) return Future.value(<dynamic>[]);
    return _getList(
      "${Api.loanPurposesUrl}?purposeTypeId=$purposeTypeId&includeInactive=false",
    );
  }

  Future<List<dynamic>> getEconomicActivityTypes() =>
      _getList(Api.economicActivityTypesUrl);

  Future<List<dynamic>> getEconomicActivities(String activityTypeId) {
    if (activityTypeId.isEmpty) return Future.value(<dynamic>[]);
    return _getList("${Api.economicActivitiesUrl}?activityTypeId=$activityTypeId");
  }

  Future<Map<String, dynamic>?> lookupIfsc(String code) =>
      _getMap("${Api.ifscUrl}?code=$code");

  /// Direct call to the public India Post pincode API — deliberately NOT
  /// routed through [ApiClient] so our bearer token is never sent to a
  /// third-party host.
  Future<Map<String, dynamic>?> lookupPincode(String pincode) async {
    final url = "${Api.pincodeLookupUrl}/$pincode";
    debugPrint("Pincode Lookup URL: $url");
    final plain = GetConnect(timeout: const Duration(seconds: 15));
    final response = await plain.get(url);
    final body = response.body;
    if (body is List && body.isNotEmpty && body.first is Map) {
      return Map<String, dynamic>.from(body.first as Map);
    }
    return null;
  }

  Future<List<dynamic>> getEnrollmentValidationConfig() =>
      _getList(Api.enrollmentValidationUrl);

  // ---------------------------------------------------------------------
  // Member mobile OTP (mobile-app-member-otp.pdf)
  // ---------------------------------------------------------------------

  /// `GET /api/clients/mobile-otp?mobile=` — already verified in the last 30
  /// days? If so, don't ask for an OTP again.
  Future<bool> isMobileOtpVerified(String mobile) async {
    final data = await _getMap(
      "${Api.clientsUrl}/mobile-otp?mobile=${Uri.encodeQueryComponent(mobile)}",
    );
    return data?['verified'] == true;
  }

  /// `POST /api/clients/mobile-otp` — send (or resend) the OTP. Throws
  /// [EnrollmentApiException] with the server's reason (e.g. resend
  /// cooldown, hourly limit, OTP switched off) on failure.
  Future<void> sendMobileOtp(String mobile) async {
    final token = await _authToken();
    _client.timeout = const Duration(seconds: 15);
    final response = await _client.post(
      "${Api.clientsUrl}/mobile-otp",
      {'mobile': mobile},
      headers: _authHeaders(token),
    );
    _unwrap(response);
  }

  /// `POST /api/clients/mobile-otp/verify` — 6-digit OTP, 3 tries, 5 minute
  /// validity. Throws [EnrollmentApiException] with the server's reason
  /// (wrong code, expired, too many tries) on failure.
  Future<void> verifyMobileOtp(String mobile, String otp) async {
    final token = await _authToken();
    _client.timeout = const Duration(seconds: 15);
    final response = await _client.post(
      "${Api.clientsUrl}/mobile-otp/verify",
      {'mobile': mobile, 'otp': otp},
      headers: _authHeaders(token),
    );
    _unwrap(response);
  }

  // ---------------------------------------------------------------------
  // Identity uniqueness
  // ---------------------------------------------------------------------

  Future<Map<String, dynamic>> checkIdentityUniqueness({
    required String field,
    required String value,
    required String side,
    String? siblingValue,
  }) async {
    final token = await _authToken();
    _client.timeout = const Duration(seconds: 15);
    final response = await _client.post(
      Api.checkIdentityUniquenessUrl,
      {
        'field': field,
        'value': value,
        'side': side,
        if (siblingValue != null && siblingValue.isNotEmpty)
          'siblingValue': siblingValue,
      },
      headers: _authHeaders(token),
    );
    final data = _unwrap(response);
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  // ---------------------------------------------------------------------
  // Highmark / credit check
  // ---------------------------------------------------------------------

  Future<Map<String, dynamic>> runHighmarkCheck(
    Map<String, dynamic> body,
  ) async {
    final token = await _authToken();
    _client.timeout = const Duration(seconds: 45);
    final response = await _client.post(
      Api.highmarkCheckUrl,
      body,
      headers: _authHeaders(token),
    );
    final data = _unwrap(response);
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>?> getLatestHighmarkReport(String aadhaar) =>
      _getMap("${Api.highmarkLatestUrl}?aadhaar=$aadhaar");

  /// `GET /api/highmark/history?clientId=` — every past Highmark pull for
  /// this client (the client's own db `id`, not the display `clientId`
  /// code), newest first, mirroring `HighmarkHistoryButton` on the web
  /// approval workbench.
  Future<List<dynamic>> getHighmarkHistory(String clientDbId) =>
      _getList("${Api.highmarkHistoryUrl}?clientId=$clientDbId");

  /// `GET /api/highmark/html?id=` — CRIF's own printable ("original") report
  /// for one pull, as an HTML page. Returns null when that pull has none (an
  /// older pull, or one served by Surepass): a normal case, not an error, the
  /// same as on the web. Throws [EnrollmentApiException] when the request fails.
  Future<String?> getHighmarkOriginalHtml(String reportId) async {
    final token = await _authToken();
    // The page is large (hundreds of KB), so allow more time than a plain call.
    _client.timeout = const Duration(seconds: 60);
    final response = await _client.get(
      "${Api.highmarkHtmlUrl}?id=${Uri.encodeQueryComponent(reportId)}",
      headers: _authHeaders(token),
    );
    final data = _unwrap(response);
    final html = data is Map ? data['html'] : null;
    return html is String && html.trim().isNotEmpty ? html : null;
  }

  // ---------------------------------------------------------------------
  // KYC document upload
  // ---------------------------------------------------------------------

  Future<Map<String, dynamic>> uploadKycDocument({
    required List<int> bytes,
    required String filename,
    required String contentType,
    required String documentType,
    required String owner,
    String? clientId,
  }) async {
    final token = await _authToken();
    final formData = FormData({
      'file': MultipartFile(
        bytes,
        filename: filename,
        contentType: contentType,
      ),
      'clientId': clientId ?? 'pending-client',
      'documentType': documentType,
      'isEnrollment': clientId == null ? 'true' : 'false',
      'owner': owner,
    });
    debugPrint('API_DEBUG: uploadKycDocument formData: clientId=${clientId ?? 'pending-client'}, documentType=$documentType, owner=$owner');
    _client.timeout = const Duration(seconds: 60);
    final response = await _client.post(
      Api.kycUploadUrl,
      formData,
      headers: {'Authorization': 'Bearer $token'},
    );
    final data = _unwrap(response);
    debugPrint('API_DEBUG: uploadKycDocument response data: $data');
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  /// `POST /api/approval/clients/{clientId}/documents/{documentId}/reupload`
  /// — FDO replaces a KYC document a reviewer flagged RETAKE_REQUIRED.
  /// `documentId` is the existing `KYCDocument.id`, not the document type —
  /// the client detail response's `kycDocuments[].id` — and `clientId` is
  /// the same display client code used by the other `/approval/clients/...`
  /// endpoints. Only valid while the client's approvalStatus is one of the
  /// `*_RETAKE_REQUIRED` stages; the server resets this document's flagged
  /// decision(s) back to PENDING on success, but does not itself advance
  /// the client's overall approvalStatus — call [submitClientApprovalAction]
  /// with `FDO_RESUBMIT` once every flagged document has been re-uploaded.
  Future<Map<String, dynamic>> reuploadKycDocument({
    required String clientId,
    required String documentId,
    required List<int> bytes,
    required String filename,
    required String contentType,
    String? documentNumber,
  }) async {
    final token = await _authToken();
    final formData = FormData({
      'file': MultipartFile(bytes, filename: filename, contentType: contentType),
      if (documentNumber != null && documentNumber.isNotEmpty)
        'documentNumber': documentNumber,
    });
    _client.timeout = const Duration(seconds: 60);
    final response = await _client.post(
      "${Api.approvalClientsUrl}/$clientId/documents/$documentId/reupload",
      formData,
      headers: {'Authorization': 'Bearer $token'},
    );
    final data = _unwrap(response);
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  /// `DELETE /api/clients/{clientId}/kyc-documents?documentId={documentId}`
  /// — Deletes a KYC document from the client's record. Used in Member Updates
  /// to provide parity with the web app's explicit document removal.
  Future<void> deleteKycDocument({
    required String clientId,
    required String documentId,
  }) async {
    final token = await _authToken();
    _client.timeout = const Duration(seconds: 20);
    final response = await _client.delete(
      "${Api.clientsUrl}/$clientId/kyc-documents?documentId=$documentId",
      headers: _authHeaders(token),
    );
    _unwrap(response);
  }

  // ---------------------------------------------------------------------
  // Enrollment submit
  // ---------------------------------------------------------------------

  Future<Map<String, dynamic>> submitEnrollment(
    Map<String, dynamic> body,
  ) async {
    final token = await _authToken();
    _client.timeout = const Duration(seconds: 45);
    final response = await _client.post(
      Api.clientEnrollmentUrl,
      body,
      headers: _authHeaders(token),
    );
    final data = _unwrap(response);
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  // ---------------------------------------------------------------------
  // Center & Group Assignment (BM only)
  // ---------------------------------------------------------------------

  /// `POST /api/client-operations/center-group-assign` — assigns a center
  /// AND an existing group (with spare capacity) to clients that currently
  /// have no center. Each entry: `{clientDbId, centerId, groupId}`.
  Future<Map<String, dynamic>> submitCenterGroupAssignments(
    List<Map<String, dynamic>> assignments,
  ) async {
    final token = await _authToken();
    _client.timeout = const Duration(seconds: 30);
    final response = await _client.post(
      Api.centerGroupAssignUrl,
      {'assignments': assignments},
      headers: _authHeaders(token),
    );
    final data = _unwrap(response);
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  /// `POST /api/client-operations/group-assign` — reassigns/unassigns
  /// clients already in [centerId] to a different group within the same
  /// center. Each entry: `{clientId, groupId?}` — omit/empty `groupId`
  /// means "remove from group".
  Future<Map<String, dynamic>> submitGroupReassignments(
    String centerId,
    List<Map<String, dynamic>> assignments,
  ) async {
    final token = await _authToken();
    _client.timeout = const Duration(seconds: 30);
    final response = await _client.post(
      Api.groupAssignUrl,
      {'centerId': centerId, 'assignments': assignments},
      headers: _authHeaders(token),
    );
    final data = _unwrap(response);
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  // ---------------------------------------------------------------------
  // Member Approval (client enrollment approval chain)
  // ---------------------------------------------------------------------

  /// `GET /api/approval/queue?allBranch=true&...` — the BM's flat approval
  /// queue (server auto-scopes to `SUBMITTED`/`PENDING_BM_REVIEW`/
  /// `BM_RETAKE_REQUIRED` clients in the BM's own branch). Unlike the other
  /// list endpoints, `data` is `{level, items: [...], totalPending,
  /// pagination}`, not a bare array.
  Future<List<dynamic>> getApprovalQueue({String search = ''}) async {
    try {
      final params = <String>['allBranch=true', 'page=1', 'limit=100'];
      if (search.isNotEmpty) params.add('search=${Uri.encodeQueryComponent(search)}');

      final token = await _authToken();
      _client.timeout = const Duration(seconds: 20);
      final response = await _client.get(
        "${Api.approvalQueueUrl}?${params.join('&')}",
        headers: _authHeaders(token),
      );
      if (response.statusCode == 404) return <dynamic>[];
      final data = _unwrap(response);
      final items = data is Map ? data['items'] : null;
      return items is List ? items : <dynamic>[];
    } catch (e) {
      debugPrint("EnrollmentApiService getApprovalQueue error: $e");
      return <dynamic>[];
    }
  }

  /// `GET /api/clients/{clientId}` — get full details for a client.
  Future<Map<String, dynamic>?> getClientDetail(String clientId) {
    final url = "${Api.clientsUrl}/$clientId";
    debugPrint("Member Group Status (Client Detail) URL: $url");
    return _getMap(url);
  }

  /// `GET /api/clients/{clientId}/kyc-documents?scope=all` — fetch all KYC documents.
  Future<List<dynamic>> getKycDocuments(String clientId) async {
    try {
      final url = "${Api.clientsUrl}/$clientId/kyc-documents?scope=all";
      debugPrint("GET KYC Documents: $url");
      final token = await _authToken();
      _client.timeout = const Duration(seconds: 20);
      final response = await _client.get(url, headers: _authHeaders(token));
      final data = _unwrap(response);
      if (data is Map && data['documents'] is List) {
        return data['documents'];
      }
      return <dynamic>[];
    } catch (e) {
      debugPrint("EnrollmentApiService getKycDocuments error ($clientId): $e");
      return <dynamic>[];
    }
  }

  /// `PATCH /api/clients/{clientId}` — update client details.
  /// If [restartApprovalOnEdit] is true, it restarts the approval workflow.
  Future<Map<String, dynamic>> patchClientDetail(
    String clientId,
    Map<String, dynamic> body, {
    bool restartApprovalOnEdit = false,
  }) async {
    final token = await _authToken();
    _client.timeout = const Duration(seconds: 45);
    final url =
        "${Api.clientsUrl}/$clientId${restartApprovalOnEdit ? '?restartApprovalOnEdit=true' : ''}";
    debugPrint("PATCH: $url");
    final response = await _client.patch(
      url,
      body,
      headers: _authHeaders(token),
    );
    final data = _unwrap(response);
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  /// `GET /api/approval/clients/{clientId}` — `clientId` here is the
  /// *business* client id string (e.g. "3-1-1-2"), not the DB id.
  Future<Map<String, dynamic>?> getApprovalClientDetail(String clientId) =>
      _getMap("${Api.approvalClientsUrl}/$clientId");

  /// `POST /api/approval/clients/{clientId}/action` — BM-relevant actions:
  /// `BM_SUBMIT_TO_AM`, `BM_RETAKE`, `BM_REJECT`. `remarks` required for
  /// RETAKE/REJECT.
  Future<Map<String, dynamic>> submitClientApprovalAction(
    String clientId,
    String action, {
    String? remarks,
  }) async {
    final token = await _authToken();
    _client.timeout = const Duration(seconds: 30);
    final response = await _client.post(
      "${Api.approvalClientsUrl}/$clientId/action",
      {
        'action': action,
        if (remarks != null && remarks.isNotEmpty) 'remarks': remarks,
      },
      headers: _authHeaders(token),
    );
    final data = _unwrap(response);
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  /// `POST /api/approval/clients/bulk-action` — execute stage-level action
  /// on multiple clients at once.
  Future<Map<String, dynamic>> submitBulkClientApprovalAction(
    List<String> clientIds,
    String action, {
    String? remarks,
  }) async {
    final token = await _authToken();
    _client.timeout = const Duration(seconds: 45);
    final response = await _client.post(
      "${Api.approvalClientsUrl}/bulk-action",
      {
        'clientIds': clientIds,
        'action': action,
        if (remarks != null && remarks.isNotEmpty) 'remarks': remarks,
      },
      headers: _authHeaders(token),
    );
    final data = _unwrap(response);
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  /// `POST /api/approval/clients/{clientId}/documents/{documentId}/review` —
  /// per-document decision by the currently signed-in reviewer (BM writes
  /// `bmDecision`, AM writes `amDecision`, etc. — resolved server-side from
  /// the caller's role). `decision` is one of `VERIFIED`, `RETAKE_REQUIRED`,
  /// `DELETED`, `REJECTED`; `remark` is mandatory for anything but VERIFIED.
  Future<Map<String, dynamic>> reviewKycDocument(
    String clientId,
    String documentId,
    String decision, {
    String? remark,
  }) async {
    final token = await _authToken();
    _client.timeout = const Duration(seconds: 30);
    final response = await _client.post(
      "${Api.approvalClientsUrl}/$clientId/documents/$documentId/review",
      {
        'decision': decision,
        if (remark != null && remark.isNotEmpty) 'remark': remark,
      },
      headers: _authHeaders(token),
    );
    final data = _unwrap(response);
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  // ---------------------------------------------------------------------
  // Co-Applicant Approval
  // ---------------------------------------------------------------------

  /// `GET /api/co-applicants/approval-queue` — BM's own-branch co-applicants
  /// currently pending at the BM stage. Plain array, not paginated.
  Future<List<dynamic>> getCoApplicantApprovalQueue() =>
      _getList(Api.coApplicantApprovalQueueUrl);

  /// `POST /api/co-applicants/{id}/action` — `id` is the co-applicant's DB
  /// id (not the client's). `action` is lowercase `'approve'`/`'reject'` —
  /// a different casing convention than the client action route above.
  /// `remarks` required only for `'reject'`.
  Future<Map<String, dynamic>> submitCoApplicantAction(
    String id,
    String action, {
    String? remarks,
  }) async {
    final token = await _authToken();
    _client.timeout = const Duration(seconds: 30);
    final response = await _client.post(
      "${Api.coApplicantsUrl}/$id/action",
      {
        'action': action,
        if (remarks != null && remarks.isNotEmpty) 'remarks': remarks,
      },
      headers: _authHeaders(token),
    );
    final data = _unwrap(response);
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  // ---------------------------------------------------------------------
  // Storage (signed URLs for private-bucket KYC documents)
  // ---------------------------------------------------------------------

  /// `GET /api/storage/signed-url?key=` — resolves a private-bucket object
  /// key into a short-lived viewable URL. Legacy `https://` values pass
  /// through unchanged server-side.
  Future<String?> getSignedUrl(String key) async {
    final result = await _getMap(
      "${Api.signedUrlUrl}?key=${Uri.encodeQueryComponent(key)}",
    );
    return result?['url']?.toString();
  }

  // ---------------------------------------------------------------------
  // Drafts
  // ---------------------------------------------------------------------

  Future<Map<String, dynamic>?> saveDraft(Map<String, dynamic> body) async {
    final token = await _authToken();
    _client.timeout = const Duration(seconds: 30);
    final response = await _client.post(
      Api.clientDraftUrl,
      body,
      headers: _authHeaders(token),
    );
    final data = _unwrap(response);
    return data is Map ? Map<String, dynamic>.from(data) : null;
  }

  Future<Map<String, dynamic>?> loadDraft(String mobile) async {
    final token = await _authToken();
    _client.timeout = const Duration(seconds: 20);
    final response = await _client.get(
      "${Api.clientDraftUrl}?mobile=$mobile",
      headers: _authHeaders(token),
    );
    final body = response.body;
    if (body is Map && body['success'] == true) {
      final data = body['data'];
      return data is Map ? Map<String, dynamic>.from(data) : null;
    }
    // A "no draft found" response is not an error condition for callers.
    return null;
  }

  Future<void> deleteDraft(String id) async {
    final token = await _authToken();
    _client.timeout = const Duration(seconds: 15);
    await _client.delete(
      "${Api.clientDraftUrl}?id=$id",
      headers: _authHeaders(token),
    );
  }
}
