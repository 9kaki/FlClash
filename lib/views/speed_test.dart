import 'dart:async';
import 'dart:math' as math;

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/common/speed_test.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

const _chartCapacity = 48;
const _chartMinScale = 512 * 1024.0;

String speedTextOf(double bps) => bps > 0 ? '${(bps / 8).traffic.show}/s' : '—';

String phaseTextOf(BuildContext context, SpeedTestPhase phase) {
  final l = context.appLocalizations;
  return switch (phase) {
    SpeedTestPhase.connecting => l.speedTestConnecting,
    SpeedTestPhase.latency => l.delay,
    SpeedTestPhase.download => l.download,
    SpeedTestPhase.upload => l.upload,
    SpeedTestPhase.done => l.speedTestDone,
  };
}

class SpeedTestView extends ConsumerStatefulWidget {
  const SpeedTestView({super.key, this.initialProxy, this.groupName});

  final String? initialProxy;
  final String? groupName;

  @override
  ConsumerState<SpeedTestView> createState() => _SpeedTestViewState();
}

class _SpeedTestViewState extends ConsumerState<SpeedTestView> {
  SpeedTestSample _sample = const SpeedTestSample(
    phase: SpeedTestPhase.connecting,
  );
  StreamSubscription<SpeedTestSample>? _subscription;
  SpeedTestEngine? _engine;
  final List<double> _points = [];
  var _revision = 0;
  var _running = false;
  String? _proxy;

  @override
  void initState() {
    super.initState();
    _proxy = widget.initialProxy;
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    _engine?.cancel();
    super.dispose();
  }

  int get _mixedPort =>
      ref.read(patchClashConfigProvider.select((state) => state.mixedPort));

  List<Group> get _groups =>
      ref.read(proxiesListStateProvider.select((state) => state.groups));

  void _selectProxy(String name) {
    final groupName = widget.groupName;
    if (groupName == null) return;
    ref
        .read(proxiesActionProvider.notifier)
        .changeProxyDebounce(groupName, name);
  }

  Future<void> _pickOutbound() async {
    final groupName = widget.groupName;
    final group = _groups.where((item) => item.name == groupName).firstOrNull;
    if (group == null) return;
    final picked = await showSheet<String>(
      context: context,
      builder: (_) => _OutboundSheet(group: group, selected: _proxy),
    );
    if (picked == null || !mounted || picked == _proxy) return;
    setState(() => _proxy = picked);
  }

  void _start() {
    if (_running) return;
    final proxy = _proxy;
    if (proxy != null) _selectProxy(proxy);
    setState(() {
      _running = true;
      _points.clear();
      _revision++;
      _sample = const SpeedTestSample(phase: SpeedTestPhase.connecting);
    });
    final engine = SpeedTestEngine(
      mixedPort: ref.read(isStartProvider) ? _mixedPort : null,
    );
    _engine = engine;
    _subscription = engine.run().listen(
      _handle,
      onDone: () {
        if (mounted) setState(() => _running = false);
      },
    );
  }

  void _handle(SpeedTestSample sample) {
    if (!mounted) return;
    setState(() {
      _sample = sample;
      if (sample.speed > 0) {
        _points.add(sample.speed);
        if (_points.length > _chartCapacity) _points.removeAt(0);
        _revision++;
      }
    });
  }

  Widget _figure(BuildContext context) {
    final l = context.appLocalizations;
    final sample = _sample;
    final bps = sample.phase == SpeedTestPhase.done
        ? sample.download
        : sample.speed;
    final label = sample.error.isNotEmpty
        ? l.speedTestFailed
        : phaseTextOf(context, sample.phase);
    return Column(
      children: [
        const SizedBox(height: 24),
        Text(
          bps > 0 ? (bps / 8).traffic.value : '—',
          maxLines: 1,
          style: AppTextStyle.display.of(context),
        ),
        Text(
          bps > 0 ? '${(bps / 8).traffic.unit}/s' : l.speedTestIdleUnit,
          maxLines: 1,
          style: AppTextStyle.subheadline
              .of(context)
              .copyWith(color: context.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 12),
        Text(
          label,
          maxLines: 1,
          style: AppTextStyle.subheadline
              .of(context, emphasized: true)
              .copyWith(
                color: sample.error.isNotEmpty
                    ? context.colorScheme.error
                    : context.colorScheme.primary,
              ),
        ),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: LinearProgressIndicator(
            value: sample.progress.clamp(0.0, 1.0),
          ),
        ),
      ],
    );
  }

  Widget _chart(BuildContext context) {
    final values = List<double>.of(_points);
    if (values.length < 2) {
      values.addAll([0.0, 0.0]);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: SizedBox(
        height: 132,
        child: LineChart.monotone(
          values: values,
          revision: _revision,
          capacity: _chartCapacity,
          minScale: _chartMinScale,
          color: context.colorScheme.primary,
        ),
      ),
    );
  }

  Widget _results(BuildContext context) {
    final l = context.appLocalizations;
    final sample = _sample;
    return generateSection(
      title: l.speedTestResults,
      items: [
        ListItem(
          leading: const GlyphIcon(AppGlyphs.arrowDown),
          title: Text(l.download),
          trailing: Text(speedTextOf(sample.download)),
        ),
        ListItem(
          leading: const GlyphIcon(AppGlyphs.arrowUp),
          title: Text(l.upload),
          trailing: Text(speedTextOf(sample.upload)),
        ),
        ListItem(
          leading: const GlyphIcon(AppGlyphs.bolt),
          title: Text(l.delay),
          trailing: Text(
            sample.latency > 0 ? '${sample.latency.round()} ms' : '—',
          ),
        ),
        ListItem(
          leading: const GlyphIcon(AppGlyphs.radar),
          title: Text(l.speedTestJitter),
          trailing: Text(
            sample.jitter > 0 ? '${sample.jitter.round()} ms' : '—',
          ),
        ),
      ],
    );
  }

  Widget _outbound(BuildContext context) {
    final l = context.appLocalizations;
    return generateSection(
      title: l.speedTestOutbound,
      items: [
        ListItem(
          leading: const GlyphIcon(AppGlyphs.nodeGroup),
          title: Text(_proxy ?? l.speedTestCurrentOutbound),
          subtitle: Text(l.speedTestOutboundDesc),
          trailing: const GlyphIcon(AppGlyphs.chevronForward),
          onTap: widget.groupName == null ? null : _pickOutbound,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.appLocalizations;
    return Scaffold(
      title: l.speedTest,
      confirmationAction: IconButtonData(
        glyph: _running ? AppGlyphs.close : AppGlyphs.speed,
        tooltip: _running ? l.stop : l.speedTestStart,
        onPressed: _running ? () => _engine?.cancel() : _start,
      ),
      body: ListView(
        padding: context.listInsets.page(
          top: context.contentTopPadding,
          bottom: 16,
        ),
        children: [
          _figure(context),
          const SizedBox(height: 20),
          _chart(context),
          const SizedBox(height: 20),
          _results(context),
          _outbound(context),
          SizedBox(height: math.max(16, context.bottomInset)),
        ],
      ),
    );
  }
}

class _OutboundSheet extends StatelessWidget {
  const _OutboundSheet({required this.group, required this.selected});

  final Group group;
  final String? selected;

  @override
  Widget build(BuildContext context) {
    final l = context.appLocalizations;
    return Scaffold(
      title: l.speedTestOutbound,
      body: ListView(
        padding: context.listInsets.page(top: context.contentTopPadding),
        children: [
          generateSection(
            items: [
              for (final proxy in group.all)
                ListItem(
                  title: EmojiText(proxy.name, maxLines: 1),
                  trailing: proxy.name == selected
                      ? const GlyphIcon(AppGlyphs.check)
                      : null,
                  onTap: () => Navigator.of(context).pop(proxy.name),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
