/// Turns an assembled brief prompt into final brief text.
///
/// The prompt is already fully formatted by the caller (section headings,
/// quotes and citations included); a [BriefWriter] only decides how that
/// text is rendered into the final brief. This keeps preparation usable
/// with no AI at all via [ManualBriefWriter], and lets a coordinator later
/// inject a model-backed writer (for example one built on
/// `lib/features/intelligence/`) without this feature depending on it.
abstract class BriefWriter {
  Future<String> write(String prompt);
}

/// Returns the prompt unchanged: the brief sections are assembled
/// deterministically by the caller, so "writing" without a model is just
/// handing that assembled text back for the user to review.
class ManualBriefWriter implements BriefWriter {
  const ManualBriefWriter();

  @override
  Future<String> write(String prompt) async => prompt;
}
