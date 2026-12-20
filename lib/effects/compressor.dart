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

/// ── Compressor ──
final compressorEffect = EffectDesc(
  expandKey: 'compressorExpanded',
  icon: Icons.compress,
  title: (l10n) => l10n.compressor,
  description: (l10n) => l10n.compressorDesc,
  enabledId: ParamID.compressorEffectEnabled,
  params: [
    EffectParam(ParamID.compressorEffectThreshold, (l10n) => l10n.compressorThreshold, -30, 0, 30,
        unit: 'dB', isInt: true),
    EffectParam(ParamID.compressorEffectAttack, (l10n) => l10n.compressorAttack, 1, 100, 99,
        unit: 'ms', isInt: true),
    EffectParam(ParamID.compressorEffectRelease, (l10n) => l10n.compressorRelease, 1, 1000, 999,
        unit: 'ms', isInt: true),
    EffectParam(ParamID.compressorEffectRatio, (l10n) => l10n.compressorRatio, 1, 10, 100,
        isInt: true),
    EffectParam(ParamID.compressorEffectMakeupGain, (l10n) => l10n.compressorMakeupGain, 0, 15, 15,
        unit: 'dB', isInt: true, showDivider: false),
  ],
  subtitle: (DSPControllerViewModel vm, AppLocalizations l10n) =>
      '${vm.get<int>(ParamID.compressorEffectThreshold).toDouble().toStringAsFixed(2)}dB',
);
