import 'package:flutter/material.dart';
import 'package:omi/integrations/texzel/update/update_service.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/pages/texzel/update_card.dart';
import 'package:omi/brand/brand.dart';
import 'package:omi/brand/texzel_mark.dart';

/// App updates (mocks 16 and 17): the update card, Check now, and the update source (an empty source turns the check off).
class AppUpdatePage extends StatelessWidget {
  const AppUpdatePage({super.key, this.service});

  /// Null on a phone that cannot update itself (iPhone). Tests pass their own.
  final UpdateService? service;

  @override
  Widget build(BuildContext context) => Theme(
        data: MC.theme(context),
        child: Scaffold(
          appBar: AppBar(title: const Text('App updates')),
          body: Builder(builder: (context) {
            final s = service ?? UpdateService.current;
            if (s == null) {
              return Padding(padding: const EdgeInsets.all(16), child: Text('App updates from ${Brand.name} work on Android only. On iPhone, update ${Brand.name} the same way you installed it.', style: MC.body));
            }
            return AppUpdateView(service: s);
          }),
        ),
      );
}

class AppUpdateView extends StatefulWidget {
  const AppUpdateView({super.key, required this.service});
  final UpdateService service;

  @override
  State<AppUpdateView> createState() => _AppUpdateViewState();
}

class _AppUpdateViewState extends State<AppUpdateView> {
  late final TextEditingController _source = TextEditingController(text: widget.service.settings.feedUrl);

  UpdateService get _s => widget.service;

  @override
  void dispose() {
    _source.dispose();
    super.dispose();
  }

  String _when() {
    final ms = _s.settings.lastCheckMs;
    if (ms == 0) return 'Not checked yet.';
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    final today = DateTime.now();
    final sameDay = t.year == today.year && t.month == today.month && t.day == today.day;
    return sameDay ? 'Last checked today at ${MC.clock(t)}.' : 'Last checked on ${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}.';
  }

  InputDecoration get _field => InputDecoration(
        isDense: true,
        hintText: _s.settings.defaultFeedUrl,
        hintStyle: const TextStyle(color: MC.text3),
        filled: true,
        fillColor: MC.inset,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: const BorderSide(color: MC.borderStrong)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: const BorderSide(color: MC.borderStrong)),
      );

  Future<void> _save(String url) async {
    await _s.setFeedUrl(url);
    if (!mounted) return;
    setState(() => _source.text = _s.settings.feedUrl);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_s.enabled ? 'Saved' : 'Saved. Update checks are off.')));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _s,
        builder: (context, _) => ListView(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Row(children: [
              const TexzelMark(size: 32),
              const SizedBox(width: 12),
              Text(Brand.name, style: const TextStyle(color: MC.text, fontSize: 20, height: 28 / 20, fontWeight: FontWeight.w600)),
            ]),
          ),
          UpdateCard(service: _s),
          if (_s.stage == UpdateStage.ready)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text('${Brand.name} never installs an update by itself. When you tap Install, Android opens its own installer and asks you.', style: MC.meta),
            ),
          const SizedBox(height: 8),
          const SectionHeader('Check for updates'),
          Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(_s.installedVersion.isEmpty ? Brand.name : 'Version ${_s.installedVersion}', key: const Key('update-version'), style: MC.body),
                  Text(
                    _s.stage == UpdateStage.checking
                        ? 'Looking for updates.'
                        : _s.stage == UpdateStage.upToDate
                            ? 'This app is up to date. ${_when()}'
                            : _s.enabled
                                ? '${_when()} ${Brand.name} checks once a day.'
                                : 'Update checks are off.',
                    key: const Key('update-status'),
                    style: MC.meta,
                  ),
                ]),
              ),
              MButton(_s.stage == UpdateStage.checking ? 'Checking' : 'Check now', onPressed: _s.enabled && _s.stage != UpdateStage.checking ? () => _s.check(force: true) : null),
            ]),
          ),
          const SizedBox(height: 12),
          const SectionHeader('Update source'),
          const Padding(padding: EdgeInsets.fromLTRB(16, 12, 16, 4), child: Text('Signed update list address', style: MC.meta)),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: TextField(key: const Key('update-source'), controller: _source, style: MC.body, keyboardType: TextInputType.url, autocorrect: false, decoration: _field)),
          Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 8), child: Text('Leave this empty to turn update checks off. Then ${Brand.name} makes no network call for updates.', style: MC.meta)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(children: [
              MButton('Save', primary: true, onPressed: () => _save(_source.text)),
              const SizedBox(width: 8),
              MButton('Use the default', onPressed: () => _save(_s.settings.defaultFeedUrl)),
            ]),
          ),
        ]),
      );
}
