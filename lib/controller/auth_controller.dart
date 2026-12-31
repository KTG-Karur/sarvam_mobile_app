import 'package:sarvam/services/device_identity.dart';
import 'package:sarvam/services/device_session.dart';
import 'package:sarvam/services/tracking_diagnostics.dart';
import 'package:sarvam/theme/app_colors.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:sarvam/constant/api.dart';
import 'package:sarvam/view/auth/login_screen.dart';
import 'package:sarvam/services/face_biometric_service.dart';
import 'package:sarvam/services/permission_service.dart';
import 'package:sarvam/services/secure_session_service.dart';
import 'package:sarvam/services/tracking_service.dart';

/// Admin decision on a user's request to re-register / update their face.
enum FaceReRegStatus { none, pending, approved, rejected }

class AuthController extends GetxController {
  final GetConnect _connect = GetConnect();
  final RxBool isLoading = false.obs;

  bool _validMpin(String value) => RegExp(r'^\d{4}$').hasMatch(value);

  /// Requests a one-time login/reset challenge. The server owns expiry and
  /// Requests a one-time login/reset challenge.
  Future<bool> sendOtp({required String destination, required String purpose}) async {
    if (destination.trim().isEmpty) return false;
    try {
      isLoading.value = true;
      _connect.timeout = const Duration(seconds: 15);
      final response = await _connect.post(Api.otpSendUrl, {
        'destination': destination.trim(),
        'purpose': purpose,
        'deviceId': await getOrCreateDeviceId(),
      });
      final body = response.body is Map ? response.body as Map : const {};
      if ((response.statusCode == 200 || response.statusCode == 201) && body['success'] != false) {
        final id = (body['data'] is Map ? body['data']['challengeId'] : body['challengeId'])?.toString();
        if (id != null && id.isNotEmpty) {
          await SecureSessionService.saveOtpChallenge(id);
        }
        final devOtp = (body['data'] is Map ? body['data']['otp'] : body['otp'])?.toString();
        Get.snackbar(
          'OTP Sent',
          devOtp != null && devOtp.isNotEmpty
              ? 'OTP sent to registered mobile. (Dev OTP: $devOtp)'
              : 'OTP has been sent to your registered mobile number.',
          snackPosition: SnackPosition.BOTTOM,
          backgroundColor: AppColors.primary,
          colorText: Colors.white,
          duration: const Duration(seconds: 4),
        );
        return true;
      }
      _showAuthError('OTP', body['message']?.toString() ?? 'Unable to send OTP. Please try again.');
      return false;
    } catch (_) {
      _showAuthError('OTP', 'Unable to send OTP. Check your network connection and try again.');
      return false;
    } finally {
      isLoading.value = false;
    }
  }

  Future<bool> verifyOtp({required String otp, required String purpose}) async {
    final normalizedOtp = otp.trim();
    if (!RegExp(r'^\d{4,6}$').hasMatch(normalizedOtp)) {
      _showAuthError('Invalid OTP', 'Enter the OTP sent to your registered mobile number.');
      return false;
    }
    if (isLoading.value) return false;

    try {
      isLoading.value = true;
      _connect.timeout = const Duration(seconds: 15);
      final challengeId = await SecureSessionService.readOtpChallenge() ?? '';
      final response = await _connect.post(Api.otpVerifyUrl, {
        'otp': normalizedOtp,
        'purpose': purpose,
        'challengeId': challengeId,
        'deviceId': await getOrCreateDeviceId(),
      });
      final body = response.body is Map ? response.body as Map : const {};
      if ((response.statusCode == 200 || response.statusCode == 201) && body['success'] != false) {
        await SecureSessionService.clearOtpChallenge();
        return true;
      }
      _showAuthError('OTP verification', body['message']?.toString() ?? 'This OTP is invalid, expired, or has already been used.');
      return false;
    } catch (_) {
      _showAuthError('OTP verification', 'Unable to verify OTP. Check your network connection and try again.');
      return false;
    } finally {
      isLoading.value = false;
    }
  }

  void _showAuthError(String title, String message) => Get.snackbar(title, message,
      snackPosition: SnackPosition.BOTTOM, backgroundColor: Colors.redAccent, colorText: Colors.white);

  /// This phone's id, read from the phone itself (see [DeviceIdentity]).
  Future<String> getOrCreateDeviceId() async =>
      (await DeviceIdentity.refresh()).deviceId;

  static bool _signingOutRemovedPhone = false;

  static AuthController _instance() => Get.isRegistered<AuthController>()
      ? Get.find<AuthController>()
      : Get.put(AuthController());

  /// Signs out a phone the server no longer accepts for this account, and says
  /// why. Unsent fixes stay on the phone.
  static Future<void> signOutRemovedPhone(String message) async {
    if (_signingOutRemovedPhone) return;
    _signingOutRemovedPhone = true;
    try {
      await _instance().logout();
      await DeviceSession.clear();
      Get.dialog(
        AlertDialog(
          title: const Text('Signed out'),
          content: Text(message),
          actions: [
            TextButton(onPressed: () => Get.back(), child: const Text('OK')),
          ],
        ),
      );
    } catch (e) {
      debugPrint('Could not sign out a removed phone: $e');
    } finally {
      _signingOutRemovedPhone = false;
    }
  }

  /// Signs out if the background service (or an earlier run) was told this
  /// phone was removed. Returns true when it did.
  static Future<bool> signOutIfPhoneRemoved() async {
    final message = await DeviceSession.pending();
    if (message == null) return false;
    await signOutRemovedPhone(message);
    return true;
  }

  Future<bool> login({
    required String employeeId,
    required String password,
    String? deviceId,
  }) async {
    try {
      isLoading.value = true;

      // Adjust timeout if needed
      _connect.timeout = const Duration(seconds: 15);

      final ids = await DeviceIdentity.refresh();
      final String effectiveDeviceId = (deviceId != null && deviceId.isNotEmpty)
          ? deviceId
          : ids.deviceId;
      await DeviceSession.clear();

      final Map<String, dynamic> payload = {
        "employeeId": employeeId,
        "password": password,
        "deviceId": effectiveDeviceId,
        if (ids.legacyDeviceId != null) "legacyDeviceId": ids.legacyDeviceId,
      };

      final response = await _connect.post(
        Api.mobileLoginUrl,
        payload,
      );

      if (response.statusCode == 200 || response.statusCode == 201) {
        final body = response.body;
        if (body != null && body['success'] == true) {
          final data = body['data'] is Map ? body['data'] : body;
          final accessToken = data['accessToken'];
          final refreshToken = data['refreshToken'];
          final user = data['user'];
          final branch = data['branch'];

          final bool isMpinSet = data['isMpinSet'] ?? (user != null && user['isMpinSet'] == true);
          final bool requiresMpinSetup = data['requiresMpinSetup'] ?? (!isMpinSet);

          final tokenVal = accessToken?.toString();
          if (tokenVal != null) {
            debugPrint('Login Success.');
          }

          final prefs = await SharedPreferences.getInstance();
          await SecureSessionService.saveTokens(
            accessToken: tokenVal, refreshToken: refreshToken?.toString());

          // Server-allowlisted FDO: the session above is already final — no
          // MPIN setup, face training or face verification follows.
          if (data['directLogin'] == true) {
            await prefs.setBool('directLogin', true);
          } else {
            await prefs.remove('directLogin');
          }

          if (user != null) {
            await prefs.setString('userId', user['id'] ?? '');
            await prefs.setString('employeeId', user['employeeId'] ?? '');
            await prefs.setString('mobileNumber', user['mobileNumber'] ?? '');
            await prefs.setString('email', user['email'] ?? '');
            await prefs.setString('firstName', user['firstName'] ?? '');
            await prefs.setString('lastName', user['lastName'] ?? '');
            await prefs.setString('role', user['role'] ?? '');
            await prefs.setString('rbacRoleName', user['rbacRoleName'] ?? '');

            final assignedBranchIds = user['assignedBranchIds'];
            if (assignedBranchIds is List && assignedBranchIds.isNotEmpty) {
              await prefs.setStringList(
                'assignedBranchIds',
                assignedBranchIds.map((e) => e.toString()).toList(),
              );
            } else {
              await prefs.remove('assignedBranchIds');
            }
          }

          if (branch != null) {
            await prefs.setString('branchId', branch['id'] ?? '');
            await prefs.setString('branchName', branch['name'] ?? '');
            await prefs.setString('branchCode', branch['code'] ?? '');
          }

          final returnedDeviceId = data['deviceId'] ?? (data['user'] is Map ? data['user']['deviceId'] : null) ?? effectiveDeviceId;
          if (returnedDeviceId != null && returnedDeviceId.toString().isNotEmpty) {
            await prefs.setString('deviceId', returnedDeviceId.toString());
          }

          if (requiresMpinSetup || !isMpinSet) {
            await prefs.setBool('isMpinSet', false);
            return true;
          }

          return true;
        }
      }

      String errorMsg = 'Login failed. Invalid credentials.';
      if (response.status.connectionError) {
        errorMsg = 'Network error. Please check internet connection.';
      } else if (response.body != null && response.body is Map) {
        final body = response.body;
        final data = body['data'] is Map ? body['data'] : body;
        final setupToken = data['mpinSetupToken'] ?? body['mpinSetupToken'];
        final loginToken = data['mpinLoginToken'] ?? body['mpinLoginToken'];
        final accessToken = setupToken ?? loginToken ?? data['accessToken'] ?? body['accessToken'];
        final user = data['user'] ?? body['user'];
        final String code = body['code']?.toString() ?? '';

        final prefs = await SharedPreferences.getInstance();
        await prefs.remove('directLogin');
        if (accessToken != null && accessToken.toString().isNotEmpty) {
          final tokenVal = accessToken.toString();
          debugPrint('MPIN Pending Token saved.');
          await SecureSessionService.savePendingToken(tokenVal);
        }

        if (user != null && user is Map) {
          if (user['id'] != null) await prefs.setString('userId', user['id'].toString());
          if (user['employeeId'] != null) await prefs.setString('employeeId', user['employeeId'].toString());
          if (user['firstName'] != null) await prefs.setString('firstName', user['firstName'].toString());
          if (user['lastName'] != null) await prefs.setString('lastName', user['lastName'].toString());
          if (user['role'] != null) await prefs.setString('role', user['role'].toString());
        }

        if (body['error'] != null && body['error'].toString().isNotEmpty) {
          errorMsg = body['error'].toString();
        } else if (body['message'] != null && body['message'].toString().isNotEmpty) {
          errorMsg = body['message'].toString();
        } else if (response.statusText != null && response.statusText!.isNotEmpty) {
          errorMsg = response.statusText!;
        }

        final String lowerError = errorMsg.toLowerCase();

        // 0. Check Single Device Access Control block
        if (code == 'DEVICE_ACCESS_DENIED' ||
            data['canRequestAccess'] == true ||
            lowerError.contains('registered on another device') ||
            lowerError.contains('already registered on another device')) {
          showDeviceAccessDeniedDialog(
            employeeId: employeeId,
            password: password,
            deviceId: effectiveDeviceId,
            hasPendingRequest: data['hasPendingRequest'] == true,
          );
          return false;
        }

        // 1. Check if MPIN setup is required (MPIN not created yet)
        if (code == 'MPIN_NOT_SET' ||
            data['requiresMpinSetup'] == true ||
            lowerError.contains('mpin is not set') ||
            lowerError.contains('create a new') ||
            lowerError.contains('setup mpin')) {
          await prefs.setBool('isMpinSet', false);
          Get.snackbar(
            'MPIN Required',
            'MPIN is not set. Redirecting to set a 4-digit MPIN...',
            snackPosition: SnackPosition.BOTTOM,
            backgroundColor: AppColors.primary,
            colorText: Colors.white,
            duration: const Duration(seconds: 2),
          );
          return true;
        }

        // 2. Check if MPIN verification is required (MPIN already created)
        if (code == 'MPIN_REQUIRED' ||
            data['mpinRequired'] == true ||
            lowerError.contains('please enter your mpin') ||
            lowerError.contains('enter your mpin') ||
            lowerError.contains('mpin_required')) {
          await prefs.setBool('isMpinSet', true);
          Get.snackbar(
            'Credentials Verified',
            'Please enter your 4-digit MPIN to complete login.',
            snackPosition: SnackPosition.BOTTOM,
            backgroundColor: AppColors.primary,
            colorText: Colors.white,
            duration: const Duration(seconds: 2),
          );
          return true;
        }
      } else if (response.statusText != null && response.statusText!.isNotEmpty) {
        errorMsg = response.statusText!;
      }

      Get.snackbar(
        'Login Failed',
        errorMsg,
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.redAccent.withValues(alpha: 0.9),
        colorText: Colors.white,
      );
      return false;
    } catch (e) {
      Get.snackbar(
        'Error',
        'An error occurred: $e',
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.redAccent.withValues(alpha: 0.9),
        colorText: Colors.white,
      );
      return false;
    } finally {
      isLoading.value = false;
    }
  }

  /// Mobile login function accepting employeeId, password, and deviceId
  Future<bool> mobileLogin({
    required String employeeId,
    required String password,
    required String deviceId,
  }) async {
    return login(
      employeeId: employeeId,
      password: password,
      deviceId: deviceId,
    );
  }

  /// Displays the Access Denied dialog when an account is registered on another device.
  void showDeviceAccessDeniedDialog({
    required String employeeId,
    required String password,
    required String deviceId,
    bool hasPendingRequest = false,
  }) {
    Get.dialog(
      AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16.r)),
        title: Row(
          children: [
            Container(
              padding: EdgeInsets.all(8.w),
              decoration: const BoxDecoration(
                color: Color(0xFFFFEBEE),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.no_cell_outlined,
                color: Colors.redAccent,
                size: 24.sp,
              ),
            ),
            SizedBox(width: 12.w),
            Expanded(
              child: Text(
                'Access Denied',
                style: TextStyle(
                  fontSize: 18.sp,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFF0F172A),
                ),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'This account is already registered on another device. Please contact the Admin to get access on this device.',
              style: TextStyle(
                fontSize: 14.sp,
                color: const Color(0xFF475569),
                height: 1.4,
              ),
            ),
            if (hasPendingRequest) ...[
              SizedBox(height: 12.h),
              Container(
                padding: EdgeInsets.all(10.w),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF7ED),
                  borderRadius: BorderRadius.circular(8.r),
                  border: Border.all(color: const Color(0xFFFFEDD5)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.hourglass_top_rounded, color: Colors.orange, size: 16.sp),
                    SizedBox(width: 8.w),
                    Expanded(
                      child: Text(
                        'A request is already pending Admin approval.',
                        style: TextStyle(fontSize: 12.sp, color: Colors.orange.shade900),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Get.back(),
            child: Text(
              'Cancel',
              style: TextStyle(color: const Color(0xFF64748B), fontSize: 14.sp),
            ),
          ),
          ElevatedButton(
            onPressed: () async {
              Get.back();
              await requestDeviceAccess(
                employeeId: employeeId,
                password: password,
                deviceId: deviceId,
              );
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8.r)),
              elevation: 0,
            ),
            child: Text(
              hasPendingRequest ? 'Re-send Request' : 'Request Admin Access',
              style: TextStyle(color: Colors.white, fontSize: 14.sp, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
      barrierDismissible: true,
    );
  }

  /// Submits a request to Admin for device access/swap approval.
  Future<bool> requestDeviceAccess({
    required String employeeId,
    required String password,
    required String deviceId,
    String? deviceName,
  }) async {
    try {
      isLoading.value = true;
      _connect.timeout = const Duration(seconds: 15);
      final response = await _connect.post(Api.deviceAccessRequestUrl, {
        'employeeId': employeeId,
        'password': password,
        'deviceId': deviceId,
        'deviceName': deviceName ?? 'Mobile Device',
      });

      final body = response.body is Map ? response.body as Map : const {};
      if ((response.statusCode == 200 || response.statusCode == 201) && body['success'] != false) {
        Get.snackbar(
          'Request Submitted',
          body['message']?.toString() ?? 'Device access request submitted. Please wait for Admin approval.',
          snackPosition: SnackPosition.BOTTOM,
          backgroundColor: AppColors.primary,
          colorText: Colors.white,
          duration: const Duration(seconds: 4),
        );
        return true;
      }

      _showAuthError(
        'Request Failed',
        body['error']?.toString() ?? body['message']?.toString() ?? 'Failed to submit device access request.',
      );
      return false;
    } catch (e) {
      _showAuthError('Error', 'Unable to submit request. Check network connection and try again.');
      return false;
    } finally {
      isLoading.value = false;
    }
  }

  /// Setup MPIN for authenticated user (POST /api/mobile/mpin/setup)
  Future<bool> setupMpin({
    required String mpin,
    required String confirmMpin,
  }) async {
    if (!_validMpin(mpin) || mpin != confirmMpin) {
      _showAuthError('MPIN setup', 'MPIN must be four digits and both entries must match.');
      return false;
    }
    try {
      isLoading.value = true;
      final prefs = await SharedPreferences.getInstance();
      final token = await SecureSessionService.readPendingToken() ?? await SecureSessionService.readAccessToken();

      if (token == null || token.isEmpty) {
        Get.snackbar(
          'Authentication Required',
          'Please sign in with your password to set a new MPIN.',
          snackPosition: SnackPosition.BOTTOM,
          backgroundColor: Colors.redAccent,
          colorText: Colors.white,
          duration: const Duration(seconds: 3),
        );
        await prefs.setBool('isMpinSet', false);
        Get.offAll(() => const LoginScreen());
        return false;
      }

      final response = await _connect.post(
        Api.mpinSetupUrl,
        {
          "mpin": mpin,
          "confirmMpin": confirmMpin,
        },
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
      );

      final removed = DeviceSession.removalMessage(
        response.statusCode,
        response.body,
      );
      if (removed != null) {
        await signOutRemovedPhone(removed);
        return false;
      }

      if (response.statusCode == 200 || response.statusCode == 201) {
        final body = response.body;
        if (body != null && body['success'] == true) {
          final data = body['data'];
          if (data != null && data['accessToken'] != null) {
            final tokenVal = data['accessToken'].toString();
            debugPrint('MPIN Setup Success.');
            await SecureSessionService.saveTokens(accessToken: tokenVal);
          }
          if (data != null && data['refreshToken'] != null) {
            await SecureSessionService.saveTokens(refreshToken: data['refreshToken'].toString());
          }
          await prefs.setBool('isMpinSet', true);
          await SecureSessionService.clearPendingToken();
          return true;
        }
      }

      if (response.statusCode == 401 || response.statusCode == 409) {
        Get.snackbar(
          'Authentication Required',
          'Please sign in with your password to set a new MPIN.',
          snackPosition: SnackPosition.BOTTOM,
          backgroundColor: Colors.redAccent,
          colorText: Colors.white,
          duration: const Duration(seconds: 3),
        );
        await prefs.setBool('isMpinSet', false);
        Get.offAll(() => const LoginScreen());
        return false;
      }

      String errorMsg = 'Failed to set MPIN.';
      if (response.body != null && response.body is Map) {
        final body = response.body;
        if (body['error'] != null && body['error'].toString().isNotEmpty) {
          errorMsg = body['error'].toString();
        } else if (body['message'] != null && body['message'].toString().isNotEmpty) {
          errorMsg = body['message'].toString();
        } else if (response.statusText != null && response.statusText!.isNotEmpty) {
          errorMsg = response.statusText!;
        }
      } else if (response.statusText != null && response.statusText!.isNotEmpty) {
        errorMsg = response.statusText!;
      }

      Get.snackbar(
        'MPIN Setup Failed',
        errorMsg,
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.redAccent,
        colorText: Colors.white,
      );
      return false;
    } catch (e) {
      Get.snackbar('Error', 'An error occurred: $e', snackPosition: SnackPosition.BOTTOM);
      return false;
    } finally {
      isLoading.value = false;
    }
  }

  /// Verify MPIN for authenticated user (POST /api/mobile/mpin/verify)
  Future<bool> verifyMpin({
    required String mpin,
  }) async {
    if (!_validMpin(mpin)) {
      _showAuthError('Invalid MPIN', 'MPIN must be exactly four digits.');
      return false;
    }
    try {
      isLoading.value = true;
      final prefs = await SharedPreferences.getInstance();
      final token = await SecureSessionService.readPendingToken() ?? await SecureSessionService.readAccessToken();

      final response = await _connect.post(
        Api.mpinVerifyUrl,
        {
          "mpin": mpin,
        },
        headers: {
          'Content-Type': 'application/json',
          if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
        },
      );

      final removed = DeviceSession.removalMessage(
        response.statusCode,
        response.body,
      );
      if (removed != null) {
        await signOutRemovedPhone(removed);
        return false;
      }

      if (response.statusCode == 200 || response.statusCode == 201) {
        final body = response.body;
        if (body != null && body['success'] == true) {
          final data = body['data'];
          if (data != null && data['accessToken'] != null) {
            final tokenVal = data['accessToken'].toString();
            debugPrint('MPIN Verify Success.');
            await SecureSessionService.saveTokens(accessToken: tokenVal);
          }
          if (data != null && data['refreshToken'] != null) {
            await SecureSessionService.saveTokens(refreshToken: data['refreshToken'].toString());
          }
          // On the login-completion call (fresh credential login, not a same-
          // day app-resume unlock) the backend's issueMobileSession() also
          // returns the full user + branch objects — previously only the
          // tokens were read here, so branchId/userId/role etc. were never
          // persisted. Every screen that reads prefs.getString('branchId')
          // (e.g. center creation, branch-location lookups) silently got an
          // empty string as a result.
          if (data != null) {
            final user = data['user'];
            if (user is Map) {
              debugPrint('rbacRoleSlug: ${user['rbacRoleSlug']}');
              debugPrint('rbacRoleName: ${user['rbacRoleName']}');
              debugPrint('isSubAdmin: ${user['isSubAdmin']}');

              if (user['id'] != null) await prefs.setString('userId', user['id'].toString());
              if (user['employeeId'] != null) await prefs.setString('employeeId', user['employeeId'].toString());
              if (user['mobileNumber'] != null) await prefs.setString('mobileNumber', user['mobileNumber'].toString());
              if (user['email'] != null) await prefs.setString('email', user['email'].toString());
              if (user['firstName'] != null) await prefs.setString('firstName', user['firstName'].toString());
              if (user['lastName'] != null) await prefs.setString('lastName', user['lastName'].toString());
              if (user['role'] != null) await prefs.setString('role', user['role'].toString());
              if (user['rbacRoleName'] != null) await prefs.setString('rbacRoleName', user['rbacRoleName'].toString());

              final assignedBranchIds = user['assignedBranchIds'];
              if (assignedBranchIds is List && assignedBranchIds.isNotEmpty) {
                await prefs.setStringList(
                  'assignedBranchIds',
                  assignedBranchIds.map((e) => e.toString()).toList(),
                );
              }
            }
            final branch = data['branch'];
            if (branch is Map) {
              if (branch['id'] != null) await prefs.setString('branchId', branch['id'].toString());
              if (branch['name'] != null) await prefs.setString('branchName', branch['name'].toString());
              if (branch['code'] != null) await prefs.setString('branchCode', branch['code'].toString());
            }
          }
          await SecureSessionService.clearPendingToken();
          return true;
        }
      }

      String errorMsg = 'Incorrect MPIN. Please try again.';
      if (response.body != null && response.body is Map) {
        final map = response.body as Map;
        if (map['message'] != null && map['message'].toString().isNotEmpty) {
          errorMsg = map['message'].toString();
        } else if (map['error'] != null && map['error'].toString().isNotEmpty) {
          errorMsg = map['error'].toString();
        }
      }
      Get.snackbar(
        'Verification Failed',
        errorMsg,
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.redAccent,
        colorText: Colors.white,
      );
      return false;
    } catch (e) {
      Get.snackbar('Error', 'An error occurred: $e', snackPosition: SnackPosition.BOTTOM);
      return false;
    } finally {
      isLoading.value = false;
    }
  }

  /// Forgot MPIN request (POST /api/mobile/mpin/forgot)
  /// Set by [forgotMpin] on a failed (already-requested) attempt when the
  /// backend reports the existing request is already APPROVED — lets the
  /// caller route straight to the "set new MPIN" screen without a separate
  /// /mpin/change-status round trip.
  bool lastForgotMpinCanChange = false;

  Future<bool> forgotMpin({
    String? deviceId,
  }) async {
    lastForgotMpinCanChange = false;
    try {
      isLoading.value = true;
      final prefs = await SharedPreferences.getInstance();
      final token = await SecureSessionService.readPendingToken() ?? await SecureSessionService.readAccessToken();
      final effectiveDeviceId = deviceId ?? await getOrCreateDeviceId();

      final response = await _connect.post(
        Api.mpinForgotUrl,
        {
          "deviceId": effectiveDeviceId,
        },
        headers: {
          'Content-Type': 'application/json',
          if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
        },
      );

      final removed = DeviceSession.removalMessage(
        response.statusCode,
        response.body,
      );
      if (removed != null) {
        await signOutRemovedPhone(removed);
        return false;
      }

      if (response.statusCode == 200 || response.statusCode == 201) {
        final body = response.body;
        if (body != null && body['success'] == true) {
          final data = body['data'];
          if (data != null && data['accessToken'] != null) {
            final tokenVal = data['accessToken'].toString();
            debugPrint('MPIN Forgot Success.');
            await SecureSessionService.saveTokens(accessToken: tokenVal);
          }
          await prefs.setBool('isMpinSet', false);
          return true;
        }
      }

      String errorMsg = 'Failed to reset MPIN.';
      String? code;
      if (response.body != null && response.body is Map) {
        final body = response.body as Map;
        errorMsg = (body['error'] ?? body['message'])?.toString() ?? errorMsg;
        code = body['code']?.toString();
        lastForgotMpinCanChange = body['canChangeMpin'] == true;
      }

      if (lastForgotMpinCanChange) {
        // Already approved — this isn't a failure, it's the normal path to
        // "set your new MPIN". The caller routes straight to that screen;
        // showing "Reset Failed" here would just be a confusing flash right
        // before the redirect.
      } else if (code == 'MPIN_CHANGE_REQUEST_PENDING') {
        // Awaiting admin review — distinct from an actual failure.
        Get.snackbar(
          'Request Pending',
          errorMsg,
          snackPosition: SnackPosition.BOTTOM,
          backgroundColor: AppColors.primary,
          colorText: Colors.white,
        );
      } else {
        Get.snackbar('Reset Failed', errorMsg, snackPosition: SnackPosition.BOTTOM);
      }
      return false;
    } catch (e) {
      Get.snackbar('Error', 'An error occurred: $e', snackPosition: SnackPosition.BOTTOM);
      return false;
    } finally {
      isLoading.value = false;
    }
  }

  /// Checks whether user can change forgotten MPIN (GET /api/mobile/mpin/change-status)
  Future<bool> canChangeForgottenMpin() async {
    try {
      final token = await SecureSessionService.readPendingToken() ??
          await SecureSessionService.readAccessToken();
      if (token == null || token.isEmpty) return false;

      // The endpoint is GET-only on the server. It was previously called with
      // POST here, which 405'd on every attempt (silently, since this method
      // just returns false on any non-200) — the app could never detect that
      // an admin had approved a forgot-MPIN request.
      final response = await _connect.get(
        Api.mpinChangeStatusUrl,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
      );

      if (response.statusCode == 200 && response.body != null) {
        final body = response.body as Map;
        return body['canChangeMpin'] == true ||
            (body['data'] is Map && body['data']['canChangeMpin'] == true);
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Fetches the employee's current MPIN change request status directly
  /// (GET /api/mobile/mpin/change-status), so the caller can branch on the
  /// real state — PENDING / APPROVED / REJECTED / COMPLETED / none — instead
  /// of inferring it from a side effect of POSTing a new request. Returns
  /// null if there's no request on file or the check itself failed (network
  /// error, no token, etc.) — callers should treat null like "no unconsumed
  /// request" and fall through to the normal forgot-MPIN flow.
  Future<String?> getMpinChangeRequestStatus() async {
    try {
      final token = await SecureSessionService.readPendingToken() ??
          await SecureSessionService.readAccessToken();
      if (token == null || token.isEmpty) return null;

      final response = await _connect.get(
        Api.mpinChangeStatusUrl,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
      );

      if (response.statusCode == 200 && response.body != null) {
        final body = response.body as Map;
        final data = body['data'] is Map ? body['data'] as Map : body;
        final status = data['status'];
        return status?.toString().toUpperCase();
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Submits a request for Admin approval to re-register / update the enrolled
  /// face (POST /api/auth/face/re-register/request). First-time enrolment does
  /// not need this — only replacing an existing template does.
  Future<bool> requestFaceReRegistration({String? reason}) async {
    try {
      isLoading.value = true;
      final token = await SecureSessionService.readAccessToken();
      if (token == null || token.isEmpty) {
        _showAuthError('Session expired', 'Please sign in again.');
        return false;
      }
      _connect.timeout = const Duration(seconds: 15);
      final response = await _connect.post(
        Api.faceReRegisterRequestUrl,
        {
          if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
        },
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
      );

      final body = response.body is Map ? response.body as Map : const {};
      if ((response.statusCode == 200 ||
              response.statusCode == 201 ||
              response.statusCode == 409) &&
          body['success'] != false) {
        Get.snackbar(
          'Request Submitted',
          body['message']?.toString() ??
              'Your face re-registration request was sent. Please wait for Admin approval.',
          snackPosition: SnackPosition.BOTTOM,
          backgroundColor: AppColors.primary,
          colorText: Colors.white,
          duration: const Duration(seconds: 4),
        );
        return true;
      }

      _showAuthError(
        'Request Failed',
        body['error']?.toString() ??
            body['message']?.toString() ??
            'Could not submit the re-registration request.',
      );
      return false;
    } catch (e) {
      _showAuthError('Error',
          'Unable to submit the request. Check your connection and try again.');
      return false;
    } finally {
      isLoading.value = false;
    }
  }

  /// Reads the Admin decision on a pending face re-registration request
  /// (GET /api/auth/face/re-register/status).
  Future<FaceReRegStatus> faceReRegistrationStatus() async {
    try {
      final token = await SecureSessionService.readAccessToken();
      if (token == null || token.isEmpty) return FaceReRegStatus.none;

      final response = await _connect.get(
        Api.faceReRegisterStatusUrl,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
      );

      if (response.statusCode == 200 && response.body != null) {
        final raw = response.body;
        final Map data = raw is Map
            ? (raw['data'] is Map ? raw['data'] as Map : raw)
            : const {};
        if (data['approved'] == true) return FaceReRegStatus.approved;
        final s = (data['status'] ?? '').toString().toUpperCase();
        switch (s) {
          case 'APPROVED':
            return FaceReRegStatus.approved;
          case 'PENDING':
          case 'REQUESTED':
            return FaceReRegStatus.pending;
          case 'REJECTED':
          case 'DENIED':
            return FaceReRegStatus.rejected;
        }
      }
      return FaceReRegStatus.none;
    } catch (_) {
      return FaceReRegStatus.none;
    }
  }

  /// Set when [changeMpin] fails specifically because the one-time approval
  /// was already consumed/expired (backend code MPIN_CHANGE_NOT_APPROVED) —
  /// there is nothing left to retry; the caller should send the user back to
  /// request a fresh forgot-MPIN approval rather than leave them stuck.
  bool lastChangeMpinNotApproved = false;

  /// Change MPIN for authenticated user (POST /api/mobile/mpin/change)
  Future<bool> changeMpin({
    required String mpin,
    required String confirmMpin,
    String? oldMpin,
  }) async {
    lastChangeMpinNotApproved = false;
    try {
      isLoading.value = true;
      final prefs = await SharedPreferences.getInstance();
      final token = await SecureSessionService.readPendingToken() ?? await SecureSessionService.readAccessToken();

      final Map<String, dynamic> payload = {
        "mpin": mpin,
        "confirmMpin": confirmMpin,
      };
      if (oldMpin != null && oldMpin.isNotEmpty) {
        payload["oldMpin"] = oldMpin;
      }

      final response = await _connect.post(
        Api.mpinChangeUrl,
        payload,
        headers: {
          'Content-Type': 'application/json',
          if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
        },
      );

      final removed = DeviceSession.removalMessage(
        response.statusCode,
        response.body,
      );
      if (removed != null) {
        await signOutRemovedPhone(removed);
        return false;
      }

      if (response.statusCode == 200 || response.statusCode == 201) {
        final body = response.body;
        if (body != null && body['success'] == true) {
          final data = body['data'];
          if (data != null && data['accessToken'] != null) {
            final tokenVal = data['accessToken'].toString();
            debugPrint('MPIN Verify Success.');
            await SecureSessionService.saveTokens(accessToken: tokenVal);
          }
          if (data != null && data['refreshToken'] != null) {
            await SecureSessionService.saveTokens(refreshToken: data['refreshToken'].toString());
          }
          await prefs.setBool('isMpinSet', true);
          return true;
        }
      }

      String errorMsg = 'Failed to change MPIN.';
      if (response.body != null && response.body is Map) {
        final body = response.body as Map;
        errorMsg = (body['error'] ?? body['message'])?.toString() ?? errorMsg;
        lastChangeMpinNotApproved = body['code'] == 'MPIN_CHANGE_NOT_APPROVED';
      }
      Get.snackbar('Change Failed', errorMsg, snackPosition: SnackPosition.BOTTOM);
      return false;
    } catch (e) {
      Get.snackbar('Error', 'An error occurred: $e', snackPosition: SnackPosition.BOTTOM);
      return false;
    } finally {
      isLoading.value = false;
    }
  }

  /// Displays a confirmation modal before logging out.
  /// If the employee is punched in today, shows a tracking-stop warning.
  Future<void> confirmLogout(BuildContext context) async {
    final prefs = await SharedPreferences.getInstance();
    final punchStatus = prefs.getString('lastPunchStatus') ?? '';
    final punchDate = prefs.getString('lastPunchInDate') ?? '';
    final today = DateTime.now();
    final todayStr =
        '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
    final isPunchedInToday =
        (punchStatus == 'IN_PROGRESS' || punchStatus == 'PRESENT') &&
        punchDate == todayStr;

    final content = isPunchedInToday
        ? 'You stay punched in. Tracking stops until you sign in again.'
        : 'Are you sure you want to logout?';

    if (!context.mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Row(
            children: [
              Icon(Icons.logout_rounded, color: Colors.redAccent),
              SizedBox(width: 8),
              Text(
                'Confirm Logout',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF0F172A)),
              ),
            ],
          ),
          content: Text(
            content,
            style:
                const TextStyle(fontSize: 13, color: Color(0xFF475569)),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel',
                  style: TextStyle(color: Color(0xFF64748B))),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
              ),
              icon: const Icon(Icons.logout_rounded, size: 18),
              label: const Text('Logout'),
              onPressed: () {
                Navigator.pop(ctx);
                logout();
              },
            ),
          ],
        ),
      );
  }

  Future<void> logout() async {
    try {
      final prefs = await SharedPreferences.getInstance();

      // The saved punch belongs to this sign-in. Cleared first, before anything
      // below that can fail, so it can never be left for the next sign-in on this
      // phone to show as if the server had confirmed it.
      await prefs.remove('lastPunchInDate');
      await prefs.remove('lastPunchInTime');
      await prefs.remove('lastPunchOutDate');
      await prefs.remove('lastPunchOutTime');
      await prefs.remove('lastPunchStatus');

      // 1. Upload pending GPS points while the token still exists (up to 30s).
      await TrackingDiagnostics.record('APP_LOGOUT');
      try {
        await TrackingService.flushAndStop()
            .timeout(const Duration(seconds: 30));
      } catch (_) {
        // If flush fails or times out, still proceed with logout.
        await TrackingService.stop();
      }
      // When tracking was not running, nothing else would send this.
      await TrackingDiagnostics.upload();

      // 2. Clear the session.
      await SecureSessionService.clearSession();
      await FaceBiometricService.clearEnrolledFeatures();

      await prefs.remove('userId');
      await prefs.remove('employeeId');
      await prefs.remove('mobileNumber');
      await prefs.remove('email');
      await prefs.remove('firstName');
      await prefs.remove('lastName');
      await prefs.remove('role');
      await prefs.remove('rbacRoleName');
      await PermissionService.clear();
      await prefs.remove('assignedBranchIds');
      await prefs.remove('branchId');
      await prefs.remove('branchName');
      await prefs.remove('branchCode');
      await prefs.remove('lastPunchInDate');
      await prefs.remove('lastPunchInTime');
      await prefs.remove('lastPunchOutDate');
      await prefs.remove('lastPunchOutTime');
      await prefs.remove('lastPunchStatus');
      await prefs.setBool('isMpinSet', false);
      await prefs.setBool('faceEnrollmentCompleted', false);
      await prefs.remove('directLogin');
      // The chosen company is kept (selected_company / selected_company_url),
      // so the Login screen opens on the same company as last time.

      Get.offAll(() => const LoginScreen());
    } catch (e) {
      Get.snackbar(
        'Logout Error',
        'Failed to log out correctly: $e',
        snackPosition: SnackPosition.BOTTOM,
      );
    }
  }
}
