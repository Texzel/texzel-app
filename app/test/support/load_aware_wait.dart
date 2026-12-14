/// Waits for [work] of event loop time that was not starved.
///
/// A plain `Future.delayed(60ms)` gives async work (file reads, mock HTTP, listeners) 60 ms of wall
/// clock. When the machine runs many test files at once, that work can get far less CPU than that,
/// and the check after the wait fails with nothing wrong in the code. This wait samples the event
/// loop in small steps. A step that took much longer than asked counts only as the asked time,
/// so a starved period never counts toward [work].
Future<void> loadAwareWait([Duration work = const Duration(milliseconds: 60)]) async {
  const step = Duration(milliseconds: 5);
  var done = Duration.zero;
  while (done < work) {
    final started = DateTime.now();
    await Future<void>.delayed(step);
    final took = DateTime.now().difference(started);
    done += took > step * 5 ? step : took;
  }
}
