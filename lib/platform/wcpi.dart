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
import 'dart:io';

import 'package:flutter/material.dart';

import '../view_models/dsp_controller_view_model.dart';

/// Transport used between Dart and the native side.
enum WcpiTransport {
  /// Android: platform MethodChannel (channels 'audio_capture' / 'wecho_dsp').
  methodChannel,

  /// Windows: named pipe server to the APO host process.
  pipeServer,
}

/// Wecho Cross-Platform interface (WCPI).
///
/// Capabilities are grouped into two directions:
/// - [invoke] — Dart calls the native side.
/// - [recv]   — the native side pushes events into Dart.
///
/// Each platform (android/, windows/; ios/linux/macos pending investigation)
/// provides a [WCPI] subclass. Methods not implemented on a platform keep the
/// base-class defaults (null / false / empty stream), so subclasses only
/// override what they actually support. UI-level capabilities (pages,
/// feature toggles) are listed at the bottom and branch on `Platform.isXxx`
/// in the current call sites until they are migrated.
abstract class WCPI {
  /// Current platform implementation. Concrete classes live in the platform
  /// directories (e.g. android/wcpi_android.dart) and are selected via
  /// conditional imports per compilation target; null on unsupported
  /// platforms, callers must degrade gracefully.
  static WCPI? get instance =>
      throw UnimplementedError('WCPI.instance: not wired yet; configure the '
          'conditional imports once the per-platform classes exist');

  /// Transport this implementation speaks to the native side.
  WcpiTransport get transport;

  // ── invoke: Dart → native ─────────────────────────────────────────────

  /// Average single-frame DSP processing latency in milliseconds.
  /// Currently Android only (polled once per second for the header readout).
  Future<double?> getProcessingLatency() async => null;

  /// Current capture/playback sample rate and bit depth. The settings page
  /// hardcodes 48 kHz / 32-bit today; a native method does not exist yet.
  Future<WcpiAudioFormat?> getAudioFormat() async => null;

  /// Current audio output device, e.g. 'Speaker (Realtek...)'. 
  /// Currently Android only.
  Future<String?> getCurrentOutput() async => null;

  /// Magnitude response of the device-simulation EQ, one value per band.
  /// Used by the frequency-response graph.
  Future<List<double>?> getDeviceSimulationFreqResponse() async => null;

  /// Push one effect parameter to the DSP. [paramId] is a [ParamID.index],
  /// [value] may be int/double/String/List. Returns true on success.
  /// Implemented on both Android and Windows.
  Future<bool> setEffectParam(int paramId, Object? value,
      {bool initialize = false}) async =>
      false;

  /// Platform startup hook. Android: request Shizuku permission, start the
  /// DSP status polling and fetch the capture status. Windows: push the full
  /// config snapshot to the APO. Implemented on both platforms.
  Future<void> init(DSPControllerViewModel viewModel) async {}

  // ── recv: native → Dart ───────────────────────────────────────────────

  /// Broadcast stream emitting TCC script compile errors pushed by the DSP.
  /// Implemented on both platforms ('onScriptCompileError' event).
  Stream<String> get onScriptCompileError => const Stream.empty();

  // ── UI capabilities (page / feature toggles) ──────────────────────────
  //
  // Feature flags are prefixed with the initials of the platforms that
  // provide them: W(indows), L(inux), M(acOS), A(ndroid), I(OS). All
  // initials are uppercase. The base class derives them from the running
  // platform, so subclasses only need to override when a flag diverges
  // from the naming.

  /// Custom title bar (drag / double-click maximize / version badge) on
  /// desktop platforms only.
  // ignore: non_constant_identifier_names
  bool get W_L_M_usesCustomTitleBar =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  /// Onboarding flow on mobile platforms only.
  // ignore: non_constant_identifier_names
  bool get A_I_showsOnboarding => Platform.isAndroid || Platform.isIOS;

  /// Per-app blacklist entry in the settings page, Android only.
  // ignore: non_constant_identifier_names
  bool get A_supportsAppBlacklist => Platform.isAndroid;

  /// APO install/maintenance support, Windows only.
  // ignore: non_constant_identifier_names
  bool get W_supportsApoMaintenance => Platform.isWindows;

  /// Main DSP controller UI: [DspControllerWindows] on Windows, DSPController
  /// on Android (platform/android/dsp_controller_android.dart).
  Widget buildControllerWidget(DSPControllerViewModel viewModel);
}

/// Capture/playback audio format snapshot reported by [WCPI.getAudioFormat].
class WcpiAudioFormat {
  const WcpiAudioFormat({
    required this.captureSampleRate,
    required this.playbackSampleRate,
    required this.captureBitDepth,
    required this.playbackBitDepth,
  });

  final int captureSampleRate;
  final int playbackSampleRate;
  final int captureBitDepth;
  final int playbackBitDepth;
}
