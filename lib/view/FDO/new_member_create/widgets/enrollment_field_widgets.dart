import 'package:sarvam/theme/app_colors.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:intl/intl.dart';

extension SafeNumExt on num {
  double get wSafe => w < 0 ? 0.0 : w;
  double get hSafe => h < 0 ? 0.0 : h;
  double get rSafe => r < 0 ? 0.0 : r;
  double get spSafe => sp < 0 ? 0.0 : sp;
}

/// Shared visual language for the Member Enrollment wizard — extracted from
/// the original static mockup so every tab renders fields identically.
final enrollmentGreen = AppColors.primary;
const enrollmentDarkText = Color(0xFF073E23);
const enrollmentBorderColor = Color(0xFFB9E1C7);
const enrollmentFieldFill = Color(0xFFF9FFFB);
const enrollmentHintColor = Color(0xFF71A488);
const enrollmentLabelColor = Color(0xFF075E2E);
const enrollmentHelperColor = Color(0xFF4E8A68);

InputDecoration enrollmentDecoration(
  String hint, {
  IconData? icon,
  Widget? suffixIcon,
}) => InputDecoration(
  hintText: hint,
  hintStyle: TextStyle(fontSize: 12.spSafe, color: enrollmentHintColor),
  prefixIcon: icon == null
      ? null
      : Icon(icon, color: enrollmentGreen, size: 19.spSafe),
  suffixIcon: suffixIcon,
  filled: true,
  fillColor: enrollmentFieldFill,
  contentPadding: EdgeInsets.symmetric(
    horizontal: 12.wSafe,
    vertical: 13.hSafe,
  ),
  border: _enrollmentBorder,
  enabledBorder: _enrollmentBorder,
  disabledBorder: _enrollmentBorder,
  focusedBorder: _enrollmentBorder.copyWith(
    borderSide: BorderSide(color: enrollmentGreen, width: 1.5),
  ),
);

OutlineInputBorder get _enrollmentBorder => OutlineInputBorder(
  borderRadius: BorderRadius.circular(8.rSafe),
  borderSide: BorderSide(color: enrollmentBorderColor),
);

Widget enrollmentLabel(String label, {bool required = false, String? helper}) =>
    Text.rich(
      TextSpan(
        children: [
          TextSpan(text: label),
          if (helper != null)
            TextSpan(
              text: '  $helper',
              style: TextStyle(fontSize: 10.spSafe, color: enrollmentHelperColor),
            )
          else if (!required)
            TextSpan(
              text: '  (Optional)',
              style: TextStyle(fontSize: 10.spSafe, color: enrollmentHelperColor),
            ),
          if (required)
            const TextSpan(
              text: ' *',
              style: TextStyle(color: Color(0xFFE11D48)),
            ),
        ],
      ),
      style: TextStyle(
        fontSize: 12.spSafe,
        fontWeight: FontWeight.w600,
        color: enrollmentLabelColor,
      ),
    );

/// A card-shell wrapper (title/icon header + padded body) matching the
/// original mockup's per-tab card styling.
class EnrollmentSectionShell extends StatelessWidget {
  const EnrollmentSectionShell({
    super.key,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.children,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: Colors.white,
      border: Border.all(color: const Color(0xFFBFE5CC)),
      borderRadius: BorderRadius.circular(12.rSafe),
      boxShadow: const [
        BoxShadow(
          color: Color(0x11085430),
          blurRadius: 12,
          offset: Offset(0, 4),
        ),
      ],
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          padding: EdgeInsets.all(16.wSafe),
          decoration: BoxDecoration(
            color: const Color(0xFFF0FAF4),
            borderRadius: BorderRadius.vertical(top: Radius.circular(12.rSafe)),
            border: const Border(bottom: BorderSide(color: Color(0xFFBFE5CC))),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 18.spSafe, color: enrollmentGreen),
                  SizedBox(width: 8.wSafe),
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 16.spSafe,
                      fontWeight: FontWeight.w800,
                      color: const Color(0xFF064524),
                    ),
                  ),
                ],
              ),
              SizedBox(height: 5.hSafe),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 10.5.spSafe,
                  color: const Color(0xFF3D7658),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.all(16.wSafe),
          child: Column(children: children),
        ),
      ],
    ),
  );
}

/// A labeled text field bound directly to a [TextEditingController].
class EnrollmentTextField extends StatelessWidget {
  const EnrollmentTextField({
    super.key,
    required this.label,
    required this.hint,
    required this.controller,
    this.required = false,
    this.helper,
    this.icon,
    this.keyboardType,
    this.maxLength,
    this.readOnly = false,
    this.obscureText = false,
    this.focusNode,
    this.onChanged,
    this.enableCopyPaste = true,
    this.inputFormatters,
    this.errorText,
    this.suffixIcon,
  });

  final String label;
  final String hint;
  final TextEditingController controller;
  final bool required;
  final String? helper;
  final IconData? icon;
  final TextInputType? keyboardType;
  final int? maxLength;
  final bool readOnly;
  final bool obscureText;
  final FocusNode? focusNode;
  final ValueChanged<String>? onChanged;
  final bool enableCopyPaste;
  final List<TextInputFormatter>? inputFormatters;
  final String? errorText;
  final Widget? suffixIcon;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: 13.h),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        enrollmentLabel(label, required: required, helper: helper),
        SizedBox(height: 6.h),
        TextFormField(
          controller: controller,
          focusNode: focusNode,
          keyboardType: keyboardType,
          maxLength: maxLength,
          inputFormatters: inputFormatters,
          readOnly: readOnly,
          obscureText: obscureText,
          onChanged: onChanged,
          enableInteractiveSelection: enableCopyPaste,
          contextMenuBuilder: enableCopyPaste
              ? null
              : (context, state) => const SizedBox.shrink(),
          style: TextStyle(fontSize: 13.sp, color: enrollmentDarkText),
          decoration: enrollmentDecoration(
            hint,
            icon: icon,
            suffixIcon: suffixIcon,
          ).copyWith(counterText: '', errorText: errorText),
        ),
      ],
    ),
  );
}

/// A read-only date-picker field (`dd-MM-yyyy` display format).
class EnrollmentDateField extends StatelessWidget {
  const EnrollmentDateField({
    super.key,
    required this.label,
    required this.controller,
    this.required = false,
    this.firstDate,
    this.lastDate,
  });

  final String label;
  final TextEditingController controller;
  final bool required;
  final DateTime? firstDate;
  final DateTime? lastDate;

  Future<void> _pick(BuildContext context) async {
    final date = await showDatePicker(
      context: context,
      initialDate: DateTime(1995),
      firstDate: firstDate ?? DateTime(1920),
      lastDate: lastDate ?? DateTime.now(),
    );
    if (date != null) {
      controller.text = DateFormat('dd-MM-yyyy').format(date);
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: 13.h),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        enrollmentLabel(label, required: required),
        SizedBox(height: 6.h),
        TextFormField(
          controller: controller,
          readOnly: true,
          onTap: () => _pick(context),
          style: TextStyle(fontSize: 13.sp, color: enrollmentDarkText),
          decoration:
              enrollmentDecoration(
                'dd-mm-yyyy',
                icon: Icons.calendar_month_outlined,
              ).copyWith(
                suffixIcon: Icon(
                  Icons.calendar_today_outlined,
                  size: 18.sp,
                  color: const Color(0xFF145D35),
                ),
              ),
        ),
      ],
    ),
  );
}

/// A labeled searchable dropdown bound to a `List<String>` of options.
class EnrollmentSelectField extends StatelessWidget {
  const EnrollmentSelectField({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
    this.required = false,
    this.helper,
    this.enabled = true,
    this.labelBuilder,
    this.onEmptyTap,
  });

  final String label;
  final String? value;
  final List<String> options;
  final ValueChanged<String?> onChanged;
  final bool required;
  final String? helper;
  final bool enabled;
  final String Function(String)? labelBuilder;

  /// Called instead of silently ignoring the tap when there is nothing to pick
  /// (e.g. to retry loading the list and tell the user why it is empty).
  final VoidCallback? onEmptyTap;

  void _showSearchSheet(BuildContext context) {
    if (!enabled) return;
    if (options.isEmpty) {
      onEmptyTap?.call();
      return;
    }

    final uniqueOptions = {for (final o in options) o: o}.keys.toList();
    final searchCtrl = TextEditingController();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20.r)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final query = searchCtrl.text.trim().toLowerCase();
            final filtered = uniqueOptions.where((o) {
              if (query.isEmpty) return true;
              final display = labelBuilder != null ? labelBuilder!(o) : o;
              return display.toLowerCase().contains(query) ||
                  o.toLowerCase().contains(query);
            }).toList();

            return Container(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.75,
              ),
              padding: EdgeInsets.fromLTRB(
                16.w,
                16.h,
                16.w,
                16.h + MediaQuery.of(ctx).viewInsets.bottom,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Header
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          'Select $label',
                          style: TextStyle(
                            fontSize: 16.sp,
                            fontWeight: FontWeight.w800,
                            color: enrollmentDarkText,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(ctx),
                        icon: Icon(
                          Icons.close_rounded,
                          color: Colors.grey.shade600,
                          size: 20.sp,
                        ),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                      ),
                    ],
                  ),
                  SizedBox(height: 12.h),

                  // Search input bar
                  TextField(
                    controller: searchCtrl,
                    autofocus: uniqueOptions.length > 5,
                    onChanged: (_) => setSheetState(() {}),
                    style: TextStyle(fontSize: 13.sp, color: enrollmentDarkText),
                    decoration: InputDecoration(
                      hintText: 'Search $label...',
                      hintStyle: TextStyle(
                        fontSize: 12.sp,
                        color: enrollmentHintColor,
                      ),
                      prefixIcon: Icon(
                        Icons.search_rounded,
                        color: enrollmentGreen,
                        size: 20.sp,
                      ),
                      suffixIcon: searchCtrl.text.isNotEmpty
                          ? IconButton(
                              icon: Icon(
                                Icons.clear_rounded,
                                size: 18.sp,
                                color: Colors.grey,
                              ),
                              onPressed: () {
                                searchCtrl.clear();
                                setSheetState(() {});
                              },
                            )
                          : null,
                      filled: true,
                      fillColor: enrollmentFieldFill,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 12.w,
                        vertical: 10.h,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10.r),
                        borderSide: const BorderSide(color: enrollmentBorderColor),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10.r),
                        borderSide: const BorderSide(color: enrollmentBorderColor),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10.r),
                        borderSide: BorderSide(
                          color: enrollmentGreen,
                          width: 1.5,
                        ),
                      ),
                    ),
                  ),
                  SizedBox(height: 12.h),

                  // Options List
                  Expanded(
                    child: filtered.isEmpty
                        ? Center(
                            child: Padding(
                              padding: EdgeInsets.symmetric(vertical: 24.h),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    Icons.search_off_rounded,
                                    size: 36.sp,
                                    color: enrollmentHintColor,
                                  ),
                                  SizedBox(height: 8.h),
                                  Text(
                                    'No matching options found',
                                    style: TextStyle(
                                      fontSize: 13.sp,
                                      color: enrollmentDarkText,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : ListView.separated(
                            shrinkWrap: true,
                            itemCount: filtered.length,
                            separatorBuilder: (_, __) => Divider(
                              height: 1,
                              color: Colors.grey.shade200,
                            ),
                            itemBuilder: (context, index) {
                              final item = filtered[index];
                              final isSelected = item == value;
                              final displayText = labelBuilder != null
                                  ? labelBuilder!(item)
                                  : item;

                              return ListTile(
                                contentPadding: EdgeInsets.symmetric(
                                  horizontal: 8.w,
                                  vertical: 2.h,
                                ),
                                dense: true,
                                title: Text(
                                  displayText,
                                  style: TextStyle(
                                    fontSize: 13.sp,
                                    fontWeight: isSelected
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: isSelected
                                        ? enrollmentGreen
                                        : enrollmentDarkText,
                                  ),
                                ),
                                trailing: isSelected
                                    ? Icon(
                                        Icons.check_circle_rounded,
                                        color: enrollmentGreen,
                                        size: 20.sp,
                                      )
                                    : null,
                                onTap: () {
                                  onChanged(item);
                                  Navigator.pop(ctx);
                                },
                              );
                            },
                          ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  String? _resolveSelectedText() {
    if (value == null || value!.trim().isEmpty) return null;
    final val = value!.trim();
    if (options.contains(val)) {
      return labelBuilder != null ? labelBuilder!(val) : val;
    }
    final lower = val.toLowerCase();
    for (final opt in options) {
      if (opt.toLowerCase() == lower) {
        return labelBuilder != null ? labelBuilder!(opt) : opt;
      }
    }
    return labelBuilder != null ? labelBuilder!(val) : val;
  }

  @override
  Widget build(BuildContext context) {
    final selectedText = _resolveSelectedText();

    return Padding(
      padding: EdgeInsets.only(bottom: 13.h),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          enrollmentLabel(label, required: required, helper: helper),
          SizedBox(height: 6.h),
          InkWell(
            onTap: enabled ? () => _showSearchSheet(context) : null,
            borderRadius: BorderRadius.circular(10.r),
            child: InputDecorator(
              decoration: enrollmentDecoration('').copyWith(
                suffixIcon: Icon(
                  Icons.arrow_drop_down_rounded,
                  size: 24.sp,
                  color: enabled ? enrollmentGreen : Colors.grey,
                ),
              ),
              child: Text(
                selectedText ?? '-- SELECT --',
                style: TextStyle(
                  fontSize: 13.sp,
                  color: selectedText != null
                      ? enrollmentDarkText
                      : enrollmentHintColor,
                  fontWeight: selectedText != null
                      ? FontWeight.w600
                      : FontWeight.normal,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Greys out + disables interaction with [child] when [locked] — mirrors the
/// web app's `.renewal-locked` CSS (pointer-events:none + reduced opacity)
/// used to freeze every non-editable field once a Renewal Loan's member
/// snapshot has been prefilled. Fields inside [RENEWAL_EDITABLE_KEYS] on the
/// web (address, co-applicant, Loan Details, house KYC) are simply never
/// wrapped in this widget.
class RenewalLock extends StatelessWidget {
  const RenewalLock({super.key, required this.locked, required this.child});

  final bool locked;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!locked) return child;
    return IgnorePointer(
      child: Opacity(opacity: 0.55, child: child),
    );
  }
}

/// The `id` strings for an API-fetched lookup list (`[{id, name, ...}]`) —
/// use these, never display names, as an [EnrollmentSelectField]'s
/// `value`/`options`, since names aren't guaranteed unique (e.g. two
/// different centers can share a name) but ids always are.
List<String> enrollmentIdOptions(List<dynamic> items) => items
    .whereType<Map>()
    .map((e) => e['id']?.toString())
    .whereType<String>()
    .toList();

/// Builds a `labelBuilder` that maps an id (from [enrollmentIdOptions]) back
/// to its display name for the given lookup list.
String Function(String) enrollmentIdLabelBuilder(List<dynamic> items) {
  return (id) {
    Map? match;
    for (final e in items) {
      if (e is Map && e['id']?.toString() == id) {
        match = e;
        break;
      }
    }
    if (match == null) return id;
    return (match['name'] ?? match['productName'] ?? id).toString();
  };
}
