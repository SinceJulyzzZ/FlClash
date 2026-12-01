import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/common/service_probe.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/features.dart';
import 'package:fl_clash/features/ip_quality/labels.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/ip_quality.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

const proxyIpInfoRowHeight = 20.0;
const proxyIpInfoRowGap = 6.0;
const proxyIpInfoExtraHeight = proxyIpInfoRowHeight + proxyIpInfoRowGap;

const _skippedOutbounds = {'REJECT', 'REJECT-DROP', 'PASS'};

enum ProxyIpProbePhase { probing, ready, failed }

class ProxyIpProbeEntry {
  const ProxyIpProbeEntry({
    required this.phase,
    this.info,
    this.qualityReady = false,
  });

  final ProxyIpProbePhase phase;
  final IpInfo? info;
  final bool qualityReady;

  ProxyIpProbeEntry copyWith({
    ProxyIpProbePhase? phase,
    IpInfo? info,
    bool? qualityReady,
  }) {
    return ProxyIpProbeEntry(
      phase: phase ?? this.phase,
      info: info ?? this.info,
      qualityReady: qualityReady ?? this.qualityReady,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is ProxyIpProbeEntry &&
        other.phase == phase &&
        other.info == info &&
        other.qualityReady == qualityReady;
  }

  @override
  int get hashCode => Object.hash(phase, info, qualityReady);
}

class ProxyIpProbeNotifier extends Notifier<Map<String, ProxyIpProbeEntry>> {
  final TaskPool _ipPool = TaskPool(3);
  final TaskPool _qualityPool = TaskPool(2);
  final Set<String> _inFlight = {};
  final Set<String> _qualityWarming = {};
  int _generation = 0;

  @override
  Map<String, ProxyIpProbeEntry> build() {
    ref.listen(coreStatusProvider, (_, next) {
      if (next != CoreStatus.connected) {
        cancelPending();
      }
    });
    return const {};
  }

  void cancelPending() {
    _generation++;
    _inFlight.clear();
    _qualityWarming.clear();
    if (state.isEmpty) {
      return;
    }
    var changed = false;
    final next = <String, ProxyIpProbeEntry>{};
    for (final entry in state.entries) {
      if (entry.value.phase == ProxyIpProbePhase.probing) {
        changed = true;
        if (entry.value.info != null) {
          next[entry.key] = entry.value.copyWith(
            phase: ProxyIpProbePhase.ready,
          );
        }
      } else {
        next[entry.key] = entry.value;
      }
    }
    if (changed) {
      state = next;
    }
  }

  void enqueue(String proxyName) {
    if (proxyName.isEmpty || _skippedOutbounds.contains(proxyName)) {
      return;
    }
    if (!_inFlight.add(proxyName)) {
      return;
    }
    final previous = state[proxyName];
    state = {
      ...state,
      proxyName: ProxyIpProbeEntry(
        phase: ProxyIpProbePhase.probing,
        info: previous?.info,
        qualityReady: previous?.qualityReady ?? false,
      ),
    };
    final generation = _generation;
    unawaited(_ipPool.run(() => _probeOutboundIp(proxyName, generation)));
  }

  Future<void> _probeOutboundIp(String proxyName, int generation) async {
    try {
      if (generation != _generation || !ref.mounted) {
        return;
      }
      final result = await lookupOutboundIp(
        ref.read(coreHandlerProvider),
        proxyName,
      );
      if (generation != _generation || !ref.mounted) {
        return;
      }
      final info = parseOutboundIp(result);
      if (info == null) {
        final previous = state[proxyName];
        state = {
          ...state,
          proxyName: ProxyIpProbeEntry(
            phase: ProxyIpProbePhase.failed,
            info: previous?.info,
            qualityReady: previous?.qualityReady ?? false,
          ),
        };
        return;
      }
      final existingQuality = ref.read(ipQualityProvider(info.ip));
      final alreadyLoaded =
          existingQuality.hasValue || existingQuality.hasError;
      state = {
        ...state,
        proxyName: ProxyIpProbeEntry(
          phase: ProxyIpProbePhase.ready,
          info: info,
          qualityReady: alreadyLoaded,
        ),
      };
      if (!alreadyLoaded) {
        _enqueueQualityWarmup(info.ip, generation);
      }
    } catch (error) {
      commonPrint.log(
        'Proxy outbound IP probe failed for $proxyName: $error',
        logLevel: LogLevel.warning,
      );
      if (generation != _generation || !ref.mounted) {
        return;
      }
      final previous = state[proxyName];
      state = {
        ...state,
        proxyName: ProxyIpProbeEntry(
          phase: ProxyIpProbePhase.failed,
          info: previous?.info,
          qualityReady: previous?.qualityReady ?? false,
        ),
      };
    } finally {
      _inFlight.remove(proxyName);
    }
  }

  void _enqueueQualityWarmup(String ip, int generation) {
    if (!_qualityWarming.add(ip)) {
      return;
    }
    unawaited(
      _qualityPool.run(() async {
        try {
          if (generation != _generation || !ref.mounted) {
            return;
          }
          try {
            await ref.read(ipQualityProvider(ip).future);
          } catch (_) {
            // Failure state is cached by ipQualityProvider and rendered in UI.
          }
          if (generation != _generation || !ref.mounted) {
            return;
          }
          _markQualityReady(ip);
        } finally {
          _qualityWarming.remove(ip);
        }
      }),
    );
  }

  void _markQualityReady(String ip) {
    var changed = false;
    final next = <String, ProxyIpProbeEntry>{};
    for (final entry in state.entries) {
      if (entry.value.info?.ip == ip && !entry.value.qualityReady) {
        changed = true;
        next[entry.key] = entry.value.copyWith(qualityReady: true);
      } else {
        next[entry.key] = entry.value;
      }
    }
    if (changed) {
      state = next;
    }
  }
}

final proxyIpProbeProvider =
    NotifierProvider<ProxyIpProbeNotifier, Map<String, ProxyIpProbeEntry>>(
      ProxyIpProbeNotifier.new,
    );

class ProxyIpQualityRow extends ConsumerWidget {
  const ProxyIpQualityRow({super.key, required this.proxy});

  final Proxy proxy;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isGroup = GroupType.values.any((type) => type.name == proxy.type);
    final nodeName = isGroup
        ? ref.watch(
            realSelectedProxyStateProvider(
              proxy.name,
            ).select((state) => state.proxyName),
          )
        : proxy.name;
    final entry = nodeName.isEmpty
        ? null
        : ref.watch(proxyIpProbeProvider.select((state) => state[nodeName]));

    return SizedBox(
      height: proxyIpInfoRowHeight,
      child: entry == null
          ? const SizedBox.shrink()
          : _ProxyIpQualityContent(nodeName: nodeName, entry: entry),
    );
  }
}

class _ProxyIpQualityContent extends ConsumerWidget {
  const _ProxyIpQualityContent({required this.nodeName, required this.entry});

  final String nodeName;
  final ProxyIpProbeEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final info = entry.info;
    final colorScheme = context.colorScheme;
    if (info == null) {
      if (entry.phase == ProxyIpProbePhase.probing) {
        return const _ClippedRow(
          children: [
            SkeletonPill(width: 28, height: 18),
            SkeletonPill(width: 40, height: 18),
            SkeletonPill(width: 58, height: 18),
          ],
        );
      }
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => ref.read(proxyIpProbeProvider.notifier).enqueue(nodeName),
        child: _ClippedRow(
          children: [
            _CompactTag(
              label: context.appLocalizations.serviceFailed,
              background: colorScheme.errorContainer,
              foreground: colorScheme.onErrorContainer,
            ),
          ],
        ),
      );
    }

    final qualityState = entry.qualityReady
        ? ref.watch(ipQualityProvider(info.ip))
        : null;
    final quality = qualityState?.value;
    final qualityLoading =
        !entry.qualityReady ||
        (quality == null && (qualityState?.isLoading ?? false));
    final countryCode = info.countryCode.trim().toUpperCase();

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => showIpQualitySheet(context, ip: info.ip),
      child: _ClippedRow(
        children: [
          if (countryCode.isNotEmpty)
            _CompactTag(
              label: countryCode,
              background: colorScheme.secondaryContainer,
              foreground: colorScheme.onSecondaryContainer,
            ),
          if (quality != null) ...[
            _CompactTag(
              label: quality.type.label(context),
              background: colorScheme.surfaceContainerHighest,
              foreground: colorScheme.onSurfaceVariant,
            ),
            _CompactTag(
              label:
                  '${context.appLocalizations.ipQualityShort} ${quality.level.label(context)}',
              background: switch (quality.level) {
                IpQualityLevel.good => colorScheme.successContainer,
                IpQualityLevel.normal => colorScheme.surfaceContainerHighest,
                IpQualityLevel.risky => colorScheme.warningContainer,
              },
              foreground: switch (quality.level) {
                IpQualityLevel.good => colorScheme.onSuccessContainer,
                IpQualityLevel.normal => colorScheme.onSurfaceVariant,
                IpQualityLevel.risky => colorScheme.onWarningContainer,
              },
            ),
          ] else if (qualityLoading) ...[
            const SkeletonPill(width: 38, height: 18),
            const SkeletonPill(width: 54, height: 18),
          ] else
            _CompactTag(
              label: context.appLocalizations.ipTypeUnknown,
              background: colorScheme.surfaceContainerHighest,
              foreground: colorScheme.onSurfaceVariant,
            ),
        ],
      ),
    );
  }
}

class _ClippedRow extends StatelessWidget {
  const _ClippedRow({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const NeverScrollableScrollPhysics(),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          spacing: 4,
          children: children,
        ),
      ),
    );
  }
}

class _CompactTag extends StatelessWidget {
  const _CompactTag({
    required this.label,
    required this.background,
    required this.foreground,
  });

  final String label;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 18,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      alignment: Alignment.center,
      decoration: ShapeDecoration(color: background, shape: AppShape.full),
      child: Text(
        label,
        maxLines: 1,
        style: AppTextStyle.caption2
            .of(context, emphasized: true)
            .copyWith(color: foreground, height: 1.0),
      ),
    );
  }
}
