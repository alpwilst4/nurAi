// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// Material 3 window-width classes plus extra-compact phone safety (< 360 dp).
/// All layout decisions derive strictly from current window dimensions rather than
/// hardcoded device models or orientation locks.
enum ScreenWidthClass {
  extraCompact,
  compact,
  medium,
  expanded,
}

/// Central responsive layout metrics computed from `MediaQuery.sizeOf`,
/// `MediaQuery.viewInsetsOf`, and `MediaQuery.textScalerOf`.
final class AppResponsive {
  const AppResponsive._({
    required this.size,
    required this.viewInsets,
    required this.textScale,
  });

  factory AppResponsive.of(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    return AppResponsive._(
      size: size,
      viewInsets: viewInsets,
      textScale: textScale,
    );
  }

  final Size size;
  final EdgeInsets viewInsets;
  final double textScale;

  ScreenWidthClass get widthClass {
    if (size.width < 360) return ScreenWidthClass.extraCompact;
    if (size.width < 600) return ScreenWidthClass.compact;
    if (size.width < 840) return ScreenWidthClass.medium;
    return ScreenWidthClass.expanded;
  }

  bool get isExtraCompact => widthClass == ScreenWidthClass.extraCompact;
  bool get isCompact => size.width < 600;
  bool get isMediumOrWider => size.width >= 600;
  bool get isExpanded => size.width >= 840;

  double get visibleHeight =>
      (size.height - viewInsets.bottom).clamp(0.0, size.height);

  bool get isKeyboardVisible => viewInsets.bottom > 0;

  /// True for landscape phones, split-screen windows, or tiny viewports with open keyboard.
  bool get isShortViewport => visibleHeight < 500;

  double get horizontalPadding => switch (widthClass) {
        ScreenWidthClass.extraCompact => 12,
        ScreenWidthClass.compact => 16,
        ScreenWidthClass.medium => 24,
        ScreenWidthClass.expanded => 28,
      };

  double get topPadding => isExtraCompact || isShortViewport ? 10 : 16;

  double get bottomPadding => isExtraCompact ? 20 : 28;

  EdgeInsets get pagePadding => EdgeInsets.fromLTRB(
        horizontalPadding,
        topPadding,
        horizontalPadding,
        bottomPadding,
      );

  double get cardPadding => switch (widthClass) {
        ScreenWidthClass.extraCompact => 12,
        ScreenWidthClass.compact => 16,
        ScreenWidthClass.medium => 20,
        ScreenWidthClass.expanded => 20,
      };

  double get sectionGap => isExtraCompact ? 12 : 16;

  double get navBarHeight {
    if (isShortViewport) return 58;
    if (isExtraCompact) return 64;
    return 68;
  }

  int gridColumnsFor(double availableWidth) {
    if (availableWidth >= 960) return 3;
    if (availableWidth >= 600) return 2;
    return 1;
  }

  double modalMaxHeight({double fraction = 0.86}) =>
      (size.height * fraction).clamp(240.0, size.height);

  /// Dismisses any active text-input focus and closes the soft keyboard safely.
  static void dismissKeyboard([FocusNode? focusNode]) {
    if (focusNode != null && focusNode.hasFocus) {
      focusNode.unfocus();
    }
    FocusManager.instance.primaryFocus?.unfocus();
  }
}

/// App-wide translucent tap wrapper so tapping any non-interactive background,
/// whitespace, card body, or header anywhere in the app closes the soft keyboard
/// without interfering with buttons or text fields.
class KeyboardDismissScope extends StatelessWidget {
  const KeyboardDismissScope({
    super.key,
    required this.child,
  });

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      excludeFromSemantics: true,
      onTap: AppResponsive.dismissKeyboard,
      child: child,
    );
  }
}
