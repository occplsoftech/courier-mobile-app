/// Flutter's material library with every text shown in the chosen language (see [tr]).
///
/// Import this instead of `package:flutter/material.dart`: screens keep writing plain English, and the widgets below
/// look it up as they draw. What people type is never changed.
library;

import 'package:flutter/material.dart' as m;
import 'package:flutter/widgets.dart' show BuildContext, Localizations, Widget;

import 'i18n.dart';

export 'package:flutter/material.dart'
    hide Text, InputDecoration, IconButton, Tooltip, NavigationDestination, Tab, SnackBarAction;

/// Rebuilds the widget when the language changes, also when it is const.
void _followLanguage(BuildContext context) => Localizations.maybeLocaleOf(context);

class Text extends m.Text {
  const Text(
    super.data, {
    super.key,
    super.style,
    super.strutStyle,
    super.textAlign,
    super.textDirection,
    super.locale,
    super.softWrap,
    super.overflow,
    super.textScaler,
    super.maxLines,
    super.semanticsLabel,
  }) : meaning = null;

  /// English [data] whose Marathi comes from the dictionary key [meaning]: for an English text that means different
  /// things in different places.
  const Text.meaning(super.data, {required this.meaning, super.key, super.style, super.textAlign}) : super();

  /// The spans' own texts are not looked up: use [tr] in them.
  const Text.rich(super.textSpan, {super.key, super.style, super.textAlign, super.overflow, super.maxLines})
    : meaning = null,
      super.rich();

  /// See [Text.meaning].
  final String? meaning;

  @override
  String? get data => switch (super.data) {
    final d? when meaning != null => trMeaning(d, meaning!),
    final d => trn(d),
  };

  @override
  String? get semanticsLabel => trn(super.semanticsLabel);

  @override
  Widget build(BuildContext context) {
    _followLanguage(context);
    return super.build(context);
  }
}

class InputDecoration extends m.InputDecoration {
  const InputDecoration({
    super.icon,
    super.label,
    super.labelText,
    super.labelStyle,
    super.floatingLabelStyle,
    super.helperText,
    super.helperStyle,
    super.helperMaxLines,
    super.hintText,
    super.hintStyle,
    super.hintMaxLines,
    super.errorText,
    super.errorStyle,
    super.errorMaxLines,
    super.floatingLabelBehavior,
    super.isCollapsed,
    super.isDense,
    super.contentPadding,
    super.prefixIcon,
    super.prefixIconConstraints,
    super.prefix,
    super.prefixText,
    super.prefixStyle,
    super.suffixIcon,
    super.suffix,
    super.suffixText,
    super.suffixStyle,
    super.suffixIconConstraints,
    super.counter,
    super.counterText,
    super.counterStyle,
    super.filled,
    super.fillColor,
    super.focusedBorder,
    super.enabledBorder,
    super.border,
    super.enabled,
    super.alignLabelWithHint,
    super.constraints,
  });

  @override
  String? get labelText => trn(super.labelText);

  @override
  String? get helperText => trn(super.helperText);

  @override
  String? get hintText => trn(super.hintText);

  @override
  String? get errorText => trn(super.errorText);

  @override
  String? get prefixText => trn(super.prefixText);

  @override
  String? get suffixText => trn(super.suffixText);

  @override
  String? get counterText => trn(super.counterText);
}

class IconButton extends m.IconButton {
  const IconButton({
    super.key,
    super.iconSize,
    super.visualDensity,
    super.padding,
    super.alignment,
    super.color,
    super.disabledColor,
    required super.onPressed,
    super.focusNode,
    super.autofocus,
    super.tooltip,
    super.constraints,
    super.style,
    super.isSelected,
    super.selectedIcon,
    required super.icon,
  });

  const IconButton.filledTonal({super.key, required super.onPressed, super.tooltip, required super.icon})
    : super.filledTonal();

  @override
  String? get tooltip => trn(super.tooltip);

  @override
  Widget build(BuildContext context) {
    _followLanguage(context);
    return super.build(context);
  }
}

class Tooltip extends m.Tooltip {
  const Tooltip({super.key, super.message, super.triggerMode, super.child});

  @override
  String? get message => trn(super.message);
}

class NavigationDestination extends m.NavigationDestination {
  const NavigationDestination({
    super.key,
    required super.icon,
    super.selectedIcon,
    required super.label,
    super.tooltip,
    super.enabled,
  });

  @override
  String get label => tr(super.label);

  @override
  String? get tooltip => trn(super.tooltip);

  @override
  Widget build(BuildContext context) {
    _followLanguage(context);
    return super.build(context);
  }
}

class Tab extends m.Tab {
  const Tab({super.key, super.text, super.icon, super.child});

  @override
  String? get text => trn(super.text);

  @override
  Widget build(BuildContext context) {
    _followLanguage(context);
    return super.build(context);
  }
}

class SnackBarAction extends m.SnackBarAction {
  const SnackBarAction({super.key, super.textColor, required super.label, required super.onPressed});

  @override
  String get label => tr(super.label);
}
