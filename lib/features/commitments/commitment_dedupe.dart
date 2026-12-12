/// Pure matching of commitment texts; no storage access so it is easy to test.
const _stopwords = <String>{
  'a',
  'an',
  'the',
  'to',
  'of',
  'and',
  'or',
  'for',
  'in',
  'on',
  'at',
  'by',
  'with',
  'will',
  'shall',
  'would',
  'should',
  'can',
  'is',
  'are',
  'be',
  'we',
  'i',
  'you',
  'he',
  'she',
  'they',
  'it',
  'that',
  'this',
  'then',
  'also',
  'need',
  'needs',
  'going',
  'gonna',
  'has',
  'have',
  'had',
  'up',
  'as',
  'so',
};

/// The named owner at the start of [text] ("Alice will ..." or "Alice: ..."),
/// lowercased, or null when the text names nobody.
String? commitmentOwner(String text) {
  final t = text.trim();
  final m =
      RegExp(
        r'^([A-Z][\w.\-]*)(?:\s+[A-Z][\w.\-]*)?\s+(?:will|to|should|needs? to)\s',
      ).firstMatch(t) ??
      RegExp(r'^([A-Z][\w.\-]*)(?:\s+[A-Z][\w.\-]*)?:\s').firstMatch(t);
  final name = m?.group(1)?.toLowerCase();
  // Speaker labels and pronouns are not people: they must not keep two
  // statements of the same task apart.
  return name == null || _notPeople.contains(name) ? null : name;
}

const _notPeople = <String>{
  'speaker',
  'you',
  'them',
  'someone',
  'somebody',
  'unknown',
  'everyone',
  'we',
  'i',
  'they',
};

/// Lowercased content words of [text]: punctuation and stopwords removed, and
/// a leading "Owner:" / "Owner will" prefix dropped so the same task assigned
/// in different phrasing still compares equal.
List<String> commitmentTokens(String text) {
  var t = text.toLowerCase().trim();
  // "alice: send the deck" -> "send the deck"
  t = t.replaceFirst(RegExp(r'^[\w .\-]{1,30}:\s+'), '');
  // "alice will send the deck" -> "send the deck"
  t = t.replaceFirst(
    RegExp(r"^[\w.\-']+(?:\s+[\w.\-']+)?\s+(?:will|to|should|needs? to)\s+"),
    '',
  );
  return t
      .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty && !_stopwords.contains(w))
      .toList();
}

/// True when two commitment texts describe the same task: token Jaccard
/// >= [threshold], or the shorter token set is wholly contained in the longer
/// (a short claim restated inside a longer one).
bool commitmentsMatch(String a, String b, {double threshold = 0.7}) {
  // Two different named owners are two different commitments.
  final oa = commitmentOwner(a), ob = commitmentOwner(b);
  if (oa != null && ob != null && oa != ob) return false;
  final ta = commitmentTokens(a).toSet();
  final tb = commitmentTokens(b).toSet();
  if (ta.isEmpty || tb.isEmpty) return false;
  final inter = ta.intersection(tb).length;
  final union = ta.union(tb).length;
  if (inter / union >= threshold) return true;
  final shorter = ta.length <= tb.length ? ta : tb;
  final longer = identical(shorter, ta) ? tb : ta;
  // Require 3+ tokens so a single common word cannot swallow a long task.
  // With the same named owner two shared words are enough evidence.
  final sameOwner = oa != null && oa == ob;
  return shorter.length >= (sameOwner ? 2 : 3) && longer.containsAll(shorter);
}
