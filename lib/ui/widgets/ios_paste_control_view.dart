import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Conditional-unmount wrapper around native iOS `UIPasteControl` PlatformView.
/// Unmounts completely (`SizedBox.shrink()`) when `!isActive` or when the enclosing
/// route is no longer current, preventing click-through and satisfying iOS anti-clickjacking.
class IosPasteControlView extends StatelessWidget {
  const IosPasteControlView({
    super.key,
    required this.isActive,
    this.height = 48.0,
  });

  final bool isActive;
  final double height;

  @override
  Widget build(BuildContext context) {
    final bool routeIsCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    if (!isActive || !routeIsCurrent) {
      return const SizedBox.shrink();
    }
    return SizedBox(
      key: const Key('ios_paste_control_view'),
      height: height,
      child: const UiKitView(
        viewType: 'io.piiredactor.mobile/paste_control',
        creationParamsCodec: StandardMessageCodec(),
      ),
    );
  }
}
