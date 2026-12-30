import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../domain/path_utils.dart';
import '../domain/shot_catalog.dart';
import 'album_visual_tokens.dart';

const int _minYear = 2000;
const int _maxYear = 2100;
final DateTime _minDate = DateTime(_minYear, 1, 1);
final DateTime _maxDate = DateTime(_maxYear, 12, 31);

DateTime _clampDate(DateTime dt) {
  if (dt.isBefore(_minDate)) return _minDate;
  if (dt.isAfter(_maxDate)) return _maxDate;
  return dt;
}

DateTime _withDateComponent(
  DateTime base, {
  int? year,
  int? month,
  int? day,
}) {
  final y = (year ?? base.year).clamp(_minYear, _maxYear);
  final m = (month ?? base.month).clamp(1, 12);
  final maxDay = ShotCatalog.daysInMonth(y, m);
  final d = (day ?? base.day).clamp(1, maxDay);
  return _clampDate(DateTime(y, m, d));
}

Future<DateRangeFilter?> showDateRangeFilterDialog({
  required BuildContext context,
  required DateRangeFilter current,
  required List<String> availableDays,
}) {
  return showFloatingDialog<DateRangeFilter>(
    context: context,
    child: _DateRangeDialog(
      current: current,
      availableDays: availableDays,
    ),
  );
}

class _DateRangeDialog extends StatefulWidget {
  const _DateRangeDialog({
    required this.current,
    required this.availableDays,
  });

  final DateRangeFilter current;
  final List<String> availableDays;

  @override
  State<_DateRangeDialog> createState() => _DateRangeDialogState();
}

class _DateRangeDialogState extends State<_DateRangeDialog> {
  late DateTime _from;
  late DateTime _to;
  VoidCallback? _activeFieldCommit;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final fallbackLatest = widget.availableDays.isNotEmpty
        ? parseYmd(widget.availableDays.first) ?? now
        : now;
    final fallbackEarliest = widget.availableDays.isNotEmpty
        ? parseYmd(widget.availableDays.last) ?? fallbackLatest
        : fallbackLatest;
    _from = _clampDate(parseYmd(widget.current.from) ?? fallbackEarliest);
    _to = _clampDate(parseYmd(widget.current.to) ?? fallbackLatest);
    if (_to.isBefore(_from)) {
      _to = _from;
    }
  }

  void _updateFrom(DateTime next) {
    if (next == _from && !_to.isBefore(next)) return;
    setState(() {
      _from = next;
      if (_to.isBefore(_from)) {
        _to = _from;
      }
    });
  }

  void _updateTo(DateTime next) {
    if (next == _to && !_from.isAfter(next)) return;
    setState(() {
      _to = next;
      if (_from.isAfter(_to)) {
        _from = _to;
      }
    });
  }

  void _registerCommit(VoidCallback commit) {
    _activeFieldCommit = commit;
  }

  void _unregisterCommit(VoidCallback commit) {
    if (identical(_activeFieldCommit, commit)) {
      _activeFieldCommit = null;
    }
  }

  void _apply() {
    _activeFieldCommit?.call();
    Navigator.of(context).pop(
      DateRangeFilter(from: formatYmd(_from), to: formatYmd(_to)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: '时间范围筛选',
      actions: [
        if (widget.current.isActive)
          TextButton(
            onPressed: () {
              FocusManager.instance.primaryFocus?.unfocus();
              Navigator.of(context).pop(const DateRangeFilter());
            },
            child: const Text('清除'),
          ),
        TextButton(
          onPressed: () {
            FocusManager.instance.primaryFocus?.unfocus();
            Navigator.of(context).pop();
          },
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: _apply,
          child: const Text('应用'),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _DateWheelSection(
            sectionKey: 'from',
            label: '开始日期',
            value: _from,
            onChanged: _updateFrom,
            onRegisterCommit: _registerCommit,
            onUnregisterCommit: _unregisterCommit,
          ),
          const SizedBox(height: 12),
          _DateWheelSection(
            sectionKey: 'to',
            label: '结束日期',
            value: _to,
            onChanged: _updateTo,
            onRegisterCommit: _registerCommit,
            onUnregisterCommit: _unregisterCommit,
          ),
        ],
      ),
    );
  }
}

class _DateWheelSection extends StatelessWidget {
  const _DateWheelSection({
    required this.sectionKey,
    required this.label,
    required this.value,
    required this.onChanged,
    required this.onRegisterCommit,
    required this.onUnregisterCommit,
  });

  final String sectionKey;
  final String label;
  final DateTime value;
  final ValueChanged<DateTime> onChanged;
  final void Function(VoidCallback) onRegisterCommit;
  final void Function(VoidCallback) onUnregisterCommit;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final maxDays = ShotCatalog.daysInMonth(value.year, value.month);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: AppTextStyle.caption1
              .of(context, emphasized: true)
              .copyWith(color: colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              flex: 4,
              child: _DateWheelField(
                key: ValueKey('${sectionKey}_year'),
                value: value.year,
                min: _minYear,
                max: _maxYear,
                suffix: '年',
                maxDigits: 4,
                onChanged: (y) => onChanged(
                  _withDateComponent(value, year: y),
                ),
                onRegisterCommit: onRegisterCommit,
                onUnregisterCommit: onUnregisterCommit,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              flex: 3,
              child: _DateWheelField(
                key: ValueKey('${sectionKey}_month'),
                value: value.month,
                min: 1,
                max: 12,
                suffix: '月',
                maxDigits: 2,
                onChanged: (m) => onChanged(
                  _withDateComponent(value, month: m),
                ),
                onRegisterCommit: onRegisterCommit,
                onUnregisterCommit: onUnregisterCommit,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              flex: 3,
              child: _DateWheelField(
                key: ValueKey('${sectionKey}_day'),
                value: value.day,
                min: 1,
                max: maxDays,
                suffix: '日',
                maxDigits: 2,
                onChanged: (d) => onChanged(
                  _withDateComponent(value, day: d),
                ),
                onRegisterCommit: onRegisterCommit,
                onUnregisterCommit: onUnregisterCommit,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _DateWheelField extends StatefulWidget {
  const _DateWheelField({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    required this.suffix,
    required this.maxDigits,
    required this.onChanged,
    required this.onRegisterCommit,
    required this.onUnregisterCommit,
  });

  final int value;
  final int min;
  final int max;
  final String suffix;
  final int maxDigits;
  final ValueChanged<int> onChanged;
  final void Function(VoidCallback) onRegisterCommit;
  final void Function(VoidCallback) onUnregisterCommit;

  @override
  State<_DateWheelField> createState() => _DateWheelFieldState();
}

class _DateWheelFieldState extends State<_DateWheelField> {
  late FixedExtentScrollController _wheelController;
  late TextEditingController _textController;
  late FocusNode _focusNode;

  bool _editing = false;
  bool _scrolling = false;
  bool _syncingWheel = false;
  int _lastFeedbackValue = -1;
  int _lastEmittedValue = -1;

  int get _itemCount => widget.max - widget.min + 1;

  int _indexFor(int value) => (value - widget.min).clamp(0, _itemCount - 1);

  @override
  void initState() {
    super.initState();
    _lastFeedbackValue = widget.value;
    _lastEmittedValue = widget.value;
    _wheelController = FixedExtentScrollController(
      initialItem: _indexFor(widget.value),
    );
    _textController = TextEditingController(text: '${widget.value}');
    _focusNode = FocusNode()..addListener(_handleFocusChange);
  }

  void _syncWheelToValue() {
    if (!_wheelController.hasClients) return;
    final desiredIndex = _indexFor(widget.value);
    if (_wheelController.selectedItem != desiredIndex) {
      _syncingWheel = true;
      _wheelController.jumpToItem(desiredIndex);
      _syncingWheel = false;
    }
    _lastFeedbackValue = widget.value;
    _lastEmittedValue = widget.value;
  }

  @override
  void didUpdateWidget(_DateWheelField oldWidget) {
    super.didUpdateWidget(oldWidget);
    final rangeChanged = oldWidget.max != widget.max;
    final externalValueChange =
        oldWidget.value != widget.value && widget.value != _lastEmittedValue;
    if ((rangeChanged || externalValueChange) && !_scrolling) {
      _syncWheelToValue();
    }
  }

  @override
  void dispose() {
    if (_editing) {
      widget.onUnregisterCommit(_commitEditing);
    }
    _focusNode.removeListener(_handleFocusChange);
    _focusNode.dispose();
    _textController.dispose();
    _wheelController.dispose();
    super.dispose();
  }

  void _handleFocusChange() {
    if (!_focusNode.hasFocus && _editing) {
      _commitEditing();
    }
  }

  void _enterEditing() {
    if (_editing) return;
    _textController.value = TextEditingValue(
      text: '${widget.value}',
      selection: TextSelection(
        baseOffset: 0,
        extentOffset: '${widget.value}'.length,
      ),
    );
    setState(() => _editing = true);
    widget.onRegisterCommit(_commitEditing);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _editing) {
        _focusNode.requestFocus();
      }
    });
  }

  void _commitEditing() {
    if (!_editing) return;
    final parsed = int.tryParse(_textController.text.trim());
    final resolved = parsed == null
        ? widget.value
        : parsed.clamp(widget.min, widget.max);
    widget.onUnregisterCommit(_commitEditing);
    setState(() => _editing = false);
    if (_wheelController.hasClients) {
      final idx = _indexFor(resolved);
      if (_wheelController.selectedItem != idx) {
        _syncingWheel = true;
        _wheelController.jumpToItem(idx);
        _syncingWheel = false;
      }
    }
    _lastFeedbackValue = resolved;
    _lastEmittedValue = resolved;
    if (resolved != widget.value) {
      widget.onChanged(resolved);
    }
  }

  void _onWheelItemChanged(int index) {
    if (_syncingWheel) return;
    final next = (widget.min + index).clamp(widget.min, widget.max);
    if (next == _lastFeedbackValue) return;
    _lastFeedbackValue = next;
    _lastEmittedValue = next;
    HapticFeedback.selectionClick();
    if (next != widget.value) {
      widget.onChanged(next);
    }
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification is ScrollStartNotification) {
      _scrolling = true;
    } else if (notification is ScrollEndNotification) {
      _scrolling = false;
      if (_wheelController.hasClients) {
        final desiredIndex = _indexFor(widget.value);
        if (_wheelController.selectedItem != desiredIndex) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_scrolling) {
              _syncWheelToValue();
            }
          });
        }
      }
    }
    return false;
  }

  void _handleTapUp(TapUpDetails details) {
    if (_editing) return;
    const height = AlbumVisualTokens.dateWheelHeight;
    const extent = AlbumVisualTokens.dateWheelItemExtent;
    final dy = details.localPosition.dy;
    final distFromCenter = (dy - height / 2).abs();
    if (distFromCenter <= extent * 0.65) {
      _enterEditing();
      return;
    }
    if (!_wheelController.hasClients) return;
    final step = dy < height / 2 ? -1 : 1;
    final target = (_wheelController.selectedItem + step).clamp(
      0,
      _itemCount - 1,
    );
    _wheelController.animateToItem(
      target,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final isDark = colorScheme.brightness == Brightness.dark;
    final baseStyle = AppTextStyle.footnote
        .of(context, emphasized: true)
        .copyWith(
          color: colorScheme.onSurface,
          fontFeatures: const [FontFeature.tabularFigures()],
        );
    final edgeFadeColor = Color.from(
      alpha: _editing ? 0.16 : 0.28,
      red: 1,
      green: 1,
      blue: 1,
    );

    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    final digitSample = '8' * widget.maxDigits;
    final digitPainter = TextPainter(
      text: TextSpan(text: digitSample, style: baseStyle),
      textDirection: textDirection,
      textScaler: textScaler,
      maxLines: 1,
    )..layout();
    final measuredDigitWidth = digitPainter.width + 4.0;
    digitPainter.dispose();
    final suffixPainter = TextPainter(
      text: TextSpan(text: widget.suffix, style: baseStyle),
      textDirection: textDirection,
      textScaler: textScaler,
      maxLines: 1,
    )..layout();
    final measuredSuffixWidth = suffixPainter.width;
    suffixPainter.dispose();

    return DecoratedBox(
      decoration: ShapeDecoration(
        color: LiquidGlassScope.of(context)
            ? glassFillOf(colorScheme)
            : context.raisedSurfaceLevel.colorOf(colorScheme),
        shape: AppShape.md,
      ),
      child: ClipRSuperellipse(
        borderRadius: AppRadius.md,
        child: SizedBox(
          height: AlbumVisualTokens.dateWheelHeight,
          child: Stack(
            alignment: Alignment.center,
            children: [
              NotificationListener<ScrollNotification>(
                onNotification: _handleScrollNotification,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: _handleTapUp,
                  child: ShaderMask(
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (bounds) => LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        const Color(0x00FFFFFF),
                        const Color(0x00FFFFFF),
                        edgeFadeColor,
                        const Color(0xEBFFFFFF),
                        const Color(0xFFFFFFFF),
                        const Color(0xFFFFFFFF),
                        const Color(0xEBFFFFFF),
                        edgeFadeColor,
                        const Color(0x00FFFFFF),
                        const Color(0x00FFFFFF),
                      ],
                      stops: const [
                        0.0,
                        0.06,
                        0.22,
                        0.36,
                        0.44,
                        0.56,
                        0.64,
                        0.78,
                        0.94,
                        1.0,
                      ],
                    ).createShader(bounds),
                    child: ListWheelScrollView.useDelegate(
                      controller: _wheelController,
                      itemExtent: AlbumVisualTokens.dateWheelItemExtent,
                      perspective: 0.0018,
                      diameterRatio: 1.65,
                      squeeze: 1.05,
                      overAndUnderCenterOpacity: 1.0,
                      physics: _editing
                          ? const NeverScrollableScrollPhysics()
                          : const FixedExtentScrollPhysics(),
                      onSelectedItemChanged: _onWheelItemChanged,
                      childDelegate: ListWheelChildBuilderDelegate(
                        childCount: _itemCount,
                        builder: (_, index) {
                          final itemVal = widget.min + index;
                          final hideCenter =
                              _editing && itemVal == widget.value;
                          return Center(
                            child: Opacity(
                              opacity: hideCenter ? 0.0 : 1.0,
                              child: Text(
                                '$itemVal${widget.suffix}',
                                maxLines: 1,
                                softWrap: false,
                                style: baseStyle,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
              if (_editing)
                Container(
                  height: AlbumVisualTokens.dateWheelItemExtent,
                  margin: const EdgeInsets.symmetric(
                    horizontal: AlbumVisualTokens.dateWheelInputInset,
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  decoration: ShapeDecoration(
                    shape: RoundedSuperellipseBorder(
                      borderRadius: BorderRadius.circular(
                        AlbumVisualTokens.dateWheelInputRadius,
                      ),
                      side: BorderSide(
                        color: isDark
                            ? const Color(0xD9FFFFFF)
                            : const Color(0xF2FFFFFF),
                        width: 1.6,
                      ),
                    ),
                    shadows: [
                      BoxShadow(
                        color: isDark
                            ? const Color(0x38000000)
                            : const Color(0x24000000),
                        blurRadius: 6,
                        spreadRadius: 0.5,
                        offset: const Offset(0, 1),
                        blurStyle: BlurStyle.outer,
                      ),
                    ],
                  ),
                  alignment: Alignment.center,
                  child: LayoutBuilder(
                    builder: (_, constraints) {
                      final availForDigits = math.max(
                        12.0,
                        constraints.maxWidth - measuredSuffixWidth - 1.0,
                      );
                      final slotWidth = math.min(
                        measuredDigitWidth,
                        availForDigits,
                      );
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox(
                            width: slotWidth,
                            child: EditableText(
                              controller: _textController,
                              focusNode: _focusNode,
                              style: baseStyle,
                              cursorColor: colorScheme.primary,
                              backgroundCursorColor:
                                  colorScheme.surfaceContainer,
                              selectionColor: isDark
                                  ? const Color(0x47FFFFFF)
                                  : const Color(0x22000000),
                              textAlign: TextAlign.end,
                              keyboardType: TextInputType.number,
                              textInputAction: TextInputAction.done,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                                LengthLimitingTextInputFormatter(
                                  widget.maxDigits,
                                ),
                              ],
                              onSubmitted: (_) => _commitEditing(),
                            ),
                          ),
                          Text(
                            widget.suffix,
                            maxLines: 1,
                            softWrap: false,
                            style: baseStyle,
                          ),
                        ],
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
