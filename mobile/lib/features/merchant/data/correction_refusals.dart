/// Why the server refuses to correct an entry, by a fragment of its message.
/// Used where an entry is amended and in the list of refused operations.
const correctionRefusals = <String, String>{
  'Only the author can amend':
      'لا يمكن تعديل هذا القيد إلا من الشخص الذي سجّله.',
  'Entry changed or already corrected':
      'تغيّر القيد أو صُحّح سابقًا. حدّث الحساب ثم أعد المحاولة.',
  'Entry already reversed': 'عُكس هذا القيد سابقًا.',
  'Resolve the active dispute first':
      'على هذا القيد اعتراض مفتوح. احسم الاعتراض أولًا ثم عدّل القيد.',
  'Entry has an active dispute': 'على هذا القيد اعتراض مفتوح. احسمه أولًا.',
  'Dispute is already resolved': 'حُسم هذا الاعتراض بقرار آخر.',
  'below zero':
      'التصحيح يجعل رصيد العميل دائنًا، وإعدادات المتجر لا تسمح بذلك.',
  'Payment exceeds current balance':
      'السداد أكبر من رصيد العميل، وإعدادات المتجر لا تسمح بذلك.',
  'Discount cannot exceed':
      'لا يمكن أن يتجاوز الخصم الرصيد المستحق على العميل.',
  'Credit limit exceeded':
      'يتجاوز رصيد العميل حده الائتماني. ارفع الحد من بيانات العميل ثم أعد المحاولة.',
  'Business customer not found or archived':
      'العميل مؤرشف. استعده أولًا ثم أعد المحاولة.',
};

/// An amendment is dated like the entry it replaces, so it cannot be posted
/// into a period that has been closed since.
const closedPeriodAmendment =
    'تاريخ هذا القيد يقع في فترة محاسبية مقفلة، فلا يمكن تعديله. سجّل قيدًا جديدًا بتاريخ اليوم بدلًا من ذلك.';
