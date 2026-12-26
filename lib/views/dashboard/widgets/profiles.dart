import 'dart:math' as math;

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/dashboard/layout.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:fl_clash/views/profiles/profiles.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'card.dart';

typedef _Usage = ({int used, int total, double share});

_Usage? _usageOf(Profile? profile) {
  final info = profile?.subscriptionInfo;
  if (info == null || info.total <= 0) {
    return null;
  }
  final used = info.upload + info.download;
  return (
    used: used,
    total: info.total,
    share: (used / info.total).clamp(0.0, 1.0).toDouble(),
  );
}

DateTime? _expiryOf(Profile? profile) {
  final expire = profile?.subscriptionInfo?.expire ?? 0;
  return expire > 0 ? DateTime.fromMillisecondsSinceEpoch(expire * 1000) : null;
}

int _daysLeft(DateTime expiry) =>
    math.max(0, expiry.difference(DateTime.now()).inDays);

void _openProfiles(BuildContext context, WidgetRef ref) {
  ref.read(currentPageLabelProvider.notifier).toPage(PageLabel.profiles);
}

const _nearlyUsedShare = 0.9;

class ProfilesCard extends ConsumerWidget {
  const ProfilesCard({super.key});

  static const _soonDays = 7;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final density = DashboardDensityScope.of(context);
    final compact = density.isCompact;
    final l = context.appLocalizations;
    final profile = ref.watch(currentProfileProvider);
    final usage = _usageOf(profile);
    final expiry = _expiryOf(profile);
    final updatedAt = profile?.lastUpdateDate;
    final label = DashboardText.label(context);
    final figure = compact ? AppTextStyle.callout : AppTextStyle.headline;
    final sync = profile != null && profile.type == ProfileType.url
        ? _SyncButton(profile: profile)
        : null;
    final expiryLabel = expiry == null
        ? null
        : Text(
            l.profileDaysLeft(_daysLeft(expiry)),
            maxLines: 1,
            style: _daysLeft(expiry) <= _soonDays
                ? label.copyWith(color: DashboardColors.of(context).warn)
                : label,
          );
    return DashboardCard(
      semanticLabel: l.profile,
      onTap: () => _openProfiles(context, ref),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          DashboardCardHeader(
            glyph: AppGlyphs.profiles,
            title: l.profile,
            trailing: [
              ?sync,
              DashboardIconButton(
                glyph: AppGlyphs.chevronForward,
                tooltip: l.profiles,
                onPressed: () => _openProfiles(context, ref),
              ),
            ],
          ),
          const SizedBox(height: 10),
          EmojiText(
            profile?.realLabel ?? l.addProfile,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.headline.of(context, emphasized: true),
          ),
          if (profile != null) ...[
            const SizedBox(height: 4),
            Row(
              spacing: 12,
              children: [
                Expanded(
                  child: Text(
                    updatedAt?.getLastUpdateTimeDesc(context) ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: label,
                  ),
                ),
                ?expiryLabel,
              ],
            ),
            if (usage != null) ...[
              const SizedBox(height: 12),
              _UsageMeter(usage: usage, figure: figure),
            ],
          ],
        ],
      ),
    );
  }
}

class _SyncButton extends ConsumerWidget {
  const _SyncButton({required this.profile});

  final Profile profile;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isUpdating = ref.watch(isUpdatingProvider(profile.updatingKey));
    if (isUpdating) {
      return const SizedBox.square(
        dimension: 32,
        child: Center(child: ActivityIndicator(size: 18)),
      );
    }
    return DashboardIconButton(
      glyph: AppGlyphs.sync,
      tooltip: context.appLocalizations.update,
      onPressed: () => syncProfile(ref, profile),
    );
  }
}

class _UsageMeter extends StatelessWidget {
  const _UsageMeter({required this.usage, required this.figure});

  final _Usage usage;
  final AppTextStyle figure;

  @override
  Widget build(BuildContext context) {
    final colors = DashboardColors.of(context);
    final label = DashboardText.label(context);
    final warn = usage.share >= _nearlyUsedShare;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        Row(
          spacing: 8,
          children: [
            Expanded(
              child: Text(
                '${usage.used.traffic.show} / ${usage.total.traffic.show}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: figure.of(context, emphasized: true).toTabular,
              ),
            ),
            Text(
              '${(usage.share * 100).round()}%',
              style: label.copyWith(color: warn ? colors.warn : null).toTabular,
            ),
          ],
        ),
        LinearProgressIndicator(
          minHeight: 6,
          value: usage.share,
          backgroundColor: context.colorScheme.primary.opacity15,
        ),
      ],
    );
  }
}
