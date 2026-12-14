part of 'dashboard.dart';

enum _CapturePhase { idle, photo, starting, recording, saving }

class _DriveCapture {
  _DriveCapture(this.refresh);
  final VoidCallback refresh;
  static const channel = MethodChannel('sharkduck/capture');
  _CapturePhase phase = _CapturePhase.idle;
  LocalizedAppMessage? notice;
  Map<String, Object>? _job;
  Timer? _ticker, _dismiss;
  final _clock = Stopwatch();
  bool _disposed = false;
  bool _visible = true;
  void visibility(bool visible) {
    if (visible == _visible) return;
    _visible = visible;
    _dismiss?.cancel();
    if (visible && notice != null) _scheduleDismiss();
  }

  void _scheduleDismiss() {
    if (!_visible) return;
    _dismiss = Timer(const Duration(seconds: 5), () {
      notice = null;
      refresh();
    });
  }

  bool get idle => phase == _CapturePhase.idle;
  bool get recording => phase == _CapturePhase.recording;
  String get elapsed {
    final seconds = _clock.elapsed.inSeconds;
    return '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  void _complete(Map<String, Object> job, LocalizedAppMessage message) {
    if (_disposed || _job != job) return;
    channel.setMethodCallHandler(null);
    _job = null;
    phase = _CapturePhase.idle;
    _clock.stop();
    _ticker?.cancel();
    notice = message;
    _dismiss?.cancel();
    _scheduleDismiss();
    refresh();
  }

  LocalizedAppMessage _error(Object? error) {
    final code = error is PlatformException ? error.code : error;
    return (s) => switch (code) {
      'space' => s.captureSpace,
      'permission' => s.capturePermission,
      _ => s.captureFailed,
    };
  }

  Future<void> begin(RobotVideo source, {required bool photo}) async {
    if (_disposed || !idle || source.phase != VideoPhase.live) return;
    final track = source.captureTrackId, peer = source.capturePeerId;
    if (track == null || peer == null) return;
    final job = <String, Object>{
      'token':
          UniqueKey().hashCode.toString() +
          DateTime.now().microsecondsSinceEpoch.toString(),
      'trackId': track,
      'peerId': peer,
      'turns': source.quarterTurns,
    };
    _job = job;
    channel.setMethodCallHandler((call) async {
      if (call.arguments is! Map || call.arguments['token'] != job['token']) {
        return;
      }
      if (call.method == 'saved') {
        _complete(job, (s) => photo ? s.photoSaved : s.videoSaved);
      } else if (call.method == 'failed') {
        _complete(job, _error(call.arguments['code']));
      }
    });
    _dismiss?.cancel();
    notice = null;
    phase = photo ? _CapturePhase.photo : _CapturePhase.starting;
    refresh();
    try {
      await channel
          .invokeMethod<void>(photo ? 'photo' : 'start', job)
          .timeout(Duration(seconds: photo ? 15 : 7));
      if (_disposed || _job != job || phase == _CapturePhase.saving) return;
      if (photo) {
        _complete(job, (s) => s.photoSaved);
        return;
      }
      phase = _CapturePhase.recording;
      _clock
        ..reset()
        ..start();
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) => refresh());
      refresh();
    } catch (error) {
      if (_job != job || phase == _CapturePhase.saving) return;
      if (error is TimeoutException) {
        unawaited(
          channel.invokeMethod<void>('stop', job).catchError((Object _) {}),
        );
      }
      _complete(job, _error(error));
    }
  }

  Future<void> finish() async {
    final job = _job;
    if (job == null || phase == _CapturePhase.saving) return;
    final wasPhoto = phase == _CapturePhase.photo;
    phase = _CapturePhase.saving;
    _clock.stop();
    _ticker?.cancel();
    if (!_disposed) refresh();
    try {
      await channel
          .invokeMethod<void>('stop', job)
          .timeout(const Duration(seconds: 20));
      _complete(job, (s) => wasPhoto ? s.photoSaved : s.videoSaved);
    } catch (error) {
      _complete(job, _error(error));
    }
  }

  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    _dismiss?.cancel();
    if (_job != null) channel.setMethodCallHandler(null);
    unawaited(finish());
  }
}

extension _CaptureView on _DashboardState {
  Widget captureNote({bool overlay = false}) => Semantics(
    liveRegion: true,
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: ColoredBox(
        color: overlay ? Colors.black87 : Colors.transparent,
        child: Text(
          capture.notice?.call(strings) ?? '',
          key: const Key('capture-feedback'),
          style: TextStyle(
            color: overlay ? Colors.white : palette.onSurface,
            fontSize: 13,
          ),
        ),
      ),
    ),
  );
  Widget captureBar({bool overlay = false}) {
    final enabled =
        _foreground &&
        _viewFocused &&
        connected &&
        video.phase == VideoPhase.live &&
        video.captureTrackId != null &&
        video.capturePeerId != null;
    if ((video.captureTrackId == null || video.capturePeerId == null) &&
        capture.idle) {
      return const SizedBox.shrink();
    }
    final recording = capture.recording;
    final busy = !capture.idle && !recording;
    final tone = overlay ? Colors.white : palette.onSurface;
    void begin(bool photo) {
      if (_foreground &&
          _viewFocused &&
          connected &&
          videoEndpoint == session.endpoint) {
        unawaited(capture.begin(video, photo: photo));
      }
    }

    final buttons = Material(
      color: overlay ? Colors.black87 : palette.surfaceContainerLow,
      borderRadius: BorderRadius.circular(16),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            key: const Key('capture-photo'),
            tooltip: strings.capturePhoto,
            color: tone,
            disabledColor: tone.withValues(alpha: .45),
            onPressed: enabled && capture.idle ? () => begin(true) : null,
            icon: const Icon(Icons.camera_alt_outlined),
          ),
          SizedBox(
            width: overlay ? 58 : 86,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                recording
                    ? capture.elapsed
                    : busy
                    ? (capture.phase == _CapturePhase.starting
                          ? strings.captureStarting
                          : strings.captureSaving)
                    : strings.recordVideo,
                key: recording ? const Key('record-time') : null,
                style: TextStyle(
                  color: tone,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          IconButton(
            key: const Key('record-video'),
            tooltip: recording ? strings.stopRecording : strings.recordVideo,
            color: overlay ? const Color(0xffff7770) : palette.error,
            disabledColor: tone.withValues(alpha: .45),
            onPressed: recording
                ? capture.finish
                : enabled && capture.idle
                ? () => begin(false)
                : null,
            icon: Icon(
              recording ? Icons.stop_circle : Icons.fiber_manual_record,
            ),
          ),
        ],
      ),
    );
    if (overlay) return buttons;
    return Column(children: [const SizedBox(height: 6), buttons]);
  }
}
