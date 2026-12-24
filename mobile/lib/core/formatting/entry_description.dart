/// What a corrected amount from a dispute decision is called.
const correctedEntryDescription = 'قيمة مصححة بعد اعتراض';

final _serverCorrection = RegExp(
  r'^قيمة مصححة للعملية [0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
  caseSensitive: false,
);

/// An entry's description as people read it. The server describes a corrected
/// amount by the id of the disputed entry, which means nothing to anyone.
String readableEntryDescription(Object? description) {
  final text = description?.toString() ?? '';
  return _serverCorrection.hasMatch(text.trim())
      ? correctedEntryDescription
      : text;
}
