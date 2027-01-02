import 'package:efactor_sdui/home_sdui/home_sdui_renderer.dart';
import 'package:efactor_sdui/home_sdui/home_sdui_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('schema Profile page renders bindings and logs out', (
    tester,
  ) async {
    var loggedOut = false;
    final state = HomeSduiState(
      schema: _profileSchema(),
      accessToken: 'token',
      userId: 655,
      email: 'pavankiran26082003@gmail.com',
      username: 'pavankiran26082003',
    );
    state.hostActionHandler = (actionId, _) async {
      if (actionId == 'logout') loggedOut = true;
    };

    await tester.binding.setSurfaceSize(const Size(400, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(splashFactory: InkRipple.splashFactory),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              return HomeSduiRenderer(state).buildComponent(
                context,
                'profile-page',
              );
            },
          ),
        ),
      ),
    );

    expect(find.text('eFactor'), findsNothing);
    expect(find.text('Account'), findsNothing);
    expect(find.text('pavankiran26082003'), findsOneWidget);
    expect(find.text('pavankiran26082003@gmail.com'), findsOneWidget);
    expect(find.text('7815827400'), findsOneWidget);
    expect(find.text('EF-655'), findsOneWidget);
    expect(find.text('Edit profile'), findsOneWidget);
    expect(find.text('Notifications'), findsOneWidget);
    expect(find.text('Language'), findsOneWidget);
    expect(find.text('English (India)'), findsOneWidget);
    expect(find.text('Appearance'), findsOneWidget);
    expect(find.text('Privacy Policy'), findsOneWidget);
    expect(find.text('Logout'), findsOneWidget);

    await tester.ensureVisible(find.text('Logout'));
    await tester.tap(find.text('Logout'));
    await tester.pump();
    expect(loggedOut, isTrue);
  });

  Future<void> pumpProfile(WidgetTester tester, HomeSduiState state) async {
    await tester.binding.setSurfaceSize(const Size(400, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) =>
                HomeSduiRenderer(state).buildComponent(context, 'profile-page'),
          ),
        ),
      ),
    );
  }

  test('a phone number is recognised as a phone number', () {
    expect(HomeSduiState.looksLikePhone('9391043781'), isTrue);
    expect(HomeSduiState.looksLikePhone('+91 98765 43210'), isTrue);
    expect(HomeSduiState.looksLikePhone('pavankiran26082003'), isFalse);
    expect(HomeSduiState.looksLikePhone('Efactor IoE'), isFalse);
  });

  testWidgets('phone sign-in: the server name is the title, not the phone',
      (tester) async {
    final schema = _profileSchema();
    schema['state'] = <String, dynamic>{
      'session': <String, dynamic>{
        'user': <String, dynamic>{'displayName': 'Real Name'},
      },
    };
    final state = HomeSduiState(
      schema: schema,
      accessToken: 'token',
      userId: 1,
      email: 'someone@example.com',
      username: '9876543210',
    );
    await pumpProfile(tester, state);
    expect(find.text('Real Name'), findsOneWidget);
    expect(state.readState('session.user.displayName'), 'Real Name');
  });

  testWidgets(
      'studioIdentity: GRID ID above the name (not a chip), phone never the title',
      (tester) async {
    final schema = _profileSchema();
    final header = (schema['components'] as Map)['profile-header'] as Map;
    header['layout'] = <String, dynamic>{
      'variant': 'studioIdentity',
      'showMemberIdAsEyebrow': true,
      'showPhoneAsChip': true,
      'neverPromotePhoneToTitle': true,
    };
    header['eyebrowBinding'] = <String, dynamic>{
      r'$state': 'session.user.memberId',
      'fallback': 'a7ab387b2a9c',
    };
    // Phone sign-in and no server name: the login id must not become the title.
    final state = HomeSduiState(
      schema: schema,
      accessToken: 'token',
      userId: 1,
      username: '7815827400',
    );
    await pumpProfile(tester, state);
    expect(find.text('pavankiran26082003'), findsOneWidget); // schema fallback name
    // The member id shows once: as the eyebrow above the name, not as a chip.
    expect(find.text('EF-655'), findsOneWidget);
    final eyebrowY = tester.getTopLeft(find.text('EF-655')).dy;
    final nameY = tester.getTopLeft(find.text('pavankiran26082003')).dy;
    expect(eyebrowY, lessThan(nameY));
    expect(find.text('7815827400'), findsOneWidget); // only the phone chip
  });

  testWidgets('QR actions: icon above label inside one card, no errors',
      (tester) async {
    final schema = _profileSchema();
    final components = schema['components'] as Map;
    (components['profile-page'] as Map)['children'] = <String>[
      'profile-header',
      'profile-qr-actions',
      'profile-menu',
      'profile-logout-button',
    ];
    Map<String, dynamic> button(String id, String label, String icon) =>
        <String, dynamic>{
          'id': id,
          'type': 'actionButton',
          'actionId': 'noop',
          'label': label,
          'iconToken': icon,
          'appearance': <String, dynamic>{
            'variant': 'text',
            'minHeight': 76,
            'borderRadius': 0,
            'borderWidth': 0,
            'backgroundColor': 'transparent',
            'textColor': '#ffffff',
            'iconColor': '#7c3aed',
            'iconBackgroundColor': 'rgba(167,139,250,.22)',
            'iconBoxShape': 'circle',
            'iconBoxSize': 44,
            'direction': 'vertical',
          },
        };
    components['profile-my-qr'] = button('profile-my-qr', 'My QR', 'qrcode');
    components['profile-scan-qr'] = button('profile-scan-qr', 'Scan QR', 'scanner');
    components['profile-copy-id'] = button('profile-copy-id', 'Copy', 'copy');
    components['profile-qr-actions'] = <String, dynamic>{
      'id': 'profile-qr-actions',
      'type': 'responsiveGrid',
      'children': <String>['profile-my-qr', 'profile-scan-qr', 'profile-copy-id'],
      'layout': <String, dynamic>{
        'columns': 3,
        'columnGap': 0,
        'rowGap': 0,
        'marginTop': -12,
      },
      'appearance': <String, dynamic>{
        'backgroundColor': '#151b2e',
        'borderRadius': 18,
        'borderTopLeftRadius': 0,
        'borderTopRightRadius': 0,
        'paddingTop': 4,
        'paddingBottom': 12,
        'paddingHorizontal': 8,
        'showDivider': true,
      },
    };
    final state = HomeSduiState(schema: schema, accessToken: 'token', userId: 1);
    await pumpProfile(tester, state);
    expect(tester.takeException(), isNull);
    for (final label in <String>['My QR', 'Scan QR', 'Copy']) {
      final text = find.text(label);
      expect(text, findsOneWidget);
      // Label sits in a Column (icon above it), not a Row.
      expect(find.ancestor(of: text, matching: find.byType(Column)), findsWidgets);
    }
  });
}

Map<String, dynamic> _profileSchema() {
  return <String, dynamic>{
    'state': <String, dynamic>{
      'navigation': <String, dynamic>{'activeRouteId': 'profile'},
    },
    'profilePage': <String, dynamic>{
      'name': 'pavankiran26082003',
      'email': 'pavankiran26082003@gmail.com',
      'phone': '7815827400',
      'memberId': 'EF-655',
      'language': 'English (India)',
    },
    'designTokens': <String, dynamic>{
      'colors': <String, dynamic>{
        'surface': '#ffffff',
        'surfaceElevated': '#F3E8FF',
        'textPrimary': '#111827',
        'textSecondary': '#6B7280',
        'textMuted': '#9CA3AF',
        'accent': '#6D28D9',
      },
      'spacing': <String, dynamic>{
        'xs': 4,
        'sm': 8,
        'md': 12,
        'lg': 16,
      },
    },
    'localization': <String, dynamic>{
      'defaultLocale': 'en',
      'fallbackLocale': 'en',
      'resources': <String, dynamic>{
        'en': <String, dynamic>{
          'profile.edit': 'Edit profile',
          'profile.editSubtitle': 'Manage account details',
          'profile.notifications': 'Notifications',
          'profile.notificationsSubtitle': 'Alerts and reminders enabled',
          'profile.language': 'Language',
          'profile.appearance': 'Appearance',
          'profile.privacy': 'Privacy Policy',
          'profile.privacySubtitle': 'Security and data controls',
          'profile.logout': 'Logout',
        },
      },
    },
    'navigation': <String, dynamic>{'items': <dynamic>[]},
    'routes': <String, dynamic>{
      'profile': <String, dynamic>{'pageId': 'profile'},
    },
    'pages': <String, dynamic>{
      'profile': <String, dynamic>{
        'id': 'profile',
        'routeId': 'profile',
        'rootComponentId': 'profile-page',
      },
    },
    'components': <String, dynamic>{
      'profile-page': <String, dynamic>{
        'id': 'profile-page',
        'type': 'scrollPage',
        'layout': <String, dynamic>{
          'padding': 16,
          'gap': 12,
        },
        'children': <String>[
          'profile-header',
          'profile-menu',
          'profile-logout-button',
        ],
      },
      'profile-header': <String, dynamic>{
        'id': 'profile-header',
        'type': 'profileHeader',
        'nameBinding': <String, dynamic>{
          r'$state': 'session.user.displayName',
          'fallback': 'pavankiran26082003',
        },
        'emailBinding': <String, dynamic>{
          r'$state': 'session.user.email',
          'fallback': 'pavankiran26082003@gmail.com',
        },
        'phoneBinding': <String, dynamic>{
          r'$state': 'session.user.phone',
          'fallback': '7815827400',
        },
        'memberIdBinding': <String, dynamic>{
          r'$state': 'session.user.memberId',
          'fallback': 'EF-655',
        },
        'avatarTextBinding': <String, dynamic>{
          r'$state': 'session.user.initials',
          'fallback': 'P',
        },
        'appearance': <String, dynamic>{
          'cardPadding': 20,
          'cardBorderRadius': 18,
          'avatarSize': 64,
          'avatarFontSize': 22,
          'avatarFontWeight': 800,
          'avatarGradientStart': '#6d28d9',
          'avatarGradientEnd': '#6d28d9',
          'avatarTextColor': '#ffffff',
          'nameFontSize': 20,
          'nameFontWeight': 800,
          'emailFontSize': 13,
          'metaFontSize': 12,
        },
      },
      'profile-menu': <String, dynamic>{
        'id': 'profile-menu',
        'type': 'profileMenu',
        'appearance': <String, dynamic>{
          'listGap': 10,
          'rowMinHeight': 56,
          'rowPaddingVertical': 14,
          'rowPaddingHorizontal': 14,
          'rowBorderRadius': 14,
          'iconBoxSize': 36,
          'iconBoxBorderRadius': 10,
          'iconSize': 16,
          'rowTitleFontSize': 14,
          'rowTitleFontWeight': 700,
          'rowSubtitleFontSize': 11,
          'rowSubtitleFontWeight': 500,
          'chevronSize': 12,
        },
        'items': <dynamic>[
          <String, dynamic>{
            'iconToken': 'profile',
            'label': <String, dynamic>{r'$i18n': 'profile.edit'},
            'subtitle': <String, dynamic>{r'$i18n': 'profile.editSubtitle'},
          },
          <String, dynamic>{
            'iconToken': 'alerts',
            'label': <String, dynamic>{r'$i18n': 'profile.notifications'},
            'subtitle': <String, dynamic>{
              r'$i18n': 'profile.notificationsSubtitle',
            },
          },
          <String, dynamic>{
            'iconToken': 'language',
            'label': <String, dynamic>{r'$i18n': 'profile.language'},
            'subtitle': 'English (India)',
          },
          <String, dynamic>{
            'iconToken': 'appearance',
            'label': <String, dynamic>{r'$i18n': 'profile.appearance'},
            'subtitle': 'Light mode',
          },
          <String, dynamic>{
            'iconToken': 'shield',
            'label': <String, dynamic>{r'$i18n': 'profile.privacy'},
            'subtitle': <String, dynamic>{r'$i18n': 'profile.privacySubtitle'},
          },
        ],
      },
      'profile-logout-button': <String, dynamic>{
        'id': 'profile-logout-button',
        'type': 'actionButton',
        'label': <String, dynamic>{r'$i18n': 'profile.logout'},
        'iconToken': 'logout',
        'actionId': 'logout',
        'appearance': <String, dynamic>{
          'minHeight': 48,
          'borderRadius': 14,
          'backgroundColor': '#111827',
          'textColor': '#ffffff',
        },
      },
    },
  };
}
