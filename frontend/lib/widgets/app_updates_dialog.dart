import 'package:flutter/material.dart';
import 'package:flutter_app_updater/flutter_app_updater.dart' as updater;

import '../services/app_update_service.dart';

/// Opens the shared `flutter_app_updater` dialog configured for WTT Organizer
/// (parallel GitHub Releases + passive LAN proxy check on mobile/desktop, or
/// copyable terminal install command on Flatpak).
Future<void> showWttAppUpdatesDialog(BuildContext context) {
  final service = AppUpdateService.instance;
  final flatpakConfig = service.isFlatpak
      ? const FlatpakUpdateConfig(
          defaultDownloadUrl: AppUpdateService.defaultFlatpakDownloadUrl,
        )
      : null;

  return showDialog<void>(
    context: context,
    builder: (_) => updater.AppUpdatesDialog(
      updaterService: service.createUpdaterService(),
      flatpakConfig: flatpakConfig,
    ),
  );
}
