import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:pub_semver/pub_semver.dart';

import '../models/app_update.dart';

class UpdateService {
  UpdateService({
    Future<http.Response> Function(Uri uri)? getLatestRelease,
    Future<String> Function()? getCurrentVersion,
  }) : _getLatestRelease = getLatestRelease ?? _fetchLatestRelease,
       _getCurrentVersion = getCurrentVersion ?? _loadCurrentVersion;

  static final Uri _releaseEndpoint = Uri.parse(
    const String.fromEnvironment(
      'UPDATE_CHECK_URL',
      defaultValue:
          'https://api.github.com/repos/Damarcreative/Quran-App/releases/latest',
    ),
  );

  final Future<http.Response> Function(Uri uri) _getLatestRelease;
  final Future<String> Function() _getCurrentVersion;

  Future<AppUpdate?> checkForUpdate() async {
    try {
      final localVersion = Version.parse(await _getCurrentVersion());
      final response = await _getLatestRelease(
        _releaseEndpoint,
      ).timeout(const Duration(seconds: 10));

      if (response.statusCode != 200) {
        throw FormatException('GitHub returned status ${response.statusCode}.');
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Invalid GitHub release response.');
      }

      final tagName = decoded['tag_name'];
      if (tagName is! String || tagName.trim().isEmpty) {
        throw const FormatException('Release tag is missing.');
      }

      final versionText = tagName.trim().replaceFirst(
        RegExp(r'^v', caseSensitive: false),
        '',
      );
      final latestVersion = Version.parse(versionText);
      if (latestVersion <= localVersion) return null;

      final releaseUrl = _webUri(decoded['html_url']);
      final assets = decoded['assets'];
      if (assets != null && assets is! List) {
        throw const FormatException('Invalid release assets.');
      }

      return AppUpdate(
        version: latestVersion.toString(),
        changelog: decoded['body'] is String ? decoded['body'] as String : '',
        releaseUrl: releaseUrl,
        apkUrl: _firstApkUrl(assets as List<dynamic>?),
      );
    } on UpdateCheckException {
      rethrow;
    } catch (error) {
      throw UpdateCheckException(error);
    }
  }

  static Future<http.Response> _fetchLatestRelease(Uri uri) {
    return http.get(
      uri,
      headers: {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'Quran-App',
      },
    );
  }

  static Future<String> _loadCurrentVersion() async {
    return (await PackageInfo.fromPlatform()).version;
  }

  static Uri _webUri(Object? value) {
    if (value is String) {
      final uri = Uri.tryParse(value);
      if (uri != null &&
          (uri.scheme == 'https' || uri.scheme == 'http') &&
          uri.host.isNotEmpty) {
        return uri;
      }
    }
    throw const FormatException('Release URL is invalid.');
  }

  static Uri? _firstApkUrl(List<dynamic>? assets) {
    if (assets == null) return null;

    for (final asset in assets) {
      if (asset is! Map<String, dynamic>) continue;
      final name = asset['name'];
      final contentType = asset['content_type'];
      final isApk =
          (name is String && name.toLowerCase().endsWith('.apk')) ||
          contentType == 'application/vnd.android.package-archive';
      if (!isApk) continue;

      final url = asset['browser_download_url'];
      if (url is String) {
        final uri = Uri.tryParse(url);
        if (uri != null &&
            (uri.scheme == 'https' || uri.scheme == 'http') &&
            uri.host.isNotEmpty) {
          return uri;
        }
      }
    }
    return null;
  }
}

class UpdateCheckException implements Exception {
  const UpdateCheckException(this.cause);

  final Object cause;

  @override
  String toString() => 'Update check failed: $cause';
}
