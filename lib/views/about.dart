import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';

class AboutView extends StatelessWidget {
  const AboutView({super.key});

  static const _logoSize = 84.0;
  static const _logoInset = 12.0;

  Widget _buildLinkItem({
    required Glyph glyph,
    required String title,
    required String url,
    required String label,
  }) {
    return ListItem(
      leading: GlyphIcon(glyph),
      title: Text(title),
      subtitle: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: const GlyphIcon(AppGlyphs.openExternal),
      onTap: () => dialogs.openUrl(url),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.appLocalizations;
    final colorScheme = context.colorScheme;
    final version = globalState.packageInfo.version;
    return Scaffold(
      title: l.about,
      body: ListView(
        padding: context.listInsets.page().copyWith(
          top: context.contentTopPadding,
          bottom: 32 + context.bottomInset,
        ),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Column(
              children: [
                DecoratedBox(
                  decoration: ShapeDecoration(
                    color: context.raisedSurfaceLevel.colorOf(colorScheme),
                    shape: AppShape.all(AppCorner.fit(_logoSize)),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(_logoInset),
                    child: Image.asset(
                      'assets/images/icon.png',
                      width: _logoSize - _logoInset * 2,
                      height: _logoSize - _logoInset * 2,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  appName,
                  style: AppTextStyle.title2.of(context, emphasized: true),
                ),
                const SizedBox(height: 4),
                Text(
                  'v$version',
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          generateSection(
            title: l.more,
            items: [
              _buildLinkItem(
                glyph: AppGlyphs.code,
                title: l.project,
                url: 'https://github.com/$repository',
                label: 'github.com/$repository',
              ),
              _buildLinkItem(
                glyph: AppGlyphs.cpu,
                title: l.core,
                url: 'https://github.com/concord-net/concord',
                label: 'github.com/concord-net/concord',
              ),
            ],
          ),
        ],
      ),
    );
  }
}
