import 'package:flutter/widgets.dart';

import '../domain/thumbnail_pipeline.dart';

class ThumbnailPipelineScope extends InheritedWidget {
  const ThumbnailPipelineScope({
    super.key,
    required this.pipeline,
    required super.child,
  });

  final ThumbnailPipeline pipeline;

  static ThumbnailPipeline? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<ThumbnailPipelineScope>()
        ?.pipeline;
  }

  @override
  bool updateShouldNotify(ThumbnailPipelineScope oldWidget) =>
      !identical(pipeline, oldWidget.pipeline);
}
