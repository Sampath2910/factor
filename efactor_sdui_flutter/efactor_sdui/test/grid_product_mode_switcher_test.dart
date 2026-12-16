import 'package:efactor_sdui/grid_sdui/grid_sdui_renderer.dart';
import 'package:efactor_sdui/grid_sdui/grid_sdui_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Grid rev grid-shared-product-mode-2: one shared Grid-one / Grid-Chat
// switcher drives both Share QR and the Updates filter.

Map<String, dynamic> _card(String id, String space, String title) =>
    <String, dynamic>{
      'id': id,
      'type': 'featureCard',
      'style': 'softCard',
      'title': title,
      'subtitle': '$title body',
      'space': space,
      'color': '#7c3aed',
      'layout': {'minHeight': 74, 'height': 74},
      'appearance': {
        'borderRadius': 16,
        'backgroundColor': '#eef2ff',
        'iconSize': 42,
        'titleFontSize': 14.5,
        'subtitleFontSize': 12,
        'padding': 12,
      },
    };

Map<String, dynamic> _mode(String id, String label, {bool selected = false}) =>
    <String, dynamic>{
      'id': id,
      'label': label,
      'useLogo': false,
      'showLabel': true,
      'selected': selected,
      'actionId': 'grid-select-qr-mode',
    };

Map<String, dynamic> _schema({bool shared = true}) => <String, dynamic>{
      'designTokens': <String, dynamic>{
        'colors': <String, dynamic>{
          'textPrimary': '#0F172A',
          'textSecondary': '#64748B',
          'accent': '#7C3AED',
          'onAccent': '#FFFFFF',
          'surface': '#FFFFFF',
          'border': '#E2E8F0',
        },
      },
      'components': <String, dynamic>{
        if (shared)
          'grid-product-toggle': <String, dynamic>{
            'id': 'grid-product-toggle',
            'type': 'productModeSwitcher',
            'style': 'logoPills',
            'appearance': {
              'trackBackground': '#EEF2FF',
              'activeGradient': {'start': '#7C3AED', 'end': '#A855F7'},
            },
            'modes': [
              _mode('professional', 'Grid-one', selected: true),
              _mode('circle', 'Grid-Chat'),
            ],
          },
        'grid-share-qr': <String, dynamic>{
          'id': 'grid-share-qr',
          'type': 'shareQrCard',
          'title': 'Share Profile QR',
          'subtitle': 'Share your profile',
          'selectedMode': 'professional',
          if (shared) 'showModes': false,
          if (shared) 'modesPlacement': 'none',
          'modes': [
            {
              'id': 'professional',
              'label': 'QR-Professional',
              'subtitle': 'Grid-one profile',
              'actionId': 'grid-select-qr-mode',
            },
            {
              'id': 'circle',
              'label': 'QR-Circle',
              'subtitle': 'Grid-Chat profile',
              'actionId': 'grid-select-qr-mode',
            },
          ],
          'qrImageUrlsByMode': {'professional': '', 'circle': ''},
          'layout': {'direction': 'vertical', 'gap': 12},
          'appearance': {
            'borderRadius': 16,
            'titleFontSize': 16,
            'subtitleFontSize': 12,
          },
        },
        'grid-explore-section': <String, dynamic>{
          'id': 'grid-explore-section',
          'type': 'section',
          'title': 'Updates',
          if (shared) 'showFilters': false,
          if (shared) 'filtersPlacement': 'none',
          'filters': shared
              ? <Map<String, dynamic>>[]
              : [
                  {
                    'id': 'professional',
                    'label': 'Pro-Filter',
                    'selected': true,
                  },
                  {'id': 'circle', 'label': 'Chat-Filter', 'selected': false},
                ],
          'children': ['grid-explore-row'],
        },
        'grid-explore-row': <String, dynamic>{
          'id': 'grid-explore-row',
          'type': 'responsiveGrid',
          'layout': {'columns': 1, 'columnGap': 8, 'rowGap': 8},
          'children': <String>['upd-prof', 'upd-circle'],
        },
        'upd-prof': _card('upd-prof', 'professional', 'Prof update'),
        'upd-circle': _card('upd-circle', 'circle', 'Circle update'),
      },
      'actions': <String, dynamic>{
        'grid-select-qr-mode': <String, dynamic>{
          'type': 'host-action',
          'actionId': 'select-grid-qr-mode',
          if (shared) 'syncShareQr': true,
          if (shared) 'syncUpdatesFilter': true,
          if (shared)
            'targets': [
              'grid-product-toggle',
              'grid-share-qr',
              'grid-explore-section',
            ],
        },
      },
    };

Future<void> _pump(WidgetTester tester, GridSduiState state) async {
  final renderer = GridSduiRenderer(state);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: ListenableBuilder(
            listenable: state,
            builder: (context, _) => Column(
              children: <Widget>[
                if (state.component('grid-product-toggle') != null)
                  renderer.buildComponent(context, 'grid-product-toggle'),
                renderer.buildComponent(context, 'grid-share-qr'),
                renderer.buildComponent(context, 'grid-explore-section'),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void _resetStatics() {
  GridSduiState.persistedSelectedQrMode = null;
  // Selected filters live in a static map; put the default back.
  GridSduiState(_schema(shared: false))
      .setSelectedFilter('grid-explore-section', 'professional');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(_resetStatics);
  tearDown(_resetStatics);

  group('state', () {
    test('one mode choice updates Share QR and the Updates filter', () async {
      final state = GridSduiState(_schema());
      expect(state.selectedQrMode, 'professional');
      expect(state.selectedFilter('grid-explore-section'), 'professional');

      await state.dispatch('grid-select-qr-mode',
          extra: <String, dynamic>{'mode': 'circle'});
      expect(state.selectedQrMode, 'circle');
      expect(state.selectedFilter('grid-explore-section'), 'circle');
    });

    test('hidden Updates pills follow the mode, not an old filter', () async {
      final state = GridSduiState(_schema());
      // An older filter choice from the previous Updates pills.
      state.setSelectedFilter('grid-explore-section', 'circle');
      expect(state.selectedFilter('grid-explore-section'), 'professional');
    });

    test('old schema without sync keeps its own Updates filter', () async {
      final state = GridSduiState(_schema(shared: false));
      await state.dispatch('grid-select-qr-mode',
          extra: <String, dynamic>{'mode': 'circle'});
      expect(state.selectedQrMode, 'circle');
      expect(state.selectedFilter('grid-explore-section'), 'professional');
    });
  });

  group('render', () {
    testWidgets('shared switcher replaces the QR and Updates pills',
        (tester) async {
      final state = GridSduiState(_schema());
      await _pump(tester, state);

      expect(find.textContaining('Unsupported Grid component'), findsNothing);
      expect(find.byKey(const ValueKey('grid-product-mode-professional')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('grid-product-mode-circle')),
          findsOneWidget);
      // Old Share QR mode pills and Updates filter pills are not drawn.
      expect(find.text('QR-Professional'), findsNothing);
      expect(find.text('QR-Circle'), findsNothing);
      expect(find.text('Pro-Filter'), findsNothing);
      // Professional is selected: QR subtitle and Updates match it.
      expect(find.text('Grid-one profile'), findsOneWidget);
      expect(find.text('Prof update'), findsWidgets);
      expect(find.text('Circle update'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('grid-product-mode-circle')));
      await tester.pumpAndSettle();

      expect(state.selectedQrMode, 'circle');
      expect(find.text('Grid-Chat profile'), findsOneWidget);
      expect(find.text('Circle update'), findsWidgets);
      expect(find.text('Prof update'), findsNothing);
    });

    testWidgets('old schema still draws its own QR and Updates pills',
        (tester) async {
      final state = GridSduiState(_schema(shared: false));
      await _pump(tester, state);

      expect(find.text('QR-Professional'), findsOneWidget);
      expect(find.text('QR-Circle'), findsOneWidget);
      expect(find.text('Pro-Filter'), findsOneWidget);
      expect(find.text('Chat-Filter'), findsOneWidget);
    });
  });
}
