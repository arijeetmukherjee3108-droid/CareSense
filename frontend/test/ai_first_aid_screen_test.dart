import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/user_storage.dart';
import 'package:frontend/screens/ai_first_aid_screen.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('buildDefaultChatSuggestions', () {
    test('builds medicine-specific questions when saved meds exist with skin screening last', () {
      final single = buildDefaultChatSuggestions([
        {'name': 'Paracetamol'},
      ]);
      expect(single.any((q) => q.contains('Paracetamol')), isTrue);
      expect(single.last, 'How does the skin lesion screening work?');
      expect(
        single.where((q) => q.toLowerCase().contains('skin')).length,
        1,
      );

      final multiple = buildDefaultChatSuggestions([
        {'name': 'Amoxyclav'},
        {'name': 'Pantoprazole'},
      ]);
      expect(
        multiple.any((q) => q.contains('Amoxyclav') && q.contains('Pantoprazole')),
        isTrue,
      );
      expect(multiple.last, 'How does the skin lesion screening work?');
      expect(
        multiple.where((q) => q.toLowerCase().contains('skin')).length,
        1,
      );
    });

    test('falls back to basic everyday treatment questions when no meds exist with skin screening last', () {
      final suggestions = buildDefaultChatSuggestions(const []);
      expect(suggestions.length, 5);
      expect(suggestions.first.toLowerCase(), contains('fever'));
      expect(suggestions.last, 'How does the skin lesion screening work?');
      expect(
        suggestions.where((q) => q.toLowerCase().contains('skin')).length,
        1,
      );
    });
  });

  setUp(() {
    final now = DateTime.now();
    final todayIso =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    SharedPreferences.setMockInitialValues({
      UserStorage.key('saved_medications'): jsonEncode([
        {
          'id': 'm1',
          'name': 'Paracetamol',
          'dosage': '500 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'start_date': todayIso,
          'duration_days': 5,
        },
      ]),
    });
  });

  Widget buildSubject({http.Client? client, bool attachMeds = false}) {
    return MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(size: Size(360, 800)),
        child: AIFirstAidScreen(
          httpClient: client,
          attachMedsByDefault: attachMeds,
        ),
      ),
    );
  }

  testWidgets('Renders clean header without reload button, dynamic meds starter chips, and Gemini composer on 360px width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(buildSubject(attachMeds: true));
    await tester.pumpAndSettle();

    expect(find.text('CareSense AI'), findsOneWidget);
    expect(find.text('CARESENSE'), findsOneWidget);
    expect(find.text('Dermatology & medication support'), findsNothing);
    // Reload / clear button AND sparkle badge are completely removed
    expect(find.byIcon(Icons.refresh_rounded), findsNothing);
    expect(find.byTooltip('Reset chat'), findsNothing);
    expect(find.byIcon(Icons.auto_awesome_rounded), findsNothing);

    // Dynamic meds-first starter suggestion rendered (without north_east arrow)
    expect(find.text('What should I know about taking Paracetamol?'), findsOneWidget);
    expect(find.byIcon(Icons.north_east_rounded), findsNothing);

    // Editorial composer placeholder + no inner filled box
    expect(find.text('Ask CareSense'), findsOneWidget);
    final textField = tester.widget<TextField>(find.byType(TextField));
    expect(textField.decoration?.filled, isFalse);
    expect(textField.decoration?.fillColor, Colors.transparent);
    expect(textField.decoration?.border, InputBorder.none);

    // Single My meds chip lives exclusively inside the composer
    expect(find.text('My meds'), findsOneWidget);

    // Open context selector pill in header and switch to Dermatology
    expect(find.text('All topics'), findsOneWidget);
    await tester.tap(find.text('All topics'));
    await tester.pumpAndSettle();
    expect(find.text('Skin & medication knowledge'), findsOneWidget);
    expect(find.text('Focus on skin spots & care'), findsOneWidget);
    expect(find.text('Focus on dosages & prescriptions'), findsOneWidget);
    await tester.tap(find.text('Dermatology'));
    await tester.pumpAndSettle();
    expect(find.text('Dermatology'), findsOneWidget);
    expect(find.text('All topics'), findsNothing);

    // Toggle meds context off via the composer pill -> switches starter suggestions
    await tester.tap(find.text('My meds'));
    await tester.pumpAndSettle();
    expect(find.text('What should I know about taking Paracetamol?'), findsNothing);
    expect(find.text('Basic home care for a mild fever or cold?'), findsOneWidget);

    // Toggle back ON -> meds starter returns
    await tester.tap(find.text('My meds'));
    await tester.pumpAndSettle();
    expect(find.text('What should I know about taking Paracetamol?'), findsOneWidget);

    // Micro-disclaimer sits underneath the composer without info icon
    expect(find.text('Informational only — not a medical diagnosis.'), findsOneWidget);
    expect(find.byIcon(Icons.info_outline_rounded), findsNothing);

    expect(tester.takeException(), isNull);
  });

  testWidgets('Shows typing indicator while loading, renders integrated sources & follow-ups, and handles suggestion tap cleanly', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final completer = Completer<http.Response>();
    final client = MockClient((_) => completer.future);

    await tester.pumpWidget(buildSubject(client: client));
    await tester.pumpAndSettle();

    // Enter multi-line text -> send button turns #18241D in Light Mode & follow-ups auto-hide
    await tester.enterText(
      find.byType(TextField),
      'Can I take Paracetamol after food with a mild fever?',
    );
    await tester.pumpAndSettle();

    expect(find.text('Basic home care for a mild fever or cold?'), findsNothing);

    final sendButton = tester.widget<AnimatedContainer>(
      find.ancestor(
        of: find.byIcon(Icons.arrow_upward_rounded),
        matching: find.byType(AnimatedContainer),
      ).first,
    );
    expect((sendButton.decoration as BoxDecoration).color, const Color(0xFF18241D));

    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    // Scroll down inside the chat list in case Ahem font wrapped welcome text tall
    await tester.drag(find.byType(ListView).first, const Offset(0, -600));
    await tester.pump(const Duration(milliseconds: 120));

    // Typing indicator is visible while request is in flight
    expect(find.text('Thinking...'), findsOneWidget);

    // Complete request with long source title and long follow-up question
    completer.complete(
      http.Response(
        jsonEncode({
          'reply': 'Yes, taking Paracetamol after meals can help reduce mild stomach upset.',
          'sources': [
            {
              'title': 'Indian Pharmacopoeia Guidelines on Safe Over-the-Counter Analgesic Dosing',
              'category': 'medication',
            },
          ],
          'follow_ups': [
            'What is the maximum safe daily dose of Paracetamol for an adult?',
          ],
          'is_urgent': false,
        }),
        200,
      ),
    );
    await tester.pumpAndSettle();

    // Typing indicator disposed cleanly; sources start collapsed behind "1 source"
    expect(find.text('Thinking...'), findsNothing);
    expect(find.text('1 source'), findsOneWidget);
    expect(find.byIcon(Icons.menu_book_rounded), findsNothing);
    expect(
      find.text('Indian Pharmacopoeia Guidelines on Safe Over-the-Counter Analgesic Dosing'),
      findsNothing,
    );

    // Expanding "1 source" reveals the horizontal numbered source chip smoothly
    await tester.tap(find.text('1 source'));
    await tester.pumpAndSettle();
    expect(find.text('1'), findsOneWidget);
    expect(
      find.text('Indian Pharmacopoeia Guidelines on Safe Over-the-Counter Analgesic Dosing'),
      findsOneWidget,
    );
    expect(
      find.text('What is the maximum safe daily dose of Paracetamol for an adult?'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Sends structured meds payload when enabled and hides Sources toggle when reply has none', (
    tester,
  ) async {
    Map<String, dynamic>? capturedBody;
    final client = MockClient((req) async {
      capturedBody = jsonDecode(req.body) as Map<String, dynamic>;
      return http.Response(
        jsonEncode({
          'reply': 'Hi! I am CareSense AI. What would you like to ask?',
          'sources': const [],
          'follow_ups': const [],
          'is_urgent': false,
        }),
        200,
      );
    });

    await tester.pumpWidget(buildSubject(client: client, attachMeds: true));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'hi');
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pumpAndSettle();

    expect(capturedBody?['medications_context'], isA<List>());
    final medsList = capturedBody!['medications_context'] as List;
    expect(medsList.length, 1);
    expect((medsList.first as Map)['name'], 'Paracetamol');
    expect((medsList.first as Map)['slot_doses'], {'morning': '1'});

    // No sources toggle rendered for greeting reply
    expect(find.textContaining('source'), findsNothing);
    expect(find.text('Hi! I am CareSense AI. What would you like to ask?'), findsOneWidget);
  });

  testWidgets('Turning meds context OFF sends empty meds list and strips prior meds turns from history', (
    tester,
  ) async {
    final List<Map<String, dynamic>> requests = [];
    final client = MockClient((req) async {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      requests.add(body);
      return http.Response(
        jsonEncode({
          'reply': body['include_medications'] == true
              ? 'Paracetamol should be taken after meals.'
              : 'Meds context is currently turned off.',
          'sources': const [],
          'follow_ups': const [],
          'is_urgent': false,
        }),
        200,
      );
    });

    await tester.pumpWidget(buildSubject(client: client, attachMeds: true));
    await tester.pumpAndSettle();

    // Turn 1 with meds context ON
    await tester.enterText(find.byType(TextField), 'Tell me about Paracetamol');
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pumpAndSettle();

    expect(requests.length, 1);
    expect(requests[0]['include_medications'], isTrue);
    final sentMeds = requests[0]['medications_context'] as List;
    expect(sentMeds.length, 1);
    final firstMed = sentMeds.first as Map;
    expect(firstMed['name'], 'Paracetamol');
    expect(firstMed['dosage'], '500 mg');
    expect(firstMed['is_sos'], isFalse);
    expect(firstMed['slot_doses'], {'morning': '1'});

    // Toggle meds context OFF via composer pill
    await tester.tap(find.text('My meds'));
    await tester.pumpAndSettle();

    // Turn 2 with meds context OFF -> earlier meds turn MUST be stripped from history
    await tester.enterText(find.byType(TextField), 'What are my saved meds?');
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pumpAndSettle();

    expect(requests.length, 2);
    expect(requests[1]['include_medications'], isFalse);
    expect(requests[1]['medications_context'], isEmpty);
    expect(requests[1].containsKey('profile_context'), isFalse);
    expect(requests[1].containsKey('history'), isFalse);
  });

  testWidgets('Suggestion bar collapses when scrolling up and re-expands when scrolling down', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final longReply = List.filled(
      24,
      'Always follow your doctor guidance and keep track of your symptoms carefully.',
    ).join(' ');
    final client = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'reply': longReply,
          'sources': const [],
          'follow_ups': ['Tell me more about side effects'],
          'is_urgent': false,
        }),
        200,
      ),
    );

    await tester.pumpWidget(buildSubject(client: client));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'Explain my prescription');
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pumpAndSettle();

    expect(find.text('Tell me more about side effects'), findsOneWidget);

    // Scroll UP (finger drags down -> view older messages)
    await tester.drag(find.byType(ListView).first, const Offset(0, 220));
    await tester.pumpAndSettle();
    expect(find.text('Tell me more about side effects'), findsNothing);

    // Scroll DOWN (finger drags up -> return toward latest messages)
    await tester.drag(find.byType(ListView).first, const Offset(0, -260));
    await tester.pumpAndSettle();
    expect(find.text('Tell me more about side effects'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Attached skin_context chip sends structured payload and removing it omits skin_context + strips prior skin turns',
      (tester) async {
    final List<Map<String, dynamic>> requests = [];
    final client = MockClient((req) async {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      requests.add(body);
      return http.Response(
        jsonEncode({
          'reply': 'This is informational guidance only.',
          'sources': const [],
          'follow_ups': const [],
          'is_urgent': false,
        }),
        200,
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        home: AIFirstAidScreen(
          httpClient: client,
          initialCategory: 'dermatology',
          screeningContext: const {
            'predicted_class': 'nv',
            'predicted_label': 'Melanocytic Nevus',
            'risk_level': 'Low/Moderate',
            'status': 'UNCERTAIN',
            'confidence': 0.475,
            'age': 25,
            'gender': 'Female',
            'body_location': 'Lower extremity',
            'guidance': 'Confidence is low — consider a dermatologist check.',
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Context: NV (47.5%)'), findsOneWidget);

    // Turn 1 with chip attached -> skin_context included AND chip stays attached for follow-ups
    await tester.enterText(find.byType(TextField), 'Should I monitor this?');
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pumpAndSettle();

    expect(requests.length, 1);
    expect(requests[0]['skin_context'], isA<Map<String, dynamic>>());
    expect(requests[0]['skin_context']['predicted_class'], 'nv');
    expect(requests[0]['skin_context']['body_location'], 'Lower extremity');
    expect(requests[0].containsKey('screening_context'), isFalse);
    expect(find.text('Context: NV (47.5%)'), findsOneWidget);

    // Turn 2 follow-up while chip is still attached -> skin_context stays included
    await tester.enterText(find.byType(TextField), 'What questions should I ask?');
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pumpAndSettle();
    expect(requests.length, 2);
    expect(requests[1]['skin_context']['predicted_class'], 'nv');

    // Remove the context chip using its × delete button
    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Context: NV (47.5%)'), findsNothing);

    // Turn 3 after removing chip -> skin_context omitted & prior skin turns stripped from history
    await tester.enterText(find.byType(TextField), 'What helps dry skin?');
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pumpAndSettle();

    expect(requests.length, 3);
    expect(requests[2].containsKey('skin_context'), isFalse);
    expect(requests[2].containsKey('screening_context'), isFalse);
    expect(requests[2].containsKey('history'), isFalse);
  });

  testWidgets('Neutral Obsidian + Deep Forest dark mode & live Light/Dark switch render cleanly at 360px', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final client = MockClient((_) async => http.Response(
          jsonEncode({
            'reply': 'Paracetamol is best taken after food if you have stomach sensitivity.',
            'sources': [
              {'title': 'Analgesic Dosing Guide', 'category': 'medication'},
            ],
            'follow_ups': ['Any side effects?'],
            'is_urgent': false,
          }),
          200,
        ));

    final modeNotifier = ValueNotifier<ThemeMode>(ThemeMode.dark);
    addTearDown(modeNotifier.dispose);

    await tester.pumpWidget(
      ValueListenableBuilder<ThemeMode>(
        valueListenable: modeNotifier,
        builder: (_, mode, _) => MaterialApp(
          theme: ThemeData.light(),
          darkTheme: ThemeData.dark(),
          themeMode: mode,
          home: AIFirstAidScreen(
            httpClient: client,
            attachMedsByDefault: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Pure Neutral Obsidian canvas
    final darkScaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(darkScaffold.backgroundColor, const Color(0xFF121215));

    // Context picker pill in header defaults to "All topics" with #22242E fill & #343848 border on #18191F header
    expect(find.text('All topics'), findsOneWidget);
    final darkPill = tester.widget<Container>(
      find.ancestor(of: find.text('All topics'), matching: find.byType(Container)).first,
    );
    final darkPillDeco = darkPill.decoration as BoxDecoration;
    expect(darkPillDeco.color, const Color(0xFF22242E));
    expect((darkPillDeco.border as Border).top.color, const Color(0xFF343848));
    final darkHeader = tester.widget<Container>(
      find.ancestor(of: find.text('CareSense AI'), matching: find.byType(Container)).first,
    );
    expect((darkHeader.decoration as BoxDecoration).color, const Color(0xFF18191F));

    // Selecting Dermatology tints Dark Mode pill border to #265C40
    await tester.tap(find.text('All topics'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dermatology'));
    await tester.pumpAndSettle();
    final filteredPill = tester.widget<Container>(
      find.ancestor(of: find.text('Dermatology'), matching: find.byType(Container)).first,
    );
    expect(((filteredPill.decoration as BoxDecoration).border as Border).top.color, const Color(0xFF265C40));

    // Active 'My meds' chip inside composer uses #163023 with #24543B border
    final medsPill = tester.widget<AnimatedContainer>(
      find.ancestor(of: find.text('My meds'), matching: find.byType(AnimatedContainer)).first,
    );
    final medsDeco = medsPill.decoration as BoxDecoration;
    expect(medsDeco.color, const Color(0xFF163023));
    expect((medsDeco.border as Border).top.color, const Color(0xFF24543B));

    // Disabled send button uses #242630
    final disabledSend = tester.widget<AnimatedContainer>(
      find.ancestor(of: find.byIcon(Icons.arrow_upward_rounded), matching: find.byType(AnimatedContainer)).first,
    );
    expect((disabledSend.decoration as BoxDecoration).color, const Color(0xFF242630));

    // Enter text -> enabled send button uses high-contrast #F2F3F7 with #121215 arrow
    await tester.enterText(find.byType(TextField), 'hii');
    await tester.pumpAndSettle();
    final enabledSend = tester.widget<AnimatedContainer>(
      find.ancestor(of: find.byIcon(Icons.arrow_upward_rounded), matching: find.byType(AnimatedContainer)).first,
    );
    expect((enabledSend.decoration as BoxDecoration).color, const Color(0xFFF2F3F7));

    // Send message -> user bubble uses neutral graphite #23252F (no green bubble)
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pumpAndSettle();
    final userBubble = tester.widget<Container>(
      find.ancestor(of: find.text('hii'), matching: find.byType(Container)).first,
    );
    final userDeco = userBubble.decoration as BoxDecoration;
    expect(userDeco.color, const Color(0xFF23252F));
    expect(userDeco.gradient, isNull);
    expect(tester.takeException(), isNull);

    // Live toggle to Light Mode switches canvas to shared Sage canvas #E5E8CE, rounded #FAFBF7 header & #ECEFD9 pill
    modeNotifier.value = ThemeMode.light;
    await tester.pumpAndSettle();
    final lightScaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(lightScaffold.backgroundColor, const Color(0xFFE5E8CE));
    final lightHeader = tester.widget<Container>(
      find.ancestor(of: find.text('CareSense AI'), matching: find.byType(Container)).first,
    );
    final lightHeaderDeco = lightHeader.decoration as BoxDecoration;
    expect(lightHeaderDeco.color, const Color(0xFFFAFBF7));
    expect(
      lightHeaderDeco.borderRadius,
      const BorderRadius.vertical(bottom: Radius.circular(24)),
    );
    final lightPill = tester.widget<Container>(
      find.ancestor(of: find.text('Dermatology'), matching: find.byType(Container)).first,
    );
    expect((lightPill.decoration as BoxDecoration).color, const Color(0xFFECEFD9));
    final lightUserBubble = tester.widget<Container>(
      find.ancestor(of: find.text('hii'), matching: find.byType(Container)).first,
    );
    expect((lightUserBubble.decoration as BoxDecoration).color, const Color(0xFF18241D));
    expect(tester.takeException(), isNull);
  });
}
