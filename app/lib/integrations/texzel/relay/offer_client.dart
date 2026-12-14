import 'dart:async';

import 'package:omi/integrations/texzel/relay/relay_protocol.dart';

/// The relay's side of the `offer` request (texzel-server `protocol/models.py` CmdOffer and NoteOffer): ask a recorder what it holds that it
/// would hand over now, a page of [offerPage] entries at a time, until every entry is in.
///
/// One client belongs to one link. A recorder on firmware that does not know the command never answers the first page; the client then
/// says so once ([supported] turns false) and the link uses the segment records the recorder notifies after a connect instead.
class OfferClient {
  OfferClient({this.timeout = const Duration(seconds: 3)});

  /// How long to wait for a page before the recorder is taken not to know the command.
  final Duration timeout;

  /// False once the first page of an ask went unanswered.
  bool supported = true;

  int _tag = 0;

  /// The recorder's offer for [reason]: its segment index entries as the `segment` message (protocol and device id added, `size` kept), in the
  /// recorder's send order. Null when the recorder did not answer (the command is not known to it); a page that goes missing later returns
  /// what came before it, and the rest is offered on the next pass.
  Future<List<Map<String, dynamic>>?> ask({
    required String deviceId,
    required String reason,
    required Stream<Map<String, dynamic>> events,
    required Future<void> Function(Map<String, Object?> command) write,
  }) async {
    if (!supported) return null;
    final tag = _tag = (_tag + 1) & 0xFFFF;
    final pages = <NoteOffer>[];
    Completer<void>? arrived;
    final sub = events.listen((m) {
      if (m['note'] != 'offer' || m['tag'] != tag) return;
      final n = Note.parse(m);
      if (n is NoteOffer) pages.add(n);
      arrived?.complete();
      arrived = null;
    });
    try {
      final out = <Map<String, dynamic>>[];
      var start = 0;
      while (true) {
        pages.clear();
        await write(Commands.offer(reason, start, tag));
        final page = await _page(pages, start, () => arrived ??= Completer<void>());
        if (page == null) {
          if (start == 0) {
            supported = false;
            return null;
          }
          return out;
        }
        for (final s in page.segments) {
          out.add({...s, 'protocol': protocolVersion, 'device_id': deviceId});
        }
        start += page.segments.length;
        if (page.segments.isEmpty || start >= page.total) return out;
      }
    } finally {
      await sub.cancel();
    }
  }

  Future<NoteOffer?> _page(List<NoteOffer> pages, int start, Completer<void> Function() wait) async {
    final deadline = DateTime.now().add(timeout);
    while (true) {
      for (final p in pages) {
        if (p.start == start) return p;
      }
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) return null;
      try {
        await wait().future.timeout(left);
      } on TimeoutException {
        return null;
      }
    }
  }
}
