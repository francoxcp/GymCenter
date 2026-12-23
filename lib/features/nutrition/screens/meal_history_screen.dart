import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../services/meal_log.dart';

const _days = ['Lun', 'Mar', 'Mié', 'Jue', 'Vie', 'Sáb', 'Dom'];
const _months = [
  'ene',
  'feb',
  'mar',
  'abr',
  'may',
  'jun',
  'jul',
  'ago',
  'sep',
  'oct',
  'nov',
  'dic',
];

/// "Lun 21 dic"
String dayLabel(DateTime d) =>
    '${_days[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}';

String _n(int v) =>
    v >= 1000 ? '${v ~/ 1000} ${(v % 1000).toString().padLeft(3, '0')}' : '$v';

/// Lo que la persona comió los últimos días. Solo ella lo ve.
class MealHistoryScreen extends StatelessWidget {
  const MealHistoryScreen({super.key, required this.logs});
  final List<MealLog> logs;

  @override
  Widget build(BuildContext context) {
    final days = history(logs);
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: const Text('Lo que comiste')),
      body: days.isEmpty
          ? Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Todavía no hay nada aquí',
                      style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: 24,
                          fontWeight: FontWeight.w900)),
                  const SizedBox(height: 8),
                  Text(
                      'Elige un plato y toca "Lo comí". Cada comida queda '
                      'guardada acá día por día.',
                      style: TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 16,
                          height: 1.4)),
                ],
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
              itemCount: days.length,
              separatorBuilder: (_, __) =>
                  Divider(height: 32, color: AppColors.cardBackground),
              itemBuilder: (_, i) => _Day(days[i]),
            ),
    );
  }
}

class _Day extends StatelessWidget {
  const _Day(this.d);
  final DaySummary d;

  @override
  Widget build(BuildContext context) {
    final all = [...d.eaten, ...d.chosen]
      ..sort((a, b) => a.slot.index.compareTo(b.slot.index));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(
            child: Text(dayLabel(d.day),
                style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w900)),
          ),
          Text('${_n(d.kcal)} kcal',
              style: TextStyle(
                  color: AppColors.primaryText,
                  fontSize: 18,
                  fontWeight: FontWeight.w900)),
        ]),
        const SizedBox(height: 2),
        Text(
            '${d.eaten.length} ${d.eaten.length == 1 ? 'comida marcada' : 'comidas marcadas'}'
            ' · ${d.proteinG} g proteína',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 13)),
        const SizedBox(height: 8),
        for (final l in all)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(
                width: 84,
                child: Text(l.slot.label,
                    style: TextStyle(
                        color: AppColors.textSecondary, fontSize: 14)),
              ),
              Expanded(
                child: Text(
                    l.eaten ? l.optionName : '${l.optionName} (sin marcar)',
                    style: TextStyle(
                        color: l.eaten
                            ? AppColors.textPrimary
                            : AppColors.textSecondary,
                        fontSize: 14,
                        height: 1.3)),
              ),
            ]),
          ),
      ],
    );
  }
}
