/*
 * Copyright (C) 2026 qumolangmo
 *
 * This file is part of Wecho.
 *
 * Wecho is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * Wecho is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with Wecho.  If not, see <https://www.gnu.org/licenses/>.
 */

import 'package:flutter/material.dart';

import '../models/audio_config.dart';
import 'effect_desc.dart';

/// ── Natural Bass ──
final naturalBassEffect = EffectDesc(
  expandKey: 'naturalBassExpanded',
  icon: Icons.speaker,
  title: (l10n) => l10n.naturalBass,
  description: (l10n) => l10n.naturalBassDesc,
  enabledId: ParamID.naturalBassEffectEnabled,
  params: [
    EffectParam(ParamID.naturalBassEffectGain, (l10n) => l10n.gain, 0, 12, -1,
        unit: 'dB', showDivider: false),
  ],
  subtitle: (vm, l10n) =>
      vm.get<double>(ParamID.naturalBassEffectGain).toStringAsFixed(1),
);
