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
import 'package:wecho/l10n/app_localizations.dart';
import '../view_models/dsp_controller_view_model.dart';
import '../styles/neumorphic_styles.dart';

/// Home effect layout editor: long-press drag to reorder the effect cards of
/// the main page, eye icon to show/hide each card. Every change persists
/// immediately through the view model.
class EffectLayoutPage extends StatefulWidget {
  final DSPControllerViewModel viewModel;
  const EffectLayoutPage({super.key, required this.viewModel});

  @override
  State<EffectLayoutPage> createState() => _EffectLayoutPageState();
}

class _EffectLayoutPageState extends State<EffectLayoutPage> {
  DSPControllerViewModel get vm => widget.viewModel;

  @override
  void initState() {
    super.initState();
    /* Multi-cast listener: rebuilds this page whenever the view model's
     * effect layout changes (reorder, hide, reset).
     */
    vm.addStateListener(_onViewModelStateChanged);
  }

  void _onViewModelStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    vm.removeStateListener(_onViewModelStateChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    _rebuildRows(colorScheme, l10n);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: GestureDetector(
          onTap: () => Navigator.of(context).pop(),
          child: Icon(Icons.arrow_back, color: colorScheme.primary),
        ),
        title: Text(
          l10n.homeEffectLayout,
          style: TextStyle(
            color: colorScheme.onSurface,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  l10n.homeEffectLayoutHint,
                  style: TextStyle(
                    fontSize: 12,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            Expanded(child: _buildListCard(colorScheme)),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
              child: _buildResetButton(colorScheme, l10n),
            ),
          ],
        ),
      ),
    );
  }

  /* Row widgets rebuilt only on page state changes (order, visibility,
   * theme). The reorderable list re-invokes itemBuilder on every drag frame;
   * returning the identical cached instances lets Flutter skip rebuilding
   * and re-laying out the static rows, so per frame only the framework-owned
   * shift transforms of the displaced items animate.
   */
  final List<Widget> _rowCache = <Widget>[];

  void _rebuildRows(ColorScheme colorScheme, AppLocalizations l10n) {
    final dimmed = colorScheme.onSurfaceVariant;
    _rowCache.clear();
    for (final spec in vm.orderedEffectCards) {
      final key = spec.expandKey!;
      final hidden = vm.isEffectHidden(key);
      _rowCache.add(
        RepaintBoundary(
          key: ValueKey(key),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Row(
              children: [
                const SizedBox(width: 12),
                Icon(
                  spec.icon,
                  size: 22,
                  color: hidden ? dimmed : colorScheme.primary,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    spec.title(l10n),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: hidden ? dimmed : colorScheme.onSurface,
                    ),
                  ),
                ),
                IconButton(
                  icon: Icon(
                    hidden ? Icons.visibility_off : Icons.visibility,
                    size: 20,
                  ),
                  color: hidden ? dimmed : colorScheme.primary,
                  onPressed: () => vm.setEffectHidden(key, !hidden),
                ),
                const SizedBox(width: 8),
              ],
            ),
          ),
        ),
      );
    }
  }

  Widget _buildListCard(ColorScheme colorScheme) {
    final baseColor = colorScheme.surface;

    return Container(
      margin: const EdgeInsets.fromLTRB(20, 8, 20, 8),
      decoration: BoxDecoration(
        color: baseColor,
        borderRadius: BorderRadius.circular(NeumorphicStyles.radiusXLarge),
        boxShadow: NeumorphicStyles.mainCardShadow(baseColor),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(NeumorphicStyles.radiusXLarge),
        child: ReorderableListView.builder(
          padding: const EdgeInsets.symmetric(vertical: 8),
          itemCount: _rowCache.length,
          onReorder: (oldIndex, newIndex) =>
              vm.reorderEffectCards(oldIndex, newIndex),
          /* RepaintBoundary isolates the floating proxy so its shadow is
           * rasterized once; moving it only recomposites a layer instead of
           * re-rasterizing the page (with its blurred card shadows) every
           * drag frame.
           */
          proxyDecorator: (child, index, animation) => RepaintBoundary(
            child: Material(
              elevation: 6,
              color: colorScheme.surface,
              borderRadius:
                  BorderRadius.circular(NeumorphicStyles.radiusMedium),
              child: child,
            ),
          ),
          itemBuilder: (context, index) => _rowCache[index],
        ),
      ),
    );
  }

  Widget _buildResetButton(ColorScheme colorScheme, AppLocalizations l10n) {
    return GestureDetector(
      onTap: () => vm.resetEffectLayout(),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: colorScheme.primary,
          borderRadius: BorderRadius.circular(NeumorphicStyles.radiusMedium),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.restore, size: 18, color: colorScheme.onPrimary),
            const SizedBox(width: 8),
            Text(
              l10n.homeEffectLayoutReset,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: colorScheme.onPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
