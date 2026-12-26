import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/providers/core.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:fl_clash/providers/state.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' show join;
import 'package:riverpod/misc.dart' show Override, ProviderException;
import 'package:riverpod/riverpod.dart';
import 'package:yaml/yaml.dart';

import '../core/desktop/fakes.dart' show FakeProcessLease;
import '../helpers/app_paths.dart';
import '../helpers/core_compose.dart';
import '../helpers/core_mocks.dart';
import '../helpers/preferences.dart';
import '../helpers/test_profiles.dart';

// restoreFile checks the file system before it refreshes, so its
// failure tests need appPath to resolve to a real, writable directory.
class _ListenerHandoffFailureSetupAction extends SetupAction {
  final List<bool> coreRunningCalls = [];

  @override
  Future<void> setListening(bool running) async {
    coreRunningCalls.add(running);
    if (running) {
      throw StateError('listener handoff failed');
    }
  }
}

class _ListeningSetupAction extends SetupAction {
  final List<bool> listening = [];
  StateError? handoffFailure;

  @override
  Future<void> setListening(bool running) async {
    listening.add(running);
    if (handoffFailure case final failure? when running) throw failure;
  }
}

class _MessageFailureSetupAction extends SetupAction {
  final List<bool> coreRunningCalls = [];

  @override
  Future<void> setListening(bool running) async {
    coreRunningCalls.add(running);
  }
}

class _UnflooredDebounceSetupAction extends SetupAction {
  @override
  Duration get minApplyDebounce => Duration.zero;
}

class _CappedDebounceSetupAction extends _UnflooredDebounceSetupAction {
  @override
  Duration get maxApplyDebounce => const Duration(milliseconds: 300);
}

class TestCommonAction extends CommonAction {
  var trafficFeed = TrafficFeed.off;

  @override
  void setTrafficFeed(TrafficFeed feed) {
    trafficFeed = feed;
  }
}

class TestSetupAction extends SetupAction {
  final List<bool> coreRunningCalls = [];

  final List<Completer<void>> pendingCoreCalls = [];
  int trafficResets = 0;
  int applyProfileCalls = 0;
  final List<bool> appliedForce = [];
  Completer<void>? profileGate;
  Completer<void>? afterPreload;
  bool blockCoreCalls = false;
  Error? coreRunningError;
  Exception? coreRunningException;
  Error? applyError;
  final Set<bool> unansweredCoreCalls = {};
  int authorizeCalls = 0;
  AuthorizeCode authorizeResult = AuthorizeCode.none;
  bool desktop = true;
  DateTime? serviceStart;
  Completer<DateTime?>? serviceRead;

  @override
  bool get tunNeedsAuthorization => desktop;

  @override
  Future<int?> restoreService(bool autoRun) async {
    return (await (serviceRead?.future ?? Future.value(serviceStart)))
            ?.millisecondsSinceEpoch ??
        (autoRun ? 0 : null);
  }

  @override
  Duration get minApplyDebounce => const Duration(milliseconds: 100);

  @override
  Future<AuthorizeCode> authorizeCore() async {
    authorizeCalls++;
    return authorizeResult;
  }

  @override
  Future<void> setListening(bool running) async {
    coreRunningCalls.add(running);
    if (blockCoreCalls) {
      final gate = Completer<void>();
      pendingCoreCalls.add(gate);
      await gate.future;
    }
    final error = coreRunningError;
    if (error != null) {
      throw error;
    }
    final exception = coreRunningException;
    if (exception != null) {
      throw exception;
    }
    if (unansweredCoreCalls.contains(running)) {
      throw const CoreMethodException(code: 'core_unavailable', message: '');
    }
  }

  @override
  void resetCoreTraffic() => trafficResets++;

  @override
  Future<SetupResult> runSetup({
    bool silence = false,
    bool force = false,
    Future<void> Function()? preloadInvoke,
    CoreRestart? restart,
  }) async {
    applyProfileCalls++;
    appliedForce.add(force);
    if (profileGate case final gate?) {
      await gate.future;
    }
    if (applyError case final error?) {
      throw error;
    }
    await preloadInvoke?.call();
    if (afterPreload case final gate?) {
      afterPreload = null;
      await gate.future;
      return SetupResult.failed;
    }
    return SetupResult.applied;
  }
}

const defaultVpnOptions = VpnOptions(
  enable: true,
  port: 7890,
  ipv6: false,
  dnsHijacking: false,
  accessControlProps: AccessControlProps(),
  allowBypass: false,
  systemProxy: false,
  bypassDomain: [],
);

class _ScriptedGrantSetupAction extends SetupAction {
  final List<Future<AuthorizeCode> Function()> answers;
  int authorizeCalls = 0;
  bool helperGrants = false;

  _ScriptedGrantSetupAction(this.answers);

  @override
  bool get tunNeedsAuthorization => true;

  @override
  bool get helperGrantsTun => helperGrants;

  bool installed = false;
  DateTime? serviceStart;
  final coreRunningCalls = <bool>[];
  Exception? refusal;

  @override
  bool get helperInstalled => installed;

  @override
  Future<AuthorizeCode> authorizeCore() => answers[authorizeCalls++]();

  @override
  Future<int?> restoreService(bool autoRun) async =>
      serviceStart?.millisecondsSinceEpoch ?? (autoRun ? 0 : null);

  @override
  Future<void> setListening(bool running) async {
    coreRunningCalls.add(running);
    if (refusal case final refusal?) {
      throw refusal;
    }
    serviceStart = running ? DateTime.now() : null;
  }
}

class _StubLifecycleCoreAction extends CoreAction {
  int lifecycleRestarts = 0;
  Completer<void>? startGate;
  Completer<void>? restartGate;
  Completer<void>? initGate;
  CoreLifecycleOutcome outcome = CoreLifecycleOutcome.applied;
  Error? restartError;
  DesktopCoreSession? Function()? onRestart;
  int Function() submit = () => 1;

  @override
  Future<void> initCore() async => initGate?.future;

  @override
  Future<CoreLifecycleResult> startLifecycle() async {
    await startGate?.future;
    return CoreLifecycleResult(
      revision: 1,
      outcome: CoreLifecycleOutcome.applied,
      session: onRestart?.call(),
    );
  }

  @override
  Future<CoreLifecycleResult> restartLifecycle() async {
    lifecycleRestarts++;
    final issued = submit();
    final gate = restartGate;
    restartGate = null;
    await gate?.future;
    if (restartError case final error?) {
      throw error;
    }
    return CoreLifecycleResult(
      revision: issued,
      outcome: outcome,
      session: onRestart?.call(),
    );
  }
}

DesktopCoreSession _session(
  int launchEpoch, {
  CoreProcessOwner owner = CoreProcessOwner.direct,
  Object? helperDemand,
}) => DesktopCoreSession(
  sessionId: 'session-$launchEpoch',
  lease: FakeProcessLease(owner: owner, pid: launchEpoch),
  connectionGeneration: launchEpoch,
  launchEpoch: launchEpoch,
  helperDemand: helperDemand,
);

class _PortRepairSetupAction extends SetupAction {
  int repairs = 0;

  @override
  Future<void> updateConfigDebounce() async => repairs++;
}

ConfigInputs _inputs([
  PatchClashConfig patchConfig = const PatchClashConfig(),
]) => ConfigInputs(
  patchConfig: patchConfig,
  appendSystemDns: false,
  bypassPrivateRoute: true,
  authentication: const AuthenticationProps(),
  tailscale: const Tailscale(),
);

Future<ConfigApplyResult> _applied(MockCoreApi api) => api.applyConfig(
  profile: any(named: 'profile'),
  selection: any(named: 'selection'),
  options: any(named: 'options'),
  host: any(named: 'host'),
  tailscaleInbound: any(named: 'tailscaleInbound'),
  generation: any(named: 'generation'),
);

ProfilePreview _previewed({
  String? digest = 'd',
  List<String> matchRules = const [],
  int proxies = 0,
  int proxyGroups = 0,
  int rules = 0,
}) => ProfilePreview(
  proxies: [
    for (var i = 0; i < proxies; i++) OutboundRef(name: 'p$i', type: 'ss'),
  ],
  proxyGroups: [
    for (var i = 0; i < proxyGroups; i++)
      OutboundRef(name: 'g$i', type: 'select'),
  ],
  matchRules: matchRules,
  rules: rules,
  digest: digest,
);

/// What the patch an apply carried writes over the top-level [key], null where
/// it deletes the key or leaves it alone.
Object? _patchedOf(Invocation call, String key) =>
    (call.namedArguments[#profile] as ComposeProfile).recipe.patch
        .where((entry) => pointerOf(entry.path) == '/$key')
        .lastOrNull
        ?.value;

Map<String, dynamic> _sourceOf(Recipe recipe) =>
    json.decode(json.encode(loadYaml(File(recipe.source).readAsStringSync())))
        as Map<String, dynamic>;

Future<Map<String, dynamic>> _composedSource(Recipe recipe) => composedByCore(
  _sourceOf(recipe),
  recipe.patch,
  inbounds: recipe.inbounds,
  system: recipe.system,
  hostEffects: recipe.hostEffects,
);

/// The recipe the full preview of [setupState] hands the Core.
Future<Recipe> _previewedRecipe(
  ProviderContainer scoped,
  MockCoreApi api,
  SetupState setupState, [
  ConfigInputs? inputs,
]) async {
  final preview = ProviderContainer(
    parent: scoped,
    overrides: [
      setupActionProvider.overrideWith(SetupAction.new),
      setupStateProvider.overrideWith((_, _) => setupState),
      configInputsProvider.overrideWithValue(inputs ?? _inputs()),
    ],
  );
  addTearDown(preview.dispose);
  clearInteractions(api);
  await preview
      .read(setupActionProvider.notifier)
      .getProfileWithId(setupState.profileId ?? 0);
  return verify(
        () => api.previewProfile(captureAny(), document: true),
      ).captured.last
      as Recipe;
}

void _stubPreview(MockCoreApi api) => when(
  () => api.previewProfile(any(), document: any(named: 'document')),
).thenAnswer((_) async => _previewed());

ProxyGroupsDto _listing(String group) => ProxyGroupsDto(
  order: [group, 'GLOBAL'],
  groups: [
    _groupInfo(group, all: const ['HK-01']),
    _groupInfo('GLOBAL', hidden: true, all: [group]),
  ],
  nodes: const [NodeInfo(name: 'HK-01', type: 'ss')],
);

GroupInfo _groupInfo(
  String name, {
  String type = 'Selector',
  bool hidden = false,
  List<String> all = const [],
}) => GroupInfo(
  name: name,
  type: type,
  all: all,
  testUrl: '',
  hidden: hidden,
  icon: '',
  emptyFallback: '',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    registerFallbackValue(const CoreOptionsArg(testUrl: ''));
    registerFallbackValue(const ConfigPatch());
    registerFallbackValue(const ComposeProfile(Recipe(source: '/')));
    registerFallbackValue(const Recipe(source: '/'));
    registerFallbackValue(
      const HostSettings(
        externalController: '',
        secret: '',
        externalControllerCors: ControllerCorsArg(
          allowOrigins: [],
          allowPrivateNetwork: false,
        ),
        hostCredential: '',
      ),
    );
  });

  late TestSetupAction action;
  late ProviderContainer container;

  setUp(() {
    action = TestSetupAction();
    container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(TestProfiles.new),
        setupActionProvider.overrideWith(() => action),
        commonActionProvider.overrideWith(TestCommonAction.new),
        coreHandlerProvider.overrideWithValue(coreMocks().controller),
      ],
    );
    globalState.container = container;
    container.read(setupActionProvider.notifier);
  });

  tearDown(() async {
    action.blockCoreCalls = false;
    action.coreRunningError = null;
    action.coreRunningException = null;
    action.unansweredCoreCalls.clear();
    for (final gate in action.pendingCoreCalls) {
      if (!gate.isCompleted) {
        gate.complete();
      }
    }
    await container.read(setupActionProvider.notifier).setRunning(false);
    container.dispose();
  });

  void markInitialized() {
    container.read(initProvider.notifier).value = true;
  }

  group('setRunning gating', () {
    test('ignores a start request before initialization completes', () async {
      await container.read(setupActionProvider.notifier).setRunning(true);

      expect(action.coreRunningCalls, isEmpty);
      expect(container.read(runTimeProvider), isNull);
    });

    test('an initialize request bypasses the init gate', () async {
      await container
          .read(setupActionProvider.notifier)
          .setRunning(true, initialize: true);

      expect(action.coreRunningCalls, [true]);
      expect(action.applyProfileCalls, 1);
    });

    test(
      'a Developer build runs the profile but never touches the listener',
      () async {
        final scopedAction = TestSetupAction();
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(TestProfiles.new),
            setupActionProvider.overrideWith(() => scopedAction),
            commonActionProvider.overrideWith(TestCommonAction.new),
            isDeveloperBuildProvider.overrideWithValue(true),
          ],
        );
        addTearDown(scoped.dispose);
        globalState.container = scoped;
        scoped.read(setupActionProvider.notifier);

        await scoped
            .read(setupActionProvider.notifier)
            .setRunning(true, initialize: true);

        expect(scopedAction.coreRunningCalls, isEmpty);
        expect(scopedAction.applyProfileCalls, 1);
        expect(scoped.read(isStartProvider), isTrue);

        await scoped.read(setupActionProvider.notifier).setRunning(false);

        expect(scopedAction.coreRunningCalls, isEmpty);
        expect(scoped.read(isStartProvider), isFalse);
      },
    );

    test('starts the core once initialization is done', () async {
      markInitialized();

      await container.read(setupActionProvider.notifier).setRunning(true);

      expect(action.coreRunningCalls, [true]);
      expect(container.read(runTimeProvider), isNotNull);
    });

    test('a stop request is never gated on initialization', () async {
      await container.read(setupActionProvider.notifier).setRunning(false);

      expect(action.coreRunningCalls, [false]);
    });
  });

  group('run failures', () {
    test('a start the core rejects stops reporting a run time', () async {
      markInitialized();
      action.coreRunningError = StateError('start failed');

      await expectLater(
        container.read(setupActionProvider.notifier).setRunning(true),
        throwsStateError,
      );

      expect(container.read(runTimeProvider), isNull);
    });

    test(
      'a stop the core rejects keeps the run time it started with',
      () async {
        markInitialized();
        await container.read(setupActionProvider.notifier).setRunning(true);
        action.coreRunningError = StateError('stop failed');

        await expectLater(
          container.read(setupActionProvider.notifier).setRunning(false),
          throwsStateError,
        );

        expect(container.read(runTimeProvider), isNotNull);
      },
    );

    final unanswered = isA<CoreMethodException>().having(
      (error) => error.code,
      'code',
      'core_unavailable',
    );

    test('a start the core leaves unanswered fails and is undone', () async {
      markInitialized();
      action.unansweredCoreCalls.add(true);

      await expectLater(
        container.read(setupActionProvider.notifier).setRunning(true),
        throwsA(unanswered),
      );

      expect(container.read(isStartProvider), isFalse);
      expect(container.read(runTimeProvider), isNull);
    });

    test('a stop the core leaves unanswered fails but stays stopped', () async {
      markInitialized();
      final setup = container.read(setupActionProvider.notifier);
      await setup.setRunning(true);
      action.unansweredCoreCalls.add(false);

      await expectLater(setup.setRunning(false), throwsA(unanswered));

      expect(container.read(isStartProvider), isFalse);
      expect(container.read(runTimeProvider), isNull);
      expect(action.trafficResets, 1);
    });

    test('a stop whose answer the transport drops stays stopped, and the '
        'lost session after it brings nothing back', () async {
      markInitialized();
      final setup = container.read(setupActionProvider.notifier);
      await setup.setRunning(true);
      action.coreRunningException = const CoreMethodException(
        code: 'transport_disconnected',
        message: 'Core transport disconnected',
      );

      await expectLater(
        setup.setRunning(false),
        throwsA(isA<CoreMethodException>()),
      );
      setup.onCoreLost();

      expect(container.read(isStartProvider), isFalse);
      expect(container.read(runTimeProvider), isNull);
      expect(setup.wantsRunning, isFalse);
    });

    test(
      'an initial start the core leaves unanswered is stopped again',
      () async {
        action.unansweredCoreCalls.add(true);

        final applied = await container
            .read(setupActionProvider.notifier)
            .setRunning(true, initialize: true);

        expect(applied, isFalse);
        expect(action.coreRunningCalls, [true, false]);
        expect(container.read(isStartProvider), isFalse);
      },
    );

    test('an initial start that fails says why as it turns back', () async {
      loadAppLocalizations(const Locale('en'));
      final banners = <String>[];
      final print = debugPrint;
      debugPrint = (message, {wrapWidth}) {
        const prefix = '[APP] banner: ';
        if (message != null && message.startsWith(prefix)) {
          banners.add(message.substring(prefix.length));
        }
      };
      addTearDown(() => debugPrint = print);
      action.applyError = StateError('authorization helper failed');

      final applied = await container
          .read(setupActionProvider.notifier)
          .setRunning(true, initialize: true);

      expect(applied, isFalse);
      expect(container.read(isStartProvider), isFalse);
      expect(banners, ['Bad state: authorization helper failed']);
    });
  });

  group('stop cleanup', () {
    test('resets traffic counters', () async {
      markInitialized();
      await container.read(setupActionProvider.notifier).setRunning(true);
      container.read(totalTrafficProvider.notifier).value = const Traffic(
        up: 10,
        down: 20,
      );

      await container.read(setupActionProvider.notifier).setRunning(false);

      expect(action.trafficResets, 1);
      expect(container.read(trafficsProvider).list, isEmpty);
      expect(container.read(totalTrafficProvider), const Traffic());
      expect(container.read(runTimeProvider), isNull);
    });
  });

  group('run time ticker', () {
    late ProviderContainer scoped;

    // Built inside each test, on its fake clock: futures made there never
    // settle in the shared tearDown.
    SetupAction buildScoped() {
      scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(TestSetupAction.new),
          commonActionProvider.overrideWith(TestCommonAction.new),
          // Bypassing private addresses computes the routes in Isolate.run, which
          // the fake clock never lets finish.
          networkSettingProvider.overrideWithBuild(
            (_, _) => const NetworkProps(bypassPrivateRoute: false),
          ),
        ],
      );
      addTearDown(scoped.dispose);
      globalState.container = scoped;
      scoped
          .read(appSettingProvider.notifier)
          .update((state) => state.copyWith(showTrayTitle: false));
      scoped.read(initProvider.notifier).value = true;
      return scoped.read(setupActionProvider.notifier);
    }

    TrafficFeed trafficFeed() =>
        (scoped.read(commonActionProvider.notifier) as TestCommonAction)
            .trafficFeed;

    int? runTime() => scoped.read(runTimeProvider);

    void setVisible(bool visible) =>
        scoped.read(appVisibleProvider.notifier).shown = visible;

    testWidgets('feeds traffic only while the app is visible', (tester) async {
      final setup = buildScoped();
      await setup.setRunning(true);
      expect(trafficFeed(), TrafficFeed.everySecond);

      final started = runTime()!;
      await tester.pump(const Duration(seconds: 2));
      expect(runTime(), greaterThan(started));

      setVisible(false);
      expect(trafficFeed(), TrafficFeed.off);
      final hiddenAt = runTime();
      await tester.pump(const Duration(seconds: 5));
      expect(runTime(), hiddenAt);
      expect(scoped.read(isStartProvider), isTrue);

      setVisible(true);
      await tester.pump();
      expect(trafficFeed(), TrafficFeed.everySecond);
      await tester.pump(const Duration(seconds: 1));
      expect(runTime(), greaterThan(hiddenAt!));

      await setup.setRunning(false);
      expect(trafficFeed(), TrafficFeed.off);
    });

    testWidgets('the clock moves with each traffic sample, and on its own '
        'once they stop', (tester) async {
      final setup = buildScoped();
      await setup.setRunning(true);
      await tester.pump(const Duration(milliseconds: 2600));
      expect(runTime(), 2000);

      scoped.read(trafficsProvider.notifier).addTraffic(const Traffic());
      expect(runTime(), 3000);
      await tester.pump(const Duration(milliseconds: 1400));
      expect(runTime(), 3000);

      await tester.pump(const Duration(milliseconds: 200));
      expect(runTime(), 4000);
      await tester.pump(const Duration(seconds: 1));
      expect(runTime(), 5000);

      await setup.setRunning(false);
    });

    testWidgets('the clock moves a second for each sample, however late it '
        'lands', (tester) async {
      final setup = buildScoped();
      await setup.setRunning(true);
      final shown = <int?>[];
      for (final gap in const [600, 800, 1200, 800, 1200, 100]) {
        await tester.pump(Duration(milliseconds: gap));
        scoped.read(trafficsProvider.notifier).addTraffic(const Traffic());
        shown.add(runTime());
      }
      expect(shown, [1000, 2000, 3000, 4000, 5000, 5000]);

      await setup.setRunning(false);
    });

    testWidgets('a lost Core session stops the clock for good', (tester) async {
      final setup = buildScoped();
      await setup.setRunning(true);
      await tester.pump(const Duration(seconds: 2));

      setup.onCoreLost();
      await tester.pump(const Duration(seconds: 3));

      expect(runTime(), isNull);
      expect(trafficFeed(), TrafficFeed.off);
      expect(scoped.read(isStartProvider), isFalse);
    });

    testWidgets('a start while hidden waits for the app to be shown', (
      tester,
    ) async {
      final setup = buildScoped();
      setVisible(false);
      await setup.setRunning(true);
      await tester.pump(const Duration(seconds: 3));

      expect(scoped.read(runTimeProvider), isNotNull);
      expect(trafficFeed(), TrafficFeed.off);

      setVisible(true);
      await tester.pump();
      expect(trafficFeed(), TrafficFeed.everySecond);

      await setup.setRunning(false);
    });

    testWidgets('a hidden menu bar title takes only the changed samples', (
      tester,
    ) async {
      final setup = buildScoped();
      setVisible(false);
      await setup.setRunning(true);
      await tester.pump(const Duration(seconds: 2));
      expect(trafficFeed(), TrafficFeed.off);

      scoped
          .read(appSettingProvider.notifier)
          .update((state) => state.copyWith(showTrayTitle: true));
      await tester.pump(const Duration(seconds: 2));

      expect(
        trafficFeed(),
        system.isMacOS ? TrafficFeed.changesOnly : TrafficFeed.off,
      );
      final hiddenAt = runTime();
      await tester.pump(const Duration(seconds: 3));
      expect(runTime(), hiddenAt, reason: 'no clock to move while hidden');

      setVisible(true);
      await tester.pump();
      expect(trafficFeed(), TrafficFeed.everySecond);

      await setup.setRunning(false);
    });

    testWidgets('dark screens stop the menu bar title feed until they '
        'light up, keeping the last sample shown', (tester) async {
      final setup = buildScoped();
      scoped
          .read(appSettingProvider.notifier)
          .update((state) => state.copyWith(showTrayTitle: true));
      setVisible(false);
      await setup.setRunning(true);
      await tester.pump();
      final titled = system.isMacOS ? TrafficFeed.changesOnly : TrafficFeed.off;
      expect(trafficFeed(), titled);
      const last = Traffic(up: 2048, down: 4096);
      scoped.read(trafficsProvider.notifier).addTraffic(last);

      scoped.read(screensSeenProvider.notifier).value = false;
      expect(trafficFeed(), TrafficFeed.off);
      await tester.pump(const Duration(seconds: 3));
      expect(
        scoped.read(trafficsProvider).list.last,
        last,
        reason: 'no zero sample to show on waking',
      );

      scoped.read(screensSeenProvider.notifier).value = true;
      expect(trafficFeed(), titled, reason: 'back at once, no debounce');

      scoped.read(screensSeenProvider.notifier).value = false;
      setVisible(true);
      expect(
        trafficFeed(),
        TrafficFeed.off,
        reason: 'a window shown on dark screens feeds nothing',
      );
      scoped.read(screensSeenProvider.notifier).value = true;
      await tester.pump();
      expect(trafficFeed(), TrafficFeed.everySecond);

      await setup.setRunning(false);
    });

    testWidgets('exit ends the feed for good, so closing the window opens no '
        'menu bar title watch', (tester) async {
      final setup = buildScoped();
      scoped
          .read(appSettingProvider.notifier)
          .update((state) => state.copyWith(showTrayTitle: true));
      await setup.setRunning(true);
      expect(trafficFeed(), TrafficFeed.everySecond);

      scoped.read(runClockProvider.notifier).endFeedForExit();
      expect(trafficFeed(), TrafficFeed.off);
      final endedAt = runTime();

      setVisible(false);
      expect(trafficFeed(), TrafficFeed.off);
      setVisible(true);
      await tester.pump(const Duration(seconds: 3));
      expect(trafficFeed(), TrafficFeed.off);
      expect(runTime(), endedAt);

      await setup.setRunning(false);
    });
  });

  group('suspend', () {
    test('skips starting the core on an excluded SSID', () async {
      container.dispose();
      action = TestSetupAction();
      container = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(() => action),
          commonActionProvider.overrideWith(TestCommonAction.new),
          excludeSSIDsProvider.overrideWithValue(const ['Office Wi-Fi']),
        ],
      );
      globalState.container = container;
      container.read(initProvider.notifier).value = true;
      container.read(currentSSIDProvider.notifier).value = 'Office Wi-Fi';

      await container.read(setupActionProvider.notifier).setRunning(true);

      expect(action.coreRunningCalls, isEmpty);
    });

    test('an excluded SSID parks a run and leaving it resumes', () async {
      container.dispose();
      action = TestSetupAction();
      container = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(() => action),
          commonActionProvider.overrideWith(TestCommonAction.new),
          excludeSSIDsProvider.overrideWithValue(const ['Office Wi-Fi']),
        ],
      );
      globalState.container = container;
      container.read(initProvider.notifier).value = true;
      final setup = container.read(setupActionProvider.notifier);
      await setup.setRunning(true);
      action.coreRunningCalls.clear();

      container.read(currentSSIDProvider.notifier).value = 'Office Wi-Fi';
      setup.syncSuspend();
      await Future<void>.delayed(const Duration(milliseconds: 700));

      expect(action.coreRunningCalls, [false]);
      expect(container.read(isStartProvider), isTrue);

      container.read(currentSSIDProvider.notifier).value = 'Home';
      setup.syncSuspend();
      await Future<void>.delayed(const Duration(milliseconds: 700));

      expect(action.coreRunningCalls, [false, true]);
    });

    test('an SSID change leaves a stopped run alone', () async {
      markInitialized();
      container.read(setupActionProvider.notifier).syncSuspend();
      await Future<void>.delayed(const Duration(milliseconds: 700));

      expect(action.coreRunningCalls, isEmpty);
    });

    test('still stops the core on an excluded SSID', () async {
      container.dispose();
      action = TestSetupAction();
      container = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(() => action),
          commonActionProvider.overrideWith(TestCommonAction.new),
          excludeSSIDsProvider.overrideWithValue(const ['Office Wi-Fi']),
        ],
      );
      globalState.container = container;
      container.read(currentSSIDProvider.notifier).value = 'Office Wi-Fi';

      await container.read(setupActionProvider.notifier).setRunning(false);

      expect(action.coreRunningCalls, [false]);
    });
  });

  group('latest-intent arbitration', () {
    test('a superseded stop does not run the post-stop cleanup', () async {
      markInitialized();
      final notifier = container.read(setupActionProvider.notifier);
      action.blockCoreCalls = true;

      final stopping = notifier.setRunning(false);
      await Future<void>.delayed(Duration.zero);
      final starting = notifier.setRunning(true);
      await Future<void>.delayed(Duration.zero);

      action.blockCoreCalls = false;
      for (final gate in action.pendingCoreCalls) {
        if (!gate.isCompleted) {
          gate.complete();
        }
      }
      await Future.wait([stopping, starting]);

      expect(action.coreRunningCalls, [false, true]);
      expect(action.trafficResets, 0);
      expect(container.read(runTimeProvider), isNotNull);
    });

    test(
      'a superseded start the core leaves unanswered does not fail',
      () async {
        markInitialized();
        final notifier = container.read(setupActionProvider.notifier);
        action.blockCoreCalls = true;
        action.unansweredCoreCalls.add(true);

        final starting = notifier.setRunning(true);
        while (action.coreRunningCalls.isEmpty) {
          await Future<void>.delayed(Duration.zero);
        }
        final stopping = notifier.setRunning(false);
        await Future<void>.delayed(Duration.zero);

        action.blockCoreCalls = false;
        for (final gate in action.pendingCoreCalls) {
          if (!gate.isCompleted) {
            gate.complete();
          }
        }

        expect(await Future.wait([starting, stopping]), [true, true]);
        expect(action.coreRunningCalls, [true, false]);
        expect(container.read(isStartProvider), isFalse);
      },
    );

    test('the newest request wins the local running state', () async {
      markInitialized();
      final notifier = container.read(setupActionProvider.notifier);

      await notifier.setRunning(true);
      expect(container.read(runTimeProvider), isNotNull);

      await notifier.setRunning(false);
      expect(container.read(runTimeProvider), isNull);

      await notifier.setRunning(true);
      expect(container.read(runTimeProvider), isNotNull);
      expect(action.coreRunningCalls, [true, false, true]);
    });
  });

  group('a general change the Core reports', () {
    late _PortRepairSetupAction repairing;
    late ProviderContainer scoped;

    setUp(() {
      loadAppLocalizations(const Locale('en'));
      repairing = _PortRepairSetupAction();
      scoped = ProviderContainer(
        overrides: [setupActionProvider.overrideWith(() => repairing)],
      );
      addTearDown(scoped.dispose);
      scoped.read(setupActionProvider.notifier);
      scoped
          .read(patchClashConfigProvider.notifier)
          .update((state) => state.copyWith(mixedPort: 7899));
    });

    test('keeps the mixed port over a 0, takes the rest, and repairs the Core '
        'once', () {
      final banners = <String>[];
      final print = debugPrint;
      debugPrint = (message, {wrapWidth}) => banners.add(message ?? '');
      addTearDown(() => debugPrint = print);

      scoped
          .read(coreGeneralActionProvider.notifier)
          .adopt(generalSettings(mixedPort: 0, allowLan: true));

      final config = scoped.read(patchClashConfigProvider);
      expect(config.mixedPort, 7899);
      expect(config.allowLan, isTrue);
      expect(repairing.repairs, 1);
      expect(
        banners,
        contains(
          '[APP] banner: The mixed port cannot be 0, so it was set back to 7899',
        ),
      );
    });

    test('takes a usable mixed port without a repair', () {
      scoped
          .read(coreGeneralActionProvider.notifier)
          .adopt(generalSettings(mixedPort: 7900));

      expect(scoped.read(patchClashConfigProvider).mixedPort, 7900);
      expect(repairing.repairs, 0);
    });

    test('reads a find process mode the app does not offer as strict', () {
      scoped
          .read(appSettingProvider.notifier)
          .update((state) => state.copyWith(trafficStatistics: false));
      FindProcessMode adopted(String mode) {
        scoped
            .read(coreGeneralActionProvider.notifier)
            .adopt(generalSettings(findProcessMode: mode));
        return scoped.read(patchClashConfigProvider).findProcessMode;
      }

      expect(adopted('always'), FindProcessMode.always);
      expect(adopted('off'), FindProcessMode.strict);
      expect(adopted('always'), FindProcessMode.always);
      expect(adopted('strict'), FindProcessMode.strict);
    });

    test('keeps the picked find process mode while statistics force it', () {
      final picked = scoped.read(patchClashConfigProvider).findProcessMode;

      scoped
          .read(coreGeneralActionProvider.notifier)
          .adopt(generalSettings(findProcessMode: 'always'));

      expect(picked, FindProcessMode.strict);
      expect(scoped.read(patchClashConfigProvider).findProcessMode, picked);
    });
  });

  group('a lost Core session', () {
    test('ends the run here without a stop and keeps it to resume', () async {
      markInitialized();
      final setup = container.read(setupActionProvider.notifier);
      await setup.setRunning(true);

      setup.onCoreLost();

      expect(action.coreRunningCalls, [true]);
      expect(container.read(isStartProvider), isFalse);
      expect(container.read(runTimeProvider), isNull);
      expect(setup.wantsRunning, isTrue);
    });

    test('a start it cut off cannot bring the run back', () async {
      markInitialized();
      final setup = container.read(setupActionProvider.notifier);
      action.blockCoreCalls = true;
      action.unansweredCoreCalls.add(true);

      final starting = setup.setRunning(true);
      while (action.pendingCoreCalls.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      setup.onCoreLost();
      action.pendingCoreCalls.single.complete();

      expect(await starting, isTrue);
      expect(container.read(isStartProvider), isFalse);
      expect(setup.wantsRunning, isTrue);
    });

    test('a later stop is the run a restart keeps', () async {
      markInitialized();
      final setup = container.read(setupActionProvider.notifier);
      await setup.setRunning(true);
      setup.onCoreLost();

      await setup.setRunning(false);

      expect(setup.wantsRunning, isFalse);
    });

    test('leaves nothing to resume when no run was on', () {
      final setup = container.read(setupActionProvider.notifier);

      setup.onCoreLost();

      expect(setup.wantsRunning, isFalse);
    });
  });

  group('initStatus', () {
    test('is a no-op once the status has already been initialized', () async {
      final setup = container.read(setupActionProvider.notifier);
      await setup.setRunning(true, initialize: true);
      await setup.initStatus();

      expect(action.coreRunningCalls, [true]);
      expect(action.applyProfileCalls, 1);
    });

    test(
      'initialization waits for a start requested before bootstrap finished',
      () async {
        final setup = container.read(setupActionProvider.notifier);
        final gate = action.profileGate = Completer<void>();
        final starting = setup.setRunning(true, initialize: true);
        expect(action.applyProfileCalls, 1);

        var ready = false;
        final initializing = setup.initStatus().then((_) => ready = true);
        await pumpEventQueue();
        expect(ready, isFalse);
        gate.complete();
        await initializing;
        expect(await starting, isTrue);
        expect(action.applyProfileCalls, 1);
      },
    );

    test(
      'a pending service snapshot yields to a start tapped while it loads',
      () async {
        final snapshot = action.serviceRead = Completer<DateTime?>();
        final gate = action.profileGate = Completer<void>();
        final setup = container.read(setupActionProvider.notifier);
        var ready = false;
        final initializing = setup.initStatus().then((_) => ready = true);
        final starting = setup.setRunning(true, initialize: true);
        snapshot.complete(null);
        await pumpEventQueue();
        expect(action.applyProfileCalls, 1);
        expect(ready, isFalse);
        gate.complete();
        await initializing;
        expect(await starting, isTrue);
        expect(container.read(isStartProvider), isTrue);
      },
    );

    test(
      'a stop during startup reports its error to the request that made it',
      () async {
        final setup = container.read(setupActionProvider.notifier);
        await setup.setRunning(true, initialize: true);
        action.unansweredCoreCalls.add(false);
        await expectLater(
          setup.setRunning(false),
          throwsA(isA<CoreMethodException>()),
        );
        await setup.initStatus();
        expect(action.coreRunningCalls, [true, false]);
        expect(action.applyProfileCalls, 1);
      },
    );

    test('starts the core when autoRun is enabled', () async {
      container.read(appSettingProvider.notifier).value = const AppSettingProps(
        autoRun: true,
      );

      await container.read(setupActionProvider.notifier).initStatus();

      expect(action.coreRunningCalls, [true]);
    });

    test('only applies the profile when autoRun is disabled', () async {
      container.read(appSettingProvider.notifier).value = const AppSettingProps(
        autoRun: false,
      );

      await container.read(setupActionProvider.notifier).initStatus();

      expect(action.coreRunningCalls, isEmpty);
      expect(action.applyProfileCalls, 1);
    });

    test('takes over a run the service already has and pushes its config '
        'again', () async {
      final appliedConfig = globalState.appliedConfig;
      addTearDown(() => globalState.appliedConfig = appliedConfig);
      action.serviceStart = DateTime.now().subtract(const Duration(minutes: 1));

      await container.read(setupActionProvider.notifier).initStatus();

      expect(action.coreRunningCalls, [true]);
      expect(action.appliedForce, [true]);
      expect(container.read(isStartProvider), isTrue);
    });
  });

  group('requestAdmin', () {
    test('never asks for authorization while tun is disabled', () async {
      expect(await action.requestAdmin(false), isNull);

      expect(action.authorizeCalls, 0);
      expect(container.read(tunAuthorizationStateProvider), isA<TunUnasked>());
    });

    test(
      'a Developer build never asks, whatever the tun setting says',
      () async {
        final scopedAction = TestSetupAction();
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(TestProfiles.new),
            setupActionProvider.overrideWith(() => scopedAction),
            isDeveloperBuildProvider.overrideWithValue(true),
          ],
        );
        addTearDown(scoped.dispose);
        scoped.read(setupActionProvider.notifier);

        expect(await scopedAction.requestAdmin(true), isNull);
        expect(scopedAction.authorizeCalls, 0);
        expect(scoped.read(tunAuthorizationStateProvider), isA<TunUnasked>());
      },
    );

    test(
      'a grant answered after TUN was turned off for this run is dropped',
      () async {
        final answer = Completer<AuthorizeCode>();
        final scopedAction = _ScriptedGrantSetupAction([() => answer.future]);
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(TestProfiles.new),
            setupActionProvider.overrideWith(() => scopedAction),
          ],
        );
        addTearDown(scoped.dispose);
        scoped.read(setupActionProvider.notifier);

        final asked = scopedAction.requestAdmin(true);
        scopedAction.disableTunThisRun('fault');
        answer.complete(AuthorizeCode.none);

        expect(await asked, isNull);
        expect(scoped.read(tunAuthorizationStateProvider), isA<TunDisabled>());
      },
    );

    test('TUN turned on again while a request is out waits on it, and only '
        'its caller hears it throw', () async {
      final first = Completer<AuthorizeCode>();
      final scopedAction = _ScriptedGrantSetupAction([
        () => first.future,
        () async => AuthorizeCode.none,
      ]);
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(() => scopedAction),
        ],
      );
      addTearDown(scoped.dispose);
      scoped.read(setupActionProvider.notifier);

      final earlier = scopedAction.requestAdmin(true);
      scopedAction.disableTunThisRun('fault');
      scopedAction.setTun(true);
      final later = scopedAction.requestAdmin(true);
      expect(scopedAction.authorizeCalls, 1);

      first.completeError(StateError('dialog gone'));
      await expectLater(earlier, throwsStateError);
      expect(await later, isNull);
      expect(scopedAction.authorizeCalls, 1);
      expect(scoped.read(tunAuthorizationStateProvider), isA<TunUnasked>());
    });

    test('does not ask again once the state left unasked', () async {
      container.read(tunAuthorizationStateProvider.notifier).value = TunGrant(
        null,
      );

      expect(await action.requestAdmin(true), isNull);
      expect(action.authorizeCalls, 0);
    });

    test('a successful authorization makes a grant', () async {
      action.authorizeResult = AuthorizeCode.success;

      expect(await action.requestAdmin(true), isNotNull);
      expect(action.authorizeCalls, 1);
      expect(container.read(tunAuthorizationStateProvider), isA<TunGrant>());
    });

    test('a platform without an authorization step grants at once', () async {
      action.authorizeResult = AuthorizeCode.none;

      expect(await action.requestAdmin(true), isNotNull);
      expect(container.read(tunAuthorizationStateProvider), isA<TunGrant>());
    });

    test('a failed authorization keeps the tun setting, pushes tun off and '
        'does not ask again in this run', () async {
      loadAppLocalizations(const Locale('en'));
      final mocks = coreMocks();
      when(() => mocks.api.patchConfig(any())).thenAnswer((_) async => 1);
      final scopedAction = TestSetupAction()
        ..authorizeResult = AuthorizeCode.error;
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(() => scopedAction),
          coreHandlerProvider.overrideWithValue(mocks.controller),
        ],
      );
      addTearDown(scoped.dispose);
      scoped.read(setupActionProvider.notifier);
      scoped
          .read(patchClashConfigProvider.notifier)
          .update((state) => state.copyWith.tun(enable: true));

      await scopedAction.updateConfig();
      await scopedAction.updateConfig();

      final patches = verify(
        () => mocks.api.patchConfig(captureAny()),
      ).captured.cast<ConfigPatch>();
      expect(patches.map((patch) => patch.tun?.enable), [false, false]);
      expect(scoped.read(patchClashConfigProvider).tun.enable, isTrue);
      expect(scoped.read(tunAuthorizationStateProvider), isA<TunDisabled>());
      expect(await scopedAction.requestAdmin(true), isNull);
      expect(scopedAction.authorizeCalls, 1);

      final restarted = ProviderContainer();
      addTearDown(restarted.dispose);
      expect(restarted.read(tunAuthorizationStateProvider), isA<TunUnasked>());
    });

    test('cycling TUN after failed authorization asks again', () async {
      loadAppLocalizations(const Locale('en'));
      final printed = <String>[];
      final previousPrint = debugPrint;
      debugPrint = (message, {wrapWidth}) => printed.add(message ?? '');
      addTearDown(() => debugPrint = previousPrint);
      final mocks = coreMocks();
      when(() => mocks.api.patchConfig(any())).thenAnswer((_) async => 1);
      final scopedAction = TestSetupAction()
        ..authorizeResult = AuthorizeCode.error;
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(() => scopedAction),
          coreHandlerProvider.overrideWithValue(mocks.controller),
        ],
      );
      addTearDown(scoped.dispose);
      scoped.read(setupActionProvider.notifier);
      Iterable<String> banners() =>
          printed.where((line) => line.contains('banner:'));

      scopedAction.setTun(true);
      await scopedAction.updateConfig();
      expect(scoped.read(trayStateProvider).tunEnable, isTrue);
      expect(banners(), hasLength(1));

      scopedAction.setTun(false);
      scopedAction.setTun(true);
      await scopedAction.updateConfig();
      expect(scopedAction.authorizeCalls, 2);
      expect(banners(), hasLength(2));
      expect(scoped.read(trayStateProvider).tunEnable, isTrue);
      expect(scoped.read(patchClashConfigProvider).tun.enable, isTrue);

      expect(
        verify(
          () => mocks.api.patchConfig(captureAny()),
        ).captured.cast<ConfigPatch>().map((patch) => patch.tun?.enable),
        [false, false],
      );
    });
  });

  group('a backup restored on another platform', () {
    Config restored(Config backup) => Config.fromJson(
      jsonDecode(jsonEncode(backup.toJson())) as Map<String, Object?>,
    );

    Future<
      ({
        ProviderContainer scoped,
        TestSetupAction action,
        List<ConfigPatch> patches,
        List<String> banners,
      })
    >
    updateOn(Config backup, {required bool desktop}) async {
      loadAppLocalizations(const Locale('en'));
      final printed = <String>[];
      final previousPrint = debugPrint;
      debugPrint = (message, {wrapWidth}) => printed.add(message ?? '');
      addTearDown(() => debugPrint = previousPrint);
      final mocks = coreMocks();
      when(() => mocks.api.patchConfig(any())).thenAnswer((_) async => 1);
      final scopedAction = TestSetupAction()
        ..desktop = desktop
        ..authorizeResult = AuthorizeCode.error;
      final scoped = ProviderContainer(
        overrides: [
          ...buildConfigOverrides(restored(backup)),
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(() => scopedAction),
          coreHandlerProvider.overrideWithValue(mocks.controller),
        ],
      );
      addTearDown(scoped.dispose);
      scoped.read(setupActionProvider.notifier);

      await scopedAction.updateConfig();

      return (
        scoped: scoped,
        action: scopedAction,
        patches: verify(
          () => mocks.api.patchConfig(captureAny()),
        ).captured.cast<ConfigPatch>(),
        banners: printed.where((line) => line.contains('banner:')).toList(),
      );
    }

    const desktopBackup = Config(
      themeProps: defaultThemeProps,
      patchClashConfig: PatchClashConfig(tun: Tun(enable: true)),
    );

    test('a desktop one with TUN on asks for nothing on Android and keeps '
        'the setting', () async {
      final run = await updateOn(desktopBackup, desktop: false);

      expect(run.action.authorizeCalls, 0);
      expect(run.banners, isEmpty);
      expect(run.scoped.read(tunAuthorizationStateProvider), isA<TunUnasked>());
      expect(run.patches.map((patch) => patch.tun?.enable), [false]);
      expect(run.scoped.read(patchClashConfigProvider).tun.enable, isTrue);
    });

    test('the same one back on desktop still asks for TUN', () async {
      final run = await updateOn(desktopBackup, desktop: true);

      expect(run.action.authorizeCalls, 1);
      expect(run.banners, hasLength(1));
      expect(
        run.scoped.read(tunAuthorizationStateProvider),
        isA<TunDisabled>(),
      );
    });

    test('an Android one asks for nothing on desktop and keeps its VPN '
        'settings', () async {
      const vpnProps = VpnProps(
        dnsHijacking: true,
        accessControlProps: AccessControlProps(
          enable: true,
          acceptList: ['com.example.app'],
        ),
      );
      final run = await updateOn(
        const Config(themeProps: defaultThemeProps, vpnProps: vpnProps),
        desktop: true,
      );

      expect(run.action.authorizeCalls, 0);
      expect(run.banners, isEmpty);
      expect(run.scoped.read(tunAuthorizationStateProvider), isA<TunUnasked>());
      expect(run.patches.map((patch) => patch.tun?.enable), [false]);
      expect(run.scoped.read(vpnSettingProvider), vpnProps);
    });

    test(
      'an insecure install directory turns tun off for this run with its own tip',
      () async {
        loadAppLocalizations(const Locale('en'));
        final printed = <String>[];
        final previousPrint = debugPrint;
        debugPrint = (message, {wrapWidth}) => printed.add(message ?? '');
        addTearDown(() => debugPrint = previousPrint);
        container
            .read(patchClashConfigProvider.notifier)
            .update((state) => state.copyWith.tun(enable: true));
        action.authorizeResult = AuthorizeCode.insecureInstallDir;

        expect(await action.requestAdmin(true), isNull);
        expect(
          container.read(tunAuthorizationStateProvider),
          isA<TunDisabled>(),
        );
        expect(
          printed.any(
            (line) =>
                line.contains(currentAppLocalizations.helperInsecureDirTip),
          ),
          isTrue,
        );
        expect(
          printed.any(
            (line) =>
                line.contains(currentAppLocalizations.tunAuthorizationFailed),
          ),
          isFalse,
        );
      },
    );
  });

  group('updateConfig', () {
    test(
      'a Developer build pushes tun disabled even once authorized',
      () async {
        final mocks = coreMocks();
        when(() => mocks.api.patchConfig(any())).thenAnswer((_) async => 1);
        final scopedAction = TestSetupAction();
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(TestProfiles.new),
            setupActionProvider.overrideWith(() => scopedAction),
            coreHandlerProvider.overrideWithValue(mocks.controller),
            isDeveloperBuildProvider.overrideWithValue(true),
          ],
        );
        addTearDown(scoped.dispose);
        scoped.read(setupActionProvider.notifier);
        scoped
            .read(patchClashConfigProvider.notifier)
            .update(
              (state) => state.copyWith(tun: state.tun.copyWith(enable: true)),
            );
        scoped.read(tunAuthorizationStateProvider.notifier).value = TunGrant(
          null,
        );

        await scopedAction.updateConfig();

        final patch =
            verify(() => mocks.api.patchConfig(captureAny())).captured.single
                as ConfigPatch;
        expect(patch.tun?.enable, isFalse);
        expect(scopedAction.authorizeCalls, 0);
      },
    );

    test('a Developer build closes the external controller', () async {
      final mocks = coreMocks();
      when(() => mocks.api.patchConfig(any())).thenAnswer((_) async => 1);
      final scopedAction = TestSetupAction();
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(() => scopedAction),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          isDeveloperBuildProvider.overrideWithValue(true),
        ],
      );
      addTearDown(scoped.dispose);
      scoped.read(setupActionProvider.notifier);
      scoped
          .read(patchClashConfigProvider.notifier)
          .update(
            (state) => state.copyWith(
              externalController: ExternalControllerStatus.open,
            ),
          );

      await scopedAction.updateConfig();

      final patch =
          verify(() => mocks.api.patchConfig(captureAny())).captured.single
              as ConfigPatch;
      expect(
        patch.host?.externalController,
        ExternalControllerStatus.close.value,
      );
      expect(
        scoped.read(patchClashConfigProvider).externalController,
        ExternalControllerStatus.open,
      );
    });

    Future<ConfigPatch> updateWith(PatchClashConfig patchConfig) async {
      final mocks = coreMocks();
      when(() => mocks.api.patchConfig(any())).thenAnswer((_) async => 1);
      final scopedAction = TestSetupAction();
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(() => scopedAction),
          coreHandlerProvider.overrideWithValue(mocks.controller),
        ],
      );
      addTearDown(scoped.dispose);
      scoped.read(setupActionProvider.notifier);
      scoped.read(patchClashConfigProvider.notifier).value = patchConfig;

      await scopedAction.updateConfig();

      return verify(() => mocks.api.patchConfig(captureAny())).captured.single
          as ConfigPatch;
    }

    test('hands the Core the controller secret with the address', () async {
      final patch = await updateWith(
        const PatchClashConfig(
          externalController: ExternalControllerStatus.open,
          secret: 'abc',
        ),
      );

      expect(
        patch.host?.externalController,
        ExternalControllerStatus.open.value,
      );
      expect(patch.host?.secret, 'abc');
    });

    test('hands the Core the cross-origin choice with the address', () async {
      final allowed = await updateWith(
        const PatchClashConfig(
          externalController: ExternalControllerStatus.open,
          secret: 'abc',
        ),
      );
      final refused = await updateWith(
        const PatchClashConfig(
          externalController: ExternalControllerStatus.open,
          secret: 'abc',
          externalControllerCors: false,
        ),
      );

      expect(allowed.host?.externalControllerCors.allowOrigins, ['*']);
      expect(allowed.host?.externalControllerCors.allowPrivateNetwork, isTrue);
      expect(refused.host?.externalControllerCors.allowOrigins, isEmpty);
      expect(refused.host?.externalControllerCors.allowPrivateNetwork, isFalse);
    });

    test('never opens the controller without a secret', () async {
      final patch = await updateWith(
        const PatchClashConfig(
          externalController: ExternalControllerStatus.open,
        ),
      );

      expect(
        patch.host?.externalController,
        ExternalControllerStatus.close.value,
      );
    });
  });

  group('recoverMissingProfile', () {
    ProviderContainer buildScoped(List<Profile> profiles, int? profileId) {
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles(profiles)),
          currentProfileIdProvider.overrideWithBuild((_, _) => profileId),
          setupActionProvider.overrideWith(TestSetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      return scoped;
    }

    test('a dangling profile id falls back to the first profile', () {
      final profile = Profile.normal(label: 'p').copyWith(id: 1);
      final scoped = buildScoped([profile], 404);

      final recovered = scoped
          .read(setupActionProvider.notifier)
          .recoverMissingProfile();

      expect(recovered?.id, profile.id);
      expect(scoped.read(currentProfileIdProvider), profile.id);
    });

    test('no profiles keeps the stored id untouched', () {
      final scoped = buildScoped(const [], 404);

      expect(
        scoped.read(setupActionProvider.notifier).recoverMissingProfile(),
        isNull,
      );
      expect(scoped.read(currentProfileIdProvider), 404);
    });

    test('an unset id is the first-run state, not a dangling one', () {
      final profile = Profile.normal(label: 'p').copyWith(id: 1);
      final scoped = buildScoped([profile], null);

      expect(
        scoped.read(setupActionProvider.notifier).recoverMissingProfile(),
        isNull,
      );
      expect(scoped.read(currentProfileIdProvider), isNull);
    });
  });

  group('changeMode', () {
    test('records the requested mode', () {
      container.read(setupActionProvider.notifier).changeMode(Mode.direct);

      expect(container.read(patchClashConfigProvider).mode, Mode.direct);
    });

    test('leaving global alone keeps the selected group', () {
      final profile = Profile.normal(
        label: 'p',
      ).copyWith(id: 1, currentGroupName: 'Manual');
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupActionProvider.overrideWith(TestSetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);

      scoped.read(setupActionProvider.notifier).changeMode(Mode.rule);

      expect(scoped.read(currentProfileProvider)?.currentGroupName, 'Manual');
    });

    test('global mode also selects the global group', () {
      final profile = Profile.normal(
        label: 'p',
      ).copyWith(id: 1, currentGroupName: 'Manual');
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupActionProvider.overrideWith(TestSetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);

      scoped.read(setupActionProvider.notifier).changeMode(Mode.global);

      expect(scoped.read(patchClashConfigProvider).mode, Mode.global);
      expect(
        scoped.read(currentProfileProvider)?.currentGroupName,
        GroupName.GLOBAL.name,
      );
    });
  });

  group('applyProfileDebounce', () {
    test('collapses a burst into a single apply', () async {
      final notifier = container.read(setupActionProvider.notifier);

      notifier.applyProfileDebounce(force: true);
      notifier.applyProfileDebounce(force: true);
      notifier.applyProfileDebounce(force: true);
      expect(action.applyProfileCalls, 0);

      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(action.applyProfileCalls, 1);
    });

    test('a forced apply stays forced when a plain one follows', () async {
      final notifier = container.read(setupActionProvider.notifier);

      notifier.applyProfileDebounce(force: true);
      notifier.applyProfileDebounce();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      notifier.applyProfileDebounce();
      await Future<void>.delayed(const Duration(milliseconds: 300));

      expect(action.appliedForce, [true, false]);
    });

    test('a stop cancels a pending apply', () async {
      markInitialized();
      final notifier = container.read(setupActionProvider.notifier);

      notifier.applyProfileDebounce(force: true);
      await notifier.setRunning(false);

      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(action.applyProfileCalls, 0);

      notifier.applyProfileDebounce();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(action.appliedForce, [false]);
    });
  });

  group('_setupConfig via the real SetupAction', () {
    late Directory tempDir;
    late AppliedConfig originalAppliedConfig;

    setUpAll(() async {
      tempDir = Directory.systemTemp.createTempSync('setup_action_test');
      await useAppPaths(tempDir);
      loadAppLocalizations(const Locale('en'));
      originalAppliedConfig = globalState.appliedConfig;
      globalState.packageInfo = PackageInfo(
        appName: 'FlClash',
        packageName: 'com.follow.clash',
        version: '0.0.0',
        buildNumber: '0',
      );
    });

    tearDownAll(() {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    tearDown(() {
      globalState.appliedConfig = originalAppliedConfig;
    });

    // profileId: null routes getProfile/setupState around the database and
    // Core.getConfig, isolating the behavior under test.
    const nullProfileSetupState = SetupState(
      profileId: null,
      profileLastUpdateDate: null,
      profileType: ProfileType.file,
      rules: [],
      proxyGroups: [],
      addedRules: [],
      script: null,
      overrides: ProfileOverrides(),
    );

    group('subscription inbounds', () {
      const profileId = 7;

      SetupState stateOf(ProfileType type, {required bool trusted}) =>
          nullProfileSetupState.copyWith(
            profileId: profileId,
            profileType: type,
            trustInbounds: trusted,
          );

      CoreMocks mocksReading() {
        final mocks = coreMocks();
        when(
          () =>
              mocks.api.previewProfile(any(), document: any(named: 'document')),
        ).thenAnswer((_) async => _previewed());
        return mocks;
      }

      Future<Recipe> recipeOf(
        ProfileType type, {
        bool trusted = false,
        bool developerBuild = false,
      }) async {
        final mocks = mocksReading();
        final scoped = ProviderContainer(
          overrides: [
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(SetupAction.new),
            isDeveloperBuildProvider.overrideWithValue(developerBuild),
          ],
        );
        addTearDown(scoped.dispose);
        final built = await _previewedRecipe(
          scoped,
          mocks.api,
          stateOf(type, trusted: trusted),
          _inputs(),
        );
        return built;
      }

      test('of a subscription are closed with its system changes', () async {
        final recipe = await recipeOf(ProfileType.url);

        expect(
          [recipe.inbounds, recipe.system, recipe.hostEffects],
          [false, false, true],
        );
      });

      test('of a trusted subscription stay, and nothing else does', () async {
        final recipe = await recipeOf(ProfileType.url, trusted: true);

        expect([recipe.inbounds, recipe.system], [true, false]);
      });

      test('a Developer build keeps every profile off the host', () async {
        for (final type in [ProfileType.url, ProfileType.file]) {
          final recipe = await recipeOf(
            type,
            trusted: true,
            developerBuild: true,
          );

          expect(recipe.hostEffects, isFalse, reason: '$type');
        }
      });

      test('of a local profile are left as written', () async {
        final recipe = await recipeOf(ProfileType.file);

        expect([recipe.inbounds, recipe.system], [true, true]);
      });

      test('that an apply drops are reported until it keeps them', () async {
        await mockPreferences();
        addTearDown(() => mockPreferences());
        var trusted = false;
        final mocks = mocksReading();
        when(() => _applied(mocks.api)).thenAnswer(
          (_) async => ConfigApplyResult(
            compose: ComposeReport(inbounds: trusted ? 0 : 5),
          ),
        );
        when(() => mocks.api.lastWarnings()).thenAnswer((_) async => const []);
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(
              () => TestProfiles([
                const Profile(id: profileId, autoUpdateDuration: Duration.zero),
              ]),
            ),
            currentProfileIdProvider.overrideWithBuild((_, _) => profileId),
            setupStateProvider.overrideWith(
              (_, _) => stateOf(ProfileType.url, trusted: trusted),
            ),
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(SetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);
        final reported = <IgnoredInboundsNotice?>[];
        scoped.listen(ignoredInboundsProvider, (_, next) => reported.add(next));
        final setup = scoped.read(setupActionProvider.notifier);

        await setup.applyProfile(force: true);
        await setup.applyProfile(force: true);
        expect(reported, [(profileId: profileId, count: 5)]);

        trusted = true;
        scoped.invalidate(setupStateProvider(profileId));
        await setup.applyProfile(force: true);
        expect(reported.last, isNull);
      });
    });

    test(
      'a refresh failure still applies and hands the start its listeners',
      () async {
        final profile = Profile.normal(label: 'p', url: 'http://127.0.0.1:9/');
        final mocks = coreMocks();
        when(() => mocks.api.resetTraffic()).thenAnswer((_) async {});
        when(
          () => _applied(mocks.api),
        ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(_ListeningSetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);

        final action =
            scoped.read(setupActionProvider.notifier) as _ListeningSetupAction;

        expect(await action.setRunning(true, initialize: true), isTrue);

        expect(action.listening, [true]);
        verify(() => _applied(mocks.api)).called(1);
      },
    );

    test('D1 an apply the core took is settled though the start fails to '
        'hand its listeners over, and the start still fails', () async {
      final profile = Profile.normal(label: 'p', url: 'http://127.0.0.1:9/');
      final mocks = coreMocks();
      when(() => mocks.api.resetTraffic()).thenAnswer((_) async {});
      when(
        () => _applied(mocks.api),
      ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(_ListeningSetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      final appliedConfig = globalState.appliedConfig;
      addTearDown(() => globalState.appliedConfig = appliedConfig);
      globalState.appliedConfig = const AppliedUnknown();

      final action =
          scoped.read(setupActionProvider.notifier) as _ListeningSetupAction
            ..handoffFailure = StateError('handoff failed');

      expect(await action.setRunning(true, initialize: true), isFalse);

      verify(() => _applied(mocks.api)).called(1);
      expect(globalState.appliedConfig, isA<AppliedRunning>());
      expect(action.listening, [true, false]);
      expect(scoped.read(runTimeProvider), isNull);
    });

    test('F2209 a missing config is still fetched after its details were '
        'read', () async {
      final overrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = overrides);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.write('proxies: []');
        await request.response.close();
      });
      final profile = Profile.normal(
        label: 'p',
        url: 'http://127.0.0.1:${server.port}/u',
      );
      final mocks = coreMocks();
      when(
        () => _applied(mocks.api),
      ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
      when(
        () => mocks.api.checkFile(),
      ).thenAnswer((_) async => const ProfilePreview());
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      scoped.listen(currentProfileIdProvider, (_, _) {});
      final file = await profile.file;
      expect(await file.getFileInfo(), isNull);

      await scoped.read(setupActionProvider.notifier).applyProfile(force: true);

      expect(await file.readAsString(), 'proxies: []');
      expect(scoped.read(profilesProvider).single.lastUpdateDate, isNotNull);
    });

    for (final change in ['deleted', 'moved']) {
      test('F2194 a profile $change while its missing file downloads stays '
          'that way', () async {
        final overrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = overrides);
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final arrived = Completer<void>();
        final release = Completer<void>();
        addTearDown(() async {
          if (!release.isCompleted) release.complete();
          await server.close(force: true);
        });
        server.listen((request) async {
          arrived.complete();
          await release.future;
          request.response.write('proxies: []');
          await request.response.close();
        });
        final other = Profile.normal(label: 'other');
        final profile = Profile.normal(
          label: 'p',
          url: 'http://127.0.0.1:${server.port}/u',
        );
        final file = File(await appPath.getProfilePath('${profile.id}'));
        final mocks = coreMocks();
        when(
          () => _applied(mocks.api),
        ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
        when(
          () => mocks.api.checkFile(),
        ).thenAnswer((_) async => const ProfilePreview());
        when(() => mocks.api.clearEffect(any())).thenAnswer((_) async {});
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([other, profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(SetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);
        scoped.listen(currentProfileIdProvider, (_, _) {});

        final applying = scoped
            .read(setupActionProvider.notifier)
            .applyProfile(force: true);
        await arrived.future;
        final moved = profile.copyWith(url: 'http://127.0.0.1:9/v');
        if (change == 'deleted') {
          await scoped
              .read(profilesActionProvider.notifier)
              .deleteProfile(profile.id);
        } else {
          scoped.read(profilesProvider.notifier).put(moved);
        }
        release.complete();
        await applying;

        expect(
          scoped.read(profilesProvider),
          change == 'deleted' ? [other] : [other, moved],
        );
        expect(await file.exists(), isFalse);
        expect(
          scoped.read(currentProfileIdProvider),
          change == 'deleted' ? other.id : profile.id,
        );
      });
    }

    test(
      'provider directories it cannot create leave the config applied',
      () async {
        final profile = Profile.normal(label: 'p', url: 'http://127.0.0.1:9/');
        final providersRoot = File(await appPath.getProvidersRootPath());
        final earlierRoot = Directory(providersRoot.path);
        if (await earlierRoot.exists()) {
          await earlierRoot.delete(recursive: true);
        }
        await providersRoot.parent.create(recursive: true);
        await providersRoot.writeAsString('');
        addTearDown(() => providersRoot.delete());
        final mocks = coreMocks();
        when(
          () => _applied(mocks.api),
        ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(SetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);

        final succeeded = await scoped
            .read(setupActionProvider.notifier)
            .applyProfile(force: true);

        expect(succeeded, isTrue);
        verify(() => _applied(mocks.api)).called(1);
      },
    );

    test(
      'a config the Core took carries the external controller and the '
      'host credential, which the Core never reads from the profile',
      () async {
        final profile = Profile.normal(label: 'p', url: 'http://127.0.0.1:9/');
        final mocks = coreMocks();
        when(
          () => _applied(mocks.api),
        ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
        when(() => mocks.api.lastWarnings()).thenAnswer((_) async => const []);
        when(() => mocks.api.patchConfig(any())).thenAnswer((_) async => 1);
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(SetupAction.new),
            hostCredentialProvider.overrideWithValue('h:s'),
          ],
        );
        addTearDown(scoped.dispose);
        scoped.listen(patchClashConfigProvider, (_, _) {});
        scoped
            .read(patchClashConfigProvider.notifier)
            .value = const PatchClashConfig(
          externalController: ExternalControllerStatus.open,
          secret: 's',
        );

        expect(
          await scoped
              .read(setupActionProvider.notifier)
              .applyProfile(force: true),
          isTrue,
        );

        final host =
            verify(
                  () => mocks.api.applyConfig(
                    profile: any(named: 'profile'),
                    selection: any(named: 'selection'),
                    options: any(named: 'options'),
                    host: captureAny(named: 'host'),
                    tailscaleInbound: any(named: 'tailscaleInbound'),
                  ),
                ).captured.single
                as HostSettings;
        expect(host.externalController, '127.0.0.1:9090');
        expect(host.secret, 's');
        expect(host.hostCredential, 'h:s');
        verifyNever(() => mocks.api.patchConfig(any()));
      },
    );

    test('a resume that finds the config already applied still hands the '
        'Core the external controller and the host credential', () async {
      final profile = Profile.normal(label: 'p', url: 'http://127.0.0.1:9/');
      final mocks = coreMocks();
      when(
        () => _applied(mocks.api),
      ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
      when(() => mocks.api.lastWarnings()).thenAnswer((_) async => const []);
      when(() => mocks.api.patchConfig(any())).thenAnswer((_) async => 1);
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(SetupAction.new),
          hostCredentialProvider.overrideWithValue('h:s'),
        ],
      );
      addTearDown(scoped.dispose);
      scoped.listen(patchClashConfigProvider, (_, _) {});
      scoped
          .read(patchClashConfigProvider.notifier)
          .value = const PatchClashConfig(
        externalController: ExternalControllerStatus.open,
        secret: 's',
      );
      final action = scoped.read(setupActionProvider.notifier);
      expect(await action.applyProfile(force: true), isTrue);
      clearInteractions(mocks.api);

      expect(await action.applyProfile(), isTrue);

      verifyNever(() => _applied(mocks.api));
      final patch =
          verify(() => mocks.api.patchConfig(captureAny())).captured.single
              as ConfigPatch;
      expect(patch.host?.externalController, '127.0.0.1:9090');
      expect(patch.host?.secret, 's');
      expect(patch.host?.hostCredential, 'h:s');
      expect(
        (patch.toJson()['options']! as Map).containsKey('mitmTrustedCa'),
        isFalse,
        reason: 'options without it give the CA trust back to the config',
      );
    });

    test('the warnings of a setup are kept, whether the Core took it or '
        'rejected it', () async {
      final profile = Profile.normal(label: 'p', url: 'http://127.0.0.1:9/');
      final mocks = coreMocks();
      const warningInfo = WarningInfo(
        level: 'warning',
        path: 'proxies[1]',
        message: 'unsupported',
      );
      const warning = ConfigWarning(
        level: ConfigWarningLevel.warning,
        path: 'proxies[1]',
        message: 'unsupported',
      );
      var rejecting = false;
      var currentWarnings = <WarningInfo>[warningInfo];
      when(() => _applied(mocks.api)).thenAnswer((_) async {
        if (rejecting) {
          throw CoreMethodException.fromError({
            'message': 'rules[0] error: proxy [Missing] not found',
            'data': {
              'kind': 'rejected',
              'issues': [
                {'message': 'rules[0] error: proxy [Missing] not found'},
              ],
              'fellBack': true,
            },
          });
        }
        return const ConfigApplyResult(digest: 'd');
      });
      when(
        () => mocks.api.lastWarnings(),
      ).thenAnswer((_) async => currentWarnings);
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      scoped.read(coreStatusProvider.notifier).value = CoreStatus.connected;
      final setupAction = scoped.read(setupActionProvider.notifier);

      expect(await setupAction.applyProfile(force: true), isTrue);
      expect(scoped.read(configWarningsStateProvider), [warning]);

      final banners = <String>[];
      final print = debugPrint;
      debugPrint = (message, {wrapWidth}) => banners.add(message ?? '');
      addTearDown(() => debugPrint = print);

      rejecting = true;
      currentWarnings = const [];
      expect(await setupAction.applyProfile(force: true), isFalse);
      expect(scoped.read(configWarningsStateProvider), isEmpty);
      expect(
        banners,
        contains('[APP] banner: rules[0] error: proxy [Missing] not found'),
      );
    });

    test('a rejected config on a start clears stale warnings, marks '
        'sync rejected, and shows the rejection message', () async {
      final profile = Profile.normal(label: 'p', url: 'http://127.0.0.1:9/');
      final mocks = coreMocks();
      when(() => mocks.api.resetTraffic()).thenAnswer((_) async {});
      when(
        () => mocks.api.watchTraffic(intervalMs: any(named: 'intervalMs')),
      ).thenAnswer((_) => const Stream.empty());
      const warningInfo = WarningInfo(
        level: 'warning',
        path: 'inbound-tfo',
        message: 'unsupported',
      );
      const warning = ConfigWarning(
        level: ConfigWarningLevel.warning,
        path: 'inbound-tfo',
        message: 'unsupported',
      );
      var rejecting = false;
      var currentWarnings = <WarningInfo>[warningInfo];
      when(() => _applied(mocks.api)).thenAnswer((_) async {
        if (rejecting) {
          throw CoreMethodException.fromError({
            'message': 'rules[0] error: proxy [Missing] not found',
            'data': {
              'kind': 'rejected',
              'issues': [
                {'message': 'rules[0] error: proxy [Missing] not found'},
              ],
              'fellBack': true,
            },
          });
        }
        return const ConfigApplyResult(digest: 'd');
      });
      when(
        () => mocks.api.lastWarnings(),
      ).thenAnswer((_) async => currentWarnings);
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(_ListeningSetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      scoped.read(coreStatusProvider.notifier).value = CoreStatus.connected;
      final setupAction =
          scoped.read(setupActionProvider.notifier) as _ListeningSetupAction;

      expect(await setupAction.applyProfile(force: true), isTrue);
      expect(scoped.read(configWarningsStateProvider), [warning]);

      final banners = <String>[];
      final print = debugPrint;
      debugPrint = (message, {wrapWidth}) => banners.add(message ?? '');
      addTearDown(() => debugPrint = print);

      rejecting = true;
      currentWarnings = const [];
      expect(await setupAction.setRunning(true, initialize: true), isFalse);
      expect(setupAction.listening.first, isTrue);
      expect(scoped.read(coreStateSyncProvider).rejected, isTrue);
      expect(scoped.read(configWarningsStateProvider), isEmpty);
      expect(
        banners,
        contains('[APP] banner: rules[0] error: proxy [Missing] not found'),
      );
      expect(
        banners.where((line) => line.contains('ParallelWaitError')),
        isEmpty,
      );
    });

    test(
      'an apply that succeeds while the start handoff fails clears rejected and '
      'resumes state sync',
      () async {
        final profile = Profile.normal(label: 'p', url: 'http://127.0.0.1:9/');
        final mocks = coreMocks();
        when(() => mocks.api.resetTraffic()).thenAnswer((_) async {});
        when(
          () => mocks.api.watchTraffic(intervalMs: any(named: 'intervalMs')),
        ).thenAnswer((_) => const Stream.empty());
        var rejecting = true;
        when(() => _applied(mocks.api)).thenAnswer((_) async {
          if (rejecting) {
            throw CoreMethodException.fromError({
              'message': 'rules[0] error: proxy [Missing] not found',
              'data': {
                'kind': 'rejected',
                'issues': [
                  {'message': 'rules[0] error: proxy [Missing] not found'},
                ],
                'fellBack': true,
              },
            });
          }
          return const ConfigApplyResult(digest: 'd');
        });
        when(() => mocks.api.lastWarnings()).thenAnswer((_) async => const []);
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(_ListeningSetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);
        scoped.read(coreStatusProvider.notifier).value = CoreStatus.connected;
        final setupAction =
            scoped.read(setupActionProvider.notifier) as _ListeningSetupAction;
        final sync = scoped.read(coreStateSyncProvider);

        expect(await setupAction.applyProfile(force: true), isFalse);
        expect(sync.rejected, isTrue);
        expect(sync.resync(), isNull);

        rejecting = false;
        setupAction.handoffFailure = StateError('vpn refused');
        expect(await setupAction.setRunning(true, initialize: true), isFalse);
        expect(sync.rejected, isFalse);
        expect(sync.profileId, profile.id);
        expect(sync.resync(), isNotNull);
      },
    );

    test('a profile build failure that applies empty config while '
        'the start\'s handoff fails marks sync rejected', () async {
      await mockPreferences();
      addTearDown(() => mockPreferences());
      final profile = Profile.normal(label: 'broken');
      final mocks = coreMocks();
      when(() => mocks.api.resetTraffic()).thenAnswer((_) async {});
      when(
        () => mocks.api.previewProfile(any(), document: any(named: 'document')),
      ).thenThrow(Exception('broken yaml'));
      when(
        () => _applied(mocks.api),
      ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith(
            (_, profileId) =>
                nullProfileSetupState.copyWith(profileId: profileId),
          ),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(_ListeningSetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      final sync = scoped.read(coreStateSyncProvider);

      final action =
          scoped.read(setupActionProvider.notifier) as _ListeningSetupAction
            ..handoffFailure = StateError('vpn refused');
      expect(await action.setRunning(true, initialize: true), isFalse);
      expect(sync.rejected, isTrue);
      expect(sync.profileId, isNull);
      expect(sync.resync(), isNull);
    });

    test(
      'a fallback the Core took while the start handoff fails is recorded as '
      'a fallback',
      () async {
        await mockPreferences();
        addTearDown(() => mockPreferences());
        final profile = Profile.normal(label: 'broken');
        final mocks = coreMocks();
        when(() => mocks.api.resetTraffic()).thenAnswer((_) async {});
        when(
          () =>
              mocks.api.previewProfile(any(), document: any(named: 'document')),
        ).thenThrow(Exception('broken yaml'));
        when(
          () => _applied(mocks.api),
        ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupStateProvider.overrideWith(
              (_, profileId) =>
                  nullProfileSetupState.copyWith(profileId: profileId),
            ),
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(_ListeningSetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);

        final action =
            scoped.read(setupActionProvider.notifier) as _ListeningSetupAction
              ..handoffFailure = StateError('vpn refused');
        expect(await action.setRunning(true, initialize: true), isFalse);

        expect(globalState.appliedConfig, isA<AppliedFallback>());
      },
    );

    test('a resume that finds the config already applied still shows the '
        'warnings the Core kept from it', () async {
      final profile = Profile.normal(label: 'p', url: 'http://127.0.0.1:9/');
      final mocks = coreMocks();
      when(
        () => _applied(mocks.api),
      ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
      when(() => mocks.api.patchConfig(any())).thenAnswer((_) async => 1);
      when(() => mocks.api.lastWarnings()).thenAnswer(
        (_) async => const [
          WarningInfo(level: 'warning', path: 'proxies[1]', message: 'x'),
        ],
      );
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      scoped.read(coreStatusProvider.notifier).value = CoreStatus.connected;
      final action = scoped.read(setupActionProvider.notifier);
      expect(await action.applyProfile(force: true), isTrue);
      scoped.read(configWarningsStateProvider.notifier).value = const [];
      clearInteractions(mocks.api);

      expect(await action.applyProfile(), isTrue);

      verifyNever(() => _applied(mocks.api));
      expect(scoped.read(configWarningsStateProvider), const [
        ConfigWarning(
          level: ConfigWarningLevel.warning,
          path: 'proxies[1]',
          message: 'x',
        ),
      ]);
    });

    test('a setup against a Core marked stopped leaves no warnings beside '
        'it', () async {
      final profile = Profile.normal(label: 'p', url: 'http://127.0.0.1:9/');
      final mocks = coreMocks();
      when(
        () => _applied(mocks.api),
      ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
      when(() => mocks.api.lastWarnings()).thenAnswer(
        (_) async => const [
          WarningInfo(level: 'warning', path: 'proxies[1]', message: 'x'),
        ],
      );
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);

      expect(
        await scoped.read(setupActionProvider.notifier).applyProfile(),
        isTrue,
      );
      expect(scoped.read(coreStatusProvider), CoreStatus.disconnected);
      expect(scoped.read(configWarningsStateProvider), isEmpty);
    });

    test(
      'a Core that cannot report warnings leaves the setup applied',
      () async {
        final profile = Profile.normal(label: 'p', url: 'http://127.0.0.1:9/');
        final mocks = coreMocks();
        when(
          () => _applied(mocks.api),
        ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
        when(() => mocks.api.lastWarnings()).thenThrow(
          const CoreMethodException(code: 'core_unavailable', message: 'gone'),
        );
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(SetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);

        expect(
          await scoped
              .read(setupActionProvider.notifier)
              .applyProfile(force: true),
          isTrue,
        );
        expect(scoped.read(configWarningsStateProvider), isEmpty);
      },
    );

    test(
      'a profile that fails to build has the Core install its fallback',
      () async {
        await mockPreferences();
        addTearDown(() => mockPreferences());
        final profile = Profile.normal(label: 'p');
        final mocks = coreMocks();
        when(
          () =>
              mocks.api.previewProfile(any(), document: any(named: 'document')),
        ).thenThrow(Exception('broken yaml'));
        ApplyProfile? pushed;
        when(() => _applied(mocks.api)).thenAnswer((call) async {
          pushed = call.namedArguments[#profile] as ApplyProfile;
          return const ConfigApplyResult(digest: 'd');
        });
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupStateProvider.overrideWith(
              (_, profileId) =>
                  nullProfileSetupState.copyWith(profileId: profileId),
            ),
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(SetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);
        var resyncs = 0;
        final sync = scoped.read(coreStateSyncProvider);
        sync.onApplied = () {
          if (sync.resync() != null) {
            resyncs++;
          }
        };

        final succeeded = await scoped
            .read(setupActionProvider.notifier)
            .applyProfile(force: true);

        expect(succeeded, isFalse);
        expect(
          pushed,
          isA<FallbackProfile>().having(
            (profile) => profile.reason,
            'reason',
            contains('broken yaml'),
          ),
        );
        expect(scoped.read(currentProfileIdProvider), profile.id);
        expect(sync.rejected, isTrue);
        expect(sync.resync(), isNull);
        expect(resyncs, 0);
      },
    );

    test(
      'a Developer build sends a recipe that keeps the profile off the host',
      () async {
        final profile = Profile.normal(label: 'p');
        final mocks = coreMocks();
        when(
          () =>
              mocks.api.previewProfile(any(), document: any(named: 'document')),
        ).thenAnswer((_) async => _previewed());
        Recipe? pushed;
        when(() => _applied(mocks.api)).thenAnswer((invocation) async {
          pushed =
              (invocation.namedArguments[#profile] as ComposeProfile).recipe;
          return const ConfigApplyResult(digest: 'd');
        });
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupStateProvider.overrideWith(
              (_, profileId) =>
                  nullProfileSetupState.copyWith(profileId: profileId),
            ),
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(SetupAction.new),
            isDeveloperBuildProvider.overrideWithValue(true),
          ],
        );
        addTearDown(scoped.dispose);
        scoped
            .read(patchClashConfigProvider.notifier)
            .update(
              (state) => state.copyWith(
                externalController: ExternalControllerStatus.open,
              ),
            );

        final succeeded = await scoped
            .read(setupActionProvider.notifier)
            .applyProfile(force: true);

        expect(succeeded, isTrue);
        expect(pushed?.hostEffects, isFalse);
        expect(jsonEncode(pushed?.toJson()), isNot(contains('9090')));
      },
    );

    test('custom exits go mapped, or to resolve by default', () async {
      final profile = Profile.normal(label: 'p');
      final mocks = coreMocks();
      when(
        () => mocks.api.previewProfile(any(), document: any(named: 'document')),
      ).thenAnswer((_) async => _previewed());
      Recipe? pushed;
      when(() => _applied(mocks.api)).thenAnswer((invocation) async {
        pushed = (invocation.namedArguments[#profile] as ComposeProfile).recipe;
        return const ConfigApplyResult(digest: 'd');
      });
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith(
            (_, profileId) => nullProfileSetupState.copyWith(
              profileId: profileId,
              addedRules: const [
                Rule(
                  ruleAction: RuleAction.DOMAIN,
                  content: 'a.example',
                  ruleTarget: 'Media',
                  customExit: true,
                ),
                Rule(
                  ruleAction: RuleAction.DOMAIN,
                  content: 'b.example',
                  ruleTarget: 'AI',
                  customExit: true,
                ),
              ],
              exitTargets: const {'AI': 'HK'},
            ),
          ),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);

      expect(
        await scoped
            .read(setupActionProvider.notifier)
            .applyProfile(force: true),
        isTrue,
      );
      final rules = pushed!.patch.singleWhere(
        (entry) => entry.op == PatchOp.prepend && entry.path.single == 'rules',
      );
      expect(rules.value, [
        {
          'rule': 'DOMAIN,a.example',
          'outbound': ['Media'],
          'otherwise': 'match',
        },
        'DOMAIN,b.example,HK',
      ]);
    });

    test('leaving an editor rebuilds the profile only once its inputs '
        'differ from the applied config', () async {
      final profile = Profile.normal(label: 'p');
      final mocks = coreMocks();
      when(
        () => mocks.api.previewProfile(any(), document: any(named: 'document')),
      ).thenAnswer((_) async => _previewed());
      when(
        () => _applied(mocks.api),
      ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
      var setupState = nullProfileSetupState.copyWith(profileId: profile.id);
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith((_, _) => setupState),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      final setupAction = scoped.read(setupActionProvider.notifier);
      Future<void> leaveEditor() async {
        setupAction.autoApplyProfile();
        SchedulerBinding.instance
          ..handleBeginFrame(null)
          ..handleDrawFrame();
        await pumpEventQueue();
      }

      await setupAction.applyProfile(force: true);
      verify(
        () => mocks.api.previewProfile(any(), document: any(named: 'document')),
      ).called(1);

      await leaveEditor();
      verifyNever(
        () => mocks.api.previewProfile(any(), document: any(named: 'document')),
      );

      setupState = setupState.copyWith(exitTargets: {'MATCH': 'DIRECT'});
      scoped.invalidate(setupStateProvider);
      await leaveEditor();
      verify(
        () => mocks.api.previewProfile(any(), document: any(named: 'document')),
      ).called(1);
      // Queued behind the rebuild: one that outlasts the pump would compare
      // against the md5 tearDown resets and push into a disposed container.
      await setupAction.applyProfile();
    });

    test('a debounced apply waits as long as the last push to the Core took, '
        'whatever an apply that sent nothing took since', () async {
      final profile = Profile.normal(label: 'p');
      final mocks = coreMocks();
      when(
        () => mocks.api.previewProfile(any(), document: any(named: 'document')),
      ).thenAnswer((_) async => _previewed());
      when(() => _applied(mocks.api)).thenAnswer((_) async {
        await Future<void>.delayed(const Duration(seconds: 1));
        return const ConfigApplyResult(digest: 'd');
      });
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith(
            (_, _) => nullProfileSetupState.copyWith(profileId: profile.id),
          ),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(_UnflooredDebounceSetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      final setupAction = scoped.read(setupActionProvider.notifier);

      await setupAction.applyProfile(force: true);
      await setupAction.applyProfile();
      verify(() => _applied(mocks.api)).called(1);
      clearInteractions(mocks.api);

      setupAction.applyProfileDebounce(silence: true, force: true);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      verifyNever(
        () => mocks.api.previewProfile(any(), document: any(named: 'document')),
      );
      await Future<void>.delayed(const Duration(seconds: 1));
      verify(
        () => mocks.api.previewProfile(any(), document: any(named: 'document')),
      ).called(1);
      // Queued behind the forced push, so the container outlives it.
      await setupAction.applyProfile();
    });

    test('a slow push holds a debounced apply back no longer than the '
        'ceiling', () async {
      final profile = Profile.normal(label: 'p');
      final mocks = coreMocks();
      when(
        () => mocks.api.previewProfile(any(), document: any(named: 'document')),
      ).thenAnswer((_) async => _previewed());
      when(() => _applied(mocks.api)).thenAnswer((_) async {
        await Future<void>.delayed(const Duration(seconds: 1));
        return const ConfigApplyResult(digest: 'd');
      });
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith(
            (_, _) => nullProfileSetupState.copyWith(profileId: profile.id),
          ),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(_CappedDebounceSetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      final setupAction = scoped.read(setupActionProvider.notifier);

      await setupAction.applyProfile(force: true);
      clearInteractions(mocks.api);

      setupAction.applyProfileDebounce(silence: true, force: true);
      await Future<void>.delayed(const Duration(milliseconds: 650));
      verify(
        () => mocks.api.previewProfile(any(), document: any(named: 'document')),
      ).called(1);
      await setupAction.applyProfile();
    });

    test('a config the Core already runs is not pushed again', () async {
      final profile = Profile.normal(label: 'p');
      final mocks = coreMocks();
      when(
        () => mocks.api.previewProfile(any(), document: any(named: 'document')),
      ).thenAnswer((_) async => _previewed());
      when(
        () => _applied(mocks.api),
      ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith(
            (_, _) => nullProfileSetupState.copyWith(profileId: profile.id),
          ),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      final setupAction = scoped.read(setupActionProvider.notifier);
      await setupAction.applyProfile(force: true);
      final counts = globalState.lastConfigCounts;
      expect(counts, isNotNull);

      expect(await setupAction.applyProfile(), isTrue);
      expect(globalState.lastConfigCounts, counts);
      verify(() => _applied(mocks.api)).called(1);
    });

    test('a config the Core rejected is pushed again once reverted, and the '
        'groups follow the Core through both', () async {
      final profile = Profile.normal(label: 'p');
      final mocks = coreMocks();
      final profileProxies = ProxyGroupsDto(
        order: const ['Proxy', 'GLOBAL'],
        groups: [
          _groupInfo('Proxy', all: const ['HK-01']),
          _groupInfo('GLOBAL', hidden: true, all: const ['Proxy']),
        ],
        nodes: const [NodeInfo(name: 'HK-01', type: 'ss')],
      );
      final fallbackProxies = ProxyGroupsDto(
        order: const ['GLOBAL'],
        groups: [
          _groupInfo('GLOBAL', hidden: true, all: const ['DIRECT']),
        ],
        nodes: const [NodeInfo(name: 'DIRECT', type: 'Direct')],
      );
      var rejecting = false;
      var coreProxies = profileProxies;
      final worker = ProxyWorker();
      addTearDown(worker.close);
      when(
        () => mocks.api.previewProfile(any(), document: any(named: 'document')),
      ).thenAnswer((_) async => _previewed());
      when(() => mocks.api.providers()).thenAnswer((_) async => []);
      when(() => _applied(mocks.api)).thenAnswer((_) async {
        if (rejecting) {
          coreProxies = fallbackProxies;
          throw CoreMethodException.fromError({
            'message': 'invalid hosts',
            'data': {
              'kind': 'rejected',
              'issues': [
                {'message': 'invalid hosts'},
              ],
              'fellBack': true,
            },
          });
        }
        coreProxies = profileProxies;
        return const ConfigApplyResult(digest: 'd');
      });
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith(
            (_, profileId) =>
                nullProfileSetupState.copyWith(profileId: profileId),
          ),
          proxyWorkerProvider.overrideWithValue(worker),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      final setupAction = scoped.read(setupActionProvider.notifier);
      List<String> shownGroups() => [
        for (final group in scoped.read(currentGroupsStateProvider).value)
          group.name,
      ];
      void setHosts(Map<String, String> hosts) {
        scoped
            .read(patchClashConfigProvider.notifier)
            .update((state) => state.copyWith(hosts: hosts));
      }

      // The Core's change reaches the app after the apply has returned.
      Future<void> watchReports() {
        worker.apply(DecodedProxiesReset(coreProxies));
        return scoped.read(proxiesActionProvider.notifier).updateGroups();
      }

      final originalHosts = scoped.read(patchClashConfigProvider).hosts;
      expect(await setupAction.applyProfile(force: true), isTrue);
      await watchReports();
      expect(shownGroups(), ['Proxy']);

      rejecting = true;
      setHosts({'example.com': 'not-an-address'});
      expect(await setupAction.applyProfile(), isFalse);
      await watchReports();
      expect(shownGroups(), isEmpty);

      rejecting = false;
      setHosts(originalHosts);
      expect(await setupAction.applyProfile(), isTrue);
      verify(() => _applied(mocks.api)).called(3);
      await watchReports();
      expect(shownGroups(), ['Proxy']);
    });

    test('a push that fails leaves nothing applied, so the config it was '
        'replacing is pushed again', () async {
      final profile = Profile.normal(label: 'p');
      final mocks = coreMocks();
      var failing = false;
      when(
        () => mocks.api.previewProfile(any(), document: any(named: 'document')),
      ).thenAnswer((_) async => _previewed());
      when(() => _applied(mocks.api)).thenAnswer((_) async {
        if (failing) {
          throw const CoreMethodException(
            code: 'core_unavailable',
            message: 'gone',
          );
        }
        return const ConfigApplyResult(digest: 'd');
      });
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith(
            (_, _) => nullProfileSetupState.copyWith(profileId: profile.id),
          ),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      final setupAction = scoped.read(setupActionProvider.notifier);
      void setHosts(Map<String, String> hosts) {
        scoped
            .read(patchClashConfigProvider.notifier)
            .update((state) => state.copyWith(hosts: hosts));
      }

      final originalHosts = scoped.read(patchClashConfigProvider).hosts;
      expect(await setupAction.applyProfile(force: true), isTrue);

      failing = true;
      setHosts({'example.com': '127.0.0.1'});
      expect(await setupAction.applyProfile(), isFalse);
      expect(globalState.appliedConfig, isA<AppliedUnknown>());

      failing = false;
      setHosts(originalHosts);
      expect(await setupAction.applyProfile(), isTrue);
      verify(() => _applied(mocks.api)).called(3);
    });

    test('every apply carries the inbound ports, and a change of them alone '
        'is applied', () async {
      final profile = Profile.normal(label: 'p');
      final mocks = coreMocks();
      when(
        () => mocks.api.previewProfile(any(), document: any(named: 'document')),
      ).thenAnswer((_) async => _previewed());
      final sent = <Object?>[];
      when(() => _applied(mocks.api)).thenAnswer((invocation) async {
        sent.add(invocation.namedArguments[#tailscaleInbound]);
        return const ConfigApplyResult(digest: 'd');
      });
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith(
            (_, profileId) =>
                nullProfileSetupState.copyWith(profileId: profileId),
          ),
          tailscaleSettingProvider.overrideWithBuild(
            (_, _) => const Tailscale(enable: true, hostname: 'desk'),
          ),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      addTearDown(() => globalState.appliedConfig = const AppliedUnknown());
      scoped.listen(tailscaleSettingProvider, (_, _) {});
      final settings = scoped.read(tailscaleSettingProvider.notifier);
      final action = scoped.read(setupActionProvider.notifier);
      Map<String, Object> ports(List<int> tcp, List<int> udp) => {
        'tcp': tcp,
        'udp': udp,
      };

      expect(await action.applyProfile(force: true), isTrue);
      expect(sent, [ports([], [])]);
      settings.update(
        (s) => s.copyWith(
          inbound: const TailscaleInbound(tcp: [22], udp: [53]),
        ),
      );
      expect(await action.applyProfile(), isTrue);
      expect(sent.skip(1), [
        ports([22], [53]),
      ]);
      expect(await action.applyProfile(), isTrue);
      expect(sent, hasLength(2));
      settings.update(
        (s) => s.copyWith(inbound: const TailscaleInbound(tcp: [22])),
      );
      expect(await action.applyProfile(), isTrue);
      expect(sent.skip(2), [
        ports([22], []),
      ]);
    });

    group('a rejection that left the Core on its config', () {
      late CoreMocks mocks;
      late ProviderContainer scoped;
      late SetupAction action;
      late TailscaleSetting settings;
      late DesktopCoreSession session;
      late bool refusing;
      late int pushes;

      void ports(List<int> tcp) => settings.update(
        (s) => s.copyWith(inbound: TailscaleInbound(tcp: tcp)),
      );

      setUp(() async {
        await mockPreferences();
        addTearDown(() => mockPreferences());
        final old = globalState.appliedConfig;
        addTearDown(() => globalState.appliedConfig = old);
        final profile = Profile.normal(label: 'p');
        mocks = coreMocks();
        session = _session(1);
        refusing = false;
        pushes = 0;
        when(() => mocks.backend.session).thenAnswer((_) => session);
        when(
          () =>
              mocks.api.previewProfile(any(), document: any(named: 'document')),
        ).thenAnswer((_) async => _previewed());
        when(() => mocks.api.lastWarnings()).thenAnswer((_) async => const []);
        when(() => mocks.api.patchConfig(any())).thenAnswer((_) async => 1);
        when(() => mocks.api.providers()).thenAnswer((_) async => const []);
        when(() => _applied(mocks.api)).thenAnswer((_) async {
          pushes++;
          if (refusing) {
            throw CoreMethodException.fromError({
              'message': 'port 7890 is where this core listens',
              'data': {
                'kind': 'rejected',
                'issues': [
                  {'message': 'port 7890 is where this core listens'},
                ],
              },
            });
          }
          return const ConfigApplyResult(digest: 'd');
        });
        scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupStateProvider.overrideWith(
              (_, profileId) =>
                  nullProfileSetupState.copyWith(profileId: profileId),
            ),
            tailscaleSettingProvider.overrideWithBuild(
              (_, _) => const Tailscale(enable: true, hostname: 'desk'),
            ),
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(SetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);
        scoped.listen(tailscaleSettingProvider, (_, _) {});
        scoped.read(coreStatusProvider.notifier).value = CoreStatus.connected;
        settings = scoped.read(tailscaleSettingProvider.notifier);
        action = scoped.read(setupActionProvider.notifier);
        expect(await action.applyProfile(force: true), isTrue);
      });

      test('keeps the applied config, and is shown', () async {
        final applied = globalState.appliedConfig;
        final banners = <String>[];
        final print = debugPrint;
        debugPrint = (message, {wrapWidth}) => banners.add(message ?? '');
        addTearDown(() => debugPrint = print);

        refusing = true;
        ports([7890]);
        expect(await action.applyProfile(), isFalse);

        expect(pushes, 2);
        expect(
          banners,
          contains('[APP] banner: port 7890 is where this core listens'),
        );
        expect(globalState.appliedConfig, same(applied));
        expect(scoped.read(coreStateSyncProvider).rejected, isFalse);
        ports([]);
        expect(await action.applyProfile(), isTrue);
        expect(pushes, 2);
      });

      test('a push that fails any other way leaves nothing recorded', () async {
        when(() => _applied(mocks.api)).thenThrow(StateError('gone'));
        ports([7890]);
        expect(await action.applyProfile(), isFalse);
        expect(globalState.appliedConfig, isA<AppliedUnknown>());
      });

      test('keeps nothing recorded for the Core before a restart', () async {
        refusing = true;
        session = _session(2);
        ports([7890]);
        expect(await action.applyProfile(), isFalse);

        expect(globalState.appliedConfig, isA<AppliedUnknown>());
        refusing = false;
        ports([]);
        expect(await action.applyProfile(), isTrue);
        expect(pushes, 3);
      });
    });

    test('a profile file stays in the Core, which is handed its recipe and '
        'not handed it again while nothing changed', () async {
      final profile = Profile.normal(label: 'p');
      final mocks = coreMocks();
      var digest = 'first';
      when(
        () => mocks.api.previewProfile(any(), document: any(named: 'document')),
      ).thenAnswer(
        (_) async => _previewed(
          digest: digest,
          matchRules: const ['MATCH,DIRECT', 'MATCH,Proxy'],
          proxies: 3,
          proxyGroups: 2,
          rules: 5,
        ),
      );
      final pushed = <Recipe>[];
      when(() => _applied(mocks.api)).thenAnswer((invocation) async {
        pushed.add(
          (invocation.namedArguments[#profile] as ComposeProfile).recipe,
        );
        return ConfigApplyResult(digest: digest);
      });
      final configFile = File(join(await appPath.homeDirPath, 'config.yaml'));
      await configFile.writeAsString('previous');
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith(
            (_, profileId) => nullProfileSetupState.copyWith(
              profileId: profileId,
              addedRules: [
                Rule.parse(
                  'DOMAIN,added.test,MATCH',
                ).copyWith(customExit: true),
              ],
            ),
          ),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      final setupAction = scoped.read(setupActionProvider.notifier);
      addTearDown(() => globalState.appliedConfig = const AppliedUnknown());

      expect(await setupAction.applyProfile(force: true), isTrue);

      final recipe = pushed.single;
      expect(recipe.source, await appPath.getProfilePath('${profile.id}'));
      expect(
        recipe.patch
            .singleWhere((entry) => entry.op == PatchOp.prepend)
            .toJson(),
        {
          'op': 'prepend',
          'path': '/rules',
          'value': [
            {
              'rule': 'DOMAIN,added.test',
              'outbound': ['MATCH'],
              'otherwise': 'match',
            },
          ],
        },
      );
      expect(await configFile.readAsString(), 'previous');
      expect(globalState.lastConfigCounts, (groups: 2, proxies: 3, rules: 5));

      await setupAction.applyProfile();
      expect(pushed, hasLength(1));

      digest = 'second';
      await setupAction.applyProfile();
      expect(pushed, hasLength(2));

      scoped
          .read(patchClashConfigProvider.notifier)
          .update((state) => state.copyWith(mixedPort: 7899));
      await setupAction.applyProfile();
      expect(pushed, hasLength(3));

      when(() => _applied(mocks.api)).thenAnswer(
        (_) async => throw CoreMethodException.fromError({
          'message': 'rejected',
          'data': {
            'kind': 'rejected',
            'issues': [
              {'message': 'rejected'},
            ],
            'fellBack': true,
          },
        }),
      );
      digest = 'third';
      expect(await setupAction.applyProfile(), isFalse);
      expect(globalState.lastConfigCounts, (groups: 0, proxies: 0, rules: 0));
    });

    group('an apply is skipped', () {
      const recipe = Recipe(source: '/p.yaml');
      const options = CoreOptions(testUrl: 'https://a.test');
      ApplyKey key({
        String? digest = 'd',
        Recipe recipe = recipe,
        TailscaleInbound inbound = const TailscaleInbound(),
        Map<String, Object?> host = const {'secret': 's'},
        CoreOptions options = options,
      }) => (
        digest: digest,
        recipe: recipe,
        tailscaleInbound: inbound,
        host: host,
        options: options,
      );
      AppliedConfig running(ApplyKey key) => AppliedRunning(key, (
        counts: noConfigCounts,
        inputs: (nullProfileSetupState, _inputs(), options),
      ));

      test('only for the same digest, recipe and settings beside them', () {
        expect(canSkipApply(running(key()), key()), isTrue);
        expect(canSkipApply(running(key()), key(digest: 'e')), isFalse);
        expect(
          canSkipApply(
            running(key()),
            key(
              recipe: recipe.withPatch(const [
                PatchEntry.replace(['mode'], 'global'),
              ], hostEffects: true),
            ),
          ),
          isFalse,
        );
        expect(
          canSkipApply(
            running(key()),
            key(inbound: const TailscaleInbound(tcp: [22])),
          ),
          isFalse,
        );
        expect(
          canSkipApply(running(key()), key(host: const {'secret': 't'})),
          isFalse,
        );
        expect(
          canSkipApply(
            running(key()),
            key(options: const CoreOptions(testUrl: 'https://b.test')),
          ),
          isFalse,
        );
      });

      test('never without a digest or a running config', () {
        expect(
          canSkipApply(running(key(digest: null)), key(digest: null)),
          isFalse,
        );
        expect(canSkipApply(const AppliedFallback(), key()), isFalse);
        expect(canSkipApply(const AppliedUnknown(), key()), isFalse);
      });
    });

    group('the progress bar', () {
      const settled = Duration(milliseconds: 1100);

      Future<
        ({
          ProviderContainer container,
          SetupAction action,
          List<bool> atInspect,
          List<bool> atApply,
        })
      >
      scene(
        CoreMocks mocks,
        Profile profile, {
        List<Override> extra = const [],
      }) async {
        final api = mocks.api;
        final atInspect = <bool>[];
        final atApply = <bool>[];
        late ProviderContainer scoped;
        bool loading() => scoped.read(loadingProvider(LoadingTag.proxies));
        when(
          () => api.previewProfile(any(), document: any(named: 'document')),
        ).thenAnswer((_) async {
          atInspect.add(loading());
          return _previewed();
        });
        when(() => _applied(api)).thenAnswer((_) async {
          atApply.add(loading());
          return const ConfigApplyResult(digest: 'd');
        });
        when(() => api.providers()).thenAnswer((_) async => const []);
        scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupStateProvider.overrideWith(
              (_, profileId) =>
                  nullProfileSetupState.copyWith(profileId: profileId),
            ),
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(SetupAction.new),
            ...extra,
          ],
        );
        addTearDown(scoped.dispose);
        globalState.container = scoped;
        addTearDown(() => globalState.appliedConfig = const AppliedUnknown());
        return (
          container: scoped,
          action: scoped.read(setupActionProvider.notifier),
          atInspect: atInspect,
          atApply: atApply,
        );
      }

      test('runs from the first Core read to the end of the push', () async {
        final mocks = coreMocks();
        final run = await scene(mocks, Profile.normal(label: 'p'));

        expect(await run.action.applyProfile(force: true), isTrue);

        expect(run.atInspect, [true]);
        expect(run.atApply, [true]);
        await Future<void>.delayed(settled);
        expect(run.container.read(loadingProvider(LoadingTag.proxies)), false);
      });

      test('covers a profile the Core finds unchanged, then ends', () async {
        final mocks = coreMocks();
        final run = await scene(mocks, Profile.normal(label: 'p'));
        await run.action.applyProfile(force: true);
        await Future<void>.delayed(settled);

        await run.action.applyProfile();

        expect(run.atInspect, [true, true]);
        expect(run.atApply, hasLength(1));
        await Future<void>.delayed(settled);
        expect(run.container.read(loadingProvider(LoadingTag.proxies)), false);
      });

      test('ends when the params fail to read, and the error reaches the '
          'caller without a push', () async {
        final mocks = coreMocks();
        final run = await scene(
          mocks,
          Profile.normal(label: 'p'),
          extra: [
            coreOptionsProvider.overrideWith(
              (_) => throw StateError('unreadable'),
            ),
          ],
        );

        await expectLater(
          run.action.applyProfile(force: true),
          throwsA(isA<ProviderException>()),
        );

        expect(run.atApply, isEmpty);
        await Future<void>.delayed(settled);
        expect(run.container.read(loadingProvider(LoadingTag.proxies)), false);
      });

      test('ends when the push fails', () async {
        final mocks = coreMocks();
        final run = await scene(mocks, Profile.normal(label: 'p'));
        when(
          () => _applied(mocks.api),
        ).thenAnswer((_) async => throw StateError('refused'));

        expect(await run.action.applyProfile(force: true), isFalse);

        await Future<void>.delayed(settled);
        expect(run.container.read(loadingProvider(LoadingTag.proxies)), false);
      });
    });

    test('the preview shows the config the Core makes', () async {
      final profile = Profile.normal(label: 'p');
      final mocks = coreMocks();
      when(
        () => mocks.api.previewProfile(any(), document: any(named: 'document')),
      ).thenAnswer((call) async {
        final document = call.namedArguments[#document] as bool;
        return ProfilePreview(document: document ? 'proxies: []\n' : null);
      });
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          setupStateProvider.overrideWith(
            (_, profileId) =>
                nullProfileSetupState.copyWith(profileId: profileId),
          ),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);

      final yaml = await scoped
          .read(setupActionProvider.notifier)
          .getProfileWithId(profile.id);

      expect(yaml, 'proxies: []\n');
    });

    test('a desktop start, stop and start again each reach the engine once, in '
        'that order', () async {
      final mocks = coreMocks();
      final engine = <String>[];
      when(() => mocks.api.startEngine()).thenAnswer((_) async {
        engine.add('start');
      });
      when(() => mocks.api.stopEngine()).thenAnswer((_) async {
        engine.add('stop');
      });
      when(() => mocks.api.resetTraffic()).thenAnswer((_) async {});
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          commonActionProvider.overrideWith(TestCommonAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      scoped.read(initProvider.notifier).value = true;
      final setup = scoped.read(setupActionProvider.notifier);

      await setup.setRunning(true);
      expect(engine, ['start']);
      expect(scoped.read(isStartProvider), isTrue);

      await setup.setRunning(false);
      expect(engine, ['start', 'stop']);
      expect(scoped.read(isStartProvider), isFalse);

      await setup.setRunning(true);
      expect(engine, ['start', 'stop', 'start']);

      await setup.setRunning(false);
      expect(engine, ['start', 'stop', 'start', 'stop']);
    });

    test(
      'a start applies the profile again only once its inputs changed',
      () async {
        final profile = Profile.normal(label: 'p');
        final mocks = coreMocks();
        when(
          () =>
              mocks.api.previewProfile(any(), document: any(named: 'document')),
        ).thenAnswer((_) async => _previewed());
        when(
          () => _applied(mocks.api),
        ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
        when(() => mocks.api.startEngine()).thenAnswer((_) async {});
        when(() => mocks.api.stopEngine()).thenAnswer((_) async {});
        when(() => mocks.api.resetTraffic()).thenAnswer((_) async {});
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupStateProvider.overrideWith(
              (_, profileId) =>
                  nullProfileSetupState.copyWith(profileId: profileId),
            ),
            coreHandlerProvider.overrideWithValue(mocks.controller),
            commonActionProvider.overrideWith(TestCommonAction.new),
            setupActionProvider.overrideWith(_UnflooredDebounceSetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);
        scoped.read(initProvider.notifier).value = true;
        final setupAction = scoped.read(setupActionProvider.notifier);
        await setupAction.applyProfile(force: true);
        verify(() => _applied(mocks.api)).called(1);

        await setupAction.setRunning(true);
        await Future<void>.delayed(const Duration(milliseconds: 800));
        verifyNever(() => _applied(mocks.api));

        await setupAction.setRunning(false);
        scoped.read(patchClashConfigProvider.notifier).value = scoped
            .read(patchClashConfigProvider)
            .copyWith(testUrl: 'https://example.com/204');
        await setupAction.setRunning(true);
        await Future<void>.delayed(const Duration(milliseconds: 800));
        verify(() => _applied(mocks.api)).called(1);
        await setupAction.setRunning(false);
      },
    );

    test('a Tailscale change whose apply a stop dropped reaches the Core with '
        'the next start', () async {
      final profile = Profile.normal(label: 'p');
      final mocks = coreMocks();
      when(
        () => mocks.api.previewProfile(any(), document: any(named: 'document')),
      ).thenAnswer((_) async => _previewed());
      final meshes = <Object?>[];
      final reapplied = Completer<void>();
      when(() => _applied(mocks.api)).thenAnswer((invocation) async {
        meshes.add(_patchedOf(invocation, 'mesh'));
        if (meshes.length == 2) {
          reapplied.complete();
        }
        return const ConfigApplyResult(digest: 'd');
      });
      when(() => mocks.api.startEngine()).thenAnswer((_) async {});
      when(() => mocks.api.stopEngine()).thenAnswer((_) async {});
      when(() => mocks.api.resetTraffic()).thenAnswer((_) async {});
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith(
            (_, profileId) =>
                nullProfileSetupState.copyWith(profileId: profileId),
          ),
          coreHandlerProvider.overrideWithValue(mocks.controller),
          commonActionProvider.overrideWith(TestCommonAction.new),
          setupActionProvider.overrideWith(_UnflooredDebounceSetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      scoped.listen(tailscaleSettingProvider, (_, _) {});
      scoped.read(initProvider.notifier).value = true;
      final setupAction = scoped.read(setupActionProvider.notifier);
      await setupAction.applyProfile(force: true);
      await setupAction.setRunning(true);

      scoped.read(tailscaleSettingProvider.notifier).value = const Tailscale(
        enable: true,
        hostname: 'desk',
      );
      setupAction.applyProfileDebounce(silence: true);
      await setupAction.setRunning(false);
      await setupAction.setRunning(true);
      debouncer.flush(FunctionTag.applyProfile);
      await reapplied.future.timeout(const Duration(seconds: 10));

      expect(meshes.last, isNotNull);
      await setupAction.setRunning(false);
    });

    test('a custom profile declares only the proxies and providers it names, '
        'without a profile file', () async {
      final profile = Profile.custom(label: 'p');
      final mocks = coreMocks();
      _stubPreview(mocks.api);
      const appProxy = CustomProxy(
        id: 11,
        definition: {'name': 'mine', 'type': 'socks5', 'server': '::1'},
      );
      const unusedProxy = CustomProxy(
        id: 15,
        definition: {'name': 'spare', 'type': 'socks5', 'server': '::1'},
      );
      const appRule = ClashProvider(
        id: 12,
        label: 'appRules',
        url: 'https://example.com/r.yaml',
        behavior: RuleProviderBehavior.domain,
        format: RuleProviderFormat.yaml,
      );
      final source = File(await appRule.path)..createSync(recursive: true);
      addTearDown(source.deleteSync);
      const unusedRule = ClashProvider(
        id: 13,
        label: 'unused',
        url: 'https://example.com/u.yaml',
      );
      const localRule = ClashProvider(
        id: 14,
        label: 'localRules',
        behavior: RuleProviderBehavior.classical,
        format: RuleProviderFormat.yaml,
      );
      const nestedRule = ClashProvider(
        id: 16,
        label: 'nestedRules',
        behavior: RuleProviderBehavior.classical,
        format: RuleProviderFormat.yaml,
      );
      final setupState = nullProfileSetupState.copyWith(
        profileId: profile.id,
        profileType: ProfileType.custom,
        proxyGroups: [
          const ProxyGroup(
            id: 1,
            name: 'g',
            type: GroupType.Selector,
            proxies: ['mine'],
            use: ['sub'],
          ),
        ],
        rules: [
          Rule.parse('RULE-SET,appRules,DIRECT', id: 2),
          Rule.parse('RULE-SET,localRules,DIRECT', id: 3),
          Rule.parse(
            'AND,((RULE-SET,nestedRules),(NETWORK,UDP)),REJECT',
            id: 4,
          ),
        ],
        clashProviders: const [appRule, unusedRule, localRule, nestedRule],
        profileProviders: const {'sub': 42},
        appProxies: const [appProxy, unusedProxy],
      );
      final scoped = ProviderContainer(
        overrides: [
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);

      final res = await _previewedRecipe(
        scoped,
        mocks.api,
        setupState,
        _inputs(),
      );
      final config = _sourceOf(res);
      final proxyProviders = config['proxy-providers'] as Map;

      expect(proxyProviders.keys, {'sub'});
      expect((config['proxies'] as List).single['name'], 'mine');
      expect(proxyProviders['sub']['type'], 'file');
      expect(proxyProviders['sub']['path'], await appPath.getProfilePath('42'));
      expect((config['proxy-groups'] as List).single['name'], 'g');
      expect(config['rules'], [
        'RULE-SET,appRules,DIRECT',
        'RULE-SET,localRules,DIRECT',
        'AND,((RULE-SET,nestedRules),(NETWORK,UDP)),REJECT',
      ]);
      expect(config['rule-providers'].containsKey('nestedRules'), isTrue);
      final remote = config['rule-providers']['appRules'] as Map;
      expect(remote['type'], 'file');
      expect(remote.containsKey('url'), isFalse);
      expect(remote.containsKey('behavior'), isFalse);
      expect(remote.containsKey('format'), isFalse);
      expect(remote['path'], source.path);
      expect(config['rule-providers'].containsKey('unused'), isFalse);
      final local = config['rule-providers']['localRules'] as Map;
      expect(local['type'], 'file');
      expect(local.containsKey('url'), isFalse);
      expect(
        local['path'],
        await appPath.getProviderCachePath(localRule.fileName),
      );
    });

    composedTest('with no profile the config carries the settings and MITM, '
        'and no rule or proxy, so everything goes direct', () async {
      final mocks = coreMocks();
      _stubPreview(mocks.api);
      final scoped = ProviderContainer(
        overrides: [
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);

      final res = await _previewedRecipe(
        scoped,
        mocks.api,
        nullProfileSetupState,
        _inputs(
          const PatchClashConfig(
            mitm: Mitm(enable: true, hostname: ['a.example']),
          ),
        ),
      );
      final config = await _composedSource(res);

      expect(res.source, await appPath.getProfileSourcePath(emptySourceName));
      expect(config['mitm']['enable'], isTrue);
      expect(config['mitm']['hostname'], contains('a.example'));
      expect(config['tun'], isA<Map>());
      expect(config['dns'], isA<Map>());
      expect(config['mode'], 'rule');
      expect(config['rules'], isEmpty);
      expect(config['proxies'] ?? const [], isEmpty);
    });

    test('a provider a custom profile names carries its options', () async {
      final profile = Profile.custom(label: 'p');
      final mocks = coreMocks();
      _stubPreview(mocks.api);
      final setupState = nullProfileSetupState.copyWith(
        profileId: profile.id,
        profileType: ProfileType.custom,
        proxyGroups: [
          const ProxyGroup(
            id: 1,
            name: 'g',
            type: GroupType.Selector,
            use: ['sub', 'plain'],
          ),
        ],
        profileProviders: const {'sub': 42, 'plain': 43},
        overrides: const ProfileOverrides(
          proxyProviders: {
            'sub': ProxyProviderOptions(
              healthCheck: ProviderHealthCheck(interval: 600),
              filter: 'HK',
              excludeFilter: 'expire',
            ),
          },
        ),
      );
      final scoped = ProviderContainer(
        overrides: [
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);

      final res = await _previewedRecipe(
        scoped,
        mocks.api,
        setupState,
        _inputs(),
      );
      final providers = _sourceOf(res)['proxy-providers'];

      expect(providers['sub']['filter'], 'HK');
      expect(providers['sub']['exclude-filter'], 'expire');
      expect(providers['sub']['health-check'], {
        'enable': true,
        'url': defaultTestUrl,
        'interval': 600,
      });
      expect(providers['sub']['type'], 'file');
      expect((providers['plain'] as Map).keys, {'type', 'path'});
    });

    test('a custom profile group taking in every proxy or provider declares '
        'none the profile does not name', () async {
      final profile = Profile.custom(label: 'p');
      final mocks = coreMocks();
      _stubPreview(mocks.api);
      final setupState = nullProfileSetupState.copyWith(
        profileId: profile.id,
        profileType: ProfileType.custom,
        proxyGroups: [
          const ProxyGroup(
            id: 1,
            name: 'g',
            type: GroupType.Selector,
            filter: 'HK',
            includeAllProxies: true,
            includeAllProviders: true,
          ),
          const ProxyGroup(
            id: 2,
            name: 'h',
            type: GroupType.Selector,
            proxies: ['mine'],
            use: ['sub'],
          ),
        ],
        profileProviders: const {'sub': 42, 'plain': 43},
        appProxies: const [
          CustomProxy(id: 11, definition: {'name': 'mine', 'type': 'direct'}),
          CustomProxy(id: 15, definition: {'name': 'spare', 'type': 'direct'}),
        ],
      );
      final scoped = ProviderContainer(
        overrides: [
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);

      final res = await _previewedRecipe(
        scoped,
        mocks.api,
        setupState,
        _inputs(),
      );
      final config = _sourceOf(res);

      expect((config['proxy-providers'] as Map).keys, {'sub'});
      expect([for (final proxy in config['proxies']) proxy['name']], ['mine']);
      final group = (config['proxy-groups'] as List).first as Map;
      expect(group['include-all-proxies'], isTrue);
      expect(group['include-all-providers'], isTrue);
    });

    composedTest(
      'without a profile the Core still opens the mixed port the Android '
      'VPN advertises as its HTTP proxy',
      () async {
        final mocks = coreMocks();
        _stubPreview(mocks.api);
        final scoped = ProviderContainer(
          overrides: [
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(SetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);

        final res = await _previewedRecipe(
          scoped,
          mocks.api,
          nullProfileSetupState,
          _inputs(const PatchClashConfig(mixedPort: 7899)),
        );
        final config = await _composedSource(res);

        expect(config['mixed-port'], 7899);
        expect(config['skip-auth-prefixes'], isEmpty);
      },
    );

    test('only a profile with a file of its own has its script run', () async {
      final script = Script(
        id: 77,
        label: 'script',
        lastUpdateTime: DateTime(2026),
      );
      await File(
        await script.path,
      ).writeAsStringAtomically('const main = (config) => config;');
      final mocks = coreMocks();
      _stubPreview(mocks.api);
      final scoped = ProviderContainer(
        overrides: [
          coreHandlerProvider.overrideWithValue(mocks.controller),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      Future<Recipe> recipeOf(ProfileType type) => (_previewedRecipe(
        scoped,
        mocks.api,
        nullProfileSetupState.copyWith(
          profileId: 5,
          profileType: type,
          script: script,
        ),
        _inputs(),
      ));

      expect((await recipeOf(ProfileType.custom)).script, isNull);
      for (final type in [ProfileType.file, ProfileType.url]) {
        expect((await recipeOf(type)).script, await script.path);
      }
    });

    composedTest(
      'puts the added rules ahead of what the script returns',
      () async {
        final script = Script(
          id: 78,
          label: 'script',
          lastUpdateTime: DateTime(2026),
        );
        await File(
          await script.path,
        ).writeAsStringAtomically('const main = (config) => config;');
        final mocks = coreMocks();
        _stubPreview(mocks.api);
        final scoped = ProviderContainer(
          overrides: [
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(SetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);

        final res = await _previewedRecipe(
          scoped,
          mocks.api,
          nullProfileSetupState.copyWith(
            profileId: 5,
            script: script,
            addedRules: [
              Rule.parse('DOMAIN,added.com,REJECT', id: 1),
              Rule.parse(
                'DOMAIN,placeholder.com,MATCH',
                id: 2,
              ).copyWith(customExit: true),
            ],
          ),
          _inputs(),
        );
        final scripted = await composedByCore({
          'proxy-groups': [
            {
              'name': 'FromScript',
              'type': 'select',
              'proxies': ['DIRECT'],
            },
          ],
          'rules': ['DOMAIN,script.com,DIRECT', 'MATCH,FromScript'],
        }, res.patch);

        expect(res.script, await script.path);
        expect(scripted['rules'], [
          'DOMAIN,added.com,REJECT',
          'DOMAIN,placeholder.com,FromScript',
          'DOMAIN,script.com,DIRECT',
          'MATCH,FromScript',
        ]);
      },
    );

    test(
      'a rejected setupConfig without a handoff reports failure, not success',
      () async {
        final mocks = coreMocks();
        when(() => _applied(mocks.api)).thenThrow(StateError('rejected'));
        final scoped = ProviderContainer(
          overrides: [
            currentProfileProvider.overrideWithValue(null),
            setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(SetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);

        final succeeded = await scoped
            .read(setupActionProvider.notifier)
            .applyProfile(force: true);

        expect(succeeded, isFalse);
        verify(() => _applied(mocks.api)).called(1);
      },
    );

    test(
      'a listener handoff failure during initialize rolls back running',
      () async {
        final mocks = coreMocks();
        when(() => mocks.api.resetTraffic()).thenAnswer((_) async {});
        when(
          () => _applied(mocks.api),
        ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
        final scoped = ProviderContainer(
          overrides: [
            currentProfileProvider.overrideWithValue(null),
            setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(
              _ListenerHandoffFailureSetupAction.new,
            ),
          ],
        );
        addTearDown(scoped.dispose);
        final handoffAction =
            scoped.read(setupActionProvider.notifier)
                as _ListenerHandoffFailureSetupAction;

        await handoffAction.setRunning(true, initialize: true);

        expect(handoffAction.coreRunningCalls, [true, false]);
        expect(scoped.read(runTimeProvider), isNull);
        verify(() => _applied(mocks.api)).called(1);
      },
    );

    test(
      'a non-empty setupConfig message during initialize rolls back running',
      () async {
        final mocks = coreMocks();
        when(() => mocks.api.resetTraffic()).thenAnswer((_) async {});
        when(
          () => mocks.api.watchTraffic(intervalMs: any(named: 'intervalMs')),
        ).thenAnswer((_) => const Stream.empty());
        when(() => mocks.api.lastWarnings()).thenAnswer((_) async => const []);
        when(() => _applied(mocks.api)).thenAnswer(
          (_) async => throw CoreMethodException.fromError({
            'message': 'config rejected',
            'data': {
              'kind': 'rejected',
              'issues': [
                {'message': 'config rejected'},
              ],
              'fellBack': true,
            },
          }),
        );
        final scoped = ProviderContainer(
          overrides: [
            currentProfileProvider.overrideWithValue(null),
            setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(_MessageFailureSetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);
        scoped.read(coreStatusProvider.notifier).value = CoreStatus.connected;
        scoped.read(configWarningsStateProvider.notifier).value = const [
          ConfigWarning(
            level: ConfigWarningLevel.warning,
            path: 'stale',
            message: 'old',
          ),
        ];
        final banners = <String>[];
        final print = debugPrint;
        debugPrint = (message, {wrapWidth}) => banners.add(message ?? '');
        addTearDown(() => debugPrint = print);
        final messageAction =
            scoped.read(setupActionProvider.notifier)
                as _MessageFailureSetupAction;

        await messageAction.setRunning(true, initialize: true);

        expect(messageAction.coreRunningCalls, [true, false]);
        expect(scoped.read(runTimeProvider), isNull);
        expect(scoped.read(coreStateSyncProvider).rejected, isTrue);
        expect(scoped.read(configWarningsStateProvider), isEmpty);
        expect(banners, contains('[APP] banner: config rejected'));
        expect(
          banners.where((line) => line.contains('ParallelWaitError')),
          isEmpty,
        );
        verify(() => _applied(mocks.api)).called(1);
      },
    );

    group('TUN authorization against restarts and patches', () {
      final profile = Profile.normal(label: 'p', url: 'http://127.0.0.1:9/');
      late MockCoreApi api;
      late MockCoreBackend backend;
      DesktopCoreSession? session;
      var revision = 0;

      ProviderContainer scopedWith(
        _ScriptedGrantSetupAction setupAction, {
        _StubLifecycleCoreAction? coreAction,
        FutureOr<SetupState> Function()? setupState,
      }) {
        final mocks = coreMocks();
        api = mocks.api;
        backend = mocks.backend;
        session = null;
        revision = 0;
        coreAction?.submit = () => ++revision;
        when(() => backend.session).thenAnswer((_) => session);
        when(() => backend.lifecycleRevision).thenAnswer((_) => revision);
        when(
          () => api.patchConfig(any(), generation: any(named: 'generation')),
        ).thenAnswer((_) async => 1);
        when(() => api.lastWarnings()).thenAnswer((_) async => const []);
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupStateProvider.overrideWith(
              (_, _) => setupState?.call() ?? nullProfileSetupState,
            ),
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(() => setupAction),
            commonActionProvider.overrideWith(TestCommonAction.new),
            if (coreAction != null)
              coreActionProvider.overrideWith(() => coreAction),
          ],
        );
        addTearDown(scoped.dispose);
        scoped.listen(patchClashConfigProvider, (_, _) {});
        scoped.read(setupActionProvider.notifier);
        return scoped;
      }

      void setTun(ProviderContainer scoped, {required bool enable}) {
        scoped
            .read(patchClashConfigProvider.notifier)
            .update((state) => state.copyWith.tun(enable: enable));
      }

      TunAuthorization authorization(ProviderContainer scoped) =>
          scoped.read(tunAuthorizationStateProvider);

      List<ConfigPatch> patches() => verify(
        () =>
            api.patchConfig(captureAny(), generation: any(named: 'generation')),
      ).captured.cast<ConfigPatch>();

      test('a grant inside a restart restarts the Core again instead of '
          'waiting on the restart it runs in', () async {
        final setupAction = _ScriptedGrantSetupAction([
          () async => AuthorizeCode.success,
        ]);
        final coreAction = _StubLifecycleCoreAction();
        final restartGate = coreAction.restartGate = Completer<void>();
        final scoped = scopedWith(setupAction, coreAction: coreAction);
        when(
          () => _applied(api),
        ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));

        final restart = scoped.read(coreActionProvider.notifier).restartCore();
        await pumpEventQueue();
        setTun(scoped, enable: true);
        restartGate.complete();

        expect(await restart.timeout(const Duration(seconds: 5)), isTrue);
        expect(setupAction.authorizeCalls, 1);
        expect(coreAction.lifecycleRestarts, 2);
        verify(() => _applied(api)).called(1);
      });

      test('a restart collects usage before it replaces the Core', () async {
        final coreAction = _StubLifecycleCoreAction();
        final scoped = scopedWith(
          _ScriptedGrantSetupAction([]),
          coreAction: coreAction,
        );
        scoped.read(coreStatusProvider.notifier).value = CoreStatus.connected;
        when(
          () => _applied(api),
        ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
        final restartsAtTake = <int>[];
        when(() => api.takeUsage()).thenAnswer((_) async {
          restartsAtTake.add(coreAction.lifecycleRestarts);
          return const UsageBatch();
        });

        await scoped.read(coreActionProvider.notifier).restartCore();

        expect(restartsAtTake, [0, 0]);
      });

      test('a grant that arrives while a restart applies gets a Core started '
          'after it', () async {
        final setupAction = _ScriptedGrantSetupAction([
          () async => AuthorizeCode.success,
        ]);
        final coreAction = _StubLifecycleCoreAction();
        final scoped = scopedWith(setupAction, coreAction: coreAction);
        final firstApply = Completer<ConfigApplyResult>();
        final firstApplyStarted = Completer<void>();
        var applies = 0;
        when(() => _applied(api)).thenAnswer((_) {
          if (++applies > 1) {
            return Future.value(const ConfigApplyResult(digest: 'd'));
          }
          firstApplyStarted.complete();
          return firstApply.future;
        });

        final restart = scoped.read(coreActionProvider.notifier).restartCore();
        await firstApplyStarted.future;
        setTun(scoped, enable: true);
        final patch = setupAction.updateConfig();
        await pumpEventQueue();
        firstApply.complete(const ConfigApplyResult(digest: 'd'));
        await Future.wait([restart, patch]).timeout(const Duration(seconds: 5));
        await pumpEventQueue();

        expect(setupAction.authorizeCalls, 1);
        expect(coreAction.lifecycleRestarts, 2);
        expect(authorization(scoped), isA<TunGrant>());
      });

      for (final during in ['running', 'stopped', 'replaced', 'reapply']) {
        test('desktop listener on the final Core after $during', () async {
          final setupAction = _ScriptedGrantSetupAction([
            () async => AuthorizeCode.success,
          ]);
          final coreAction = _StubLifecycleCoreAction();
          final scoped = scopedWith(setupAction, coreAction: coreAction);
          scoped.read(initProvider.notifier).value = true;
          when(() => api.resetTraffic()).thenAnswer((_) async {});
          when(() => api.providers()).thenAnswer((_) async => const []);
          setupAction.resumeOnRestart();
          final firstApply = Completer<ConfigApplyResult>();
          final firstApplyStarted = Completer<void>();
          var applies = 0;
          when(() => _applied(api)).thenAnswer((_) {
            if (++applies > 1) {
              return Future.value(const ConfigApplyResult(digest: 'd'));
            }
            firstApplyStarted.complete();
            return firstApply.future;
          });

          final restart = scoped
              .read(coreActionProvider.notifier)
              .restartCore();
          await firstApplyStarted.future;
          await pumpEventQueue();
          expect(setupAction.coreRunningCalls, [true]);
          final again = during != 'reapply';
          if (during == 'stopped' || during == 'replaced') {
            await setupAction.setRunning(false);
            if (during == 'replaced') await setupAction.setRunning(true);
          }
          if (again) setTun(scoped, enable: true);
          final joined = setupAction.restartCore();
          await pumpEventQueue();
          final before = setupAction.coreRunningCalls.length;
          coreAction.onRestart = () {
            setupAction.serviceStart = null;
            return session = _session(revision);
          };
          firstApply.complete(const ConfigApplyResult(digest: 'd'));
          expect(
            await Future.wait([
              restart,
              joined,
            ]).timeout(const Duration(seconds: 5)),
            [true, true],
          );
          await pumpEventQueue();

          expect(setupAction.authorizeCalls, again ? 1 : 0);
          expect(coreAction.lifecycleRestarts, again ? 2 : 1);
          expect(applies, 2);
          expect(setupAction.coreRunningCalls.skip(before), [
            if (again && during != 'stopped') true,
          ]);
          expect(setupAction.serviceStart != null, during != 'stopped');
          if (again) expect(authorization(scoped), isA<TunGrant>());
        });
      }

      for (final (name, arrange)
          in <(String, void Function(_StubLifecycleCoreAction))>[
            (
              'is superseded',
              (core) => core.outcome = CoreLifecycleOutcome.superseded,
            ),
            ('throws', (core) => core.restartError = StateError('no Core')),
          ]) {
        test('a grant whose restart $name gives the caller its failure and '
            'is taken back', () async {
          final setupAction = _ScriptedGrantSetupAction([
            () async => AuthorizeCode.success,
          ]);
          final coreAction = _StubLifecycleCoreAction();
          arrange(coreAction);
          final scoped = scopedWith(setupAction, coreAction: coreAction);
          setTun(scoped, enable: true);

          final applied = setupAction.applyProfile(force: true);

          if (coreAction.restartError == null) {
            expect(await applied, isFalse);
          } else {
            await expectLater(applied, throwsStateError);
          }
          expect(authorization(scoped), isA<TunUnasked>());
        });
      }

      test('a grant whose restart fails to apply is taken back', () async {
        final setupAction = _ScriptedGrantSetupAction([
          () async => AuthorizeCode.success,
        ]);
        final coreAction = _StubLifecycleCoreAction();
        final scoped = scopedWith(setupAction, coreAction: coreAction);
        var applies = 0;
        when(() => _applied(api)).thenAnswer((_) async {
          applies++;
          throw StateError('rejected');
        });
        setTun(scoped, enable: true);

        expect(await setupAction.applyProfile(force: true), isFalse);
        expect(applies, 1);
        expect(authorization(scoped), isA<TunUnasked>());
      });

      test('a grant that joins a running restart waits for its end and is '
          'taken back when it is superseded', () async {
        final asked = Completer<void>();
        final setupAction = _ScriptedGrantSetupAction([
          () async {
            asked.complete();
            return AuthorizeCode.success;
          },
        ]);
        final coreAction = _StubLifecycleCoreAction()
          ..outcome = CoreLifecycleOutcome.superseded;
        final restartGate = coreAction.restartGate = Completer<void>();
        final scoped = scopedWith(setupAction, coreAction: coreAction);
        final restart = scoped.read(coreActionProvider.notifier).restartCore();
        await pumpEventQueue();
        setTun(scoped, enable: true);

        var settled = false;
        final applied = setupAction
            .applyProfile(force: true)
            .whenComplete(() => settled = true);
        await asked.future;
        await pumpEventQueue();
        expect(authorization(scoped), isA<TunGrant>());
        expect(settled, isFalse);
        restartGate.complete();

        expect(await applied, isFalse);
        expect(await restart, isFalse);
        expect(coreAction.lifecycleRestarts, 1);
        expect(authorization(scoped), isA<TunUnasked>());
      });

      test('an authorization that throws leaves none behind', () async {
        final setupAction = _ScriptedGrantSetupAction([
          () async => throw StateError('dialog gone'),
        ]);
        final scoped = scopedWith(setupAction);

        await expectLater(setupAction.requestAdmin(true), throwsStateError);
        expect(authorization(scoped), isA<TunUnasked>());
      });

      test('a grant reaches only a Core launched after it', () async {
        final setupAction = _ScriptedGrantSetupAction([
          () async => AuthorizeCode.success,
        ]);
        final coreAction = _StubLifecycleCoreAction()
          ..onRestart = () => session = _session(revision);
        final restartGate = coreAction.restartGate = Completer<void>();
        final scoped = scopedWith(setupAction, coreAction: coreAction);
        when(
          () => _applied(api),
        ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
        session = _session(1);
        revision = 1;
        setTun(scoped, enable: true);

        final granted = setupAction.updateConfig();
        await pumpEventQueue();
        await setupAction.updateConfig();
        restartGate.complete();
        await granted;
        await setupAction.updateConfig();

        final sent = verify(
          () => api.patchConfig(
            captureAny(),
            generation: captureAny(named: 'generation'),
          ),
        ).captured;
        expect(sent, hasLength(4));
        expect((sent[0] as ConfigPatch).tun?.enable, isFalse);
        expect(sent[1], 1);
        expect((sent[2] as ConfigPatch).tun?.enable, isTrue);
        expect(sent[3], 2);
      });

      test('a Core that had to run under the Helper and did not fails the '
          'TUN authorization', () async {
        final setupAction = _ScriptedGrantSetupAction([
          () async => AuthorizeCode.none,
        ])..helperGrants = true;
        final coreAction = _StubLifecycleCoreAction()
          ..onRestart = () =>
              session = _session(1, helperDemand: setupAction.helperDemand());
        final scoped = scopedWith(setupAction, coreAction: coreAction);
        setTun(scoped, enable: true);
        expect(await setupAction.requestAdmin(true), isNotNull);

        await scoped.read(coreActionProvider.notifier).startCore();

        expect(authorization(scoped), isA<TunDisabled>());
      });

      test('a Core the Helper runs keeps the TUN authorization', () async {
        final setupAction = _ScriptedGrantSetupAction([
          () async => AuthorizeCode.none,
        ])..helperGrants = true;
        final coreAction = _StubLifecycleCoreAction()
          ..onRestart = () => session = _session(
            1,
            owner: CoreProcessOwner.helper,
            helperDemand: setupAction.helperDemand(),
          );
        final scoped = scopedWith(setupAction, coreAction: coreAction);
        setTun(scoped, enable: true);
        expect(await setupAction.requestAdmin(true), isNotNull);

        await scoped.read(coreActionProvider.notifier).startCore();

        expect(authorization(scoped), isA<TunGrant>());
      });

      test('a direct Core chosen before a grant does not fail the grant it '
          'never needed the Helper for', () async {
        final setupAction = _ScriptedGrantSetupAction([
          () async => AuthorizeCode.success,
        ])..helperGrants = true;
        final coreAction = _StubLifecycleCoreAction();
        final launched = coreAction.startGate = Completer<void>();
        final scoped = scopedWith(setupAction, coreAction: coreAction);
        coreAction.onRestart = () => session = _session(1);

        final started = scoped.read(coreActionProvider.notifier).startCore();
        await pumpEventQueue();
        setTun(scoped, enable: true);
        expect(await setupAction.requestAdmin(true), isNotNull);
        launched.complete();
        await started;

        expect(authorization(scoped), isA<TunGrant>());
      });

      test('a direct Core whose need for the Helper went away before it '
          'committed leaves the TUN authorization alone', () async {
        final setupAction = _ScriptedGrantSetupAction([])
          ..helperGrants = true
          ..installed = true;
        final coreAction = _StubLifecycleCoreAction();
        final launched = coreAction.startGate = Completer<void>();
        final scoped = scopedWith(setupAction, coreAction: coreAction);
        setTun(scoped, enable: true);
        final demand = setupAction.helperDemand();
        expect(demand, isNotNull);
        coreAction.onRestart = () =>
            session = _session(1, helperDemand: demand);

        final started = scoped.read(coreActionProvider.notifier).startCore();
        await pumpEventQueue();
        setTun(scoped, enable: false);
        launched.complete();
        await started;

        expect(authorization(scoped), isNot(isA<TunDisabled>()));
      });

      test('a launch needs the Helper only for a TUN it grants or an install '
          'it knows of, and for the same grant at commit', () async {
        final setupAction = _ScriptedGrantSetupAction([
          () async => AuthorizeCode.none,
        ])..helperGrants = true;
        final scoped = scopedWith(setupAction);

        expect(setupAction.helperDemand(), isNull);
        setTun(scoped, enable: true);
        expect(setupAction.helperDemand(), isNull);
        setupAction.installed = true;
        final installed = setupAction.helperDemand();
        expect(installed, isNotNull);
        expect(setupAction.helperDemand(), same(installed));
        final grant = await setupAction.requestAdmin(true);
        expect(setupAction.helperDemand(), same(grant));
        setupAction.helperGrants = false;
        expect(setupAction.helperDemand(), isNull);
      });

      test('a grant a restart makes in its own apply for a direct Core starts '
          'one the Helper runs before the restart reports success', () async {
        final setupAction = _ScriptedGrantSetupAction([
          () async => AuthorizeCode.none,
        ])..helperGrants = true;
        final coreAction = _StubLifecycleCoreAction();
        final restartGate = coreAction.restartGate = Completer<void>();
        final scoped = scopedWith(setupAction, coreAction: coreAction);
        coreAction.onRestart = () => session = _session(
          revision,
          owner: revision > 1
              ? CoreProcessOwner.helper
              : CoreProcessOwner.direct,
          helperDemand: revision > 1 ? setupAction.helperDemand() : null,
        );
        when(
          () => _applied(api),
        ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));

        final restart = scoped.read(coreActionProvider.notifier).restartCore();
        await pumpEventQueue();
        setTun(scoped, enable: true);
        restartGate.complete();

        expect(await restart.timeout(const Duration(seconds: 5)), isTrue);
        expect(coreAction.lifecycleRestarts, 2);
        final applied = verify(
          () => api.applyConfig(
            profile: any(named: 'profile'),
            selection: any(named: 'selection'),
            options: any(named: 'options'),
            host: any(named: 'host'),
            tailscaleInbound: any(named: 'tailscaleInbound'),
            generation: captureAny(named: 'generation'),
          ),
        ).captured;
        expect(applied, [2]);
        expect(authorization(scoped), isA<TunGrant>());
      });

      test('a grant made just before a restart that then fails is taken '
          'back', () async {
        final setupAction = _ScriptedGrantSetupAction([
          () async => AuthorizeCode.none,
        ])..helperGrants = true;
        final coreAction = _StubLifecycleCoreAction()
          ..outcome = CoreLifecycleOutcome.superseded;
        final scoped = scopedWith(setupAction, coreAction: coreAction);
        session = _session(1, owner: CoreProcessOwner.helper);
        setTun(scoped, enable: true);

        expect(
          await scoped.read(coreActionProvider.notifier).restartCore(),
          isFalse,
        );
        expect(setupAction.authorizeCalls, 1);
        expect(authorization(scoped), isA<TunUnasked>());
      });

      test('a restart that fails takes back only the grant it held', () async {
        final setupAction = _ScriptedGrantSetupAction([
          () async => AuthorizeCode.none,
          () async => AuthorizeCode.none,
        ])..helperGrants = true;
        final coreAction = _StubLifecycleCoreAction()
          ..outcome = CoreLifecycleOutcome.superseded;
        final restartGate = coreAction.restartGate = Completer<void>();
        final scoped = scopedWith(setupAction, coreAction: coreAction);
        session = _session(1, owner: CoreProcessOwner.helper);
        setTun(scoped, enable: true);

        final restart = scoped.read(coreActionProvider.notifier).restartCore();
        await pumpEventQueue();
        scoped.read(tunAuthorizationStateProvider.notifier).value =
            const TunUnasked();
        expect(await setupAction.requestAdmin(true), isNotNull);
        restartGate.complete();

        expect(await restart, isFalse);
        expect(setupAction.authorizeCalls, 2);
        expect(authorization(scoped), isA<TunGrant>());
      });

      test('a grant made in a restart for the Helper Core it runs is taken '
          'back when that apply fails', () async {
        final setupAction = _ScriptedGrantSetupAction([
          () async => AuthorizeCode.none,
        ])..helperGrants = true;
        final coreAction = _StubLifecycleCoreAction();
        final restartGate = coreAction.restartGate = Completer<void>();
        final scoped = scopedWith(setupAction, coreAction: coreAction);
        coreAction.onRestart = () =>
            session = _session(1, owner: CoreProcessOwner.helper);
        when(() => _applied(api)).thenThrow(StateError('rejected'));

        final restart = scoped.read(coreActionProvider.notifier).restartCore();
        await pumpEventQueue();
        setTun(scoped, enable: true);
        restartGate.complete();

        expect(await restart, isFalse);
        expect(setupAction.authorizeCalls, 1);
        expect(coreAction.lifecycleRestarts, 1);
        expect(authorization(scoped), isA<TunUnasked>());
      });

      test('a grant a patch makes while a restart runs joins that restart '
          'the moment it is made, so a restart failing before the patch '
          'settles takes it back and starts no other', () async {
        final granted = Completer<AuthorizeCode>();
        final setupAction = _ScriptedGrantSetupAction([() => granted.future]);
        final coreAction = _StubLifecycleCoreAction()
          ..restartError = StateError('launch failed');
        final restartGate = coreAction.restartGate = Completer<void>();
        final scoped = scopedWith(setupAction, coreAction: coreAction);
        session = _session(1);
        revision = 1;
        scoped.listen(tunAuthorizationStateProvider, (_, next) {
          if (next is TunGrant) {
            restartGate.complete();
          }
        });

        final restart = scoped.read(coreActionProvider.notifier).restartCore();
        await pumpEventQueue();
        setTun(scoped, enable: true);
        final patch = setupAction.updateConfig();
        await pumpEventQueue();
        granted.complete(AuthorizeCode.success);

        await expectLater(restart, throwsA(isA<StateError>()));
        await patch;
        expect(coreAction.lifecycleRestarts, 1);
        expect(authorization(scoped), isA<TunUnasked>());
        verifyNever(
          () => api.patchConfig(any(), generation: any(named: 'generation')),
        );
      });

      test('a run a restart resumes, whose own apply needs a fresh Core, '
          'keeps bootstrap waiting through a launch that fails, until it is '
          'rolled back', () async {
        final setupAction = _ScriptedGrantSetupAction([
          () async => AuthorizeCode.success,
        ]);
        final coreAction = _StubLifecycleCoreAction();
        final firstLaunch = coreAction.restartGate = Completer<void>();
        final scoped = scopedWith(setupAction, coreAction: coreAction);
        coreAction.onRestart = () => revision > 1
            ? throw StateError('launch failed')
            : session = _session(revision);
        when(
          () => _applied(api),
        ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
        setupAction.resumeOnRestart();

        final restart = scoped.read(coreActionProvider.notifier).restartCore();
        await pumpEventQueue();
        setTun(scoped, enable: true);
        final secondLaunch = coreAction.restartGate = Completer<void>();
        firstLaunch.complete();
        while (coreAction.lifecycleRestarts < 2) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        var initialized = false;
        final initializing = setupAction.initStatus().then(
          (_) => initialized = true,
        );
        await pumpEventQueue();
        expect(coreAction.lifecycleRestarts, 2);
        expect(scoped.read(isStartProvider), isTrue);
        expect(initialized, isFalse);

        secondLaunch.complete();
        await expectLater(restart, throwsA(isA<StateError>()));
        await initializing;

        expect(scoped.read(isStartProvider), isFalse);
        expect(authorization(scoped), isA<TunUnasked>());
      });

      test('a run a restart begins for a running app is rolled back when '
          'the restart fails', () async {
        final setupAction = _ScriptedGrantSetupAction([]);
        final coreAction = _StubLifecycleCoreAction();
        final scoped = scopedWith(setupAction, coreAction: coreAction);
        session = _session(1);
        when(
          () => _applied(api),
        ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
        expect(await setupAction.setRunning(true, initialize: true), isTrue);
        coreAction.onRestart = () => session = _session(2);
        when(() => _applied(api)).thenThrow(StateError('rejected'));

        expect(
          await scoped.read(coreActionProvider.notifier).restartCore(),
          isFalse,
        );
        expect(scoped.read(isStartProvider), isFalse);
        expect(setupAction.coreRunningCalls.last, isFalse);
      });

      test('a stop while a restart launches is not undone by it', () async {
        final setupAction = _ScriptedGrantSetupAction([]);
        final coreAction = _StubLifecycleCoreAction();
        final scoped = scopedWith(setupAction, coreAction: coreAction);
        session = _session(1);
        when(
          () => _applied(api),
        ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
        when(() => api.resetTraffic()).thenAnswer((_) async {});
        expect(await setupAction.setRunning(true, initialize: true), isTrue);
        coreAction.onRestart = () => session = _session(2);
        final launch = coreAction.restartGate = Completer<void>();

        final restart = scoped.read(coreActionProvider.notifier).restartCore();
        await pumpEventQueue();
        await setupAction.setRunning(false);
        launch.complete();

        expect(await restart, isTrue);
        expect(scoped.read(isStartProvider), isFalse);
        expect(setupAction.coreRunningCalls, [true, false]);
      });

      test('a forwarded start waits for restart preparation but passes '
          'through after listener dispatch', () async {
        final setup = _ScriptedGrantSetupAction([]);
        final core = _StubLifecycleCoreAction();
        final building = Completer<SetupState>();
        final preparing = Completer<void>();
        final applying = Completer<void>();
        final applied = Completer<void>();
        final scoped = scopedWith(
          setup,
          coreAction: core,
          setupState: () {
            if (!preparing.isCompleted) preparing.complete();
            return building.future;
          },
        );
        scoped.read(initProvider.notifier).value = true;
        core.onRestart = () => session = _session(1);
        when(() => _applied(api)).thenAnswer((_) async {
          if (!applying.isCompleted) applying.complete();
          await applied.future;
          return const ConfigApplyResult(digest: 'd');
        });
        setup.resumeOnRestart();
        final restart = scoped.read(coreActionProvider.notifier).restartCore();
        await preparing.future;
        when(() => api.providers()).thenAnswer((_) async => const []);
        expect(scoped.read(coreStatusProvider), CoreStatus.connected);
        expect(scoped.read(isStartProvider), isTrue);
        final early = setup.setRunning(true);
        await pumpEventQueue();
        expect(setup.coreRunningCalls, isEmpty);

        building.complete(nullProfileSetupState);
        await applying.future;
        await pumpEventQueue();
        expect(setup.coreRunningCalls, [true]);
        final late = setup.setRunning(true);
        await pumpEventQueue();
        expect(setup.coreRunningCalls, [true, true]);
        applied.complete();
        expect(await restart, isTrue);
        expect(await early, isTrue);
        expect(await late, isTrue);
      });

      test('a stop while a restart applies keeps it from starting the '
          'listeners again', () async {
        Completer<SetupState>? building;
        var held = false;
        final setupAction = _ScriptedGrantSetupAction([]);
        final coreAction = _StubLifecycleCoreAction();
        final scoped = scopedWith(
          setupAction,
          coreAction: coreAction,
          setupState: () {
            final gate = building;
            if (gate == null) {
              return nullProfileSetupState;
            }
            held = true;
            return gate.future;
          },
        );
        session = _session(1);
        when(
          () => _applied(api),
        ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
        when(() => api.resetTraffic()).thenAnswer((_) async {});
        expect(await setupAction.setRunning(true, initialize: true), isTrue);
        coreAction.onRestart = () => session = _session(2);
        building = Completer<SetupState>();
        scoped.invalidate(setupStateProvider);

        final restart = scoped.read(coreActionProvider.notifier).restartCore();
        while (!held) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        await setupAction.setRunning(false);
        building.complete(nullProfileSetupState);

        expect(await restart, isTrue);
        expect(scoped.read(isStartProvider), isFalse);
        expect(setupAction.coreRunningCalls, [true, false]);
      });

      for (final (name, running, code, whileInitializing) in const [
        ('a stop', false, 'conflict', true),
        ('a stop', false, 'transport_disconnected', false),
        ('a start', true, 'conflict', true),
      ]) {
        final window = whileInitializing
            ? 'before the new Core is initialized'
            : 'while the old Core is torn down';
        test('$name refused $window holds after the restart', () async {
          final setupAction = _ScriptedGrantSetupAction([]);
          final coreAction = _StubLifecycleCoreAction();
          final scoped = scopedWith(setupAction, coreAction: coreAction);
          session = _session(1);
          when(
            () => _applied(api),
          ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
          when(() => api.resetTraffic()).thenAnswer((_) async {});
          scoped.read(initProvider.notifier).value = true;
          // A start reads these before sending, and has to be sent while the
          // Core still refuses.
          if (!running) {
            expect(await setupAction.setRunning(true), isTrue);
          }
          expect(setupAction.serviceStart != null, !running);
          coreAction.onRestart = () => session = _session(2);
          final gate = Completer<void>();
          whileInitializing
              ? coreAction.initGate = gate
              : coreAction.restartGate = gate;

          final restart = scoped
              .read(coreActionProvider.notifier)
              .restartCore();
          await pumpEventQueue();
          setupAction.refusal = CoreMethodException(
            code: code,
            message: 'refused',
          );
          final request = setupAction
              .setRunning(running)
              .then<Object>((done) => done, onError: (Object error) => error);
          await pumpEventQueue();
          expect(setupAction.coreRunningCalls, [true, if (!running) false]);
          setupAction.refusal = null;
          gate.complete();
          await restart;
          final outcome = await request;
          await pumpEventQueue();

          expect(scoped.read(isStartProvider), running);
          expect(setupAction.serviceStart != null, running);
          expect(outcome, isTrue);
        });
      }

      test('a restart whose cleanup breaks on disposal still ends', () async {
        final coreAction = _StubLifecycleCoreAction()
          ..restartError = StateError('launch failed');
        final launch = coreAction.restartGate = Completer<void>();
        final scoped = scopedWith(
          _ScriptedGrantSetupAction([]),
          coreAction: coreAction,
        );

        var ended = false;
        unawaited(
          scoped
              .read(coreActionProvider.notifier)
              .restartCore()
              .then<void>((_) {}, onError: (Object _) {})
              .whenComplete(() => ended = true),
        );
        await pumpEventQueue();
        scoped.dispose();
        launch.complete();
        await pumpEventQueue();

        expect(ended, isTrue);
      });

      test('two fresh requests share a replacement even when a reapply joins '
          'after them', () async {
        final setupAction = _ScriptedGrantSetupAction([
          () async => AuthorizeCode.success,
          () async => AuthorizeCode.success,
        ]);
        final coreAction = _StubLifecycleCoreAction();
        final restartGate = coreAction.restartGate = Completer<void>();
        final scoped = scopedWith(setupAction, coreAction: coreAction);
        coreAction.onRestart = () => session = _session(revision);
        when(
          () => _applied(api),
        ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));

        final action = scoped.read(coreActionProvider.notifier);
        final restart = action.restartCore();
        await pumpEventQueue();
        setTun(scoped, enable: true);
        final first = setupAction.updateConfig();
        await pumpEventQueue();
        scoped.read(tunAuthorizationStateProvider.notifier).value =
            const TunUnasked();
        final second = setupAction.updateConfig();
        await pumpEventQueue();
        final joined = action.restartCore();
        restartGate.complete();

        await Future.wait([first, second]);
        expect(await Future.wait([restart, joined]), [true, true]);
        expect(coreAction.lifecycleRestarts, 2);
        expect(authorization(scoped), isA<TunGrant>());
      });

      test('a desktop config with no Core committed is not sent; one that '
          'arrives during a restart waits for it', () async {
        final setupAction = _ScriptedGrantSetupAction([]);
        final coreAction = _StubLifecycleCoreAction();
        final restartGate = coreAction.restartGate = Completer<void>();
        final scoped = scopedWith(setupAction, coreAction: coreAction);
        when(() => backend.bindsSessions).thenReturn(true);
        when(
          () => _applied(api),
        ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));

        await setupAction.updateConfig();
        verifyNever(
          () => api.patchConfig(any(), generation: any(named: 'generation')),
        );

        final restart = scoped.read(coreActionProvider.notifier).restartCore();
        await pumpEventQueue();
        var settled = false;
        final applied = setupAction
            .applyProfile(force: true)
            .whenComplete(() => settled = true);
        await pumpEventQueue();
        expect(settled, isFalse);
        coreAction.onRestart = () => session = _session(1);
        restartGate.complete();

        expect(await applied, isTrue);
        expect(await restart, isTrue);
        final generations = verify(
          () => api.applyConfig(
            profile: any(named: 'profile'),
            selection: any(named: 'selection'),
            options: any(named: 'options'),
            host: any(named: 'host'),
            tailscaleInbound: any(named: 'tailscaleInbound'),
            generation: captureAny(named: 'generation'),
          ),
        ).captured;
        expect(generations, isNotEmpty);
        expect(generations, everyElement(1));
      });

      test('a patch held up by authorization sends the settings current '
          'when it is granted', () async {
        final grant = Completer<AuthorizeCode>();
        final setupAction = _ScriptedGrantSetupAction([() => grant.future]);
        final scoped = scopedWith(setupAction);
        session = _session(1);
        scoped
            .read(patchClashConfigProvider.notifier)
            .update(
              (state) => state.copyWith(
                allowLan: false,
                tun: state.tun.copyWith(enable: true),
              ),
            );

        final held = setupAction.updateConfig();
        await pumpEventQueue();
        scoped
            .read(patchClashConfigProvider.notifier)
            .update(
              (state) => state.copyWith(
                allowLan: true,
                tun: state.tun.copyWith(enable: false),
              ),
            );
        final later = setupAction.updateConfig();
        await pumpEventQueue();
        grant.complete(AuthorizeCode.none);
        await Future.wait([held, later]);

        final sent = patches();
        expect(sent, hasLength(2));
        expect(sent.map((patch) => patch.allowLan), everyElement(isTrue));
        expect(sent.map((patch) => patch.tun?.enable), everyElement(isFalse));
      });

      test('a patch asked for while a full apply builds is sent after '
          'that apply', () async {
        final building = Completer<SetupState>();
        final setupAction = _ScriptedGrantSetupAction([]);
        final scoped = scopedWith(
          setupAction,
          setupState: () => building.future,
        );
        final sent = <String>[];
        when(() => _applied(api)).thenAnswer((_) async {
          sent.add('apply');
          return const ConfigApplyResult(digest: 'd');
        });
        when(
          () => api.patchConfig(any(), generation: any(named: 'generation')),
        ).thenAnswer((invocation) async {
          final patch = invocation.positionalArguments.single as ConfigPatch;
          sent.add('patch allowLan=${patch.allowLan}');
          return 1;
        });

        final apply = setupAction.applyProfile(force: true);
        await pumpEventQueue();
        scoped
            .read(patchClashConfigProvider.notifier)
            .update((state) => state.copyWith(allowLan: true));
        final patch = setupAction.updateConfig();
        await pumpEventQueue();
        building.complete(nullProfileSetupState);
        await Future.wait([apply, patch]);

        expect(sent, ['apply', 'patch allowLan=true']);
      });
    });

    group('the groups an apply returns with', () {
      final first = Profile.normal(label: 'first');
      final second = Profile.normal(label: 'second');
      late MockCoreApi api;
      late List<StreamController<ProxyUpdate>> watches;
      late ProviderContainer scoped;
      late SetupAction setup;
      late ProxiesAction proxies;

      setUp(() {
        final mocks = coreMocks();
        api = mocks.api;
        watches = [];
        when(
          () => api.previewProfile(any(), document: any(named: 'document')),
        ).thenAnswer((_) async => _previewed());
        when(() => api.providers()).thenAnswer((_) async => []);
        when(
          () => _applied(api),
        ).thenAnswer((_) async => const ConfigApplyResult(digest: 'd'));
        registerFallbackValue(const ConfigPatch());
        when(
          () => api.patchConfig(any(), generation: any(named: 'generation')),
        ).thenAnswer((_) async => 1);
        when(() => api.watchProxies()).thenAnswer((_) {
          final watch = StreamController<ProxyUpdate>.broadcast();
          addTearDown(watch.close);
          watches.add(watch);
          return watch.stream;
        });
        final worker = ProxyWorker();
        addTearDown(worker.close);
        scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([first, second])),
            currentProfileIdProvider.overrideWithBuild((_, _) => first.id),
            setupStateProvider.overrideWith(
              (_, profileId) =>
                  nullProfileSetupState.copyWith(profileId: profileId),
            ),
            proxyWorkerProvider.overrideWithValue(worker),
            coreHandlerProvider.overrideWithValue(mocks.controller),
            setupActionProvider.overrideWith(SetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);
        scoped.listen(currentProfileIdProvider, (_, _) {});
        setup = scoped.read(setupActionProvider.notifier);
        proxies = scoped.read(proxiesActionProvider.notifier);
      });

      List<String> shownGroups() => [
        for (final group in scoped.read(currentGroupsStateProvider).value)
          group.name,
      ];

      Future<void> until(bool Function() reached) async {
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (!reached()) {
          if (DateTime.now().isAfter(deadline)) {
            fail('never reached');
          }
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      }

      // Long enough for an apply that waits on nothing to have ended.
      Future<void> settle() =>
          Future<void>.delayed(const Duration(milliseconds: 100));

      Future<void> expectApplied(Future<bool> result) async =>
          expect(await result.timeout(const Duration(seconds: 5)), isTrue);

      Future<void> connect(String group) async {
        proxies.openGroupsFeed();
        watches.single.add(DecodedProxiesReset(_listing(group)));
        await proxies.groupsListed().timeout(const Duration(seconds: 5));
        expect(shownGroups(), [group]);
      }

      Future<({Future<bool> result, bool Function() ended})>
      applyUpToTheListing() async {
        var ended = false;
        final result = setup
            .applyProfile(force: true)
            .whenComplete(() => ended = true);
        await until(() => ended || watches.length == 2);
        await settle();
        expect(ended, isFalse);
        return (result: result, ended: () => ended);
      }

      test('an apply ends with the groups of the config it pushed, never '
          'passing through none', () async {
        await connect('Old');
        final seen = <List<Group>>[];
        scoped.listen(groupsProvider, (_, next) => seen.add(next));

        final apply = await applyUpToTheListing();
        expect(watches.first.hasListener, isFalse);
        watches.last.add(DecodedProxiesReset(_listing('New')));

        await expectApplied(apply.result);
        expect(shownGroups(), ['New']);
        expect(seen, everyElement(isNotEmpty));
      });

      test('an apply that pushes nothing still ends only once the Core has '
          'listed its groups', () async {
        await expectApplied(setup.applyProfile(force: true));
        proxies.openGroupsFeed();
        var ended = false;
        final result = setup.applyProfile().whenComplete(() => ended = true);
        await settle();
        expect(ended, isFalse);
        verify(
          () => api.patchConfig(any(), generation: any(named: 'generation')),
        ).called(1);

        watches.single.add(DecodedProxiesReset(_listing('Running')));

        await expectApplied(result);
        expect(shownGroups(), ['Running']);
        verify(() => _applied(api)).called(1);
      });

      test('a watch that fails does not hold the apply', () async {
        await connect('Old');
        final apply = await applyUpToTheListing();

        watches.last.addError(StateError('refused'));

        await expectApplied(apply.result);
        expect(shownGroups(), ['Old']);
      });

      test(
        'losing the Core releases an apply waiting for the listing',
        () async {
          await connect('Old');
          final apply = await applyUpToTheListing();

          proxies.closeGroupsFeed();

          await expectApplied(apply.result);
        },
      );

      test('a watch reopened while an apply waits hands it the new '
          'listing', () async {
        await connect('Old');
        final apply = await applyUpToTheListing();

        scoped.read(proxyWorkerProvider).onFailed!(StateError('worker died'));
        await settle();
        expect(watches, hasLength(3));
        expect(apply.ended(), isFalse);
        watches.last.add(DecodedProxiesReset(_listing('New')));

        await expectApplied(apply.result);
        expect(shownGroups(), ['New']);
      });

      test('a profile picked while the app is still starting is applied after '
          'the start\'s own apply', () async {
        final held = Completer<ConfigApplyResult>();
        var pushes = 0;
        when(() => _applied(api)).thenAnswer(
          (_) => ++pushes == 1
              ? held.future
              : Future.value(const ConfigApplyResult(digest: 'd')),
        );
        final starting = setup.initStatus();
        await until(() => pushes == 1);

        scoped.read(currentProfileIdProvider.notifier).value = second.id;
        final switching = setup.fullSetup();
        held.complete(const ConfigApplyResult(digest: 'd'));

        await starting.timeout(const Duration(seconds: 5));
        await expectApplied(switching);
        await until(() => pushes == 2);
        expect(scoped.read(coreStateSyncProvider).profileId, second.id);
      });
    });
  });
}
