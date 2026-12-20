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

/// ── Bass Boost ──
final bassBoostEffect = EffectDesc(
  expandKey: 'bassBoostExpanded',
  icon: Icons.equalizer,
  title: (l10n) => l10n.lowFrequencyGain,
  description: (l10n) => l10n.lowFrequencyGainDesc,
  enabledId: ParamID.bassEffectEnabled,
  params: [
    EffectParam(ParamID.bassEffectGain, l10nGain, 0, 20, 20, isInt: true),
    EffectParam(ParamID.bassEffectDeep, l10nDeep, 0, 5, 50, isInt: true),
    EffectParam(ParamID.bassEffectPunch, l10nPunch, 0.1, 1.5, 140,
        showDivider: false),
  ],
  subtitle: (vm, l10n) => '${vm.get<int>(ParamID.bassEffectGain)}',
);
