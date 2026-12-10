import 'package:flutter/material.dart';

import 'dashboard.dart';
import 'discovery.dart';
import 'robot_session.dart';
import 'robot_video.dart';

void main() => runApp(const SharkDuckApp());

class SharkDuckApp extends StatelessWidget {
  const SharkDuckApp({
    super.key,
    this.apiFactory,
    this.discovery,
    this.videoFactory,
  });
  final RobotApiFactory? apiFactory;
  final DeviceDiscovery? discovery;
  final RobotVideo Function()? videoFactory;

  @override
  Widget build(BuildContext context) {
    const cyan = Color(0xff65daf4);
    final scheme =
        ColorScheme.fromSeed(
          seedColor: cyan,
          brightness: Brightness.dark,
        ).copyWith(
          primary: cyan,
          onPrimary: const Color(0xff05232c),
          secondary: const Color(0xffffae73),
          surface: const Color(0xff101e2e),
          onSurface: const Color(0xffe6f4fe),
          outline: const Color(0xff486175),
          error: const Color(0xffffa194),
        );
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'SharkDuck · 鲨鱼鸭',
      theme: ThemeData(
        colorScheme: scheme,
        scaffoldBackgroundColor: const Color(0xff08121e),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: const Color(0xff0b1927),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
      home: Dashboard(
        apiFactory: apiFactory,
        discovery: discovery ?? const AndroidDeviceDiscovery(),
        videoFactory: videoFactory,
      ),
    );
  }
}
