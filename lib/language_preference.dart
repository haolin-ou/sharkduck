import 'dart:io';

import 'package:flutter/services.dart';

enum LanguagePreference { system, zh, en }

abstract interface class LanguagePreferenceStore {
  Future<LanguagePreference> load();
  Future<void> save(LanguagePreference preference);
}

class AndroidLanguagePreferenceStore implements LanguagePreferenceStore {
  const AndroidLanguagePreferenceStore();

  static const _channel = MethodChannel('sharkduck/settings');

  @override
  Future<LanguagePreference> load() async {
    if (!Platform.isAndroid) return LanguagePreference.system;
    final saved = await _channel.invokeMethod<String>('loadLanguage');
    return switch (saved) {
      'zh' => LanguagePreference.zh,
      'en' => LanguagePreference.en,
      _ => LanguagePreference.system,
    };
  }

  @override
  Future<void> save(LanguagePreference preference) async {
    if (Platform.isAndroid) {
      await _channel.invokeMethod<void>('saveLanguage', preference.name);
    }
  }
}
