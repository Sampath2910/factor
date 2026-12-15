import 'dart:math' as math;
import 'dart:typed_data';

/// Result of converting a schema control + runtime value into the final
/// hexadecimal payload expected by the eFactor device transport.
class DeviceFrameBuildResult {
  const DeviceFrameBuildResult._({
    required this.ok,
    this.frameHex,
    this.protocolValue,
    this.numericValue,
    this.error,
  });

  const DeviceFrameBuildResult.success({
    required String frameHex,
    required dynamic protocolValue,
    required double numericValue,
  }) : this._(
          ok: true,
          frameHex: frameHex,
          protocolValue: protocolValue,
          numericValue: numericValue,
        );

  const DeviceFrameBuildResult.failure(String error)
      : this._(ok: false, error: error);

  final bool ok;
  final String? frameHex;
  final dynamic protocolValue;
  final double? numericValue;
  final String? error;
}

/// Schema-only frame compiler.
///
/// No model, node, parameter, command, function-code or ON/OFF values live in
/// this class. Every byte comes from `control.deviceFrame`, `protocolMeta`, or
/// the runtime value mapping declared by the control itself.
class DeviceFrameBuilder {
  const DeviceFrameBuilder._();

  /// Resolves only the schema-declared UI -> protocol mapping. Useful for
  /// diagnostics even when another required frame byte is missing.
  static dynamic resolveProtocolValue(
    Map<String, dynamic> control,
    dynamic runtimeValue,
  ) =>
      _protocolValueFromControl(control, runtimeValue);

  static DeviceFrameBuildResult build({
    required Map<String, dynamic> control,
    required dynamic runtimeValue,
    Map<int, String>? settingHex,
    int? ownFieldIndex,
  }) {
    final controlId = control['id']?.toString() ?? '<unknown>';
    final frame = Map<String, dynamic>.from(
      control['deviceFrame'] as Map? ??
          control['protocolMeta']?['frame'] as Map? ??
          const <String, dynamic>{},
    );
    final commands = <Map<String, dynamic>>[];
    final schemaIndexes = <int>[];
    final rawCommands = frame['commands'] as List? ?? const <dynamic>[];
    for (var index = 0; index < rawCommands.length; index++) {
      final raw = rawCommands[index];
      if (raw is! Map) continue;
      final field = Map<String, dynamic>.from(raw);
      if (!_isPayloadSlot(field)) continue;
      commands.add(field);
      schemaIndexes.add(index);
    }
    if (commands.isEmpty) {
      return DeviceFrameBuildResult.failure(
        'controls[id="$controlId"].deviceFrame.commands is empty; '
        'a physical command frame cannot be built.',
      );
    }

    final protocolMeta = Map<String, dynamic>.from(
      control['protocolMeta'] as Map? ?? const <String, dynamic>{},
    );

    var frameSize = 0;
    for (var index = 0; index < commands.length; index++) {
      final field = commands[index];
      final start = _positiveInt(field['byte_start_position'] ??
          field['start_byte'] ??
          field['byte_start'] ??
          field['start_position']);
      final count = _positiveInt(field['no_of_bytes'] ??
          field['number_of_bytes'] ??
          field['bytes_count'] ??
          field['byte_count'] ??
          field['length']);
      if (start == null || count == null) {
        return DeviceFrameBuildResult.failure(
          'controls[id="$controlId"].deviceFrame.commands[$index] must '
          'declare positive byte_start_position and no_of_bytes.',
        );
      }
      frameSize = math.max(frameSize, start + count - 1);
    }

    final bytes = List<int?>.filled(frameSize, null);
    dynamic mappedProtocolValue;
    double? mappedNumericValue;

    for (var index = 0; index < commands.length; index++) {
      final field = commands[index];
      final start = _positiveInt(field['byte_start_position'] ??
          field['start_byte'] ??
          field['byte_start'] ??
          field['start_position'])!;
      final count = _positiveInt(field['no_of_bytes'] ??
          field['number_of_bytes'] ??
          field['bytes_count'] ??
          field['byte_count'] ??
          field['length'])!;
      final name = (field['default_name'] ?? field['Field_description'])
          ?.toString()
          .trim();
      final normalizedName = name?.toLowerCase() ?? '';

      dynamic rawValue = field['value'];
      if (_isBlank(rawValue)) {
        if (_looksLikeCommandId(normalizedName)) {
          rawValue = protocolMeta['command_id'] ??
              protocolMeta['commandId'] ??
              protocolMeta['CommandId'] ??
              control['command_id'] ??
              control['commandId'];
        } else if (_looksLikeFunctionCode(normalizedName)) {
          rawValue = protocolMeta['function_code'] ??
              protocolMeta['functionCode'] ??
              protocolMeta['FunctionCode'] ??
              control['function_code'] ??
              control['functionCode'];
        } else if (_looksLikeActionId(normalizedName)) {
          rawValue = protocolMeta['action_id'] ??
              protocolMeta['actionId'] ??
              protocolMeta['ActionId'] ??
              control['action_id'] ??
              control['actionId'];
        } else if (_looksLikeTerminator(normalizedName)) {
          rawValue = protocolMeta['terminator'] ??
              protocolMeta['end_byte'] ??
              control['terminator'];
        }
        rawValue ??= field['default'] ??
            field['default_value'] ??
            field['initial_value'];
      }

      final schemaIndex = schemaIndexes[index];
      final _MappedValue mapping;
      if (settingHex == null) {
        mapping = _mapRuntimeValue(
          control: control,
          field: field,
          runtimeValue: runtimeValue,
        );
      } else {
        // Several settings share this frame: each field takes only its own
        // value, and fields without one keep the byte the schema declares.
        final own = settingHex[schemaIndex];
        if (own != null) rawValue = own;
        mapping = own != null && schemaIndex == ownFieldIndex
            ? _MappedValue(true, own)
            : const _MappedValue(false, null);
      }
      if (mapping.matched) {
        rawValue = mapping.value;
        mappedProtocolValue ??= mapping.value;
        mappedNumericValue ??= _numericTransportValue(
          runtimeValue,
          protocolValue: mapping.value,
        );
      } else if (settingHex == null &&
          !_looksLikeCommandId(normalizedName) &&
          !_looksLikeFunctionCode(normalizedName) &&
          !_looksLikeActionId(normalizedName) &&
          !_looksLikeTerminator(normalizedName)) {
        mappedProtocolValue ??= rawValue;
        mappedNumericValue ??= _numericTransportValue(
          runtimeValue,
          protocolValue: rawValue,
        );
      }

      if (_isBlank(rawValue)) {
        final path =
            'controls[id="$controlId"].deviceFrame.commands[$index].value';
        final metaHint = _looksLikeCommandId(normalizedName)
            ? ' (protocolMeta.command_id is also blank)'
            : _looksLikeFunctionCode(normalizedName)
                ? ' (protocolMeta.function_code is also blank)'
                : '';
        return DeviceFrameBuildResult.failure(
          '$path is blank$metaHint. Flutter cannot infer protocol bytes.',
        );
      }

      final encoded = _encodeExplicitProtocolBytes(rawValue, byteCount: count);
      if (encoded == null) {
        return DeviceFrameBuildResult.failure(
          'controls[id="$controlId"].deviceFrame.commands[$index].value '
          'cannot be encoded safely as exactly $count protocol byte(s): '
          '"$rawValue". Supply an explicit hexadecimal value/mapping in the '
          'schema; Flutter will not invent encoding or endianness.',
        );
      }

      for (var offset = 0; offset < encoded.length; offset++) {
        final target = start - 1 + offset;
        if (bytes[target] != null) {
          return DeviceFrameBuildResult.failure(
            'controls[id="$controlId"].deviceFrame.commands[$index] overlaps '
            'another field at byte position ${target + 1}.',
          );
        }
        bytes[target] = encoded[offset];
      }
    }

    final firstGap = bytes.indexWhere((byte) => byte == null);
    if (firstGap >= 0) {
      return DeviceFrameBuildResult.failure(
        'controls[id="$controlId"].deviceFrame.commands leaves byte position '
        '${firstGap + 1} undefined. Flutter cannot fill unspecified frame bytes.',
      );
    }

    mappedProtocolValue ??= _protocolValueFromControl(control, runtimeValue);
    mappedNumericValue ??= _numericTransportValue(
      runtimeValue,
      protocolValue: mappedProtocolValue,
    );
    mappedNumericValue ??= 1.0;

    final frameHex = bytes
        .cast<int>()
        .map((byte) => byte.toRadixString(16).padLeft(2, '0').toUpperCase())
        .join();

    return DeviceFrameBuildResult.success(
      frameHex: frameHex,
      protocolValue: mappedProtocolValue ?? runtimeValue,
      numericValue: mappedNumericValue,
    );
  }

  static bool _isPayloadSlot(Map<String, dynamic> field) =>
      !_isEmptyCommandSlot(field) &&
      !_isNonPayloadTriggerSlot(field) &&
      !_isZeroWidthPayloadSlot(field);

  /// True when [field] carries a value the user can set, as opposed to fixed
  /// frame structure (CommandId, Terminator, `ui_type: None`) or a button.
  static bool isSettingField(Map<String, dynamic> field) {
    if (!_isPayloadSlot(field)) return false;
    if (_positiveInt(field['byte_start_position']) == null ||
        _positiveInt(field['no_of_bytes']) == null) {
      return false;
    }
    final name = (field['default_name'] ?? field['Field_description'])
            ?.toString()
            .trim()
            .toLowerCase() ??
        '';
    if (_looksLikeCommandId(name) ||
        _looksLikeFunctionCode(name) ||
        _looksLikeActionId(name) ||
        _looksLikeTerminator(name)) {
      return false;
    }
    final uiType = field['ui_type']?.toString().trim().toLowerCase() ?? '';
    return uiType.isNotEmpty &&
        uiType != 'none' &&
        uiType != 'button' &&
        !uiType.contains('trigger');
  }

  /// True when one frame carries two or more settings, so a value must go to
  /// its own field only. Bit-packed frames are excluded.
  static bool hasMultipleSettings(List<dynamic> commands) {
    var count = 0;
    for (final raw in commands.whereType<Map>()) {
      final field = Map<String, dynamic>.from(raw);
      final level = field['field_level']?.toString().trim().toLowerCase() ?? '';
      if (level.isNotEmpty && level != 'bytewise') return false;
      if (isSettingField(field)) count++;
    }
    return count > 1;
  }

  static final RegExp _plainNumber = RegExp(r'^[+-]?\d+(\.\d+)?$');

  static bool _isFloatField(Map<String, dynamic> field) {
    final type = field['data_type']?.toString().trim().toLowerCase() ?? '';
    return type.startsWith('float') || type == 'double';
  }

  /// Protocol hex of one setting, following the field's own `data_type`,
  /// `no_of_bytes` and the control's options. Null when [value] is not valid
  /// for the field; nothing is rounded, truncated or guessed.
  static String? encodeSetting({
    required Map<String, dynamic> control,
    required Map<String, dynamic> field,
    required dynamic value,
  }) {
    final byteCount = _positiveInt(field['no_of_bytes']);
    if (byteCount == null || _isBlank(value)) return null;

    if (!_takesNumber(control)) {
      final mapped = _optionProtocolValue(control, field, value);
      return _isBlank(mapped)
          ? null
          : _explicitProtocolHex(mapped, byteCount: byteCount);
    }

    if (value is! num && value is! String) return null;
    final text = value.toString().trim();
    final number =
        value is num ? value : (_plainNumber.hasMatch(text) ? num.parse(text) : null);
    if (number == null || !number.isFinite) return null;

    if (_isFloatField(field)) {
      final data = ByteData(byteCount == 8 ? 8 : 4);
      if (byteCount == 4) {
        data.setFloat32(0, number.toDouble());
        if (!data.getFloat32(0).isFinite) return null;
      } else if (byteCount == 8) {
        data.setFloat64(0, number.toDouble());
      } else {
        return null;
      }
      return data.buffer
          .asUint8List()
          .map((byte) => byte.toRadixString(16).padLeft(2, '0').toUpperCase())
          .join();
    }

    final type = field['data_type']?.toString().trim().toLowerCase() ?? '';
    if (type.isNotEmpty && !type.contains('int')) return null;
    final isSlider =
        control['componentType']?.toString().trim().toLowerCase() == 'slider';
    final whole = isSlider ? number.round() : number.toInt();
    if (!isSlider && whole != number) return null;
    final signed = type.contains('int') && !type.startsWith('u');
    final range = BigInt.one << (byteCount * 8);
    final big = BigInt.from(whole);
    final low = signed ? -(range >> 1) : BigInt.zero;
    final high = (signed ? range >> 1 : range) - BigInt.one;
    if (big < low || big > high) return null;
    return (big.isNegative ? big + range : big)
        .toRadixString(16)
        .padLeft(byteCount * 2, '0')
        .toUpperCase();
  }

  /// The bytes the schema already publishes in `field.value`, when they are a
  /// complete hexadecimal value (and a known option for a choice control).
  static String? declaredSettingHex({
    required Map<String, dynamic>? control,
    required Map<String, dynamic> field,
  }) {
    final byteCount = _positiveInt(field['no_of_bytes']);
    final text = field['value']?.toString().trim().toUpperCase() ?? '';
    if (byteCount == null ||
        text.length != byteCount * 2 ||
        !RegExp(r'^[0-9A-F]+$').hasMatch(text)) {
      return null;
    }
    if (control != null &&
        !_takesNumber(control) &&
        _isBlank(_optionProtocolValue(control, field, text))) {
      return null;
    }
    return text;
  }

  /// Reads protocol bytes back as the number they stand for.
  static num? decodeSettingNumber(Map<String, dynamic> field, String hex) {
    final bits = BigInt.tryParse(hex, radix: 16);
    if (bits == null) return null;
    if (_isFloatField(field)) {
      if (hex.length != 8) return null;
      return (ByteData(4)..setUint32(0, bits.toInt())).getFloat32(0);
    }
    return bits.bitLength > 52 ? null : bits.toInt();
  }

  static bool _takesNumber(Map<String, dynamic> control) {
    final type =
        control['componentType']?.toString().trim().toLowerCase() ?? '';
    return type == 'slider' || type == 'textfield';
  }

  static dynamic _optionProtocolValue(
    Map<String, dynamic> control,
    Map<String, dynamic> field,
    dynamic value,
  ) {
    final labels = _bracketTokens(field['asperui']);
    final values = _bracketTokens(field['asperui_values']);
    if (labels.isNotEmpty && labels.length == values.length) {
      for (final candidates in <List<String>>[values, labels]) {
        final index = candidates.indexWhere(
          (candidate) => _sameChoice(candidate, value),
        );
        if (index >= 0) return values[index];
      }
      if (value is bool && values.length == 2) {
        var onIndex = labels.indexWhere(_isOnLabel);
        if (onIndex < 0) onIndex = 1;
        return values[value ? onIndex : 1 - onIndex];
      }
    }
    final options = control['options'];
    if (options is List) {
      for (final item in options.whereType<Map>()) {
        if (_sameChoice(item['value'], value) ||
            _sameChoice(item['runtimeValue'], value) ||
            _sameChoice(item['label'], value)) {
          return item['value'];
        }
      }
    }
    return null;
  }

  /// Text match only: protocol values such as `0000FF` are not decimals.
  static bool _sameChoice(dynamic a, dynamic b) =>
      a != null &&
      b != null &&
      a.toString().trim().toLowerCase() == b.toString().trim().toLowerCase();

  static _MappedValue _mapRuntimeValue({
    required Map<String, dynamic> control,
    required Map<String, dynamic> field,
    required dynamic runtimeValue,
  }) {
    final labels = _bracketTokens(field['asperui']);
    final values = _bracketTokens(field['asperui_values']);
    if (labels.isNotEmpty && labels.length == values.length) {
      final index = labels.indexWhere(
        (label) => _schemaValuesEquivalent(label, runtimeValue),
      );
      if (index >= 0) return _MappedValue(true, values[index]);
      // Runtime may already be the protocol byte (for example "08") rather
      // than the UI label ("0" / "1"). Reuse that mapping instead of the
      // stale static field.value snapshot.
      final protocolIndex = values.indexWhere(
        (value) => _schemaValuesEquivalent(value, runtimeValue),
      );
      if (protocolIndex >= 0) return _MappedValue(true, values[protocolIndex]);
      // Boolean toggle whose asperui labels aren't literally "true"/"false"
      // (e.g. off/on, disable/enable). Map by the two-state map's ON entry,
      // detected semantically, falling back to the conventional ON=index 1.
      if (runtimeValue is bool && values.length == 2) {
        var onIndex = labels.indexWhere((l) => _isOnLabel(l));
        if (onIndex < 0) onIndex = 1;
        return _MappedValue(true, values[runtimeValue ? onIndex : 1 - onIndex]);
      }
    }

    final fieldName = (field['default_name'] ?? field['Field_description'])
            ?.toString()
            .trim()
            .toLowerCase() ??
        '';
    final normalizedFieldName = fieldName.replaceAll(RegExp(r'[^a-z0-9]'), '');

    // Control-level mappings describe the runtime Data/Trigger value. They
    // must never replace fixed frame structure such as CommandId, Function
    // Code, ActionId or Terminator.
    if (_looksLikeCommandId(normalizedFieldName) ||
        _looksLikeFunctionCode(normalizedFieldName) ||
        _looksLikeActionId(normalizedFieldName) ||
        _looksLikeTerminator(normalizedFieldName)) {
      return const _MappedValue(false, null);
    }

    final options = control['options'];
    if (options is List) {
      for (final item in options.whereType<Map>()) {
        final label = item['label'];
        final optionRuntime = item['runtimeValue'];
        final optionValue = item['value'];
        if (_schemaValuesEquivalent(optionRuntime, runtimeValue) ||
            _schemaValuesEquivalent(label, runtimeValue) ||
            _schemaValuesEquivalent(optionValue, runtimeValue)) {
          if (!_isBlank(optionValue)) return _MappedValue(true, optionValue);
        }
      }
    }

    final byteCount = _positiveInt(field['no_of_bytes']) ?? 1;
    if (_isLiveSliderField(field, control)) {
      final encoded = _unsignedIntProtocolHex(runtimeValue, byteCount);
      if (encoded != null) return _MappedValue(true, encoded);
    }

    final runtimeHex = _explicitProtocolHex(runtimeValue, byteCount: byteCount);
    if (runtimeHex != null) return _MappedValue(true, runtimeHex);

    final numericHex = _unsignedIntProtocolHex(runtimeValue, byteCount);
    if (numericHex != null) return _MappedValue(true, numericHex);

    if (_isTriggerField(field, control) && values.isNotEmpty) {
      final unique = values.toSet();
      if (unique.length == 1 && !_isBlank(unique.first)) {
        return _MappedValue(true, unique.first);
      }
    }

    return const _MappedValue(false, null);
  }

  static dynamic _protocolValueFromControl(
    Map<String, dynamic> control,
    dynamic runtimeValue,
  ) {
    final meta = Map<String, dynamic>.from(
      control['protocolMeta'] as Map? ?? const <String, dynamic>{},
    );
    final labels = _bracketTokens(meta['items']);
    final values = _bracketTokens(meta['item_values']);
    if (labels.isNotEmpty && labels.length == values.length) {
      final index = labels.indexWhere(
        (label) => _schemaValuesEquivalent(label, runtimeValue),
      );
      if (index >= 0) return values[index];
      final protocolIndex = values.indexWhere(
        (value) => _schemaValuesEquivalent(value, runtimeValue),
      );
      if (protocolIndex >= 0) return values[protocolIndex];
    }

    final options = control['options'];
    if (options is List) {
      for (final item in options.whereType<Map>()) {
        if (_schemaValuesEquivalent(item['label'], runtimeValue) ||
            _schemaValuesEquivalent(item['runtimeValue'], runtimeValue) ||
            _schemaValuesEquivalent(item['value'], runtimeValue)) {
          return item['value'];
        }
      }
    }

    final commands = (control['deviceFrame']?['commands'] as List?) ??
        (meta['frame'] is Map ? (meta['frame'] as Map)['commands'] as List? : null);
    if (commands is List) {
      for (final raw in commands.whereType<Map>()) {
        final mapping = _mapRuntimeValue(
          control: control,
          field: Map<String, dynamic>.from(raw),
          runtimeValue: runtimeValue,
        );
        if (mapping.matched) return mapping.value;
      }
    }
    return null;
  }

  static List<String> _bracketTokens(dynamic raw) {
    final output = <String>[];
    void collect(dynamic value) {
      if (value is List) {
        for (final item in value) {
          collect(item);
        }
        return;
      }
      if (value == null) return;
      final text = value.toString().trim();
      if (text.isEmpty || text == '[]') return;
      final matches = RegExp(r'\[([^\]]*)\]').allMatches(text).toList();
      if (matches.isNotEmpty) {
        var addedAny = false;
        for (final match in matches) {
          final token = match.group(1)?.trim() ?? '';
          if (token.isNotEmpty && token != '[]') {
            output.add(token);
            addedAny = true;
          }
        }
        if (addedAny) return;
      }
      if (text != '[]') {
        output.add(text);
      }
    }

    collect(raw);
    return output;
  }

  static bool _schemaValuesEquivalent(dynamic a, dynamic b) {
    if (a == b) return true;
    final left = a?.toString().trim().toLowerCase();
    final right = b?.toString().trim().toLowerCase();
    if (left == right) return true;
    if (b is bool) return left == (b ? 'true' : 'false');
    if (a is bool) return right == (a ? 'true' : 'false');
    final leftNum = _asComparableNumber(a);
    final rightNum = _asComparableNumber(b);
    return leftNum != null && rightNum != null && leftNum == rightNum;
  }

  static double? _asComparableNumber(dynamic value) {
    if (value is num) return value.toDouble();
    final text = value?.toString().trim() ?? '';
    if (text.isEmpty) return null;
    return double.tryParse(text);
  }

  static bool _isLiveSliderField(
    Map<String, dynamic> field,
    Map<String, dynamic> control,
  ) {
    final uiType = field['ui_type']?.toString().trim().toLowerCase() ?? '';
    if (uiType == 'slider') return true;
    final component =
        (control['componentType'] ?? control['controlType'] ?? control['valueType'])
            ?.toString()
            .trim()
            .toLowerCase() ??
        '';
    return component == 'slider';
  }

  static bool _isTriggerField(
    Map<String, dynamic> field,
    Map<String, dynamic> control,
  ) {
    final uiType = field['ui_type']?.toString().trim().toLowerCase() ?? '';
    final controlType =
        (control['valueType'] ?? control['componentType'] ?? control['variant'])
            ?.toString()
            .trim()
            .toLowerCase() ??
        '';
    return uiType == 'trigger' ||
        controlType == 'trigger' ||
        controlType == 'elevatedbutton';
  }

  static String? _unsignedIntProtocolHex(dynamic runtimeValue, int byteCount) {
    final number = _asComparableNumber(runtimeValue);
    if (number == null || !number.isFinite) return null;
    final value = number.round();
    final max = (1 << (byteCount * 8)) - 1;
    if (value < 0 || value > max) return null;
    return value.toRadixString(16).padLeft(byteCount * 2, '0').toUpperCase();
  }

  static String? _explicitProtocolHex(
    dynamic raw, {
    required int byteCount,
  }) {
    final encoded = _encodeExplicitProtocolBytes(raw, byteCount: byteCount);
    if (encoded == null) return null;
    return encoded
        .map((byte) => byte.toRadixString(16).padLeft(2, '0').toUpperCase())
        .join();
  }

  static List<int>? _encodeExplicitProtocolBytes(
    dynamic raw, {
    required int byteCount,
  }) {
    if (raw is int) {
      if (raw < 0 || raw >= (BigInt.one << (byteCount * 8)).toInt()) {
        return null;
      }
      return List<int>.generate(
        byteCount,
        (index) => (raw >> ((byteCount - index - 1) * 8)) & 0xFF,
      );
    }

    final text = raw.toString().trim();
    if (text.isEmpty) return null;
    final normalized = text
        .replaceFirst(RegExp(r'^0x', caseSensitive: false), '')
        .replaceAll(RegExp(r'[\s:_-]'), '');
    if (!RegExp(r'^[0-9A-Fa-f]+$').hasMatch(normalized)) return null;
    if (normalized.length > byteCount * 2) return null;
    final padded = normalized.padLeft(byteCount * 2, '0');

    return List<int>.generate(
      byteCount,
      (index) =>
          int.parse(padded.substring(index * 2, index * 2 + 2), radix: 16),
    );
  }

  static double? _numericTransportValue(
    dynamic runtimeValue, {
    dynamic protocolValue,
  }) {
    if (runtimeValue is num) return runtimeValue.toDouble();
    if (runtimeValue is bool) return runtimeValue ? 1.0 : 0.0;
    final text = runtimeValue?.toString().trim().toLowerCase() ?? '';
    if (text == 'on' || text == 'true' || text == 'yes' || text == '01' || text == '1') return 1.0;
    if (text == 'off' || text == 'false' || text == 'no' || text == '00' || text == '0') return 0.0;
    final direct = double.tryParse(runtimeValue?.toString() ?? '');
    if (direct != null) return direct;

    final protocol = protocolValue?.toString().trim() ?? '';
    if (protocol.isEmpty) return null;
    final normalized = protocol.replaceFirst(
      RegExp(r'^0x', caseSensitive: false),
      '',
    );
    if (RegExp(r'^[0-9A-Fa-f]+$').hasMatch(normalized)) {
      return int.tryParse(normalized, radix: 16)?.toDouble();
    }
    return null;
  }

  static bool _isEmptyCommandSlot(Map<String, dynamic> field) {
    final name = (field['default_name'] ?? field['Field_description'])
            ?.toString()
            .trim() ??
        '';
    final value = field['value']?.toString().trim() ?? '';
    final start = _positiveInt(field['byte_start_position']);
    final count = _positiveInt(field['no_of_bytes']);
    return name.isEmpty && value.isEmpty && start == null && count == null;
  }

  /// A field that explicitly declares zero payload bytes (`no_of_bytes == 0`)
  /// contributes nothing to the wire, so it is dropped before layout. The
  /// backend's V2 Get Status frame carries such a trigger/placeholder; skipping
  /// it is the contract both sides agreed on. A blank/absent byte count is
  /// "unknown", not zero, and is left for the layout loop to reject.
  static bool _isZeroWidthPayloadSlot(Map<String, dynamic> field) {
    final raw = field['no_of_bytes'] ??
        field['number_of_bytes'] ??
        field['bytes_count'] ??
        field['byte_count'] ??
        field['length'];
    if (raw == null || (raw is String && raw.trim().isEmpty)) return false;
    final count = raw is num ? raw.toInt() : int.tryParse(raw.toString());
    return count == 0;
  }

  static bool _isNonPayloadTriggerSlot(Map<String, dynamic> field) {
    final desc = (field['Field_description'] ?? field['default_name'] ?? field['type'])
            ?.toString()
            .trim()
            .toLowerCase() ??
        '';
    final type = field['type']?.toString().trim().toLowerCase() ?? '';
    final isTrigger = desc == 'trigger' || type == 'trigger';
    final start = _positiveInt(field['byte_start_position']);
    return isTrigger && (start == null || start <= 0);
  }

  static bool _isBlank(dynamic value) =>
      value == null || (value is String && value.trim().isEmpty);

  static int? _positiveInt(dynamic raw) {
    final value =
        raw is num ? raw.toInt() : int.tryParse(raw?.toString() ?? '');
    return value != null && value > 0 ? value : null;
  }

  static bool _looksLikeCommandId(String name) {
    final clean = name.replaceAll(RegExp(r'[^a-z0-9]'), '');
    return clean == 'commandid' || clean == 'cmdid' || clean == 'command';
  }

  static bool _looksLikeFunctionCode(String name) {
    final clean = name.replaceAll(RegExp(r'[^a-z0-9]'), '');
    return clean == 'functioncode' || clean == 'fncode' || clean == 'function';
  }

  static bool _looksLikeActionId(String name) {
    final clean = name.replaceAll(RegExp(r'[^a-z0-9]'), '');
    return clean == 'actionid' || clean == 'actid' || clean == 'action';
  }

  static bool _looksLikeTerminator(String name) {
    final clean = name.replaceAll(RegExp(r'[^a-z0-9]'), '');
    return clean == 'terminator' || clean == 'endbyte' || clean == 'end';
  }

  /// True when a two-state label names the "ON" state (on/true/enable/…).
  static bool _isOnLabel(String label) {
    const on = {'on', 'true', 'enable', 'enabled', 'yes', '1', 'open',
        'active', 'high', 'start'};
    return on.contains(label.trim().toLowerCase());
  }
}

class _MappedValue {
  const _MappedValue(this.matched, this.value);

  final bool matched;
  final dynamic value;
}
