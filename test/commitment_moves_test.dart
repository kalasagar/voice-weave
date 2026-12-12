import 'package:flutter_test/flutter_test.dart';
import 'package:voiceweave/core_app/commitments_board.dart';

const _statuses = ['proposed', 'open', 'mine', 'followup', 'done', 'dropped'];

void main() {
  test('every move leads to a known status and never to the same one', () {
    for (final from in _statuses) {
      for (final m in movesFor(from)) {
        expect(_statuses, contains(m.status), reason: '$from -> ${m.status}');
        expect(m.status, isNot(from), reason: '$from moves to itself');
      }
    }
  });

  test('no decision is final: rejected and done items can come back', () {
    expect(movesFor('dropped').map((m) => m.status), contains('proposed'));
    expect(movesFor('dropped').map((m) => m.status), contains('mine'));
    expect(movesFor('done').map((m) => m.status), contains('mine'));
    expect(movesFor('done').map((m) => m.status), contains('dropped'));
  });

  test('every status can be reached from some other status', () {
    final reachable = {
      for (final from in _statuses) ...movesFor(from).map((m) => m.status),
    };
    // "open" is only entered by accepting; "proposed" only by restoring.
    expect(reachable, containsAll(_statuses));
  });

  test('keyboard shortcuts are unique within a status', () {
    for (final from in _statuses) {
      final keys = [
        for (final m in movesFor(from))
          if (m.key.isNotEmpty) m.key,
      ];
      expect(keys.toSet().length, keys.length, reason: from);
    }
  });

  test('an unknown status offers no moves', () {
    expect(movesFor('nonsense'), isEmpty);
  });
}
