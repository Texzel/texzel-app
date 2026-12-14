import 'package:flutter/material.dart';
import 'package:omi/integrations/texzel/update/update_service.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/brand/brand.dart';

/// The update card (mocks 15 to 18): a flat block, shown only while an update is downloading, ready or refused. Install appears only after the
/// checksum and the signing key were checked, and it only opens Android's own installer.
class UpdateCard extends StatelessWidget {
  const UpdateCard({super.key, required this.service});

  final UpdateService service;

  Future<void> _install(BuildContext context) async {
    final result = await service.install();
    if (result != InstallResult.needsPermission || !context.mounted) return;
    final open = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: MC.pop,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        title: const Text('Android needs your OK first', style: MC.title),
        content: const Text('Tap Open settings. Turn on Allow from this source. Then come back and tap Install again.', key: Key('update-permission-text'), style: MC.body),
        actions: [
          MButton('Not now', onPressed: () => Navigator.of(ctx).pop(false)),
          MButton('Open settings', primary: true, onPressed: () => Navigator.of(ctx).pop(true)),
        ],
      ),
    );
    if (open == true) await service.openInstallSettings();
  }

  Widget _line(String text, Color dot) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(children: [
          Icon(Icons.circle, size: 8, color: dot),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: MC.meta)),
        ]),
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: service,
        builder: (context, _) {
          switch (service.stage) {
            case UpdateStage.downloading:
              return Column(key: const Key('update-card'), crossAxisAlignment: CrossAxisAlignment.start, children: [
                const SectionHeader('Update found', trailing: MChip('Checking', kind: ChipKind.proc)),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                  child: Text('${Brand.name} ${service.offeredVersion} is downloading. Then ${Brand.name} checks the file.', key: const Key('update-downloading'), style: MC.body),
                ),
              ]);
            case UpdateStage.ready:
              final ready = service.ready!;
              return Column(key: const Key('update-card'), crossAxisAlignment: CrossAxisAlignment.start, children: [
                const SectionHeader('Update available', trailing: MChip('Checked', kind: ChipKind.ok)),
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${Brand.name} ${ready.version} is ready', style: MC.title),
                    if (service.installedVersion.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 2), child: Text('This phone has ${service.installedVersion}.', style: MC.meta)),
                    if (ready.notes.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(ready.notes, style: MC.body)),
                    _line('The checksum matches.', MC.ok),
                    _line('It has the same key as this app.', MC.ok),
                    const SizedBox(height: 10),
                    Row(children: [MButton('Install', primary: true, onPressed: () => _install(context))]),
                  ]),
                ),
              ]);
            case UpdateStage.refused:
              final why = service.refusal!;
              return Column(key: const Key('update-card'), crossAxisAlignment: CrossAxisAlignment.start, children: [
                const SectionHeader('Update not installed', trailing: MChip('Refused', kind: ChipKind.err)),
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(service.offeredVersion.isEmpty ? 'The update list was not used' : '${Brand.name} ${service.offeredVersion} was not installed', style: MC.title),
                    const SizedBox(height: 6),
                    Text(why.message, key: const Key('update-refusal'), style: MC.body),
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(service.installedVersion.isEmpty ? 'Nothing changed on this phone.' : 'Nothing changed on this phone. You still have version ${service.installedVersion}.', style: MC.meta),
                    ),
                  ]),
                ),
              ]);
            case UpdateStage.idle:
            case UpdateStage.checking:
            case UpdateStage.upToDate:
              return const SizedBox.shrink(key: Key('update-card-hidden'));
          }
        },
      );
}
