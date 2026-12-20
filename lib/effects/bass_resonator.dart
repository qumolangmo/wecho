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

/// ── Bass Resonator ──
final bassResonatorEffect = EffectDesc(
  expandKey: 'bassResonatorExpanded',
  icon: Icons.surround_sound_outlined,
  title: (l10n) => l10n.bassResonator,
  description: (l10n) => l10n.bassResonatorDesc,
  enabledId: ParamID.bassResonatorEffectEnabled,
  params: [
    EffectParam(ParamID.bassResonatorEffectHighGain, l10nHighGain, -6, 6, 120,
        unit: 'dB'),
    EffectParam(ParamID.bassResonatorEffectGain, l10nCenterGain, 0, 1, 100),
    EffectParam(ParamID.bassResonatorEffectCenterFreq, l10nCenterFreq, 20, 200,
        180, unit: 'Hz'),
    EffectParam(ParamID.bassResonatorEffectQ, l10nQ, 0.8, 3.0, 220,
        showDivider: false),
  ],
  subtitle: (vm, l10n) =>
      '${vm.get<double>(ParamID.bassResonatorEffectCenterFreq)}Hz',
);
