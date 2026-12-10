import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

class TouchStick extends StatefulWidget {
  const TouchStick({
    super.key,
    required this.label,
    required this.enabled,
    required this.onUpdate,
    required this.onStart,
    required this.onCancel,
  });

  final String label;
  final bool enabled;
  final ValueChanged<Offset> onUpdate;
  final VoidCallback onStart, onCancel;

  @override
  State<TouchStick> createState() => _TouchStickState();
}

class _TouchStickState extends State<TouchStick> {
  int? pointer;
  Offset displacement = Offset.zero;

  void _move(Offset point, double size) {
    if (!mounted) return;
    final middle = Offset(size / 2, size / 2);
    final raw = (point - middle) / (size * .36);
    final value = raw.distance > 1 ? raw / raw.distance : raw;
    setState(() => displacement = value);
    widget.onUpdate(value.distance < .12 ? Offset.zero : value);
  }

  void _end(PointerEvent event, {required bool cancel}) {
    if (!mounted || pointer != event.pointer) return;
    pointer = null;
    setState(() => displacement = Offset.zero);
    if (cancel) {
      widget.onCancel();
    } else {
      widget.onUpdate(Offset.zero);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cyan = Theme.of(context).colorScheme.primary;
    return Column(
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final size = math.min(constraints.maxWidth, 152.0);
            return Semantics(
              label: widget.label,
              enabled: widget.enabled,
              child: Center(
                child: RawGestureDetector(
                  gestures: widget.enabled
                      ? {
                          EagerGestureRecognizer:
                              GestureRecognizerFactoryWithHandlers<
                                EagerGestureRecognizer
                              >(EagerGestureRecognizer.new, (_) {}),
                        }
                      : {},
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (event) {
                      if (!mounted || !widget.enabled || pointer != null) {
                        return;
                      }
                      pointer = event.pointer;
                      widget.onStart();
                      _move(event.localPosition, size);
                    },
                    onPointerMove: (event) {
                      if (widget.enabled && pointer == event.pointer) {
                        _move(event.localPosition, size);
                      }
                    },
                    onPointerUp: (event) => _end(event, cancel: false),
                    onPointerCancel: (event) => _end(event, cancel: true),
                    child: CustomPaint(
                      size: Size.square(size),
                      painter: _StickPainter(
                        displacement,
                        widget.enabled,
                        cyan,
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Text(widget.label, textAlign: TextAlign.center),
        ),
      ],
    );
  }
}

class _StickPainter extends CustomPainter {
  const _StickPainter(this.displacement, this.enabled, this.cyan);

  final Offset displacement;
  final bool enabled;
  final Color cyan;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide * .46;
    final paint = Paint()..color = const Color(0xff0b1827);
    canvas.drawCircle(center, radius, paint);
    paint.color = const Color(0xff315068);
    paint.style = PaintingStyle.stroke;
    paint.strokeWidth = 1.1;
    canvas.drawCircle(center, radius, paint);
    canvas.drawCircle(center, radius * .68, paint);
    canvas.drawLine(
      center - Offset(radius, 0),
      center + Offset(radius, 0),
      paint,
    );
    canvas.drawLine(
      center - Offset(0, radius),
      center + Offset(0, radius),
      paint,
    );
    paint.style = PaintingStyle.fill;
    paint.color = enabled ? cyan : const Color(0xff526e81);
    canvas.drawCircle(
      center + displacement * radius * .65,
      radius * .25,
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _StickPainter oldDelegate) =>
      displacement != oldDelegate.displacement ||
      enabled != oldDelegate.enabled ||
      cyan != oldDelegate.cyan;
}

class HoldSound extends StatefulWidget {
  const HoldSound({
    super.key,
    required this.enabled,
    required this.onChange,
    required this.onCancel,
  });
  final bool enabled;
  final ValueChanged<bool> onChange;
  final VoidCallback onCancel;

  @override
  State<HoldSound> createState() => _HoldSoundState();
}

class _HoldSoundState extends State<HoldSound> {
  int? activePointer;

  void _end(PointerEvent event, {required bool cancel}) {
    if (!mounted || event.pointer != activePointer) return;
    setState(() => activePointer = null);
    if (cancel) {
      widget.onCancel();
    } else {
      widget.onChange(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      enabled: widget.enabled,
      label: '按住长叫',
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) {
          if (!mounted || !widget.enabled || activePointer != null) return;
          setState(() => activePointer = event.pointer);
          widget.onChange(true);
        },
        onPointerUp: (event) => _end(event, cancel: false),
        onPointerCancel: (event) => _end(event, cancel: true),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 15),
          constraints: const BoxConstraints(minHeight: 48),
          decoration: BoxDecoration(
            color: activePointer == null ? null : colors.secondaryContainer,
            border: Border.all(
              color: widget.enabled ? colors.outline : colors.outlineVariant,
            ),
            borderRadius: BorderRadius.circular(28),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.record_voice_over_outlined,
                size: 19,
                color: widget.enabled ? colors.secondary : colors.outline,
              ),
              const SizedBox(width: 6),
              Text(
                '按住长叫',
                style: TextStyle(
                  color: widget.enabled ? colors.onSurface : colors.outline,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
