import 'dart:async';
import 'dart:math' as math;

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'layout.dart';
import 'style.dart';
import 'widgets/card.dart';
import 'widgets/widgets.dart';

class DashboardView extends ConsumerWidget {
  const DashboardView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scale = math.max(1.0, MediaQuery.textScalerOf(context).scale(1));
    final gap = cardSpacingOf(context, ref.watch(viewModeProvider));
    final l = context.appLocalizations;
    return Scaffold(
      backgroundColor: DashboardColors.of(context).page,
      title: l.dashboard,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final room = constraints.biggest / scale;
          final density = DashboardDensity.of(room);
          final wide = room.width >= 680;
          final padding = EdgeInsetsDirectional.fromSTEB(
            wide ? 16 : 16,
            context.contentTopPadding,
            wide ? 24 : 16,
            24 + MediaQuery.paddingOf(context).bottom,
          );
          return DashboardDensityScope(
            density: density,
            scale: scale,
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: padding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: gap,
                children: [
                  const _CoreControlCard(),
                  if (wide)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: gap,
                      children: [
                        Expanded(
                          child: Column(
                            spacing: gap,
                            children: const [
                              OutboundModeCard(),
                              NetworkTakeoverCard(),
                            ],
                          ),
                        ),
                        Expanded(
                          child: Column(
                            spacing: gap,
                            children: const [
                              NetworkSpeedCard(),
                              ProfilesCard(),
                            ],
                          ),
                        ),
                      ],
                    )
                  else ...const [
                    OutboundModeCard(),
                    NetworkTakeoverCard(),
                    NetworkSpeedCard(),
                    ProfilesCard(),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _CoreControlCard extends ConsumerWidget {
  const _CoreControlCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.appLocalizations;
    final colorScheme = context.colorScheme;
    final coreStatus = ref.watch(heldCoreStatusProvider);
    final isStart = ref.watch(isStartProvider);
    final stopReason = ref.watch(coreStopReasonProvider);
    final runTime = ref.watch(runTimeProvider);
    final isConnected = coreStatus == CoreStatus.connected;
    final isConnecting = coreStatus == CoreStatus.connecting;

    final statusTitle = switch (coreStatus) {
      CoreStatus.connecting => l.connecting,
      CoreStatus.disconnected => l.coreStopped,
      CoreStatus.connected => isStart ? l.running : l.disabled,
    };
    final statusSubtitle = switch (coreStatus) {
      CoreStatus.connecting => l.coreStarting,
      CoreStatus.disconnected => stopReason ?? l.coreStopped,
      CoreStatus.connected =>
        isStart && runTime != null ? getTimeText(runTime) : l.disabled,
    };
    final accentColor = switch (coreStatus) {
      CoreStatus.disconnected => colorScheme.error,
      CoreStatus.connecting => colorScheme.primary,
      CoreStatus.connected =>
        isStart ? colorScheme.success : colorScheme.onSurfaceVariant,
    };

    return DashboardCard(
      semanticLabel: l.status,
      child: Row(
        spacing: 16,
        children: [
          DecoratedBox(
            decoration: ShapeDecoration(
              color: accentColor.opacity15,
              shape: AppShape.lg,
            ),
            child: SizedBox.square(
              dimension: 48,
              child: Center(
                child: isConnecting
                    ? const ActivityIndicator(size: 22)
                    : GlyphIcon(
                        isConnected && isStart
                            ? AppGlyphs.power
                            : AppGlyphs.status,
                        color: accentColor,
                        size: 24,
                      ),
              ),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 2,
              children: [
                Text(
                  statusTitle,
                  style: AppTextStyle.title3.of(context, emphasized: true),
                ),
                Text(
                  statusSubtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant)
                      .toTabular,
                ),
              ],
            ),
          ),
          if (coreStatus == CoreStatus.disconnected)
            TonalButton(
              size: TonalButtonSize.bar,
              glyph: AppGlyphs.refresh,
              label: l.restart,
              onPressed: () => unawaited(
                ref.read(coreActionProvider.notifier).restartCore(),
              ),
            )
          else
            Switch(
              value: isStart,
              onChanged: isConnected
                  ? (value) => unawaited(
                      ref.read(setupActionProvider.notifier).setRunning(value),
                    )
                  : null,
            ),
        ],
      ),
    );
  }
}
