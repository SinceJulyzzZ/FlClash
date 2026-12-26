import 'dart:math' as math;

import 'package:flutter/widgets.dart';

const _minDesktopWidth = 640.0;
const _minFourColumnWidth = 860.0;
const _minStandardFourColumnWidth = 1040.0;
const _minStandardHeight = 824.0;
const _mobileMaxWidth = 560.0;

int dashboardColumnsOf(double width) => width < _minFourColumnWidth ? 2 : 4;

double dashboardMobileSideOf(double width) =>
    math.max(16, (width - _mobileMaxWidth) / 2);

enum DashboardDensity {
  standard,
  compact,
  mobile;

  bool get isDesktop => this != mobile;

  bool get isCompact => this == compact;

  static DashboardDensity of(Size size) {
    if (size.width < _minDesktopWidth) {
      return mobile;
    }
    final narrowColumns =
        dashboardColumnsOf(size.width) == 4 &&
        size.width < _minStandardFourColumnWidth;
    return narrowColumns || size.height < _minStandardHeight
        ? compact
        : standard;
  }
}

class DashboardDensityScope extends InheritedWidget {
  const DashboardDensityScope({
    super.key,
    required this.density,
    required this.scale,
    required super.child,
  });

  final DashboardDensity density;
  final double scale;

  static DashboardDensity of(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<DashboardDensityScope>()
            ?.density ??
        DashboardDensity.standard;
  }

  static double scaleOf(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<DashboardDensityScope>()
            ?.scale ??
        1.0;
  }

  @override
  bool updateShouldNotify(DashboardDensityScope oldWidget) {
    return density != oldWidget.density || scale != oldWidget.scale;
  }
}
