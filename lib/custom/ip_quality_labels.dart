import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter/widgets.dart';

extension IpTypeLabel on IpType {
  String label(BuildContext context) {
    final localizations = context.appLocalizations;
    return switch (this) {
      IpType.residential => localizations.ipTypeResidential,
      IpType.mobile => localizations.ipTypeMobile,
      IpType.business => localizations.ipTypeBusiness,
      IpType.hosting => localizations.ipTypeHosting,
    };
  }

  String shortLabel(BuildContext context) {
    final localizations = context.appLocalizations;
    return switch (this) {
      IpType.residential => localizations.ipTypeResidentialShort,
      IpType.mobile => localizations.ipTypeMobileShort,
      IpType.business => localizations.ipTypeBusinessShort,
      IpType.hosting => localizations.ipTypeHostingShort,
    };
  }
}

extension IpQualityLevelView on IpQualityLevel {
  String label(BuildContext context) {
    final localizations = context.appLocalizations;
    return switch (this) {
      IpQualityLevel.good => localizations.ipQualityGood,
      IpQualityLevel.normal => localizations.ipQualityNormal,
      IpQualityLevel.risky => localizations.ipQualityRisky,
    };
  }

  String shortLabel(BuildContext context) {
    final localizations = context.appLocalizations;
    return switch (this) {
      IpQualityLevel.good => localizations.ipQualityGoodShort,
      IpQualityLevel.normal => localizations.ipQualityNormalShort,
      IpQualityLevel.risky => localizations.ipQualityRiskyShort,
    };
  }

  Color statusColor(BuildContext context) {
    return switch (this) {
      IpQualityLevel.good => context.colorScheme.success,
      IpQualityLevel.normal => context.colorScheme.warning,
      IpQualityLevel.risky => context.colorScheme.error,
    };
  }
}
