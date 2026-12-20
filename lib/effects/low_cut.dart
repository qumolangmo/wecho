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

/// ── Low Cut ──
final lowCutEffect = EffectDesc(
  expandKey: 'lowcatExpanded',
  icon: Icons.filter_list,
  title: (l10n) => l10n.lowcat,
  description: (l10n) => l10n.lowcatDesc,
  enabledId: ParamID.lowcatEffectEnabled,
  params: [
    EffectParam(ParamID.lowcatEffectCutoffFrequency, l10nCutoffFrequency,
        20, 300, 280, unit: 'Hz', isInt: true, showDivider: false),
  ],
  subtitle: (vm, l10n) =>
      '${vm.get<int>(ParamID.lowcatEffectCutoffFrequency)} Hz',
);
