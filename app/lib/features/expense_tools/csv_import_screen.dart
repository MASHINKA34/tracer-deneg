import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared/shared.dart';

import '../../ui/components/button.dart';
import '../../ui/components/checkbox.dart';
import '../../ui/components/chip.dart';
import '../../ui/components/dialog.dart';
import '../../ui/icons/app_icon.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import 'csv_import.dart';
import 'expense_batches.dart';
import 'expense_tools_ui.dart';

final _log = Logger('expense-tools');
const _picker = MethodChannel('ru.milionchik.app/csv');

class CsvImportScreen extends ConsumerStatefulWidget {
  const CsvImportScreen({super.key, required this.budgetId});
  final String budgetId;

  @override
  ConsumerState<CsvImportScreen> createState() => _CsvImportScreenState();
}

enum _Filter { all, repeat, missing, invalid }

class _CsvImportScreenState extends ConsumerState<CsvImportScreen> {
  late final ExpenseBatches _batches;
  ImportInfo? _last;
  CsvPreview? _preview;
  Uint8List? _bytes;
  final _mapping = <String, String>{};
  final _excluded = <int>{};
  final _included = <int, ExpenseMatch>{};
  _Filter _filter = _Filter.all;
  String? _result;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _batches = ref.read(expenseBatchesProvider);
    _run('history', () async {
      _last = await _batches.lastImport(widget.budgetId);
    });
  }

  Future<void> _run(String action, Future<void> Function() body) async {
    if (_busy) return;
    final sw = Stopwatch()..start();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await body();
      _log.info('csv $action completed elapsedMs=${sw.elapsedMilliseconds}');
    } catch (e, st) {
      if (action == 'pick') _reset();
      // Не пишем в журнал URI, строки из CSV и исходный текст исключений.
      _log.warning(
        'csv $action failed reason=${e.runtimeType} elapsedMs=${sw.elapsedMilliseconds}',
        null,
        st,
      );
      _error = switch (e) {
        CsvFileError() => e.message,
        BatchError() => e.message,
        PlatformException(code: 'too_large') => CsvFileError.size.message,
        PlatformException() || MissingPluginException() =>
          'Не удалось прочитать файл. Выбери доступный CSV на телефоне.',
        _ => 'Операцию не удалось завершить. Попробуй ещё раз.',
      };
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _reset() {
    _preview = null;
    _bytes = null;
    _mapping.clear();
    _included.clear();
    _excluded.clear();
    _filter = _Filter.all;
    _result = null;
  }

  Future<void> _pick() => _run('pick', () async {
    final bytes = await _picker.invokeMethod<Uint8List>('pick');
    if (!mounted || bytes == null) {
      _log.fine('csv picker cancelled');
      return;
    }
    _reset();
    _preview = await _batches.preview(widget.budgetId, bytes);
    _bytes = bytes;
  });

  Future<void> _refresh() => _run('refresh', () async {
    final bytes = _bytes;
    if (bytes == null) return;
    _preview = await _batches.preview(widget.budgetId, bytes);
    _included.clear();
    _filter = _Filter.all;
  });

  bool _selected(CsvChoice choice) {
    final row = choice.line.number;
    return choice.match != null &&
        !_excluded.contains(row) &&
        (choice.duplicate == null || _included[row] == choice.match);
  }

  void _toggle(CsvChoice choice, bool value) {
    final row = choice.line.number;
    setState(() {
      if (value) {
        _excluded.remove(row);
        if (choice.duplicate != null) _included[row] = choice.match!;
      } else {
        _excluded.add(row);
        _included.remove(row);
      }
    });
    _log.fine('csv row selected=$value duplicate=${choice.duplicate?.name}');
  }

  Future<void> _map(CsvLine line, List<Category> categories) async {
    final category = await pickToolCategory(
      context,
      widget.budgetId,
      categories,
    );
    if (!mounted || category == null) return;
    setState(() => _mapping[normalizeSearchText(line.category)] = category.id);
    _log.fine('csv source category assigned');
  }

  Future<void> _save(
    CsvPreview preview,
    List<CsvChoice> selected,
    Money total,
  ) => _run('save', () async {
    final result = await _batches.saveImport(preview, selected);
    _reset();
    _last = result;
    _result =
        'Добавлено трат - ${result.count} на ${total.format()}. '
        'Пропущено - ${preview.lines.length - result.count}.';
  });

  Future<void> _undo(ImportInfo last) async {
    if (_busy) return;
    final agreed = await showAppDialog<bool>(
      context,
      builder: (context) => AppDialog(
        title: 'Отменить последний импорт?',
        icon: AppIcons.trash,
        message:
            'Трат в последнем импорте - ${last.count}. Удалятся только неизменённые покупки без счёта и возвратов.',
        primary: AppDialogAction(
          'Отменить импорт',
          () => Navigator.pop(context, true),
          destructive: true,
        ),
        secondary: AppDialogAction(
          'Оставить траты',
          () => Navigator.pop(context, false),
        ),
      ),
    );
    if (!mounted || agreed != true) return;
    await _run('undo', () async {
      final result = await _batches.undoImport(widget.budgetId, last);
      _last = null;
      _result =
          'Импорт отменён. Удалено - ${result.removed}. '
          'Пропущено после изменений - ${result.skipped}.';
    });
  }

  @override
  Widget build(BuildContext context) => ExpenseToolsPage(
    title: 'Импорт из CSV',
    budgetId: widget.budgetId,
    busy: _busy,
    builder: (name, categories) {
      final preview = _preview;
      return preview == null
          ? _start(name)
          : _review(name, preview, categories);
    },
  );

  Widget _start(String name) {
    final colors = context.colors;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      children: [
        if (_result case final String result) ...[
          ToolCard(
            highlight: true,
            children: [
              Text(
                result,
                style: AppText.labelL.copyWith(color: context.mood.onSoft),
              ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        ToolCard(
          children: [
            Text(
              'Загрузить историю трат',
              style: AppText.titleS.copyWith(color: colors.textPrimary),
            ),
            ToolNote(
              'Выбери CSV из экспорта Милиончика. Траты попадут в бюджет «$name» от твоего имени. Перед добавлением можно проверить каждую строку.',
            ),
            const ToolNote('UTF-8 · до 2 МБ · до 5 000 трат'),
            AppButton(
              label: 'Выбрать CSV',
              icon: AppIcons.download,
              onPressed: _busy ? null : _pick,
            ),
          ],
        ),
        if (_error case final String error) ...[
          const SizedBox(height: 12),
          ToolNote(error, error: true),
        ],
        if (_last case final ImportInfo info) ...[
          const SizedBox(height: 16),
          ToolCard(
            children: [
              Text(
                'Последний импорт · ${info.count}',
                style: AppText.titleS.copyWith(color: colors.textPrimary),
              ),
              const ToolNote(
                'На этом телефоне можно отменить последний импорт в бюджет. Изменённые траты сохранятся.',
              ),
              AppButton(
                label: 'Отменить импорт',
                type: AppButtonType.outline,
                onPressed: () => _undo(info),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _review(String name, CsvPreview preview, List<Category> categories) {
    final choices = preview.resolve(categories, _mapping);
    final byId = {for (final c in categories) c.id: c};
    final selected = choices.where(_selected).toList();
    final total = Money.sum(selected.map((c) => c.match!.amount));
    bool matches(CsvChoice choice, _Filter filter) => switch (filter) {
      _Filter.all => true,
      _Filter.repeat => choice.duplicate != null,
      _Filter.invalid => choice.problem != null,
      _Filter.missing => choice.problem == null && choice.match == null,
    };
    final counts = {
      for (final f in _Filter.values)
        f: choices.where((c) => matches(c, f)).length,
    };
    final filter = counts[_filter] == 0 ? _Filter.all : _filter;
    final visible = choices.where((c) => matches(c, filter)).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
            itemCount: visible.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                return _summary(name, counts, filter);
              }
              final row = visible[index - 1];
              return Padding(
                padding: const EdgeInsets.only(top: 10),
                child: _row(row, byId[row.match?.categoryId], categories),
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_error case final String error) ...[
                ToolNote(error, error: true),
                AppButton(
                  label: 'Обновить предпросмотр',
                  size: AppButtonSize.m,
                  type: AppButtonType.soft,
                  onPressed: _refresh,
                ),
              ] else ...[
                Text(
                  'Выбрано ${selected.length} из ${choices.length} · ${total.format()}',
                  textAlign: TextAlign.center,
                  style: AppText.labelM.tabular.copyWith(
                    color: context.colors.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                AppButton(
                  label: _busy ? 'Добавляем…' : 'Добавить выбранные',
                  onPressed: selected.isEmpty || _busy
                      ? null
                      : () => _save(preview, selected, total),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _summary(String name, Map<_Filter, int> counts, _Filter filter) {
    return ToolCard(
      children: [
        Text(
          'Предпросмотр',
          style: AppText.titleS.copyWith(color: context.colors.textPrimary),
        ),
        ToolNote(
          'Все выбранные траты попадут в бюджет «$name» от твоего имени.',
        ),
        if (counts[_Filter.repeat]! > 0)
          const ToolNote(
            'Похожие траты пропускаются. Если это отдельные покупки, отметь их вручную.',
          ),
        if (counts[_Filter.missing]! > 0)
          const ToolNote(
            'Выбери замену неизвестным категориям. Строки без категории не попадут в бюджет.',
          ),
        if (_last != null)
          const ToolNote(
            'После добавления можно будет отменить только новый импорт.',
          ),
        Wrap(
          spacing: 8,
          children: [
            for (final (f, label) in [
              (_Filter.all, 'Все'),
              (_Filter.repeat, 'Повторы'),
              (_Filter.missing, 'Без категории'),
              (_Filter.invalid, 'Ошибки'),
            ])
              if (counts[f]! > 0)
                AppChip(
                  label: '$label · ${counts[f]}',
                  selected: filter == f,
                  onTap: () => setState(() => _filter = f),
                ),
          ],
        ),
        AppButton(
          label: 'Выбрать другой CSV',
          type: AppButtonType.soft,
          size: AppButtonSize.m,
          onPressed: _pick,
        ),
      ],
    );
  }

  Widget _row(CsvChoice choice, Category? target, List<Category> categories) {
    final line = choice.line;
    final number = 'Строка ${line.number}';
    final selected = _selected(choice);
    final mapped = _mapping.containsKey(normalizeSearchText(line.category));
    final metadata = [
      line.budget,
      line.author,
    ].where((s) => s.isNotEmpty).join(' · ');
    final colors = context.colors;
    return ToolCard(
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ToolNote(
                    line.date == null
                        ? number
                        : '$number · ${csvDate(line.date!)}',
                  ),
                  if (line.amount case final Money amount)
                    Text(
                      amount.format(),
                      style: AppText.titleS.copyWith(color: colors.textPrimary),
                    ),
                ],
              ),
            ),
            if (choice.match != null)
              AppCheckbox(
                value: selected,
                semanticLabel: number,
                onChanged: (v) => _toggle(choice, v),
              ),
          ],
        ),
        if (choice.problem case final String problem)
          ToolNote(problem, error: true)
        else ...[
          Text(
            [
              line.category,
              if (line.comment.isNotEmpty) line.comment,
            ].join(' · '),
            style: AppText.labelM.copyWith(color: colors.textPrimary),
          ),
          if (metadata.isNotEmpty) ToolNote('В файле · $metadata'),
          if (choice.duplicate case final CsvDuplicate duplicate)
            ToolNote(
              duplicate == CsvDuplicate.file
                  ? 'Возможный повтор в файле'
                  : 'Похожая трата уже есть в бюджете',
            ),
          if (target == null || mapped) ...[
            ToolNote('Для всех строк «${line.category}»'),
            ToolCategory(category: target, onTap: () => _map(line, categories)),
          ],
        ],
      ],
    );
  }
}
