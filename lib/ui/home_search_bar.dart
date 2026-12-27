import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import 'edge_to_edge.dart';

const double _searchFieldGap = 12;
const double _searchFieldTextInset = 41;
const double _searchFieldRevealMargin = 6;
final ValueNotifier<bool> _idleSearchLoading = ValueNotifier<bool>(false);

final SpringDescription _searchOpenSpring = SpringDescription.withDampingRatio(
  mass: 1,
  stiffness: 390,
  ratio: 0.75,
);

final SpringDescription _searchCloseSpring = SpringDescription.withDampingRatio(
  mass: 1,
  stiffness: 600,
  ratio: 0.75,
);

Rect _liftedRect(Rect rect, double lift) {
  final scale = math.max(0.0, 1 + lift * ElasticPress.growthOf(rect.longestSide));
  return Rect.fromCenter(
    center: rect.center,
    width: math.max(0.0, rect.width * scale),
    height: math.max(0.0, rect.height * scale),
  );
}

Rect _clampNonNegativeRect(Rect rect) {
  if (rect.width >= 0 && rect.height >= 0) return rect;
  return Rect.fromLTWH(
    rect.left,
    rect.top,
    math.max(0.0, rect.width),
    math.max(0.0, rect.height),
  );
}

final class HomeSearchController extends ChangeNotifier {
  HomeSearchController() {
    textController.addListener(_onTextChanged);
  }

  final TextEditingController textController = TextEditingController();
  final FocusNode focusNode = FocusNode();

  bool _searching = false;

  bool get isSearching => _searching;
  String get query => _searching ? textController.text : '';
  bool get isFiltering => query.trim().isNotEmpty;

  void _onTextChanged() {
    if (_searching) {
      notifyListeners();
    }
  }

  void _setSearching(bool value) {
    if (_searching == value) return;
    _searching = value;
    notifyListeners();
  }

  void unfocus() => focusNode.unfocus();

  @override
  void dispose() {
    textController.removeListener(_onTextChanged);
    textController.dispose();
    focusNode.dispose();
    super.dispose();
  }
}

class HomeSearchBar extends StatefulWidget implements PreferredSizeWidget {
  const HomeSearchBar({
    super.key,
    required this.controller,
    required this.listenable,
    required this.canSearchOf,
    required this.sortActionOf,
    this.title = '截图相册',
    this.hintText = '搜索应用',
  });

  final HomeSearchController controller;
  final Listenable listenable;
  final bool Function() canSearchOf;
  final IconButtonData Function(BuildContext context) sortActionOf;
  final String title;
  final String hintText;

  @override
  Size get preferredSize => const Size.fromHeight(pageToolbarHeight);

  @override
  State<HomeSearchBar> createState() => _HomeSearchBarState();
}

class _HomeSearchBarState extends State<HomeSearchBar>
    with SingleTickerProviderStateMixin {
  final _origin = ValueNotifier<_SearchOrigin?>(null);
  final _covered = ValueNotifier<bool>(false);
  final _barKey = GlobalKey();
  final _searchGroupKey = GlobalKey();
  final _searchFieldKey = GlobalKey();

  late final _SearchMotion _motion = _SearchMotion(this);
  late final Animation<double> _titleOpacity = _motion.drive(
    (frame) => frame.titleOpacity,
  );
  late final Animation<double> _leadOpacity = _motion.drive(
    (frame) => frame.leadOpacity,
  );
  late final Animation<double> _overlayOpacity = _motion.drive(
    (frame) => frame.fieldOpacity,
  );
  late final Animation<double> _glyphOpacity = _motion.drive(
    (frame) => frame.glyphOpacity,
  );
  late final Animation<double> _flankOpacity = _motion.drive(
    (frame) => frame.flankOpacity,
  );

  late Listenable _barListenable;

  @override
  void initState() {
    super.initState();
    _rebuildBarListenable();
    _motion.addStatusListener((status) {
      if (!status.isAnimating && mounted) {
        _covered.value = widget.controller.isSearching;
      }
    });
  }

  @override
  void didUpdateWidget(HomeSearchBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.listenable != widget.listenable ||
        oldWidget.controller != widget.controller) {
      _rebuildBarListenable();
    }
  }

  void _rebuildBarListenable() {
    _barListenable = Listenable.merge([
      widget.listenable,
      widget.controller,
      _covered,
    ]);
  }

  Rect? _measureInBar(GlobalKey key) {
    final bar = _barKey.currentContext?.findRenderObject();
    final box = key.currentContext?.findRenderObject();
    if (box is! RenderBox || bar is! RenderBox || !box.hasSize) {
      return null;
    }
    return box.localToGlobal(Offset.zero, ancestor: bar) & box.size;
  }

  _SearchOrigin? _measureOrigin() {
    final group = _measureInBar(_searchGroupKey);
    if (group == null) return null;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return _SearchOrigin.fromGroup(group, rtl: rtl);
  }

  void _openSearch() {
    if (widget.controller.isSearching) {
      widget.controller.focusNode.requestFocus();
      return;
    }
    final measured = _measureOrigin();
    if (measured != null) {
      _origin.value = measured;
    }
    widget.controller._setSearching(true);
    _moveSearch(open: true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.controller.isSearching) {
        widget.controller.focusNode.requestFocus();
      }
    });
  }

  void _closeSearch() {
    if (!widget.controller.isSearching) return;
    widget.controller.textController.clear();
    widget.controller.focusNode.unfocus();
    widget.controller._setSearching(false);
    _moveSearch(open: false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.controller.isSearching) return;
      final measured = _measureOrigin();
      if (measured != null) {
        _origin.value = measured;
      }
    });
  }

  void _moveSearch({required bool open}) {
    _covered.value = false;
    if (context.disableAnimations) {
      _motion.jumpTo(open: open);
      _covered.value = widget.controller.isSearching;
      return;
    }
    _motion.moveTo(open: open);
  }

  @override
  void dispose() {
    _origin.dispose();
    _covered.dispose();
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ScaffoldBar(
      isCompact: false,
      loading: _idleSearchLoading,
      listenable: _barListenable,
      builder: (context) {
        final searching = widget.controller.isSearching;
        final canSearch = searching || widget.canSearchOf();
        final isCovered = _covered.value;
        final colorScheme = context.colorScheme;
        final glass = LiquidGlassScope.of(context);
        final sortAction = canSearch ? widget.sortActionOf(context) : null;

        final titleWidget = FadeTransition(
          opacity: _titleOpacity,
          child: ExcludeFocus(
            excluding: searching,
            child: ExcludeSemantics(
              excluding: searching,
              child: IgnorePointer(
                ignoring: searching,
                child: BarItemPresence.title(child: Text(widget.title)),
              ),
            ),
          ),
        );

        final actions = <Widget>[
          if (!isCovered && canSearch && sortAction != null)
            for (final item in genActions(
              [
                _SearchGroupMotion(
                  groupKey: _searchGroupKey,
                  motion: _motion,
                  leadOpacity: _leadOpacity,
                  glyphOpacity: _glyphOpacity,
                  searching: searching,
                  onSearchPressed: _openSearch,
                  sortAction: sortAction,
                ),
              ],
              edge: AppBarActionEdge.container,
            ))
              if (item is SizedBox || item is ActionEdgeGap)
                item
              else
                BarItemPresence(child: item),
        ];

        final appBar = AppBar(
          clipBehavior: Clip.none,
          titleTextStyle: AppTextStyle.pageTitle.of(context),
          title: isCovered ? null : titleWidget,
          systemOverlayStyle: EdgeToEdgeOverlay.styleFor(
            DarkChromeScope.overlayBrightnessOf(context),
          ),
          actions: actions,
        );

        return TonalButtonTheme(
          glass: glass,
          size: TonalButtonSize.bar,
          child: Stack(
            key: _barKey,
            fit: StackFit.passthrough,
            children: [
              appBar,
              if (canSearch && sortAction != null)
                Positioned.fill(
                  child: _BarSearchOverlay(
                    motion: _motion,
                    opacity: _overlayOpacity,
                    flankOpacity: _flankOpacity,
                    origin: _origin,
                    fieldKey: _searchFieldKey,
                    searching: searching,
                    hintText: widget.hintText,
                    sortAction: sortAction,
                    glass: glass ? LiquidGlassStyle.regular(colorScheme) : null,
                    color: context.raisedSurfaceLevel.colorOf(colorScheme),
                    onClose: _closeSearch,
                    field: ButtonTheme(
                      data: ButtonTheme.of(context),
                      child: SearchField(
                        autofocus: true,
                        autocorrect: false,
                        enableIMEPersonalizedLearning: false,
                        controller: widget.controller.textController,
                        focusNode: widget.controller.focusNode,
                        hintText: widget.hintText,
                      ),
                    ),
                  ),
                ),
              if (searching)
                BackLayerScope(
                  onBack: _closeSearch,
                  child: const SizedBox.shrink(),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _SearchFrame {
  const _SearchFrame({
    required this.fieldGrowth,
    required this.slotCollapse,
    required this.fieldOpacity,
    required this.titleOpacity,
    required this.flankOpacity,
    required this.contentOpacity,
    required this.glyphOpacity,
    required this.groupSwell,
    required this.glassLift,
    required this.leadOpacity,
  });

  static const closed = _SearchFrame(
    fieldGrowth: 0,
    slotCollapse: 0,
    fieldOpacity: 0,
    titleOpacity: 1,
    flankOpacity: 0,
    contentOpacity: 0,
    glyphOpacity: 1,
    groupSwell: 0,
    glassLift: 0,
    leadOpacity: 1,
  );

  static const open = _SearchFrame(
    fieldGrowth: 1,
    slotCollapse: 1,
    fieldOpacity: 1,
    titleOpacity: 0,
    flankOpacity: 1,
    contentOpacity: 1,
    glyphOpacity: 0,
    groupSwell: 0,
    glassLift: 0,
    leadOpacity: 0,
  );

  final double fieldGrowth;
  final double slotCollapse;
  final double fieldOpacity;
  final double titleOpacity;
  final double flankOpacity;
  final double contentOpacity;
  final double glyphOpacity;
  final double groupSwell;
  final double glassLift;
  final double leadOpacity;
}

class _SearchMove {
  _SearchMove({
    required this.opens,
    required this.from,
    required Simulation this.growth,
    required this.delay,
  });

  _SearchMove.settled({required this.opens})
    : from = opens ? _SearchFrame.open : _SearchFrame.closed,
      growth = null,
      delay = 0;

  final bool opens;
  final _SearchFrame from;
  final Simulation? growth;
  final double delay;

  double growthAt(double time) =>
      growth?.x(math.max(0, time - delay)) ?? (opens ? 1 : 0);

  double growthVelocityAt(double time) =>
      time < delay ? 0 : growth?.dx(time - delay) ?? 0;

  bool growthSettledAt(double time) =>
      growth?.isDone(math.max(0, time - delay)) ?? true;

  bool isDoneAt(double time) =>
      growth == null ||
      (time >= (opens ? 0.29 : 0.55) && growthSettledAt(time));

  static double _step(
    double time,
    double from,
    double target,
    double start,
    double end, [
    Curve curve = Curves.linear,
  ]) {
    final t = ((time - start) / (end - start)).clamp(0.0, 1.0);
    return lerpDouble(from, target, curve.transform(t))!;
  }

  _SearchFrame at(double time) {
    if (isDoneAt(time)) {
      return opens ? _SearchFrame.open : _SearchFrame.closed;
    }
    return opens ? _openingAt(time) : _closingAt(time);
  }

  _SearchFrame _openingAt(double time) {
    final growth = growthAt(time);
    final contentReveal = _step(
      time,
      from.contentOpacity,
      1,
      0.14,
      0.25,
      Curves.easeInOut,
    );
    final widthGate = ((growth - 0.70) / 0.22).clamp(0.0, 1.0);
    return _SearchFrame(
      fieldGrowth: growth,
      slotCollapse: _step(time, from.slotCollapse, 1, 0, 0.08, Curves.easeOut),
      fieldOpacity: _step(time, from.fieldOpacity, 1, 0, 0.05),
      titleOpacity: _step(time, from.titleOpacity, 0, 0, 0.08),
      flankOpacity: _step(time, from.flankOpacity, 1, 0.08, 0.20),
      contentOpacity: math.min(contentReveal, widthGate),
      glyphOpacity: _step(time, from.glyphOpacity, 0, 0, 0.03),
      groupSwell: _step(time, from.groupSwell, 0, 0, 0.10),
      glassLift: _step(
        time,
        _step(time, from.glassLift, 1, 0.02, 0.12, Curves.easeOut),
        0,
        0.16,
        0.29,
        Curves.easeInOut,
      ),
      leadOpacity: _step(time, from.leadOpacity, 0, 0.02, 0.08),
    );
  }

  _SearchFrame _closingAt(double time) {
    return _SearchFrame(
      fieldGrowth: growthAt(time),
      slotCollapse: _step(
        time,
        from.slotCollapse,
        0,
        0.17,
        0.33,
        Curves.easeInOut,
      ),
      fieldOpacity: _step(time, from.fieldOpacity, 0, 0.19, 0.29),
      titleOpacity: _step(time, from.titleOpacity, 1, 0.08, 0.19),
      flankOpacity: _step(time, from.flankOpacity, 0, 0.11, 0.20),
      contentOpacity: _step(time, from.contentOpacity, 0, 0, 0.04),
      glyphOpacity: _step(time, from.glyphOpacity, 1, 0.30, 0.46),
      groupSwell: _step(
        time,
        _step(time, from.groupSwell, 1, 0.27, 0.36, Curves.easeOut),
        0,
        0.36,
        0.55,
        Curves.easeInOut,
      ),
      glassLift: _step(
        time,
        _step(time, from.glassLift, 1, 0.06, 0.16, Curves.easeOut),
        0,
        0.21,
        0.32,
        Curves.easeInOut,
      ),
      leadOpacity: _step(time, from.leadOpacity, 1, 0.18, 0.26),
    );
  }
}

class _SearchClock extends Simulation {
  _SearchClock(this.move);

  final _SearchMove move;

  @override
  double x(double time) => time;

  @override
  double dx(double time) => 1;

  @override
  bool isDone(double time) => move.isDoneAt(time);
}

class _SearchChannel extends Animatable<double> {
  const _SearchChannel(this.motion, this.of);

  final _SearchMotion motion;
  final double Function(_SearchFrame frame) of;

  @override
  double transform(double t) => of(motion.frame).clamp(0.0, 1.0);
}

final class _SearchOrigin {
  const _SearchOrigin(this.group, this.withoutSearch);

  factory _SearchOrigin.fromGroup(Rect group, {required bool rtl}) {
    final button = TonalButtonSize.bar.button;
    return rtl
        ? _SearchOrigin(
            Rect.fromLTRB(
              group.left,
              group.top,
              group.left + button * 2,
              group.bottom,
            ),
            Rect.fromLTRB(
              group.left,
              group.top,
              group.left + button,
              group.bottom,
            ),
          )
        : _SearchOrigin(
            Rect.fromLTRB(
              group.right - button * 2,
              group.top,
              group.right,
              group.bottom,
            ),
            Rect.fromLTRB(
              group.right - button,
              group.top,
              group.right,
              group.bottom,
            ),
          );
  }

  final Rect group;
  final Rect withoutSearch;

  Rect at(double slotCollapse) =>
      Rect.lerp(group, withoutSearch, slotCollapse)!;
}

final class _SearchMotion {
  _SearchMotion(TickerProvider vsync)
    : _clock = AnimationController.unbounded(vsync: vsync);

  final AnimationController _clock;
  var _move = _SearchMove.settled(opens: false);
  ({_SearchMove move, double time, _SearchFrame frame})? _last;

  Listenable get listenable => _clock;
  bool get isAnimating => _clock.isAnimating;

  _SearchFrame get frame {
    final time = _clock.value;
    final last = _last;
    if (last != null && identical(last.move, _move) && last.time == time) {
      return last.frame;
    }
    final next = _move.at(time);
    _last = (move: _move, time: time, frame: next);
    return next;
  }

  Animation<double> drive(double Function(_SearchFrame frame) of) =>
      _clock.drive(_SearchChannel(this, of));

  void addStatusListener(AnimationStatusListener listener) =>
      _clock.addStatusListener(listener);

  void moveTo({required bool open}) {
    final time = _clock.value;
    final last = _move;
    _move = _SearchMove(
      opens: open,
      from: last.at(time),
      growth: SpringSimulation(
        open ? _searchOpenSpring : _searchCloseSpring,
        last.growthAt(time),
        open ? 1 : 0,
        last.growthVelocityAt(time),
        snapToEnd: true,
      ),
      delay: !last.growthSettledAt(time)
          ? 0
          : open
          ? 0.05
          : 0.04,
    );
    _clock.animateWith(_SearchClock(_move));
  }

  void jumpTo({required bool open}) {
    _move = _SearchMove.settled(opens: open);
    _clock.value = 0;
  }

  void dispose() => _clock.dispose();
}

class _SearchLead extends StatelessWidget {
  const _SearchLead({
    required this.motion,
    required this.glyphOpacity,
    required this.child,
  });

  final _SearchMotion motion;
  final Animation<double> glyphOpacity;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: motion.listenable,
      builder: (_, child) {
        final frame = motion.frame;
        return ClipRect(
          clipBehavior: frame.slotCollapse > 0 ? Clip.hardEdge : Clip.none,
          child: Align(
            widthFactor: (1 - frame.slotCollapse).clamp(0.0, 1.0),
            heightFactor: 1,
            child: child,
          ),
        );
      },
      child: FadeTransition(opacity: glyphOpacity, child: child),
    );
  }
}

class _SearchGroupMotion extends StatelessWidget {
  const _SearchGroupMotion({
    required this.groupKey,
    required this.motion,
    required this.leadOpacity,
    required this.glyphOpacity,
    required this.searching,
    required this.onSearchPressed,
    required this.sortAction,
  });

  final GlobalKey groupKey;
  final _SearchMotion motion;
  final Animation<double> leadOpacity;
  final Animation<double> glyphOpacity;
  final bool searching;
  final VoidCallback onSearchPressed;
  final IconButtonData sortAction;

  @override
  Widget build(BuildContext context) {
    final slotWidth = TonalButtonSize.bar.button;
    final fullWidth = slotWidth * 2;
    final group = TonalButtonGroup(
      children: [
        _SearchLead(
          motion: motion,
          glyphOpacity: glyphOpacity,
          child: AppBarActionButton(
            data: IconButtonData(
              glyph: Glyphs.search,
              tooltip: '搜索应用',
              onPressed: onSearchPressed,
            ),
          ),
        ),
        AppBarActionButton(data: sortAction),
      ],
    );

    return ExcludeFocus(
      excluding: searching,
      child: ExcludeSemantics(
        excluding: searching,
        child: IgnorePointer(
          ignoring: searching,
          child: LiquidGlassFade(
            opacity: leadOpacity,
            child: KeyedSubtree(
              key: groupKey,
              child: AnimatedBuilder(
                animation: motion.listenable,
                builder: (_, child) {
                  final frame = motion.frame;
                  final currentWidth = math.max(
                    1.0,
                    fullWidth - slotWidth * frame.slotCollapse,
                  );
                  final lift = frame.glassLift + frame.groupSwell;
                  final scale = math.max(
                    0.0,
                    1 + lift * ElasticPress.growthOf(currentWidth),
                  );
                  if ((scale - 1.0).abs() < 0.0005) {
                    return child!;
                  }
                  return Transform.scale(scale: scale, child: child);
                },
                child: group,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BarSearchOverlay extends StatelessWidget {
  const _BarSearchOverlay({
    required this.motion,
    required this.opacity,
    required this.flankOpacity,
    required this.origin,
    required this.fieldKey,
    required this.searching,
    required this.hintText,
    required this.sortAction,
    required this.glass,
    required this.color,
    required this.onClose,
    required this.field,
  });

  final _SearchMotion motion;
  final Animation<double> opacity;
  final Animation<double> flankOpacity;
  final ValueListenable<_SearchOrigin?> origin;
  final GlobalKey fieldKey;
  final bool searching;
  final String hintText;
  final IconButtonData sortAction;
  final LiquidGlassStyle? glass;
  final Color color;
  final VoidCallback onClose;
  final Widget field;

  static double _measureHintWidth(BuildContext context, String hintText) {
    if (hintText.isEmpty) return 0;
    final painter = TextPainter(
      text: TextSpan(text: hintText, style: AppTextStyle.body.of(context)),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  static double _pixelWidthGate({
    required double currentWidth,
    required double fullWidth,
    required double minContentWidth,
  }) {
    if (fullWidth <= 0 || currentWidth >= fullWidth) return 1.0;
    final safeStart = minContentWidth < fullWidth
        ? minContentWidth
        : fullWidth * 0.95;
    final ramp = math.min(24.0, fullWidth - safeStart);
    if (ramp <= 0) return currentWidth >= safeStart ? 1.0 : 0.0;
    return ((currentWidth - safeStart) / ramp).clamp(0.0, 1.0);
  }

  Widget _buildFlank({
    required Rect rest,
    required Widget child,
    required Rect fieldRect,
    required _SearchFrame frame,
    required double height,
    required double grown,
    required bool leads,
    required bool rtl,
  }) {
    final facesRight = leads != rtl;
    final reach = lerpDouble(height / 2, -_searchFieldGap, grown)!;
    final anchor = facesRight
        ? fieldRect.left + reach
        : fieldRect.right - reach;
    final size = rest.size * grown;
    final baseRect = Rect.fromLTWH(
      facesRight ? anchor - size.width : anchor,
      rest.center.dy - size.height / 2,
      size.width,
      size.height,
    );
    final lifted = _clampNonNegativeRect(_liftedRect(baseRect, frame.glassLift));
    final scale = rest.width <= 0
        ? 1.0
        : math.max(0.0, lifted.width / rest.width);

    return Positioned.fromRect(
      rect: rest,
      child: Transform(
        transform: Matrix4.translationValues(
          lifted.left - rest.left,
          lifted.top - rest.top,
          0,
        )..scaleByDouble(scale, scale, 1, 1),
        child: LiquidGlassFade(opacity: flankOpacity, child: child),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final inset = appBarActionInset(
      context,
      isCompactBar(context, ViewScope.isMobileOf(context)),
    );
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final height = TonalButtonSize.bar.button;
    final minContentWidth =
        _searchFieldTextInset +
        _measureHintWidth(context, hintText) +
        _searchFieldRevealMargin;

    final sortFlank = ElasticPress(
      enabled:
          !sortAction.isLoading &&
          (sortAction.onPressed != null || sortAction.menuItems != null),
      child: AppBarActionButton(data: sortAction),
    );
    final cancel = ElasticPress(
      child: AppBarActionButton(
        data: IconButtonData(
          glyph: Glyphs.close,
          tooltip: '关闭搜索',
          onPressed: onClose,
        ),
      ),
    );

    return ExcludeFocus(
      excluding: !searching,
      child: IgnorePointer(
        ignoring: !searching,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final top =
                constraints.maxHeight - (pageToolbarHeight + height) / 2;
            final start = (rtl ? padding.right : padding.left) + inset;
            final end = width - (rtl ? padding.left : padding.right) - inset;
            final actionsRoom = height + _searchFieldGap;
            final fieldStart = start + actionsRoom;
            final fieldEnd = math.max(
              fieldStart,
              end - height - _searchFieldGap,
            );

            Rect place(double from, double to) => Rect.fromLTRB(
              rtl ? width - to : from,
              top,
              rtl ? width - from : to,
              top + height,
            );

            final slot = _clampNonNegativeRect(place(fieldStart, fieldEnd));
            final actionsRect = _clampNonNegativeRect(
              place(start, start + height),
            );
            final cancelRect = _clampNonNegativeRect(place(end - height, end));

            final search = AnimatedBuilder(
              animation: Listenable.merge([motion.listenable, origin]),
              child: OverflowBox(
                alignment: AlignmentDirectional.centerStart,
                minWidth: slot.width,
                maxWidth: slot.width,
                child: field,
              ),
              builder: (_, content) {
                if (!searching && !motion.isAnimating) {
                  return const SizedBox.shrink();
                }
                final frame = motion.frame;
                final growth = frame.fieldGrowth;
                final grown = math.max(0.0, growth);
                final fromRect =
                    origin.value?.at(frame.slotCollapse) ?? cancelRect;
                final fieldRect = _clampNonNegativeRect(
                  _liftedRect(
                    Rect.lerp(fromRect, slot, growth)!,
                    frame.glassLift,
                  ),
                );
                final effectiveContentOpacity = math
                    .min(
                      frame.contentOpacity,
                      _pixelWidthGate(
                        currentWidth: fieldRect.width,
                        fullWidth: slot.width,
                        minContentWidth: minContentWidth,
                      ),
                    )
                    .clamp(0.0, 1.0);

                return TextFieldTapRegion(
                  child: Stack(
                    children: [
                      Positioned.fromRect(
                        rect: fieldRect,
                        child: ElasticPress(
                          key: fieldKey,
                          child: GooPane(
                            child: ClipRSuperellipse(
                              borderRadius: AppRadius.full,
                              child: FadeTransition(
                                opacity: AlwaysStoppedAnimation<double>(
                                  effectiveContentOpacity,
                                ),
                                child: content,
                              ),
                            ),
                          ),
                        ),
                      ),
                      _buildFlank(
                        rest: actionsRect,
                        child: sortFlank,
                        fieldRect: fieldRect,
                        frame: frame,
                        height: height,
                        grown: grown,
                        leads: true,
                        rtl: rtl,
                      ),
                      _buildFlank(
                        rest: cancelRect,
                        child: cancel,
                        fieldRect: fieldRect,
                        frame: frame,
                        height: height,
                        grown: grown,
                        leads: false,
                        rtl: rtl,
                      ),
                    ],
                  ),
                );
              },
            );

            return LiquidGlassFade(
              opacity: opacity,
              child: GooSurface(
                glass: glass,
                color: color,
                child: TonalButtonTheme(glass: glass != null, child: search),
              ),
            );
          },
        ),
      ),
    );
  }
}
