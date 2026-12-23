import 'package:flutter/material.dart';

/// Colours for a WEB-style terminal console (`variant: "terminal"`).
///
/// Every value comes from the schema (component.props): `textColor` for the
/// keys, `valueColor` for the values, `promptColor` for the prompt (falls back
/// to the key colour) and `promptSymbol` for the prompt text. Nothing here is
/// a Flutter-chosen colour or symbol.
class TerminalConsoleStyle {
  const TerminalConsoleStyle({
    required this.prompt,
    required this.keyStyle,
    required this.valueStyle,
    required this.promptStyle,
  });

  final String prompt;
  final TextStyle keyStyle;
  final TextStyle valueStyle;
  final TextStyle promptStyle;
}

/// One console line split into prompt / key / value parts.
///
/// The three parts joined give back exactly [line], so the result can be
/// used inside an editable text field without moving the cursor.
({String prompt, String key, String value}) splitTerminalLine(
  String line,
  String prompt,
) {
  var promptPart = '';
  var rest = line;
  if (prompt.isNotEmpty) {
    final leading = line.length - line.trimLeft().length;
    if (line.startsWith(prompt, leading)) {
      var end = leading + prompt.length;
      while (end < line.length && line[end] == ' ') {
        end++;
      }
      promptPart = line.substring(0, end);
      rest = line.substring(end);
    }
  }
  final at = rest.indexOf('=');
  if (at <= 0) return (prompt: promptPart, key: rest, value: '');
  return (
    prompt: promptPart,
    key: rest.substring(0, at + 1),
    value: rest.substring(at + 1),
  );
}

/// Coloured spans for [text] (one `name=value` per line).
///
/// With [addPrompt], a line that does not already start with the prompt gets
/// `prompt + " "` in front of it, so every line shows exactly one prompt.
/// Without it the text is kept exactly as it is.
List<InlineSpan> terminalConsoleSpans(
  String text,
  TerminalConsoleStyle style, {
  bool addPrompt = false,
}) {
  final spans = <InlineSpan>[];
  final lines = text.split('\n');
  for (var i = 0; i < lines.length; i++) {
    if (i > 0) spans.add(TextSpan(text: '\n', style: style.keyStyle));
    var line = lines[i];
    if (addPrompt && style.prompt.isNotEmpty && line.trim().isNotEmpty) {
      final parts = splitTerminalLine(line, style.prompt);
      if (parts.prompt.isEmpty) {
        line = '${style.prompt} ${line.trimLeft()}';
      }
    }
    final parts = splitTerminalLine(line, style.prompt);
    if (parts.prompt.isNotEmpty) {
      spans.add(TextSpan(text: parts.prompt, style: style.promptStyle));
    }
    if (parts.key.isNotEmpty) {
      spans.add(TextSpan(text: parts.key, style: style.keyStyle));
    }
    if (parts.value.isNotEmpty) {
      spans.add(TextSpan(text: parts.value, style: style.valueStyle));
    }
  }
  return spans;
}

/// Text controller that paints a terminal text field with the schema's
/// prompt / key / value colours. The text itself is never changed.
class TerminalTextEditingController extends TextEditingController {
  TerminalTextEditingController({
    super.text,
    required this.prompt,
    this.promptColor,
    this.keyColor,
    required this.valueColor,
  });

  String prompt;
  Color? promptColor;
  Color? keyColor;
  Color valueColor;

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    if (value.composing.isValid && withComposing) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    final base = style ?? const TextStyle();
    final keyStyle = keyColor == null ? base : base.copyWith(color: keyColor);
    return TextSpan(
      style: base,
      children: terminalConsoleSpans(
        text,
        TerminalConsoleStyle(
          prompt: prompt,
          keyStyle: keyStyle,
          valueStyle: base.copyWith(color: valueColor),
          promptStyle: promptColor == null
              ? keyStyle
              : base.copyWith(color: promptColor),
        ),
      ),
    );
  }
}
