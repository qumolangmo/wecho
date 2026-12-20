// Copyright (C) 2026 qumolangmo
//
// This file is part of Wecho.
//
// Wecho is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// Wecho is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with Wecho.  If not, see <https://www.gnu.org/licenses/>.

import 'dart:async';
import 'dart:convert';

import 'package:dartz/dartz.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../view_models/dsp_controller_view_model.dart';

/// Load state of the installed-app list used by the per-app blacklist page.
enum AppsLoadState { idle, loading, loaded, noPermission }

/// Android-only features beyond the generic WCPI capability set:
/// power saving, recents exclusion, the per-app blacklist with its
/// installed-app cache, capture control and app-details navigation.
/// All native calls go through the 'audio_capture' MethodChannel.
///
/// The view model owns one instance and forwards its state-change
/// notifications so the UI rebuilds on updates.
class FeatureAndroid {
  FeatureAndroid({this.onStateChanged});

  /// Called after any state field changes, mirroring the view model's
  /// state listener pattern.
  final void Function()? onStateChanged;

  static const MethodChannel _channel = MethodChannel('audio_capture');

  // ── state ─────────────────────────────────────────────────────────────

  bool powerSaving = true;
  bool showInTaskManager = true;
  Set<String> appBlacklist = {};
  List<Map<String, dynamic>> installedApps = [];
  AppsLoadState appsLoadState = AppsLoadState.idle;

  void _notify() => onStateChanged?.call();

  // ── persistence ───────────────────────────────────────────────────────

  /// Reads powerSaving / showInTaskManager / appBlacklist from
  /// SharedPreferences. Keys are unchanged from the previous view-model
  /// implementation, so persisted values stay compatible.
  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    powerSaving = prefs.getBool('powerSaving') ?? true;
    showInTaskManager = prefs.getBool('showInTaskManager') ?? true;
    final blacklistJson = prefs.getString('appBlacklist');
    if (blacklistJson != null) {
      appBlacklist =
          (jsonDecode(blacklistJson) as List).cast<String>().toSet();
    }
  }

  /// Persists the mutable state back to SharedPreferences.
  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('powerSaving', powerSaving);
    await prefs.setBool('showInTaskManager', showInTaskManager);
    await prefs.setString('appBlacklist', jsonEncode(appBlacklist.toList()));
  }

  /// Pushes the freshly loaded powerSaving / showInTaskManager values to
  /// the native side (same as the view model did right after loading).
  Future<void> applyStartup() async {
    await setPowerSaving(powerSaving);
    await setShowInTaskManager(showInTaskManager);
  }

  // ── power saving / recents exclusion ──────────────────────────────────

  /// Requests the Shizuku permission needed by the DSP service.
  Future<void> requestShizukuPermission() async {
    await _channel.invokeMethod('requestShizukuPermission');
    _notify();
  }

  Future<void> setPowerSaving(bool enabled) async {
    powerSaving = enabled;
    await _channel.invokeMethod('setPowerSaving', enabled);
    _notify();
  }

  /// Toggles the recent-apps screen exclusion. Android-only concept; the
  /// Windows channel has no such method and would throw.
  Future<void> setShowInTaskManager(bool enabled) async {
    showInTaskManager = enabled;
    await _channel.invokeMethod('setExcludeFromRecents', !enabled);
    _notify();
  }

  // ── per-app blacklist ─────────────────────────────────────────────────

  /// Loads the installed-app list into [installedApps] and updates
  /// [appsLoadState]. A failed or empty fetch maps to [AppsLoadState.noPermission].
  Future<void> loadInstalledApps() async {
    if (appsLoadState == AppsLoadState.loaded) return;
    appsLoadState = AppsLoadState.loading;
    _notify();

    try {
      final result = await fetchInstalledApps();
      result.fold(
        (_) {
          installedApps = [];
          appsLoadState = AppsLoadState.noPermission;
        },
        (apps) {
          installedApps = apps;
          appsLoadState =
              installedApps.isEmpty ? AppsLoadState.noPermission : AppsLoadState.loaded;
        },
      );
    } catch (_) {
      installedApps = [];
      appsLoadState = AppsLoadState.noPermission;
    } finally {
      _notify();
    }
  }

  /// Raw installed-app query (15 s timeout), no state mutation.
  Future<Either<AppError, List<Map<String, dynamic>>>>
      fetchInstalledApps() async {
    try {
      final result = await _channel
          .invokeMethod<List>('getInstalledApps')
          .timeout(const Duration(seconds: 15));
      final parsed = <Map<String, dynamic>>[];
      for (final item in result ?? []) {
        if (item is Map) parsed.add(Map<String, dynamic>.from(item));
      }
      return Right(parsed);
    } on PlatformException catch (e) {
      return Left(AppError(e.message ?? 'Unknown error'));
    } on TimeoutException {
      return Left(AppError('getInstalledApps timed out'));
    }
  }

  Future<void> setAppBlacklist(Set<String> packageNames) async {
    appBlacklist = packageNames;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('appBlacklist', jsonEncode(packageNames.toList()));
    _notify();
  }

  /// Opens the system app-details page for Wecho (notification permission
  /// entry point).
  Future<Either<AppError, void>> openAppDetailSettings() async {
    try {
      await _channel.invokeMethod('openAppDetailSettings');
      return const Right(null);
    } on PlatformException catch (e) {
      return Left(AppError(e.message ?? 'Unknown error'));
    }
  }

  // ── capture control ───────────────────────────────────────────────────

  /// Starts audio capture (triggers the MediaProjection consent dialog when
  /// no session is active).
  Future<Either<AppError, void>> startCapture() => _invoke('startCapture');

  /// Stops the running audio capture session.
  Future<Either<AppError, void>> stopCapture() => _invoke('stopCapture');

  /// Current capture status; false when the query fails.
  Future<bool> getCaptureStatus() async {
    try {
      return await _channel.invokeMethod<bool>('getCaptureStatus') ?? false;
    } on PlatformException {
      return false;
    }
  }

  Future<Either<AppError, void>> _invoke(String method) async {
    try {
      await _channel.invokeMethod(method);
      return const Right(null);
    } on PlatformException catch (e) {
      return Left(AppError(e.message ?? 'Unknown error'));
    }
  }
}
