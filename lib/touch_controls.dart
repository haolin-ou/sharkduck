import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'app_strings.dart';

class TouchStick extends StatefulWidget {
  const TouchStick({
    super.key,
    required this.label,
    this.showLabel = true,
    required this.enabled,
    required this.onUpdate,
    required this.onStart,
    required this.onCancel,
  });

  final String label;
  final bool showLabel;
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
    final colors = Theme.of(context).colorScheme;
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
                        pointer != null,
                        colors,
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        if (widget.showLabel)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
              widget.label,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.labelMedium
                  ?.copyWith(color: colors.onSurfaceVariant),
            ),
          ),
      ],
    );
  }
}

class _StickPainter extends CustomPainter {
  const _StickPainter(
    this.displacement,
    this.enabled,
    this.pressed,
    this.colors,
  );

  final Offset displacement;
  final bool enabled;
  final bool pressed;
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide * .46;
    final tracking = enabled && pressed;
    final paint = Paint()..color = colors.surfaceContainer;
    canvas.drawCircle(center, radius, paint);

    paint.color = tracking ? colors.primaryContainer : colors.surface;
    canvas.drawCircle(center, radius * .70, paint);

    paint
      ..color = tracking ? colors.primary : colors.outlineVariant
      ..style = PaintingStyle.stroke
      ..strokeWidth = tracking ? 1.4 : 1;
    canvas.drawCircle(center, radius, paint);

    paint
      ..color = colors.outline
      ..strokeWidth = 1;
    for (final axis in const [
      Offset(1, 0),
      Offset(-1, 0),
      Offset(0, 1),
      Offset(0, -1),
    ]) {
      canvas.drawLine(
        center + axis * (radius * .76),
        center + axis * (radius * .89),
        paint,
      );
    }

    final thumb = center + displacement * radius * .65;
    paint
      ..style = PaintingStyle.fill
      ..color = enabled ? colors.primary : colors.outline;
    canvas.drawCircle(thumb, radius * .25, paint);
    paint.color = enabled ? colors.onPrimary : colors.surface;
    canvas.drawCircle(thumb, radius * .065, paint);
  }

  @override
  bool shouldRepaint(covariant _StickPainter oldDelegate) =>
      displacement != oldDelegate.displacement ||
      enabled != oldDelegate.enabled ||
      pressed != oldDelegate.pressed ||
      colors != oldDelegate.colors;
}

class HoldSound extends StatefulWidget {
  const HoldSound({
    super.key,
    required this.enabled,
    required this.onChange,
    required this.onCancel,
    this.strings = AppStrings.zh,
  });
  final bool enabled;
  final AppStrings strings;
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
      label: widget.strings.holdLongQuack,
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
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          constraints: const BoxConstraints(minHeight: 48),
          decoration: BoxDecoration(
            color: activePointer == null
                ? colors.surfaceContainer
                : colors.primaryContainer,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.record_voice_over_outlined,
                size: 19,
                color: widget.enabled ? colors.primary : colors.outline,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  widget.strings.holdLongQuack,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    color: widget.enabled ? colors.primary : colors.outline,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
