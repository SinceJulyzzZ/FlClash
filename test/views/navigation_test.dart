import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/views/navigation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('no navigation view carries a global key of its own', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      Builder(
        builder: (value) {
          context = value;
          return const SizedBox();
        },
      ),
    );

    final items = navigation.getItems(openLogs: true, hasProxies: true);

    for (final item in items) {
      expect(item.builder(context).key, isNot(isA<GlobalKey>()));
    }
  });

  List<PageLabel> labelsFor(
    NavigationItemMode mode, {
    bool hasProxies = true,
  }) => [
    for (final item in navigation.getItems(hasProxies: hasProxies))
      if (item.modes.contains(mode)) item.label,
  ];

  test('the desktop sidebar lists minimal proxy destinations', () {
    expect(labelsFor(NavigationItemMode.desktop), [
      PageLabel.dashboard,
      PageLabel.proxies,
      PageLabel.profiles,
      PageLabel.tools,
    ]);
    expect(labelsFor(NavigationItemMode.desktop, hasProxies: false), [
      PageLabel.dashboard,
      PageLabel.profiles,
      PageLabel.tools,
    ]);
  });

  test('mobile bar lists the same minimal destinations', () {
    expect(labelsFor(NavigationItemMode.mobile), [
      PageLabel.dashboard,
      PageLabel.proxies,
      PageLabel.profiles,
      PageLabel.tools,
    ]);
  });
}
