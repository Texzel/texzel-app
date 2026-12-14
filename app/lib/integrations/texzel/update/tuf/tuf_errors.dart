/// Why a signed update list or a file from it was not used. The names are the ones of the test vectors (`test/fixtures/tuf/vectors.json`).
enum TufFailure {
  /// No answer: a mirror is down, slow, or has no such file. Never worth a screen.
  unreachable,

  /// An answer that is not a valid TUF file of the kind that was asked for. Never worth a screen either.
  malformed,

  /// Signed by too few of the keys that the root names for that role.
  unsigned,

  /// A final role (root, timestamp, snapshot or targets) is past its expiry time. A frozen list looks like this.
  expired,

  /// A version number went down or does not match: a rollback, or files of different releases mixed together.
  rollback,

  /// A file or a metadata file has another length or hash than the signed one.
  hash,

  /// The roles do not agree with each other, for example a snapshot with no entry for targets.json.
  inconsistent;

  /// How serious a failure is when several mirrors failed: 0 unreachable, 1 unreadable, 2 a refusal of the signed list. The most serious one is reported.
  int get rank => switch (this) {
        unreachable => 0,
        malformed => 1,
        _ => 2,
      };

  /// Whether the owner should be told. A mirror that is down or sends nonsense is not news; a list that fails its signature is.
  bool get isRefusal => rank == 2;
}

class TufException implements Exception {
  const TufException(this.kind, this.message);
  final TufFailure kind;
  final String message;

  @override
  String toString() => 'TufException(${kind.name}): $message';
}

/// A fetcher answered with something other than the file. [status] is the HTTP status when there was one.
class TufFetchError implements Exception {
  const TufFetchError(this.message, {this.status});
  final String message;
  final int? status;

  @override
  String toString() => 'TufFetchError($status): $message';
}
