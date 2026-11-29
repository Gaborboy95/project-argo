import 'package:flutter/widgets.dart';

/// Lets a module open Devices in the existing settings sheet and keep the dock.
class DashboardNavigation extends InheritedWidget {
  const DashboardNavigation({
    required this.openDevices,
    required this.devicesRequest,
    required super.child,
    super.key,
  });
  final VoidCallback openDevices;
  final int devicesRequest;

  static DashboardNavigation? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DashboardNavigation>();

  @override
  bool updateShouldNotify(DashboardNavigation oldWidget) =>
      oldWidget.devicesRequest != devicesRequest;
}
