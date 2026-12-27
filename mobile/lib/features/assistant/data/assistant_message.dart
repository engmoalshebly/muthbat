enum AssistantDelivery {
  /// Not accepted by the service yet; goes out when the connection allows.
  waiting,
  accepted,
  refused,
}

/// One bubble of the conversation with the assistant.
class AssistantMessage {
  const AssistantMessage({
    required this.id,
    required this.text,
    required this.fromUser,
    required this.at,
    this.delivery = AssistantDelivery.accepted,
  });

  /// The user's messages carry the identifier they are sent under; replies
  /// carry the service's own.
  final String id;
  final String text;
  final bool fromUser;
  final DateTime at;
  final AssistantDelivery delivery;

  AssistantMessage delivered(AssistantDelivery value) => AssistantMessage(
    id: id,
    text: text,
    fromUser: fromUser,
    at: at,
    delivery: value,
  );

  Map<String, dynamic> toMap() => {
    'id': id,
    'text': text,
    'from_user': fromUser,
    'at': at.toUtc().toIso8601String(),
    'delivery': delivery.name,
  };

  static AssistantMessage? fromMap(Map<String, dynamic> map) {
    final id = map['id'], text = map['text'];
    final at = DateTime.tryParse(map['at']?.toString() ?? '');
    if (id is! String || text is! String || at == null) return null;
    return AssistantMessage(
      id: id,
      text: text,
      fromUser: map['from_user'] == true,
      at: at.toLocal(),
      delivery:
          AssistantDelivery.values.asNameMap()[map['delivery']] ??
          AssistantDelivery.accepted,
    );
  }
}
