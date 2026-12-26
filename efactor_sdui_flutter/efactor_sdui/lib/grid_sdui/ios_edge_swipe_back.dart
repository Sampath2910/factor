import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Left-edge swipe that runs a page's back action on iPhone.
///
/// The in-app WebView page keeps `PopScope(canPop: false)` so Android back
/// can unwind web history first. On iOS that same setting turns off the
/// system edge-swipe, so a full-screen web page with no visible back control
/// cannot be left. This widget restores the gesture: a swipe that starts in
/// the leftmost [edgeWidth] points and travels [triggerDistance] to the right
/// (or is flung faster than [triggerVelocity]) calls [onBack] once.
///
/// Place it as a `Positioned.fill` child of a Stack. Only the edge strip takes
/// touches; everything else passes through to the content below.
class IosEdgeSwipeBack extends StatefulWidget {
  const IosEdgeSwipeBack({
    super.key,
    required this.onBack,
    this.edgeWidth = 16,
    this.triggerDistance = 64,
    this.triggerVelocity = 400,
  });

  final VoidCallback onBack;
  final double edgeWidth;
  final double triggerDistance;
  final double triggerVelocity;

  @override
  State<IosEdgeSwipeBack> createState() => _IosEdgeSwipeBackState();
}

class _IosEdgeSwipeBackState extends State<IosEdgeSwipeBack> {
  double _dx = 0;
  bool _dragging = false;

  void _reset() {
    if (!mounted) return;
    setState(() {
      _dx = 0;
      _dragging = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final progress = (_dx / widget.triggerDistance).clamp(0.0, 1.0);
    return Stack(
      children: <Widget>[
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: widget.edgeWidth,
          child: GestureDetector(
            key: const ValueKey<String>('ios-edge-swipe-back'),
            behavior: HitTestBehavior.opaque,
            onHorizontalDragStart: (_) => setState(() {
              _dx = 0;
              _dragging = true;
            }),
            onHorizontalDragUpdate: (details) => setState(() {
              _dx = math.max(0, _dx + details.delta.dx);
            }),
            onHorizontalDragEnd: (details) {
              final fling =
                  (details.primaryVelocity ?? 0) > widget.triggerVelocity;
              final fire = _dx >= widget.triggerDistance || (fling && _dx > 0);
              _reset();
              if (fire) widget.onBack();
            },
            onHorizontalDragCancel: _reset,
          ),
        ),
        if (_dragging && _dx > 0)
          Positioned(
            left: math.min(_dx, widget.triggerDistance) - 28,
            top: 0,
            bottom: 0,
            child: IgnorePointer(
              child: Center(
                child: Opacity(
                  opacity: progress,
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: const BoxDecoration(
                      color: Color(0xCC0F172A),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.arrow_back_ios_new_rounded,
                      size: 16,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
