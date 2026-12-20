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

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show clampDouble;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../components/components.dart';
import '../l10n/app_localizations.dart';
import '../models/audio_config.dart';
import '../views/script_editor_page.dart';
import '../view_models/dsp_controller_view_model.dart';
import 'effect_desc.dart';

Future<void> _importScriptFile(BuildContext context, DSPControllerViewModel vm) async {
  final result = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: ['c', 'h', 'txt'],
  );
  if (result != null && result.files.single.path != null) {
    final file = File(result.files.single.path!);
    final bytes = await file.readAsBytes();
    // Strip UTF-8 BOM if present
    var start = 0;
    if (bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
      start = 3;
    }
    final data = bytes.sublist(start);
    // Try UTF-8 first, fall back to ASCII (latin-1)
    String code;
    try {
      code = utf8.decode(data);
    } catch (_) {
      code = latin1.decode(data);
    }
    if (code.isNotEmpty) {
      final desc = await vm.importScript(code);
      if (!context.mounted) return;
      final l10n = AppLocalizations.of(context)!;
      if (desc.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.importFailedNoDesc)),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.importedScript(desc))),
        );
      }
    }
  }
}

Future<void> _exportScriptFile(BuildContext context, DSPControllerViewModel vm) async {
  final l10n = AppLocalizations.of(context)!;
  final code = vm.exportScriptCode();
  if (code == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l10n.noActiveScriptToExport)),
    );
    return;
  }
  final desc = vm.activeScriptDesc;
  final fileName = '${desc.replaceAll(RegExp(r'[^\w\-. ]'), '_')}.c';
  final path = await FilePicker.saveFile(
    dialogTitle: l10n.exportScript,
    fileName: fileName,
    type: FileType.custom,
    allowedExtensions: ['c'],
    bytes: Uint8List.fromList(utf8.encode(code)),
  );
  if (path != null) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l10n.exportedTo(path.split('/').last))),
    );
  }
}

/// ── Script Effect ──
final scriptEffect = EffectDesc(
  expandKey: 'scriptExpanded',
  icon: Icons.code,
  title: (l10n) => l10n.scriptEffect,
  description: (l10n) => l10n.scriptEffectDesc,
  enabledId: ParamID.scriptEffectEnabled,
  subtitle: (vm, l10n) =>
      parseScriptDesc(vm.get<String>(ParamID.scriptEffectCode)),
  leading: (context, vm) {
    final l10n = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;
    final enabled = vm.get<bool>(ParamID.scriptEffectEnabled);
    final onColor = enabled ? colorScheme.primary : colorScheme.onSurfaceVariant;
    final library = vm.getScriptLibrary();
    return [
      ['selector', [
        for (final desc in library.keys) [desc, desc, true],
      ], vm.activeScriptDesc.isNotEmpty && library.containsKey(vm.activeScriptDesc) ? vm.activeScriptDesc : null,
        (desc) => vm.switchScript(desc), (desc) => vm.deleteScript(desc), l10n.selectScript],
      ['gap', 12],
      ['button', () {
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (context) => ScriptEditorPage(
              initialCode: vm.get<String>(ParamID.scriptEffectCode),
              onSave: (code) => vm.saveScript(code),
              compileErrorStream: vm.compileErrorStream,
            ),
          ),
        );
      }, [
        ['icon', Icons.code, onColor],
        ['hgap', 8],
        ['expanded', ['text', l10n.editScript, TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: enabled ? colorScheme.onSurface : colorScheme.onSurfaceVariant)]],
        ['icon', Icons.edit, onColor],
      ]],
      ['gap', 12],
      ['row', [
        ['expanded', ['button', () => _importScriptFile(context, vm), [
          const Spacer(),
          ['icon', Icons.file_download, onColor, 18],
          ['hgap', 6],
          ['text', l10n.importScript, TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: colorScheme.onSurface)],
          const Spacer(),
        ], const EdgeInsets.symmetric(vertical: 10, horizontal: 12)]],
        ['hgap', 12],
        ['expanded', ['button', () => _exportScriptFile(context, vm), [
          const Spacer(),
          ['icon', Icons.file_upload, onColor, 18],
          ['hgap', 6],
          ['text', l10n.exportScript, TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: colorScheme.onSurface)],
          const Spacer(),
        ], const EdgeInsets.symmetric(vertical: 10, horizontal: 12)]],
      ]],
      ['gap', 12],
      // Dynamic parameter sliders
      ...vm.get<List<ScriptParam>>(ParamID.scriptEffectParams).asMap().entries.map((entry) {
        final i = entry.key;
        final param = entry.value;
        final params = vm.get<List<ScriptParam>>(ParamID.scriptEffectParams);
        final isLast = i == params.length - 1;
        return NeumorphicSlider(
          label: param.name,
          value: clampDouble(param.value, param.min, param.max),
          min: param.min,
          max: param.max,
          unit: '',
          divisions: ((param.max - param.min) / param.step).round(),
          decimalPlaces: param.step < 0.01 ? 3 : (param.step < 0.1 ? 2 : 1),
          enabled: enabled,
          showDivider: !isLast,
          onChanged: (v) {
            final params = List<ScriptParam>.from(
              vm.get<List<ScriptParam>>(ParamID.scriptEffectParams),
            );
            params[i] = ScriptParam(param.name, v, min: param.min, max: param.max, step: param.step);
            vm.update(ParamID.scriptEffectParams, params);
          },
        );
      }),
    ];
  },
);
