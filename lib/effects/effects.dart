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
import 'bass_boost.dart';
import 'bass_resonator.dart';
import 'channel_balance.dart';
import 'clarity.dart';
import 'compressor.dart';
import 'convolve_reverb.dart';
import 'device_simulation.dart';
import 'diff_surrounding.dart';
import 'even_harmonic.dart';
import 'effect_desc.dart';
import 'fdn_reverb.dart';
import 'formant_enhancer.dart';
import 'global_gain.dart';
import 'iir_equalizer.dart';
import 'low_cut.dart';
import 'multi_band_limiter.dart';
import 'natural_bass.dart';
import 'natural_treble.dart';
import 'script_effect.dart';
import 'virtual_bass.dart';

export 'effect_desc.dart';

/// All effect cards in display order.
final List<EffectDesc> kEffectCards = [
  channelBalanceEffect,
  globalGainEffect,

  naturalBassEffect,
  naturalTrebleEffect,
  diffSurroundingEffect,
  clarityEffect,
  bassBoostEffect,

  compressorEffect,
  multiBandLimiterEffect,

  deviceSimulationEffect,
  iirEqualizerEffect,

  bassResonatorEffect,
  virtualBassEffect,
  lowCutEffect,

  fdnReverbEffect,
  convolveReverbEffect,

  evenHarmonicEffect,
  formantEnhancerEffect,

  scriptEffect,
];

/// Slider clamp ranges for every effect parameter, for the AI assistant
/// snapshot.
Map<ParamID, (double, double, String)> effectParamSpecs() {
  final specs = <ParamID, (double, double, String)>{};
  for (final effect in kEffectCards) {
    for (final p in effect.params) {
      specs[p.id] = (p.min, p.max, p.unit);
    }
  }
  return specs;
}
