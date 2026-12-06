import 'package:flutter_test/flutter_test.dart';
import 'package:make4k/app_version.dart';

void main() {
  test('versionName drops the build number', () {
    expect(versionName('1.2.0+3'), '1.2.0');
    expect(versionName('1.2.0'), '1.2.0');
    expect(versionName(''), '');
  });

  test('versionLabel names the app and falls back when unknown', () {
    expect(versionLabel('1.2.0+3'), 'Make4K 1.2.0');
    expect(versionLabel(''), 'Make4K');
    expect(versionLabel('  '), 'Make4K');
  });

  test('versionDetails adds the build number when there is one', () {
    expect(versionDetails('1.2.0+3'), '1.2.0 (build 3)');
    expect(versionDetails('1.2.0+0'), '1.2.0');
    expect(versionDetails('1.2.0'), '1.2.0');
    expect(versionDetails(''), 'unknown version');
  });
}
