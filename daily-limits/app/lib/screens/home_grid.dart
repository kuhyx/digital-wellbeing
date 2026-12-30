/// The home tiles: two by two, filling a phone, small in a wide window.
library;

import 'package:design_system/design_system.dart';
import 'package:material_ui/material_ui.dart';

/// The tiles, with pull to refresh. Never scrolls vertically.
class HomeGrid extends StatelessWidget {
  /// Creates the grid.
  const new({
    required this.itemCount,
    required this.itemBuilder,
    required this.onRefresh,
    super.key,
  });

  /// Number of tiles.
  final int itemCount;

  /// Builds tile `index`.
  final IndexedWidgetBuilder itemBuilder;

  /// Runs when the grid is pulled down.
  final RefreshCallback onRefresh;

  /// Two by two tiles of [FitGrid.maxCell]. Without this limit a tile covers
  /// half of a 4K window, the other two hide on a second page, and a browser
  /// without WebGL (LibreWolf) takes up to 0.4 s to draw one again under the
  /// mouse.
  static const _wide = Size(
    2 * FitGrid.maxCell + AppSpacing.sm + 2 * AppSpacing.md,
    2 * FitGrid.maxCell + AppSpacing.sm,
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => RefreshIndicator(
      onRefresh: onRefresh,
      // Zero scroll extent: the pull gesture survives, nothing scrolls.
      // No overscroll indicator: Android's stretch would move the tiles.
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(overscroll: false),
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: SizedBox(
            height: box.maxHeight,
            child: Center(
              child: ConstrainedBox(
                constraints: box.maxWidth > _wide.width
                    ? BoxConstraints.loose(_wide)
                    : const BoxConstraints(),
                child: FitGrid(
                  columns: 2,
                  itemCount: itemCount,
                  itemBuilder: itemBuilder,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
