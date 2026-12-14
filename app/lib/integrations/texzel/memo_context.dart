import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_connector.dart';
import 'package:omi/integrations/integration_recording.dart';

/// The audio around a memo (`class: context`). The server reads what the owner said in the
/// memo together with what was said just before it, so the recordings of the 10 minutes
/// before the press are sent as `context` for that memo, ahead of ordinary work.
class MemoContext {
  MemoContext._();

  static const defaultWindow = Duration(minutes: 10);

  /// Recordings that were still going on, or ended, inside the window before [pressedAt],
  /// newest first ("what I just said" is at the end).
  static List<IntegrationRecording> around(List<IntegrationRecording> all, DateTime pressedAt,
      {Duration window = defaultWindow}) {
    final from = pressedAt.subtract(window);
    final hit = [
      for (final r in all)
        if (r.id != null && r.startTime.isBefore(pressedAt) && r.endTime.isAfter(from)) r
    ]..sort((a, b) => b.startTime.compareTo(a.startTime));
    return hit;
  }

  /// Tags those recordings so the connector closes them as `context` for [memoId]. Returns
  /// how many were tagged. A recording already delivered keeps its class on the server; only
  /// recordings still to be sent are worth tagging.
  static Future<int> mark(SharedPreferencesUtil prefs, String memoId, DateTime pressedAt, List<IntegrationRecording> all,
      {Duration window = defaultWindow}) async {
    var count = 0;
    for (final r in around(all, pressedAt, window: window)) {
      final id = TexzelServerConnector.recordingIdOf(r);
      if (prefs.isDeliveredToTexzelServer(id)) continue;
      await prefs.setTexzelClass(id, TexzelClassFields.encode(klass: 'context', contextFor: memoId));
      count++;
    }
    return count;
  }
}
