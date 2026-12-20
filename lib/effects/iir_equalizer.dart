/// Copyright (C) 2026 qumolangmo
///
/// This file is part of Wecho.
///
/// Wecho is free software: you can redistribute it and/or modify
/// it under the terms of the GNU General Public License as published by
/// the Free Software Foundation, either version 3 of the License, or
/// (at your option) any later version.
///
/// Wecho is distributed in the hope that it will be useful,
/// but WITHOUT ANY WARRANTY; without even the implied warranty of
/// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
/// GNU General Public License for more details.
///
/// You should have received a copy of the GNU General Public License
/// along with Wecho.  If not, see <https://www.gnu.org/licenses/>.

import 'package:flutter/material.dart';

import '../components/graphic_eq_panel.dart';
import '../l10n/app_localizations.dart';
import '../models/audio_config.dart';
import '../view_models/dsp_controller_view_model.dart';
import 'effect_desc.dart';

/// ── IIR Equalizer ──
final iirEqualizerEffect = EffectDesc(
  expandKey: 'equalizerExpanded',
  icon: Icons.graphic_eq,
  title: (l10n) => l10n.equalizer,
  description: (l10n) => l10n.equalizerDesc,
  enabledId: ParamID.iirEqualizerEffectEnabled,
  subtitle: (vm, l10n) =>
      vm.get<String>(ParamID.iirEqualizerEffectConfig).split('\n').first,
  leading: (context, vm) => [
    GraphicEqPanel(
      config: vm.get<String>(ParamID.iirEqualizerEffectConfig),
      onConfigChanged: (v) => vm.update<String>(ParamID.iirEqualizerEffectConfig, v),
      enabled: vm.get<bool>(ParamID.iirEqualizerEffectEnabled),
    ),
    const SizedBox(height: 16),
  ],
);
