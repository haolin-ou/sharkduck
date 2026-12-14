part of 'dashboard.dart';

// Keep the same video renderer and session. Only the control surface changes.
extension _FullscreenDrive on _DashboardState {
  void _setDisplay(bool active) {
    // Issue both requests without awaiting so a fast exit always sends the
    // final pair. Multi-window devices may decline orientation or bar changes.
    unawaited(
      SystemChrome.setPreferredOrientations(
        active
            ? const [
                DeviceOrientation.landscapeLeft,
                DeviceOrientation.landscapeRight,
              ]
            : const [],
      ).catchError((Object _) {}),
    );
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        active ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      ).catchError((Object _) {}),
    );
  }

  void enterFullscreen() {
    if (fullscreen ||
        !_foreground ||
        !connected ||
        video.phase != VideoPhase.live ||
        videoEndpoint != session.endpoint) {
      return;
    }
    stop();
    _videoTurns = video.quarterTurns;
    _restoringDisplay = null;
    fullscreen = true;
    _setDisplay(true);
    refreshView();
  }

  void exitFullscreen() {
    if (!fullscreen) return;
    _restoringDisplay = Stopwatch()..start();
    fullscreen = false;
    stop();
    _setDisplay(false);
    refreshView();
  }

  Widget fullscreenPage() {
    final live = video.phase == VideoPhase.live;
    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) exitFullscreen();
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Focus(
            focusNode: driveFocus,
            onKeyEvent: driveKey,
            onFocusChange: (focused) {
              if (!focused && mounted && fullscreen) stop();
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (live) video.view(),
                const IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Color(0xc0000000),
                          Colors.transparent,
                          Colors.transparent,
                          Color(0x8c000000),
                        ],
                        stops: [0, .34, .60, 1],
                      ),
                    ),
                  ),
                ),
                SafeArea(
                  minimum: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: LayoutBuilder(
                    builder: (context, bounds) {
                      // Capture updates must never resize or shift a held joystick.
                      final compact =
                          bounds.maxHeight <= 245 && bounds.maxWidth >= 480;
                      final short = bounds.maxHeight <= 245;
                      return Column(
                        children: [
                          SizedBox(
                            height: 48,
                            child: _fullscreenHeader(
                              compact: compact,
                              short: short,
                            ),
                          ),
                          SizedBox(
                            height: compact ? 32 : 48,
                            child: Row(
                              children: [
                                Expanded(child: driveMeters(overlay: true)),
                                if (live && !compact) captureBar(overlay: true),
                                if (compact && capture.notice != null)
                                  Expanded(child: captureNote(overlay: true)),
                              ],
                            ),
                          ),
                          if (!compact &&
                              (!short || capture.notice != null && !live))
                            SizedBox(
                              height: 22,
                              child: capture.notice == null
                                  ? null
                                  : Center(child: captureNote(overlay: true)),
                            ),
                          Expanded(
                            child: live ? _fullscreenPads() : _videoRecovery(),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _fullscreenHeader({required bool compact, required bool short}) {
    final live = video.phase == VideoPhase.live;
    final label = live
        ? controlSummaryText.$1
        : video.phase == VideoPhase.connecting
        ? strings.videoConnecting
        : strings.videoDisconnected;
    return Row(
      children: [
        IconButton(
          key: const Key('exit-fullscreen'),
          tooltip: strings.exitFullscreen,
          onPressed: exitFullscreen,
          color: Colors.white,
          icon: const Icon(Icons.fullscreen_exit),
        ),
        const SizedBox(width: 4),
        Expanded(
          child: SizedBox(
            height: 48,
            child: Align(
              alignment: Alignment.centerLeft,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!compact && short && capture.notice != null && live)
                      captureNote(overlay: true)
                    else
                      Text(
                        strings.appTitle,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        label,
                        key: const Key('control-status'),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (compact && live) captureBar(overlay: true),
        if (live && MediaQuery.sizeOf(context).width >= (compact ? 640 : 480))
          IconButton(
            tooltip: strings.rotateVideo,
            onPressed: video.rotate,
            icon: const Icon(Icons.rotate_right, color: Colors.white),
          ),
        const SizedBox(width: 6),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * .42,
          ),
          child: FilledButton.icon(
            key: const Key('fullscreen-stop'),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xffb92c22),
              foregroundColor: Colors.white,
              minimumSize: const Size(48, 48),
            ),
            onPressed: stop,
            icon: const Icon(Icons.stop_circle_outlined),
            label: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(strings.stopInput),
            ),
          ),
        ),
      ],
    );
  }

  Widget _videoRecovery() {
    final loading = video.phase == VideoPhase.connecting;
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              loading ? strings.videoConnecting : strings.fullscreenNoVideo,
              style: const TextStyle(color: Colors.white, fontSize: 16),
              textAlign: TextAlign.center,
            ),
            if (!loading) ...[
              if (video.message case final message?)
                Text(
                  message,
                  style: const TextStyle(color: Colors.white70),
                  textAlign: TextAlign.center,
                ),
              const SizedBox(height: 10),
              FilledButton.icon(
                onPressed: videoToggle,
                icon: const Icon(Icons.refresh),
                label: Text(strings.retryVideo),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _fullscreenPads() => LayoutBuilder(
    builder: (context, bounds) {
      final size = math.min(
        152.0,
        math.min(bounds.maxWidth * .30, math.max(0.0, bounds.maxHeight - 28)),
      );
      final ready = _controlEnabled && session.canDrive;
      final reset = session.inputResetVersion;
      final generation = session.connectionGeneration;
      final hint = _canStart
          ? strings.controlStartHint
          : session.authority == ControlAuthority.available &&
                _controlEnabled &&
                session.jointTelemetryFresh &&
                !ready
          ? strings.fullscreenPreparing
          : controlSummaryText.$2;
      Widget pad(bool first) {
        final label = first
            ? (head ? strings.headPitchYaw : strings.forwardStrafe)
            : (head ? strings.neckRoll : strings.turnLeftRight);
        return SizedBox(
          width: size,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Theme(
                data: Theme.of(context).copyWith(
                  colorScheme: const ColorScheme.dark(
                    surface: Color(0x35142536),
                    surfaceContainer: Color(0x8c0c1520),
                    primaryContainer: Color(0x6647b6ef),
                    primary: Colors.white,
                    onPrimary: Colors.black,
                    outline: Colors.white70,
                    outlineVariant: Colors.white70,
                  ),
                ),
                child: TouchStick(
                  key: ValueKey('fullscreen-$first-$reset-$ready'),
                  label: label,
                  showLabel: false,
                  enabled: ready,
                  onStart: driveFocus.requestFocus,
                  onCancel: stop,
                  onUpdate: (value) {
                    if (!fullscreen ||
                        !_controlEnabled ||
                        !session.canDrive ||
                        reset != session.inputResetVersion ||
                        generation != session.connectionGeneration) {
                      return;
                    }
                    if (first) {
                      left = value;
                    } else {
                      right = value;
                    }
                    input();
                  },
                ),
              ),
              SizedBox(
                height: 22,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    style: const TextStyle(
                      fontSize: 13,
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      shadows: [Shadow(blurRadius: 4, color: Colors.black)],
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      }

      Widget mode(bool useHead) {
        final selected = head == useHead;
        return Expanded(
          child: Semantics(
            selected: selected,
            child: TextButton(
              key: Key(useHead ? 'fullscreen-head' : 'fullscreen-walk'),
              style: TextButton.styleFrom(
                backgroundColor: selected ? Colors.white : Colors.transparent,
                foregroundColor: selected ? Colors.black : Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 4),
              ),
              onPressed: () {
                if (head == useHead) return;
                stop();
                head = useHead;
                refreshView();
              },
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(useHead ? strings.head : strings.walk),
              ),
            ),
          ),
        );
      }

      if (bounds.maxHeight < 60 || bounds.maxWidth < 200) {
        return const SizedBox.shrink();
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          pad(true),
          Expanded(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 242),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_canStart)
                        FilledButton(
                          onPressed: () => _startControl(generation),
                          key: const Key('start-control'),
                          child: Text(
                            strings.startControl,
                            textAlign: TextAlign.center,
                          ),
                        ),
                      if (!ready)
                        Container(
                          margin: const EdgeInsets.symmetric(vertical: 6),
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: Colors.black87,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            hint,
                            key: const Key('control-guidance'),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      Material(
                        color: Colors.black87,
                        borderRadius: BorderRadius.circular(14),
                        child: Row(children: [mode(false), mode(true)]),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          pad(false),
        ],
      );
    },
  );
}
