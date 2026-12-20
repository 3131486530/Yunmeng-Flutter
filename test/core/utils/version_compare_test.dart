import 'package:flutter_test/flutter_test.dart';
import 'package:yunmeng/core/services/update_service.dart';

void main() {
  group('UpdateService.compareVersion', () {
    test('按段的数值比较而不是按字符串比较', () {
      expect(
        UpdateService.compareVersion('1.2.0', '1.10.0'),
        lessThan(0),
      );
      expect(
        UpdateService.compareVersion('1.10.0', '1.2.0'),
        greaterThan(0),
      );
    });

    test('主版本与次版本优先于修订号', () {
      expect(
        UpdateService.compareVersion('5.4', '5.3.99'),
        greaterThan(0),
      );
      expect(
        UpdateService.compareVersion('6.0.0', '5.99.99'),
        greaterThan(0),
      );
    });

    test('修订号决定最后的大小关系', () {
      expect(
        UpdateService.compareVersion('5.3.0', '5.3.1'),
        lessThan(0),
      );
      expect(
        UpdateService.compareVersion('5.3.1', '5.3.0'),
        greaterThan(0),
      );
    });

    test('相同版本相等', () {
      expect(UpdateService.compareVersion('5.3.1', '5.3.1'), equals(0));
    });
  });
}
