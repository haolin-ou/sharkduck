part of 'dashboard.dart';

extension _DashboardPanels on _DashboardState {
  Widget drive(bool wide) {
    final panels = wide
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 11, child: camera()),
              const SizedBox(width: 12),
              Expanded(flex: 10, child: controls()),
            ],
          )
        : Column(children: [camera(), const SizedBox(height: 12), controls()]);
    return Column(children: [connection(), const SizedBox(height: 12), panels]);
  }

  Widget connection() {
    final busy =
        session.state == RobotConnectionState.connecting ||
        session.state == RobotConnectionState.reconnecting;
    final label = switch (session.state) {
      RobotConnectionState.disconnected => '连接鸭鸭',
      RobotConnectionState.connecting => '正在连接',
      RobotConnectionState.connected =>
        session.status?.online == true ? '机器人在线' : 'Zero 已连接',
      RobotConnectionState.reconnecting => '正在重新连接',
      RobotConnectionState.suspended => '连接已暂停',
      RobotConnectionState.failed => session.feedback ?? '连接失败',
    };
    return panel(
      label,
      Icons.lan_outlined,
      trailing: connected
          ? OutlinedButton(
              onPressed: session.disconnect,
              child: const Text('断开'),
            )
          : busy
          ? TextButton(
              onPressed: session.cancelConnect,
              child: const Text('取消'),
            )
          : null,
      body: connected
          ? Wrap(
              spacing: 12,
              runSpacing: 6,
              children: [
                if (session.hello?.hostname != null)
                  Text(session.hello!.hostname),
                if (session.endpoint != null)
                  Text(
                    session.endpoint.toString(),
                    style: TextStyle(color: palette.primary),
                  ),
                Text(authorityText()),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: address,
                  key: const Key('robot-address'),
                  enabled: !busy,
                  onSubmitted: (_) => connect(),
                  textInputAction: TextInputAction.go,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: '局域网 IP',
                    hintText: '例如 192.168.1.86',
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: busy ? null : connect,
                      icon: const Icon(Icons.link),
                      label: const Text('连接'),
                    ),
                    OutlinedButton.icon(
                      onPressed: busy ? null : scan,
                      icon: const Icon(Icons.bluetooth_searching),
                      label: Text(scanning ? '取消搜索' : '搜索附近鸭鸭'),
                    ),
                  ],
                ),
                if (busy || scanning)
                  const Padding(
                    padding: EdgeInsets.only(top: 10),
                    child: LinearProgressIndicator(),
                  ),
                if (setupMessage != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(setupMessage!),
                  ),
                for (final candidate in candidates)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.bluetooth_connected),
                    title: Text(candidate.host),
                    trailing: const Icon(Icons.chevron_right),
                    enabled: !busy,
                    onTap: () => connect(candidate),
                  ),
              ],
            ),
    );
  }

  Widget camera() {
    final phase = video.phase;
    final running = phase == VideoPhase.connecting || phase == VideoPhase.live;
    final label = switch (phase) {
      VideoPhase.idle => '视频待机',
      VideoPhase.connecting => '正在等待画面',
      VideoPhase.live => '实时画面',
      VideoPhase.failed => '视频已断开',
    };
    return panel(
      '摄像头',
      Icons.videocam_outlined,
      body: Column(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(13),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: ColoredBox(
                color: const Color(0xff081621),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    video.view(),
                    if (phase != VideoPhase.live)
                      Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (phase == VideoPhase.connecting)
                              const CircularProgressIndicator()
                            else
                              Icon(
                                Icons.videocam_outlined,
                                size: 32,
                                color: palette.outline,
                              ),
                            const SizedBox(height: 8),
                            Text(label),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (video.message != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                video.message!,
                style: TextStyle(color: palette.error),
              ),
            ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: connected ? videoToggle : null,
                  icon: Icon(
                    running ? Icons.videocam_off_outlined : Icons.play_arrow,
                  ),
                  label: Text(
                    running
                        ? '关闭视频'
                        : phase == VideoPhase.failed
                        ? '重试视频'
                        : '打开视频',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                tooltip: '旋转视频 90°',
                onPressed: running ? video.rotate : null,
                icon: const Icon(Icons.rotate_right),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget controls() {
    final ready = session.canDrive;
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
      (true, 'off', _, _, _) => '舵机已卸力',
      (true, 'on', true, true, false) => '站立控制就绪',
      (true, 'on', true, false, false) => 'HOME 已确认',
      (true, _, _, _, true) => '鸭鸭已坐下',
      _ => '等待姿态回读',
    };
    final reason = switch (session.authority) {
      ControlAuthority.physical => '实体手柄已接管',
      ControlAuthority.other => '另一会话正在控制',
      ControlAuthority.unavailable
          when connected && !session.capabilities.timedInput =>
        '连接了原版 V340。安装 Zero 适配后可操控。',
      ControlAuthority.unavailable when connected => '等待最新设备状态',
      ControlAuthority.unavailable => '连接鸭鸭后才能操控',
      _ when !ready => '完成准备与站立后启用摇杆',
      _ => head ? '左摇杆俯仰与转头' : '左摇杆平移 · 右摇杆转向',
    };
    return Focus(
      focusNode: driveFocus,
      onKeyEvent: driveKey,
      onFocusChange: (focused) {
        if (!focused && held.isNotEmpty) stop();
      },
      child: panel(
        '动作与摇杆',
        Icons.gamepad_outlined,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonal(
                  onPressed: session.canPerform(RobotCommand.prepareHome)
                      ? () => runCommand(RobotCommand.prepareHome)
                      : null,
                  child: const Text('上电准备'),
                ),
                FilledButton(
                  onPressed: session.canPerform(RobotCommand.stand)
                      ? () => runCommand(RobotCommand.stand)
                      : null,
                  child: const Text('站立'),
                ),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: palette.secondary,
                  ),
                  onPressed: session.canPerform(RobotCommand.relax)
                      ? () => runCommand(RobotCommand.relax)
                      : null,
                  child: const Text('卸力'),
                ),
                OutlinedButton(
                  onPressed: session.canRunSkills && skill != null
                      ? () => session.playSkill(skill)
                      : null,
                  child: Text(status?.sitting == true ? '起身' : '坐下'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(posture, style: const TextStyle(fontWeight: FontWeight.w600)),
            Text(reason, style: TextStyle(color: palette.onSurfaceVariant)),
            if (session.feedback != null && connected) Text(session.feedback!),
            if (session.releaseConfirmation == ReleaseConfirmation.unknown)
              const Text('输入已回中，设备释放回执待确认。'),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final next in const [false, true])
                  ChoiceChip(
                    label: Text(next ? '头部' : '行走'),
                    selected: head == next,
                    onSelected: (_) {
                      stop();
                      head = next;
                      refreshView();
                    },
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TouchStick(
                    key: ValueKey('left-$resetVersion'),
                    label: head ? '俯仰 / 摇头' : '前后 / 平移',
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
                    label: head ? '颈部 / 侧倾' : '左转 / 右转',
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
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: ready
                      ? () => session.pulse(
                          InputFrame(rt: 1, mode: head ? 'head' : 'drive'),
                        )
                      : null,
                  icon: const Icon(Icons.volume_up_outlined),
                  label: const Text('短叫'),
                ),
                HoldSound(
                  key: ValueKey('voice-$resetVersion'),
                  enabled: ready,
                  onChange: (active) {
                    if (currentInput != session.inputResetVersion) return;
                    longCall = active;
                    input();
                  },
                  onCancel: stop,
                ),
              ],
            ),
            if (session.skills.any(
              (item) => item != 'sit_toggle' && item != 'sitstand',
            ))
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 8),
                title: const Text('设备动作'),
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
                          onPressed: session.canRunSkills
                              ? () => session.playSkill(item)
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

  String skillName(String id) =>
      const {
        'play_dead': '装死',
        'ground_pick': '低头捡取',
        'roulade': '前滚翻',
        'kick_left': '左脚踢',
        'kick_right': '右脚踢',
        'roller_stand': '滑轮站立',
        'getup': '起身动作',
      }[id] ??
      id;

  Widget telemetry() {
    final data = session.status;
    final fresh = session.telemetryFresh && data?.online == true;
    final jointsFresh = fresh && session.jointTelemetryFresh;
    final body = switch (telemetryPage) {
      1 =>
        data == null || data.joints.isEmpty
            ? const Text('当前设备未提供实测关节数据。')
            : Column(
                children: [
                  for (final joint in data.joints)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(joint.name),
                      subtitle: Text('关节 ${joint.id}'),
                      trailing: Text(
                        jointsFresh ? measure(joint.angleDegrees, '°') : '已过期',
                      ),
                    ),
                ],
              ),
      2 => grid({
        '横滚': jointsFresh ? measure(data?.rollDegrees, '°') : '等待新样本',
        '俯仰': jointsFresh ? measure(data?.pitchDegrees, '°') : '等待新样本',
        '归位': jointsFresh ? boolLabel(data?.homed, '已归位', '未归位') : '未知',
        '坐姿': jointsFresh ? boolLabel(data?.sitting, '坐姿', '非坐姿') : '未知',
        '策略': jointsFresh ? boolLabel(data?.policyEnabled, '已启用', '停用') : '未知',
        '扭矩': jointsFresh && data?.torqueState == 'on'
            ? '使能'
            : jointsFresh && data?.torqueState == 'off'
            ? '卸力'
            : '未知',
      }),
      _ => grid({
        '电池': fresh && data?.servoSampleFresh == true
            ? measure(data?.batteryVolts, ' V')
            : '未知',
        '主控温度': fresh ? measure(data?.cpuTemperature, ' °C') : '未知',
        '舵机最高温': fresh && data?.servoSampleFresh == true
            ? measure(data?.hottestServo, ' °C')
            : '未知',
        '舵机在线': fresh && data?.servoOnline != null && data?.servoTotal != null
            ? '${data!.servoOnline} / ${data.servoTotal}'
            : '未知',
        'IMU': fresh ? boolLabel(data?.imuReady, '就绪', '未就绪') : '未知',
        '设备状态': fresh
            ? '${data?.mode ?? '未知'} · ${data?.phase ?? '未知'}'
            : '等待新样本',
      }),
    };
    return panel(
      '遥测',
      Icons.monitor_heart_outlined,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SegmentedButton<int>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 0, label: Text('运行')),
              ButtonSegment(value: 1, label: Text('关节')),
              ButtonSegment(value: 2, label: Text('姿态')),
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
                  color: const Color(0xff0b1927),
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
    '诊断',
    Icons.article_outlined,
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SelectableText(session.sanitizedDiagnostics()),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: () async {
            await Clipboard.setData(
              ClipboardData(text: session.sanitizedDiagnostics()),
            );
            if (mounted) {
              ScaffoldMessenger.of(context)
                  .showSnackBar(const SnackBar(content: Text('已复制诊断摘要')));
            }
          },
          icon: const Icon(Icons.copy),
          label: const Text('复制摘要'),
        ),
      ],
    ),
  );

  Widget panel(
    String title,
    IconData icon, {
    Widget? trailing,
    required Widget body,
  }) => DecoratedBox(
    decoration: BoxDecoration(
      color: palette.surface,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: const Color(0xff223b50)),
    ),
    child: Padding(
      padding: const EdgeInsets.all(13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 20, color: palette.primary),
              const SizedBox(width: 9),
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
          const SizedBox(height: 10),
          body,
        ],
      ),
    ),
  );

  String authorityText() => switch (session.authority) {
    ControlAuthority.available => '可领取控制',
    ControlAuthority.local => '本机正在控制',
    ControlAuthority.physical => '实体手柄优先',
    ControlAuthority.other => '另一会话正在控制',
    ControlAuthority.unavailable => '控制未就绪',
  };

  String measure(double? value, String unit) =>
      value == null ? '未知' : value.toStringAsFixed(1) + unit;

  String boolLabel(bool? value, String yes, String no) => value == null
      ? '未知'
      : value
      ? yes
      : no;
}
