import 'package:efactor_sdui/sdui/terminal_console_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Schema values used by the backend for the WEB terminal look. The tests only
// pass them in; the helper itself holds no colours or symbols.
const _key = Color(0xFFE5E7EB);
const _value = Color(0xFF5EEAD4);
const _prompt = Color(0xFFFACC15);

TerminalConsoleStyle _style({String prompt = '>'}) => TerminalConsoleStyle(
      prompt: prompt,
      keyStyle: const TextStyle(color: _key),
      valueStyle: const TextStyle(color: _value),
      promptStyle: const TextStyle(color: _prompt),
    );

List<TextSpan> _visible(List<InlineSpan> spans) => spans
    .whereType<TextSpan>()
    .where((span) => span.text != '\n')
    .toList();

void main() {
  group('splitTerminalLine', () {
    test('parts join back to the exact line', () {
      for (final line in [
        '> power=off',
        '>   speed=3',
        '  > mode=auto',
        'power=off',
        'no equals sign',
        '> ',
        '',
        'a=b=c',
      ]) {
        final parts = splitTerminalLine(line, '>');
        expect('${parts.prompt}${parts.key}${parts.value}', line,
            reason: line);
      }
    });

    test('prompt, key and value are split at the first "="', () {
      final parts = splitTerminalLine('> a=b=c', '>');
      expect(parts.prompt, '> ');
      expect(parts.key, 'a=');
      expect(parts.value, 'b=c');
    });

    test('no prompt published: nothing is treated as a prompt', () {
      final parts = splitTerminalLine('> power=off', '');
      expect(parts.prompt, '');
      expect(parts.key, '> power=');
      expect(parts.value, 'off');
    });
  });

  group('terminalConsoleSpans', () {
    test('addPrompt puts one prompt on every line', () {
      final spans = terminalConsoleSpans(
        'power=off\n> speed=3',
        _style(),
        addPrompt: true,
      );
      final visible = _visible(spans);
      expect(visible.map((s) => s.text).toList(), [
        '> ', 'power=', 'off',
        '> ', 'speed=', '3',
      ]);
      expect(visible[0].style!.color, _prompt);
      expect(visible[1].style!.color, _key);
      expect(visible[2].style!.color, _value);
    });

    test('without addPrompt the text is kept exactly', () {
      const text = '> power=off\nplain line\n';
      final spans = terminalConsoleSpans(text, _style());
      final joined = spans.whereType<TextSpan>().map((s) => s.text).join();
      expect(joined, text);
    });
  });

  group('TerminalTextEditingController', () {
    testWidgets('paints prompt, key and value with schema colours',
        (tester) async {
      final controller = TerminalTextEditingController(
        text: '> power=off\n> speed=3',
        prompt: '>',
        promptColor: _prompt,
        valueColor: _value,
      );
      late TextSpan span;
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (context) {
          span = controller.buildTextSpan(
            context: context,
            style: const TextStyle(color: _key),
            withComposing: false,
          );
          return const SizedBox();
        }),
      ));
      // The visible text never changes, so the cursor stays in place.
      expect(span.toPlainText(), controller.text);
      final visible = _visible(span.children!);
      expect(visible.map((s) => s.text).toList(), [
        '> ', 'power=', 'off',
        '> ', 'speed=', '3',
      ]);
      expect(visible[0].style!.color, _prompt);
      expect(visible[1].style!.color, _key);
      expect(visible[2].style!.color, _value);
      controller.dispose();
    });

    testWidgets('no promptColor: the prompt uses the key colour',
        (tester) async {
      final controller = TerminalTextEditingController(
        text: '> power=off',
        prompt: '>',
        valueColor: _value,
      );
      late TextSpan span;
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (context) {
          span = controller.buildTextSpan(
            context: context,
            style: const TextStyle(color: _key),
            withComposing: false,
          );
          return const SizedBox();
        }),
      ));
      final visible = _visible(span.children!);
      expect(visible[0].style!.color, _key);
      expect(visible[2].style!.color, _value);
      controller.dispose();
    });
  });
}
