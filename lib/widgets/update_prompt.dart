import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/app_update.dart';

class UpdatePrompt {
  static final Uri _downloadPage = Uri.parse(
    'https://quran.damarcreative.my.id/download/',
  );

  static Future<void> show(BuildContext context, AppUpdate update) {
    final colorScheme = Theme.of(context).colorScheme;

    return showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: Theme.of(dialogContext).cardColor,
        icon: Icon(Icons.system_update_alt, color: colorScheme.primary),
        title: Text(
          'Update available',
          style: GoogleFonts.spaceGrotesk(
            color: colorScheme.onSurface,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Text(
          'Version v${update.version} is available.',
          style: GoogleFonts.spaceGrotesk(color: colorScheme.onSurface),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Later'),
          ),
          TextButton(
            onPressed: () => _openLink(context, dialogContext, _downloadPage),
            child: const Text('View download'),
          ),
        ],
      ),
    );
  }

  static Future<void> _openLink(
    BuildContext context,
    BuildContext dialogContext,
    Uri uri,
  ) async {
    Navigator.pop(dialogContext);
    try {
      final launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched) throw Exception('Could not launch download page.');
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open the download page.')),
      );
    }
  }
}
