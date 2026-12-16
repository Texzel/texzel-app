import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/models/recordings/recordings_models.dart';
import 'package:omi/pages/recordings/recordings_controller.dart';

/// How the phone's copy of one recording stands with the server, from the upload state. Only states the upload can really be in.
enum PhoneSendState {
  /// The server has the audio.
  delivered,

  /// On its way now.
  sending,

  /// Waiting for its turn or for a network. Nothing is wrong.
  waiting,

  /// The last try failed. The owner can send it again.
  failed,

  /// There is no server connector for it (no server set up, or the file cannot be sent).
  none,
}

/// The state of [c] for the server connector alone.
PhoneSendState sendStateOf(RecordingsController controller, Conversation c) {
  if (!TexzelAccess.isSetUp()) return PhoneSendState.none;
  for (final s in controller.integrationStatuses(c)) {
    if (s.name != TexzelAccess.connectorName) continue;
    return switch (s.state) {
      IntegrationUploadState.delivered => PhoneSendState.delivered,
      IntegrationUploadState.uploading => PhoneSendState.sending,
      IntegrationUploadState.queued || IntegrationUploadState.pending => PhoneSendState.waiting,
      IntegrationUploadState.failed => PhoneSendState.failed,
      IntegrationUploadState.unavailable => PhoneSendState.none,
    };
  }
  return PhoneSendState.none;
}

/// How many recordings on this phone the server has not confirmed yet (waiting or sending). Failed ones are counted apart.
({int waiting, int failed}) waitingUploads(RecordingsController controller) {
  var waiting = 0, failed = 0;
  if (!TexzelAccess.isSetUp()) return (waiting: 0, failed: 0);
  for (final b in controller.batches) {
    for (final c in b.finalizedRecordings) {
      switch (sendStateOf(controller, c)) {
        case PhoneSendState.waiting || PhoneSendState.sending:
          waiting++;
        case PhoneSendState.failed:
          failed++;
        default:
      }
    }
  }
  return (waiting: waiting, failed: failed);
}
