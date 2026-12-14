import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/relay/recorder_bond.dart';

class FakeBond implements BondCalls {
  bool accept = true;
  Object? throwOnRequest;
  final bonded = <String>{};
  final removed = <String>[];
  int requests = 0;
  int reads = 0;

  /// Runs on every bond list read, so a test can add the bond after some polls.
  void Function(int read)? onRead;

  @override
  Future<bool> requestBond(String uuid) async {
    requests++;
    if (throwOnRequest != null) throw throwOnRequest!;
    return accept;
  }

  @override
  Future<Set<String>> bondedIds() async {
    reads++;
    onRead?.call(reads);
    return {...bonded};
  }

  @override
  Future<void> removeBond(String uuid) async {
    removed.add(uuid);
    bonded.remove(uuid);
  }
}

const id = 'AA:BB:CC:DD:EE:FF';

void main() {
  late FakeBond calls;
  late List<Duration> waits;
  late RecorderBondController c;
  late List<BondState> seen;

  setUp(() {
    calls = FakeBond();
    waits = [];
    c = RecorderBondController(calls, delay: (d) async => waits.add(d));
    seen = [];
    c.changes.listen(seen.add);
  });

  tearDown(() => c.dispose());

  test('begin shows the first step, then a good bond ends paired', () async {
    expect(c.state.phase, BondPhase.idle);
    c.begin();
    calls.onRead = (n) {
      if (n == 3) calls.bonded.add(id);
    };
    await c.pair(id);
    await Future<void>.delayed(Duration.zero);
    expect(seen.map((s) => s.phase), [BondPhase.waitingForWindow, BondPhase.pairing, BondPhase.paired]);
    expect(calls.requests, 1);
  });

  test('a refused request with no bond fails as windowClosed', () async {
    calls.accept = false;
    await c.pair(id);
    expect(c.state, const BondState(BondPhase.failed, BondFailure.windowClosed));
    expect(waits, isEmpty);
  });

  test('a refused request that still made a bond counts as paired', () async {
    calls.accept = false;
    calls.onRead = (n) {
      if (n == 2) calls.bonded.add(id);
    };
    await c.pair(id);
    expect(c.state.phase, BondPhase.paired);
  });

  test('no bond in 45 seconds fails as timedOut and polls on a delay, not in a tight loop', () async {
    await c.pair(id);
    expect(c.state, const BondState(BondPhase.failed, BondFailure.timedOut));
    expect(waits.length, 45);
    expect(waits.every((d) => d == const Duration(seconds: 1)), isTrue);
    expect(calls.requests, 1);
  });

  test('a bond that appears and then goes fails as notAccepted', () async {
    calls.onRead = (n) {
      if (n == 3) calls.bonded.add(id);
      if (n == 4) calls.bonded.remove(id);
    };
    await c.pair(id);
    expect(c.state, const BondState(BondPhase.failed, BondFailure.notAccepted));
  });

  test('an error from the phone fails as other', () async {
    calls.throwOnRequest = StateError('boom');
    await c.pair(id);
    expect(c.state, const BondState(BondPhase.failed, BondFailure.other));
  });

  test('a recorder that is already bonded is paired without a new request', () async {
    calls.bonded.add(id.toLowerCase());
    await c.pair(id);
    expect(c.state.phase, BondPhase.paired);
    expect(calls.requests, 0);
  });

  test('a second pair call while pairing is ignored', () async {
    final first = c.pair(id);
    await c.pair(id);
    await first;
    expect(calls.requests, 1);
  });

  test('unpair removes the bond and ends unpaired', () async {
    calls.bonded.add(id);
    await c.unpair(id);
    expect(calls.removed, [id]);
    expect(c.state.phase, BondPhase.unpaired);
  });

  test('reset stops a running pairing', () async {
    final run = c.pair(id);
    c.reset();
    await run;
    expect(c.state.phase, BondPhase.idle);
  });
}
