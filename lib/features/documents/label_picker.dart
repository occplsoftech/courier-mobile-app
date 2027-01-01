import 'dart:math' as math;

import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter/services.dart';

/// `[3, 7, 18, 19, 20]` as `3, 7, 18-20`. [numbers] are in order.
String labelRanges(List<int> numbers) {
  final parts = <String>[];
  for (var i = 0; i < numbers.length; i++) {
    final first = numbers[i];
    while (i + 1 < numbers.length && numbers[i + 1] == numbers[i] + 1) {
      i++;
    }
    parts.add(first == numbers[i] ? '$first' : '$first-${numbers[i]}');
  }
  return parts.join(', ');
}

/// Lets the user tap the labels to print, e.g. the ones a printer missed, or fill a From-To range.
/// Returns them in order, or null when closed without choosing.
Future<List<int>?> showLabelPicker(BuildContext context, {required int packages, List<int>? chosen}) =>
    showModalBottomSheet<List<int>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (_) => _LabelPicker(packages: packages, chosen: chosen ?? const []),
    );

class _LabelPicker extends StatefulWidget {
  const _LabelPicker({required this.packages, required this.chosen});
  final int packages;
  final List<int> chosen;

  @override
  State<_LabelPicker> createState() => _LabelPickerState();
}

class _LabelPickerState extends State<_LabelPicker> {
  late final _picked = {...widget.chosen};
  final _from = TextEditingController();
  final _to = TextEditingController();

  @override
  void dispose() {
    _from.dispose();
    _to.dispose();
    super.dispose();
  }

  void _addRange() {
    final a = int.tryParse(_from.text);
    final b = int.tryParse(_to.text) ?? a;
    if (a == null || b == null) return;
    final first = math.max(1, math.min(a, b));
    final last = math.min(widget.packages, math.max(a, b));
    setState(() => _picked.addAll([for (var n = first; n <= last; n++) n]));
    _from.clear();
    _to.clear();
    FocusScope.of(context).unfocus();
  }

  Widget _number(TextEditingController c, String label) => Expanded(
    child: TextField(
      controller: c,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(5)],
      decoration: InputDecoration(labelText: label, isDense: true),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final n = _picked.length;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Choose labels to print', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          const Text('Tap the numbers, or fill From and To.'),
          const SizedBox(height: 12),
          Row(
            children: [
              _number(_from, 'From'),
              const SizedBox(width: 8),
              _number(_to, 'To'),
              const SizedBox(width: 8),
              OutlinedButton(
                // The app's buttons are full width; this one shares its row.
                style: OutlinedButton.styleFrom(minimumSize: const Size(72, 48)),
                onPressed: _addRange,
                child: const Text('Add'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Flexible(
            child: GridView.builder(
              shrinkWrap: true,
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 64,
                mainAxisExtent: 48,
                mainAxisSpacing: 6,
                crossAxisSpacing: 6,
              ),
              itemCount: widget.packages,
              itemBuilder: (context, i) {
                final no = i + 1;
                final on = _picked.contains(no);
                final colors = Theme.of(context).colorScheme;
                return Semantics(
                  selected: on,
                  button: true,
                  child: Material(
                    color: on ? colors.primary : colors.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => setState(() => on ? _picked.remove(no) : _picked.add(no)),
                      child: Center(
                        child: Text(
                          '$no',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: on ? colors.onPrimary : colors.onSurface,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: n == 0 ? null : () => Navigator.of(context).pop(_picked.toList()..sort()),
            child: Text(
              n == 0
                  ? 'Show labels'
                  : n == 1
                  ? 'Show 1 label'
                  : 'Show $n labels',
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              TextButton(
                onPressed: () => Navigator.of(context).pop([for (var i = 1; i <= widget.packages; i++) i]),
                child: Text('All ${widget.packages}'),
              ),
              TextButton(onPressed: n == 0 ? null : () => setState(_picked.clear), child: const Text('Clear')),
            ],
          ),
        ],
      ),
    );
  }
}
