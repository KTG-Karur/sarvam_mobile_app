import 'package:sarvam/theme/app_colors.dart';
import 'dart:async';
import 'dart:io' as io;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';
import 'package:image/image.dart' as img;
import 'package:qr_flutter/qr_flutter.dart';
import 'package:sarvam/controller/client_enrollment/enrollment_options.dart';
import 'package:sarvam/services/enrollment_api_service.dart';
import 'package:sarvam/services/photo_stamp_service.dart';

/// Local + remote state for one KYC/residence document tile.
class EnrollmentDocState {
  EnrollmentDocState({
    this.id,
    this.localPreviewPath,
    this.fileUrl,
    this.fileName,
    this.fileSize,
    this.mimeType,
    this.isUploading = false,
    this.reviewDecision,
    this.reviewRemark,
  });

  final String? id;
  final String? localPreviewPath;
  final String? fileUrl;
  final String? fileName;
  final int? fileSize;
  final String? mimeType;
  final bool isUploading;
  final String? reviewDecision;
  final String? reviewRemark;

  bool get isUploaded => fileUrl != null && fileUrl!.isNotEmpty;
  bool get isRetakeRequired => reviewDecision == 'RETAKE_REQUIRED';

  EnrollmentDocState copyWith({
    String? id,
    String? localPreviewPath,
    String? fileUrl,
    String? fileName,
    int? fileSize,
    String? mimeType,
    bool? isUploading,
    String? reviewDecision,
    String? reviewRemark,
  }) => EnrollmentDocState(
    id: id ?? this.id,
    localPreviewPath: localPreviewPath ?? this.localPreviewPath,
    fileUrl: fileUrl ?? this.fileUrl,
    fileName: fileName ?? this.fileName,
    fileSize: fileSize ?? this.fileSize,
    mimeType: mimeType ?? this.mimeType,
    isUploading: isUploading ?? this.isUploading,
    reviewDecision: reviewDecision ?? this.reviewDecision,
    reviewRemark: reviewRemark ?? this.reviewRemark,
  );
}

/// Picks + immediately uploads every Tab-6 KYC/residence document, and
/// auto-generates + uploads the `location_qr` image once lat/lng settle —
/// matching the web app's "upload on pick, no separate submit step" flow.
mixin EnrollmentUploadsMixin on GetxController {
  EnrollmentApiService get api;
  RxString get latitude;
  RxString get longitude;
  RxString get mapsUrl;

  final RxMap<String, EnrollmentDocState> kycDocuments =
      <String, EnrollmentDocState>{}.obs;

  final _picker = ImagePicker();
  Timer? _qrDebounce;

  void _setDocState(String documentType, EnrollmentDocState state) {
    kycDocuments[documentType] = state;
  }

  EnrollmentDocState? docState(String documentType) =>
      kycDocuments[documentType];

  /// Picks (image, or image-or-PDF for [allowPdf] fields) and immediately
  /// uploads via `POST /api/kyc/aadhaar/upload`, storing the returned
  /// `fileUrl`/`fileName`/`fileSize`/`mimeType` in [kycDocuments].
  ///
  /// Set [forceStandardUpload] to true to skip the restricted re-upload path
  /// (used during standard Member Update when not in a Retake Required state).
  Future<void> pickAndUploadDocument(
    String documentType, {
    required String owner,
    bool allowPdf = false,
    ImageSource? source,
    String? clientId,
    bool forceStandardUpload = false,
  }) async {
    try {
      List<int>? bytes;
      String? filename;
      String? contentType;

      if (PhotoStampService.requiresStamp(documentType)) {
        // House images 1–3: camera only (no gallery / file), with the
        // location + date/time stamp burned in. The review + rotate step is
        // part of the stamped capture flow.
        final stamped = await PhotoStampService.captureStampedPhoto();
        if (stamped == null) return;
        bytes = stamped.bytes;
        filename = stamped.filename;
        contentType = 'image/jpeg';
      } else if (source == ImageSource.camera) {
        final picked = await _picker.pickImage(
          source: ImageSource.camera,
          maxWidth: 1920,
          maxHeight: 1920,
          imageQuality: 80,
        );
        if (picked == null) return;
        final rawBytes = await picked.readAsBytes();
        bytes = await _rotateImageIfNecessary(rawBytes);
        if (bytes == null) return;
        filename = picked.name;
        contentType = 'image/jpeg';
      } else if (source == ImageSource.gallery) {
        final picked = await _picker.pickImage(
          source: ImageSource.gallery,
          maxWidth: 1920,
          maxHeight: 1920,
          imageQuality: 80,
        );
        if (picked == null) return;
        final rawBytes = await picked.readAsBytes();
        bytes = await _rotateImageIfNecessary(rawBytes);
        if (bytes == null) return;
        filename = picked.name;
        contentType = 'image/jpeg';
      } else if (allowPdf) {
        final result = await FilePicker.platform.pickFiles(
          type: FileType.custom,
          allowedExtensions: const ['jpg', 'jpeg', 'png', 'pdf'],
          withData: true,
        );
        final picked = result?.files.single;
        if (picked == null) return;
        if (picked.bytes != null) {
          bytes = picked.bytes;
        } else if (picked.path != null && picked.path!.isNotEmpty) {
          final file = io.File(picked.path!);
          if (await file.exists()) {
            bytes = await file.readAsBytes();
          }
        }
        if (bytes == null) return;
        filename = picked.name;
        final ext = (picked.extension ?? '').toLowerCase();
        contentType = ext == 'pdf' ? 'application/pdf' : 'image/${ext.isEmpty ? 'jpeg' : ext}';

        if (contentType.startsWith('image/')) {
          bytes = await _rotateImageIfNecessary(bytes!);
          if (bytes == null) return;
        }
      } else {
        final picked = await _picker.pickImage(
          source: ImageSource.camera,
          maxWidth: 1920,
          maxHeight: 1920,
          imageQuality: 80,
        );
        if (picked == null) return;
        final rawBytes = await picked.readAsBytes();
        bytes = await _rotateImageIfNecessary(rawBytes);
        if (bytes == null) return;
        filename = picked.name;
        contentType = 'image/jpeg';
      }

      final existingState = docState(documentType);
      _setDocState(
        documentType,
        (existingState ?? EnrollmentDocState()).copyWith(
          isUploading: true,
        ),
      );

      Map<String, dynamic> result;
      if (clientId != null && existingState?.id != null && !forceStandardUpload) {
        // Re-upload flow for flagged documents
        debugPrint('UPLOADS_DEBUG: Using reuploadKycDocument for $documentType (id: ${existingState!.id})');
        result = await api.reuploadKycDocument(
          clientId: clientId,
          documentId: existingState!.id!,
          bytes: bytes,
          filename: filename,
          contentType: contentType,
        );
      } else {
        // Standard upload flow
        debugPrint('UPLOADS_DEBUG: Using uploadKycDocument for $documentType (clientId: $clientId)');
        result = await api.uploadKycDocument(
          bytes: bytes,
          filename: filename,
          contentType: contentType,
          documentType: documentType,
          owner: owner,
          clientId: clientId, // Passing clientId if available
        );
      }

      _setDocState(
        documentType,
        EnrollmentDocState(
          id: result['id']?.toString() ?? existingState?.id,
          fileUrl: result['fileUrl']?.toString(),
          fileName: result['fileName']?.toString() ?? filename,
          fileSize: result['fileSize'] is int
              ? result['fileSize'] as int
              : int.tryParse('${result['fileSize']}'),
          mimeType: result['mimeType']?.toString() ?? contentType,
          isUploading: false,
        ),
      );
    } catch (e) {
      _setDocState(
        documentType,
        (docState(documentType) ?? EnrollmentDocState()).copyWith(
          isUploading: false,
        ),
      );
      // Camera or gallery permission denied — show a dialog to open settings.
      if (e is PlatformException &&
          (e.code == 'camera_access_denied' ||
              e.code == 'photo_access_denied' ||
              e.code == 'camera_access_restricted')) {
        final ctx = Get.context;
        if (ctx != null) {
          await showDialog<void>(
            context: ctx,
            builder: (ctx) => AlertDialog(
              title: const Text('Camera permission needed'),
              content: const Text(
                'Allow camera access in Settings so you can upload documents.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () {
                    Navigator.of(ctx).pop();
                    Geolocator.openAppSettings();
                  },
                  child: const Text('Open Settings'),
                ),
              ],
            ),
          );
        }
        return;
      }
      Get.snackbar(
        'Upload Failed',
        'Failed to upload document: $e',
        backgroundColor: Colors.redAccent,
        colorText: Colors.white,
      );
    }
  }

  void removeDocument(String documentType) {
    kycDocuments.remove(documentType);
  }

  /// Debounced (~800ms) auto-generation + upload of a PNG QR code encoding
  /// the current `mapsUrl`, mirroring the web app's location_qr behavior.
  Future<void> generateAndUploadLocationQr() async {
    _qrDebounce?.cancel();
    _qrDebounce = Timer(const Duration(milliseconds: 800), () async {
      if (mapsUrl.value.isEmpty) return;
      try {
        final painter = QrPainter(
          data: mapsUrl.value,
          version: QrVersions.auto,
          gapless: true,
        );
        final imageData = await painter.toImageData(
          300,
          format: ui.ImageByteFormat.png,
        );
        if (imageData == null) return;
        final bytes = imageData.buffer.asUint8List();

        _setDocState(
          EnrollmentOptions.docLocationQr,
          (docState(EnrollmentOptions.docLocationQr) ?? EnrollmentDocState())
              .copyWith(isUploading: true),
        );

        final result = await api.uploadKycDocument(
          bytes: bytes,
          filename: 'location_qr.png',
          contentType: 'image/png',
          documentType: EnrollmentOptions.docLocationQr,
          owner: 'client',
        );

        _setDocState(
          EnrollmentOptions.docLocationQr,
          EnrollmentDocState(
            fileUrl: result['fileUrl']?.toString(),
            fileName: result['fileName']?.toString() ?? 'location_qr.png',
            fileSize: result['fileSize'] is int
                ? result['fileSize'] as int
                : int.tryParse('${result['fileSize']}'),
            mimeType: result['mimeType']?.toString() ?? 'image/png',
            isUploading: false,
          ),
        );
      } catch (e) {
        debugPrint('Location QR generation/upload failed: $e');
      }
    });
  }

  /// Opens a review dialog allowing the user to rotate the image (0, 90, 180,
  /// 270 deg) before finalized upload. Returns null if the user cancels.
  Future<List<int>?> _rotateImageIfNecessary(List<int> bytes) async {
    final rxRotation = 0.obs; // quarter turns
    final list = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);

    final result = await Get.dialog<List<int>?>(
      Dialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.symmetric(vertical: 16, horizontal: 20),
              child: Row(
                children: [
                  Icon(Icons.rotate_right_rounded, color: AppColors.primary),
                  SizedBox(width: 10),
                  Text(
                    'Review & Rotate',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: Color(0xFF073E23)),
                  ),
                ],
              ),
            ),
            Container(
              height: 300,
              width: double.infinity,
              color: const Color(0xFFF8FBF9),
              child: Obx(() => RotatedBox(
                    quarterTurns: rxRotation.value,
                    child: Image.memory(list, fit: BoxFit.contain),
                  )),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  IconButton.filledTonal(
                    onPressed: () => rxRotation.value = (rxRotation.value + 1) % 4,
                    icon: Icon(Icons.rotate_right_rounded, color: AppColors.primary),
                    style: IconButton.styleFrom(
                      backgroundColor: const Color(0xFFF0FAF4),
                      foregroundColor: AppColors.primary,
                    ),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Get.back(result: null),
                    child: const Text('Cancel', style: TextStyle(color: Color(0xFF64748B))),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: () async {
                      if (rxRotation.value == 0) {
                        Get.back(result: bytes);
                        return;
                      }
                      Get.dialog(
                        Center(child: CircularProgressIndicator(color: AppColors.primary)),
                        barrierDismissible: false,
                      );
                      try {
                        final image = img.decodeImage(list);
                        if (image == null) {
                          Get.back();
                          Get.back(result: bytes);
                          return;
                        }
                        // img.copyRotate uses degrees, we have quarter turns clockwise.
                        // Quarter turns 0=0, 1=90, 2=180, 3=270.
                        final rotated = img.copyRotate(image, angle: rxRotation.value * 90);
                        final resultBytes = img.encodeJpg(rotated, quality: 85);
                        Get.back(); // close loader
                        Get.back(result: resultBytes);
                      } catch (e) {
                        Get.back(); // close loader
                        Get.back(result: bytes);
                      }
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    child: const Text('Upload'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      barrierDismissible: false,
    );
    return result;
  }
}
