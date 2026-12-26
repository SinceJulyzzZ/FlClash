import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter/widgets.dart';

const _valueGap = 24.0;

class DetailRow extends StatelessWidget {
  final String title;
  final Widget value;
  final String? copyText;
  final Widget? leading;
  final bool _stacked;

  const DetailRow({
    super.key,
    required this.title,
    required this.value,
    this.copyText,
  }) : leading = null,
       _stacked = false;

  DetailRow.text({
    super.key,
    required this.title,
    required String value,
    bool copyable = false,
  }) : value = Text(value),
       copyText = copyable ? value : null,
       leading = null,
       _stacked = false;

  DetailRow.stacked({
    super.key,
    required this.title,
    required String value,
    bool copyable = false,
    this.leading,
  }) : value = Text(value, maxLines: 3, overflow: TextOverflow.ellipsis),
       copyText = copyable ? value : null,
       _stacked = true;

  @override
  Widget build(BuildContext context) {
    final value = this.value;
    final copyText = this.copyText;
    final onPressed = copyText == null ? null : () => dialogs.copy(copyText);
    if (_stacked) {
      return DecorationListItem(
        onPressed: onPressed,
        leading: leading,
        title: Text(title),
        subtitle: value,
      );
    }
    return DecorationListItem(
      onPressed: onPressed,
      horizontalTitleGap: _valueGap,
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: DefaultTextStyle.merge(
        textAlign: TextAlign.end,
        style: context.listValueStyle.toTabular,
        child: value,
      ),
    );
  }
}
