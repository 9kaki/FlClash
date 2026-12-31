import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/common/file.dart';
import 'package:fl_clash/common/path.dart';
import 'package:path/path.dart';

/// The template the editor starts from when the managed script is empty.
const managedScriptTemplate = '''
// 托管模式脚本
// @version 1
//
// 每个参与合并的订阅都会先经过这里，再和其余订阅合并：
//   main(config) 收到一份解析后的单订阅配置，返回它会参与合并的内容。
// 用于统一节点命名、清理机场塞进节点列表的提示项，或重建策略组与分流。
// 把脚本来源设为链接，即可整体替换成本文件；同步与版本以 // @version 为准。

function main(config) {
  return config;
}
''';

/// Which script resource a merge runs, and what it declares.
typedef ManagedScriptState = ({
  int? scriptId,
  bool hasContent,
  String? version,
  DateTime? updatedAt,
});

/// The script each member's config passes through before a merge, kept apart
/// from the scripts a profile uses so merging never depends on one profile.
class ManagedScript {
  const ManagedScript._();

  static final _versionPattern = RegExp(
    r'^//\s*@version\s+(\S+)\s*$',
    multiLine: true,
  );

  static Future<String> _directory() async {
    final home = await appPath.homeDirPath;
    return join(home, 'managed');
  }

  static Future<File> _legacyFile() async {
    return File(join(await _directory(), 'script.js'));
  }

  static Future<File> _settingFile() async {
    return File(join(await _directory(), 'settings.json'));
  }

  static Future<Map<String, dynamic>> _settings() async {
    final file = await _settingFile();
    if (!await file.exists()) {
      return <String, dynamic>{};
    }
    try {
      final decoded = json.decode(await file.readAsString());
      return decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  static Future<void> _writeSettings(Map<String, dynamic> settings) async {
    final file = await _settingFile();
    await file.parent.create(recursive: true);
    await file.safeWriteAsString(json.encode(settings));
  }

  static Future<int?> scriptId() async {
    final value = (await _settings())['scriptId'];
    if (value is int) {
      return value;
    }
    return value is num ? value.toInt() : null;
  }

  static Future<void> setScript(int? id) async {
    final settings = await _settings();
    if (id == null) {
      settings.remove('scriptId');
    } else {
      settings['scriptId'] = id;
    }
    await _writeSettings(settings);
  }

  static Future<Map<String, bool>> options() async {
    try {
      final value = (await _settings())['options'];
      return {
        if (value is Map)
          for (final entry in value.entries)
            '${entry.key}': entry.value == true,
      };
    } catch (_) {
      return const {};
    }
  }

  static Future<void> setOptions(Map<String, bool> options) async {
    final settings = await _settings();
    settings['options'] = options;
    await _writeSettings(settings);
  }

  static String? versionOf(String content) =>
      _versionPattern.firstMatch(content)?.group(1);

  static Future<String?> readContent() async {
    try {
      final id = await scriptId();
      if (id == null) {
        return null;
      }
      final file = File(await appPath.getScriptPath(id.toString()));
      if (!await file.exists()) {
        return null;
      }
      final content = await file.readAsString();
      return content.trim().isEmpty ? null : content;
    } catch (_) {
      return null;
    }
  }

  /// Whether a merge should run a script at all.
  static Future<bool> get isEnabled async => await readContent() != null;

  static Future<ManagedScriptState> state() async {
    try {
      final id = await scriptId();
      final content = await readContent();
      DateTime? updatedAt;
      if (id != null) {
        final file = File(await appPath.getScriptPath(id.toString()));
        if (await file.exists()) {
          updatedAt = await file.lastModified();
        }
      }
      return (
        scriptId: id,
        hasContent: content != null,
        version: content == null ? null : versionOf(content),
        updatedAt: updatedAt,
      );
    } catch (_) {
      return (
        scriptId: null,
        hasContent: false,
        version: null,
        updatedAt: null,
      );
    }
  }

  static Future<void> restore() async {
    final legacy = await _legacyFile();
    if (await legacy.exists()) {
      await legacy.safeDelete();
    }
    final settings = await _settings();
    settings.remove('scriptId');
    settings.remove('source');
    settings.remove('updatedAt');
    await _writeSettings(settings);
  }

  /// What a merge runs: the chosen script resource's content, else nothing.
  static Future<String?> content() => readContent();
}
