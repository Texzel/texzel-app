import 'package:flutter/material.dart';
import 'package:omi/integrations/texzel/relay/release_keys.dart';
import 'package:omi/integrations/texzel/relay/relay_engine.dart';
import 'package:omi/integrations/texzel/relay/relay_service.dart';
import 'package:omi/integrations/texzel/texzel_access.dart' show serverCertificateChangedText;
import 'package:omi/integrations/texzel/seal/sealed_playback.dart';
import 'package:omi/pages/texzel/device_security.dart';
import 'package:omi/pages/texzel/recorder_pair_page.dart';
import 'package:omi/pages/texzel/sealed_player_page.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// Recorders (mock 13): what this phone holds, sees and can take over.
class RecordersPage extends StatelessWidget {
  const RecordersPage({super.key, this.engine});

  /// Tests pass their own engine; the app uses the running service's.
  final RelayEngine? engine;

  @override
  Widget build(BuildContext context) {
    final e = engine ?? RelayService.current?.engine;
    return Theme(
      data: MC.theme(context),
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Recorders'),
          actions: [
            if (e != null && e.revoked.isEmpty && e.relayId.isNotEmpty)
              Padding(padding: const EdgeInsets.only(right: 16), child: Center(child: MChip(e.serverReachable ? 'Reporting' : (e.certificateChanged ? 'Certificate changed' : 'Server not reachable'), kind: e.serverReachable ? ChipKind.ok : ChipKind.warn))),
          ],
        ),
        body: e == null
            ? const Padding(padding: EdgeInsets.all(16), child: Text('The relay is not running.', style: MC.meta))
            : StreamBuilder<void>(
                stream: e.changes,
                builder: (context, _) => _List(e),
              ),
      ),
    );
  }
}

class _List extends StatelessWidget {
  const _List(this.e);
  final RelayEngine e;

  String _free(int? b) => b == null ? '' : '${(b / 1e9).round()} GB free';

  String _held(RecorderView r) {
    final order = r.order;
    if (r.holderRank == null || r.holderRank! >= order.length) return 'Held by another relay';
    return 'Held by ${order[r.holderRank!]}';
  }

  @override
  Widget build(BuildContext context) {
    final rows = e.recorders();
    final near = rows.where((r) => r.state != RecorderState.away).toList();
    final away = rows.where((r) => r.state == RecorderState.away).toList();
    return ListView(children: [
      if (e.revoked.isNotEmpty) Padding(padding: const EdgeInsets.all(16), child: Text(e.revoked, style: MC.body)),
      if (e.revoked.isEmpty && e.certificateChanged) const Padding(padding: EdgeInsets.all(16), child: Text(serverCertificateChangedText, key: Key('certificate-changed'), style: MC.body)),
      if (e.releaseKeyChange != null) _KeyChangeCard(e, e.releaseKeyChange!),
      if (e.securityPatchWarning != null) Padding(padding: const EdgeInsets.all(16), child: Text(e.securityPatchWarning!, key: const Key('security-patch-warning'), style: MC.body)),
      SectionHeader('This phone', count: near.length),
      for (final r in near) _row(context, r),
      if (away.isNotEmpty) ...[
        const SizedBox(height: 12),
        SectionHeader('Away', count: away.length),
        for (final r in away) _row(context, r),
      ],
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: Text('Connect here puts this phone first in the order, on the server and on the recorder, and takes the recorder over now.', style: MC.meta),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Row(children: [
          MButton('Pair a recorder', key: const Key('pair-a-recorder'), height: 28, onPressed: () {
            final inRange = rows.where((r) => r.state == RecorderState.inRange);
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => RecorderPairPage(recorderId: inRange.isEmpty ? null : inRange.first.id)));
          }),
        ]),
      ),
    ]);
  }

  Widget _row(BuildContext context, RecorderView r) {
    final facts = <Widget>[
      switch (r.state) {
        RecorderState.held => const MChip('Held', kind: ChipKind.ok),
        RecorderState.inRange => const MChip('In range', kind: ChipKind.proc),
        RecorderState.stock => const MChip('Seen', kind: ChipKind.proc),
        RecorderState.away => const MChip('Away', kind: ChipKind.warn),
      },
      if (r.rssi != null && r.state != RecorderState.away) Text('${r.rssi} dBm', style: MC.meta),
      if (r.batteryPct != null && r.state == RecorderState.held) Text('Battery ${r.batteryPct}%', style: MC.meta),
      if (_free(r.freeBytes).isNotEmpty && r.state == RecorderState.held) Text(_free(r.freeBytes), style: MC.meta),
      if (r.firmware.isNotEmpty && r.state == RecorderState.held) Text('fw ${r.firmware}', style: MC.meta),
      if (r.state == RecorderState.inRange && r.holderRank != null) Text(_held(r), style: MC.meta),
    ];
    final title = r.name.isEmpty ? r.id : r.name;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      RecordingRow(
        time: '',
        title: title,
        facts: facts,
        detail: r.memoWaiting ? 'Memo to send. It is kept until it is sent.' : null,
      ),
      if (r.state != RecorderState.stock && r.state != RecorderState.away && r.firmware.isNotEmpty)
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 8), child: Align(alignment: Alignment.centerLeft, child: SecurityLine(sealed: r.sealed))),
      if (r.phoneEnrolled)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(children: [
            MButton('Play sealed audio', key: Key('play-sealed-${r.id}'), height: 28, onPressed: () {
              final s = e.sec10!;
              Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => SealedPlayerPage(
                        recorderName: title,
                        playback: SealedPlayback(preview: s.preview, audio: JustSealedAudio(), deviceId: r.id),
                        stored: () => e.recentSealed(r.id),
                        live: e.sealedSegments.where((x) => x.deviceId == r.id).map((x) => x.bytes),
                      )));
            }),
            const SizedBox(width: 8),
            MButton('Forget this phone', key: Key('forget-phone-${r.id}'), height: 28, onPressed: () {
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => ForgetPhonePage(recorderName: title, forget: () => e.forgetPhone(r.id))));
            }),
          ]),
        ),
      if (r.state == RecorderState.inRange)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(children: [
            MButton('Connect here', key: Key('connect-here-${r.id}'), height: 28, onPressed: () => e.connectHere(r.id)),
            const SizedBox(width: 8),
            Flexible(child: Text(r.order.isEmpty ? '' : 'Order: ${r.order.join(', ')}', style: MC.meta, overflow: TextOverflow.ellipsis)),
          ]),
        ),
    ]);
  }
}

/// The server shows a release key that this phone does not trust. Firmware waits until the owner has seen both keys and said yes.
class _KeyChangeCard extends StatelessWidget {
  const _KeyChangeCard(this.e, this.change);
  final RelayEngine e;
  final ReleaseKeyChange change;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Your server shows a new release key. No firmware goes on a recorder until you confirm it.', key: Key('release-key-changed'), style: MC.body),
        const SizedBox(height: 8),
        MButton('Review the new key', key: const Key('review-release-key'), height: 28, onPressed: () => showReleaseKeyDialog(context, e, change)),
      ]),
    );
  }
}

/// The dialog that shows the key this phone trusts and the key the server shows now, as fingerprints to compare with the server's page.
Future<void> showReleaseKeyDialog(BuildContext context, RelayEngine e, ReleaseKeyChange change) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      key: const Key('release-key-dialog'),
      title: const Text('The release key of your server changed'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Firmware updates are checked against the release key of your server. This phone trusts the key below. Your server shows a different one now. '
              'Compare it with the key on the signing page of your server. Trust it only if you changed the key yourself.'),
          const SizedBox(height: 12),
          const Text('Trusted now'),
          for (final f in change.oldFingerprints) SelectableText(f, key: const Key('old-fingerprint')),
          const SizedBox(height: 12),
          const Text('Shown by your server now'),
          for (final f in change.newFingerprints) SelectableText(f, key: const Key('new-fingerprint')),
        ]),
      ),
      actions: [
        TextButton(key: const Key('keep-release-key'), onPressed: () => Navigator.of(ctx).pop(), child: const Text('Keep the old key')),
        TextButton(
          key: const Key('trust-release-key'),
          onPressed: () async {
            await e.trustReleaseKey();
            if (ctx.mounted) Navigator.of(ctx).pop();
          },
          child: const Text('Trust the new key'),
        ),
      ],
    ),
  );
}
