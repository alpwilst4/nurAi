// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// Shared bookmark toggle button with crisp outline (unsaved) vs solid dark fill
/// (saved; high-contrast light cream in Night mode).
class BookmarkToggleButton extends StatelessWidget {
  const BookmarkToggleButton({
    super.key,
    required this.isSaved,
    required this.onPressed,
    this.unsavedTooltip = 'Kaydet',
    this.savedTooltip = 'Kayıttan Kaldır',
    this.iconSize = 20,
    this.visualDensity,
    this.constraints,
    this.padding,
  });

  final bool isSaved;
  final VoidCallback? onPressed;
  final String unsavedTooltip;
  final String savedTooltip;
  final double iconSize;
  final VisualDensity? visualDensity;
  final BoxConstraints? constraints;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      selected: isSaved,
      child: IconButton(
        tooltip: isSaved ? savedTooltip : unsavedTooltip,
        visualDensity: visualDensity,
        constraints: constraints,
        padding: padding,
        onPressed: onPressed,
        icon: AnimatedSwitcher(
          duration: const Duration(milliseconds: 160),
          child: isSaved
              ? Icon(
                  Icons.bookmark_rounded,
                  key: const ValueKey<bool>(true),
                  size: iconSize,
                  color: theme.colorScheme.onSurface,
                )
              : Icon(
                  Icons.bookmark_border_rounded,
                  key: const ValueKey<bool>(false),
                  size: iconSize,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
        ),
      ),
    );
  }
}
