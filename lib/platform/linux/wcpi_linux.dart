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

import '../../models/audio_config.dart';
import '../../view_models/dsp_controller_view_model.dart';
import '../wcpi.dart';
import '../windows/dsp_controller_windows.dart';

/// Linux WCPI implementation.
///
/// Mirrors [WcpiWindows]: the invoke methods go through the 'wecho_dsp'
/// MethodChannel; the Linux runner bridges them over a Unix domain socket to
/// the DSP host daemon ($XDG_RUNTIME_DIR/wecho_dsp.sock). The desktop UI is
/// reused from Windows (master-detail DspControllerWindows).
class WcpiLinux extends WCPI {
  final DspPlatformBridge _bridge = DspPlatformBridge();

  @override
  WcpiTransport get transport => WcpiTransport.unixSocket;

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

  /// TCC script compile errors pushed by the DSP host over the transport.
  @override
  Stream<String> get onScriptCompileError => _scriptCompileErrors.stream;

  // getProcessingLatency / getCurrentOutput / getAudioFormat: not implemented
  // on Linux yet — base-class defaults apply.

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
  Future<List<WcpiOutputDevice>?> listOutputDevices() async {
    try {
      final result =
          await _bridge.invokeMethod<List>('listOutputDevices');
      if (result == null) return null;
      return result
          .map((e) => WcpiOutputDevice(
                name: (e as Map)['name'] as String,
                description: e['description'] as String,
                isDefault: e['isDefault'] as bool,
              ))
          .toList();
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<bool> setOutputDevice(String name) async {
    try {
      return await _bridge.invokeMethod<bool>(
              'setOutputDevice', {'name': name}) ??
          false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<String?> getOutputDevice() async {
    try {
      return await _bridge.invokeMethod<String>('getOutputDevice');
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

  // setAutoOutputSwitch / probeLoopback / getCaptureMode: Android-only
  // concepts, base-class defaults apply.

  @override
  Future<void> init(DSPControllerViewModel viewModel) async {
    // Push the full config snapshot to the DSP host so the native side starts
    // in sync with the persisted config. dspEnabled is excluded because it is
    // sent as part of setMasterEnabled below. Uses the view model's
    // setEffectParam so ScriptParam lists get serialized the same way as
    // regular updates.
    for (final id in ParamID.values.reversed) {
      if (id == ParamID.dspEnabled) continue;
      final value = viewModel.get<dynamic>(id);
      if (value == null) continue;
      await viewModel.setEffectParam(id.index, value, initialize: true);
    }
    await viewModel.setMasterEnabled(viewModel.masterEnabled);
  }

  @override
  Widget buildControllerWidget(DSPControllerViewModel viewModel) =>
      DspControllerWindows(viewModel: viewModel);
}
