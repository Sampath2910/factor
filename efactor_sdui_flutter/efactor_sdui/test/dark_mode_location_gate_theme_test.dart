import 'package:efactor_sdui/core/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  testWidgets(
      'AppTheme.dark with GoogleFonts base textTheme keeps white readable text in System Default + Dark Mode',
      (WidgetTester tester) async {
    final lightTheme = AppTheme.light.copyWith(
      textTheme: GoogleFonts.getTextTheme('Poppins', AppTheme.light.textTheme),
    );
    final darkTheme = AppTheme.dark.copyWith(
      textTheme: GoogleFonts.getTextTheme('Poppins', AppTheme.dark.textTheme),
    );

    TextStyle? headlineStyle;
    TextStyle? bodyStyle;
    Color? scaffoldBg;
    Color? cardBg;

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(platformBrightness: Brightness.dark),
        child: MaterialApp(
          theme: lightTheme,
          darkTheme: darkTheme,
          themeMode: ThemeMode.system,
          home: Builder(
            builder: (BuildContext context) {
              headlineStyle = Theme.of(context).textTheme.headlineSmall;
              bodyStyle = Theme.of(context).textTheme.bodyLarge;
              scaffoldBg = Theme.of(context).scaffoldBackgroundColor;
              cardBg = Theme.of(context).colorScheme.surface;
              return const Scaffold(
                body: Card(
                  child: Text('Turn on device location'),
                ),
              );
            },
          ),
        ),
      ),
    );

    expect(scaffoldBg, const Color(0xFF07131F));
    expect(cardBg, const Color(0xFF0F172A));
    expect(headlineStyle?.color?.computeLuminance(), greaterThan(0.8));
    expect(bodyStyle?.color?.computeLuminance(), greaterThan(0.8));
  });

  testWidgets(
      'AppTheme.light with GoogleFonts base textTheme keeps dark readable text in Light Mode',
      (WidgetTester tester) async {
    final lightTheme = AppTheme.light.copyWith(
      textTheme: GoogleFonts.getTextTheme('Poppins', AppTheme.light.textTheme),
    );
    final darkTheme = AppTheme.dark.copyWith(
      textTheme: GoogleFonts.getTextTheme('Poppins', AppTheme.dark.textTheme),
    );

    TextStyle? headlineStyle;
    Color? scaffoldBg;

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(platformBrightness: Brightness.light),
        child: MaterialApp(
          theme: lightTheme,
          darkTheme: darkTheme,
          themeMode: ThemeMode.system,
          home: Builder(
            builder: (BuildContext context) {
              headlineStyle = Theme.of(context).textTheme.headlineSmall;
              scaffoldBg = Theme.of(context).scaffoldBackgroundColor;
              return const Scaffold(
                body: Card(
                  child: Text('Turn on device location'),
                ),
              );
            },
          ),
        ),
      ),
    );

    expect(scaffoldBg, const Color(0xFFF8FAFC));
    expect(headlineStyle?.color?.computeLuminance(), lessThan(0.2));
  });
}
