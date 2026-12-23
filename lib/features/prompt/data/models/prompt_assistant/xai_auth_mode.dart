/// 仅 [ProviderPreset.xai] 使用的认证方式。
enum XaiAuthMode {
  apiKey,
  oauth;

  static XaiAuthMode? fromName(String? value) {
    if (value == null || value.isEmpty) return null;
    for (final mode in XaiAuthMode.values) {
      if (mode.name == value) return mode;
    }
    return null;
  }
}

/// xAI OAuth 会话的非敏感状态摘要，仅用于界面展示与状态判定。
class XaiOAuthSessionSummary {
  const XaiOAuthSessionSummary({
    required this.signedIn,
    this.accountLabel,
    this.needsReauth = false,
  });

  static const signedOut = XaiOAuthSessionSummary(signedIn: false);

  final bool signedIn;
  final String? accountLabel;
  final bool needsReauth;

  XaiOAuthSessionSummary copyWith({
    bool? signedIn,
    String? accountLabel,
    bool clearAccountLabel = false,
    bool? needsReauth,
  }) {
    return XaiOAuthSessionSummary(
      signedIn: signedIn ?? this.signedIn,
      accountLabel: clearAccountLabel
          ? null
          : (accountLabel ?? this.accountLabel),
      needsReauth: needsReauth ?? this.needsReauth,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is XaiOAuthSessionSummary &&
      other.signedIn == signedIn &&
      other.accountLabel == accountLabel &&
      other.needsReauth == needsReauth;

  @override
  int get hashCode => Object.hash(signedIn, accountLabel, needsReauth);
}
