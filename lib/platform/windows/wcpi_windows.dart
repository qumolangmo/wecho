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

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/audio_config.dart';
import '../../models/dsp_platform_bridge.dart';
import '../../view_models/dsp_controller_view_model.dart';
import '../wcpi.dart';
import 'dsp_controller_windows.dart';

/// Windows WCPI implementation.
///
/// Target transport is a named pipe server to the APO host process. The
/// bridge still speaks MethodChannel ('wecho_dsp') today; the invoke methods
/// below go through it and will be swapped once the pipe transport lands.
class WcpiWindows extends WCPI {
  final DspPlatformBridge _bridge = DspPlatformBridge();

  @override
  WcpiTransport get transport => WcpiTransport.pipeServer;

  // getProcessingLatency / getCurrentOutput / getAudioFormat: not implemented
  // on Windows yet — base-class defaults apply.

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
  Future<void> init(DSPControllerViewModel viewModel) async {
    // Push the full config snapshot to the APO so the native side starts in
    // sync with the persisted config. dspEnabled is excluded because it is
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

  // TODO(wcpi): recv — script compile errors currently reach the view model
  // through DspNativeCallbacks/installNativeEventDispatcher; expose them as
  // WCPI streams without installing a second handler on the same channel.
}
