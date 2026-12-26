import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/l10n/l10n.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

part 'general/port_form.dart';

class DelayTestTimeoutItem extends ConsumerWidget {
  const DelayTestTimeoutItem({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ConfigOptionsItem<int>(
      title: (l) => l.delayTestTimeout,
      options: delayTestTimeoutOptions,
      textBuilder: (value) => '$value ms',
      selector: appSettingProvider.select((state) => state.delayTestTimeout),
      onChanged: (ref, value) => ref
          .read(appSettingProvider.notifier)
          .update((state) => state.copyWith(delayTestTimeout: value)),
    );
  }
}

class PortItem extends ConsumerWidget {
  const PortItem({super.key});

  Future<void> handleShowPortForm(BuildContext context) async {
    await showFormSheet<void>(
      context: context,
      builder: (_) => const _PortForm(),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appLocalizations = context.appLocalizations;
    final mixedPort = ref.watch(
      patchClashConfigProvider.select((state) => state.mixedPort),
    );
    return ListItem(
      title: Text(appLocalizations.port),
      subtitle: Text('$mixedPort'),
      onTap: () => handleShowPortForm(context),
    );
  }
}

ConfigToggleItem _clashToggle({
  required ConfigLabel title,
  required bool Function(PatchClashConfig state) select,
  required PatchClashConfig Function(PatchClashConfig state, bool value) update,
}) {
  return ConfigToggleItem(
    title: title,
    selector: patchClashConfigProvider.select(select),
    onChanged: (ref, value) => ref
        .read(patchClashConfigProvider.notifier)
        .update((state) => update(state, value)),
  );
}

ConfigToggleItem _appSettingToggle({
  required ConfigLabel title,
  required bool Function(AppSettingProps state) select,
  required AppSettingProps Function(AppSettingProps state, bool value) update,
}) {
  return ConfigToggleItem(
    title: title,
    selector: appSettingProvider.select(select),
    onChanged: (ref, value) => ref
        .read(appSettingProvider.notifier)
        .update((state) => update(state, value)),
  );
}

class GeneralView extends ConsumerWidget {
  const GeneralView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.appLocalizations;
    return BaseScaffold(
      title: l.general,
      body: SectionsView(
        children: [
          generateSection(
            title: l.startupAndBackground,
            items: [
              _appSettingToggle(
                title: (l) => l.autoLaunch,
                select: (state) => state.autoLaunch,
                update: (state, value) => state.copyWith(autoLaunch: value),
              ),
              _appSettingToggle(
                title: (l) => l.silentLaunch,
                select: (state) => state.silentLaunch,
                update: (state, value) => state.copyWith(silentLaunch: value),
              ),
              _appSettingToggle(
                title: (l) => l.autoRun,
                select: (state) => state.autoRun,
                update: (state, value) => state.copyWith(autoRun: value),
              ),
              _appSettingToggle(
                title: (l) => l.minimizeOnExit,
                select: (state) => state.minimizeOnExit,
                update: (state, value) => state.copyWith(minimizeOnExit: value),
              ),
            ],
            footer: l.autoRunDesc,
          ),
          generateSection(
            title: l.inbound,
            items: [
              const PortItem(),
              _clashToggle(
                title: (l) => l.allowLan,
                select: (state) => state.allowLan,
                update: (state, value) => state.copyWith(allowLan: value),
              ),
            ],
          ),
          generateSection(
            title: l.connection,
            items: [
              const DelayTestTimeoutItem(),
              _appSettingToggle(
                title: (l) => l.autoCloseConnections,
                select: (state) => state.closeConnections,
                update: (state, value) =>
                    state.copyWith(closeConnections: value),
              ),
            ],
            last: true,
          ),
        ],
      ),
    );
  }
}
