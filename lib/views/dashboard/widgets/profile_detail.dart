import 'dart:async';

import 'package:collection/collection.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/profiles/preview.dart';
import 'package:fl_clash/views/profiles/profiles.dart';
import 'package:fl_clash/views/proxies/providers.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/widgets.dart';

const _statSpacing = 8.0;

void showProfileDetailSheet(BuildContext context) {
  showNestedSheet<void>(context, builder: (_) => const ProfileDetailSheet());
}

void showProfilesSheet(BuildContext context) {
  showNestedSheet<void>(
    context,
    builder: (_) => const ProfilesView(picker: true),
  );
}

typedef ProfileStats = ({int groups, int proxies, int rules, int providers});

typedef ProfileQuota = ({SubscriptionInfo info, bool fromProviders});

typedef ProviderQuota = ({ExternalProvider provider, SubscriptionInfo info});

/// Proxy providers that report a quota, the one ending soonest first and the
/// long-term ones last.
List<ProviderQuota> providerQuotasOf(Iterable<ExternalProvider> providers) {
  final quotas = <ProviderQuota>[];
  for (final provider in providers) {
    final info = provider.subscriptionInfo;
    if (provider.type != 'Proxy' || info == null || info.total <= 0) {
      continue;
    }
    quotas.add((provider: provider, info: info));
  }
  quotas.sort((a, b) {
    final aExpire = a.info.expire;
    final bExpire = b.info.expire;
    if (aExpire == 0 || bExpire == 0) {
      return aExpire == bExpire ? 0 : (aExpire == 0 ? 1 : -1);
    }
    return aExpire.compareTo(bExpire);
  });
  return quotas;
}

/// A profile's own subscription headers come first. A config built from proxy
/// providers carries none of its own, so it reports the quota those providers
/// were fetched with instead, summed because the card shows one meter.
ProfileQuota? profileQuotaOf(
  Profile? profile,
  Iterable<ExternalProvider> providers,
) {
  final own = profile?.subscriptionInfo;
  if (own != null && own.total > 0) {
    return (info: own, fromProviders: false);
  }
  final info = _providersQuota(providerQuotasOf(providers));
  if (info != null) {
    return (info: info, fromProviders: true);
  }
  // An unlimited plan reports an expiry and no quota.
  return own != null && own.expire > 0
      ? (info: own, fromProviders: false)
      : null;
}

SubscriptionInfo? _providersQuota(List<ProviderQuota> quotas) {
  var upload = 0;
  var download = 0;
  var total = 0;
  var expire = 0;
  for (final quota in quotas) {
    final info = quota.info;
    upload += info.upload;
    download += info.download;
    total += info.total;
    if (info.expire > 0 && (expire == 0 || info.expire < expire)) {
      expire = info.expire;
    }
  }
  if (total <= 0) {
    return null;
  }
  return SubscriptionInfo(
    upload: upload,
    download: download,
    total: total,
    expire: expire,
  );
}

ProfileStats profileStatsOf(
  ConfigCounts counts,
  List<ExternalProvider> providers,
) {
  final providedProxies = providers
      .where((provider) => provider.type == 'Proxy')
      .fold(0, (sum, provider) => sum + provider.count);
  return (
    groups: counts.groups,
    proxies: counts.proxies + providedProxies,
    rules: counts.rules,
    providers: providers.length,
  );
}

mixin ConfigCountsWatch<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  ConfigCounts? configCounts = globalState.lastConfigCounts;

  /// Called from build: groups refresh after every applied setup.
  void watchConfigCounts() {
    ref.listen(groupsProvider, (_, _) {
      final counts = globalState.lastConfigCounts;
      if (counts != configCounts) setState(() => configCounts = counts);
    });
  }
}

class ProfileDetailSheet extends ConsumerStatefulWidget {
  const ProfileDetailSheet({super.key});

  @override
  ConsumerState<ProfileDetailSheet> createState() => _ProfileDetailSheetState();
}

class _ProfileDetailSheetState extends ConsumerState<ProfileDetailSheet>
    with ConfigCountsWatch<ProfileDetailSheet> {
  void _handlePreview(Profile profile) {
    unawaited(
      pushNestedPage<void>(context, PreviewProfileView(profile: profile)),
    );
  }

  @override
  Widget build(BuildContext context) {
    watchConfigCounts();
    final profile = ref.watch(currentProfileProvider);
    if (profile == null) {
      return const SizedBox.shrink();
    }
    final providers = ref.watch(providersProvider);
    final isUpdating = ref.watch(isUpdatingProvider(profile.updatingKey));
    final scriptLabel = ref.watch(
      scriptsProvider.select(
        (state) => state.value
            ?.firstWhereOrNull((item) => item.id == profile.scriptId)
            ?.label,
      ),
    );
    final appLocalizations = context.appLocalizations;
    final quota = profileQuotaOf(profile, providers);
    final proxyProviders = [
      for (final provider in providers)
        if (provider.type == 'Proxy') provider,
    ];
    final otherProviders = [
      for (final provider in providers)
        if (provider.type != 'Proxy') provider,
    ];
    return Scaffold(
      title: profile.realLabel,
      iconActions: [
        if (profile.isBundle)
          IconButtonData(
            glyph: AppGlyphs.sync,
            tooltip: appLocalizations.sync,
            isLoading: isUpdating,
            onPressed: () => unawaited(
              globalState.loadingRun(
                () => ref
                    .read(bundlesActionProvider.notifier)
                    .generateBundle(profile.id, refresh: true),
                tag: LoadingTag.profiles,
                title: appLocalizations.sync,
              ),
            ),
          )
        else if (profile.type == ProfileType.url)
          IconButtonData(
            glyph: AppGlyphs.sync,
            tooltip: appLocalizations.sync,
            isLoading: isUpdating,
            onPressed: () => syncProfile(ref, profile),
          ),
        IconButtonData(
          glyph: AppGlyphs.eye,
          tooltip: appLocalizations.runtimeConfig,
          onPressed: () => _handlePreview(profile),
        ),
      ],
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: context.listInsets.page().copyWith(
              top: context.contentTopPadding,
              bottom: 20 + context.bottomInset,
            ),
            sliver: SliverMainAxisGroup(
              slivers: [
                SliverList.list(
                  children: [
                    _StatsGrid(
                      stats: switch (configCounts) {
                        final counts? => profileStatsOf(counts, providers),
                        null => null,
                      },
                    ),
                    if (profile.isBundle)
                      _BundleMembersSection(profile: profile)
                    else if (quota != null &&
                        !quota.fromProviders &&
                        quota.info.total > 0)
                      generateSection(
                        title: appLocalizations.subscriptionInfo,
                        items: [
                          ListItem(
                            title: SubscriptionInfoView(
                              subscriptionInfo: quota.info,
                            ),
                          ),
                        ],
                      ),
                    generateSection(
                      title: appLocalizations.profile,
                      items: [
                        _InfoRow(
                          label: appLocalizations.lastUpdated,
                          value: LastUpdateTimeText(
                            lastUpdateDate: profile.lastUpdateDate,
                          ),
                        ),
                        if (profile.type != ProfileType.custom)
                          _InfoRow(
                            label: appLocalizations.extendScript,
                            value: Text(scriptLabel ?? appLocalizations.none),
                          ),
                      ],
                    ),
                  ],
                ),
                if (proxyProviders.isNotEmpty)
                  ExternalProvidersSliver(
                    providers: proxyProviders,
                    title: appLocalizations.proxyProviders,
                  ),
                if (otherProviders.isNotEmpty)
                  ExternalProvidersSliver(providers: otherProviders),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _StatsGrid extends StatelessWidget {
  const _StatsGrid({required this.stats});

  final ProfileStats? stats;

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final stats = this.stats;
    final tiles = [
      (appLocalizations.proxyGroup, stats?.groups),
      (appLocalizations.proxies, stats?.proxies),
      (appLocalizations.rules, stats?.rules),
      (appLocalizations.providers, stats?.providers),
    ];
    Widget rowOf(Iterable<(String, int?)> pair) {
      return Row(
        spacing: _statSpacing,
        children: [
          for (final (label, value) in pair)
            Expanded(
              child: _StatTile(label: label, value: value?.toString() ?? '-'),
            ),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: infoSectionContentGap),
      child: Column(
        spacing: _statSpacing,
        children: [rowOf(tiles.take(2)), rowOf(tiles.skip(2))],
      ),
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: context.listInsets.leading,
        vertical: listRowVerticalPadding,
      ),
      decoration: ShapeDecoration(
        color: context.raisedSurfaceLevel.colorOf(colorScheme),
        shape: AppShape.all(AppCorner.lg),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 2,
        children: [
          Text(
            value,
            maxLines: 1,
            style: AppTextStyle.title2
                .of(context, emphasized: true)
                .copyWith(color: colorScheme.onSurface),
          ),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.footnote
                .of(context)
                .copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final Widget value;

  @override
  Widget build(BuildContext context) {
    return ListItem(
      title: Text(label),
      trailing: DefaultTextStyle.merge(
        style: AppTextStyle.subheadline
            .of(context)
            .copyWith(color: context.colorScheme.onSurfaceVariant),
        child: value,
      ),
    );
  }
}

/// What a merge is made of, one row per subscription with the bar its own
/// plan deserves, and one sync for all of them.
class _BundleMembersSection extends ConsumerWidget {
  const _BundleMembersSection({required this.profile});

  final Profile profile;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appLocalizations = context.appLocalizations;
    final profiles = ref.watch(profilesProvider);
    final rows = <Widget>[];
    for (final member in profile.bundleMembers) {
      final target = profiles.getProfile(member.id);
      if (target == null) {
        continue;
      }
      final info = target.subscriptionInfo;
      rows.add(
        ListItem(
          title: ChipTitle(
            title: target.realLabel,
            chip: member.proxies > 0 ? member.proxies.compact : null,
            expire: info?.expireDate,
            permanent: (info?.total ?? 0) > 0,
          ),
          subtitle: info == null || !info.hasUsage
              ? null
              : _MemberUsage(info: info),
          trailing: LastUpdateTimeText(
            lastUpdateDate: target.lastUpdateDate,
            compact: true,
            style: context.listCaptionStyle,
          ),
        ),
      );
    }
    if (rows.isEmpty) {
      return const SizedBox.shrink();
    }
    final updating = ref.watch(isUpdatingProvider(profile.updatingKey));
    return generateSection(
      title: appLocalizations.mergeMembers,
      actions: [
        IconButtonData(
          glyph: AppGlyphs.sync,
          tooltip: appLocalizations.sync,
          isLoading: updating,
          onPressed: updating
              ? null
              : () => unawaited(
                  globalState.loadingRun(
                    () => ref
                        .read(bundlesActionProvider.notifier)
                        .generateBundle(profile.id, refresh: true),
                    tag: LoadingTag.profiles,
                    title: appLocalizations.sync,
                  ),
                ),
        ),
      ],
      items: rows,
    );
  }
}

/// One subscription's share of its own plan, as a bar rather than a number
/// alone.
class _MemberUsage extends StatelessWidget {
  const _MemberUsage({required this.info});

  final SubscriptionInfo info;

  @override
  Widget build(BuildContext context) {
    final used = info.upload + info.download;
    final share = info.total > 0
        ? (used / info.total).clamp(0.0, 1.0).toDouble()
        : 0.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        Text(
          info.total > 0
              ? '${used.traffic.show} / ${info.total.traffic.show}'
              : used.traffic.show,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        if (info.total > 0)
          LinearProgressIndicator(
            minHeight: 4,
            value: share,
            backgroundColor: context.colorScheme.primary.opacity15,
          ),
      ],
    );
  }
}
