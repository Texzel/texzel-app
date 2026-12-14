import 'dart:async';

/// One event of a server sent event stream.
class SseEvent {
  const SseEvent({required this.event, required this.data, this.id = ''});
  final String event;
  final String data;
  final String id;
}

/// Reads the lines of a `text/event-stream` body. A blank line ends an event; a line that starts with `:` is a comment (the keepalive of the server);
/// `data:` lines of one event are joined with a new line. An event with no data is dropped. The `retry:` field is not used: the service sets its own wait.
///
/// This is a transformer and not an `async*` function on purpose: cancelling the subscription of an `async*` stream waits for its next `yield`, and a
/// stream that is quiet would keep the connection open. A transformer passes the cancel straight to the connection.
Stream<SseEvent> parseSse(Stream<String> lines) {
  var event = '';
  var id = '';
  final data = <String>[];
  return lines.transform(StreamTransformer<String, SseEvent>.fromHandlers(handleData: (raw, sink) {
    final line = raw.endsWith('\r') ? raw.substring(0, raw.length - 1) : raw;
    if (line.isEmpty) {
      if (data.isNotEmpty) sink.add(SseEvent(event: event.isEmpty ? 'message' : event, data: data.join('\n'), id: id));
      event = '';
      id = '';
      data.clear();
      return;
    }
    if (line.startsWith(':')) return;
    final colon = line.indexOf(':');
    final field = colon < 0 ? line : line.substring(0, colon);
    var value = colon < 0 ? '' : line.substring(colon + 1);
    if (value.startsWith(' ')) value = value.substring(1);
    switch (field) {
      case 'event':
        event = value;
      case 'data':
        data.add(value);
      case 'id':
        id = value;
    }
  }));
}
