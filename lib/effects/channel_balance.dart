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
import 'effect_desc.dart';
import 'param_labels.dart';

/// ── Channel Balance ──
final channelBalanceEffect = EffectDesc(
  expandKey: 'channelBalanceExpanded',
  icon: Icons.balance,
  title: _title,
  description: _desc,
  params: [
    EffectParam(ParamID.balanceEffectBalance, noLabel, -6, 6, -1, unit: 'dB'),
  ],
);

String _title(AppLocalizations l10n) => l10n.channelBalance;
String _desc(AppLocalizations l10n) => l10n.channelBalanceDesc;
