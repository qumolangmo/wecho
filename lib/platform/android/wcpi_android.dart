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

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../view_models/dsp_controller_view_model.dart';
import '../wcpi.dart';
import 'dsp_controller_android.dart';

/// Android WCPI implementation over the MethodChannel transport
/// (channel 'audio_capture', see [DspPlatformBridge]).
class WcpiAndroid extends WCPI {
  final DspPlatformBridge _bridge = DspPlatformBridge();

  @override
  WcpiTransport get transport => WcpiTransport.methodChannel;

  @override
  void installEventDispatcher(DspNativeCallbacks callbacks) {
    // Wrap the caller's callbacks so the WCPI recv streams stay populated
    // regardless of who installed the dispatcher.
    installNativeEventDispatcher(
      _bridge,
      DspNativeCallbacks(
        onCaptureStatusChanged: callbacks.onCaptureStatusChanged,
        onAudioOutputChanged: callbacks.onAudioOutputChanged,
        onOutputModeChanged: callbacks.onOutputModeChanged,
        onScriptCompileError: (error) {
          _scriptCompileErrors.add(error);
          callbacks.onScriptCompileError?.call(error);
        },
      ),
    );
  }

  final StreamController<String> _scriptCompileErrors =
      StreamController<String>.broadcast();

  @override
  Stream<String> get onScriptCompileError => _scriptCompileErrors.stream;

  @override
  Future<double?> getProcessingLatency() async {
    try {
      return await _bridge.invokeMethod<double>('getProcessingLatency');
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<String?> getCurrentOutput() async {
    // The native method name keeps its historical 'getAutoOutput' spelling.
    try {
      return await _bridge.invokeMethod<String>('getAutoOutput');
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<List<double>?> getDeviceSimulationFreqResponse() async {
    try {
      final result = await _bridge
          .invokeMethod<dynamic>('getDeviceSimulationFreqResponse');
      if (result == null) return null;
      return (result as List).cast<num>().map((e) => e.toDouble()).toList();
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<bool> setEffectParam(int paramId, Object? value,
      {bool initialize = false}) async {
    try {
      await _bridge.invokeMethod('setEffectParam',
          {'paramId': paramId, 'value': value, 'initialize': initialize});
      return true;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> setMasterEnabled(bool enabled) async {
    try {
      await _bridge.invokeMethod('setMasterEnabled', enabled);
      return true;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> reloadConfig(String deviceKey) async {
    try {
      await _bridge.invokeMethod('reloadConfig', {'device': deviceKey});
      return true;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> setAutoOutputSwitch(bool enabled) async {
    try {
      await _bridge.invokeMethod('setAutoOutputSwitch', enabled);
      return true;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<String?> probeLoopback() async {
    try {
      return await _bridge.invokeMethod<String>('probeLoopback');
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<String?> getCaptureMode() async {
    try {
      return await _bridge.invokeMethod<String>('getCaptureMode');
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<String?> readAssetFile(String relPath) async {
    try {
      return await _bridge
          .invokeMethod<String>('readAssetFile', {'relPath': relPath});
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<String?> getAppVersion() async {
    try {
      return await _bridge.invokeMethod<String>('getAppVersion');
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<List<List<dynamic>>?> getLogs(List<String> tags, int maxCount) async {
    try {
      final result = await _bridge.invokeMethod<List>(
          'getLogs', {'tags': tags, 'maxCount': maxCount});
      if (result == null) return null;
      return result.map((e) => (e as List).toList()).toList();
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<void> init(DSPControllerViewModel viewModel) async {
    // Shizuku permission + capture status sync + the 1 Hz latency poll that
    // feeds the header readout (timer owned by the view model).
    try {
      await viewModel.androidFeature.requestShizukuPermission();
    } on PlatformException {
      // Leave permission state as-is; the user can retry from settings.
    }
    try {
      final capturing =
          await _bridge.invokeMethod<bool>('getCaptureStatus') ?? false;
      viewModel.isCapturing = capturing;
    } on PlatformException {
      // Leave the current status untouched.
    }
    viewModel.startLatencyPolling();
    await viewModel.refreshCaptureMode();
  }

  @override
  Widget buildControllerWidget(DSPControllerViewModel viewModel) =>
      DSPController(viewModel: viewModel);
}
