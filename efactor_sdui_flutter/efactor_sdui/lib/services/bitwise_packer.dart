/// Bitwise packing of several child controls into one parent Data field
/// (e.g. 8 one-bit toggles sharing a 1-byte Data field).
///
/// Schema contract (backend, 30 Dec 2026), all read from the schema; nothing
/// here knows a model, field id, byte position or command byte:
/// - A child control is bitwise when its `protocolMeta` or its action's
///   `input.dataField` says `field_level: bitwise` or `encoding: bitwise_pack`.
/// - Identity: `field_id` / `id`, `parent_field_id`, `start_bit`, `end_bit`
///   (camelCase `startBit` / `endBit` also accepted). `bit_index` is only the
///   child's position in `bits[]` and is never used as the bit position.
/// - The parent is the Data field in the same frame whose `id` is
///   `parent_field_id` (children nested in its `bits[]`, matched by id). Its
///   `value` is the all-OFF starting byte. Nested bits occupy no bytes.
/// - Only 1-byte parents are packed; larger ones are refused (no byte order is
///   published yet, so none is guessed).
class BitwiseChild {
  const BitwiseChild({
    required this.fieldId,
    required this.parentFieldId,
    required this.startBit,
    required this.endBit,
  });

  final String fieldId;
  final String parentFieldId;
  final int startBit;
  final int endBit;

  int get width => endBit - startBit + 1;

  /// Largest value the bit range can hold (1 for a single bit).
  int get maxValue => (1 << width) - 1;

  @override
  String toString() =>
      'BitwiseChild($fieldId of $parentFieldId, bits $startBit-$endBit)';
}

/// Outcome of preparing one bitwise write.
class BitwisePack {
  const BitwisePack._({this.packed, this.parentIndex, this.byteCount, this.error});

  const BitwisePack.ok({
    required int packed,
    required int parentIndex,
    required int byteCount,
  }) : this._(packed: packed, parentIndex: parentIndex, byteCount: byteCount);

  const BitwisePack.failure(String error) : this._(error: error);

  final int? packed;
  final int? parentIndex;
  final int? byteCount;
  final String? error;

  bool get ok => error == null;

  /// The packed parent value as protocol hex, e.g. `80`.
  String get hex => BitwisePacker.toHex(packed!, byteCount!);
}

class BitwisePacker {
  const BitwisePacker._();

  static String _text(dynamic v) {
    final s = v?.toString().trim() ?? '';
    return s == 'null' ? '' : s;
  }

  static int? _int(dynamic v) {
    if (v is int) return v;
    if (v is num && v == v.roundToDouble()) return v.toInt();
    return int.tryParse(_text(v));
  }

  static dynamic _first(List<Map?> sources, List<String> keys) {
    for (final source in sources) {
      if (source == null) continue;
      for (final key in keys) {
        final value = source[key];
        if (value != null && _text(value).isNotEmpty) return value;
      }
    }
    return null;
  }

  /// True when the control writes a bit range of a packed parent.
  static bool isBitwise(Map? protocolMeta, Map? dataField) {
    final level = _text(_first([protocolMeta, dataField], ['field_level', 'fieldLevel']))
        .toLowerCase();
    final encoding =
        _text(_first([dataField, protocolMeta], ['encoding'])).toLowerCase();
    return level == 'bitwise' || encoding == 'bitwise_pack';
  }

  /// The control's bit identity, from its protocolMeta and its action's
  /// input.dataField (protocolMeta first, the dataField fills gaps). Null when
  /// the control is not bitwise or its identity is incomplete.
  static BitwiseChild? childOf(Map? protocolMeta, Map? dataField) {
    if (!isBitwise(protocolMeta, dataField)) return null;
    final sources = <Map?>[protocolMeta, dataField];
    final fieldId = _text(_first(sources, ['field_id', 'fieldId', 'id']));
    final parentId =
        _text(_first(sources, ['parent_field_id', 'parentFieldId']));
    final start = _int(_first(sources, ['start_bit', 'startBit']));
    final end = _int(_first(sources, ['end_bit', 'endBit']));
    if (fieldId.isEmpty || parentId.isEmpty || start == null || end == null) {
      return null;
    }
    if (start < 0 || end < start) return null;
    return BitwiseChild(
      fieldId: fieldId,
      parentFieldId: parentId,
      startBit: start,
      endBit: end,
    );
  }

  /// Index of the parent Data field in [commands]: the field whose `id` is the
  /// child's parent_field_id, else the field whose `bits[]` holds the child.
  static int? parentIndex(List commands, BitwiseChild child) {
    for (var i = 0; i < commands.length; i++) {
      final field = commands[i];
      if (field is Map && _text(field['id']) == child.parentFieldId) return i;
    }
    for (var i = 0; i < commands.length; i++) {
      final field = commands[i];
      final bits = field is Map ? field['bits'] : null;
      if (bits is! List) continue;
      for (final bit in bits) {
        if (bit is Map && _text(bit['id']) == child.fieldId) return i;
      }
    }
    return null;
  }

  /// Bytes of the packed parent (no_of_bytes, else bitwisePacking.bytes).
  static int? parentByteCount(Map parent) {
    final packing = parent['bitwisePacking'];
    return _int(parent['no_of_bytes']) ??
        (packing is Map ? _int(packing['bytes']) : null);
  }

  /// The parent's schema value as an int (the all-OFF starting value).
  static int? parentSchemaValue(Map parent) => parseHex(parent['value']);

  /// Hex text ("00", "0x80", "A5") -> int. Null when not hex.
  static int? parseHex(dynamic raw) {
    var s = _text(raw).replaceAll(' ', '');
    if (s.toLowerCase().startsWith('0x')) s = s.substring(2);
    if (s.isEmpty || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(s)) return null;
    return int.tryParse(s, radix: 16);
  }

  static String toHex(int value, int byteCount) =>
      value.toRadixString(16).toUpperCase().padLeft(byteCount * 2, '0');

  /// App value -> the number written into the bit range. Switch true / false
  /// -> 1 / 0; text / numbers -> that whole number. Null when it isn't one.
  static int? bitsFromAppValue(dynamic value) {
    if (value is bool) return value ? 1 : 0;
    if (value is num) return value == value.roundToDouble() ? value.toInt() : null;
    final s = _text(value).toLowerCase();
    if (s == 'true') return 1;
    if (s == 'false') return 0;
    return int.tryParse(s);
  }

  /// Replace [child]'s bit range in [current] with [bits]; other bits kept.
  static int pack(int current, BitwiseChild child, int bits) {
    final mask = child.maxValue << child.startBit;
    return (current & ~mask) | ((bits & child.maxValue) << child.startBit);
  }

  /// [child]'s value inside a packed parent: (packed >> start_bit) & mask.
  static int decode(int packed, BitwiseChild child) =>
      (packed >> child.startBit) & child.maxValue;

  /// Prepares one write: [base] is the current packed value (last sent /
  /// rebuilt from the other children), [appValue] the new value for [child].
  static BitwisePack prepare({
    required List commands,
    required BitwiseChild child,
    required dynamic appValue,
    required int Function(int schemaValue) base,
  }) {
    final index = parentIndex(commands, child);
    if (index == null) {
      return BitwisePack.failure(
          'parent Data field ${child.parentFieldId} of bit field '
          '${child.fieldId} is not in the command frame.');
    }
    final parent = commands[index] as Map;
    final bytes = parentByteCount(parent);
    if (bytes == null || bytes < 1) {
      return BitwisePack.failure(
          'parent Data field ${child.parentFieldId} has no byte length.');
    }
    if (bytes > 1) {
      return BitwisePack.failure(
          'parent Data field ${child.parentFieldId} is $bytes bytes; '
          'multi-byte bitwise packing needs a byte order in the schema '
          '(bitwisePacking.endian).');
    }
    if (child.endBit >= bytes * 8) {
      return BitwisePack.failure(
          'bit range ${child.startBit}-${child.endBit} does not fit the '
          '$bytes-byte parent ${child.parentFieldId}.');
    }
    final schemaValue = parentSchemaValue(parent);
    if (schemaValue == null) {
      return BitwisePack.failure(
          'parent Data field ${child.parentFieldId} value is not hex.');
    }
    final bits = bitsFromAppValue(appValue);
    if (bits == null || bits < 0 || bits > child.maxValue) {
      return BitwisePack.failure(
          '"$appValue" is not a valid value for bits '
          '${child.startBit}-${child.endBit} (0-${child.maxValue}).');
    }
    final packed = pack(base(schemaValue), child, bits);
    return BitwisePack.ok(packed: packed, parentIndex: index, byteCount: bytes);
  }
}
