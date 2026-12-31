import 'dart:io';
import 'package:just_audio/just_audio.dart';

class LazyAudioSource extends StreamAudioSource {
  final Future<String> Function() resolveUrl;
  final Map<String, String>? headers;
  String? _resolvedUrl;

  LazyAudioSource({
    required this.resolveUrl,
    this.headers,
    super.tag,
  });

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    _resolvedUrl ??= await resolveUrl();

    if (_resolvedUrl!.startsWith('file://')) {
      final file = File(_resolvedUrl!.replaceFirst('file://', ''));
      final length = await file.length();
      final stream = file.openRead(start ?? 0, end);
      return StreamAudioResponse(
        sourceLength: length,
        contentLength:
            (end != null ? end - (start ?? 0) : length - (start ?? 0)),
        offset: start ?? 0,
        stream: stream,
        contentType: 'audio/mpeg',
      );
    }

    final client = HttpClient();
    final request = await client.getUrl(Uri.parse(_resolvedUrl!));

    headers?.forEach((key, value) {
      request.headers.set(key, value);
    });

    if (start != null || end != null) {
      // just_audio uses an exclusive end. HTTP byte ranges are inclusive.
      request.headers
          .set('range', 'bytes=${start ?? 0}-${end == null ? '' : end - 1}');
    }

    final response = await request.close();
    client.close();
    if (response.statusCode != HttpStatus.ok &&
        response.statusCode != HttpStatus.partialContent) {
      await response.drain<void>();
      throw HttpException('Audio request failed (${response.statusCode})');
    }
    final range = RegExp(r'^bytes (\d+)-(\d+)/(\d+|\*)$').firstMatch(
        response.headers.value(HttpHeaders.contentRangeHeader) ?? '');
    final offset = range == null ? null : int.parse(range[1]!);
    final length = response.contentLength >= 0 ? response.contentLength : null;
    // A server may ignore Range and return the whole file. Preserve that 200
    // response so the player can skip bytes itself instead of playing from zero.
    return StreamAudioResponse(
      sourceLength: range == null ? length : int.tryParse(range[3]!),
      contentLength:
          range == null ? length : int.parse(range[2]!) - offset! + 1,
      offset: offset,
      stream: response,
      contentType: response.headers.contentType?.mimeType ?? 'audio/webm',
    );
  }
}
