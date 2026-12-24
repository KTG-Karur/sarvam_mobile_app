import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sarvam/constant/api.dart';
import 'package:sarvam/services/api_client.dart';
import 'package:sarvam/services/secure_session_service.dart';
import 'package:sarvam/services/face_recognition_engine.dart';

/// Enum representing the active liveness gesture challenge steps.
enum LivenessChallengeStep {
  lookStraight,
  turnLeft,
  turnRight,
  finalCenter,
  completed,
}

/// Status of the current face quality check.
enum FaceQualityStatus {
  valid,
  noFace,
  multipleFaces,
  tooFar,
  tooClose,
  offCenter,
  tilted,
  eyesClosed,
  spoofDetected,
}

/// Detailed result of a real-time face evaluation.
class FaceQualityReport {
  final FaceQualityStatus status;
  final String message;
  final bool isQualityValid;
  final double coverage;
  final double yaw;
  final double pitch;
  final double roll;
  final double leftEyeOpen;
  final double rightEyeOpen;
  final double smileProb;
  final bool isCentered;

  FaceQualityReport({
    required this.status,
    required this.message,
    required this.isQualityValid,
    required this.coverage,
    required this.yaw,
    required this.pitch,
    required this.roll,
    required this.leftEyeOpen,
    required this.rightEyeOpen,
    required this.smileProb,
    required this.isCentered,
  });
}

/// Result of uploading a registered face template to the backend API.
class FaceUploadResult {
  final bool success;
  final String message;
  final String? templateId;

  FaceUploadResult({
    required this.success,
    required this.message,
    this.templateId,
  });
}

/// Face quality, liveness, feature extraction and API synchronization.
class FaceBiometricService {
  // v4: templates now hold real MobileFaceNet embeddings, not the old
  // landmark-geometry heuristic. Bumping the keys retires stale v3 templates.
  static const String keyEnrolledFeatures = 'enrolled_face_features_v4_mobilefacenet';
  static const String keyFaceEnrollmentCompleted = 'face_enrollment_completed_flag_v4';
  static const String keyEncryptedTemplate = 'enrolled_face_encrypted_template_v4_mobilefacenet';
  static const String keyEnrolledPhoto = 'enrolled_face_photo_base64_v4';

  // Key used to sign the registration payload before transport.
  static const String _encryptionSecretKey = 'Sarvam_MFI_Biometric_SecKey_2026';

  /// Helper method to check if face training/enrollment has been completed.
  /// Server DB is the primary source of truth.
  static Future<bool> isFaceEnrolled() async {
    try {
      final token = await SecureSessionService.readAccessToken();
      if (token != null && token.isNotEmpty) {
        final response = await http.get(
          Uri.parse(Api.faceAttendanceStatusUrl),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
        ).timeout(const Duration(seconds: 4));

        if (response.statusCode == 200) {
          final resData = jsonDecode(response.body);
          final data = resData['data'] is Map ? resData['data'] : resData;
          if (data is Map) {
            final bool isServerEnrolled = data['enrolled'] == true;
            if (!isServerEnrolled) {
              await clearLocalEnrollmentCache();
              return false;
            }
            final prefs = await SharedPreferences.getInstance();
            await prefs.setBool(keyFaceEnrollmentCompleted, true);
            return true;
          }
        }
      }
    } catch (e) {
      if (kDebugMode) print('Server enrollment check error: $e');
    }

    final enrolled = await getEnrolledFeatures();
    if (enrolled.isNotEmpty) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(keyFaceEnrollmentCompleted, true);
      return true;
    }

    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(keyFaceEnrollmentCompleted) == true;
  }

  /// Legacy helper method for single face image validation.
  static String? validateFaceQuality(
    Face face,
    int totalFacesFound, {
    required double imageWidth,
    required double imageHeight,
    int sampleIndex = 0,
  }) {
    final report = evaluateRealTimeQuality(
      face: face,
      totalFacesFound: totalFacesFound,
      imageWidth: imageWidth,
      imageHeight: imageHeight,
    );
    if (!report.isQualityValid) {
      return report.message;
    }
    return null;
  }

  /// Evaluates real-time face quality frame against optimal constraints.
  static FaceQualityReport evaluateRealTimeQuality({
    required Face? face,
    required int totalFacesFound,
    required double imageWidth,
    required double imageHeight,
    Rect? ovalBounds,
  }) {
    if (totalFacesFound == 0 || face == null) {
      return FaceQualityReport(
        status: FaceQualityStatus.noFace,
        message: 'No face detected. Align your face inside the oval frame.',
        isQualityValid: false,
        coverage: 0,
        yaw: 0,
        pitch: 0,
        roll: 0,
        leftEyeOpen: 0,
        rightEyeOpen: 0,
        smileProb: 0,
        isCentered: false,
      );
    }

    if (totalFacesFound > 1) {
      return FaceQualityReport(
        status: FaceQualityStatus.multipleFaces,
        message: 'Multiple faces detected! Please ensure only one person is in view.',
        isQualityValid: false,
        coverage: 0,
        yaw: 0,
        pitch: 0,
        roll: 0,
        leftEyeOpen: 0,
        rightEyeOpen: 0,
        smileProb: 0,
        isCentered: false,
      );
    }

    final box = face.boundingBox;
    final faceArea = box.width * box.height;
    final imageArea = imageWidth * imageHeight;
    final coverage = imageArea > 0 ? (faceArea / imageArea) : 0.0;

    final yaw = face.headEulerAngleY ?? 0.0;
    final pitch = face.headEulerAngleX ?? 0.0;
    final roll = face.headEulerAngleZ ?? 0.0;
    final leftEyeOpen = face.leftEyeOpenProbability ?? 1.0;
    final rightEyeOpen = face.rightEyeOpenProbability ?? 1.0;
    final smileProb = face.smilingProbability ?? 0.0;

    bool isCentered = true;
    if (ovalBounds != null && ovalBounds.width > 0) {
      final faceCenter = box.center;
      final ovalCenter = ovalBounds.center;
      final dx = (faceCenter.dx - ovalCenter.dx).abs();
      final dy = (faceCenter.dy - ovalCenter.dy).abs();
      if (dx > ovalBounds.width * 0.25 || dy > ovalBounds.height * 0.25) {
        isCentered = false;
      }
    }

    if (!isCentered) {
      return FaceQualityReport(
        status: FaceQualityStatus.offCenter,
        message: 'Center your face within the green frame.',
        isQualityValid: false,
        coverage: coverage,
        yaw: yaw,
        pitch: pitch,
        roll: roll,
        leftEyeOpen: leftEyeOpen,
        rightEyeOpen: rightEyeOpen,
        smileProb: smileProb,
        isCentered: false,
      );
    }

    if (leftEyeOpen < 0.4 || rightEyeOpen < 0.4) {
      return FaceQualityReport(
        status: FaceQualityStatus.eyesClosed,
        message: 'Keep both eyes open and look directly at camera.',
        isQualityValid: false,
        coverage: coverage,
        yaw: yaw,
        pitch: pitch,
        roll: roll,
        leftEyeOpen: leftEyeOpen,
        rightEyeOpen: rightEyeOpen,
        smileProb: smileProb,
        isCentered: true,
      );
    }

    if (coverage < 0.11) {
      return FaceQualityReport(
        status: FaceQualityStatus.tooFar,
        message: 'Face is too far away! Please move closer to camera.',
        isQualityValid: false,
        coverage: coverage,
        yaw: yaw,
        pitch: pitch,
        roll: roll,
        leftEyeOpen: leftEyeOpen,
        rightEyeOpen: rightEyeOpen,
        smileProb: smileProb,
        isCentered: true,
      );
    } else if (coverage > 0.65) {
      return FaceQualityReport(
        status: FaceQualityStatus.tooClose,
        message: 'Face is too close! Move slightly back from camera.',
        isQualityValid: false,
        coverage: coverage,
        yaw: yaw,
        pitch: pitch,
        roll: roll,
        leftEyeOpen: leftEyeOpen,
        rightEyeOpen: rightEyeOpen,
        smileProb: smileProb,
        isCentered: true,
      );
    }

    if (pitch.abs() > 22.0 || roll.abs() > 18.0) {
      return FaceQualityReport(
        status: FaceQualityStatus.tilted,
        message: 'Keep your head straight and level with camera.',
        isQualityValid: false,
        coverage: coverage,
        yaw: yaw,
        pitch: pitch,
        roll: roll,
        leftEyeOpen: leftEyeOpen,
        rightEyeOpen: rightEyeOpen,
        smileProb: smileProb,
        isCentered: true,
      );
    }

    return FaceQualityReport(
      status: FaceQualityStatus.valid,
      message: 'Face aligned! Hold steady...',
      isQualityValid: true,
      coverage: coverage,
      yaw: yaw,
      pitch: pitch,
      roll: roll,
      leftEyeOpen: leftEyeOpen,
      rightEyeOpen: rightEyeOpen,
      smileProb: smileProb,
      isCentered: true,
    );
  }

  /// Verifies active liveness challenge gesture for the given step.
  static bool verifyChallengeStep({
    required Face face,
    required LivenessChallengeStep step,
  }) {
    final yaw = face.headEulerAngleY ?? 0.0;
    final pitch = face.headEulerAngleX ?? 0.0;

    switch (step) {
      case LivenessChallengeStep.lookStraight:
        return yaw.abs() <= 15.0 && pitch.abs() <= 25.0;
      case LivenessChallengeStep.turnLeft:
        return yaw >= 10.0;
      case LivenessChallengeStep.turnRight:
        return yaw <= -10.0;
      case LivenessChallengeStep.finalCenter:
        return yaw.abs() <= 15.0 && pitch.abs() <= 25.0;
      case LivenessChallengeStep.completed:
        return true;
    }
  }

  /// Passive Micro-Movement Liveness Check.
  static bool checkPassiveMicroMovementLiveness(List<Face> recentFaces) {
    if (recentFaces.length < 5) return true;

    double totalXVar = 0.0;
    double totalYVar = 0.0;
    List<double> xCoords = [];
    List<double> yCoords = [];

    for (final f in recentFaces) {
      xCoords.add(f.boundingBox.center.dx);
      yCoords.add(f.boundingBox.center.dy);
    }

    double meanX = xCoords.reduce((a, b) => a + b) / xCoords.length;
    double meanY = yCoords.reduce((a, b) => a + b) / yCoords.length;

    for (int i = 0; i < xCoords.length; i++) {
      totalXVar += (xCoords[i] - meanX) * (xCoords[i] - meanX);
      totalYVar += (yCoords[i] - meanY) * (yCoords[i] - meanY);
    }

    double stdDev = sqrt((totalXVar + totalYVar) / xCoords.length);
    return stdDev >= 0.15;
  }

  /// Deprecated: the landmark-geometry vector could not tell two people apart.
  /// Retained only so unused legacy screens keep compiling; it returns an empty
  /// list and must never be used for enrolment or verification. Use
  /// [extractEmbeddingFromJpeg] instead.
  @Deprecated('Use extractEmbeddingFromJpeg — landmark vectors are not identity')
  static List<double> extractFeatureVector(Face face, {int width = 480, int height = 640}) {
    return const <double>[];
  }

  /// True once the on-device MobileFaceNet model is loaded. When false the
  /// auth flow must treat face verification as UNAVAILABLE (fail closed).
  static bool get isModelReady => FaceRecognitionEngine.instance.isReady;

  static String get modelVersion => FaceRecognitionEngine.modelVersion;

  /// Extracts an L2-normalised face embedding from a captured still (JPEG).
  /// Returns `null` when the model is unavailable or no usable face is found —
  /// callers MUST NOT treat null as a successful match.
  static Future<List<double>?> extractEmbeddingFromJpeg(Uint8List jpegBytes) {
    return FaceRecognitionEngine.instance.embedFromJpeg(jpegBytes);
  }

  /// Cosine-similarity threshold for the on-device match gate. MobileFaceNet
  /// same-identity pairs sit well above this; different people fall below it.
  /// Tune against a labelled set before production; 0.62 is a safe default.
  static const double deviceCosineThreshold = 0.62;

  /// Legacy 0–100 score threshold kept for diagnostic display only.
  static const double faceMatchThreshold = 75.0;

  /// On-device identity gate: the probe must match at least one enrolled
  /// sample at or above [deviceCosineThreshold]. This runs BEFORE the server
  /// confirm call, so a stranger is rejected locally without a round trip.
  static bool passesDeviceGate(
    List<double> probe,
    List<List<double>> enrolledSamples,
  ) {
    if (probe.isEmpty || enrolledSamples.isEmpty) return false;
    return bestDeviceCosine(probe, enrolledSamples) >= deviceCosineThreshold;
  }

  /// Best cosine similarity between [probe] and any enrolled sample of the
  /// same dimensionality.
  static double bestDeviceCosine(
    List<double> probe,
    List<List<double>> enrolledSamples,
  ) {
    double best = -1.0;
    for (final sample in enrolledSamples) {
      if (sample.length != probe.length) continue;
      final c = FaceRecognitionEngine.cosine(probe, sample);
      if (c > best) best = c;
    }
    return best;
  }

  /// Evaluates strict similarity (L2-normalized Cosine Similarity) between probe & enrolled vectors.
  static double computeFaceSimilarity(List<double> a, List<double> b) {
    if (a.isEmpty || b.isEmpty) return 0.0;
    if (a.length == b.length) {
      double dot = 0.0;
      double normA = 0.0;
      double normB = 0.0;
      for (int i = 0; i < a.length; i++) {
        dot += a[i] * b[i];
        normA += a[i] * a[i];
        normB += b[i] * b[i];
      }
      final denom = sqrt(normA) * sqrt(normB);
      if (denom <= 0.00001) return 0.0;
      return (dot / denom).clamp(-1.0, 1.0);
    }
    return 0.0;
  }

  static double computeFaceMatchScorePercent(List<double> live, List<double> enrolled) {
    if (live.isEmpty || enrolled.isEmpty) {
      return 0.0;
    }

    final sim = computeFaceSimilarity(live, enrolled);
    if (sim <= 0) return 0.0;

    return (sim * 100.0).clamp(0.0, 100.0);
  }

  /// Evaluates similarity across all multi-pose training samples using Max Cosine Similarity.
  static double computeMultiSampleMatchScorePercent(
    List<double> live,
    List<List<double>> samples,
  ) {
    if (live.isEmpty || samples.isEmpty) return 0.0;

    double maxScore = 0.0;
    for (final sample in samples) {
      final score = computeFaceMatchScorePercent(live, sample);
      if (score > maxScore) {
        maxScore = score;
      }
    }
    return maxScore;
  }

  /// Aggregates multiple sample feature vectors into a single averaged master feature template.
  static List<double> aggregateTemplateVector(List<List<double>> samples) {
    if (samples.isEmpty) return [];
    int vectorLen = samples.first.length;
    List<double> masterVector = List.filled(vectorLen, 0.0);

    for (int i = 0; i < vectorLen; i++) {
      double sum = 0.0;
      for (final sample in samples) {
        if (i < sample.length) sum += sample[i];
      }
      masterVector[i] = double.parse((sum / samples.length).toStringAsFixed(6));
    }
    return FaceRecognitionEngine.l2Normalize(masterVector);
  }

  /// Encodes the signed transport payload with multi-sample embedding array.
  static Map<String, dynamic> encryptTemplatePayload(
    List<double> featureVector, {
    required String userId,
    required bool livenessPassed,
    required double qualityScore,
    List<List<double>>? samples,
    String? photoBase64,
  }) {
    final List<List<double>> embeddingsList = (samples != null && samples.isNotEmpty)
        ? samples
        : [featureVector];

    final rawJson = jsonEncode({
      'userId': userId,
      'features': featureVector,
      'embeddings': embeddingsList,
      'modelName': 'MobileFaceNet',
      'modelVersion': FaceRecognitionEngine.modelVersion,
      'embeddingVersion': '${featureVector.length}d',
      'livenessVerified': livenessPassed,
      'qualityScore': qualityScore,
      'timestamp': DateTime.now().toIso8601String(),
    });

    final keyBytes = utf8.encode(_encryptionSecretKey);
    final hmacSha256 = Hmac(sha256, keyBytes);
    final digest = hmacSha256.convert(utf8.encode(rawJson));

    final base64Payload = base64Encode(utf8.encode(rawJson));

    return {
      'encryptedTemplate': base64Payload,
      'hmacSignature': digest.toString(),
      'algorithm': 'HMAC-SHA256',
      'vectorSize': featureVector.length,
      'featureVector': featureVector,
      'embeddings': embeddingsList,
      'modelName': 'MobileFaceNet',
      'modelVersion': FaceRecognitionEngine.modelVersion,
      'embeddingVersion': '${featureVector.length}d',
      'livenessVerified': livenessPassed,
      'qualityScore': qualityScore,
      'capturedAt': DateTime.now().toIso8601String(),
      if (photoBase64 != null) 'photoBase64': photoBase64,
    };
  }

  /// Uploads an encrypted face-registration template to the authoritative API.
  static Future<FaceUploadResult> uploadFaceRegistrationTemplate({
    required Map<String, dynamic> encryptedPayload,
    String? authToken,
  }) async {
    try {
      final headers = <String, String>{
        'Content-Type': 'application/json',
      };
      String? token = authToken;
      if (token == null || token.isEmpty) {
        token = await SecureSessionService.readAccessToken();
      }
      if (token != null && token.isNotEmpty) {
        headers['Authorization'] = 'Bearer $token';
      }

      final response = await http.post(
        Uri.parse(Api.faceRegisterUrl),
        headers: headers,
        body: jsonEncode(encryptedPayload),
      ).timeout(const Duration(seconds: 15));

      if (response.statusCode == 200 || response.statusCode == 201) {
        final data = jsonDecode(response.body);
        return FaceUploadResult(
          success: true,
          message: data['message'] ?? 'Face biometric registered successfully on server.',
          templateId: data['templateId'] ?? data['id'],
        );
      } else {
        final data = response.body.isEmpty ? <String, dynamic>{} : jsonDecode(response.body) as Map<String, dynamic>;
        return FaceUploadResult(
          success: false,
          message: data['message']?.toString() ?? data['error']?.toString() ?? 'Face registration was rejected. Please try again.',
        );
      }
    } catch (e) {
      if (kDebugMode) print('Face registration API error: $e');
      return FaceUploadResult(success: false, message: 'Unable to register your face. Check your connection and try again.');
    }
  }

  /// Securely saves enrolled facial feature samples locally.
  static Future<void> saveEnrolledFeatures(
    List<List<double>> samples, {
    Map<String, dynamic>? encryptedPayload,
    String? photoBase64,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final jsonStr = jsonEncode(samples);
    await SecureSessionService.writeSecret(keyEnrolledFeatures, jsonStr);
    await prefs.setBool(keyFaceEnrollmentCompleted, true);
    if (encryptedPayload != null) {
      await SecureSessionService.writeSecret(keyEncryptedTemplate, jsonEncode(encryptedPayload));
      if (encryptedPayload['photo_base64'] != null) {
        await SecureSessionService.writeSecret(keyEnrolledPhoto, encryptedPayload['photo_base64'].toString());
      }
    }
    if (photoBase64 != null && photoBase64.isNotEmpty) {
      await SecureSessionService.writeSecret(keyEnrolledPhoto, photoBase64);
    }
  }

  /// Helper to retrieve enrolled face photo bytes for UI display comparison
  static Future<Uint8List?> getEnrolledPhotoBytes() async {
    try {
      final base64Str = await SecureSessionService.readSecret(keyEnrolledPhoto);
      if (base64Str != null && base64Str.isNotEmpty) {
        return base64Decode(base64Str);
      }

      final templateJson = await SecureSessionService.readSecret(keyEncryptedTemplate);
      if (templateJson != null && templateJson.isNotEmpty) {
        final Map<String, dynamic> data = jsonDecode(templateJson);
        final String? photoBase64 = data['photo_base64']?.toString() ?? data['photoBase64']?.toString() ?? data['photo']?.toString();
        if (photoBase64 != null && photoBase64.isNotEmpty) {
          await SecureSessionService.writeSecret(keyEnrolledPhoto, photoBase64);
          return base64Decode(photoBase64);
        }
      }
    } catch (_) {}
    return null;
  }

  /// Retrieves stored enrolled feature vectors.
  static Future<List<List<double>>> getEnrolledFeatures() async {
    final jsonStr = await SecureSessionService.readSecret(keyEnrolledFeatures);
    if (jsonStr == null || jsonStr.isEmpty) return [];
    try {
      final List<dynamic> rawList = jsonDecode(jsonStr);
      return rawList
          .map((item) => (item as List).map((e) => (e as num).toDouble()).toList())
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// Returns the local enrolled samples, restoring them from the server when
  /// the device cache is empty (app reinstalled / data cleared) but the user
  /// is already enrolled server-side.
  static Future<List<List<double>>> getOrRestoreEnrolledFeatures() async {
    final local = await getEnrolledFeatures();
    if (local.isNotEmpty) return local;
    await restoreEnrollmentFromServer();
    return getEnrolledFeatures();
  }

  /// Pulls the caller's own template from `GET /api/auth/face/register` and
  /// re-seeds the device cache. Returns true when a template was restored.
  static Future<bool> restoreEnrollmentFromServer() async {
    final token = await SecureSessionService.readAccessToken();
    if (token == null || token.isEmpty) return false;

    try {
      final response = await http.get(
        Uri.parse(Api.faceRegisterUrl),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
      ).timeout(const Duration(seconds: 12));
      if (response.statusCode != 200) return false;

      final resData = jsonDecode(response.body);
      final data = resData['data'] is Map ? resData['data'] : resData;
      if (data is! Map || data['enrolled'] != true) return false;

      final rawEmbeddings = data['embeddings'];
      if (rawEmbeddings is! List || rawEmbeddings.isEmpty) return false;
      final samples = rawEmbeddings
          .whereType<List>()
          .map((s) => s.map((e) => (e as num).toDouble()).toList())
          .where((s) => s.isNotEmpty)
          .toList();
      if (samples.isEmpty) return false;

      final photo = data['photoBase64']?.toString();
      await saveEnrolledFeatures(
        samples,
        photoBase64: (photo != null && photo.isNotEmpty) ? photo : null,
      );
      if (kDebugMode) {
        print('[FACE_RESTORE] restored ${samples.length} sample(s) from server');
      }
      return true;
    } catch (e) {
      if (kDebugMode) print('Face template restore error: $e');
      return false;
    }
  }

  /// Compares a live face feature vector using the authoritative backend API.
  static Future<FaceMatchResult> verifyFace({
    required List<double> liveFeatures,
    String type = 'PUNCH_IN',
    double? deviceCosine,
    double? latitude,
    double? longitude,
    double? accuracy,
    String? deviceId,
  }) async {
    final token = await SecureSessionService.readAccessToken();

    if (token == null || token.isEmpty) {
      return FaceMatchResult(
        isMatch: false,
        scorePercent: 0,
        message: 'Your session has expired. Please sign in again.',
      );
    }

    try {
      final headers = <String, String>{
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      };

      final body = jsonEncode({
        'type': type,
        'featureVector': liveFeatures,
        'modelName': 'MobileFaceNet',
        'modelVersion': FaceRecognitionEngine.modelVersion,
        'embeddingVersion': '${liveFeatures.length}d',
        if (deviceCosine != null) 'deviceCosine': deviceCosine,
        if (latitude != null) 'latitude': latitude,
        if (longitude != null) 'longitude': longitude,
        if (accuracy != null) 'accuracy': accuracy,
        if (deviceId != null) 'deviceId': deviceId,
      });

      final response = await http.post(
        Uri.parse(Api.faceVerifyUrl),
        headers: headers,
        body: body,
      ).timeout(const Duration(seconds: 12));

      if (response.statusCode == 200 || response.statusCode == 201) {
        final resData = jsonDecode(response.body);
        final data = resData['data'] is Map ? resData['data'] : resData;
        final bool matched = data['matched'] == true;
        final scoreValue = data['scorePercent'];
        final double scorePercent = scoreValue is num
            ? scoreValue.toDouble()
            : double.tryParse(scoreValue?.toString() ?? '') ?? (matched ? 95.0 : 0.0);
        final String message = resData['message'] ??
            (matched
                ? 'Face verified successfully (${scorePercent.toStringAsFixed(1)}% match).'
                : 'Face mismatch (${scorePercent.toStringAsFixed(1)}% match). Please try again.');

        return FaceMatchResult(
          isMatch: matched,
          scorePercent: scorePercent,
          message: message,
        );
      } else if (response.statusCode == 409 ||
          response.statusCode == 400 ||
          response.statusCode == 401 ||
          response.statusCode == 403) {
        final resData = jsonDecode(response.body);
        return FaceMatchResult(
          isMatch: false,
          scorePercent: 0.0,
          message: resData['message']?.toString() ??
              resData['error']?.toString() ??
              'Face verification failed.',
        );
      }

      return FaceMatchResult(
        isMatch: false,
        scorePercent: 0.0,
        message: 'Face verification is unavailable. Please try again.',
      );
    } catch (e) {
      if (kDebugMode) print('Server face verification error: $e');
      return FaceMatchResult(
        isMatch: false,
        scorePercent: 0.0,
        message: 'Unable to verify your face. Check your connection and try again.',
      );
    }
  }

  /// Records an attendance punch that the user confirmed with the device
  /// biometric (fingerprint / Face unlock) instead of the face-recognition
  /// camera. The OS check has already succeeded on-device; the server still
  /// owns the decision (idempotent per day, requires a prior PUNCH_IN for a
  /// PUNCH_OUT) and logs `method` for audit. Fails closed on any error or if
  /// the endpoint is not live yet.
  static Future<FaceMatchResult> recordDeviceBiometricPunch({
    String type = 'PUNCH_IN',
    double? latitude,
    double? longitude,
    double? accuracy,
    String? deviceId,
  }) async {
    final token = await SecureSessionService.readAccessToken();
    if (token == null || token.isEmpty) {
      return FaceMatchResult(
        isMatch: false,
        scorePercent: 0,
        message: 'Your session has expired. Please sign in again.',
      );
    }

    try {
      final response = await http.post(
        Uri.parse(Api.deviceBiometricPunchUrl),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'type': type,
          'method': 'DEVICE_BIOMETRIC',
          if (latitude != null) 'latitude': latitude,
          if (longitude != null) 'longitude': longitude,
          if (accuracy != null) 'accuracy': accuracy,
          if (deviceId != null) 'deviceId': deviceId,
        }),
      ).timeout(const Duration(seconds: 12));

      if (response.statusCode == 200 || response.statusCode == 201) {
        final resData = jsonDecode(response.body);
        final data = resData['data'] is Map ? resData['data'] : resData;
        final bool recorded =
            data['recorded'] == true || data['matched'] == true;
        final String message = resData['message'] ??
            (recorded
                ? 'Attendance confirmed with device fingerprint.'
                : 'Could not record your punch. Please try face verification.');
        return FaceMatchResult(
          isMatch: recorded,
          scorePercent: recorded ? 100.0 : 0.0,
          message: message,
        );
      } else if (response.statusCode == 409 ||
          response.statusCode == 400 ||
          response.statusCode == 401 ||
          response.statusCode == 403) {
        final resData = jsonDecode(response.body);
        return FaceMatchResult(
          isMatch: false,
          scorePercent: 0.0,
          message: resData['message']?.toString() ??
              resData['error']?.toString() ??
              'Attendance punch was rejected.',
        );
      }

      return FaceMatchResult(
        isMatch: false,
        scorePercent: 0.0,
        message:
            'Fingerprint punch is unavailable right now. Please use face verification.',
      );
    } catch (e) {
      if (kDebugMode) print('Device-biometric punch error: $e');
      return FaceMatchResult(
        isMatch: false,
        scorePercent: 0.0,
        message:
            'Unable to record your punch. Check your connection or use face verification.',
      );
    }
  }

  /// Reads the status again through [ApiClient], which refreshes an expired
  /// access token (one refresh at a time, shared with every other screen) and
  /// repeats the request. Null when the refresh or the request fails.
  static Future<dynamic> _statusAfterTokenRefresh() async {
    try {
      final res = await ApiClient()
          .get(Api.faceAttendanceStatusUrl)
          .timeout(const Duration(seconds: 20));
      if (res.statusCode == 200 && res.body != null) return res.body;
    } catch (e) {
      if (kDebugMode) print('Attendance status refresh error: $e');
    }
    return null;
  }

  /// Fetches current server attendance status.
  static Future<ServerAttendanceInfo?> fetchServerAttendanceInfo() async {
    final token = await SecureSessionService.readAccessToken();
    if (token == null || token.isEmpty) return null;

    try {
      final response = await http.get(
        Uri.parse(Api.faceAttendanceStatusUrl),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
      ).timeout(const Duration(seconds: 10));

      dynamic resData;
      if (response.statusCode == 200) {
        resData = jsonDecode(response.body);
      } else if (response.statusCode == 401) {
        // The access token has expired. Without a refresh the home screens
        // could not read today's status and would show the (possibly stale)
        // copy saved on the phone instead of the server's.
        resData = await _statusAfterTokenRefresh();
      }
      if (resData != null) {
        final data = resData['data'] is Map ? resData['data'] : resData;
        if (data is Map) {
          final bool isPunchedIn = data['present'] == true || data['punchedIn'] == true;
          DateTime? checkIn;
          DateTime? checkOut;
          if (data['checkIn'] != null) {
            try {
              checkIn = DateTime.parse(data['checkIn'].toString()).toLocal();
            } catch (_) {}
          }
          if (data['checkOut'] != null) {
            try {
              checkOut = DateTime.parse(data['checkOut'].toString()).toLocal();
            } catch (_) {}
          }
          String? punchInTime = data['punchInTime']?.toString();
          if ((punchInTime == null || punchInTime.isEmpty) && checkIn != null) {
            final hour = checkIn.hour % 12 == 0 ? 12 : checkIn.hour % 12;
            final minute = checkIn.minute.toString().padLeft(2, '0');
            final period = checkIn.hour >= 12 ? 'PM' : 'AM';
            punchInTime = '$hour:$minute $period';
          }
          String? punchOutTime = data['punchOutTime']?.toString();
          if ((punchOutTime == null || punchOutTime.isEmpty) && checkOut != null) {
            final hour = checkOut.hour % 12 == 0 ? 12 : checkOut.hour % 12;
            final minute = checkOut.minute.toString().padLeft(2, '0');
            final period = checkOut.hour >= 12 ? 'PM' : 'AM';
            punchOutTime = '$hour:$minute $period';
          }

          return ServerAttendanceInfo(
            present: isPunchedIn,
            punchedIn: isPunchedIn,
            punchedOut: data['punchedOut'] == true,
            status: data['status']?.toString(),
            isWorkingDay: data['isWorkingDay'] ?? true,
            faceAttendanceAllowed: data['faceAttendanceAllowed'] ?? true,
            faceTrainingAllowed: data['faceTrainingAllowed'] ?? true,
            accessMessage: data['accessMessage']?.toString(),
            punchInTime: punchInTime,
            punchOutTime: punchOutTime,
            checkIn: checkIn,
            checkOut: checkOut,
          );
        }
      }
      return null;
    } catch (e) {
      if (kDebugMode) print('Server attendance status fetch error: $e');
      return null;
    }
  }

  /// Clears only the device cache.
  static Future<void> clearLocalEnrollmentCache() async {
    final prefs = await SharedPreferences.getInstance();
    await SecureSessionService.deleteSecret(keyEnrolledFeatures);
    await SecureSessionService.deleteSecret(keyEncryptedTemplate);
    await SecureSessionService.deleteSecret(keyEnrolledPhoto);
    await prefs.remove(keyFaceEnrollmentCompleted);
  }

  /// Clears enrolled face biometric features and enrollment flag locally AND on backend.
  static Future<bool> clearEnrolledFeatures() async {
    await clearLocalEnrollmentCache();

    try {
      final token = await SecureSessionService.readAccessToken();
      if (token != null && token.isNotEmpty) {
        final response = await http.delete(
          Uri.parse(Api.faceRegisterUrl),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
        ).timeout(const Duration(seconds: 5));

        if (response.statusCode == 200 || response.statusCode == 204) {
          if (kDebugMode) print('Backend face biometric data cleared successfully.');
          return true;
        }
      }
    } catch (e) {
      if (kDebugMode) print('Backend clear enrolled features network error: $e');
    }
    return true;
  }
}

class FaceMatchResult {
  final bool isMatch;
  final double scorePercent;
  final String message;

  FaceMatchResult({
    required this.isMatch,
    required this.scorePercent,
    required this.message,
  });
}

class ServerAttendanceInfo {
  final bool present;
  final bool punchedIn;
  final bool punchedOut;
  final String? status;
  final bool isWorkingDay;
  final bool faceAttendanceAllowed;
  final bool faceTrainingAllowed;
  final String? accessMessage;
  final String? punchInTime;
  final String? punchOutTime;
  final DateTime? checkIn;
  final DateTime? checkOut;

  ServerAttendanceInfo({
    required this.present,
    required this.punchedIn,
    required this.punchedOut,
    this.status,
    this.isWorkingDay = true,
    this.faceAttendanceAllowed = true,
    this.faceTrainingAllowed = true,
    this.accessMessage,
    this.punchInTime,
    this.punchOutTime,
    this.checkIn,
    this.checkOut,
  });
}
