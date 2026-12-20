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

/// ── Even Harmonic / Nice ──
final evenHarmonicEffect = EffectDesc(
  expandKey: 'evenHarmonicExpanded',
  icon: Icons.hearing,
  title: (l10n) => l10n.nice,
  description: (l10n) => l10n.niceDesc,
  enabledId: ParamID.evenHarmonicEffectEnabled,
  params: [
    EffectParam(ParamID.evenHarmonicEffectBase, (l10n) => l10n.niceBase, 0, 1, 100),
    EffectParam(ParamID.evenHarmonicEffectWarm, (l10n) => l10n.niceWarm, 0, 1, 100),
    EffectParam(ParamID.evenHarmonicEffectSugar, (l10n) => l10n.niceSugar, 0, 1, 100,
        showDivider: false),
  ],
  subtitle: (vm, l10n) =>
      vm.get<double>(ParamID.evenHarmonicEffectBase).toStringAsFixed(2),
);
