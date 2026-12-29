import 'package:branch_ops/core/i18n/material.dart';

/// A text field that lists matching options under it while typing.
class SuggestField<T extends Object> extends StatelessWidget {
  const SuggestField({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.matches,
    required this.textOf,
    required this.tile,
    required this.field,
    this.onSelected,
  });

  final TextEditingController controller;
  final FocusNode focusNode;

  /// Options for the typed text (empty text: everything on offer).
  final Iterable<T> Function(String typed) matches;

  /// What the field shows once an option is picked.
  final String Function(T option) textOf;
  final Widget Function(T option) tile;

  /// The field itself; must use [controller] and [focusNode].
  final WidgetBuilder field;
  final ValueChanged<T>? onSelected;

  @override
  Widget build(BuildContext context) => Autocomplete<T>(
    textEditingController: controller,
    focusNode: focusNode,
    displayStringForOption: textOf,
    optionsBuilder: (value) => matches(value.text),
    optionsViewOpenDirection: OptionsViewOpenDirection.mostSpace,
    onSelected: (option) {
      focusNode.unfocus();
      onSelected?.call(option);
    },
    optionsViewBuilder: (context, onSelected, options) => Align(
      alignment: Alignment.topLeft,
      child: Material(
        elevation: 4,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 280),
          child: ListView.builder(
            padding: EdgeInsets.zero,
            shrinkWrap: true,
            itemCount: options.length,
            itemBuilder: (context, i) {
              final option = options.elementAt(i);
              return InkWell(onTap: () => onSelected(option), child: tile(option));
            },
          ),
        ),
      ),
    ),
    fieldViewBuilder: (context, _, _, _) => field(context),
  );
}
