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
import 'package:flutter/services.dart';

import '../view_models/dsp_controller_view_model.dart';

/// Transport used between Dart and the native side.
enum WcpiTransport {
  /// Android: platform MethodChannel (channels 'audio_capture' / 'wecho_dsp').
  methodChannel,

  /// Windows: named pipe server to the APO host process.
  pipeServer,

  /// Linux: Unix domain socket to the DSP host daemon.
  unixSocket,
}

/// Wecho Cross-Platform interface (WCPI).
///
/// Capabilities are grouped into two directions:
/// - [invoke] — Dart calls the native side.
/// - [recv]   — the native side pushes events into Dart.
///
/// Each platform (android/, windows/, linux/) provides a [WCPI] subclass.
/// Methods not implemented on a platform keep the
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

  /// Push the master enable switch to the DSP. Both platforms.
  Future<bool> setMasterEnabled(bool enabled) async => false;

  /// Ask the native side to reload the config for [deviceKey]. Both platforms.
  Future<bool> reloadConfig(String deviceKey) async => false;

  /// Real output devices seen by the DSP host (the Wecho DSP entry sink is
  /// excluded). Linux only; the settings page lets the user pick one as the
  /// actual playback device.
  Future<List<WcpiOutputDevice>?> listOutputDevices() async => null;

  /// Sets the DSP host's playback device by sink name. Linux only.
  Future<bool> setOutputDevice(String name) async => false;

  /// Sink name of the playback device currently applied by the DSP host
  /// ("" when none). Linux only.
  Future<String?> getOutputDevice() async => null;

  /// Read a bundled asset file through the native side. Both platforms.
  Future<String?> readAssetFile(String relPath) async => null;

  /// Native-reported app version (used to detect the APO/App mismatch on
  /// Windows). Both platforms.
  Future<String?> getAppVersion() async => null;

  /// Filtered log lines, each [tag, message, timestamp]. Both platforms.
  Future<List<List<dynamic>>?> getLogs(List<String> tags, int maxCount) async =>
      null;

  /// Enable/disable the auto output-device switch. Android only; the
  /// Windows channel has no such method (the old code swallowed the error).
  Future<bool> setAutoOutputSwitch(bool enabled) async => false;

  /// Run the privileged LOOP_BACK feasibility probe. Returns a multi-line
  /// report (one line per sample-rate fallback attempt), or null when the
  /// privileged service is unavailable. Android only; logs are also visible
  /// through [getLogs] with the loopback tag.
  Future<String?> probeLoopback() async => null;

  /// Active capture path: 'loopback' or 'projection'. Android only; used by
  /// the settings info card to show the mode with its capture bit depth.
  Future<String?> getCaptureMode() async => null;

  /// Platform startup hook. Android: request Shizuku permission, start the
  /// DSP status polling and fetch the capture status. Windows: push the full
  /// config snapshot to the APO. Implemented on both platforms.
  Future<void> init(DSPControllerViewModel viewModel) async {}

  // ── recv: native → Dart ───────────────────────────────────────────────

  /// Broadcast stream emitting TCC script compile errors pushed by the DSP.
  /// Implemented on both platforms ('onScriptCompileError' event).
  Stream<String> get onScriptCompileError => const Stream.empty();

  /// Wire the native -> Dart event dispatcher (recv direction) onto this
  /// platform's transport. Base class: no-op for platforms without native
  /// events yet.
  void installEventDispatcher(DspNativeCallbacks callbacks) {}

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

/// One selectable real output device reported by [WCPI.listOutputDevices].
class WcpiOutputDevice {
  const WcpiOutputDevice({
    required this.name,
    required this.description,
    required this.isDefault,
  });

  /// Pulse sink name, used as the key for setOutputDevice / persistence.
  final String name;

  /// Human-readable device description for the settings UI.
  final String description;

  /// Whether the device is currently the system default (control center).
  final bool isDefault;
}

// ── Transport: MethodChannel bridge (used by the channel-based platform
//    implementations until the pipe server transport lands) ────────────────

abstract class DspPlatformBridge {
  factory DspPlatformBridge() {
    if (Platform.isWindows || Platform.isLinux) {
      return MethodChannelBridge('wecho_dsp');
    }
    // Android runner.
    return MethodChannelBridge('audio_capture');
  }

  /// Sends a method with optional arguments to the native side.
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]);

  /// Installs the native -> Dart callback dispatcher.
  void setMethodCallHandler(
      Future<dynamic> Function(MethodCall call)? handler);
}

class MethodChannelBridge implements DspPlatformBridge {
  MethodChannelBridge(String name) : _channel = MethodChannel(name);

  final MethodChannel _channel;

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) {
    return _channel.invokeMethod<T>(method, arguments);
  }

  @override
  void setMethodCallHandler(
      Future<dynamic> Function(MethodCall call)? handler) {
    _channel.setMethodCallHandler(handler);
  }
}

/// recv-direction event bundle pushed by the native side.
class DspNativeCallbacks {
  DspNativeCallbacks({
    this.onCaptureStatusChanged,
    this.onAudioOutputChanged,
    this.onOutputModeChanged,
    this.onScriptCompileError,
  });

  /// Pushed when capture starts/stops.
  final void Function(bool capturing)? onCaptureStatusChanged;

  /// Pushed when the default audio output device changes.
  final void Function(String device)? onAudioOutputChanged;

  /// Pushed when the output mode (normal/direct) changes.
  final Future<void> Function(String output)? onOutputModeChanged;

  /// Pushed when a TCC script fails to compile in the DSP.
  final void Function(String error)? onScriptCompileError;
}

void installNativeEventDispatcher(
    DspPlatformBridge bridge, DspNativeCallbacks callbacks) {
  final table = <String, Future<void> Function(dynamic args)>{
    'updateCaptureStatus': (args) async =>
        callbacks.onCaptureStatusChanged?.call(args as bool),
    'audioOutputChanged': (args) async =>
        callbacks.onAudioOutputChanged?.call(args as String),
    'onOutputModeChanged': (args) async => callbacks.onOutputModeChanged?.call(
        Map<String, dynamic>.from(args as Map)['output'] as String),
    'onScriptCompileError': (args) async =>
        callbacks.onScriptCompileError?.call(args as String),
  };

  bridge.setMethodCallHandler((call) async {
    final handler = table[call.method];
    if (handler != null) {
      await handler(call.arguments);
    }
    return null;
  });
}
