import 'package:branch_ops/core/i18n/i18n.dart';
import 'package:branch_ops/core/i18n/language_switch.dart';
import 'package:branch_ops/core/i18n/marathi.dart';
import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../tool/app_texts.dart';
import 'support/fakes.dart';

void main() {
  test('every text of the app is in the Marathi dictionary', () {
    final known = {...marathi.keys.map((k) => k.replaceAll(RegExp(r'\{\w\}'), '{}')), ...sameInMarathi};
    final missing = [
      for (final MapEntry(:key, :value) in appTexts().entries)
        if (!known.contains(key)) '$value: $key',
    ];
    expect(missing, isEmpty, reason: 'Add these to lib/core/i18n/marathi.dart');
  });

  test('a translation uses every value of its text', () {
    final slot = RegExp(r'\{\w*\}');
    for (final MapEntry(:key, :value) in marathi.entries) {
      expect(slot.allMatches(value).length, slot.allMatches(key).length, reason: key);
    }
  });

  group('toMarathi', () {
    void says(String english, String expected) => expect(toMarathi(english), expected, reason: english);

    test('texts with values', () {
      says('Sign in', 'साइन इन करा');
      says('SIGN IN', 'साइन इन करा');
      says('3 of 5 shipments received.', '5 पैकी 3 शिपमेंट मिळाल्या.');
      says('Good morning, Mohan', 'सुप्रभात, Mohan');
      says('Good evening', 'शुभ संध्याकाळ');
      says('It is out for delivery.', 'It is out for delivery.'); // not a text of the app
      says('The rider collects ₹500.00 from the receiver.', 'रायडर घेणाऱ्याकडून ₹500.00 घेईल.');
      says('COD: the rider collects ₹500.00 from the receiver.', 'COD: रायडर घेणाऱ्याकडून ₹500.00 घेईल.');

      says('8 h 5 m worked', '8 तास 5 मि काम');
    });

    test('short texts with a value', () {
      says('To Mumbai Hub', 'Mumbai Hub कडे');
      says('Paid ₹5,000.00 · Ref 12', '₹5,000.00 दिले · संदर्भ 12');
      says('3 parcels left', '3 पार्सल बाकी');
      says('Bal ₹50.00', 'शिल्लक ₹50.00');
      says('To Pay', 'To Pay');
      says('14 parcels to load', '14 पार्सल लोड करायची');
      says('12.5 kg', '12.5 किलो');
    });

    test('joined parts and dates', () {
      says('Paid · 3 parcels', 'पैसे मिळाले · 3 पार्सल');
      says('Status: Delivered', 'स्थिती: डिलिव्हर झाले');
      says('29 Dec 2026, 09:05 AM', '29 डिसें 2026, 09:05 AM');
      says('December 2026', 'डिसेंबर 2026');
      says('Tue, 29 Dec', 'मंगळ, 29 डिसें');
    });

    test('names, addresses and numbers are left alone', () {
      for (final s in [
        'Bank of India',
        'Ramesh Patil',
        'Behind May Hospital, Satara',
        'Shop 4 March Road',
        'SHP-717838',
        '₹1,200.00',
        'Office in Pune at MG Road',
        'Payment to Mohan by hand',
        'A2B Traders',
        'Good condition',
        'To be collected tomorrow',
        'Work not done',
        '',
        '–',
      ]) {
        says(s, s);
      }
    });
  });

  testWidgets('chosen in the menu: the whole app changes at once and stays changed', (tester) async {
    final app = await pumpSignedInApp(tester, (r) async => (status: 200, body: ok(null)));
    expect(find.text('Bookings'), findsWidgets);
    await tester.tap(find.byTooltip('Menu').first);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(LanguageSwitch));
    await tester.tap(find.text('मराठी'));
    await tester.pumpAndSettle();
    expect(app.read(languageProvider), AppLanguage.marathi);
    expect(find.text('साइन आउट'), findsOneWidget);
    expect(find.text('बुकिंग'), findsWidgets);
    expect(find.text('Bookings'), findsNothing);
    expect(await savedLanguage(), AppLanguage.marathi);

    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    expect(find.text('Bookings'), findsWidgets);
    expect(await savedLanguage(), AppLanguage.english);
  });

  testWidgets('field labels, hints, errors and tooltips change; typed text does not', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [initialLanguageProvider.overrideWithValue(AppLanguage.marathi)],
        child: Consumer(
          builder: (context, ref, _) {
            ref.watch(languageProvider);
            return MaterialApp(
              home: Scaffold(
                body: Column(
                  children: [
                    TextFormField(
                      initialValue: 'Address',
                      decoration: const InputDecoration(
                        labelText: 'Name',
                        errorText: 'Required',
                        helperText: 'Optional',
                      ),
                    ),
                    IconButton(onPressed: () {}, tooltip: 'Scan', icon: const Icon(Icons.abc)),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
    expect(find.text('नाव'), findsOneWidget);
    expect(find.text('आवश्यक'), findsOneWidget);
    expect(find.text('Address'), findsOneWidget);
    expect(find.byTooltip('स्कॅन'), findsOneWidget);
  });

  testWidgets('Booked at (Hub / Customer) says where it was booked, not which branch', (tester) async {
    Widget app() => ProviderScope(
      overrides: [initialLanguageProvider.overrideWithValue(AppLanguage.marathi)],
      child: Consumer(
        builder: (context, ref, _) {
          ref.watch(languageProvider);
          return const MaterialApp(
            home: Column(
              children: [
                Text.meaning('Booked at', meaning: 'Booked at (where)'),
                Text('Booked at'),
              ],
            ),
          );
        },
      ),
    );
    await tester.pumpWidget(app());
    expect(find.text('बुकिंग कुठे केली'), findsOneWidget);
    expect(find.text('बुक झालेली शाखा'), findsOneWidget, reason: 'the branch field keeps its meaning');
    expect(marathi['Booked at (where)'], 'बुकिंग कुठे केली');
  });

  test('an unreadable or unknown saved language is English', () async {
    SharedPreferences.setMockInitialValues({'app_language': 'xx'});
    expect(await savedLanguage(), AppLanguage.english);
  });
}
