import 'package:sarvam/theme/app_colors.dart';
import 'package:flutter/material.dart';

/// One option in a [SearchableDropdownField]: a value plus the label shown
/// and searched on. [searchText] adds extra words to match against (e.g. an
/// employee's ID and branch name) without changing what's displayed.
class DropdownOption<T> {
  const DropdownOption({
    required this.value,
    required this.label,
    this.searchText,
    this.enabled = true,
  });

  final T value;
  final String label;
  final String? searchText;

  /// Shown greyed-out and not tappable — e.g. a leave type with no
  /// remaining balance. Still matched by search like any other option.
  final bool enabled;

  String get _haystack =>
      searchText == null ? label.toLowerCase() : '$label $searchText'.toLowerCase();
}

/// A searchable bottom-sheet dropdown for any `{value, label}` list
/// (mobile-app-corrections.pdf, correction 3). Generalizes the picker
/// sheet originally built for `IdDropdown` (BM/group_assignment) so every
/// dropdown in the app can share one search UI instead of a plain
/// `DropdownButton`/`DropdownButtonFormField`.
///
/// Search ignores case and matches anywhere in the label (plus
/// [DropdownOption.searchText] when supplied). Keeps the current selection
/// when the sheet is closed without picking anything.
class SearchableDropdownField<T> extends StatelessWidget {
  const SearchableDropdownField({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
    this.enabled = true,
    this.placeholder = '-- Select --',
    this.filled = false,
    this.validator,
  });

  final String label;
  final T? value;
  final List<DropdownOption<T>> options;
  final ValueChanged<T?> onChanged;
  final bool enabled;
  final String placeholder;

  /// Match the boxed, filled look of a `DropdownButtonFormField` inside a
  /// `Form` (label floats above instead of inline) instead of the compact
  /// `IdDropdown` card style.
  final bool filled;

  /// When set, wraps the field in a `FormField<T>` so it participates in
  /// the surrounding `Form`'s `validate()`, showing the error text below
  /// the field — same as `DropdownButtonFormField`'s own `validator`.
  final String? Function(T?)? validator;

  DropdownOption<T>? get _selected =>
      options.where((o) => o.value == value).firstOrNull;

  void _open(BuildContext context, {FormFieldState<T>? formState}) {
    if (!enabled || options.isEmpty) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _SearchablePickerSheet<T>(
        label: label,
        selectedValue: value,
        options: options,
        onSelected: (picked) {
          Navigator.of(ctx).pop();
          formState?.didChange(picked);
          onChanged(picked);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (validator != null) {
      return FormField<T>(
        initialValue: value,
        validator: validator,
        builder: (state) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildField(context, formState: state),
            if (state.hasError)
              Padding(
                padding: const EdgeInsets.only(top: 6, left: 12),
                child: Text(
                  state.errorText!,
                  style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      );
    }
    return _buildField(context);
  }

  Widget _buildField(BuildContext context, {FormFieldState<T>? formState}) {
    final selected = _selected;
    final hasValue = selected != null;
    final selectedText = selected?.label ?? placeholder;

    if (filled) {
      return InkWell(
        onTap: () => _open(context, formState: formState),
        borderRadius: BorderRadius.circular(10),
        child: InputDecorator(
          decoration: InputDecoration(
            labelText: label,
            suffixIcon: const Icon(Icons.arrow_drop_down_rounded),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
            enabled: enabled,
          ),
          child: Text(
            selectedText,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: hasValue ? null : Theme.of(context).hintColor,
            ),
          ),
        ),
      );
    }

    return InkWell(
      onTap: () => _open(context, formState: formState),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          border: Border.all(
            color: enabled ? const Color(0xFFCBD5E1) : const Color(0xFFE2E8F0),
          ),
          borderRadius: BorderRadius.circular(8),
          color: enabled ? Colors.white : const Color(0xFFF8FAFC),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: enabled ? const Color(0xFF64748B) : const Color(0xFF94A3B8),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    selectedText,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: hasValue ? FontWeight.w700 : FontWeight.w400,
                      color: hasValue ? const Color(0xFF1E293B) : const Color(0xFF94A3B8),
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              Icons.search_rounded,
              size: 18,
              color: enabled ? AppColors.primary : const Color(0xFF94A3B8),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.arrow_drop_down_rounded,
              size: 22,
              color: enabled ? const Color(0xFF64748B) : const Color(0xFFCBD5E1),
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchablePickerSheet<T> extends StatefulWidget {
  const _SearchablePickerSheet({
    required this.label,
    required this.selectedValue,
    required this.options,
    required this.onSelected,
  });

  final String label;
  final T? selectedValue;
  final List<DropdownOption<T>> options;
  final ValueChanged<T?> onSelected;

  @override
  State<_SearchablePickerSheet<T>> createState() => _SearchablePickerSheetState<T>();
}

class _SearchablePickerSheetState<T> extends State<_SearchablePickerSheet<T>> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mediaQuery = MediaQuery.of(context);
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? widget.options
        : widget.options.where((o) => o._haystack.contains(q)).toList();

    return Container(
      constraints: BoxConstraints(maxHeight: mediaQuery.size.height * 0.75),
      margin: EdgeInsets.only(bottom: mediaQuery.viewInsets.bottom),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 10),
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: const Color(0xFFE2E8F0),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Select ${widget.label}',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close, color: Color(0xFF64748B)),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _searchCtrl,
              autofocus: widget.options.length > 5,
              onChanged: (val) => setState(() => _query = val),
              decoration: InputDecoration(
                hintText: 'Search ${widget.label.toLowerCase()}...',
                hintStyle: const TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
                prefixIcon: Icon(Icons.search_rounded, color: AppColors.primary, size: 20),
                suffixIcon: _query.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, size: 18, color: Color(0xFF64748B)),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() => _query = '');
                        },
                      )
                    : null,
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                isDense: true,
                filled: true,
                fillColor: const Color(0xFFF8FAFC),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: AppColors.primary, width: 1.5),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Flexible(
            child: filtered.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.search_off_rounded, size: 36, color: Color(0xFF94A3B8)),
                        const SizedBox(height: 8),
                        Text(
                          'No results',
                          style: const TextStyle(color: Color(0xFF64748B), fontSize: 13),
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    shrinkWrap: true,
                    itemCount: filtered.length,
                    separatorBuilder: (_, __) => const Divider(height: 1, color: Color(0xFFF1F5F9)),
                    itemBuilder: (context, index) {
                      final option = filtered[index];
                      final isSelected = option.value == widget.selectedValue;

                      return Material(
                        color: isSelected ? const Color(0xFFE6F5EC) : Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                        child: InkWell(
                          onTap: option.enabled
                              ? () => widget.onSelected(option.value)
                              : null,
                          borderRadius: BorderRadius.circular(8),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    option.label,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                                      color: !option.enabled
                                          ? const Color(0xFF94A3B8)
                                          : isSelected
                                          ? AppColors.primary
                                          : const Color(0xFF1E293B),
                                    ),
                                  ),
                                ),
                                if (isSelected)
                                  Icon(Icons.check_circle_rounded, color: AppColors.primary, size: 18),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }
}
