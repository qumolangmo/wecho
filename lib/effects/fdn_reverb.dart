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

import '../l10n/app_localizations.dart';
import '../models/audio_config.dart';
import '../view_models/dsp_controller_view_model.dart';
import 'effect_desc.dart';
import 'param_labels.dart';

/// ── FDN Reverb ──
final fdnReverbEffect = EffectDesc(
  expandKey: 'reverbExpanded',
  icon: Icons.spatial_audio,
  title: (l10n) => l10n.reverb,
  description: (l10n) => l10n.reverbDesc,
  enabledId: ParamID.reverbEffectEnabled,
  params: [
    EffectParam(ParamID.reverbEffectMix, l10nReverbMix, 0, 1, 100),
    EffectParam(ParamID.reverbEffectRoomSize, l10nReverbRoomSize, 0, 1, 100),
    EffectParam(ParamID.reverbEffectDamping, l10nReverbDamping, 0, 1, 100),
    EffectParam(ParamID.reverbEffectStereoWidth, l10nReverbStereoWidth, 0.1, 2, 190),
    EffectParam(ParamID.reverbEffectModDepth, l10nReverbModDepth, 0, 1, 100),
    EffectParam(ParamID.reverbEffectModFreq, l10nReverbModFreq, 0.1, 5, 49),
    EffectParam(ParamID.reverbEffectPreDelay, l10nReverbPreDelay, 0, 60, 60,
        unit: 'ms', isInt: true, showDivider: false),
  ],
  subtitle: (vm, l10n) => vm.get<double>(ParamID.reverbEffectMix).toStringAsFixed(2),
  leading: (context, vm) {
    final l10n = AppLocalizations.of(context)!;
    return [
      ['selector', [
        [0, l10n.reverbMatrixHadamard],
        [1, l10n.reverbMatrixHouseholder],
        [2, l10n.reverbMatrixCirculant],
        [3, l10n.reverbMatrixSparse],
      ], vm.get<int>(ParamID.reverbEffectMatrixType),
        (v) => vm.update(ParamID.reverbEffectMatrixType, v), null,
        l10n.reverbMatrixType],
      const SizedBox(height: 16),
    ];
  },
);
