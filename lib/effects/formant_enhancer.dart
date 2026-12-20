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

import '../models/audio_config.dart';
import 'effect_desc.dart';

/// ── Formant Enhancer ──
final formantEnhancerEffect = EffectDesc(
  expandKey: 'formantExpanded',
  icon: Icons.record_voice_over,
  title: (l10n) => l10n.formant,
  description: (l10n) => l10n.formantDesc,
  enabledId: ParamID.formantEffectEnabled,
  params: [
    EffectParam(ParamID.formantEffectGain, (l10n) => l10n.gain, 0, 12, 120, unit: 'dB'),
    EffectParam(ParamID.formantEffectQ, (l10n) => l10n.formantPeakWidth, 0.5, 5, 45,
        showDivider: false),
    EffectParam(ParamID.formantEffectHarmonics, (l10n) => l10n.harmonics, 1, 6, 5,
        isInt: true, showDivider: false),
  ],
  subtitle: (vm, l10n) =>
      '${vm.get<double>(ParamID.formantEffectGain).toStringAsFixed(1)}dB',
);
