/// Resolved configuration values for legal documents and support channels.
class LegalSupportValues {
  const LegalSupportValues({
    required this.privacyPolicyUrl,
    required this.termsOfUseUrl,
    required this.accountDeletionUrl,
    required this.statementVerifyUrl,
    required this.supportEmail,
    required this.supportWhatsApp,
  });

  final String privacyPolicyUrl;
  final String termsOfUseUrl;
  final String accountDeletionUrl;
  final String statementVerifyUrl;
  final String supportEmail;
  final String supportWhatsApp;
}

/// Centralized legal & support configuration, configurable at build time via
/// `--dart-define` with safe production defaults.
class LegalSupportConfig {
  LegalSupportConfig._();

  /// Year and month. The server compares it: from 2027-01 on, the documents
  /// tell people about ratings (`private.ratings_documents_version`).
  static const String legalDocumentVersion = '2027-01';
  static const String defaultBaseUrl =
      'https://engmoalshebly.github.io/muthbat';
  static const String defaultSupportEmail = 'support@muthbat.app';

  static const String _envBaseUrl = String.fromEnvironment('LEGAL_BASE_URL');
  static const String _envPrivacyUrl = String.fromEnvironment(
    'PRIVACY_POLICY_URL',
  );
  static const String _envTermsUrl = String.fromEnvironment('TERMS_OF_USE_URL');
  static const String _envAccountDeletionUrl = String.fromEnvironment(
    'ACCOUNT_DELETION_URL',
  );
  static const String _envStatementVerifyUrl = String.fromEnvironment(
    'STATEMENT_VERIFY_URL',
  );
  static const String _envSupportEmail = String.fromEnvironment(
    'SUPPORT_EMAIL',
  );
  static const String _envSupportWhatsApp = String.fromEnvironment(
    'SUPPORT_WHATSAPP',
  );

  static LegalSupportValues get current => resolve(
    baseUrl: _envBaseUrl,
    privacyPolicyUrl: _envPrivacyUrl,
    termsOfUseUrl: _envTermsUrl,
    accountDeletionUrl: _envAccountDeletionUrl,
    statementVerifyUrl: _envStatementVerifyUrl,
    supportEmail: _envSupportEmail,
    supportWhatsApp: _envSupportWhatsApp,
  );

  static String get privacyPolicyUrl => current.privacyPolicyUrl;
  static String get termsOfUseUrl => current.termsOfUseUrl;
  static String get accountDeletionUrl => current.accountDeletionUrl;
  static String get statementVerifyUrl => current.statementVerifyUrl;
  static String get supportEmail => current.supportEmail;
  static String get supportWhatsApp => current.supportWhatsApp;

  static LegalSupportValues resolve({
    String baseUrl = '',
    String privacyPolicyUrl = '',
    String termsOfUseUrl = '',
    String accountDeletionUrl = '',
    String statementVerifyUrl = '',
    String supportEmail = '',
    String supportWhatsApp = '',
  }) {
    final normalizedBase = _normalizeHttpsBase(baseUrl, defaultBaseUrl);
    return LegalSupportValues(
      privacyPolicyUrl: _resolvePageUrl(
        privacyPolicyUrl,
        '$normalizedBase/privacy/',
      ),
      termsOfUseUrl: _resolvePageUrl(termsOfUseUrl, '$normalizedBase/terms/'),
      accountDeletionUrl: _resolvePageUrl(
        accountDeletionUrl,
        '$normalizedBase/account-deletion/',
      ),
      statementVerifyUrl: _resolvePageUrl(
        statementVerifyUrl,
        '$normalizedBase/verify/',
      ),
      supportEmail: _normalizeSupportEmail(supportEmail),
      supportWhatsApp: _normalizeDigits(supportWhatsApp),
    );
  }

  static String _normalizeHttpsBase(String raw, String fallback) {
    final trimmed = raw.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.isEmpty) return fallback;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      return fallback;
    }
    return trimmed;
  }

  static String _resolvePageUrl(String raw, String fallback) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return fallback;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      return fallback;
    }
    return trimmed;
  }

  static String _normalizeSupportEmail(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || !trimmed.contains('@')) return defaultSupportEmail;
    return trimmed;
  }

  static String _normalizeDigits(String raw) {
    return raw.trim().replaceAll(RegExp(r'\D'), '');
  }
}
