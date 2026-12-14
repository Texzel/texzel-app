import 'dart:async';
import 'dart:typed_data';

import 'package:opus_dart/opus_dart.dart';
import 'package:record/record.dart';

/// Where a memo's packets come from: 20 ms Opus packets at 16 kHz mono, the same frames the
/// wearable's recordings are made of.
abstract class MemoPacketSource {
  Future<bool> hasPermission();

  /// Starts capturing. The stream ends after [stop].
  Stream<Uint8List> packets();
  Future<void> stop();
}

/// The phone's own microphone. Opus has to be initialised first (`initOpus` runs at app
/// start, as for the recording cropper).
///
/// This is the one piece of the memo path that needs a device: the rest is tested against a
/// fake source.
class PhoneMicSource implements MemoPacketSource {
  PhoneMicSource({AudioRecorder? recorder}) : _recorder = recorder ?? AudioRecorder();

  final AudioRecorder _recorder;
  SimpleOpusEncoder? _encoder;
  StreamController<Uint8List>? _out;
  StreamSubscription<Uint8List>? _pcm;

  static const _frameBytes = 320 * 2; // 20 ms of 16 bit mono at 16 kHz

  @override
  Future<bool> hasPermission() => _recorder.hasPermission();

  @override
  Stream<Uint8List> packets() {
    final out = StreamController<Uint8List>();
    _out = out;
    unawaited(_begin(out));
    return out.stream;
  }

  Future<void> _begin(StreamController<Uint8List> out) async {
    try {
      final encoder = SimpleOpusEncoder(sampleRate: 16000, channels: 1, application: Application.voip);
      _encoder = encoder;
      final pcm = await _recorder.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: 16000,
        numChannels: 1,
      ));
      final pending = BytesBuilder(copy: false);
      _pcm = pcm.listen((chunk) {
        pending.add(chunk);
        var bytes = pending.takeBytes();
        var offset = 0;
        while (bytes.length - offset >= _frameBytes) {
          final frame = Int16List.sublistView(Uint8List.fromList(bytes.sublist(offset, offset + _frameBytes)));
          offset += _frameBytes;
          if (!out.isClosed) out.add(encoder.encode(input: frame));
        }
        if (offset < bytes.length) pending.add(bytes.sublist(offset));
      }, onError: out.addError);
    } catch (e) {
      out.addError(e);
      await out.close();
    }
  }

  @override
  Future<void> stop() async {
    await _pcm?.cancel();
    _pcm = null;
    await _recorder.stop();
    _encoder?.destroy();
    _encoder = null;
    await _out?.close();
    _out = null;
  }
}
