class DisputeMessageModel {
  final String id;
  final String disputeId;
  final String senderUserId;
  final String message;
  final String createdAt;
  final String? senderName;
  final String? senderWorkspace;

  /// Delivery state of a message written on this device: pending or failed
  /// (still being retried), dead_letter (refused by the server), synced or
  /// null once it is on the server.
  final String? syncStatus;

  bool get isSending => syncStatus == 'pending' || syncStatus == 'failed';
  bool get isRejected => syncStatus == 'dead_letter' || syncStatus == 'blocked';

  const DisputeMessageModel({
    required this.id,
    required this.disputeId,
    required this.senderUserId,
    required this.message,
    required this.createdAt,
    this.senderName,
    this.senderWorkspace,
    this.syncStatus,
  });

  factory DisputeMessageModel.fromMap(
    Map<String, dynamic> map, {
    String? currentUserId,
  }) {
    final senderId = map['sender_user_id'] as String;
    return DisputeMessageModel(
      id: map['id'] as String,
      disputeId: map['dispute_id'] as String,
      senderUserId: senderId,
      message: map['message'] as String,
      createdAt: map['created_at'] as String,
      senderWorkspace: map['sender_workspace'] as String?,
      syncStatus: map['sync_status'] as String?,
      // تسمية المرسل تُشتق في العميل (لا تضمين profiles — خطة 06 خطوة 3.4)
      senderName:
          map['sender_name'] as String? ??
          switch (map['sender_workspace']) {
            'customer' => 'الزبون',
            'merchant' => 'التاجر',
            _ =>
              currentUserId != null && senderId == currentUserId ? 'أنت' : null,
          },
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'dispute_id': disputeId,
      'sender_user_id': senderUserId,
      'sender_workspace': senderWorkspace,
      'message': message,
      'created_at': createdAt,
    };
  }
}
