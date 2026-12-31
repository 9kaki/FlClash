part of '../action.dart';

@Riverpod(keepAlive: true)
class BundlesAction extends _$BundlesAction {
  final _debouncer = Debouncer();
  final _pending = <int>{};
  final _queued = <int, Future<void>>{};

  CoreController get _core => ref.read(coreHandlerProvider);

  @override
  void build() {}

  Future<Profile> createBundle({
    required String label,
    required List<BundleMember> members,
    bool collapsed = true,
  }) async {
    final profile = Profile.bundle(
      label: label,
      members: members,
      collapsed: collapsed,
    );
    ref.read(profilesActionProvider.notifier).putProfile(profile);
    await generateBundle(profile.id);
    return ref.read(profilesProvider).getProfile(profile.id) ?? profile;
  }

  /// Merges the members into the bundle's own config file. Requests for the
  /// same bundle wait for the one before, so a switch flipped mid-merge still
  /// runs with the newest options.
  Future<void> generateBundle(int id, {bool refresh = false}) {
    final previous = _queued[id];
    final current = _after(
      previous,
      () => _generateBundle(id, refresh: refresh),
    );
    _queued[id] = current;
    unawaited(
      current.then<void>((_) {}, onError: (_) {}).whenComplete(() {
        if (identical(_queued[id], current)) {
          _queued.remove(id);
        }
      }),
    );
    return current;
  }

  Future<void> _after(Future<void>? previous, Future<void> Function() run) {
    if (previous == null) {
      return run();
    }
    return previous.then<void>((_) => run(), onError: (_) => run());
  }

  Future<void> _generateBundle(int id, {bool refresh = false}) async {
    final updatingKeys = ref.read(updatingKeysProvider.notifier);
    final key =
        ref.read(profilesProvider).getProfile(id)?.updatingKey ?? 'profile_$id';
    final operation = updatingKeys.start(key);
    try {
      await _generate(id, refresh: refresh);
    } finally {
      updatingKeys.stop(key, operation);
    }
  }

  Future<void> _generate(int id, {required bool refresh}) async {
    final profile = ref.read(profilesProvider).getProfile(id);
    final bundle = profile?.bundle;
    if (profile == null || bundle == null) {
      return;
    }
    if (refresh) {
      await _refreshMembers(bundle.members);
    }
    final profiles = ref.read(profilesProvider);
    final script = await ManagedScript.content();
    final options = await ManagedScript.options();
    final filterNonRegion = await _filterNonRegionEnabled(script, options);
    final inputs = <MergeMember>[];
    final memberIds = <int>[];
    final rawCounts = <int, int>{};
    final failures = <int, String>{};
    for (final member in bundle.members) {
      final target = profiles.getProfile(member.id);
      if (target == null || target.type == ProfileType.custom) {
        continue;
      }
      try {
        final memberConfig = await _memberConfig(
          target,
          script,
          options,
          filterNonRegion: filterNonRegion,
        );
        rawCounts[member.id] = memberConfig.proxies;
        inputs.add((
          prefix: member.prefix ?? bundlePrefixOf(target.realLabel),
          label: target.realLabel,
          config: memberConfig.config,
        ));
        memberIds.add(member.id);
      } catch (error) {
        failures[member.id] = compactError(error);
      }
    }
    if (inputs.isEmpty) {
      throw MessageException(
        [for (final entry in failures.entries) entry.value].join('\n'),
      );
    }
    final result = mergeBundleConfigs(inputs);
    final display = bundleDisplayCounts(
      filterNonRegion: filterNonRegion,
      sourceCounts: [for (final id in memberIds) rawCounts[id] ?? 0],
      mergedCounts: result.memberCounts,
    );
    final counts = <int, int>{
      for (var index = 0; index < memberIds.length; index++)
        memberIds[index]: display.memberCounts[index],
    };
    final report = BundleReport(
      proxies: display.total,
      duplicates: result.report.duplicates,
      groups: result.report.groups,
    );
    final yaml = await encodeYamlTask(result.config);
    final issue = await _core.validateConfigWithData(utf8.encode(yaml));
    if (issue != null) {
      throw MessageException(issue);
    }
    final path = await appPath.getProfilePath(profile.id.toString());
    await File(path).safeWriteAsString(yaml);
    if (!ref.mounted) {
      return;
    }
    final latest = ref.read(profilesProvider).getProfile(id);
    if (latest == null) {
      return;
    }
    ref
        .read(profilesProvider.notifier)
        .updateProfile(
          id,
          (item) => item.copyWith(
            lastUpdateDate: DateTime.now(),
            subscriptionInfo: _usageOf(latest.bundleMembers),
            bundle: item.bundle?.copyWith(
              report: report,
              failures: failures,
              members: [
                for (final member
                    in item.bundle?.members ?? const <BundleMember>[])
                  member.copyWith(proxies: counts[member.id] ?? 0),
              ],
            ),
          ),
        );
    if (id == ref.read(currentProfileIdProvider)) {
      ref
          .read(setupActionProvider.notifier)
          .applyProfileDebounce(silence: true);
    }
  }

  /// The config a member contributes: its own script first, then the hosted
  /// script, both through the Core that runs them.
  Future<({Map<String, dynamic> config, int proxies})> _memberConfig(
    Profile profile,
    String? script,
    Map<String, bool> options, {
    required bool filterNonRegion,
  }) async {
    final scriptId = profile.scriptId;
    final memberScript = scriptId == null
        ? null
        : await database.scriptsDao.get(scriptId).getSingleOrNull();
    final memberOptions = <String, bool>{...?memberScript?.customOptions};
    if (script != null && !filterNonRegion) {
      memberOptions['过滤非地区节点'] = false;
    }
    final recipe = await sourceRecipeOf(
      profileId: profile.id,
      type: profile.type,
      trustInbounds: profile.trustInbounds,
      scriptId: scriptId,
      customOptions: memberOptions,
      disabledGroups: scriptId == null
          ? profile.disabledGroups
          : const <String>{},
    );
    final configRecipe = Recipe(
      source: recipe.source,
      inbounds: recipe.inbounds,
      system: recipe.system,
      script: recipe.script,
      hostEffects: recipe.hostEffects,
      patch: recipe.patch,
    );
    final preview = await _core.previewProfile(configRecipe, document: true);
    final document = preview.document;
    if (document == null) {
      throw const MessageException('the profile produced no configuration');
    }
    final decoded = await decodeYamlTask(document);
    if (decoded is! Map) {
      throw const MessageException('the profile is not a configuration');
    }
    var config = Map<String, dynamic>.from(decoded);
    final proxies =
        await _sourceProxyCount(profile) ?? bundleProxyCount(config);
    if (script == null) {
      return (config: config, proxies: proxies);
    }
    try {
      config = await applyScriptWithCore(
        _core,
        config,
        script: script,
        customOptions: options,
      );
    } catch (error) {
      commonPrint.log('hosted script skipped for ${profile.realLabel}: $error');
    }
    return (config: config, proxies: proxies);
  }

  Future<int?> _sourceProxyCount(Profile profile) async {
    try {
      final path = await appPath.getProfilePath('${profile.id}');
      final source = await readTextFileTask(path);
      if (source == null) {
        return null;
      }
      final decoded = await decodeYamlTask(source);
      if (decoded is! Map) {
        return null;
      }
      return bundleProxyCount(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return null;
    }
  }

  Future<bool> _filterNonRegionEnabled(
    String? script,
    Map<String, bool> options,
  ) async {
    if (script == null) {
      return false;
    }
    final stored = options['过滤非地区节点'];
    if (stored != null) {
      return stored;
    }
    final declared = await extractRuleOptions(script);
    return declared.options['过滤非地区节点'] ?? false;
  }

  SubscriptionInfo? _usageOf(List<BundleMember> members) {
    final profiles = ref.read(profilesProvider);
    return [
      for (final member in members)
        ?profiles.getProfile(member.id)?.subscriptionInfo,
    ].combined;
  }

  Future<void> _refreshMembers(List<BundleMember> members) async {
    final action = ref.read(profilesActionProvider.notifier);
    for (final member in members) {
      final target = ref.read(profilesProvider).getProfile(member.id);
      if (target == null || target.type != ProfileType.url) {
        continue;
      }
      try {
        await action.updateProfile(target);
      } catch (error) {
        commonPrint.log(
          'bundle member ${target.realLabel} did not update: $error',
        );
      }
    }
  }

  /// Merges wait for the edit that triggered them, so a burst of changes runs
  /// once.
  void scheduleGenerate(Iterable<int> ids) {
    _pending.addAll(ids);
    if (_pending.isEmpty) {
      return;
    }
    _debouncer.call('bundles', _flush, duration: const Duration(seconds: 1));
  }

  Future<void> _flush() async {
    final ids = _pending.toList();
    _pending.clear();
    for (final id in ids) {
      try {
        await generateBundle(id);
      } catch (error) {
        commonPrint.log('bundle $id did not regenerate: $error');
      }
    }
  }

  /// Bundles a member's config feeds, so an edit or an update reaches them.
  void generateBundlesOf(int memberId) {
    final ids = [
      for (final bundle in ref.read(profilesProvider).bundlesOf(memberId))
        bundle.id,
    ];
    if (ids.isNotEmpty) {
      scheduleGenerate(ids);
    }
  }

  /// A bundle whose file is gone, after a restore or a failed first merge,
  /// builds again the next time the app opens.
  Future<void> generateMissing() async {
    for (final profile in ref.read(profilesProvider)) {
      if (!profile.isBundle) {
        continue;
      }
      final path = await appPath.getProfilePath(profile.id.toString());
      if (await File(path).exists()) {
        continue;
      }
      try {
        await generateBundle(profile.id);
      } catch (error) {
        commonPrint.log('bundle ${profile.realLabel} did not build: $error');
      }
    }
  }

  void generateAll() {
    final ids = [
      for (final profile in ref.read(profilesProvider))
        if (profile.isBundle) profile.id,
    ];
    if (ids.isNotEmpty) {
      scheduleGenerate(ids);
    }
  }

  Future<void> regenerateAll() async {
    for (final profile in ref.read(profilesProvider)) {
      if (!profile.isBundle) {
        continue;
      }
      try {
        await generateBundle(profile.id);
      } catch (error) {
        commonPrint.log('bundle ${profile.id} did not regenerate: $error');
      }
    }
  }

  /// A deleted profile leaves every bundle that named it.
  void detachMember(int memberId) {
    final profiles = ref.read(profilesProvider);
    final regenerate = <int>[];
    for (final bundle in profiles.bundlesOf(memberId)) {
      final members = [
        for (final member in bundle.bundleMembers)
          if (member.id != memberId) member,
      ];
      ref
          .read(profilesProvider.notifier)
          .updateProfile(
            bundle.id,
            (item) => item.copyWith(
              bundle: item.bundle?.copyWith(
                members: members,
                failures: {...?item.bundle?.failures}..remove(memberId),
              ),
            ),
          );
      if (members.isNotEmpty) {
        regenerate.add(bundle.id);
      }
    }
    if (regenerate.isNotEmpty) {
      scheduleGenerate(regenerate);
    }
  }
}
