part of 'dashboard.dart';

extension _DashboardPanels on _DashboardState {
  Widget drive(bool wide) {
    if (!connected) {
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: connection(wide: wide),
      );
    }
    final cameraAndConnection = Column(
      children: [connection(), const SizedBox(height: 8), camera()],
    );
    if (!wide) {
      return Column(
        children: [cameraAndConnection, const SizedBox(height: 8), controls()],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(flex: 4, child: cameraAndConnection),
        const SizedBox(width: 12),
        Expanded(flex: 6, child: controls()),
      ],
    );
  }

  Widget connection({bool wide = false}) {
    if (finding && !connected) {
      return panel(
        strings.findingDuck,
        Icons.radar_rounded,
        body: Column(
          children: [
            if (!MediaQuery.disableAnimationsOf(context))
              const LinearProgressIndicator(),
            TextButton(
              key: const Key('cancel-finding'),
              onPressed: cancelFinding,
              child: Text(strings.cancel),
            ),
          ],
        ),
      );
    }
    final failed = session.state == RobotConnectionState.failed;
    final label = switch (session.state) {
      RobotConnectionState.disconnected => strings.connectDuck,
      RobotConnectionState.connecting => strings.connecting,
      RobotConnectionState.connected =>
        session.status?.online == true
            ? strings.robotOnline
            : strings.zeroConnected,
      RobotConnectionState.reconnecting => strings.reconnecting,
      RobotConnectionState.suspended => strings.connectionPaused,
      RobotConnectionState.failed =>
        session.feedback ?? strings.connectionFailed,
    };
    if (!connected && !failed && !connecting) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 14),
            child: Semantics(
              header: true,
              child: Text(
                label,
                style: Theme.of(context).textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -.4),
              ),
            ),
          ),
          setup(wide: wide, failed: false),
        ],
      );
    }
    return panel(
      label,
      connected
          ? Icons.circle
          : failed
          ? Icons.error_outline
          : Icons.lan_outlined,
      compact: connected,
      titleIconColor: failed
          ? palette.error
          : session.status?.online == true
          ? dashboardOnline
          : palette.onSurfaceVariant,
      trailing: connected
          ? TextButton(
              onPressed: session.disconnect,
              child: Text(strings.disconnect),
            )
          : connecting || failed
          ? TextButton(
              onPressed: session.cancelConnect,
              child: Text(strings.cancel),
            )
          : null,
      body: connected
          ? Wrap(
              spacing: 10,
              runSpacing: 3,
              children: [
                if (session.hello?.hostname != null)
                  Text(
                    duckLabel(session.hello!.hostname, 1),
                    style: secondaryText,
                  ),
                TextButton.icon(
                  key: const Key('change-network'),
                  onPressed: showChangeNetwork,
                  icon: const Icon(Icons.wifi_rounded, size: 18),
                  label: Text(strings.changeNetwork),
                ),
                SizedBox(width: double.infinity, child: driveMeters()),
                SizedBox(width: double.infinity, child: controlSummary()),
              ],
            )
          : setup(wide: wide, failed: failed),
    );
  }

  Widget driveMeters({bool overlay = false}) {
    final health = session.protocol == RobotProtocol.api40;
    final latency = session.requestLatency;
    final duration = latency == null
        ? '—'
        : latency.inMicroseconds < 1000
        ? '<1 ms'
        : '${(latency.inMicroseconds / 1000).round()} ms';
    final volts = session.meterVoltage;
    final voltage = volts == null
        ? '—'
        : volts < 0.1
        ? '<0.1 V'
        : '${volts.toStringAsFixed(1)} V';
    final tone = overlay ? Colors.white : palette.onSurface;
    final state = switch (video.phase) {
      VideoPhase.live => strings.meterVideoLive,
      VideoPhase.idle => strings.meterVideoOff,
      VideoPhase.connecting => strings.meterVideoWaiting,
      VideoPhase.failed => strings.meterVideoLost,
    };
    Widget item(
      IconData icon,
      String key,
      String value,
      String hint, {
      Color? accent,
    }) => Tooltip(
      message: hint,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: accent ?? tone),
          const SizedBox(width: 4),
          Text(
            value,
            key: Key(key),
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: tone,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
    return Align(
      alignment: overlay ? Alignment.center : Alignment.centerLeft,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: overlay ? Colors.black87 : palette.surface,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              item(
                Icons.timer_outlined,
                'meter-latency',
                '${health ? strings.healthMeter : strings.statusMeter} $duration',
                health
                    ? strings.healthDurationHint
                    : strings.statusDurationHint,
              ),
              const SizedBox(width: 14),
              item(
                Icons.bolt_rounded,
                'meter-voltage',
                voltage,
                strings.battery,
              ),
              const SizedBox(width: 14),
              item(
                video.phase == VideoPhase.live
                    ? Icons.videocam_outlined
                    : Icons.videocam_off_outlined,
                'meter-video',
                state,
                strings.camera,
                accent: video.phase == VideoPhase.live
                    ? (overlay ? const Color(0xff71eba8) : dashboardOnline)
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget setup({required bool wide, required bool failed}) {
    if (connecting) {
      return Semantics(
        liveRegion: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(strings.connectingHint, style: secondaryText),
            if (!MediaQuery.disableAnimationsOf(context))
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: LinearProgressIndicator(),
              ),
          ],
        ),
      );
    }
    final nearby = Material(
      color: palette.surface,
      shape: panelShape,
      child: Padding(padding: const EdgeInsets.all(16), child: nearbySetup()),
    );
    final manual = Material(
      color: failed || connecting
          ? palette.surface
          : palette.surfaceContainerLow,
      shape: panelShape,
      child: Padding(padding: const EdgeInsets.all(16), child: manualSetup()),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (failed) ...[
          Text(
            _hotspotAttempt ? strings.hotspotRetry : strings.connectionNextStep,
            style: secondaryText,
          ),
          if (!_hotspotAttempt && session.endpoint != null)
            FilledButton.icon(
              key: const Key('retry-connection'),
              onPressed: session.retryConnection,
              icon: const Icon(Icons.refresh),
              label: Text(strings.retryConnection),
            ),
          const Divider(),
        ],
        nearby,
        const SizedBox(height: 12),
        ExpansionTile(
          key: const Key('advanced-settings'),
          title: Text(strings.advancedSettings),
          expansionAnimationStyle: MediaQuery.disableAnimationsOf(context)
              ? AnimationStyle.noAnimation
              : null,
          onExpansionChanged: (open) {
            if (open && !scanning) ++scanGeneration;
          },
          children: [
            if (recentDevice case final device?)
              SelectableText(device.endpoint.toString()),
            for (final (index, endpoint) in candidates.indexed)
              Text(
                '${duckLabel(candidateNames[endpoint], index + 1)} · $endpoint',
              ),
            manual,
          ],
        ),
      ],
    );
  }

  Widget nearbySetup() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (failedSearch)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text(strings.networkRecovery, style: secondaryText),
        ),
      if (!failedSearch &&
          session.state != RobotConnectionState.failed &&
          scanMessage == null &&
          candidates.isEmpty &&
          bleCandidates.isEmpty) ...[
        if (MediaQuery.sizeOf(context).height > 400)
          Center(
            child: CircleAvatar(
              radius: 36,
              backgroundColor: palette.primaryContainer,
              child: Icon(
                scanning ? Icons.radar_rounded : Icons.bluetooth_searching,
                color: palette.onPrimaryContainer,
                size: 34,
              ),
            ),
          ),
        if (MediaQuery.sizeOf(context).height > 400) const SizedBox(height: 12),
        Semantics(
          liveRegion: true,
          child: Text(
            scanning ? strings.bluetoothBusy : strings.nearbySetup,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        if (MediaQuery.sizeOf(context).height > 400 &&
            (scanning || recentDevice == null)) ...[
          const SizedBox(height: 6),
          Text(
            scanning ? strings.scanHint : strings.firstDuckHint,
            textAlign: TextAlign.center,
            style: secondaryText,
          ),
        ],
        const SizedBox(height: 12),
      ],
      if (scanning && !MediaQuery.disableAnimationsOf(context))
        const Padding(
          padding: EdgeInsets.only(bottom: 12),
          child: LinearProgressIndicator(),
        ),
      if (scanMessage case final message?) ...[
        Semantics(
          liveRegion: true,
          child: Text(message, style: Theme.of(context).textTheme.titleMedium),
        ),
        if (scanNextStep case final next?)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 12),
            child: Text(next, style: secondaryText),
          ),
        if (_scanNotice == _ScanNotice.disabled ||
            _scanNotice == _ScanNotice.permission)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: FilledButton.icon(
              key: const Key('discovery-settings'),
              onPressed: openDiscoverySettings,
              icon: const Icon(Icons.settings_outlined),
              label: Text(
                _scanNotice == _ScanNotice.disabled
                    ? strings.openBluetoothSettings
                    : strings.openAppSettings,
              ),
            ),
          ),
      ],
      if (candidates.isNotEmpty || bleCandidates.isNotEmpty) ...[
        Semantics(
          liveRegion: true,
          header: true,
          child: Text(
            failedSearch ? strings.chooseAgain : strings.nearbyPickDevice,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        for (final (index, candidate) in candidates.indexed)
          ListTile(
            key: ValueKey('nearby-device-$candidate'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.bluetooth_connected),
            title: Text(duckLabel(candidateNames[candidate], index + 1)),
            subtitle:
                reconfigurable[candidate] != null &&
                    widget.bleProvisioner != null
                ? Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      key: ValueKey(
                        'ble-device-${reconfigurable[candidate]!.id}',
                      ),
                      onPressed: connecting
                          ? null
                          : () => _provision(
                              reconfigurable[candidate]!,
                              duckLabel(candidateNames[candidate], index + 1),
                            ),
                      icon: const Icon(Icons.wifi_rounded),
                      label: Text(strings.changeDuckWifi),
                    ),
                  )
                : null,
            trailing: const Icon(Icons.chevron_right),
            enabled: !connecting,
            onTap: () => connectNearby(candidate),
          ),
        for (final (ordinal, candidate) in bleCandidates.indexed)
          ListTile(
            key: ValueKey('ble-device-${candidate.id}'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.bluetooth_searching),
            title: Text(
              duckLabel(candidate.name, candidates.length + ordinal + 1),
            ),
            subtitle: Text(
              candidate.connectable
                  ? strings.bleNeedsNetwork
                  : strings.bleDeviceBusy,
            ),
            trailing: const Icon(Icons.chevron_right),
            enabled:
                !connecting &&
                candidate.connectable &&
                widget.bleProvisioner != null,
            onTap:
                !connecting &&
                    candidate.connectable &&
                    widget.bleProvisioner != null
                ? () => _provision(
                    candidate,
                    duckLabel(candidate.name, candidates.length + ordinal + 1),
                  )
                : null,
          ),
      ],

      if (_scanNotice == _ScanNotice.permission ||
          _scanNotice == _ScanNotice.disabled ||
          candidates.isNotEmpty ||
          bleCandidates.isNotEmpty ||
          session.state == RobotConnectionState.failed)
        OutlinedButton.icon(
          key: const Key('search-nearby'),
          onPressed: scan,
          icon: const Icon(Icons.refresh),
          label: Text(strings.retrySearch),
        )
      else
        FilledButton.icon(
          key: const Key('search-nearby'),
          style: FilledButton.styleFrom(minimumSize: const Size(48, 54)),
          onPressed: scan,
          icon: Icon(scanning ? Icons.close : Icons.bluetooth_searching),
          label: Text(
            scanning
                ? strings.cancelSearch
                : _scanNotice != null || failedSearch
                ? strings.retrySearch
                : strings.searchNearby,
          ),
        ),
      if (MediaQuery.sizeOf(context).height <= 400 &&
          !scanning &&
          _scanNotice == null &&
          recentDevice == null &&
          candidates.isEmpty &&
          bleCandidates.isEmpty)
        Text(
          strings.allowNearby,
          style: secondaryText,
          textAlign: TextAlign.center,
        ),
      const SizedBox(height: 10),
      OutlinedButton.icon(
        key: const Key('duck-hotspot'),
        onPressed: _recentReady && !connecting ? connectHotspot : null,
        icon: const Icon(Icons.wifi_tethering),
        label: Text(strings.duckHotspot, textAlign: TextAlign.center),
      ),
      const SizedBox(height: 4),
      Text(
        strings.duckHotspotHint,
        style: secondaryText,
        textAlign: TextAlign.center,
      ),
      if (!_recentReady && _recentStorageError)
        TextButton(onPressed: _loadRecent, child: Text(strings.reloadRecent)),
      if (recentDevice case final device?) ...[
        const SizedBox(height: 8),
        Text(
          strings.recentConnection,
          style: Theme.of(context).textTheme.labelLarge,
        ),
        ListTile(
          key: const Key('recent-device-connect'),
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.history),
          title: Text(
            duckLabel(device.nickname, 1),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: device.verifiedSerial == null
              ? Text(strings.confirmDuck)
              : null,
          enabled: !connecting,
          onTap: connecting ? null : () => findRecent(device),
          trailing: IconButton(
            key: const Key('recent-device-remove'),
            tooltip: strings.removeRecent,
            onPressed: connecting ? null : removeRecent,
            icon: const Icon(Icons.close),
          ),
        ),
      ],
      if (recentMessage case final message?)
        Text(message, style: secondaryText),
    ],
  );

  Widget manualSetup() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(strings.manualSetup, style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 4),
      Text(strings.manualNetworkHint, style: secondaryText),
      const SizedBox(height: 12),
      TextField(
        controller: address,
        key: const Key('robot-address'),
        enabled: !connecting,
        onChanged: editAddress,
        onSubmitted: (_) => connect(),
        textInputAction: TextInputAction.go,
        keyboardType: TextInputType.url,
        autocorrect: false,
        decoration: InputDecoration(
          labelText: strings.lanAddress,
          hintText: strings.lanHint,
          errorText: setupMessage,
          errorMaxLines: 3,
        ),
      ),
      const SizedBox(height: 8),
      SizedBox(
        width: double.infinity,
        child: FilledButton.tonalIcon(
          style: FilledButton.styleFrom(
            backgroundColor: palette.primaryContainer,
            foregroundColor: palette.onPrimaryContainer,
          ),
          key: const Key('manual-connect'),
          onPressed: connecting || address.text.trim().isEmpty ? null : connect,
          icon: const Icon(Icons.link),
          label: Text(strings.connect),
        ),
      ),
      const SizedBox(height: 10),
      ExpansionTile(
        expansionAnimationStyle: MediaQuery.disableAnimationsOf(context)
            ? AnimationStyle.noAnimation
            : null,
        tilePadding: EdgeInsets.zero,
        shape: const Border(),
        collapsedShape: const Border(),
        minTileHeight: 48,
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        title: Text(
          strings.networkSetupTitle,
          style: Theme.of(context).textTheme.labelLarge,
        ),
        children: [
          Text(strings.manualAddressHelp, style: secondaryText),
          const SizedBox(height: 8),
          Text(
            strings.networkSetupDetails,
            style: secondaryText?.copyWith(height: 1.45),
          ),
        ],
      ),
    ],
  );

  Widget camera() {
    final phase = video.phase;
    final running = phase == VideoPhase.connecting || phase == VideoPhase.live;
    final label = switch (phase) {
      VideoPhase.idle => strings.videoIdle,
      VideoPhase.connecting => strings.videoConnecting,
      VideoPhase.live => strings.videoLive,
      VideoPhase.failed => strings.videoDisconnected,
    };
    if (!running) {
      return panel(
        strings.camera,
        Icons.videocam_outlined,
        compact: true,
        trailing: TextButton(
          onPressed: connected ? videoToggle : null,
          child: Text(
            phase == VideoPhase.failed ? strings.retryVideo : strings.openVideo,
          ),
        ),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: secondaryText),
            if (video.message case final message?)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  message,
                  style: secondaryText?.copyWith(color: palette.error),
                ),
              ),
          ],
        ),
      );
    }
    return panel(
      strings.camera,
      Icons.videocam_outlined,
      body: Column(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: ColoredBox(
                color: Colors.black,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    video.view(),
                    if (phase != VideoPhase.live)
                      ColoredBox(
                        color: palette.surfaceContainer,
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (!MediaQuery.disableAnimationsOf(context))
                                const SizedBox.square(
                                  dimension: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              else
                                Icon(
                                  Icons.videocam_outlined,
                                  color: palette.primary,
                                ),
                              const SizedBox(height: 8),
                              Text(label),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (phase == VideoPhase.live) captureBar(),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: TextButton.icon(
                  onPressed: connected ? videoToggle : null,
                  icon: const Icon(Icons.videocam_off_outlined, size: 19),
                  label: Text(strings.closeVideo),
                ),
              ),
              if (phase == VideoPhase.live)
                IconButton(
                  key: const Key('enter-fullscreen'),
                  tooltip: strings.enterFullscreen,
                  onPressed: enterFullscreen,
                  icon: const Icon(Icons.fullscreen),
                ),
              IconButton(
                tooltip: strings.rotateVideo,
                onPressed: video.rotate,
                icon: const Icon(Icons.rotate_right),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget pairedButtons(List<Widget> buttons, {List<double>? widths}) =>
      IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < buttons.length; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              Expanded(flex: widths?[i].ceil() ?? 1, child: buttons[i]),
            ],
          ],
        ),
      );

  Widget actionGrid(List<Widget> actions) => LayoutBuilder(
    builder: (context, bounds) {
      // Reserve space for both poses so a status update cannot shift a target.
      final style = Theme.of(context).textTheme.labelLarge;
      final scaler = MediaQuery.textScalerOf(context);
      double width(String label) =>
          (TextPainter.computeWidth(
                    text: TextSpan(text: label, style: style),
                    textDirection: Directionality.of(context),
                    textScaler: scaler,
                  ) +
                  18)
              .clamp(48.0, double.infinity);
      final sit = width(strings.sit);
      final rise = width(strings.rise);
      final widths = [
        width(strings.powerOnPrep),
        width(strings.stand),
        width(strings.releaseTorque),
        sit > rise ? sit : rise,
      ];
      final content = bounds.maxWidth - 24;
      final minimum = widths.reduce((a, b) => a + b);
      if (minimum > content) {
        return Column(
          children: [
            pairedButtons(actions.sublist(0, 2)),
            const SizedBox(height: 8),
            pairedButtons(actions.sublist(2)),
          ],
        );
      }
      final spare = (content - minimum) / 4;
      return pairedButtons(
        actions,
        widths: [for (final w in widths) w + spare],
      );
    },
  );

  Widget controls() {
    const insets = EdgeInsets.symmetric(horizontal: 8, vertical: 6);
    final ready = _controlEnabled && session.canDrive;
    final generation = session.connectionGeneration;
    bool enabledNow() =>
        _controlEnabled && generation == session.connectionGeneration;
    void runSkill(String name) {
      if (enabledNow()) unawaited(session.playSkill(name));
    }

    final currentInput = resetVersion;
    final status = session.status;
    final skill = session.skills.contains('sit_toggle')
        ? 'sit_toggle'
        : session.skills.contains('sitstand')
        ? 'sitstand'
        : null;
    final posture = switch ((
      session.jointTelemetryFresh,
      status?.torqueState,
      status?.homed,
      status?.policyEnabled,
      status?.sitting,
    )) {
      (true, 'off', _, _, _) => strings.servosRelaxed,
      (true, 'on', true, true, false) => strings.standingReady,
      (true, 'on', true, false, false) => strings.homeConfirmed,
      (true, _, _, _, true) => strings.robotSitting,
      _ => strings.waitingForPose,
    };
    final control40Fault =
        session.protocol == RobotProtocol.api40Bridge &&
        session.status?.controlFault == true;
    final capabilityHint = switch (session.capabilityState) {
      _ when control40Fault => null,
      RobotCapabilityState.checking => strings.checkingCapabilities,
      RobotCapabilityState.failed => strings.capabilitiesUnavailable,
      RobotCapabilityState.missing
          when session.protocol == RobotProtocol.api40 =>
        strings.api40ReadOnly,
      RobotCapabilityState.missing => strings.stockReadOnly,
      RobotCapabilityState.available when !session.capabilities.timedInput =>
        strings.timedControlUnavailable,
      _ => null,
    };
    final reason = switch (session.authority) {
      ControlAuthority.physical => strings.gamepadTakeover,
      ControlAuthority.other => strings.otherSession,
      ControlAuthority.unavailable when connected =>
        capabilityHint ?? strings.waitingForStatus,
      ControlAuthority.unavailable => strings.connectToDrive,
      _ when !_controlEnabled || !session.jointTelemetryFresh => null,
      _ when !ready => strings.prepareToDrive,
      _ => head ? strings.headStickHint : strings.walkStickHint,
    };
    return Focus(
      focusNode: driveFocus,
      onKeyEvent: driveKey,
      onFocusChange: (focused) {
        if (!focused && !session.actionPending) stop();
      },
      child: panel(
        strings.controls,
        Icons.gamepad_outlined,
        prominent: true,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            actionGrid([
              FilledButton.tonal(
                style: FilledButton.styleFrom(
                  padding: insets,
                  backgroundColor: palette.primaryContainer,
                  foregroundColor: palette.onPrimaryContainer,
                ),
                onPressed:
                    _controlEnabled &&
                        session.canPerform(RobotCommand.prepareHome)
                    ? () => runCommand(RobotCommand.prepareHome)
                    : null,
                child: Text(strings.powerOnPrep),
              ),
              FilledButton(
                style: FilledButton.styleFrom(padding: insets),
                onPressed:
                    _controlEnabled && session.canPerform(RobotCommand.stand)
                    ? () => runCommand(RobotCommand.stand)
                    : null,
                child: Text(strings.stand),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  padding: insets,
                  foregroundColor: palette.error,
                  side: BorderSide(color: palette.outlineVariant),
                ),
                onPressed:
                    _controlEnabled && session.canPerform(RobotCommand.relax)
                    ? () => runCommand(RobotCommand.relax)
                    : null,
                child: Text(strings.releaseTorque),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  padding: insets,
                  side: BorderSide(color: palette.outlineVariant),
                ),
                onPressed:
                    _controlEnabled && session.canRunSkills && skill != null
                    ? () => runSkill(skill)
                    : null,
                child: Text(
                  status?.sitting == true ? strings.rise : strings.sit,
                ),
              ),
            ]),
            const SizedBox(height: 12),
            Text(
              posture,
              style: Theme.of(context).textTheme.titleSmall
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            if (reason != null) Text(reason, style: secondaryText),
            if (capabilityHint != null && capabilityHint != reason)
              Text(capabilityHint, style: secondaryText),
            if (session.capabilityState == RobotCapabilityState.failed)
              TextButton.icon(
                key: const Key('retry-capabilities'),
                onPressed: session.retryCapabilities,
                icon: const Icon(Icons.refresh),
                label: Text(strings.retryCapabilities),
              ),
            if (session.feedback != null && connected) Text(session.feedback!),

            const SizedBox(height: 10),
            segments([strings.walk, strings.head], head ? 1 : 0, (index) {
              stop();
              head = index == 1;
              refreshView();
            }),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TouchStick(
                    key: ValueKey('left-$resetVersion'),
                    label: head ? strings.headPitchYaw : strings.forwardStrafe,
                    enabled: ready,
                    onUpdate: (value) {
                      if (currentInput != session.inputResetVersion) return;
                      left = value;
                      input();
                    },
                    onStart: driveFocus.requestFocus,
                    onCancel: stop,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TouchStick(
                    key: ValueKey('right-$resetVersion'),
                    label: head ? strings.neckRoll : strings.turnLeftRight,
                    enabled: ready,
                    onUpdate: (value) {
                      if (currentInput != session.inputResetVersion) return;
                      right = value;
                      input();
                    },
                    onStart: driveFocus.requestFocus,
                    onCancel: stop,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            pairedButtons([
              TextButton.icon(
                style: TextButton.styleFrom(
                  backgroundColor: palette.surfaceContainer,
                  padding: insets,
                ),
                onPressed: ready
                    ? () {
                        if (enabledNow()) {
                          unawaited(
                            session.pulse(
                              InputFrame(rt: 1, mode: head ? 'head' : 'drive'),
                            ),
                          );
                        }
                      }
                    : null,
                icon: const Icon(Icons.volume_up_outlined),
                label: Text(strings.shortQuack, textAlign: TextAlign.center),
              ),
              HoldSound(
                strings: strings,
                key: ValueKey('voice-$resetVersion'),
                enabled: ready,
                onChange: (active) {
                  if (currentInput != session.inputResetVersion) return;
                  if (active) driveFocus.requestFocus();
                  longCall = active;
                  input();
                },
                onCancel: stop,
              ),
            ]),
            if (session.skills.any(
              (item) => item != 'sit_toggle' && item != 'sitstand',
            ))
              ExpansionTile(
                expansionAnimationStyle: MediaQuery.disableAnimationsOf(context)
                    ? AnimationStyle.noAnimation
                    : null,
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 8),
                title: Text(strings.deviceActions),
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final item in session.skills.where(
                        (item) => item != 'sit_toggle' && item != 'sitstand',
                      ))
                        ActionChip(
                          label: Text(skillName(item)),
                          onPressed: _controlEnabled && session.canRunSkills
                              ? () => runSkill(item)
                              : null,
                        ),
                    ],
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  String skillName(String id) => switch (id) {
    'play_dead' => strings.playDead,
    'ground_pick' => strings.groundPick,
    'roulade' => strings.forwardRoll,
    'kick_left' => strings.kickLeft,
    'kick_right' => strings.kickRight,
    'roller_stand' => strings.rollerStand,
    'getup' => strings.getUp,
    _ => id,
  };

  String stateLabel(String? value) => switch (value) {
    'motion' => strings.motionMode,
    'control' => strings.controlPhase,
    'calibration' => strings.calibrationMode,
    'maintenance' => strings.maintenanceMode,
    _ => value ?? strings.unknown,
  };

  Widget telemetry() {
    final data = session.status;
    final fresh = session.telemetryFresh && data?.online == true;
    final jointsFresh = fresh && session.jointTelemetryFresh;
    final nativeReadback = session.protocol == RobotProtocol.api40;
    final poseVisible = nativeReadback ? fresh : jointsFresh;
    final body = switch (telemetryPage) {
      1 =>
        data == null || data.joints.isEmpty
            ? Text(strings.noJointData)
            : Column(
                children: [
                  if (nativeReadback)
                    Text(strings.api40JointNote, style: secondaryText),
                  for (final joint in data.joints)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(joint.name),
                      subtitle: Text(strings.jointNumber(joint.id)),
                      trailing: Text(
                        poseVisible
                            ? measure(joint.angleDegrees, '°')
                            : strings.expired,
                      ),
                    ),
                ],
              ),
      2 => grid({
        strings.roll: poseVisible
            ? measure(data?.rollDegrees, '°')
            : strings.waitingForSample,
        strings.pitch: poseVisible
            ? measure(data?.pitchDegrees, '°')
            : strings.waitingForSample,
        strings.homePosition: poseVisible
            ? boolLabel(data?.homed, strings.homed, strings.notHomed)
            : strings.unknown,
        strings.sitting: poseVisible
            ? boolLabel(data?.sitting, strings.sitting, strings.notSitting)
            : strings.unknown,
        (nativeReadback
            ? strings.policyConfigured
            : strings.policy): poseVisible
            ? boolLabel(data?.policyEnabled, strings.enabled, strings.disabled)
            : strings.unknown,
        if (data?.fallen != null)
          strings.fallenState: poseVisible
              ? boolLabel(data?.fallen, strings.fallen, strings.noFall)
              : strings.unknown,
        strings.torque: jointsFresh && data?.torqueState == 'on'
            ? strings.torqueOn
            : jointsFresh && data?.torqueState == 'off'
            ? strings.torqueOff
            : strings.unknown,
      }),
      _ => grid({
        strings.battery:
            fresh && (nativeReadback || data?.servoSampleFresh == true)
            ? measure(data?.batteryVolts, ' V')
            : strings.unknown,
        strings.boardTemp: fresh
            ? measure(data?.cpuTemperature, ' °C')
            : strings.unknown,
        strings.maxServoTemp:
            fresh && (nativeReadback || data?.servoSampleFresh == true)
            ? measure(data?.hottestServo, ' °C')
            : strings.unknown,
        strings.servosOnline:
            fresh && data?.servoOnline != null && data?.servoTotal != null
            ? '${data!.servoOnline} / ${data.servoTotal}'
            : strings.unknown,
        'IMU': fresh
            ? boolLabel(data?.imuReady, strings.ready, strings.notReady)
            : strings.unknown,
        strings.deviceState: fresh
            ? '${stateLabel(data?.mode)} · ${stateLabel(data?.phase)}'
            : strings.waitingForSample,
      }),
    };
    return panel(
      strings.telemetry,
      Icons.monitor_heart_outlined,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SegmentedButton<int>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(value: 0, label: Text(strings.operation)),
              ButtonSegment(value: 1, label: Text(strings.joints)),
              ButtonSegment(value: 2, label: Text(strings.pose)),
            ],
            selected: {telemetryPage},
            onSelectionChanged: (next) {
              telemetryPage = next.single;
              refreshView();
            },
          ),
          const SizedBox(height: 12),
          body,
        ],
      ),
    );
  }

  Widget grid(Map<String, String> values) => LayoutBuilder(
    builder: (context, constraints) {
      final width = (constraints.maxWidth - 8) / 2;
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final item in values.entries)
            SizedBox(
              width: width,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: palette.surfaceContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 12,
                    horizontal: 10,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(item.key),
                      Text(
                        item.value,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );

  Widget diagnostics() => panel(
    strings.diagnostics,
    Icons.article_outlined,
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (session.endpoint case final endpoint?)
          ExpansionTile(
            title: Text(strings.advancedSettings),
            children: [
              SelectableText(
                session.protocol == RobotProtocol.api40
                    ? endpoint.cameraSignal.authority
                    : endpoint.toString(),
              ),
            ],
          ),
        SelectableText(session.sanitizedDiagnostics()),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: () async {
            await Clipboard.setData(
              ClipboardData(text: session.sanitizedDiagnostics()),
            );
            if (mounted) {
              ScaffoldMessenger.of(context)
                  .showSnackBar(SnackBar(content: Text(strings.copiedSummary)));
            }
          },
          icon: const Icon(Icons.copy),
          label: Text(strings.copySummary),
        ),
      ],
    ),
  );

  RoundedRectangleBorder get panelShape => RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(18),
    side: BorderSide(color: palette.outlineVariant, width: .8),
  );

  Widget panel(
    String title,
    IconData icon, {
    Widget? trailing,
    required Widget body,
    bool compact = false,
    bool prominent = false,
    Color? titleIconColor,
  }) => Material(
    color: prominent ? palette.surface : palette.surfaceContainerLow,
    shape: panelShape,
    child: Padding(
      padding: compact
          ? const EdgeInsets.fromLTRB(12, 4, 8, 10)
          : const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                icon,
                size: icon == Icons.circle ? 9 : 18,
                color: titleIconColor ?? palette.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              ?trailing,
            ],
          ),
          SizedBox(height: compact ? 0 : 8),
          body,
        ],
      ),
    ),
  );

  TextStyle? get secondaryText =>
      Theme.of(context).textTheme.bodySmall
          ?.copyWith(color: palette.onSurfaceVariant);

  (String, String) get controlSummaryText {
    final release = session.releaseConfirmation;
    if (session.protocol == RobotProtocol.api40Bridge &&
        session.status?.controlFault == true) {
      return (strings.controlFaultLabel, strings.control40Fault);
    }
    if (release == ReleaseConfirmation.unknown) {
      return (strings.unconfirmedStop, strings.releasePending);
    }
    if (release == ReleaseConfirmation.pending) {
      return (strings.confirmingStop, strings.waitForStop);
    }
    if (!session.telemetryFresh || session.status?.online != true) {
      return (strings.controlStale, strings.staleHint);
    }
    if (session.authority == ControlAuthority.physical) {
      return (strings.physicalPriority, strings.gamepadHint);
    }
    if (session.authority == ControlAuthority.other) {
      return (strings.otherSession, strings.controlBusyHint);
    }
    if (session.capabilityState == RobotCapabilityState.missing ||
        (session.capabilityState == RobotCapabilityState.available &&
            !session.capabilities.timedInput)) {
      return (strings.controlReadOnly, strings.controlViewHint);
    }
    if (session.capabilityState == RobotCapabilityState.failed) {
      return (strings.controlUnavailable, strings.retryCapabilitiesHint);
    }
    if (session.capabilityState != RobotCapabilityState.available ||
        session.authority == ControlAuthority.unavailable) {
      return (strings.controlUnavailable, strings.waitingForStatus);
    }
    if (!session.jointTelemetryFresh) {
      return (strings.controlStale, strings.staleHint);
    }
    if (session.authority == ControlAuthority.local) {
      return (strings.localControl, strings.activeControlHint);
    }
    return (
      strings.controlAvailable,
      _canStart ? strings.controlStartHint : strings.checkControlHint,
    );
  }

  Widget controlSummary() {
    final (label, hint) = controlSummaryText;
    final generation = session.connectionGeneration;
    final warning = _stopUnresolved || session.status?.controlFault == true;
    return Semantics(
      liveRegion: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            key: const Key('control-status'),
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: warning ? palette.error : palette.primary,
            ),
          ),
          Text(hint, key: const Key('control-guidance'), style: secondaryText),
          if (_canStart)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: FilledButton.icon(
                key: const Key('start-control'),
                onPressed: () => _startControl(generation),
                icon: const Icon(Icons.gamepad_outlined),
                label: Text(strings.startControl),
              ),
            ),
        ],
      ),
    );
  }

  String measure(double? value, String unit) =>
      value == null ? strings.unknown : value.toStringAsFixed(1) + unit;

  String boolLabel(bool? value, String yes, String no) => value == null
      ? strings.unknown
      : value
      ? yes
      : no;
}
