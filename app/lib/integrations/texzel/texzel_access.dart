import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/connectors/texzel_server/server_pins.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_connector.dart';
import 'package:omi/integrations/texzel/memo_controller.dart';
import 'package:omi/integrations/texzel/memo_lane.dart';
import 'package:omi/integrations/texzel/offline_list.dart';
import 'package:omi/integrations/texzel/phone_memo_source.dart';
import 'package:omi/integrations/texzel/queue_vault.dart';
import 'package:omi/integrations/texzel/watch/watch_service.dart';
import 'package:omi/services/recordings_manager.dart';
import 'package:omi/integrations/integration_recording.dart';
import 'package:omi/utils/audio/sync_notification.dart';
import 'package:omi/utils/logger.dart';
import 'package:path_provider/path_provider.dart';

export 'package:omi/integrations/connectors/texzel_server/server_pins.dart' show serverCertificateChangedText;
export 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart' show ConnectionCheck, TexzelServerApi;

/// None: no server was set up. Connected: set up and switched on. Refused: set up, but switched off (the server refused the token, or
/// the owner turned it off); the screens stay and Home says "Connect again".
enum ServerLink { none, connected, refused }

/// What the screens outside `lib/integrations` may ask about the owner's Texzel server.
/// They never import a connector (`architecture_boundaries_test.dart`); they come through here.
class TexzelAccess {
  TexzelAccess._();

  /// Server address and token are set and the connection is switched on.
  static bool isConnected([SharedPreferencesUtil? prefs]) {
    final p = prefs ?? SharedPreferencesUtil();
    return p.texzelServerEnabled &&
        TexzelServerApi.normalizeBase(p.texzelServerUrl).isNotEmpty &&
        p.texzelServerToken.isNotEmpty;
  }

  /// A server address and a token are saved. This says nothing about whether the server answers now or still accepts the
  /// token: the bottom bar and the server screens depend on this and on nothing else. The token is cleared only by
  /// [disconnect], so a refused token keeps the screens and Home offers to connect again.
  static bool isSetUp([SharedPreferencesUtil? prefs]) {
    final p = prefs ?? SharedPreferencesUtil();
    return TexzelServerApi.normalizeBase(p.texzelServerUrl).isNotEmpty && p.texzelServerToken.isNotEmpty;
  }

  /// Where the connection stands, from what is saved. [ServerLink.refused] is a server that was set up and then switched
  /// off, which the upload does when the server refuses the token.
  static ServerLink link([SharedPreferencesUtil? prefs]) {
    final p = prefs ?? SharedPreferencesUtil();
    if (!isSetUp(p)) return ServerLink.none;
    return p.texzelServerEnabled ? ServerLink.connected : ServerLink.refused;
  }

  /// Counts up when the connection is saved, changed or removed from a screen, so the shell can read it again.
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  /// A client for the saved connection (screens that read from the server).
  static TexzelServerApi api([SharedPreferencesUtil? prefs]) {
    final p = prefs ?? SharedPreferencesUtil();
    return TexzelServerApi(baseUrl: p.texzelServerUrl, token: p.texzelServerToken, pins: ServerPins.parse(p.texzelServerPins));
  }

  /// The Test button for an address and token that are not saved yet.
  static Future<ConnectionCheck> test(String url, String token, {TexzelServerApi? api}) async {
    final client = api ?? TexzelServerApi(baseUrl: url, token: token);
    try {
      return await client.test();
    } finally {
      client.dispose();
    }
  }

  /// Saves the connection. A different server address starts again: what the old server
  /// confirmed says nothing about the new one, so the delivered list and the unfinished
  /// sends are cleared (the audio on the phone is untouched).
  static Future<void> save(SharedPreferencesUtil prefs, {required String url, required String token}) async {
    final normalized = TexzelServerApi.normalizeBase(url);
    final moved = normalized != TexzelServerApi.normalizeBase(prefs.texzelServerUrl);
    await prefs.setTexzelServerUrl(normalized);
    await prefs.setTexzelServerToken(token.trim());
    if (moved) {
      await prefs.setTexzelServerPins(''); // the pins belong to the server that gave them
      prefs.texzelServerDelivered = [];
      await prefs.clearIncompleteTexzelServerUploads();
      OfflineList.forget(); // the saved recordings list belongs to the old server
      await WatchService.current?.serverChanged();
    }
    prefs.texzelServerEnabled = true;
    changes.value++;
  }

  static Future<void> disconnect(SharedPreferencesUtil prefs) async {
    prefs.texzelServerEnabled = false;
    await prefs.setTexzelServerToken('');
    await prefs.clearIncompleteTexzelServerUploads();
    OfflineList.forget();
    changes.value++;
  }

  static String get connectorName => TexzelServerConnector.connectorName;

  /// The id the server keeps for a recording the phone uploaded, made from the recording's upload key by the same
  /// function the upload uses. Two lists join on this id and on nothing else (never by time). Null when the key is
  /// empty or missing.
  static String? serverIdOf(String? uploadKey) {
    if (uploadKey == null || uploadKey.isEmpty) return null;
    return TexzelServerConnector.recordingIdOf(IntegrationRecording(
      id: uploadKey,
      audioPath: '',
      startTime: DateTime.fromMillisecondsSinceEpoch(0),
      duration: Duration.zero,
    ));
  }
}

/// Owns the Memo lane and its button for the life of the process.
class MemoService {
  MemoService._(this.lane, this.controller);

  final MemoLane lane;
  final MemoController controller;

  static MemoService? _instance;
  static Future<MemoService>? _starting;
  static StreamSubscription<Object?>? _connectivity;

  static MemoService? get current => _instance;

  /// Builds the lane once, sends memos a restart interrupted, and re-tries at once on every
  /// network change. Safe to call again.
  static Future<MemoService> start([SharedPreferencesUtil? prefs]) => _starting ??= _build(prefs ?? SharedPreferencesUtil());

  static Future<MemoService> _build(SharedPreferencesUtil prefs) async {
    final docs = await getApplicationDocumentsDirectory();
    final lane = MemoLane(
      spool: Directory('${docs.path}/memos'),
      vault: QueueVault(SecureQueueKeys()),
      apiFactory: () => TexzelAccess.api(prefs),
      onWaiting: (_) => unawaited(SyncNotification.memoWaiting()),
      onConfirmed: (_) => unawaited(SyncNotification.memoSent()),
      onStopped: (_, message) => unawaited(SyncNotification.memoStopped(message)),
    );
    final controller = MemoController(
      lane: lane,
      source: PhoneMicSource(),
      prefs: prefs,
      recordings: () async {
        final batches = await RecordingsManager().getBatchesWithRetention();
        return [
          for (final b in batches)
            for (final c in b.finalizedRecordings) IntegrationRecording.fromConversation(c)
        ];
      },
    );
    _instance = MemoService._(lane, controller);
    try {
      await lane.resume();
    } catch (e) {
      Logger.error('Memo lane: resume failed: $e');
    }
    _connectivity ??= Connectivity().onConnectivityChanged.listen((_) {
      lane.networkChanged();
      unawaited(TexzelServerConnector(prefs).networkChanged());
    });
    return _instance!;
  }
}
