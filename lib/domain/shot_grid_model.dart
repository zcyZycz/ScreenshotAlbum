import 'shot.dart';
import 'shot_catalog.dart';

sealed class GridRow {
  const GridRow();
}

final class DayHeaderRow extends GridRow {
  const DayHeaderRow({
    required this.day,
    required this.label,
    required this.count,
    required this.isFirst,
  });

  final String day;
  final String label;
  final int count;
  final bool isFirst;
}

final class ShotGridRow extends GridRow {
  const ShotGridRow({
    required this.shots,
    required this.startIndex,
    required this.day,
  });

  final List<Shot> shots;
  final int startIndex;
  final String day;
}

final class GridFooterRow extends GridRow {
  const GridFooterRow({required this.totalCount});

  final int totalCount;
}

final class GridLayoutData {
  const GridLayoutData({
    required this.rows,
    required this.days,
    required this.totalCount,
  });

  static const empty = GridLayoutData(
    rows: [],
    days: [],
    totalCount: 0,
  );

  final List<GridRow> rows;
  final List<String> days;
  final int totalCount;

  bool get isEmpty => totalCount == 0;
}

GridLayoutData buildGridRows(List<Shot> shots, {int columns = 3}) {
  if (shots.isEmpty) return GridLayoutData.empty;

  final rows = <GridRow>[];
  final days = <String>[];
  var dayStartIdx = 0;
  var firstHeader = true;

  while (dayStartIdx < shots.length) {
    final day = shots[dayStartIdx].day;
    var dayEndIdx = dayStartIdx + 1;
    while (dayEndIdx < shots.length && shots[dayEndIdx].day == day) {
      dayEndIdx++;
    }
    final dayCount = dayEndIdx - dayStartIdx;
    days.add(day);
    rows.add(
      DayHeaderRow(
        day: day,
        label: ShotCatalog.formatDayLabel(day),
        count: dayCount,
        isFirst: firstHeader,
      ),
    );
    firstHeader = false;

    for (var i = dayStartIdx; i < dayEndIdx; i += columns) {
      final end = (i + columns) < dayEndIdx ? (i + columns) : dayEndIdx;
      rows.add(
        ShotGridRow(
          shots: shots.sublist(i, end),
          startIndex: i,
          day: day,
        ),
      );
    }

    dayStartIdx = dayEndIdx;
  }

  rows.add(GridFooterRow(totalCount: shots.length));
  return GridLayoutData(
    rows: List<GridRow>.unmodifiable(rows),
    days: List<String>.unmodifiable(days),
    totalCount: shots.length,
  );
}
