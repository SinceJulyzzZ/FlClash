import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/dashboard/layout.dart';
import 'package:fl_clash/views/dashboard/widgets/profiles.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/host_scaffold.dart';
import '../../helpers/test_app.dart';
import '../../helpers/test_profiles.dart';

const _gib = 1024 * 1024 * 1024;

Profile _profile(int id, {SubscriptionInfo? info, DateTime? updatedAt}) =>
    Profile(
      id: id,
      label: 'P$id',
      url: 'https://example.com/$id.yaml',
      autoUpdateDuration: Duration.zero,
      subscriptionInfo: info,
      lastUpdateDate: updatedAt,
    );

void main() {
  late ProviderContainer container;

  setUp(() {
    container = ProviderContainer(
      overrides: [profilesProvider.overrideWith(TestProfiles.new)],
    );
    globalState.container = container;
  });

  tearDown(() => container.dispose());

  void setUpProfiles(List<Profile> profiles, {int? currentId}) {
    (container.read(profilesProvider.notifier) as TestProfiles).replace(
      profiles,
    );
    container.read(currentProfileIdProvider.notifier).value =
        currentId ?? profiles.firstOrNull?.id;
  }

  Future<void> pumpCard(
    WidgetTester tester, {
    DashboardDensity density = DashboardDensity.standard,
  }) async {
    const size = Size(480, 600);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    container.read(viewSizeProvider.notifier).value = size;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TestApp(
          child: HostScaffold(
            body: DashboardDensityScope(
              density: density,
              scale: 1,
              child: const Center(
                child: SizedBox(width: 360, child: ProfilesCard()),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('offers to add a profile without profiles', (tester) async {
    await pumpCard(tester);

    expect(find.text('Add profile'), findsOneWidget);
  });

  testWidgets('shows the current profile, its usage and expiry', (
    tester,
  ) async {
    final expiry =
        DateTime.now().add(const Duration(days: 12)).millisecondsSinceEpoch ~/
        1000;
    setUpProfiles([
      _profile(
        1,
        info: SubscriptionInfo(
          upload: 12 * _gib,
          download: 30 * _gib,
          total: 100 * _gib,
          expire: expiry,
        ),
        updatedAt: DateTime.now().subtract(const Duration(hours: 2)),
      ),
    ]);
    await pumpCard(tester);

    expect(find.text('P1'), findsOneWidget);
    expect(find.textContaining('42'), findsWidgets);
    expect(find.textContaining('100'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping the card navigates to the profiles page', (
    tester,
  ) async {
    setUpProfiles([_profile(1)]);
    await pumpCard(tester);

    await tester.tap(find.text('P1'));
    await tester.pumpAndSettle();

    expect(container.read(currentPageLabelProvider), PageLabel.profiles);
  });
}
