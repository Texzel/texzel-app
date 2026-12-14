import 'package:flutter/material.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/automation/automation_policy.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/integrations/texzel/watch/watch_service.dart';
import 'package:omi/integrations/texzel/watch/watch_store.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/pages/texzel/recording_review_page.dart';
import 'package:omi/brand/brand.dart';

/// Watch folders: the folders the owner named, the two sending
/// options, and the latest imports. The rules are the import contract of the Texzel server.
class WatchFoldersPage extends StatelessWidget {
  const WatchFoldersPage({super.key, this.service, this.prefs, this.isIOS});
  final WatchService? service;
  final SharedPreferencesUtil? prefs;
  final bool? isIOS;

  @override
  Widget build(BuildContext context) => Theme(
        data: MC.theme(context),
        child: _Loader(service: service, builder: (s) => WatchFoldersView(service: s, prefs: prefs, isIOS: isIOS)),
      );
}

/// Waits for the service (it starts with the app, so this is a moment at most).
class _Loader extends StatefulWidget {
  const _Loader({required this.service, required this.builder});
  final WatchService? service;
  final Widget Function(WatchService) builder;

  @override
  State<_Loader> createState() => _LoaderState();
}

class _LoaderState extends State<_Loader> {
  late final Future<WatchService> _ready = widget.service != null ? Future.value(widget.service) : WatchService.start();

  @override
  Widget build(BuildContext context) => FutureBuilder<WatchService>(
        future: _ready,
        builder: (context, snap) => snap.hasData
            ? widget.builder(snap.data!)
            : Scaffold(appBar: AppBar(title: const Text('Watch folders')), body: const Center(child: CircularProgressIndicator(strokeWidth: 2, color: MC.accent))),
      );
}

class WatchFoldersView extends StatelessWidget {
  const WatchFoldersView({super.key, required this.service, this.prefs, this.isIOS});
  final WatchService service;
  final SharedPreferencesUtil? prefs;

  /// Tests set it; the app asks the platform.
  final bool? isIOS;

  bool get _ios => isIOS ?? WatchService.cannotWatchInBackground;

  Widget _switch(String title, String sub, bool value, ValueChanged<bool> onChanged, {Key? key}) => Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
        child: Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: MC.body), Text(sub, style: MC.meta)])),
          Switch(key: key, value: value, onChanged: onChanged, activeThumbColor: Colors.white, activeTrackColor: MC.accentDeep),
        ]),
      );

  static String _lastScan(int ms) {
    if (ms <= 0) return 'Not scanned yet';
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final sameDay = t.year == now.year && t.month == now.month && t.day == now.day;
    return 'Last scan ${sameDay ? '' : '${_days[t.weekday - 1]} '}${MC.clock(t)}';
  }

  static const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  Widget _folderRow(BuildContext context, WatchFolder f) {
    final imported = service.store.itemsOf(f.id).where((i) => i.status == WatchStatus.imported).length;
    final state = f.lostAccess
        ? const MChip('No access', kind: ChipKind.err)
        : f.paused
            ? const MChip('Paused', kind: ChipKind.warn)
            : const MChip('Watching', kind: ChipKind.ok);
    return InkWell(
      key: Key('watch-folder-${f.id}'),
      onTap: () => _options(context, f.id),
      child: Container(
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(f.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: MC.title),
              const SizedBox(height: 2),
              Wrap(spacing: 8, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: [
                state,
                if (f.lostAccess)
                  const Text('The card is out, or the folder was removed.', style: MC.meta)
                else ...[Text('$imported imported', style: MC.meta), Text(_lastScan(f.lastScanMs), style: MC.meta)],
              ]),
            ]),
          ),
          const Icon(Icons.chevron_right, color: MC.text2),
        ]),
      ),
    );
  }

  void _options(BuildContext context, String id) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: MC.pop,
      shape: const RoundedRectangleBorder(),
      builder: (_) => _FolderSheet(service: service, id: id),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: service,
        builder: (context, _) {
          final p = prefs ?? SharedPreferencesUtil();
          final rules = AutomationSettings(p, 'texzelServer');
          final folders = service.folders;
          final recent = service.store.itemsOf(null);
          return Scaffold(
            appBar: AppBar(
              title: const Text('Watch folders'),
              actions: [
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Center(child: MButton('Add folder', primary: true, onPressed: () => service.addFolder())),
                ),
              ],
            ),
            body: ListView(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                child: Text(
                  'An audio file that lands in one of these folders is sent to your ${Brand.name} server and processed like a recording. Originals stay where they are.',
                  style: MC.meta,
                ),
              ),
              if (_ios)
                Padding(
                  key: const Key('watch-ios-note'),
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(color: MC.inset, border: Border.all(color: MC.borderStrong), borderRadius: BorderRadius.circular(6)),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('iPhone cannot watch a folder in the background', style: TextStyle(color: MC.text, fontSize: 14, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      Text(
                        '${Brand.name} looks at your folders when you open it, and now and then when iOS allows. A new file can wait until the next time you open ${Brand.name}. Scan now looks right away.',
                        style: MC.meta,
                      ),
                    ]),
                  ),
                ),
              SectionHeader(
                'Folders',
                count: folders.length,
                trailing: _ios && folders.isNotEmpty
                    ? InkWell(key: const Key('watch-scan-now'), onTap: service.scanning ? null : () => service.scan(manual: true), child: Text(service.scanning ? 'Scanning' : 'Scan now', style: MC.meta))
                    : null,
              ),
              if (folders.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('No folders yet. Add the folder your call recorder or another app saves audio to.', style: MC.meta),
                ),
              for (final f in folders) _folderRow(context, f),
              const SizedBox(height: 12),
              const SectionHeader('Sending'),
              _switch('Wi-Fi only', "The same rule as this server's uploads", rules.wifiOnly, (v) {
                rules.wifiOnly = v;
                service.syncNative();
                service.refresh();
              }, key: const Key('watch-wifi')),
              _switch('Charging only', 'Send only while the phone is charging', rules.chargingOnly, (v) {
                rules.chargingOnly = v;
                service.syncNative();
                service.refresh();
              }, key: const Key('watch-charging')),
              if (!_ios)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: Text(
                    'Android looks at these folders every 30 minutes, whenever the phone is charging, when you open ${Brand.name}, and within seconds while ${Brand.name} is open. A file is taken 10 seconds after it stops changing.',
                    style: MC.meta,
                  ),
                ),
              SectionHeader(
                'Imports',
                count: recent.length,
                trailing: recent.isEmpty
                    ? null
                    : InkWell(
                        key: const Key('watch-see-all'),
                        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => WatchImportsPage(service: service))),
                        child: const Text('See all', style: MC.meta),
                      ),
              ),
              if (recent.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('Nothing found yet.', style: MC.meta)),
              for (final item in recent.take(5)) ImportRow(item: item, service: service),
            ]),
          );
        },
      );
}

class _FolderSheet extends StatelessWidget {
  const _FolderSheet({required this.service, required this.id});
  final WatchService service;
  final String id;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: service,
        builder: (context, _) {
          final f = service.store.folder(id);
          if (f == null) return const SizedBox.shrink();
          return Padding(
            padding: const EdgeInsets.all(16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(f.label, style: const TextStyle(color: MC.text, fontSize: 15, fontWeight: FontWeight.w600)),
              Row(children: [
                const Expanded(
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Move each file to an imported folder', style: MC.body),
                      Text('After the server has it. The original is never deleted.', style: MC.meta),
                    ]),
                  ),
                ),
                Switch(
                  key: const Key('watch-move'),
                  value: f.moveAfterImport,
                  onChanged: (v) => service.setMoveAfterImport(id, v),
                  activeThumbColor: Colors.white,
                  activeTrackColor: MC.accentDeep,
                ),
              ]),
              const SizedBox(height: 8),
              Row(children: [
                MButton('Scan now', primary: true, onPressed: () {
                  service.scanFolder(id);
                  Navigator.of(context).pop();
                }),
                const SizedBox(width: 8),
                MButton(f.paused ? 'Resume' : 'Pause', onPressed: () => service.setPaused(id, !f.paused)),
                const Spacer(),
                TextButton(
                  key: const Key('watch-remove'),
                  style: TextButton.styleFrom(foregroundColor: MC.err, backgroundColor: MC.selected, minimumSize: const Size(0, 32), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6))),
                  onPressed: () {
                    service.removeFolder(id);
                    Navigator.of(context).pop();
                  },
                  child: const Text('Remove'),
                ),
              ]),
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('Remove stops watching. Nothing on the server or in the folder is deleted.', style: MC.meta),
              ),
            ]),
          );
        },
      );
}

/// Every file the folders found, newest first, by day (mock 11).
class WatchImportsPage extends StatelessWidget {
  const WatchImportsPage({super.key, required this.service, this.now});
  final WatchService service;
  final DateTime Function()? now;

  static const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  String _day(DateTime t, DateTime today) {
    final d = DateTime(t.year, t.month, t.day);
    final diff = DateTime(today.year, today.month, today.day).difference(d).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    return '${_days[t.weekday - 1]} ${t.day} ${_months[t.month - 1]}';
  }

  @override
  Widget build(BuildContext context) => Theme(
        data: MC.theme(context),
        child: ListenableBuilder(
          listenable: service,
          builder: (context, _) {
            final today = (now ?? DateTime.now)();
            final groups = <String, List<WatchItem>>{};
            for (final item in service.store.itemsOf(null)) {
              groups.putIfAbsent(_day(DateTime.fromMillisecondsSinceEpoch(item.updatedMs), today), () => []).add(item);
            }
            return Scaffold(
              appBar: AppBar(
                title: const Text('Imports'),
                actions: [
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: Center(child: MButton(service.scanning ? 'Scanning' : 'Scan now', onPressed: service.scanning ? null : () => service.scan(manual: true))),
                  ),
                ],
              ),
              body: ListView(children: [
                if (groups.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('Nothing found yet.', style: MC.meta)),
                for (final g in groups.entries) ...[
                  SectionHeader(g.key, count: g.value.length),
                  for (final item in g.value) ImportRow(item: item, service: service),
                ],
              ]),
            );
          },
        ),
      );
}

/// One file: its name, the folder it is in, what became of it, and why (mock 11).
class ImportRow extends StatelessWidget {
  const ImportRow({super.key, required this.item, required this.service});
  final WatchItem item;
  final WatchService service;

  static MChip chip(WatchStatus s) => switch (s) {
        WatchStatus.imported => const MChip('Imported', kind: ChipKind.ok),
        WatchStatus.already => const MChip('Already imported', kind: ChipKind.proc),
        WatchStatus.skipped => const MChip('Skipped', kind: ChipKind.warn),
        WatchStatus.failed => const MChip('Failed', kind: ChipKind.err),
        WatchStatus.waiting || WatchStatus.queued => const MChip('To send', kind: ChipKind.warn),
      };

  /// What to say under the chip, in plain words.
  static String detail(WatchItem item) {
    if (item.status == WatchStatus.already) {
      final where = switch (item.where) {
        'trash' => 'It is in Trash on the server.',
        'deleted' => 'It was deleted on the server, and is not brought back.',
        _ => '',
      };
      return [if (item.title.isNotEmpty) item.title, where, item.reason].where((s) => s.isNotEmpty).join(' ');
    }
    if (item.status == WatchStatus.waiting && item.reason == 'Still being written') {
      return 'Still being written. It is taken 10 seconds after it stops changing.';
    }
    return item.reason;
  }

  @override
  Widget build(BuildContext context) {
    final folder = service.store.folder(item.folderId);
    final text = detail(item);
    final canOpen = item.recordingId.isNotEmpty && (item.status == WatchStatus.imported || item.status == WatchStatus.already) && item.where != 'deleted';
    return InkWell(
      onTap: canOpen
          ? () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => RecordingReviewPage(id: item.recordingId, client: ReviewClient(TexzelAccess.api()))))
          : null,
      child: Container(
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 56, child: Padding(padding: const EdgeInsets.only(top: 2), child: Text(MC.clock(DateTime.fromMillisecondsSinceEpoch(item.updatedMs)), style: MC.metaNum))),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: MC.title),
              const SizedBox(height: 2),
              Wrap(spacing: 8, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: [
                if (folder != null) Text(folder.label, style: MC.meta),
                chip(item.status),
              ]),
              if (text.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 2), child: Text(text, style: MC.meta)),
              if (canOpen && item.status == WatchStatus.already)
                const Padding(padding: EdgeInsets.only(top: 2), child: Text('Open the recording', style: TextStyle(color: MC.accent, fontSize: 12, fontWeight: FontWeight.w500))),
              if (item.status == WatchStatus.failed)
                Padding(padding: const EdgeInsets.only(top: 4), child: MButton('Try again', height: 28, onPressed: () => service.retry(item.key))),
            ]),
          ),
        ]),
      ),
    );
  }
}
