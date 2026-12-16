import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';

/// What the owner has set up. Home shows a different first part for each.
enum SetupState {
  /// No recorder and no server. Home shows two plain steps.
  firstRun,

  /// A recorder, no server. Home shows the recorder, its sync and its latest recordings, and a quiet line about the server.
  recorderOnly,

  /// A server, no recorder (a memo, a folder or another phone's relay feeds it).
  serverOnly,

  /// Both.
  both;

  /// [server] is what was set up, not whether it answers now: a refused token is still a server that was set up.
  static SetupState of({required bool hasRecorder, required ServerLink server}) {
    final hasServer = server != ServerLink.none;
    if (hasRecorder && hasServer) return both;
    if (hasRecorder) return recorderOnly;
    return hasServer ? serverOnly : firstRun;
  }

  /// Reads what is saved on this phone. A recorder was set up once it was paired over Bluetooth, which the phone remembers.
  static SetupState read([SharedPreferencesUtil? prefs]) {
    final p = prefs ?? SharedPreferencesUtil();
    return of(hasRecorder: p.btDevice.id.isNotEmpty, server: TexzelAccess.link(p));
  }

  bool get hasServer => this == serverOnly || this == both;
  bool get hasRecorder => this == recorderOnly || this == both;
}
