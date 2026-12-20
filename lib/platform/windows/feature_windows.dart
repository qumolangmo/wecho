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

import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import 'apo_installer.dart';

/// Windows-only features beyond the generic WCPI capability set: the APO
/// installer/maintenance facade, the APO host pipe connection indicator and
/// the custom title-bar window controls. Channel: 'wecho_dsp' / 'apo_installer'.
class FeatureWindows {
  static const MethodChannel _dspChannel = MethodChannel('wecho_dsp');

  final ApoInstaller _apoInstaller = ApoInstaller();

  /// APO installer/maintenance entry (install/uninstall/update, device
  /// binding, audio service restart).
  ApoInstaller get apoInstaller => _apoInstaller;

  /// App version reported by the APO installer channel.
  Future<String> getAppVersion() => _apoInstaller.getAppVersion();

  /// APO installation status (for the title-bar version-mismatch badge).
  Future<ApoStatus> getApoStatus() => _apoInstaller.getStatus();

  /// Whether the DSP host process is connected through the pipe. The header
  /// polls this every 2 seconds for the green connection dot.
  Future<bool> isPipeConnected() async {
    try {
      return await _dspChannel.invokeMethod<bool>('getPipeConnected') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Custom title-bar window controls (window_manager).
  Future<bool> isWindowMaximized() => windowManager.isMaximized();

  Future<void> toggleMaximize() async {
    if (await windowManager.isMaximized()) {
      await windowManager.unmaximize();
    } else {
      await windowManager.maximize();
    }
  }
}
