import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/api/errors.dart';
import 'package:fl_clash/core/controller.dart';

/// Runs a profile script inside the Core and returns the config it produced.
Future<String> evaluateScriptJsonWithCore(
  CoreController core, {
  required String script,
  required String config,
}) async {
  final sourcePath = await appPath.coreTempFilePath;
  final scriptPath = await appPath.coreTempFilePath;
  final source = File(sourcePath);
  final scriptFile = File(scriptPath);
  try {
    await source.safeWriteAsString(config);
    await scriptFile.safeWriteAsString(script);
    final preview = await core.previewProfile(
      Recipe(source: sourcePath, script: scriptPath),
      document: true,
    );
    final document = preview.document;
    if (document == null) {
      throw const MessageException('the script produced no configuration');
    }
    final decoded = await decodeYamlTask(document);
    if (decoded is! Map) {
      throw const MessageException(
        'the script did not return a configuration object',
      );
    }
    return json.encode(decoded);
  } on CoreMethodException catch (error) {
    throw MessageException(error.message);
  } finally {
    await source.safeDelete();
    await scriptFile.safeDelete();
  }
}

Future<Map<String, dynamic>> applyScriptWithCore(
  CoreController core,
  Map<String, dynamic> config, {
  required String script,
  Map<String, bool> customOptions = const {},
}) async {
  final source = await encodeYamlTask(config);
  final result = await evaluateScriptJsonWithCore(
    core,
    script: scriptWithRuleOptions(script, customOptions),
    config: source,
  );
  final decoded = json.decode(result);
  if (decoded is! Map) {
    throw const MessageException(
      'the script did not return a configuration object',
    );
  }
  return Map<String, dynamic>.from(decoded);
}
