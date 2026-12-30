import 'dart:convert';

import 'package:fl_clash/common/exception.dart';

typedef ScriptEvaluator =
    Future<String> Function({required String script, required String config});

/// Set by the app once the Core is reachable; tests replace it with a stub.
ScriptEvaluator? scriptEvaluator;

/// The switches a script declares, read out of the script itself.
typedef ScriptRuleOptions = ({
  Map<String, bool> options,
  Map<String, String> icons,
  List<String> groups,
  String? error,
});

const _probeKey = '__flclashRuleOptions';
const _optionsMarker = 'ruleOptionsEnable';
const _probeGroupPrefix = 'flclash-probe:';

/// Appends the switches, so `main(config)` finds them before its first read.
/// One the script froze at the top level keeps that value, as in Bettbox.
String scriptWithRuleOptions(String script, Map<String, bool> options) {
  if (options.isEmpty) {
    return script;
  }
  final values = json.encode({
    for (final entry in options.entries) entry.key: entry.value,
  });
  return '$script\n'
      ';(function () {\n'
      '  if (typeof $_optionsMarker !== "undefined" && $_optionsMarker) {\n'
      '    Object.assign($_optionsMarker, $values);\n'
      '  }\n'
      '})();\n';
}

const _knownIconSources = [
  'serviceConfigs',
  'functionalGroupConfigs',
  'baseGroups',
  'baseGroupConfigs',
  'nodeGroupDefinitions',
  'nodeGroupConfigs',
  'regionDefinitions',
  'rateRegionDefinitions',
  'allRegionDefinitions',
  'proxyGroups',
];

final _arrayDeclaration = RegExp(
  r'(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*=\s*\[',
);

List<String> _iconSourceNames(String script) {
  final names = <String>{..._knownIconSources};
  for (final match in _arrayDeclaration.allMatches(script)) {
    names.add(match.group(1)!);
  }
  return names.toList(growable: false);
}

/// Replaces `main` so the probe finds it whether the script declared it with
/// `function main` or with `const main = () => {}`. The result is a valid
/// config whose group name carries the switches the Core can read back.
String _ruleOptionsProbe(String script) {
  final sources = StringBuffer();
  for (final name in _iconSourceNames(script)) {
    sources.write('  if (typeof $name !== "undefined") sources.push($name);\n');
  }
  return '(function () {\n'
      '$script\n'
      ';globalThis.main = function () {\n'
      '  var options = typeof $_optionsMarker !== "undefined" && '
      '$_optionsMarker && typeof $_optionsMarker === "object" '
      '? $_optionsMarker : {};\n'
      '  var icons = {};\n'
      '  var groups = [];\n'
      '  var sources = [];\n'
      '$sources'
      '  function collect(list) {\n'
      '    if (!Array.isArray(list)) return;\n'
      '    for (var i = 0; i < list.length; i++) {\n'
      '      var item = list[i];\n'
      '      if (!item || typeof item !== "object" || '
      'typeof item.name !== "string" || !item.name) continue;\n'
      '      var mark = "";\n'
      '      if (typeof item.icon === "string" && item.icon) '
      'mark = item.icon;\n'
      '      else if (typeof item.flag === "string" && item.flag) '
      'mark = item.flag;\n'
      '      else if (typeof item.emoji === "string" && item.emoji) '
      'mark = item.emoji;\n'
      '      if (mark && !icons[item.name]) icons[item.name] = mark;\n'
      '    }\n'
      '  }\n'
      '  for (var s = 0; s < sources.length; s++) collect(sources[s]);\n'
      '  if (typeof Compatible_With_Bettbox !== "undefined" && '
      'Compatible_With_Bettbox && '
      'Array.isArray(Compatible_With_Bettbox.policyGroupOptions)) {\n'
      '    var declared = Compatible_With_Bettbox.policyGroupOptions;\n'
      '    collect(declared);\n'
      '    for (var j = 0; j < declared.length; j++) {\n'
      '      if (typeof declared[j] === "string" && declared[j]) '
      'groups.push(declared[j]);\n'
      '      else if (declared[j] && typeof declared[j] === "object" && '
      'typeof declared[j].name === "string") groups.push(declared[j].name);\n'
      '    }\n'
      '  }\n'
      '  var envelope = {};\n'
      '  envelope["$_probeKey"] = '
      '{ "options": options, "icons": icons, "groups": groups };\n'
      '  return {\n'
      '    proxies: [{ name: "flclash-probe", type: "socks5", '
      'server: "127.0.0.1", port: 1080 }],\n'
      '    "proxy-groups": [{ name: "$_probeGroupPrefix" + '
      'JSON.stringify(envelope), type: "select", proxies: ["flclash-probe"] }],\n'
      '    rules: ["MATCH,flclash-probe"],\n'
      '  };\n'
      '};\n'
      '})();\n';
}

final _ruleOptionsCache = <String, ScriptRuleOptions>{};
const _ruleOptionsCacheSize = 8;

Map? _probePayload(Object? decoded) {
  if (decoded is! Map) {
    return null;
  }
  final direct = decoded[_probeKey];
  if (direct is Map) {
    return direct;
  }
  final groups = decoded['proxy-groups'];
  if (groups is List) {
    for (final group in groups) {
      if (group is! Map) {
        continue;
      }
      final name = group['name'];
      if (name is String && name.startsWith(_probeGroupPrefix)) {
        try {
          return _probePayload(
            json.decode(name.substring(_probeGroupPrefix.length)),
          );
        } on FormatException {
          return null;
        }
      }
    }
  }
  return null;
}

ScriptRuleOptions _parseRuleOptions(String source) {
  final Object? decoded;
  try {
    decoded = json.decode(source);
  } on FormatException {
    return _emptyRuleOptions(error: 'rule options were not a JSON object');
  }
  final payload = _probePayload(decoded);
  if (payload == null) {
    return _emptyRuleOptions(error: 'rule options were not a JSON object');
  }
  final rawOptions = payload['options'];
  final rawIcons = payload['icons'];
  final rawGroups = payload['groups'];
  final options = <String, bool>{
    if (rawOptions is Map)
      for (final entry in rawOptions.entries)
        entry.key.toString(): entry.value is bool ? entry.value as bool : true,
  };
  final icons = <String, String>{
    if (rawIcons is Map)
      for (final entry in rawIcons.entries)
        if (entry.value is String && (entry.value as String).isNotEmpty)
          entry.key.toString(): entry.value as String,
  };
  final groups = [
    if (rawGroups is List)
      for (final item in rawGroups)
        if (item is String && item.isNotEmpty) item,
  ];
  return (
    options: options,
    icons: icons,
    groups: groups.isNotEmpty
        ? groups
        : [
            for (final name in icons.keys)
              if (options.containsKey(name)) name,
          ],
    error: null,
  );
}

ScriptRuleOptions _emptyRuleOptions({String? error}) {
  return (options: const {}, icons: const {}, groups: const [], error: error);
}

/// Runs the script once with a stub config to list what it declares.
Future<ScriptRuleOptions> extractRuleOptions(String script) async {
  final cached = _ruleOptionsCache[script];
  if (cached != null) {
    return cached;
  }
  final evaluator = scriptEvaluator;
  if (evaluator == null) {
    return _emptyRuleOptions(error: 'the script engine is not ready');
  }
  final String source;
  try {
    source = await evaluator(script: _ruleOptionsProbe(script), config: '{}');
  } catch (error) {
    return _emptyRuleOptions(error: '$error');
  }
  final parsed = _parseRuleOptions(source);
  if (parsed.error != null) {
    return parsed;
  }
  if (_ruleOptionsCache.length >= _ruleOptionsCacheSize) {
    _ruleOptionsCache.remove(_ruleOptionsCache.keys.first);
  }
  return _ruleOptionsCache[script] = parsed;
}

Future<Map<String, dynamic>> handleEvaluate(
  String scriptContent,
  Map<String, dynamic> config, {
  Map<String, bool> customOptions = const {},
}) async {
  if (config['proxy-providers'] == null) {
    config['proxy-providers'] = {};
  }
  final evaluator = scriptEvaluator;
  if (evaluator == null) {
    throw const MessageException('the script engine is not ready');
  }
  final String result;
  try {
    result = await evaluator(
      script: scriptWithRuleOptions(scriptContent, customOptions),
      config: json.encode(config),
    );
  } catch (e) {
    throw MessageException(e.toString());
  }
  final decoded = json.decode(result);
  if (decoded is! Map<String, dynamic>) {
    throw const MessageException(
      'script did not return a configuration object',
    );
  }
  return decoded;
}
