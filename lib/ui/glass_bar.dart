import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import 'edge_to_edge.dart';

final ValueNotifier<bool> _idleLoading = ValueNotifier(false);

final SpringDescription _prismPresenceSpring =
    SpringDescription.withDurationAndBounce(
      duration: const Duration(milliseconds: 416),
      bounce: 0.25,
    );

const double _prismAbsentScale = 1.14;
const double _prismSwappedGlyphScale = 0.25;

class GlyphIllustration implements Illustration {
  const GlyphIllustration(this.glyph, {this.isError = false});

  @override
  final Glyph glyph;

  @override
  final bool isError;
}

Future<bool> confirmActionDialog({
  required BuildContext context,
  required String title,
  required String message,
  required String confirmLabel,
  bool destructive = false,
}) async {
  final confirmed = await showFloatingDialog<bool>(
    context: context,
    child: Builder(
      builder: (dialogContext) => AlertDialog(
        title: title,
        destructive: destructive,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(confirmLabel),
          ),
        ],
        child: Text(message),
      ),
    ),
  );
  return confirmed == true;
}

Future<bool> confirmDestructiveDialog({
  required BuildContext context,
  required String title,
  required String message,
  required String confirmLabel,
}) => confirmActionDialog(
  context: context,
  title: title,
  message: message,
  confirmLabel: confirmLabel,
  destructive: true,
);

Widget albumBarIconButton(IconButtonData data, {bool animateGlyph = false}) =>
    ElasticPress(
      enabled:
          !data.isLoading && (data.onPressed != null || data.menuItems != null),
      child: AppBarActionButton(
        data: data,
        icon: animateGlyph ? _PrismGlyphSwap(glyph: data.glyph) : null,
      ),
    );

class _PrismGlyphSwap extends StatefulWidget {
  const _PrismGlyphSwap({required this.glyph});

  final Glyph glyph;

  @override
  State<_PrismGlyphSwap> createState() => _PrismGlyphSwapState();
}

class _PrismGlyphSwapState extends State<_PrismGlyphSwap>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController.unbounded(
    vsync: this,
    value: 1.0,
  );
  Glyph? _previous;

  @override
  void initState() {
    super.initState();
    _controller.addStatusListener(_onStatus);
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _previous != null) {
      setState(() => _previous = null);
    }
  }

  @override
  void didUpdateWidget(_PrismGlyphSwap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.glyph != widget.glyph) {
      _previous = oldWidget.glyph;
      final from = _controller.isAnimating
          ? (1.0 - _controller.value).clamp(0.0, 1.0)
          : 0.0;
      unawaited(
        _controller.animateWith(
          SpringSimulation(
            _prismPresenceSpring,
            from,
            1.0,
            0.0,
            snapToEnd: true,
          ),
        ),
      );
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_onStatus);
    _controller.dispose();
    super.dispose();
  }

  Widget _buildGlyphLayer(
    Glyph glyph,
    double shown, {
    required bool incoming,
  }) {
    final t = shown.clamp(0.0, 1.0);
    if (t <= 0.005) return const SizedBox.shrink();
    final angle = (incoming ? -1.0 : 1.0) * (1.0 - t) * 0.45;
    return FadeTransition(
      opacity: AlwaysStoppedAnimation<double>(t),
      child: Transform.rotate(
        angle: angle,
        child: Transform.scale(
          scale: _prismSwappedGlyphScale + (1.0 - _prismSwappedGlyphScale) * t,
          child: GlyphIcon(glyph),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final prev = _previous;
    if (prev == null) {
      return GlyphIcon(widget.glyph);
    }
    return AnimatedBuilder(
      animation: _controller,
      builder: (_, _) {
        final v = _controller.value;
        return Stack(
          alignment: Alignment.center,
          children: [
            _buildGlyphLayer(prev, 1.0 - v, incoming: false),
            _buildGlyphLayer(widget.glyph, v, incoming: true),
          ],
        );
      },
    );
  }
}

class PrismBarItemReveal extends StatefulWidget {
  const PrismBarItemReveal({
    super.key,
    required this.child,
    this.animateOnMount = true,
    this.activeListenable,
  });

  final Widget child;
  final bool animateOnMount;
  final ValueListenable<bool>? activeListenable;

  @override
  State<PrismBarItemReveal> createState() => _PrismBarItemRevealState();
}

class _PrismBarItemRevealState extends State<PrismBarItemReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController.unbounded(
    vsync: this,
    value: widget.animateOnMount ? 0.0 : 1.0,
  );
  late final ValueNotifier<double> _opacityNotifier = ValueNotifier<double>(
    widget.animateOnMount ? 0.0 : 1.0,
  );
  late final Animation<double> _opacityAnim = Animation.fromValueListenable(
    _opacityNotifier,
  );
  bool _launched = false;

  void _launchIfReady() {
    final active = widget.activeListenable?.value ?? true;
    if (_launched || !active || !widget.animateOnMount) return;
    _launched = true;
    unawaited(
      _controller.animateWith(
        SpringSimulation(
          _prismPresenceSpring,
          0.0,
          1.0,
          0.0,
          snapToEnd: true,
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _controller.addListener(_syncOpacity);
    widget.activeListenable?.addListener(_launchIfReady);
    _launchIfReady();
  }

  @override
  void didUpdateWidget(PrismBarItemReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeListenable != widget.activeListenable) {
      oldWidget.activeListenable?.removeListener(_launchIfReady);
      widget.activeListenable?.addListener(_launchIfReady);
    }
    _launchIfReady();
  }

  void _syncOpacity() {
    _opacityNotifier.value = _controller.value.clamp(0.0, 1.0);
  }

  @override
  void dispose() {
    widget.activeListenable?.removeListener(_launchIfReady);
    _controller.removeListener(_syncOpacity);
    _controller.dispose();
    _opacityNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      child: LiquidGlassFade(opacity: _opacityAnim, child: widget.child),
      builder: (_, child) {
        final v = _controller.value;
        final scale = _prismAbsentScale - (_prismAbsentScale - 1.0) * v;
        if ((scale - 1.0).abs() < 0.001 && v >= 0.999) {
          return child!;
        }
        return Transform.scale(scale: scale, child: child);
      },
    );
  }
}

class _PrismBarActionsSwitcher extends StatefulWidget {
  const _PrismBarActionsSwitcher({
    required this.actionsKey,
    required this.child,
  });

  final Object actionsKey;
  final Widget child;

  @override
  State<_PrismBarActionsSwitcher> createState() =>
      _PrismBarActionsSwitcherState();
}

class _PrismBarActionsSwitcherState extends State<_PrismBarActionsSwitcher>
    with SingleTickerProviderStateMixin {
  static const double _handoffPoint = 0.36;

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
    value: 1.0,
  );
  final ValueNotifier<double> _inOpacity = ValueNotifier<double>(1.0);
  final ValueNotifier<double> _outOpacity = ValueNotifier<double>(0.0);
  late final Animation<double> _inOpacityAnim = Animation.fromValueListenable(
    _inOpacity,
  );
  late final Animation<double> _outOpacityAnim = Animation.fromValueListenable(
    _outOpacity,
  );

  Widget? _leavingChild;

  @override
  void initState() {
    super.initState();
    _controller
      ..addListener(_syncOpacities)
      ..addStatusListener(_onStatus);
  }

  void _syncOpacities() {
    final v = _controller.value;
    if (v < _handoffPoint) {
      final outT = (v / _handoffPoint).clamp(0.0, 1.0);
      _outOpacity.value = Curves.easeIn.transform(1.0 - outT);
      _inOpacity.value = 0.0;
    } else {
      final inT = ((v - _handoffPoint) / (1.0 - _handoffPoint)).clamp(0.0, 1.0);
      _outOpacity.value = 0.0;
      _inOpacity.value = Curves.easeOut.transform((inT / 0.42).clamp(0.0, 1.0));
    }
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _leavingChild != null) {
      setState(() => _leavingChild = null);
    }
  }

  @override
  void didUpdateWidget(_PrismBarActionsSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.actionsKey != widget.actionsKey) {
      _leavingChild = oldWidget.child;
      _inOpacity.value = 0.0;
      _outOpacity.value = 1.0;
      unawaited(_controller.forward(from: 0.0));
    }
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_syncOpacities)
      ..removeStatusListener(_onStatus)
      ..dispose();
    _inOpacity.dispose();
    _outOpacity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final leaving = _leavingChild;
    if (leaving == null) {
      return widget.child;
    }
    return AnimatedBuilder(
      animation: _controller,
      builder: (_, _) {
        final v = _controller.value;
        if (v < _handoffPoint) {
          final outT = Curves.easeInCubic.transform(
            (v / _handoffPoint).clamp(0.0, 1.0),
          );
          final outScale = 1.0 + 0.08 * outT;
          return IgnorePointer(
            child: Transform.scale(
              scale: outScale,
              alignment: AlignmentDirectional.centerEnd,
              child: LiquidGlassFade(
                opacity: _outOpacityAnim,
                child: leaving,
              ),
            ),
          );
        }
        final inT = ((v - _handoffPoint) / (1.0 - _handoffPoint)).clamp(
          0.0,
          1.0,
        );
        final curvedIn = Curves.easeOutCubic.transform(inT);
        final inScale = _prismAbsentScale - (_prismAbsentScale - 1.0) * curvedIn;
        return Transform.scale(
          scale: inScale,
          alignment: AlignmentDirectional.centerEnd,
          child: LiquidGlassFade(
            opacity: _inOpacityAnim,
            child: widget.child,
          ),
        );
      },
    );
  }
}

class AlbumBarTextButton extends StatelessWidget {
  const AlbumBarTextButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.destructive = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final enabled = onPressed != null;
    final baseFg = destructive ? colorScheme.destructive : colorScheme.onSurface;
    final fg = enabled ? baseFg : baseFg.withValues(alpha: 0.38);
    final compact = MediaQuery.sizeOf(context).width < 360;
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 44),
      child: _GlassPillSurface(
        height: TonalButtonSize.bar.button,
        enabled: enabled,
        onTap: onPressed,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 14),
          child: Center(
            widthFactor: 1,
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: (compact ? AppTextStyle.footnote : AppTextStyle.subheadline)
                  .of(context, emphasized: true)
                  .copyWith(color: fg),
            ),
          ),
        ),
      ),
    );
  }
}

class AlbumGlassPillButton extends StatelessWidget {
  const AlbumGlassPillButton({
    super.key,
    required this.glyph,
    required this.label,
    required this.onPressed,
    this.enabled = true,
  });

  final Glyph glyph;
  final String label;
  final VoidCallback onPressed;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final fg = enabled
        ? colorScheme.onSurface
        : colorScheme.onSurface.withValues(alpha: 0.38);
    return _GlassPillSurface(
      height: 44,
      enabled: enabled,
      onTap: enabled ? onPressed : null,
      fallbackShadows: const [
        BoxShadow(
          color: Color(0x18000000),
          blurRadius: 12,
          offset: Offset(0, 4),
        ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            GlyphIcon(glyph, size: 18, color: fg),
            Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: AppTextStyle.subheadline
                  .of(context, emphasized: true)
                  .copyWith(color: fg),
            ),
          ],
        ),
      ),
    );
  }
}

class _GlassPillSurface extends StatefulWidget {
  const _GlassPillSurface({
    required this.height,
    required this.enabled,
    required this.onTap,
    required this.child,
    this.fallbackShadows,
  });

  final double height;
  final bool enabled;
  final VoidCallback? onTap;
  final Widget child;
  final List<BoxShadow>? fallbackShadows;

  @override
  State<_GlassPillSurface> createState() => _GlassPillSurfaceState();
}

class _GlassPillSurfaceState extends State<_GlassPillSurface> {
  final _pointer = ValueNotifier<int?>(null);

  @override
  void dispose() {
    _pointer.dispose();
    super.dispose();
  }

  void _onDown(PointerDownEvent e) {
    if (_pointer.value == null && e.buttons & kPrimaryButton != 0) {
      _pointer.value = e.pointer;
    }
  }

  void _onEnd(PointerEvent e) {
    if (e.pointer == _pointer.value) {
      _pointer.value = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final glass = LiquidGlassScope.of(context);
    final surface = glass
        ? Listener(
            onPointerDown: widget.enabled ? _onDown : null,
            onPointerUp: _onEnd,
            onPointerCancel: _onEnd,
            child: ValueListenableBuilder<int?>(
              valueListenable: _pointer,
              builder: (_, p, child) => LiquidGlass(
                style: LiquidGlassStyle.regular(colorScheme),
                pressed: p != null,
                child: child,
              ),
              child: widget.child,
            ),
          )
        : DecoratedBox(
            decoration: ShapeDecoration(
              color: context.raisedSurfaceLevel.colorOf(colorScheme),
              shape: AppShape.full,
              shadows: widget.fallbackShadows,
            ),
            child: widget.child,
          );

    return SizedBox(
      height: widget.height,
      child: ElasticPress(
        enabled: widget.enabled,
        child: PressRegion(
          onTap: widget.onTap,
          shape: AppShape.full,
          overlay: glass ? PressRegion.focusOverlay : PressRegion.pressOverlay,
          child: surface,
        ),
      ),
    );
  }
}

Widget _buildAlbumAppBar({
  required BuildContext context,
  String Function(BuildContext context)? titleOf,
  Widget Function(BuildContext context)? titleWidgetOf,
  IconButtonData? Function(BuildContext context)? leadingDataOf,
  List<Widget> Function(BuildContext context)? actionsOf,
  Object Function(BuildContext context)? actionsKeyOf,
  Brightness? overlayBrightness,
  bool presentItems = true,
  bool animateLeading = false,
  bool animateLeadingGlyph = false,
  bool animateActions = false,
  bool animateTitle = false,
  ValueListenable<bool>? revealActiveListenable,
  Animation<double>? leadingOpacity,
  Animation<double>? contentOpacity,
}) {
  final leadingData = leadingDataOf?.call(context);
  final hasLeading = leadingData != null;
  final isMobileView = ViewScope.isMobileOf(context);
  final compact = isCompactBar(context, isMobileView);
  final titleEndInset = appBarActionInset(context, compact);
  final actions = actionsOf?.call(context) ?? const <Widget>[];
  Widget? leadingButton = hasLeading
      ? albumBarIconButton(leadingData, animateGlyph: animateLeadingGlyph)
      : null;
  if (leadingButton != null && animateLeading) {
    leadingButton = PrismBarItemReveal(
      activeListenable: revealActiveListenable,
      child: leadingButton,
    );
  }
  if (leadingButton != null && leadingOpacity != null) {
    leadingButton = LiquidGlassFade(
      opacity: leadingOpacity,
      child: leadingButton,
    );
  }
  final leading = leadingButton == null
      ? null
      : Center(
          child: presentItems
              ? BarItemPresence(child: leadingButton)
              : leadingButton,
        );
  Widget rawTitle = titleWidgetOf != null
      ? titleWidgetOf(context)
      : Text(titleOf!(context));
  if (actionsKeyOf != null) {
    final modeKey = actionsKeyOf(context);
    rawTitle = AnimatedSwitcher(
      duration: const Duration(milliseconds: 220),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        alignment: AlignmentDirectional.centerStart,
        children: [...previousChildren, ?currentChild],
      ),
      child: KeyedSubtree(key: ValueKey(modeKey), child: rawTitle),
    );
  }
  if (animateTitle) {
    rawTitle = PrismBarItemReveal(
      activeListenable: revealActiveListenable,
      child: rawTitle,
    );
  }
  if (contentOpacity != null) {
    rawTitle = LiquidGlassFade(opacity: contentOpacity, child: rawTitle);
  }
  final presentedTitle = presentItems
      ? BarItemPresence.title(child: rawTitle)
      : rawTitle;
  final title = hasLeading
      ? Padding(
          padding: EdgeInsetsDirectional.only(end: titleEndInset),
          child: presentedTitle,
        )
      : presentedTitle;

  final List<Widget> builtActions;
  if (actions.isEmpty) {
    builtActions = const [];
  } else if (actionsKeyOf != null) {
    final generated = genActions(actions, edge: AppBarActionEdge.container);
    final trailingGap = generated.isNotEmpty && generated.last is ActionEdgeGap
        ? generated.last
        : null;
    final bodyItems = trailingGap != null
        ? generated.sublist(0, generated.length - 1)
        : generated;
    final row = Row(mainAxisSize: MainAxisSize.min, children: bodyItems);
    Widget switched = _PrismBarActionsSwitcher(
      actionsKey: actionsKeyOf(context),
      child: row,
    );
    if (contentOpacity != null) {
      switched = LiquidGlassFade(opacity: contentOpacity, child: switched);
    }
    builtActions = [
      presentItems ? BarItemPresence(child: switched) : switched,
      ?trailingGap,
    ];
  } else {
    builtActions = <Widget>[];
    for (final item in genActions(actions, edge: AppBarActionEdge.container)) {
      if (item is SizedBox || item is ActionEdgeGap) {
        builtActions.add(item);
      } else if (presentItems) {
        builtActions.add(BarItemPresence(child: item));
      } else {
        var wrapped = animateActions
            ? PrismBarItemReveal(
                activeListenable: revealActiveListenable,
                child: item,
              )
            : item;
        if (contentOpacity != null) {
          wrapped = LiquidGlassFade(opacity: contentOpacity, child: wrapped);
        }
        builtActions.add(wrapped);
      }
    }
  }

  return TonalButtonTheme(
    glass: LiquidGlassScope.of(context),
    size: TonalButtonSize.bar,
    child: AppBar(
      clipBehavior: Clip.none,
      leading: leading,
      titleSpacing: hasLeading ? 0 : null,
      titleTextStyle: hasLeading
          ? AppTextStyle.headline.of(context)
          : AppTextStyle.pageTitle.of(context),
      title: title,
      systemOverlayStyle: EdgeToEdgeOverlay.styleFor(
        overlayBrightness ?? DarkChromeScope.overlayBrightnessOf(context),
      ),
      actions: builtActions,
    ),
  );
}

ScaffoldBar buildAlbumScaffoldBar({
  required Listenable listenable,
  ValueNotifier<bool>? loading,
  required String Function(BuildContext context) titleOf,
  IconButtonData? Function(BuildContext context)? leadingDataOf,
  List<Widget> Function(BuildContext context)? actionsOf,
  Object Function(BuildContext context)? actionsKeyOf,
  Color? backgroundColor,
  Brightness? overlayBrightness,
  bool presentItems = true,
  bool animateLeadingGlyph = false,
}) {
  return ScaffoldBar(
    isCompact: false,
    listenable: listenable,
    loading: loading ?? _idleLoading,
    backgroundColor: backgroundColor,
    builder: (context) => _buildAlbumAppBar(
      context: context,
      titleOf: titleOf,
      leadingDataOf: leadingDataOf,
      actionsOf: actionsOf,
      actionsKeyOf: actionsKeyOf,
      overlayBrightness: overlayBrightness ?? Theme.brightnessOf(context),
      presentItems: presentItems,
      animateLeadingGlyph: animateLeadingGlyph,
    ),
  );
}

class AlbumOverlayBar extends StatelessWidget implements PreferredSizeWidget {
  const AlbumOverlayBar({
    super.key,
    required this.listenable,
    this.titleOf,
    this.titleWidgetOf,
    this.leadingDataOf,
    this.actionsOf,
    this.actionsKeyOf,
    this.overlayBrightness,
    this.presentItems = false,
    this.animateLeading = false,
    this.animateLeadingGlyph = false,
    this.animateActions = false,
    this.animateTitle = false,
    this.revealActiveListenable,
    this.leadingOpacity,
    this.contentOpacity,
  }) : assert(titleOf != null || titleWidgetOf != null);

  final Listenable listenable;
  final String Function(BuildContext context)? titleOf;
  final Widget Function(BuildContext context)? titleWidgetOf;
  final IconButtonData? Function(BuildContext context)? leadingDataOf;
  final List<Widget> Function(BuildContext context)? actionsOf;
  final Object Function(BuildContext context)? actionsKeyOf;
  final Brightness? overlayBrightness;
  final bool presentItems;
  final bool animateLeading;
  final bool animateLeadingGlyph;
  final bool animateActions;
  final bool animateTitle;
  final ValueListenable<bool>? revealActiveListenable;
  final Animation<double>? leadingOpacity;
  final Animation<double>? contentOpacity;

  @override
  Size get preferredSize => const Size.fromHeight(pageToolbarHeight);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: listenable,
      builder: (context, _) => _buildAlbumAppBar(
        context: context,
        titleOf: titleOf,
        titleWidgetOf: titleWidgetOf,
        leadingDataOf: leadingDataOf,
        actionsOf: actionsOf,
        actionsKeyOf: actionsKeyOf,
        overlayBrightness: overlayBrightness,
        presentItems: presentItems,
        animateLeading: animateLeading,
        animateLeadingGlyph: animateLeadingGlyph,
        animateActions: animateActions,
        animateTitle: animateTitle,
        revealActiveListenable: revealActiveListenable,
        leadingOpacity: leadingOpacity,
        contentOpacity: contentOpacity,
      ),
    );
  }
}
