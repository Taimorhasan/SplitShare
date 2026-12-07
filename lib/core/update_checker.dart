import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'feedback.dart';
import 'widgets/dialogs.dart';

/// Self-updates for the APK shared outside the Play Store.
///
/// Every release is a **GitHub Release** on this repo with the APK and a
/// `latest.json` ({version, notes, apk}) attached, tagged like `v1.0.3`
/// (matching `version:` in pubspec.yaml); `tool/release.ps1` makes both. On start
/// the app asks GitHub for the latest release; if it is newer than the
/// installed version, it offers "Update now", which downloads the APK and
/// lets Android install it over the old one (same signing key = data kept).
///
/// Only this repo is ever checked, over HTTPS, and Android refuses an APK
/// signed with a different key, so a stranger can't push an "update".
class UpdateChecker {
  UpdateChecker._();

  static const _owner = 'Taimorhasan';
  static const _repo = 'SplitShare';
  static const _lastCheckKey = 'update_last_check';
  static const _skipKey = 'update_skip_version';

  static bool _running = false;

  /// Checks GitHub for a newer release.
  ///
  /// [manual] (from Profile → Check for updates) always checks and says
  /// "You're up to date"; the automatic check runs at most every 6 hours and
  /// stays quiet unless there is an update the user hasn't skipped.
  static Future<void> check({bool manual = false}) async {
    if (kIsWeb || !Platform.isAndroid || _running) return;
    _running = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now().millisecondsSinceEpoch;
      if (!manual) {
        final last = prefs.getInt(_lastCheckKey) ?? 0;
        if (now - last < const Duration(hours: 6).inMilliseconds) return;
      }

      final release = await _latest();
      await prefs.setInt(_lastCheckKey, now);
      final installed = (await PackageInfo.fromPlatform()).version;

      if (release == null || !_isNewer(release.version, installed)) {
        if (manual) {
          AppToast.success("You're on the latest version ($installed).");
        }
        return;
      }
      if (!manual && prefs.getString(_skipKey) == release.version) return;

      final notes = release.notes.trim();
      final update = await AppDialogs.confirm(
        title: 'Update available · v${release.version}',
        message: [
          'You have v$installed.',
          if (notes.isNotEmpty)
            notes.length > 400 ? '${notes.substring(0, 400)}…' : notes,
          'Tap Update now, then open the download and tap Install. '
              'Your data stays as it is.',
        ].join('\n\n'),
        confirmLabel: 'Update now',
        cancelLabel: 'Later',
        icon: Icons.system_update_rounded,
      );
      if (!update) {
        await prefs.setString(_skipKey, release.version);
        return;
      }
      final ok = await launchUrl(
        Uri.parse(release.apkUrl),
        mode: LaunchMode.externalApplication,
      );
      if (!ok) {
        AppToast.error("Couldn't open the download. Try again from Profile.");
      }
    } catch (e) {
      debugPrint('update check failed: $e');
      if (manual) {
        AppToast.error("Couldn't check for updates. Check your connection.");
      }
    } finally {
      _running = false;
    }
  }

  /// Reads `latest.json` from the newest release first: a plain file
  /// download, so it isn't limited like GitHub's API (60 calls an hour per
  /// internet address — easily used up when many phones share a carrier's
  /// address). Falls back to the API for releases without the file.
  static Future<_Release?> _latest() async {
    try {
      final r = await _fromManifest();
      if (r != null) return r;
    } catch (e) {
      debugPrint('latest.json failed: $e');
    }
    return _fromApi();
  }

  static Future<_Release?> _fromManifest() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(Uri.parse(
          'https://github.com/$_owner/$_repo/releases/latest/download/latest.json'));
      req.headers.set(HttpHeaders.userAgentHeader, 'SplitShare-app');
      final res = await req.close().timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return null;
      final text = (await res.transform(utf8.decoder).join())
          .replaceFirst('\uFEFF', ''); // tolerate a byte-order mark
      final json = jsonDecode(text) as Map<String, dynamic>;
      final version = (json['version'] ?? '').toString().replaceFirst(RegExp(r'^[vV]'), '');
      final url = (json['apk'] ?? '').toString();
      if (version.isEmpty || !_trusted(url)) return null;
      return _Release(
        version: version,
        notes: (json['notes'] ?? '').toString(),
        apkUrl: url,
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Only ever download from this repo's GitHub release files.
  static bool _trusted(String url) => url.startsWith(
      'https://github.com/$_owner/$_repo/releases/download/');

  static Future<_Release?> _fromApi() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(Uri.parse(
          'https://api.github.com/repos/$_owner/$_repo/releases/latest'));
      req.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      req.headers.set(HttpHeaders.userAgentHeader, 'SplitShare-app');
      final res = await req.close().timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return null; // 404 = no release yet
      final body = await res.transform(utf8.decoder).join();
      final json = jsonDecode(body) as Map<String, dynamic>;
      final tag = (json['tag_name'] ?? '').toString();
      final assets = (json['assets'] as List? ?? const [])
          .whereType<Map>()
          .where((a) => a['name'].toString().toLowerCase().endsWith('.apk'))
          .toList();
      if (tag.isEmpty || assets.isEmpty) return null;
      final url = assets.first['browser_download_url'].toString();
      if (!_trusted(url)) return null;
      return _Release(
        version: tag.replaceFirst(RegExp(r'^[vV]'), ''),
        notes: (json['body'] ?? '').toString(),
        apkUrl: url,
      );
    } finally {
      client.close(force: true);
    }
  }

  /// "1.0.10" > "1.0.9"; ignores a "+build" suffix.
  @visibleForTesting
  static bool isNewer(String latest, String installed) =>
      _isNewer(latest, installed);

  static bool _isNewer(String latest, String installed) {
    List<int> parts(String v) => v
        .split('+')
        .first
        .split('.')
        .map((p) => int.tryParse(RegExp(r'\d+').stringMatch(p) ?? '') ?? 0)
        .toList();
    final a = parts(latest), b = parts(installed);
    for (var i = 0; i < 3; i++) {
      final x = i < a.length ? a[i] : 0;
      final y = i < b.length ? b[i] : 0;
      if (x != y) return x > y;
    }
    return false;
  }
}

class _Release {
  final String version;
  final String notes;
  final String apkUrl;
  _Release({required this.version, required this.notes, required this.apkUrl});
}
