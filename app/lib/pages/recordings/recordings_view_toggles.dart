import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// Marker-only and ghost visibility controls for the recordings list.
///
/// These controls reflect user preferences even when the corresponding row
/// type has no entries. In marker-only mode the ghost preference remains
/// interactive. Both filters compose on the normal list; discards cannot match
/// the marker filter because they have no recording markers.
class RecordingsViewToggles extends StatelessWidget {
  const RecordingsViewToggles({
    super.key,
    required this.markersOnly,
    required this.hideGhosts,
    required this.onMarkersOnlyChanged,
    required this.onHideGhostsChanged,
    this.showGhostToggle = true,
  });

  final bool markersOnly;
  final bool hideGhosts;
  final bool showGhostToggle;
  final ValueChanged<bool> onMarkersOnlyChanged;
  final ValueChanged<bool> onHideGhostsChanged;

  static const double _iconSize = 18;
  static const EdgeInsets _tapPad = EdgeInsets.symmetric(horizontal: 15, vertical: 15);

  /// A glyph at least 48 by 48, with a tooltip and a spoken label that says what a tap does and whether it is on.
  Widget _tapGlyph({required Widget glyph, required VoidCallback onTap, required String tooltip, required String label, required bool on}) => Tooltip(
        message: tooltip,
        excludeFromSemantics: true,
        child: Semantics(
          button: true,
          toggled: on,
          label: label,
          excludeSemantics: true,
          onTap: onTap,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Padding(padding: _tapPad, child: glyph),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _tapGlyph(
          tooltip: 'Toggle markers only',
          label: 'Show only marked recordings',
          on: markersOnly,
          onTap: () => onMarkersOnlyChanged(!markersOnly),
          glyph: FaIcon(
            markersOnly ? FontAwesomeIcons.solidBookmark : FontAwesomeIcons.bookmark,
            size: _iconSize,
            color: markersOnly ? MC.accent : Colors.white,
          ),
        ),
        if (showGhostToggle)
          _tapGlyph(
            tooltip: hideGhosts ? 'Show ghosts' : 'Hide ghosts',
            label: 'Show audio that was not kept',
            on: !hideGhosts,
            onTap: () => onHideGhostsChanged(!hideGhosts),
            glyph: FaIcon(
              FontAwesomeIcons.ghost,
              size: _iconSize,
              color: hideGhosts ? Colors.white : MC.accent,
            ),
          ),
      ],
    );
  }
}
