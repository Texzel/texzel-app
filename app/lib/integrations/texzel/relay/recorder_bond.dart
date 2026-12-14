import 'dart:async';

/// The phone calls the bond flow needs. The app backs them with the Bluetooth host API. Tests use a fake.
abstract class BondCalls {
  /// Starts a Bluetooth bond. False means the recorder or the system refused it.
  Future<bool> requestBond(String uuid);

  /// The ids of every recorder this phone is bonded with.
  Future<Set<String>> bondedIds();

  /// Removes this phone's bond. The recorder keeps its own record.
  Future<void> removeBond(String uuid);
}

enum BondPhase { idle, waitingForWindow, pairing, paired, failed, unpaired }

enum BondFailure { windowClosed, notAccepted, timedOut, other }

class BondState {
  const BondState(this.phase, [this.failure]);
  final BondPhase phase;
  final BondFailure? failure;

  @override
  bool operator ==(Object other) => other is BondState && other.phase == phase && other.failure == failure;

  @override
  int get hashCode => Object.hash(phase, failure);

  @override
  String toString() => 'BondState($phase${failure == null ? '' : ', $failure'})';
}

/// Walks one pairing: the owner opens the pairing window on the recorder, the phone asks for a bond, the owner
/// checks the code on the phone prompt and presses the recorder button once. The bond then appears in the list.
class RecorderBondController {
  RecorderBondController(
    this._calls, {
    this.pollInterval = const Duration(seconds: 1),
    this.timeout = const Duration(seconds: 45),
    Future<void> Function(Duration)? delay,
  }) : _delay = delay ?? Future<void>.delayed;

  final BondCalls _calls;
  final Duration pollInterval;
  final Duration timeout;
  final Future<void> Function(Duration) _delay;

  final _changes = StreamController<BondState>.broadcast();
  BondState _state = const BondState(BondPhase.idle);
  int _run = 0;

  BondState get state => _state;
  Stream<BondState> get changes => _changes.stream;

  void _set(BondState s) {
    if (_changes.isClosed || s == _state) return;
    _state = s;
    _changes.add(s);
  }

  static bool _has(Set<String> ids, String uuid) {
    final want = uuid.toUpperCase();
    return ids.any((i) => i.toUpperCase() == want);
  }

  /// Shows step 1: the owner holds the recorder button for 5 seconds.
  void begin() {
    _run++;
    _set(const BondState(BondPhase.waitingForWindow));
  }

  /// Back to the start. Stops a pairing that is running.
  void reset() {
    _run++;
    _set(const BondState(BondPhase.idle));
  }

  /// Sends the bond request, then checks the bond list every [pollInterval] until the bond appears or [timeout] passes.
  Future<void> pair(String uuid) async {
    if (_state.phase == BondPhase.pairing) return;
    final run = ++_run;
    bool live() => run == _run;
    _set(const BondState(BondPhase.pairing));
    try {
      if (_has(await _calls.bondedIds(), uuid)) {
        if (live()) _set(const BondState(BondPhase.paired));
        return;
      }
      final started = await _calls.requestBond(uuid);
      if (!live()) return;
      if (!started) {
        // Some systems report a refusal even when the bond then forms. Look once before we give up.
        final bonded = _has(await _calls.bondedIds(), uuid);
        if (live()) _set(bonded ? const BondState(BondPhase.paired) : const BondState(BondPhase.failed, BondFailure.windowClosed));
        return;
      }
      var seen = false;
      var elapsed = Duration.zero;
      while (elapsed < timeout) {
        await _delay(pollInterval);
        if (!live()) return;
        elapsed += pollInterval;
        final bonded = _has(await _calls.bondedIds(), uuid);
        if (!live()) return;
        if (bonded && seen) {
          _set(const BondState(BondPhase.paired));
          return;
        }
        if (!bonded && seen) {
          // The bond showed up and then went away: the recorder dropped it.
          _set(const BondState(BondPhase.failed, BondFailure.notAccepted));
          return;
        }
        seen = bonded; // a bond must show twice in a row before it counts
      }
      _set(const BondState(BondPhase.failed, BondFailure.timedOut));
    } catch (_) {
      if (live()) _set(const BondState(BondPhase.failed, BondFailure.other));
    }
  }

  /// Removes this phone's bond. The recorder keeps its record until its button is held for 10 seconds.
  Future<void> unpair(String uuid) async {
    final run = ++_run;
    try {
      await _calls.removeBond(uuid);
      if (run == _run) _set(const BondState(BondPhase.unpaired));
    } catch (_) {
      if (run == _run) _set(const BondState(BondPhase.failed, BondFailure.other));
    }
  }

  void dispose() {
    _run++;
    _changes.close();
  }
}
