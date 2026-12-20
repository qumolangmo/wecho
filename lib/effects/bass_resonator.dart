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

/// ── Bass Resonator ──
final bassResonatorEffect = EffectDesc(
  expandKey: 'bassResonatorExpanded',
  icon: Icons.surround_sound_outlined,
  title: (l10n) => l10n.bassResonator,
  description: (l10n) => l10n.bassResonatorDesc,
  enabledId: ParamID.bassResonatorEffectEnabled,
  params: [
    EffectParam(ParamID.bassResonatorEffectHighGain, (l10n) => l10n.highGain, -6, 6, 120,
        unit: 'dB'),
    EffectParam(ParamID.bassResonatorEffectGain, (l10n) => l10n.centerGain, 0, 1, 100),
    EffectParam(ParamID.bassResonatorEffectCenterFreq, (l10n) => l10n.centerFreq, 20, 200,
        180, unit: 'Hz'),
    EffectParam(ParamID.bassResonatorEffectQ, (l10n) => l10n.q, 0.8, 3.0, 220,
        showDivider: false),
  ],
  subtitle: (vm, l10n) =>
      '${vm.get<double>(ParamID.bassResonatorEffectCenterFreq)}Hz',
);
