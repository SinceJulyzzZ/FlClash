import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'theme_color.dart';

class ThemeView extends StatelessWidget {
  const ThemeView({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.appLocalizations;
    return BaseScaffold(
      title: l.theme,
      body: ListView(
        padding: EdgeInsets.only(
          top: context.appBarInset,
          bottom: 32 + context.bottomInset,
        ),
        children: const [
          _ThemeModeItem(),
          SizedBox(height: infoSectionSpacing),
          ThemePrimaryColorItem(),
        ],
      ),
    );
  }
}

class _ThemeModeItem extends ConsumerWidget {
  const _ThemeModeItem();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.appLocalizations;
    final themeMode = ref.watch(
      themeSettingProvider.select((state) => state.themeMode),
    );
    return generateSection(
      title: l.themeMode,
      items: [
        ListItem<ThemeMode>.options(
          leading: const GlyphIcon(AppGlyphs.sun),
          title: Text(l.themeMode),
          value: themeMode,
          options: const [ThemeMode.system, ThemeMode.light, ThemeMode.dark],
          textBuilder: (mode) => switch (mode) {
            ThemeMode.system => l.auto,
            ThemeMode.light => l.light,
            ThemeMode.dark => l.dark,
          },
          onChanged: (value) {
            ref
                .read(themeSettingProvider.notifier)
                .update((state) => state.copyWith(themeMode: value));
          },
        ),
      ],
    );
  }
}
