import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared/shared.dart';

import '../../data/db/redact_db_error.dart';
import '../../data/providers.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/components/button.dart';
import '../../ui/components/fitting_text.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/theme/app_theme.dart';
import 'planning_widgets.dart';
import 'tariff_demo.dart';

class TariffDemoScreen extends ConsumerStatefulWidget {
  const TariffDemoScreen({super.key, required this.budgetId});
  final String budgetId;

  @override
  ConsumerState<TariffDemoScreen> createState() => _TariffDemoScreenState();
}

class _TariffDemoScreenState extends ConsumerState<TariffDemoScreen> {
  bool _saving = false;
  bool _failed = false;

  Future<void> _act(TariffDemo demo, DemoAction action) async {
    if (_saving || !demo.allows(action)) return;
    final sw = Stopwatch()..start();
    setState(() {
      _saving = true;
      _failed = false;
    });
    try {
      final key = tariffDemoKey(widget.budgetId);
      final prefs = ref.read(prefsRepositoryProvider);
      if (action == DemoAction.reset) {
        await prefs.remove(key);
      } else {
        await prefs.setString(key, demo.apply(action).encode());
      }
      planningLog.fine(
        'source=qaDemo action=${action.name} result=simulated '
        'in ${sw.elapsedMilliseconds}ms',
      );
    } catch (e, st) {
      final safe = redactDbError(e);
      planningLog.severe(
        'source=qaDemo action=${action.name} result=failed '
        'in ${sw.elapsedMilliseconds}ms ${describeError(safe)}',
        safe,
        st,
      );
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = tariffDemoProvider(widget.budgetId);
    final state = ref.watch(provider);
    return Scaffold(
      backgroundColor: context.colors.bgApp,
      appBar: AppBar(
        title: FittingText(
          'Тренажёр тарифов',
          style: AppText.titleM.copyWith(color: context.colors.textPrimary),
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: PlanningNote(
                'Имитация на тестовых данных. Без списаний, запросов к магазину и изменений в приложении.',
              ),
            ),
            if (_failed)
              PlanningNote(
                AppLocalizations.of(context).paydaySaveFailed,
                error: true,
              ),
            Expanded(
              child: state.when(
                data: _content,
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (_, _) =>
                    LoadProblem(retry: () => ref.invalidate(provider)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _content(TariffDemo demo) {
    Widget action(DemoAction kind, String label, {bool primary = false}) =>
        AppButton(
          key: ValueKey('qa-${kind.name}'),
          label: label,
          type: primary ? AppButtonType.soft : AppButtonType.text,
          onPressed: !_saving && demo.allows(kind)
              ? () => _act(demo, kind)
              : null,
        );
    final familyStatus = switch (demo.family) {
      FamilyAccess.none => 'План не подключён',
      FamilyAccess.active => 'Доступ открыт · Продление включено',
      FamilyAccess.stopped => 'Продление отключено · Доступ до конца месяца',
      FamilyAccess.expired => 'Срок действия истёк',
      FamilyAccess.refunded => 'Возврат выполнен · Доступ закрыт',
    };
    final reportStatus = switch (demo.reports[demo.user]) {
      ReportAccess.none => 'Покупки нет',
      ReportAccess.bought => 'Доступ открыт бессрочно',
      ReportAccess.refunded => 'Возврат выполнен · Доступ закрыт',
    };
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        PlanningCard(
          title: 'Тестовый профиль · ${demo.userName}',
          children: [
            PlanningNote(
              'Месяц ${demo.month} · ${demo.offline ? 'Офлайн' : 'Онлайн'}',
            ),
            action(
              DemoAction.switchUser,
              'Войти как ${TariffDemo.names[1 - demo.user]}',
            ),
            action(
              DemoAction.network,
              demo.offline ? 'Вернуть связь' : 'Имитировать офлайн',
            ),
            if (demo.offline)
              const PlanningNote(
                'Без связи остаётся ранее подтверждённый доступ. Для покупки, продления, возврата или восстановления нужна связь.',
              ),
            if (demo.ready)
              action(DemoAction.changePhone, 'Другой телефон', primary: true)
            else ...[
              const PlanningNote(
                'На новом тестовом телефоне нет данных о покупках. Восстановление имитируется для выбранного профиля.',
              ),
              action(DemoAction.restore, 'Восстановить покупки', primary: true),
            ],
          ],
        ),
        const SizedBox(height: 12),
        PlanningCard(
          title: 'Семейный план · 149 ₽ в месяц',
          children: [
            const PlanningNote(
              'Один платёж за весь бюджет. Оба участника получают доступ. План продлевается каждый месяц до отмены плательщиком.',
            ),
            if (demo.ready) ...[
              PlanningRow(
                label: familyStatus,
                note: demo.familyPaid ? 'Плательщик · ${demo.ownerName}' : null,
              ),
              if (!demo.familyAvailable)
                action(DemoAction.subscribe, 'Тестовая подписка', primary: true)
              else ...[
                if (demo.owner == demo.user &&
                    demo.family == FamilyAccess.active)
                  action(DemoAction.stopRenewal, 'Отменить продление'),
                action(DemoAction.nextMonth, 'Следующий месяц', primary: true),
                if (demo.owner == demo.user)
                  action(DemoAction.refundFamily, 'Вернуть платёж за месяц'),
              ],
            ],
          ],
        ),
        const SizedBox(height: 12),
        PlanningCard(
          title: 'Отчёты · 399 ₽ один раз',
          children: [
            const PlanningNote(
              'Бессрочный доступ только для выбранного профиля. Повторных платежей нет.',
            ),
            if (demo.ready) ...[
              PlanningRow(label: reportStatus),
              if (demo.reportsAvailable)
                action(DemoAction.refundReports, 'Вернуть платёж за отчёты')
              else
                action(
                  DemoAction.buyReports,
                  'Тестовая покупка отчётов',
                  primary: true,
                ),
            ],
          ],
        ),
        const SizedBox(height: 12),
        const PlanningNote(
          'Состояние тренажёра хранится на этом устройстве. Все обычные функции остаются бесплатными.',
        ),
        action(DemoAction.reset, 'Сбросить тренажёр'),
      ],
    );
  }
}
