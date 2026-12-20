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

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../models/audio_config.dart';
import '../view_models/dsp_controller_view_model.dart';
import 'effect_desc.dart';
import 'param_labels.dart';

/// ── Convolution Reverb ──
final convolveReverbEffect = EffectDesc(
  expandKey: 'convolveExpanded',
  icon: Icons.waves,
  title: (l10n) => l10n.convolve,
  description: (l10n) => l10n.convolveDesc,
  enabledId: ParamID.convolveEffectEnabled,
  params: [
    EffectParam(ParamID.convolveEffectMix, l10nMixRatio, 0, 1, 100,
        showDivider: false),
  ],
  subtitle: (vm, l10n) =>
      vm.get<String>(ParamID.convolveEffectIrPath).split('/').last,
  leading: (context, vm) {
    final l10n = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;
    final irPath = vm.get<String>(ParamID.convolveEffectIrPath);
    return [
      ['button', () async {
        try {
          final result = await FilePicker.pickFiles(
            type: FileType.any,
            withData: false,
            withReadStream: false,
          );
          if (result != null && result.files.single.path != null) {
            vm.update(ParamID.convolveEffectIrPath, result.files.single.path!);
          }
        } catch (e) {
          debugPrint('Error picking file: $e');
        }
      }, [
        ['icon', Icons.audio_file, colorScheme.primary],
        ['hgap', 12],
        ['expanded', ['text', irPath.isEmpty ? l10n.selectIRFile : irPath.split('/').last,
          TextStyle(fontSize: 14, color: irPath.isEmpty ? colorScheme.onSurfaceVariant.withValues(alpha: 0.5) : colorScheme.onSurface), true]],
        ['hgap', 8],
        ['icon', Icons.folder_open, colorScheme.onSurfaceVariant],
      ]],
      const SizedBox(height: 16),
    ];
  },
);
