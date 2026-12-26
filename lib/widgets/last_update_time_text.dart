import 'package:fl_clash/common/common.dart';
import 'package:flutter/widgets.dart';

class LastUpdateTimeText extends StatelessWidget {
  final DateTime? lastUpdateDate;
  final TextStyle? style;
  final bool compact;

  const LastUpdateTimeText({
    super.key,
    required this.lastUpdateDate,
    this.style,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    if (lastUpdateDate == null) {
      return Text('', style: style);
    }
    return Text(
      lastUpdateDate!.getLastUpdateTimeDesc(context, compact: compact),
      style: style,
    );
  }
}
