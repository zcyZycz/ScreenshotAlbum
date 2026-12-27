import 'package:flutter/widgets.dart';

import '../domain/app_icon_pipeline.dart';

class AppIconPipelineScope extends InheritedWidget {
  const AppIconPipelineScope({
    super.key,
    required this.pipeline,
    required super.child,
  });

  final AppIconPipeline pipeline;

  static AppIconPipeline? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<AppIconPipelineScope>()
      ?.pipeline;

  @override
  bool updateShouldNotify(AppIconPipelineScope oldWidget) =>
      pipeline != oldWidget.pipeline;
}
