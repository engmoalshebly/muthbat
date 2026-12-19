/// The PDF library's bidi step crashes on a hamza letter (ء أ ؤ إ ئ)
/// followed by a short-vowel mark, e.g. "أَحمد". Dropping those marks keeps
/// the word readable and the document buildable.
String pdfSafe(String text) => text.replaceAllMapped(
  RegExp('([ءأؤإئ])[ً-ْ]+'),
  (m) => m.group(1)!,
);
