import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

enum SpeedTestPhase { connecting, latency, download, upload, done }

class SpeedTestSample {
  const SpeedTestSample({
    required this.phase,
    this.progress = 0,
    this.speed = 0,
    this.latency = 0,
    this.jitter = 0,
    this.download = 0,
    this.upload = 0,
    this.error = '',
  });

  final SpeedTestPhase phase;
  final double progress;
  final double speed;
  final double latency;
  final double jitter;
  final double download;
  final double upload;
  final String error;

  bool get isFinished => phase == SpeedTestPhase.done;

  SpeedTestSample copyWith({
    SpeedTestPhase? phase,
    double? progress,
    double? speed,
    double? latency,
    double? jitter,
    double? download,
    double? upload,
    String? error,
  }) => SpeedTestSample(
    phase: phase ?? this.phase,
    progress: progress ?? this.progress,
    speed: speed ?? this.speed,
    latency: latency ?? this.latency,
    jitter: jitter ?? this.jitter,
    download: download ?? this.download,
    upload: upload ?? this.upload,
    error: error ?? this.error,
  );
}

/// Measures the live proxy through its mixed port: Cloudflare answers both
/// the download and the upload probes without a native speed test in the core.
class SpeedTestEngine {
  SpeedTestEngine({required this.mixedPort});

  static const _host = 'https://speed.cloudflare.com';
  static const _latencyRounds = 5;
  static const _downloadBytes = 25 * 1024 * 1024;
  static const _uploadBytes = 4 * 1024 * 1024;
  static const _chunkBytes = 64 * 1024;
  static const _sampleGap = Duration(milliseconds: 180);
  static const _phaseSpan = Duration(seconds: 8);
  static const _latencyShare = 0.08;
  static const _downloadShare = 0.46;
  static const _uploadShare = 0.46;

  final int? mixedPort;
  CancelToken? _token;

  Dio _dio() {
    final client = HttpClient();
    client.badCertificateCallback = (_, _, _) => false;
    client.findProxy = (_) =>
        mixedPort == null ? 'DIRECT' : 'PROXY localhost:$mixedPort';
    return Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 15),
        sendTimeout: const Duration(seconds: 15),
      ),
    )..httpClientAdapter = IOHttpClientAdapter(createHttpClient: () => client);
  }

  Uri _downUri(int bytes) => Uri.parse(
    '$_host/__down?bytes=$bytes&measId=${DateTime.now().microsecondsSinceEpoch}',
  );

  void cancel() => _token?.cancel();

  Stream<SpeedTestSample> run() {
    final events = StreamController<SpeedTestSample>();
    unawaited(
      _execute(events.add)
          .then(
            events.add,
            onError: (_) {
              events.add(
                const SpeedTestSample(
                  phase: SpeedTestPhase.done,
                  progress: 1,
                  error: 'network',
                ),
              );
            },
          )
          .whenComplete(() => events.close()),
    );
    return events.stream;
  }

  Future<SpeedTestSample> _execute(void Function(SpeedTestSample) emit) async {
    final dio = _dio();
    final token = CancelToken();
    _token = token;
    var sample = const SpeedTestSample(phase: SpeedTestPhase.connecting);
    emit(sample);
    try {
      final delays = <double>[];
      for (var round = 0; round < _latencyRounds; round++) {
        final watch = Stopwatch()..start();
        await dio.getUri<List<int>>(
          _downUri(0),
          options: Options(responseType: ResponseType.bytes),
          cancelToken: token,
        );
        watch.stop();
        delays.add(watch.elapsedMicroseconds / 1000);
        sample = sample.copyWith(
          phase: SpeedTestPhase.latency,
          progress: _latencyShare * (round + 1) / _latencyRounds,
        );
        emit(sample);
      }
      var drift = 0.0;
      for (var i = 1; i < delays.length; i++) {
        drift += (delays[i] - delays[i - 1]).abs();
      }
      sample = sample.copyWith(
        latency: delays.reduce(min),
        jitter: drift / max(1, delays.length - 1),
      );
      emit(sample);

      sample = await _measure(
        dio,
        token,
        sample,
        emit,
        start: _latencyShare,
        share: _downloadShare,
        send: false,
      );
      emit(sample);
      sample = await _measure(
        dio,
        token,
        sample,
        emit,
        start: _latencyShare + _downloadShare,
        share: _uploadShare,
        send: true,
      );
      emit(sample);
    } on DioException catch (error) {
      if (!CancelToken.isCancel(error)) {
        sample = sample.copyWith(error: 'network');
      }
    } catch (_) {
      sample = sample.copyWith(error: 'network');
    } finally {
      dio.close();
      _token = null;
    }
    return sample.copyWith(phase: SpeedTestPhase.done, progress: 1, speed: 0);
  }

  Future<SpeedTestSample> _measure(
    Dio dio,
    CancelToken token,
    SpeedTestSample sample,
    void Function(SpeedTestSample) emit, {
    required double start,
    required double share,
    required bool send,
  }) async {
    var current = sample.copyWith(
      phase: send ? SpeedTestPhase.upload : SpeedTestPhase.download,
      speed: 0,
    );
    final watch = Stopwatch()..start();
    var lastEmit = DateTime.now();
    var transferred = 0;
    var finished = 0.0;

    void onProgress(int count, [int? total]) {
      transferred = count;
      final elapsed = watch.elapsedMicroseconds / 1e6;
      final speed = elapsed > 0 ? transferred * 8 / elapsed : 0.0;
      final phaseProgress =
          (watch.elapsedMicroseconds / _phaseSpan.inMicroseconds)
              .clamp(0.0, 1.0)
              .toDouble();
      current = current.copyWith(
        progress: start + share * phaseProgress,
        speed: speed,
      );
      final now = DateTime.now();
      if (now.difference(lastEmit) >= _sampleGap) {
        lastEmit = now;
        emit(current);
      }
    }

    try {
      if (send) {
        final body = Uint8List(_uploadBytes);
        await dio.postUri<void>(
          Uri.parse('$_host/__up'),
          data: Stream.fromIterable([
            for (var offset = 0; offset < body.length; offset += _chunkBytes)
              Uint8List.sublistView(
                body,
                offset,
                min(offset + _chunkBytes, body.length),
              ),
          ]),
          options: Options(
            sendTimeout: _phaseSpan,
            headers: {
              HttpHeaders.contentTypeHeader: 'application/octet-stream',
            },
          ),
          cancelToken: token,
          onSendProgress: onProgress,
        );
      } else {
        final response = await dio.getUri<ResponseBody>(
          _downUri(_downloadBytes),
          options: Options(responseType: ResponseType.stream),
          cancelToken: token,
        );
        await for (final chunk in response.data!.stream) {
          onProgress(transferred + chunk.length);
          if (watch.elapsed >= _phaseSpan) {
            token.cancel();
            break;
          }
        }
      }
      final elapsed = watch.elapsedMicroseconds / 1e6;
      finished = elapsed > 0 ? transferred * 8 / elapsed : 0;
    } on DioException catch (error) {
      if (!CancelToken.isCancel(error)) rethrow;
    } finally {
      watch.stop();
    }
    return send
        ? current.copyWith(upload: finished, speed: 0)
        : current.copyWith(download: finished, speed: 0);
  }
}
