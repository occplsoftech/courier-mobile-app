import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'marathi.dart';

/// The languages the app can be read in.
enum AppLanguage {
  english('en', 'English'),
  marathi('mr', 'मराठी');

  const AppLanguage(this.code, this.name);

  final String code;

  /// Written in the language itself, so its readers find it.
  final String name;

  Locale get locale => Locale(code);
}

const _prefsKey = 'app_language';

/// The language kept on this phone. English until one is chosen, also when the store cannot be read.
Future<AppLanguage> savedLanguage() async {
  try {
    final code = (await SharedPreferences.getInstance()).getString(_prefsKey);
    return AppLanguage.values.where((l) => l.code == code).firstOrNull ?? AppLanguage.english;
  } catch (_) {
    return AppLanguage.english;
  }
}

/// Read once before the app starts (see main), so the first screen is already in the chosen language.
final initialLanguageProvider = Provider<AppLanguage>((ref) => AppLanguage.english);

final languageProvider = NotifierProvider<LanguageController, AppLanguage>(LanguageController.new);

class LanguageController extends Notifier<AppLanguage> {
  @override
  AppLanguage build() => _current = ref.watch(initialLanguageProvider);

  Future<void> choose(AppLanguage language) async {
    _current = language;
    state = language;
    try {
      await (await SharedPreferences.getInstance()).setString(_prefsKey, language.code);
    } catch (_) {
      // Not kept: the app still changes now and starts in the old language next time.
    }
  }
}

AppLanguage _current = AppLanguage.english;

/// [text] in the chosen language. Text that is not in the dictionary (names, addresses, server messages) is unchanged.
///
/// The widgets of `core/i18n/material.dart` call this for everything they show; call it directly only for text that
/// does not pass through them, such as notifications, [TextSpan]s and [Semantics] labels.
String tr(String text) => _current == AppLanguage.marathi ? toMarathi(text) : text;

String? trn(String? text) => text == null ? null : tr(text);

/// [text] where its English means something else elsewhere in the app ("Booked at" a branch, or at Hub / Customer): in
/// Marathi the translation of [meaning], a dictionary key of its own, else of [text].
String trMeaning(String text, String meaning) =>
    _current == AppLanguage.marathi ? (marathi[meaning] ?? toMarathi(text)) : text;

final _cache = <String, String>{};

@visibleForTesting
String toMarathi(String text) {
  final known = _cache[text];
  if (known != null) return known;
  if (_cache.length > 3000) _cache.clear();
  return _cache[text] = _find(text) ?? _parts(text) ?? _dates(text);
}

/// The whole text, exactly or with values in it.
String? _find(String text) {
  if (!_letters.hasMatch(text)) return null;
  final exact = marathi[text] ?? _lower[text.toLowerCase()];
  if (exact != null) return exact;
  for (final p in _patterns) {
    final m = p.from.firstMatch(text);
    if (m == null) continue;
    var i = 0;
    final values = [for (var g = 1; g <= m.groupCount; g++) toMarathi(m.group(g)!)];
    // `{2}` puts the second value there; `{}` takes the next one.
    final found = p.to.replaceAllMapped(_slot, (s) {
      final at = int.tryParse(s.group(1)!);
      return at == null ? values[i++] : values[at - 1];
    });
    // A value can be empty in Marathi ("The rider…").
    return text.startsWith(' ') ? found : found.trimLeft();
  }
  return null;
}

/// "Paid · 3 parcels", "Status: Delivered", "Name *": each part on its own.
String? _parts(String text) {
  for (final sep in const ['\n', ' · ', ' — ', ': ', ' | ']) {
    if (!text.contains(sep)) continue;
    return text.split(sep).map(toMarathi).join(sep);
  }
  for (final end in const [' *', ':', '…', '.']) {
    if (text.length > end.length && text.endsWith(end)) {
      final found = _find(text.substring(0, text.length - end.length));
      if (found != null) return '$found$end';
    }
  }
  final trimmed = text.trim();
  if (trimmed != text && trimmed.isNotEmpty) return text.replaceFirst(trimmed, toMarathi(trimmed));
  return null;
}

/// "29 Dec 2026" keeps its digits; only the names of months and days change.
String _dates(String text) => text.replaceAllMapped(_dateWord, (m) => marathiDates[m.group(0)] ?? m.group(0)!);

const _months =
    'January|February|March|April|May|June|July|August|September|October|November|December|'
    'Jan|Feb|Mar|Apr|Jun|Jul|Aug|Sep|Oct|Nov|Dec';

/// Only where it is surely a date: "4 March Road" is an address.
final _dateWord = RegExp(
  '(?<=\\b\\d{1,2} )(?:$_months)(?= \\d{4}\\b)|'
  '(?<=^(?:\\w{3}, )?\\d{1,2} )(?:$_months)\$|'
  '^(?:$_months)(?= \\d{4}\$)|'
  '^(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)(?=, \\d)',
);
final _letters = RegExp('[A-Za-z]');
final _slot = RegExp(r'\{(\d*)\}');

/// For labels shown in capitals.
final _lower = {
  for (final e in marathi.entries)
    if (!e.key.contains('{') && e.key.length > 2) e.key.toLowerCase(): e.value,
};

/// Texts with values, the most telling first so that "{} of {} shipments received." wins over "{} of {}".
final List<({RegExp from, String to})> _patterns = () {
  final keys = marathi.keys.where((k) => k.contains('{')).toList()
    ..sort((a, b) => b.replaceAll(_keySlot, '').length.compareTo(a.replaceAll(_keySlot, '').length));
  return [for (final k in keys) (from: _pattern(k), to: marathi[k]!)];
}();

final _keySlot = RegExp(r'\{[ndwN]?\}');

/// What each kind of value looks like; see the dictionary.
const _values = {
  '{}': '(.*?)',
  '{n}': r'([\d₹–…+-](?:[^A-Za-z·]*\d)?(?: ?(?:kg|g|AM|PM))?)',
  '{d}': r'([\d₹–…+-].*?)',
  '{w}': r'(\S+)',
  '{N}': r'([^a-z].*?)',
};

RegExp _pattern(String key) => RegExp(
  '^${key.splitMapJoin(_keySlot, onMatch: (m) => _values[m.group(0)]!, onNonMatch: RegExp.escape)}\$',
  dotAll: true,
);
