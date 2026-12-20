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

/// Localized string resolved from the app localizations.
typedef L10nFn = String Function(AppLocalizations l10n);

/// One slider row inside an effect card.
class EffectParam {
  final ParamID id;
  final L10nFn label;
  final double min;
  final double max;
  final int divisions;
  final String unit;
  final bool isInt;
  final bool showDivider;

  const EffectParam(
    this.id,
    this.label,
    this.min,
    this.max,
    this.divisions, {
    this.unit = '',
    this.isInt = false,
    this.showDivider = true,
  });
}

/// Declarative description of one audio effect card.
///
/// [leading] optionally returns untyped widget-schema nodes (see
/// [EffectCardRenderer.buildSchemaWidget] in views/effect_card_schema.dart)
/// or plain widgets, rendered above the parameter sliders.
class EffectDesc {
  final String? expandKey;
  final IconData icon;
  final L10nFn title;
  final L10nFn description;

  /// null: the card renders as a single [ControlCard] slider without switch.
  final ParamID? enabledId;
  final List<EffectParam> params;

  /// One-line summary shown under the title (optional).
  final String Function(DSPControllerViewModel vm, AppLocalizations l10n)?
      subtitle;

  /// Extra widgets above the sliders (optional).
  final List<dynamic> Function(BuildContext context, DSPControllerViewModel vm)?
      leading;

  const EffectDesc({
    this.expandKey,
    required this.icon,
    required this.title,
    required this.description,
    this.enabledId,
    this.params = const [],
    this.subtitle,
    this.leading,
  });

  bool isEnabled(DSPControllerViewModel vm) {
    final id = enabledId;
    return id == null || vm.get<bool>(id);
  }
}
