import 'dart:convert';
import 'dart:typed_data';

import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:xml/xml.dart';

const _fractionalDate = FormatException(
  'Syncing this binary Info.plist would lose fractional seconds in date values. Update the file with a plist editor that preserves subsecond precision.',
);

/// Updates Runner's config while retaining the plist format and unrelated keys.
Uint8List updateIosPlist(
  Uint8List original, {
  required String appId,
  required String token,
  required String patchUrl,
  required String displayName,
}) {
  try {
    final binary =
        original.length >= 8 &&
        ascii.decode(original.sublist(0, 6), allowInvalid: true) == 'bplist';
    final text = binary ? null : utf8.decode(original);
    final xml = text == null ? null : XmlDocument.parse(text);
    final previous =
        (binary
                ? PropertyListSerialization.propertyListWithData(
                    ByteData.sublistView(original),
                  )
                : _readXml(xml!.rootElement.childElements.single))
            as Map<String, Object>;
    final updated = Map.of(previous);
    if (appId.isNotEmpty) {
      _updateSchemes(updated, appId);
      updated['FacebookAppID'] = appId;
    }
    if (token.isNotEmpty) updated['FacebookClientToken'] = token;
    final names = [
      displayName,
      previous['FacebookDisplayName'],
      previous['CFBundleDisplayName'],
      previous['CFBundleName'],
    ];
    updated['FacebookDisplayName'] = names.whereType<String>().firstWhere(
      (name) => name.isNotEmpty,
      orElse: () => previous['CFBundleName'] as String,
    );
    if (patchUrl.isEmpty) {
      updated.remove('PlatformPatchURL');
    } else {
      updated['PlatformPatchURL'] = patchUrl;
    }
    updated.remove('PlatformPatchSHA256');
    if (previous.length == updated.length &&
        updated.entries.every((entry) => previous[entry.key] == entry.value)) {
      return original;
    }
    if (xml == null) {
      _checkBinaryDates(original);
      return Uint8List.sublistView(
        PropertyListSerialization.dataWithPropertyList(updated),
      );
    }
    _updateXml(xml.rootElement.childElements.single, previous, updated);
    final result = xml.toXmlString().replaceAll('\r\n', '\n');
    return utf8.encode(
      text!.contains('\r\n') ? result.replaceAll('\n', '\r\n') : result,
    );
  } catch (error) {
    if (identical(error, _fractionalDate)) rethrow;
    // A third-party parse error can contain raw XML, including client tokens.
    throw const FormatException(
      'Could not update Info.plist. Check the property list, app name and URL schemes.',
    );
  }
}

// The binary plist reader truncates date values to whole Apple epoch seconds.
// Only visit object offsets from the trailer, never arbitrary matching bytes.
void _checkBinaryDates(Uint8List original) {
  final data = ByteData.sublistView(original);
  final trailer = data.lengthInBytes - 32;
  final width = data.getUint8(trailer + 6);
  final count = data.getUint64(trailer + 8);
  var index = data.getUint64(trailer + 24);
  for (var i = 0; i < count; i++) {
    var offset = 0;
    for (var byte = 0; byte < width; byte++) {
      offset = (offset << 8) | data.getUint8(index++);
    }
    if (data.getUint8(offset) != 0x33) continue;
    final seconds = data.getFloat64(offset + 1);
    if (seconds != seconds.truncateToDouble()) throw _fractionalDate;
  }
}

void _updateSchemes(Map<String, Object> plist, String appId) {
  final newScheme = 'fb$appId';
  final oldId = plist['FacebookAppID'];
  final managed = {newScheme, if (oldId != null && oldId != '') 'fb$oldId'};
  final types = plist['CFBundleURLTypes'] as List? ?? [];
  final result = <Object>[];
  var registered = false;
  var changed = false;
  for (final entry in types.cast<Map<String, Object>>()) {
    final schemes = entry['CFBundleURLSchemes'] as List? ?? [];
    final remaining = <Object>[];
    for (final scheme in schemes.cast<Object>()) {
      if (!managed.contains(scheme)) {
        remaining.add(scheme);
      } else if (!registered) {
        remaining.add(newScheme);
        registered = true;
      }
    }
    if (remaining.length == schemes.length &&
        remaining.indexed.every((item) => item.$2 == schemes[item.$1])) {
      result.add(entry);
    } else {
      changed = true;
      if (remaining.isNotEmpty) {
        result.add({...entry, 'CFBundleURLSchemes': remaining});
      }
    }
  }
  if (!registered) {
    result.add({
      'CFBundleURLSchemes': [newScheme],
    });
  }
  if (!registered || changed) plist['CFBundleURLTypes'] = result;
}

// Keep opaque plist types as XML nodes. Only the managed dictionary entries
// are replaced, so comments, order and values elsewhere in the file survive.
Object _readXml(XmlElement element) {
  switch (element.name.local) {
    case 'string':
      return element.innerText;
    case 'integer':
      return int.parse(element.innerText.trim());
    case 'dict':
      final result = <String, Object>{};
      final elements = element.childElements.iterator;
      while (elements.moveNext()) {
        final key = elements.current;
        if (key.name.local != 'key' || !elements.moveNext()) {
          throw const FormatException('Malformed plist dictionary.');
        }
        result[key.innerText] = _readXml(elements.current);
      }
      return result;
    case 'array':
      return element.childElements.map(_readXml).toList();
    default:
      return element;
  }
}

XmlElement _element(String tag, [Iterable<XmlNode> children = const []]) =>
    XmlElement(XmlName(tag), [], children);

XmlElement _writeXml(Object value) => switch (value) {
  String() => _element('string', [XmlText(value)]),
  int() => _element('integer', [XmlText(value.toString())]),
  List() => _element('array', value.cast<Object>().map(_writeXml)),
  Map<String, Object>() => _element('dict', [
    for (final entry in value.entries) ...[
      _element('key', [XmlText(entry.key)]),
      _writeXml(entry.value),
    ],
  ]),
  XmlElement() => value.copy(),
  _ => throw const FormatException('Invalid property list value.'),
};

void _updateXml(
  XmlElement dictionary,
  Map<String, Object> before,
  Map<String, Object> after,
) {
  final keys = {
    for (final node in dictionary.findElements('key')) node.innerText: node,
  };
  for (final key in before.keys.where((key) => !after.containsKey(key))) {
    final keyNode = keys[key]!;
    final value = keyNode.nextElementSibling!;
    for (final node in [keyNode, value]) {
      final space = node.previousSibling;
      if (space is XmlText && space.value.trim().isEmpty) space.remove();
      node.remove();
    }
  }
  for (final entry in after.entries) {
    if (before[entry.key] == entry.value) continue;
    final key = keys[entry.key];
    final formatted = _writeXml(entry.value).toXmlString(
      pretty: true,
      level: 1,
      indent: '\t',
      preserveWhitespace: (node) =>
          node is XmlElement && node.childElements.isEmpty,
    );
    final value = XmlDocument.parse(formatted).rootElement.copy();
    if (key != null) {
      key.nextElementSibling!.replace(value);
    } else {
      final children = dictionary.children;
      final space = children.lastOrNull;
      final index = space is XmlText && space.value.trim().isEmpty
          ? children.length - 1
          : children.length;
      children.insertAll(index, [
        XmlText('\n\t'),
        _element('key', [XmlText(entry.key)]),
        XmlText('\n\t'),
        value,
      ]);
    }
  }
}
