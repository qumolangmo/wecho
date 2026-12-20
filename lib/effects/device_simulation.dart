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

import '../components/device_simulation_card.dart';
import '../l10n/app_localizations.dart';
import '../models/autoeq_index.dart';
import '../models/audio_config.dart';
import '../view_models/dsp_controller_view_model.dart';
import 'effect_desc.dart';

/// AutoEq spec ("autoeq@<byteOffset>:<rowCount>") -> device display name.
final Map<int, String> _autoEqNameByKey = {
  for (final e in kAutoEqIndex) (e.dataOffset << 20) | e.rowCount: e.name,
};

String deviceSimulationDisplayName(String config) {
  final spec = config.split('\n').last.trim();
  if (!spec.startsWith('autoeq@')) {
    // Legacy CSV path: .../output_csv/<type>/<name>.csv
    return spec.split('/').last.split('.').first;
  }
  final parts = spec.substring(7).split(':');
  final offset = int.tryParse(parts[0]);
  final rows = parts.length > 1 ? int.tryParse(parts[1]) : null;
  if (offset == null || rows == null) return '';
  return _autoEqNameByKey[(offset << 20) | rows] ?? '';
}

/// ── Device Simulation ──
final deviceSimulationEffect = EffectDesc(
  expandKey: 'deviceSimulationExpanded',
  icon: Icons.headphones,
  title: (l10n) => l10n.deviceSimulationEffect,
  description: (l10n) => l10n.deviceSimulationEffectDesc,
  enabledId: ParamID.deviceSimulationEffectEnabled,
  subtitle: (vm, l10n) =>
      deviceSimulationDisplayName(vm.get<String>(ParamID.deviceSimulationEffectConfig)),
  leading: (context, vm) => [
    Padding(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
      child: DeviceSimulationCard(viewModel: vm),
    ),
  ],
);
