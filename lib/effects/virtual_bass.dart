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

/// ── Virtual Bass ──
final virtualBassEffect = EffectDesc(
  expandKey: 'virtualBassExpanded',
  icon: Icons.surround_sound,
  title: (l10n) => l10n.virtualBass,
  description: (l10n) => l10n.virtualBassDesc,
  enabledId: ParamID.virtualbassEffectEnabled,
  params: [
    EffectParam(ParamID.virtualbassEffectEnvelopeRate,
        l10nVirtualBassEnvelopeRate, 5, 150, 145, unit: 'Hz', isInt: true),
    EffectParam(ParamID.virtualbassEffectMidGain, l10nVirtualBassMidGain,
        0, 1, 100),
    EffectParam(ParamID.virtualbassEffectHighGain, l10nVirtualBassHighGain,
        0, 1, 100),
    EffectParam(ParamID.virtualbassEffectHarmonicGain,
        l10nVirtualBassHarmonicGain, 0, 2, 200, showDivider: false),
  ],
  subtitle: (vm, l10n) =>
      '${vm.get<int>(ParamID.virtualbassEffectEnvelopeRate)} Hz',
);
