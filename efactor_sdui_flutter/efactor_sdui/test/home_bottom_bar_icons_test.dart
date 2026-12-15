import 'package:efactor_sdui/home_sdui/home_icon_resolver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

/// Bottom-bar icons, using the iconRegistry entries the live Home schema sends.
void main() {
  Map<String, dynamic> entry(String name) => <String, dynamic>{
        'flutter': <String, dynamic>{
          'pack': 'font_awesome_flutter',
          'name': name,
        },
      };

  late HomeIconResolver icons;

  setUp(() {
    icons = HomeIconResolver(<String, dynamic>{
      'iconRegistry': <String, dynamic>{
        'home': entry('house'),
        'devices': entry('tableCellsLarge'),
        'layers': entry('layers'),
        'grid': entry('borderAll'),
        'profile': entry('userPen'),
        // What the backend is asked to send for IoT and Profile.
        'nav-iot': entry('tableCells'),
        'nav-profile': entry('user'),
      },
    });
  });

  test('Home is solid in the bar and unchanged elsewhere', () {
    expect(icons.resolveSolid('home'), FontAwesomeIcons.solidHouse);
    expect(icons.resolve('home'), FontAwesomeIcons.house);
  });

  test('Explore draws layers, not the cube fallback', () {
    expect(icons.resolveSolid('layers'), FontAwesomeIcons.layerGroup);
    expect(icons.resolve('fa-layer-group'), FontAwesomeIcons.layerGroup);
  });

  test('other icons still follow the schema', () {
    expect(icons.resolveSolid('devices'), FontAwesomeIcons.tableCellsLarge);
    expect(icons.resolveSolid('grid'), FontAwesomeIcons.borderAll);
    expect(icons.resolveSolid('profile'), FontAwesomeIcons.userPen);
    expect(icons.resolve('not-an-icon'), FontAwesomeIcons.cube);
  });

  test('backend icons requested for IoT and Profile match web', () {
    expect(icons.resolveSolid('nav-iot'), FontAwesomeIcons.tableCells);
    expect(icons.resolveSolid('nav-profile'), FontAwesomeIcons.solidUser);
  });
}
