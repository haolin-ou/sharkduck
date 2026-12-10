import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'app_strings.dart';
import 'dashboard.dart';
import 'dashboard_theme.dart';
import 'discovery.dart';
import 'recent_device.dart';
import 'robot_session.dart';
import 'robot_video.dart';

void main() => runApp(const SharkDuckApp());

class SharkDuckApp extends StatelessWidget {
  const SharkDuckApp({
    super.key,
    this.apiFactory,
    this.discovery,
    this.recentDeviceStore,
    this.videoFactory,
    this.language,
  });
  final RobotApiFactory? apiFactory;
  final DeviceDiscovery? discovery;
  final RecentDeviceStore? recentDeviceStore;
  final RobotVideo Function()? videoFactory;
  final AppLanguage? language;

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings(language ?? AppLanguage.fromFlavor(appFlavor));
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: strings.appTitle,
      locale: Locale(strings.language.code),
      supportedLocales: const [Locale('zh'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: sharkDuckTheme(),
      home: Dashboard(
        apiFactory: apiFactory,
        strings: strings,
        discovery: discovery ?? const AndroidDeviceDiscovery(),
        recentDeviceStore:
            recentDeviceStore ?? const AndroidRecentDeviceStore(),
        videoFactory: videoFactory,
      ),
    );
  }
}
