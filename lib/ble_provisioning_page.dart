import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_strings.dart';
import 'ble_provisioning.dart';
import 'discovery.dart';
import 'robot_api.dart';

class BleSetupResult {
  const BleSetupResult(this.identity, this.endpoint);

  final BleRobotIdentity identity;
  final RobotEndpoint endpoint;
}

class BleProvisioningPage extends StatefulWidget {
  const BleProvisioningPage({
    super.key,
    required this.candidate,
    required this.provisioner,
    required this.label,
  });

  final BleRobotCandidate candidate;
  final BleProvisioner provisioner;
  final String label;

  @override
  State<BleProvisioningPage> createState() => _BleProvisioningPageState();
}

class _BleProvisioningPageState extends State<BleProvisioningPage>
    with WidgetsBindingObserver {
  final _pin = TextEditingController();
  final _ssid = TextEditingController();
  final _password = TextEditingController();
  BleProvisioningSession? _link;
  BleRobotIdentity? _identity, _expectedIdentity;
  BleWifiStatus? _status;
  BleWifiNetwork? _selectedNetwork;
  List<BleWifiNetwork>? _networks;
  BleProvisioningFailure? _error;
  String? _pendingSsid;
  bool _consent = false, _busy = false, _joining = false;
  int _generation = 0;

  bool get _canSendSecrets => _link != null && _consent;

  bool get _canJoin {
    if (!_canSendSecrets || _pendingSsid != null || _ssid.text.isEmpty) {
      return false;
    }
    final selected = _selectedNetwork;
    if (selected != null) {
      return selected.supported &&
          (selected.security == 'open' || _password.text.isNotEmpty);
    }
    final matches = (_networks ?? const <BleWifiNetwork>[]).where(
      (network) => network.ssid == _ssid.text,
    );
    if (matches.isEmpty) return true;
    final supported = matches.where((network) => network.supported);
    return supported.isNotEmpty &&
        (_password.text.isNotEmpty ||
            supported.every((network) => network.security == 'open'));
  }

  AppStrings get strings => Localizations.localeOf(context).languageCode == 'zh'
      ? AppStrings.zh
      : AppStrings.en;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_open());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _invalidate();
      setState(() => _error = BleProvisioningFailure.disconnected);
    }
  }

  void _invalidate() {
    ++_generation;
    _busy = false;
    _joining = false;
    _consent = false;
    _link = null;
    _identity = null;
    _status = null;
    _pin.clear();
    _password.clear();
    unawaited(widget.provisioner.cancel().catchError((Object _) {}));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ++_generation;
    unawaited(widget.provisioner.cancel().catchError((Object _) {}));
    _pin.dispose();
    _ssid.dispose();
    _password.dispose();
    super.dispose();
  }

  bool _current(int generation) => mounted && _generation == generation;

  Future<void> _run(
    Future<void> Function(int generation) action, {
    bool joining = false,
  }) async {
    if (_busy) return;
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _joining = joining;
      _error = null;
    });
    try {
      await action(generation);
    } on BleProvisioningException catch (error) {
      if (!_current(generation)) return;
      if (error.kind == BleProvisioningFailure.disconnected ||
          error.kind == BleProvisioningFailure.invalidResponse ||
          error.kind == BleProvisioningFailure.timedOut ||
          error.kind == BleProvisioningFailure.identityMismatch ||
          (error.kind == BleProvisioningFailure.wrongPin &&
              error.attemptsRemaining == 0)) {
        _invalidate();
        setState(() => _error = error.kind);
      } else {
        if (error.kind == BleProvisioningFailure.badKey ||
            error.kind == BleProvisioningFailure.networkNotFound ||
            error.kind == BleProvisioningFailure.unsupportedNetwork ||
            error.kind == BleProvisioningFailure.joinFailed ||
            error.kind == BleProvisioningFailure.joinTimedOut) {
          _pendingSsid = null;
        }
        setState(() => _error = error.kind);
      }
    } catch (_) {
      if (!_current(generation)) return;
      _invalidate();
      setState(() => _error = BleProvisioningFailure.unavailable);
    } finally {
      if (_current(generation)) {
        setState(() {
          _busy = false;
          _joining = false;
        });
      }
    }
  }

  Future<void> _open() => _run((generation) async {
    final link = await widget.provisioner.open(widget.candidate);
    if (!_current(generation)) {
      await link.close();
      return;
    }
    _link = link;
  });

  Future<void> _authenticate() => _run((generation) async {
    final link = _link;
    if (link == null || !_canSendSecrets) return;
    final pin = _pin.text;
    _pin.clear();
    final identity = await link.authenticate(pin);
    if (!_current(generation)) return;
    final expected = _expectedIdentity;
    if (expected != null && !expected.matches(identity)) {
      throw const BleProvisioningException(
        BleProvisioningFailure.identityMismatch,
      );
    }
    _identity = identity;
    _expectedIdentity = identity;
    final status = await link.wifiStatus();
    if (_current(generation)) await _receiveStatus(generation, status);
  });

  Future<void> _scanWifi() => _run((generation) async {
    final link = _link;
    if (link == null) return;
    final networks = await link.scanNetworks();
    if (_current(generation)) {
      _networks = networks;
      _selectedNetwork = null;
    }
  });

  Future<void> _join() => _run((generation) async {
    final link = _link;
    if (link == null || !_canJoin) return;
    final ssid = _ssid.text;
    final password = _selectedNetwork?.security == 'open' ? '' : _password.text;
    _password.clear();
    _status = null;
    _pendingSsid = ssid;
    var status = await link.joinNetwork(
      ssid,
      password.isEmpty ? null : password,
    );
    // Some firmware reports a pending join. Never resend credentials.
    for (var i = 0; i < 6 && status.state == 'connecting'; i++) {
      if (!_current(generation)) return;
      await Future<void>.delayed(const Duration(seconds: 1));
      if (!_current(generation)) return;
      status = await link.wifiStatus();
    }
    if (_current(generation)) await _receiveStatus(generation, status);
  }, joining: true);

  Future<void> _abandonJoin() => _run((generation) async {
    final link = _link;
    if (link == null || _pendingSsid == null) return;
    final status = await link.wifiStatus();
    if (!_current(generation)) return;
    _status = status;
    if (status.state == 'connecting' || status.state == 'unavailable') {
      _error = BleProvisioningFailure.joinStillRunning;
      return;
    }
    _pendingSsid = null;
  });

  Future<void> _checkWifi() => _run((generation) async {
    final link = _link;
    if (link == null) return;
    final status = await link.wifiStatus();
    if (_current(generation)) await _receiveStatus(generation, status);
  });

  Future<void> _receiveStatus(int generation, BleWifiStatus status) async {
    _status = status;
    final pending = _pendingSsid;
    if (pending != null &&
        status.state == 'connected' &&
        status.ssid == pending &&
        status.endpoint != null) {
      await _connect(generation, status.endpoint!);
    }
  }

  Future<void> _connect(int generation, RobotEndpoint endpoint) async {
    final identity = _identity;
    if (identity == null || !_current(generation)) return;
    await _link?.close();
    if (mounted && _generation == generation) {
      Navigator.of(context).pop(BleSetupResult(identity, endpoint));
    }
  }

  String _failure(BleProvisioningFailure error) => switch (error) {
    BleProvisioningFailure.permission => strings.bluetoothPermissionDenied,
    BleProvisioningFailure.disabled => strings.bluetoothDisabled,
    BleProvisioningFailure.disconnected => strings.bleBluetoothLost,
    BleProvisioningFailure.timedOut => strings.bleBluetoothTimeout,
    BleProvisioningFailure.identityMismatch => strings.bleIdentityMismatch,
    BleProvisioningFailure.unsupported => strings.bleUnsupported,
    BleProvisioningFailure.wrongPin => strings.blePinRejected,
    BleProvisioningFailure.unsupportedNetwork => strings.bleNetworkUnsupported,
    BleProvisioningFailure.badKey => strings.bleWifiBadKey,
    BleProvisioningFailure.joinTimedOut => strings.bleJoinTimedOut,
    BleProvisioningFailure.joinStillRunning => strings.bleJoinStillRunning,
    BleProvisioningFailure.networkNotFound => strings.bleWifiNotFound,
    BleProvisioningFailure.noAddress => strings.bleNoAddress,
    _ => strings.bleSetupFailed,
  };

  @override
  Widget build(BuildContext context) {
    final identity = _identity;
    final link = _link;
    final pending = _pendingSsid;
    final status = _status;
    final linked = status?.endpoint != null;
    return PopScope<BleSetupResult>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _invalidate();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(strings.bleSetup),
          leading: IconButton(
            key: const Key('ble-cancel'),
            tooltip: strings.cancel,
            onPressed: () {
              _invalidate();
              Navigator.of(context).pop();
            },
            icon: const Icon(Icons.close),
          ),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.all(16),
                children: [
                  Text(
                    identity != null && !AppStrings.technicalName(identity.name)
                        ? identity.name
                        : widget.label,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  if (_busy) ...[
                    const SizedBox(height: 8),
                    const LinearProgressIndicator(),
                    Text(_joining ? strings.bleJoinWait : strings.bleWorking),
                  ],
                  if (_error case final error?)
                    Text(
                      _failure(error),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  if (pending != null && !_busy) Text(strings.bleVerifyWifi),
                  if (link == null && !_busy)
                    FilledButton(
                      key: const Key('ble-reconnect'),
                      onPressed: _open,
                      child: Text(strings.bleReconnect),
                    ),
                  if (link != null)
                    CheckboxListTile(
                      key: const Key('ble-cleartext-consent'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(strings.bleConsent),
                      subtitle: Text(strings.bleUnencrypted),
                      value: _consent,
                      onChanged: _busy
                          ? null
                          : (value) =>
                                setState(() => _consent = value ?? false),
                    ),
                  if (link != null && identity == null) ...[
                    TextField(
                      controller: _pin,
                      key: const Key('ble-pin'),
                      enabled: !_busy,
                      obscureText: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      enableIMEPersonalizedLearning: false,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(6),
                      ],
                      decoration: InputDecoration(labelText: strings.blePin),
                      onChanged: (_) => setState(() {}),
                    ),
                    Wrap(
                      spacing: 8,
                      children: [
                        TextButton(
                          key: const Key('ble-factory-pin'),
                          onPressed: _busy
                              ? null
                              : () => setState(() => _pin.text = '000000'),
                          child: Text(strings.bleFactoryPin),
                        ),
                        FilledButton(
                          key: const Key('ble-authenticate'),
                          onPressed:
                              _busy || !_canSendSecrets || _pin.text.length != 6
                              ? null
                              : _authenticate,
                          child: Text(strings.bleAuthenticate),
                        ),
                      ],
                    ),
                  ],
                  if (link != null && identity != null) ...[
                    if (status?.ssid case final ssid?) Text(ssid),
                    if (linked && pending == null)
                      FilledButton(
                        key: const Key('ble-connect-current'),
                        onPressed: _busy
                            ? null
                            : () => _run(
                                (generation) =>
                                    _connect(generation, status!.endpoint!),
                              ),
                        child: Text(strings.bleConnectCurrent),
                      ),
                    if (pending != null) ...[
                      OutlinedButton(
                        key: const Key('ble-check-wifi'),
                        onPressed: _busy ? null : _checkWifi,
                        child: Text(strings.bleCheckWifi),
                      ),
                      TextButton(
                        key: const Key('ble-abandon-join'),
                        onPressed: _busy ? null : _abandonJoin,
                        child: Text(strings.bleAbandonJoin),
                      ),
                    ] else
                      ..._wifiFields(),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _wifiFields() {
    final networks = _networks;
    return [
      const SizedBox(height: 8),
      Text(
        strings.bleChooseWifi,
        style: Theme.of(context).textTheme.titleMedium,
      ),
      ExpansionTile(
        key: const Key('ble-hotspot-help'),
        tilePadding: EdgeInsets.zero,
        leading: const Icon(Icons.wifi_tethering),
        title: Text(strings.changeDuckWifi),
        children: [Text(strings.hotspotHelp)],
      ),
      OutlinedButton(
        key: const Key('ble-wifi-scan'),
        onPressed: _busy ? null : _scanWifi,
        child: Text(strings.bleWifiScan),
      ),
      if (networks != null && networks.isEmpty) Text(strings.bleNoWifi),
      if (networks != null)
        for (final network in networks)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(network.ssid),
            subtitle: Text(
              network.supported
                  ? network.security
                  : strings.bleUnsupportedChoice,
            ),
            selected: identical(network, _selectedNetwork),
            enabled: !_busy && network.supported,
            onTap: () => setState(() {
              _selectedNetwork = network;
              _ssid.text = network.ssid;
              _password.clear();
            }),
          ),
      TextField(
        controller: _ssid,
        key: const Key('ble-wifi-ssid'),
        enabled: !_busy,
        decoration: InputDecoration(labelText: strings.bleWifiSsid),
        onChanged: (_) => setState(() => _selectedNetwork = null),
      ),
      const SizedBox(height: 8),
      if (_selectedNetwork?.security != 'open')
        TextField(
          controller: _password,
          key: const Key('ble-wifi-password'),
          enabled: !_busy,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          decoration: InputDecoration(
            labelText: strings.bleWifiPassword,
            helperText: _selectedNetwork == null
                ? strings.bleOpenNetwork
                : null,
            helperMaxLines: 2,
          ),
          onChanged: (_) => setState(() {}),
        ),
      const SizedBox(height: 8),
      Text(strings.bleProfileReplacement),
      FilledButton(
        key: const Key('ble-wifi-join'),
        onPressed: _busy || !_canJoin ? null : _join,
        child: Text(strings.bleWifiJoin),
      ),
    ];
  }
}
