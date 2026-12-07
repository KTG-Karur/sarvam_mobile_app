import 'package:flutter/material.dart';
import 'package:sarvam/services/app_permission_service.dart';

/// A red bar above every screen while location ("Allow all the time", precise)
/// or battery optimisation is not set for Live Tracking. Tapping it opens the
/// settings screen that fixes it. Hidden when everything is set or signed out.
class TrackingSetupBar extends StatelessWidget {
  const TrackingSetupBar({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SetupIssue?>(
      valueListenable: AppPermissionService.setupIssue,
      child: child,
      builder: (context, issue, child) {
        if (issue == null) return child!;
        return Column(
          children: [
            Material(
              color: const Color(0xFFB91C1C),
              child: InkWell(
                onTap: () => AppPermissionService.fix(issue),
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    child: Row(
                      children: [
                        const Icon(Icons.location_off, color: Colors.white, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            AppPermissionService.barText(issue),
                            style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                          ),
                        ),
                        const Icon(Icons.chevron_right, color: Colors.white, size: 18),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // The bar already covers the status bar area.
            Expanded(
              child: MediaQuery.removePadding(context: context, removeTop: true, child: child!),
            ),
          ],
        );
      },
    );
  }
}
