import 'package:flutter_test/flutter_test.dart';
import 'package:sharkduck/app_strings.dart';
import 'package:sharkduck/robot_api.dart';

void main() {
  test(
    'system language selects Chinese or English with an English fallback',
    () {
      expect(AppLanguage.fromSystemLanguage('zh'), AppLanguage.zh);
      expect(AppLanguage.fromSystemLanguage('en'), AppLanguage.en);
      expect(AppLanguage.fromSystemLanguage('fr'), AppLanguage.en);
      expect(AppLanguage.fromSystemLanguage(''), AppLanguage.en);
    },
  );

  test(
    'endpoint validation translates failures without changing the endpoint',
    () {
      const english = AppStrings(AppLanguage.en);
      for (final (input, zh, en) in [
        (
          'public.example.com',
          '请输入机器人局域网 IPv4 地址',
          'Enter the robot’s LAN IPv4 address',
        ),
        ('192.168.1.50:0', '端口范围为 1–65535', 'Port must be between 1 and 65535'),
      ]) {
        expect(
          () => RobotEndpoint.parse(input),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              zh,
            ),
          ),
        );
        expect(
          () => RobotEndpoint.parse(input, strings: english),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              en,
            ),
          ),
        );
      }
      const valid = '192.168.1.50:8091';
      expect(
        RobotEndpoint.parse(valid, strings: english),
        RobotEndpoint.parse(valid),
      );
    },
  );

  test('manual LAN input rejects credentials, query strings and paths', () {
    for (final raw in [
      'http://username:marker@192.168.1.50',
      'http://192.168.1.50?session=marker',
      'http://192.168.1.50/api/mobile/status',
      'https://192.168.1.50',
    ]) {
      expect(() => RobotEndpoint.parse(raw), throwsFormatException);
    }
  });

  test('all connection failure types have distinct localized labels', () {
    const english = AppStrings(AppLanguage.en);
    final labels = <String>{};
    for (final failure in RobotFailure.values) {
      final exception = RobotException(failure);
      expect(exception.label, matches(RegExp(r'[\u4e00-\u9fff]')));
      final translated = exception.localizedLabel(english);
      expect(translated, isNotEmpty);
      expect(translated, isNot(matches(RegExp(r'[\u4e00-\u9fff]'))));
      labels.add(translated);
    }
    expect(labels, hasLength(RobotFailure.values.length));
  });
}
