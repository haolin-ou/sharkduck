import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'app_strings.dart';
import 'ble_provisioning.dart';
import 'ble_provisioning_platform.dart';
import 'dashboard.dart';
import 'dashboard_theme.dart';
import 'discovery.dart';
import 'language_preference.dart';
import 'recent_device.dart';
import 'robot_session.dart';
import 'robot_video.dart';

void main() => runApp(const SharkDuckApp());

class SharkDuckApp extends StatefulWidget {
  const SharkDuckApp({
    super.key,
    this.apiFactory,
    this.discovery,
    this.recentDeviceStore,
    this.videoFactory,
    this.bleProvisioner,
    this.language,
    this.languagePreferenceStore = const AndroidLanguagePreferenceStore(),
  });

  final RobotApiFactory? apiFactory;
  final DeviceDiscovery? discovery;
  final RecentDeviceStore? recentDeviceStore;
  final RobotVideo Function()? videoFactory;
  final AppLanguage? language;
  final BleProvisioner? bleProvisioner;
  final LanguagePreferenceStore languagePreferenceStore;

  @override
  State<SharkDuckApp> createState() => _SharkDuckAppState();
}

class _SharkDuckAppState extends State<SharkDuckApp>
    with WidgetsBindingObserver {
  late final _defaultBle = RpcBleProvisioner(AndroidBleProvisioningTransport());
  LanguagePreference _preference = LanguagePreference.system;
  bool _languageSelected = false;
  Future<void> _languageWrites = Future<void>.value();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.language == null) unawaited(_loadLanguage());
  }

  Future<void> _loadLanguage() async {
    try {
      final stored = await widget.languagePreferenceStore.load();
      if (!mounted || _languageSelected || stored == _preference) return;
      setState(() => _preference = stored);
    } catch (_) {
      // If preferences cannot be read, start in the system language.
    }
  }

  Future<void> _selectLanguage(LanguagePreference preference) {
    _languageSelected = true;
    if (preference != _preference) setState(() => _preference = preference);
    final store = widget.languagePreferenceStore;
    final write = _languageWrites.then((_) => store.save(preference));
    _languageWrites = write.then<void>((_) {}, onError: (Object _) {});
    return write;
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    if (widget.language == null && _preference == LanguagePreference.system) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final language =
        widget.language ??
        switch (_preference) {
          LanguagePreference.system => AppLanguage.fromSystemLanguage(
            WidgetsBinding.instance.platformDispatcher.locale.languageCode,
          ),
          LanguagePreference.zh => AppLanguage.zh,
          LanguagePreference.en => AppLanguage.en,
        };
    final strings = language == AppLanguage.zh ? AppStrings.zh : AppStrings.en;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: strings.appTitle,
      locale: Locale(language.code),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: sharkDuckTheme(),
      home: Dashboard(
        apiFactory: widget.apiFactory,
        strings: strings,
        discovery: widget.discovery ?? const AndroidDeviceDiscovery(),
        recentDeviceStore:
            widget.recentDeviceStore ?? const AndroidRecentDeviceStore(),
        videoFactory: widget.videoFactory,
        bleProvisioner: widget.bleProvisioner ?? _defaultBle,
        languagePreference: _preference,
        onSelectLanguage: widget.language == null ? _selectLanguage : null,
      ),
    );
  }
}
