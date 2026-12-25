import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/common/managed_script.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/pages/editor.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/config/managed_options.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The managed script a merge runs, in the page every entry opens.
class ManagedModeView extends ConsumerStatefulWidget {
  const ManagedModeView({super.key});

  @override
  ConsumerState<ManagedModeView> createState() => _ManagedModeViewState();
}

class _ManagedModeViewState extends ConsumerState<ManagedModeView> {
  ManagedScriptState? _state;
  var _isLoading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final state = await ManagedScript.state();
    if (!mounted) {
      return;
    }
    setState(() {
      _state = state;
      _isLoading = false;
    });
  }

  /// A change here reaches every reader of the script's switches.
  void _regenerate() {
    ref.invalidate(managedOptionsProvider);
    ref.invalidate(ruleSwitchesProvider);
    ref.read(bundlesActionProvider.notifier).generateAll();
  }

  Future<void> _handlePickScript() async {
    final appLocalizations = context.appLocalizations;
    final scripts = ref.read(scriptsProvider).value ?? const <Script>[];
    final choice = await showNestedSheet<int>(
      context,
      builder: (sheetContext) => SelectionSheet<int>(
        title: appLocalizations.managedScriptSource,
        sections: [
          SelectionSection(
            items: [0, for (final script in scripts) script.id],
            subtitleBuilder: (context, id) {
              if (id == 0) {
                return null;
              }
              final script = scripts.get(id);
              if (script == null) {
                return null;
              }
              return switch (script.url) {
                final url? => url.urlFileName,
                null => appLocalizations.local,
              };
            },
          ),
        ],
        labelBuilder: (id) => id == 0
            ? appLocalizations.managedScriptUnset
            : scripts.get(id)?.label ?? appLocalizations.managedScriptUnset,
        selectedOf: (_) => _state?.scriptId ?? 0,
        onSelected: (id) => Navigator.of(sheetContext).pop(id),
      ),
    );
    if (choice == null || !mounted) {
      return;
    }
    await ManagedScript.setScript(choice == 0 ? null : choice);
    if (!mounted) {
      return;
    }
    unawaited(_load());
    _regenerate();
  }

  Future<void> _handleEdit() async {
    final scriptId = _state?.scriptId;
    final scripts = ref.read(scriptsProvider).value ?? const <Script>[];
    final script = scripts.get(scriptId);
    if (script == null) {
      unawaited(_handlePickScript());
      return;
    }
    final content = await script.content;
    if (!mounted) {
      return;
    }
    unawaited(
      BaseNavigator.push<EditorSaved>(
        context,
        EditorPage(
          title: script.label,
          language: Language.javaScript,
          load: () async =>
              CodeForgeDocument.fromText(content ?? managedScriptTemplate),
          onSave: (_, editorContent) async {
            final text = await editorContent.readText();
            final saved = await ref
                .read(scriptsActionProvider.notifier)
                .save(script.label, text, id: script.id);
            if (!mounted) {
              return null;
            }
            unawaited(_load());
            _regenerate();
            return saved ? const EditorSaved() : null;
          },
        ),
      ),
    );
  }

  Future<void> _handleRestore() async {
    final appLocalizations = context.appLocalizations;
    final res = await dialogs.showMessage(
      title: appLocalizations.managedScriptRestore,
      message: TextSpan(text: appLocalizations.managedScriptRestoreTip),
      destructive: true,
      confirmText: appLocalizations.managedScriptRestore,
    );
    if (res != true || !mounted) {
      return;
    }
    await ManagedScript.restore();
    if (!mounted) {
      return;
    }
    unawaited(_load());
    _regenerate();
  }

  Widget _buildScript(ManagedScriptState state) {
    final appLocalizations = context.appLocalizations;
    final scripts = ref.watch(scriptsProvider).value ?? const <Script>[];
    final selected = scripts.get(state.scriptId);
    return generateSection(
      title: appLocalizations.managedScript,
      items: [
        ListItem(
          leading: const GlyphIcon(AppGlyphs.link),
          title: Text(appLocalizations.managedScriptSource),
          subtitle: Text(
            selected?.label ?? appLocalizations.managedScriptUnset,
          ),
          trailing: const GlyphIcon(AppGlyphs.chevronForward),
          onTap: _handlePickScript,
        ),
        ListItem(
          leading: const GlyphIcon(AppGlyphs.code),
          title: Text(
            state.hasContent
                ? appLocalizations.managedScriptLocal
                : appLocalizations.managedScriptEmpty,
          ),
          trailing: const GlyphIcon(AppGlyphs.chevronForward),
          onTap: _handleEdit,
        ),
        if (state.scriptId != null || state.hasContent)
          ListItem(
            leading: const GlyphIcon(AppGlyphs.removeCircle),
            title: Text(appLocalizations.managedScriptRestore),
            onTap: _handleRestore,
          ),
      ],
    );
  }

  Widget _buildOptions() {
    final appLocalizations = context.appLocalizations;
    final options = ref.watch(managedOptionsProvider).value?.values;
    if (options == null || options.isEmpty) {
      return const SizedBox.shrink();
    }
    return generateSection(
      title: appLocalizations.managedScriptOptions,
      items: [
        ListItem(
          title: Text(appLocalizations.ruleOptions),
          subtitle: Text(
            appLocalizations.managedScriptOptionsCount(options.length),
          ),
          trailing: const GlyphIcon(AppGlyphs.chevronForward),
          onTap: () => showManagedOptions(context),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final state = _state;
    return Scaffold(
      title: appLocalizations.managedMode,
      body: NullStatusSwitcher(
        isLoading: _isLoading,
        isEmpty: state == null,
        nullStatus: NullStatus(
          label: appLocalizations.managedScriptEmpty,
          illustration: NullStatusIllustration.scripts,
        ),
        child: state == null
            ? const SizedBox.shrink()
            : ListView(
                padding: context.listInsets
                    .page(top: 16, bottom: 16)
                    .copyWith(
                      top: context.contentTopPadding,
                      bottom: 16 + context.bottomInset,
                    ),
                children: [
                  ListFooter(text: appLocalizations.managedModeDesc),
                  _buildScript(state),
                  _buildOptions(),
                  generateSection(
                    items: [
                      ListItem(
                        leading: const GlyphIcon(AppGlyphs.refresh),
                        title: Text(appLocalizations.managedScriptRegenerate),
                        subtitle: Text(
                          appLocalizations.managedScriptRegenerateDesc,
                        ),
                        onTap: _regenerate,
                      ),
                    ],
                  ),
                ],
              ),
      ),
    );
  }
}

/// The merge page's own view of the script, so the two entries agree.
class ManagedScriptSection extends ConsumerStatefulWidget {
  const ManagedScriptSection({super.key, this.profileId});

  /// The config this section edits, whose own switches the row opens.
  final int? profileId;

  @override
  ConsumerState<ManagedScriptSection> createState() =>
      _ManagedScriptSectionState();
}

class _ManagedScriptSectionState extends ConsumerState<ManagedScriptSection> {
  ManagedScriptState? _state;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final state = await ManagedScript.state();
    if (!mounted) {
      return;
    }
    setState(() => _state = state);
  }

  Widget _buildRow(ManagedScriptState? state, List<Script> scripts) {
    final appLocalizations = context.appLocalizations;
    final selected = scripts.get(state?.scriptId);
    return ListItem(
      leading: const GlyphIcon(AppGlyphs.code),
      title: Text(appLocalizations.managedMode),
      subtitle: state == null
          ? null
          : Text(
              selected?.label ?? appLocalizations.managedScriptUnset,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
      trailing: const GlyphIcon(AppGlyphs.chevronForward),
      onTap: () async {
        await BaseNavigator.push<void>(context, const ManagedModeView());
        if (mounted) {
          ref.invalidate(managedOptionsProvider);
          ref.invalidate(ruleSwitchesProvider);
          unawaited(_load());
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final scripts = ref.watch(scriptsProvider).value ?? const <Script>[];
    final switches = ref.watch(ruleSwitchesProvider(widget.profileId)).value;
    return generateSection(
      title: appLocalizations.managedMode,
      footer: appLocalizations.managedModeDesc,
      items: [
        _buildRow(_state, scripts),
        if (switches != null && switches.values.isNotEmpty)
          ListItem(
            title: Text(appLocalizations.ruleOptions),
            subtitle: Text(
              appLocalizations.managedScriptOptionsCount(
                switches.values.length,
              ),
            ),
            onTap: () =>
                showManagedOptions(context, profileId: widget.profileId),
          ),
      ],
    );
  }
}
