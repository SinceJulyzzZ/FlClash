import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/providers/core.dart';
import 'package:fl_clash/providers/state.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/banner.dart';

class CoreManager extends ConsumerStatefulWidget {
  final Widget child;

  const CoreManager({super.key, required this.child});

  @override
  ConsumerState<CoreManager> createState() => _CoreContainerState();
}

class _CoreContainerState extends ConsumerState<CoreManager> {
  CoreController get _core => ref.read(coreHandlerProvider);

  final _feeds = <String, StreamSubscription<Object?>>{};
  StreamSubscription<String>? _crashes;
  ProviderSubscription<ConfigPatch>? _edits;

  @override
  void initState() {
    super.initState();
    _crashes = _core.crashes.listen(_onCrash);
    ref.read(updatingActionProvider.notifier);
    ref.listenManual(currentProfileIdProvider, (prev, next) {
      if (prev == next) return;
      runAfterFrame(() {
        unawaited(ref.read(setupActionProvider.notifier).fullSetup());
      });
    });
    _watchEdits();
    ref.listenManual(setupPatchProvider, (prev, next) {
      if (prev != next) {
        ref
            .read(setupActionProvider.notifier)
            .applyProfileDebounce(silence: true);
      }
    });
    ref.listenManual(coreStatusProvider, (prev, next) {
      if (next == CoreStatus.connected && prev != CoreStatus.connected) {
        _openFeeds();
      } else if (next != CoreStatus.connected) {
        _closeFeeds();
        ref.read(proxiesActionProvider.notifier).closeGroupsFeed();
      }
    }, fireImmediately: true);
  }

  void _feed<T>(String name, Stream<T> stream, void Function(T value) onData) {
    unawaited(_feeds.remove(name)?.cancel());
    _feeds[name] = stream.listen(
      (value) {
        if (mounted) {
          onData(value);
        }
      },
      onError: (Object error) => commonPrint.log(
        '$name feed: ${compactError(error)}',
        logLevel: coreFailureLogLevel(error),
      ),
    );
  }

  void _openFeeds() {
    _closeFeeds();
    final api = _core.api;
    _sync
      ..reset()
      ..onApplied = _resyncState;
    _feed('events', api.watchEvents(delays: true, state: true), _onEvents);
    unawaited(_resyncState());
    _feed('engine', api.watchEngineStatus(), _onEngineStatus);
    ref.read(proxiesActionProvider.notifier).openGroupsFeed();
  }

  void _closeFeeds() {
    for (final feed in _feeds.values) {
      unawaited(feed.cancel());
    }
    _feeds.clear();
  }

  @override
  void dispose() {
    unawaited(_crashes?.cancel());
    _closeFeeds();
    debouncer.cancel(FunctionTag.configWarnings);
    super.dispose();
  }

  void _onEvents(List<CoreEventDto> events) {
    List<Delay>? delays;
    for (final (index, event) in events.indexed) {
      switch (event) {
        case DelayEvent(:final result):
          (delays ??= []).add(delayOf(result));
          if (index + 1 == events.length || events[index + 1] is! DelayEvent) {
            ref.read(proxiesActionProvider.notifier).setDelays(delays);
            delays = null;
          }
        case ResourceUpdateEvent(
          kind: ResourceKind.proxyProvider,
          :final name,
          phase: ResourcePhase.updated,
        ):
          _reloadConfigWarnings();
          unawaited(_onLoaded(name));
        case ResourceUpdateEvent(
          :final name,
          phase: ResourcePhase.updated || ResourcePhase.unchanged,
        ):
          unawaited(_onLoaded(name));
        case ResourceUpdateEvent():
          break;
        case final StateChangedEvent event:
          _writeState(_sync.take(event));
        case DialerLoopEvent():
          break;
        case ScriptNotificationEvent():
          break;
        case EventsResynced():
          unawaited(_onResynced());
          unawaited(_resyncState());
        case UnknownCoreEvent():
          break;
      }
    }
  }

  Future<void> _onResynced() async {
    _reloadConfigWarnings();
    await ref.read(providersProvider.notifier).syncProviders();
  }

  void _reloadConfigWarnings() {
    debouncer.call(
      FunctionTag.configWarnings,
      ref.read(setupActionProvider.notifier).loadConfigWarnings,
    );
  }

  CoreStateSync get _sync => ref.read(coreStateSyncProvider);

  Future<void> _resyncState() async {
    if (!mounted) {
      return;
    }
    final generation = _sync.resync();
    if (generation == null) {
      return;
    }
    try {
      final state = await _core.api.general();
      if (mounted) {
        _writeState(_sync.settle(generation, state));
      }
    } catch (error) {
      if (error is CoreMethodException && error.code == 'conflict') {
        return;
      }
      commonPrint.log(
        'config.general: ${compactError(error)}',
        logLevel: coreFailureLogLevel(error),
      );
    }
  }

  void _watchEdits() {
    _edits = ref.listenManual(updateParamsProvider, (prev, next) {
      if (prev != next) {
        ref.read(setupActionProvider.notifier).updateConfigDebounce();
      }
    });
  }

  void _hearPendingEdits() => ref.read(updateParamsProvider);

  void _adoptWithoutSendingBack(GeneralSettings general) {
    _hearPendingEdits();
    _edits?.close();
    ref.read(coreGeneralActionProvider.notifier).adopt(general);
    _watchEdits();
  }

  void _writeState(List<StateWrite> writes) {
    for (final write in writes) {
      switch (write) {
        case SelectionWrite(:final group, :final proxy):
          final profileId =
              _sync.profileId ?? ref.read(currentProfileIdProvider);
          if (profileId != null) {
            ref
                .read(profilesActionProvider.notifier)
                .setSelection(profileId, group, proxy);
          }
        case GeneralWrite(:final general):
          _adoptWithoutSendingBack(general);
      }
    }
  }

  Future<void> _onLoaded(String providerName) async {
    final provider = await _core.api.getExternalProvider(providerName);
    if (!mounted) {
      return;
    }
    ref.read(providersProvider.notifier).setProvider(provider);
  }

  void _onEngineStatus(EngineStatus status) {
    ref.read(serviceFaultsProvider.notifier).value = status.faults;
    final tunFault = status.faults
        .where((fault) => fault.service == FaultService.tun)
        .firstOrNull;
    if (tunFault == null || !ref.read(patchClashConfigProvider).tun.enable) {
      return;
    }
    ref
        .read(setupActionProvider.notifier)
        .disableTunThisRun(
          '${currentAppLocalizations.tunStartFailed}\n${tunFault.reasonLabel}',
        );
  }

  void _onCrash(String message) {
    if (ref.read(coreStatusProvider) != CoreStatus.connected) {
      return;
    }
    ref.read(coreStatusProvider.notifier).value = CoreStatus.disconnected;
    ref.read(coreStopReasonProvider.notifier).value = message;
    ref.read(setupActionProvider.notifier).onCoreLost();
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      dialogs.showBanner(message, level: BannerLevel.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    return widget.child;
  }
}
