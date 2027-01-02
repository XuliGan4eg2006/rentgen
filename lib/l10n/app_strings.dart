/// Lightweight built-in localization for Rentgen (English, Russian, Chinese).
///
/// The active language is synced from [SettingsStore.language] so switching
/// languages in Settings updates the entire UI immediately without restart.
enum AppLanguage {
  en('en', 'English'),
  ru('ru', 'Русский'),
  zh('zh', '中文');

  const AppLanguage(this.code, this.nativeName);

  /// Stable persistence code stored in SharedPreferences.
  final String code;

  /// Language name shown in the Settings picker (always in its own script).
  final String nativeName;

  /// Parses a stored code or display name, falling back to [AppLanguage.en].
  static AppLanguage parse(String? raw) {
    final v = raw?.trim().toLowerCase() ?? '';
    return switch (v) {
      'ru' || 'russian' || 'русский' => AppLanguage.ru,
      'zh' || 'zh-cn' || 'zh_cn' || 'chinese' || '中文' || '简体中文' =>
        AppLanguage.zh,
      _ => AppLanguage.en,
    };
  }
}

class L10n {
  L10n._();

  static AppLanguage current = AppLanguage.en;

  static void setLanguage(AppLanguage lang) {
    current = lang;
  }

  /// Returns the string for [current] language.
  static String tr(
    String en, {
    required String ru,
    required String zh,
  }) => switch (current) {
    AppLanguage.en => en,
    AppLanguage.ru => ru,
    AppLanguage.zh => zh,
  };

  /// Russian plural form helper (`1 сервер`, `2 сервера`, `5 серверов`).
  static String ruPlural(int n, String one, String few, String many) {
    final abs = n.abs();
    final mod100 = abs % 100;
    if (mod100 >= 11 && mod100 <= 14) return many;
    return switch (abs % 10) {
      1 => one,
      2 || 3 || 4 => few,
      _ => many,
    };
  }

  static String serverCount(int n) => switch (current) {
    AppLanguage.en => '$n ${n == 1 ? 'server' : 'servers'}',
    AppLanguage.ru => '$n ${ruPlural(n, 'сервер', 'сервера', 'серверов')}',
    AppLanguage.zh => '$n 个服务器',
  };

  static String serverCountUpper(int n) => switch (current) {
    AppLanguage.en => '$n ${n == 1 ? 'SERVER' : 'SERVERS'}',
    AppLanguage.ru =>
      '$n ${ruPlural(n, 'СЕРВЕР', 'СЕРВЕРА', 'СЕРВЕРОВ')}',
    AppLanguage.zh => '$n 个服务器',
  };

  static String ruleCount(int n) => switch (current) {
    AppLanguage.en => '$n active rule${n == 1 ? '' : 's'}',
    AppLanguage.ru =>
      '$n ${ruPlural(n, 'активное правило', 'активных правила', 'активных правил')}',
    AppLanguage.zh => '$n 条生效规则',
  };

  static String appCount(int n) => switch (current) {
    AppLanguage.en => '$n app${n == 1 ? '' : 's'}',
    AppLanguage.ru =>
      '$n ${ruPlural(n, 'приложение', 'приложения', 'приложений')}',
    AppLanguage.zh => '$n 个应用',
  };

  static String lineCount(int n, String formatted) => switch (current) {
    AppLanguage.en => '$formatted ${n == 1 ? 'line' : 'lines'}',
    AppLanguage.ru => '$formatted ${ruPlural(n, 'строка', 'строки', 'строк')}',
    AppLanguage.zh => '$formatted 行',
  };

  static String warningCount(int n) => switch (current) {
    AppLanguage.en => '$n warning${n == 1 ? '' : 's'}',
    AppLanguage.ru =>
      '$n ${ruPlural(n, 'предупреждение', 'предупреждения', 'предупреждений')}',
    AppLanguage.zh => '$n 条警告',
  };

  static String errorCount(int n) => switch (current) {
    AppLanguage.en => '$n error${n == 1 ? '' : 's'}',
    AppLanguage.ru => '$n ${ruPlural(n, 'ошибка', 'ошибки', 'ошибок')}',
    AppLanguage.zh => '$n 条错误',
  };

  static String ago(DateTime? t) {
    if (t == null) {
      return tr('never', ru: 'никогда', zh: '从未');
    }
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) {
      return tr('just now', ru: 'только что', zh: '刚刚');
    }
    if (d.inHours < 1) {
      return tr(
        '${d.inMinutes} min ago',
        ru: '${d.inMinutes} мин назад',
        zh: '${d.inMinutes} 分钟前',
      );
    }
    if (d.inDays < 1) {
      return tr(
        '${d.inHours} h ago',
        ru: '${d.inHours} ч назад',
        zh: '${d.inHours} 小时前',
      );
    }
    return tr(
      '${d.inDays} d ago',
      ru: '${d.inDays} дн назад',
      zh: '${d.inDays} 天前',
    );
  }

  static String updatedAgo(DateTime? t) {
    if (t == null) {
      return tr('never updated', ru: 'не обновлялось', zh: '从未更新');
    }
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) {
      return tr(
        'updated just now',
        ru: 'обновлено только что',
        zh: '刚刚更新',
      );
    }
    if (d.inHours < 1) {
      return tr(
        'updated ${d.inMinutes} min ago',
        ru: 'обновлено ${d.inMinutes} мин назад',
        zh: '${d.inMinutes} 分钟前更新',
      );
    }
    if (d.inDays < 1) {
      return tr(
        'updated ${d.inHours} h ago',
        ru: 'обновлено ${d.inHours} ч назад',
        zh: '${d.inHours} 小时前更新',
      );
    }
    return tr(
      'updated ${d.inDays} day${d.inDays == 1 ? '' : 's'} ago',
      ru: 'обновлено ${d.inDays} ${ruPlural(d.inDays, 'день', 'дня', 'дней')} назад',
      zh: '${d.inDays} 天前更新',
    );
  }
}

/// Shorthand for [L10n.tr].
String tr(String en, {required String ru, required String zh}) =>
    L10n.tr(en, ru: ru, zh: zh);
