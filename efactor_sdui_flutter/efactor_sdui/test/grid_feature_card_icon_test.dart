import 'package:cached_network_image/cached_network_image.dart';
import 'package:efactor_sdui/grid_sdui/grid_sdui_renderer.dart';
import 'package:efactor_sdui/grid_sdui/grid_sdui_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Grid feature cards (Grid-one / Grid-Chat): the top-left brand icon comes
// from the schema image (light/dark like web), not the iconToken glyph.

const _light = 'https://example.test/grid_pro_icon.png';
const _dark = 'https://example.test/grid_pro_icon_dark.png';
const _wordmark = 'https://example.test/grid_one_wordmark.png';

Map<String, dynamic> _card({
  String? imageUrl,
  String? imageUrlDark,
  String? appearanceIconUrl,
  String? appearanceDarkIconUrl,
}) =>
    <String, dynamic>{
      'id': 'grid-feature-professional-space',
      'type': 'featureCard',
      'style': 'softCard',
      'title': 'Professional Space',
      'subtitle': 'Discover people',
      'iconToken': 'user',
      'imageUrl': imageUrl,
      if (imageUrlDark != null) 'imageUrlDark': imageUrlDark,
      'logoUrl': _wordmark,
      'logoUrlDark': _wordmark,
      'color': '#5b6cff',
      'layout': {'minHeight': 200, 'height': 200},
      'appearance': {
        'borderRadius': 26,
        'backgroundColor': '#dce4ff',
        'iconPosition': 'topLeft',
        'titlePosition': 'belowIcon',
        'iconSize': 36,
        'titleFontSize': 17,
        'subtitleFontSize': 12,
        'titlePadding': 12,
        if (appearanceIconUrl != null) 'iconUrl': appearanceIconUrl,
      },
      'appearanceDark': {
        'borderRadius': 26,
        'backgroundColor': '#2b3679',
        'titleColor': '#f8fafc',
        if (appearanceDarkIconUrl != null) 'iconUrl': appearanceDarkIconUrl,
      },
    };

Map<String, dynamic> _schema(Map<String, dynamic> card) => <String, dynamic>{
      'theme': <String, dynamic>{'defaultMode': 'system'},
      'designTokens': <String, dynamic>{
        'colors': <String, dynamic>{
          'textPrimary': '#0F172A',
          'accent': '#7C3AED',
          'onAccent': '#FFFFFF',
          'surface': '#FFFFFF',
        },
      },
      'components': <String, dynamic>{card['id'] as String: card},
    };

Future<void> _pump(WidgetTester tester, GridSduiState state) async {
  final renderer = GridSduiRenderer(state);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: Builder(
            builder: (context) => renderer.buildComponent(
                context, 'grid-feature-professional-space'),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

String? _shownIconUrl(WidgetTester tester) {
  final box = find.byKey(
      const ValueKey('grid-feature-brand-icon-grid-feature-professional-space'));
  if (box.evaluate().isEmpty) return null;
  final img = tester.widget<CachedNetworkImage>(
      find.descendant(of: box, matching: find.byType(CachedNetworkImage)));
  expect(img.fit, BoxFit.contain);
  expect(img.color, isNull);
  return img.imageUrl;
}

GridSduiState _state(Map<String, dynamic> card, Brightness b) =>
    GridSduiState(_schema(card), platformBrightness: b);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('light mode uses imageUrl, not the iconToken glyph',
      (tester) async {
    await _pump(tester,
        _state(_card(imageUrl: _light, imageUrlDark: _dark), Brightness.light));
    expect(_shownIconUrl(tester), _light);
  });

  testWidgets('dark mode uses imageUrlDark', (tester) async {
    await _pump(tester,
        _state(_card(imageUrl: _light, imageUrlDark: _dark), Brightness.dark));
    expect(_shownIconUrl(tester), _dark);
  });

  testWidgets('appearance.iconUrl / appearanceDark.iconUrl also work',
      (tester) async {
    final card =
        _card(appearanceIconUrl: _light, appearanceDarkIconUrl: _dark);
    await _pump(tester, _state(card, Brightness.light));
    expect(_shownIconUrl(tester), _light);
    await _pump(tester, _state(card, Brightness.dark));
    expect(_shownIconUrl(tester), _dark);
  });

  testWidgets('dark mode without a dark icon falls back to the light one',
      (tester) async {
    await _pump(tester, _state(_card(imageUrl: _light), Brightness.dark));
    expect(_shownIconUrl(tester), _light);
  });

  testWidgets('no image: unchanged iconToken glyph, never the logoUrl wordmark',
      (tester) async {
    await _pump(tester, _state(_card(), Brightness.light));
    expect(_shownIconUrl(tester), isNull);
    expect(
      find.byWidgetPredicate(
          (w) => w is CachedNetworkImage && w.imageUrl == _wordmark),
      findsNothing,
    );
    expect(find.text('Professional Space'), findsOneWidget);
  });
}
