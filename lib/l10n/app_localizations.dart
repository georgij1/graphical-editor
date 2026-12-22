import 'package:flutter/material.dart';

/// Lightweight localization for the editor UI.
///
/// English strings are used directly as keys in the source code, so any string
/// that is not (yet) translated simply falls back to English. Only the Russian
/// dictionary below needs to be maintained.
class AppLocalizations {
  const AppLocalizations(this.locale, {this.customMapping = const <String, String>{}});

  final Locale locale;
  final Map<String, String> customMapping;

  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('ru'),
  ];

  static const AppLocalizations _fallback = AppLocalizations(Locale('en'));

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  static Map<String, String> _customMapping = const <String, String>{};
  static String _customLanguageCode = '';

  static void configureCustomLanguage({String code = '', Map<String, String> mapping = const <String, String>{}}) {
    _customLanguageCode = code;
    _customMapping = mapping;
  }

  static AppLocalizations of(BuildContext context) =>
      Localizations.of<AppLocalizations>(context, AppLocalizations) ??
      _fallback;

  bool get isRussian => locale.languageCode == 'ru';

  /// Translates [key] (an English phrase) to the active language.
  String tr(String key) {
    if (isRussian) return _ru[key] ?? key;
    final hasCustom = _customLanguageCode.isNotEmpty;
    if (hasCustom || locale.languageCode.startsWith('custom_')) {
      final mapped = customMapping[key] ?? _customMapping[key];
      if (mapped != null && mapped.isNotEmpty) return mapped;
      return _applyAlphabet(key);
    }
    return key;
  }

  String _applyAlphabet(String input) {
    final alphabet = customMapping['__alphabet__'] ?? _customMapping['__alphabet__'] ?? '';
    final sourceAlphabet = customMapping['__source_alphabet__'] ?? _customMapping['__source_alphabet__'] ?? '';
    if (alphabet.isEmpty || sourceAlphabet.isEmpty) return input;
    final src = sourceAlphabet.split(',');
    final dst = alphabet.split(',');
    if (src.isEmpty || src.length != dst.length) return input;
    final map = <String, String>{};
    for (var i = 0; i < src.length; i++) {
      map[src[i]] = dst[i];
      final up = src[i].toUpperCase();
      final dup = dst[i].toUpperCase();
      if (up != src[i] || dup != dst[i]) map[up] = dup;
    }
    final buf = StringBuffer();
    for (final ch in input.split('')) {
      buf.write(map[ch] ?? ch);
    }
    return buf.toString();
  }

  String _plural(
    int n, {
    required String enOne,
    required String enMany,
    required String ruOne,
    required String ruFew,
    required String ruMany,
  }) {
    if (!isRussian) return n == 1 ? enOne : enMany;
    final mod10 = n % 10;
    final mod100 = n % 100;
    if (mod10 == 1 && mod100 != 11) return ruOne;
    if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) return ruFew;
    return ruMany;
  }

  String nodes(int n) =>
      '$n ${isRussian ? _plural(n, enOne: 'node', enMany: 'nodes', ruOne: 'узел', ruFew: 'узла', ruMany: 'узлов') : (n == 1 ? 'node' : 'nodes')}';

  String scenes(int n) =>
      '$n ${isRussian ? _plural(n, enOne: 'scene', enMany: 'scenes', ruOne: 'сцена', ruFew: 'сцены', ruMany: 'сцен') : (n == 1 ? 'scene' : 'scenes')}';

  String issuesFound(int n) =>
      isRussian ? 'Найдено проблем: $n' : '$n issue${n == 1 ? '' : 's'} found';

  /// "2 errors, 1 warning" / «2 ошибки, 1 предупреждение» — the summary line
  /// of the code editor's validation bar (IntelliJ shows the same counts).
  String validationSummary(int errors, int warnings) =>
      '$errors ${_plural(errors, enOne: 'error', enMany: 'errors', ruOne: 'ошибка', ruFew: 'ошибки', ruMany: 'ошибок')}, '
      '$warnings ${_plural(warnings, enOne: 'warning', enMany: 'warnings', ruOne: 'предупреждение', ruFew: 'предупреждения', ruMany: 'предупреждений')}';

  /// Position prefix of a validation issue: "Line 3, column 14: " /
  /// «Строка 3, столбец 14: ». Empty when the position is unknown.
  String issueLocation(int? line, int? column) {
    if (line == null) return '';
    if (isRussian) {
      return column == null
          ? 'Строка $line: '
          : 'Строка $line, столбец $column: ';
    }
    return column == null ? 'Line $line: ' : 'Line $line, column $column: ';
  }

  String selected(String name) =>
      isRussian ? 'Выбрано: $name' : 'Selected: $name';

  String canvasSize(int width, int height) =>
      isRussian ? 'Холст $width×$height' : 'Canvas $width×$height';

  String deleteProject(String name) => isRussian
      ? 'Удалить «$name» и все его сцены?'
      : 'Delete "$name" and all its scenes?';

  String deleteScene(String name) =>
      isRussian ? 'Удалить «$name.fxml»?' : 'Delete "$name.fxml"?';

  String fileLabel(String path) => isRussian ? 'Файл: $path' : 'File: $path';

  /// "Owner: ivanov@mail.ru" / "Владелец: ivanov@mail.ru".
  String owner(String? email) => isRussian
      ? 'Владелец: ${email ?? 'гость'}'
      : 'Owner: ${email ?? 'guest'}';

  /// Caption of the owner field in the project settings.
  String get ownerLabel => isRussian ? 'Владелец' : 'Owner';

  /// "Projects 1–12 of 37" / "Проекты 1–12 из 37".
  String projectPageRange(int from, int to, int total) => isRussian
      ? 'Проекты $from–$to из $total'
      : 'Projects $from–$to of $total';

  String couldNotOpenLink(String title) => isRussian
      ? 'Не удалось открыть ссылку для «$title».'
      : 'Could not open the download link for $title.';

  static const Map<String, String> _ru = <String, String>{
    // ------------------------------------------------------------------ login
    'Sign in to store your projects in the cloud.':
        'Войдите, чтобы хранить проекты в облаке.',
    'Sign in': 'Войти',
    'Create account': 'Создать аккаунт',
    'Email': 'Эл. почта',
    'Password': 'Пароль',
    'Confirm password': 'Подтвердите пароль',
    'Enter a valid email address.': 'Введите корректный адрес эл. почты.',
    'Password must be at least 6 characters.':
        'Пароль должен содержать не менее 6 символов.',
    'Passwords do not match.': 'Пароли не совпадают.',
    'or continue with': 'или продолжить через',
    'Not configured on server': 'Не настроено на сервере',
    'Google': 'Google',
    'Yandex': 'Яндекс',
    'VK': 'ВК',
    'T-Bank': 'Т-Банк',

    // --------------------------------------------------------------- account
    'Account': 'Аккаунт',
    'Signed in': 'Вы вошли',
    'Download client': 'Скачать клиент',
    'Sign out': 'Выйти',
    'Projects': 'Проекты',
    'Components': 'Компоненты',
    'Drag to resize. Double click to fit the content.':
        'Потяните, чтобы изменить размер. Двойной щелчок — по содержимому.',
    'Project': 'Проект',
    'Run preview': 'Запустить превью',
    'Browser preview of the current scene': 'Превью текущей сцены в браузере',
    'Refresh preview': 'Обновить превью',
    'Close preview': 'Закрыть превью',
    'Live document': 'Текущий документ',
    'Outline': 'Структура',
    'Inspector': 'Свойства',
    'Loading…': 'Загрузка…',
    'Language': 'Язык',
    'Settings': 'Настройки',
    // ------------------------------------------------------------- профиль
    'Profile': 'Профиль',
    'Login': 'Логин',
    'Choose picture': 'Выбрать фото',
    'Remove picture': 'Удалить фото',
    'PNG or JPEG, up to 400 KB.': 'PNG или JPEG, до 400 КБ.',
    'Current password': 'Текущий пароль',
    'New password': 'Новый пароль',
    'Change password': 'Сменить пароль',
    'Login updated.': 'Логин обновлён.',
    'Password changed.': 'Пароль изменён.',
    'Picture updated.': 'Аватар обновлён.',
    'Picture removed.': 'Аватар удалён.',
    'The login is unchanged.': 'Логин не изменился.',
    'The picture is too large.': 'Картинка слишком большая.',
    'The picture could not be read.': 'Не удалось прочитать картинку.',
    'Current password is incorrect.': 'Текущий пароль указан неверно.',
    'Could not change the login.': 'Не удалось изменить логин.',
    'Could not change the password.': 'Не удалось изменить пароль.',
    'Could not upload the picture.': 'Не удалось загрузить аватар.',
    'Could not remove the picture.': 'Не удалось удалить аватар.',
    'You are not signed in.': 'Вы не авторизованы.',
    'Server error.': 'Ошибка сервера.',
    'Authentication failed.': 'Ошибка авторизации.',
    'Theme': 'Тема',
    'Theme of the editor interface.': 'Тема оформления редактора.',
    'System default': 'Как в системе',
    'Light': 'Светлая',
    'Dark': 'Тёмная',
    'Interface language': 'Язык интерфейса',
    'Language of the editor interface.': 'Язык интерфейса редактора.',
    'Could not open the selected file.': 'Не удалось открыть выбранный файл.',
    'Document saved.': 'Документ сохранён.',
    'Save cancelled.': 'Сохранение отменено.',

    // ---------------------------------------------------------------- toolbar
    'New document': 'Новый документ',
    'Open FXML…': 'Открыть FXML…',
    'Save FXML': 'Сохранить FXML',
    'Save document': 'Сохранить документ',
    'Download FXML…': 'Скачать FXML…',
    'Undo (Ctrl+Z)': 'Отменить (Ctrl+Z)',
    'Redo (Ctrl+Y)': 'Вернуть (Ctrl+Y)',
    'Toggle grid': 'Сетка',
    'Zoom out': 'Уменьшить',
    'Zoom in': 'Увеличить',
    'More': 'Ещё',
    'Load example': 'Пример',
    'View / edit FXML': 'Просмотр/правка FXML',

    // ------------------------------------------------------------- status bar
    'Unsaved changes': 'Не сохранено',
    'Saved': 'Сохранено',
    'Save settings': 'Настройки сохранения',
    'Automatically': 'Автоматически',
    'Save changes automatically': 'Сохранять изменения автоматически',
    'By button': 'По кнопке',
    'Save only when you click Save': 'Сохранять только по нажатию кнопки',
    'By Ctrl+S': 'По Ctrl+S',
    'Save only with Ctrl+S': 'Сохранять только по Ctrl+S',
    'Dependencies': 'Зависимости',
    'No dependencies found.': 'Зависимости не найдены.',
    'dependencyManagement': 'dependencyManagement',
    'Source applied.': 'Исходный код применён.',
    'Apply failed.': 'Не удалось применить.',
    'Access denied': 'Доступ запрещён',
    'project.json is an internal project file and cannot be edited.': 'project.json — внутренний файл проекта, его нельзя редактировать.',
    'Attach stylesheet': 'Подключить стилевой файл',
    'No stylesheet files found in the project.': 'В проекте не найдены стилевые файлы.',
    'Stylesheet attached to the scene.': 'Стилевой файл подключён к сцене.',
    'Could not attach stylesheet.': 'Не удалось подключить стилевой файл.',
    'Connected to this scene': 'Подключён к этой сцене',
    'Save': 'Сохранить',
    'Preview': 'Просмотр',

    // -------------------------------------------------------------- palette
    'Search components': 'Поиск компонентов',
    'Layout': 'Разметка',
    'Controls': 'Элементы управления',
    'Shapes': 'Фигуры',
    'Text': 'Текст',
    'Menus': 'Меню',
    'Charts': 'Диаграммы',
    'Misc': 'Разное',

    // ------------------------------------------------------------- projects
    'New project': 'Новый проект',
    'Import project': 'Импорт проекта',
    'No projects yet': 'Пока нет проектов',
    'Create a JavaFX application to start building. Projects (FXML scenes and generated Java sources) are saved automatically on this device.': 'Создайте JavaFX-приложение, чтобы начать. Проекты (FXML-сцены и сгенерированный Java-код) сохраняются автоматически на этом устройстве.',
    'Back to projects': 'К списку проектов',
    'New scene': 'Новая сцена',
    'New folder': 'Новая папка',
    'Folder name': 'Имя папки',
    'Folder': 'Папка',
    'ignored': 'игнорируется',
    'Markdown source is empty.': 'Источник Markdown пуст.',
    'Unclosed code block (```).': 'Незакрытый блок кода (```).',
    'Gitignore source is empty.': 'Файл .gitignore пуст.',
    'example': 'пример',
    'Examples from rules:': 'Виртуальные пути из правил (примеры):',
    'Gitignore applied.': 'Файл .gitignore применён.',
    'No project open.': 'Проект не открыт.',
    'Cannot delete the project root.': 'Нельзя удалить корень проекта.',
    'Cannot rename the project root.': 'Нельзя переименовать корень проекта.',
    'New file': 'Новый файл',
    'File name': 'Имя файла',
    'File type': 'Тип файла',
    'Custom extension': 'Своё расширение',
    'Enter extension including the dot (e.g., .json, .yaml, .css)':
        'Введите расширение, включая точку (например, .json, .yaml, .css)',
    'Java': 'Java',
    'FXML': 'FXML',
    'XML': 'XML',
    'Markdown': 'Markdown',
    'Custom': 'Другой',
    'Rename project': 'Переименовать проект',
    'Export project': 'Экспорт проекта',
    'Delete project': 'Удалить проект',
    'Rename': 'Переименовать',
    'Duplicate': 'Дублировать',
    'Download project sources': 'Скачать исходники проекта',
    'Project sources downloaded.': 'Исходники проекта скачаны.',
    'Could not download project sources.': 'Не удалось скачать исходники проекта.',
    'Download build': 'Скачать сборку',
    'Export': 'Экспорт',
    'Delete': 'Удалить',
    'Delete account': '\u0423\u0434\u0430\u043b\u0438\u0442\u044c \u0430\u043a\u043a\u0430\u0443\u043d\u0442',
    'Are you sure you want to delete your account? This action cannot be undone.': '\u0412\u044b \u0443\u0432\u0435\u0440\u0435\u043d\u044b, \u0447\u0442\u043e \u0445\u043e\u0442\u0438\u0442\u0435 \u0443\u0434\u0430\u043b\u0438\u0442\u044c \u0430\u043a\u043a\u0430\u0443\u043d\u0442? \u042d\u0442\u043e \u0434\u0435\u0439\u0441\u0442\u0432\u0438\u0435 \u043d\u0435\u043b\u044c\u0437\u044f \u043e\u0442\u043c\u0435\u043d\u0438\u0442\u044c.',
    'Danger zone': '\u041e\u043f\u0430\u0441\u043d\u0430\u044f \u0437\u043e\u043d\u0430',
    'Open': 'Открыть',
    'Open source': 'Открыть исходник',
    'Project imported.': 'Проект импортирован.',
    'Import failed.': 'Не удалось импортировать проект.',
    'Project exported.': 'Проект экспортирован.',
    'Export failed.': 'Не удалось экспортировать проект.',
    'Archive format': 'Формат архива',
    'Build tool': 'Сборочная система',
    'Build files added to the archive root.':
        'Файлы сборки добавляются в корень архива.',
    'None': 'Нет',
    'Only sources and scenes': 'Только исходники и сцены',
    'generated on export': 'создаётся при экспорте',
    'Include Java sources': 'Включить Java-исходники',
    'Build': 'Собрать',
    'Build project': 'Собрать проект',
    'Build finished.': 'Сборка завершена.',
    'Build failed.': 'Сборка не удалась.',
    'Download ready JAR': 'Скачать готовый JAR',
    'Artifact': 'Артефакт',
    'app.jar — needs JavaFX on the classpath':
        'app.jar — нужен JavaFX в classpath',
    'JAR + JavaFX runtime + run scripts for Windows, Linux and macOS':
        'JAR + среда JavaFX + скрипты запуска для Windows, Linux и macOS',
    'The project is compiled on the build server.':
        'Проект компилируется на сервере сборки.',
    'The project will be compiled on the build server and a ready-to-run JAR will be downloaded.': 'Проект будет скомпилирован на сервере сборки, и вы сможете скачать готовый JAR.',
    'Compiling…': 'Компиляция…',
    'Build analysis': 'Анализ сборки',
    'Score': 'Оценка',
    'Build time': 'Время сборки',
    'Issues found': 'Найденные проблемы',
    'Recommendations': 'Рекомендации',
    'No issues found. The project looks healthy.':
        'Проблем не обнаружено. Проект выглядит здоровым.',
    'Add the generated Java files to the archive.':
        'Добавить сгенерированные Java-файлы в архив.',
    'Where will the application be used?': 'Где будет использоваться приложение?',
    'Executable bundle': 'Исполняемый пакет',
    'Kiosk mode': 'Режим киоска',
    'Start full-screen without a title bar. ESC is disabled.':
        'Запуск на весь экран без заголовка. ESC отключён.',
    // ---- Export check / build analysis report ----
    'Export check': 'Проверка экспорта',
    'Project check': 'Проверка проекта',
    'Details': 'Подробнее',
    'Export anyway': 'Всё равно экспортировать',
    'Fix issues': 'Исправить',
    'Expand all': 'Развернуть всё',
    'Collapse all': 'Свернуть всё',
    'No scenes in the project.': 'В проекте нет сцен.',
    'Markdown file "{0}" is empty.': 'Markdown-файл «{0}» пуст.',
    'Gitignore file "{0}" is empty.': 'Файл .gitignore «{0}» пуст.',
    'Fix the .gitignore files listed above.': 'Исправьте указанные выше файлы .gitignore.',
    'Markdown file "{0}": an unclosed code block (```).': 'Markdown-файл «{0}»: незакрытый блок кода (```).',
    'Fix the Markdown files listed above.': 'Исправьте указанные выше Markdown-файлы.',
    'Add at least one scene to the project.':
        'Добавьте в проект хотя бы одну сцену.',
    'Java package is invalid.': 'Некорректный Java-пакет.',
    'Fix the Java package in project settings (letters, digits, underscores, dots).': 'Исправьте Java-пакет в настройках проекта (буквы, цифры, подчёркивания, точки).',
    'Main class is not set.': 'Не задан главный класс.',
    'Set the main class in project settings.':
        'Задайте главный класс в настройках проекта.',
    'Project description is empty.': 'Описание проекта пустое.',
    'Add a description — it will appear in the exported README.':
        'Добавьте описание — оно попадёт в экспортируемый README.',
    'Check the build log in the history window.':
        'Посмотрите журнал сборки в окне истории.',
    'Build took more than 10 seconds.': 'Сборка заняла более 10 секунд.',
    'Consider simplifying the project or scenes.':
        'Упростите проект или сцены.',
    'The controller package must match the project package "{0}". Update the scene controllers or the package in the settings.': 'Пакет контроллера должен совпадать с пакетом проекта «{0}». Обновите контроллеры сцен или пакет в настройках.',
    'Scene "{0}": the FXML refers to the controller "{1}", but the project package is "{2}". The application will not start.': 'Сцена «{0}»: FXML ссылается на контроллер «{1}», а пакет проекта — «{2}». Приложение не запустится.',
    'Scene "{0}": the FXML controller "{1}" differs from the scene controller "{2}".': 'Сцена «{0}»: контроллер в FXML «{1}» отличается от контроллера сцены «{2}».',
    'Scene "{0}": the FXML refers to a controller, but the scene has no controller class.': 'Сцена «{0}»: FXML ссылается на контроллер, но у сцены нет класса контроллера.',
    'Scene "{0}": the controller "{1}" lies outside the project package "{2}".':
        'Сцена «{0}»: контроллер «{1}» находится вне пакета проекта «{2}».',
    'Scene "{0}": the element "{1}" is used, but the import "{2}" is missing. The application will not start.': 'Сцена «{0}»: используется элемент «{1}», но импорт «{2}» отсутствует. Приложение не запустится.',
    'Every element used in a scene needs its own <?import?> line in the FXML file. The automatic fix adds the missing imports.': 'Каждый элемент сцены должен иметь строку <?import?> в файле FXML. Автоисправление добавит недостающие импорты.',
    'Scene actions': 'Действия со сценой',
    'Project files': 'Файлы проекта',
    'Project actions': 'Действия с проектом',
    'Project settings': 'Настройки проекта',
    'Project details': 'Сведения о проекте',
    'Root project name': 'Имя корневого проекта',
    'Not set': 'Не задано',
    'Included projects': 'Подключённые проекты',
    'No included projects found.': 'Подключённые проекты не найдены.',
    'Module name': 'Имя модуля',
    'Add module': 'Добавить модуль',
    'Edit module': 'Изменить модуль',
    'Edit': 'Изменить',
    'Module name is required': 'Укажите имя модуля',
    'Invalid module name': 'Некорректное имя модуля',
    'Module is already included': 'Модуль уже подключён',
    'Ignore rules': 'Правила игнорирования',
    'Add pattern': 'Добавить правило',
    'Edit pattern': 'Изменить правило',
    'Add file': 'Добавить файл',
    'Add folder': 'Добавить папку',
    'Pattern': 'Шаблон',
    'Pattern is required': 'Укажите шаблон',
    'Invalid pattern': 'Некорректный шаблон',
    'No ignore rules found.': 'Правила игнорирования не найдены.',
    'Select file to ignore': 'Выберите файл для игнорирования',
    'Select folder to ignore': 'Выберите папку для игнорирования',
    'Search': 'Поиск',
    'No folders found.': 'Папки не найдены.',
    'No files found.': 'Файлы не найдены.',
    'Ignored files preview': 'Предпросмотр игнорируемых файлов',
    'Participants': 'Участники',
    'Shared mode': 'Совместный режим',
    'Editor': 'Редактор',
    'Viewer': 'Наблюдатель',
    'Email of the participant': 'Почта участника',
    'Participant': 'Участник',
    'Rights': 'Права',
    'Invite by link': 'Пригласить по ссылке',
    'Release notes': 'Заметки о версии',
    'What has changed in this version?': 'Что изменилось в этой версии?',
    'Previous builds': 'Предыдущие сборки',
    'Reading the history…': 'Читаем историю…',
    'History': 'История',
    'No notes': 'Без заметок',
    'The project has no versions yet: build it to release the first one.':
        'У проекта ещё нет версий: соберите его, чтобы выпустить первую.',
    'The first version of the project': 'Первая версия проекта',
    'Version {0} will be released (the last one was {1})':
        'Выпускается версия {0} (предыдущая — {1})',
    'Version {0} is already released': 'Версия {0} уже выпущена',
    'Date': 'Дата',
    'Author': 'Автор',
    'Scenes': 'Сцены',
    'Notes': 'Заметки',
    'Changes compared to the previous version:':
        'Изменения по сравнению с предыдущей версией:',
    'File diff': 'Diff файла',
    'No file content changes.': 'Нет изменений в содержимом файла.',
    'What changed': 'Что изменилось',
    'Changed file': 'Изменённый файл',
    'Change': 'Изменение',
    'Scenes count': 'Количество сцен',
    'Files count': 'Количество файлов',
    'No specific changes recorded.': 'Конкретных изменений не записано.',
    'Added scenes:': 'Добавленные сцены:',
    'Removed scenes:': 'Удалённые сцены:',
    'This is the first version of the project.': 'Это первая версия проекта.',
    'Invitation link': 'Ссылка для приглашения',
    'Invitation': 'Приглашение',
    'Join the project': 'Присоединиться',
    'Later': 'Позже',
    'Copied': 'Скопировано',
    'You have joined the project.': 'Вы присоединились к проекту.',
    'Could not join the project.': 'Не удалось присоединиться к проекту.',
    'Send the link to the person: they join the project when they open it.': 'Отправьте ссылку человеку: он присоединится к проекту, когда её откроет.',
    'You are invited to the project "{0}" of {1}. Do you want to join it?':
        'Вас пригласили в проект «{0}» ({1}). Присоединиться?',
    'Pick an account or type an email': 'Выберите аккаунт или введите почту',
    'Add participant': 'Добавить участника',
    'Remove participant': 'Убрать участника',
    'Publish for the participants': 'Опубликовать для участников',
    'The participant has been added.': 'Участник добавлен.',
    'Could not add the participant.': 'Не удалось добавить участника.',
    'The rights have been changed.': 'Права изменены.',
    'Could not change the rights.': 'Не удалось изменить права.',
    'Could not remove the participant.': 'Не удалось удалить участника.',
    'The participant has been removed.': 'Участник удалён.',
    'The project has been published for the participants.':
        'Проект опубликован для участников.',
    'Enter the email of the participant.': 'Введите почту участника.',
    'Nobody has been invited yet. Add a participant to work on the project together.': 'Участники ещё не приглашены. Добавьте участника для совместной работы над проектом.',
    'Open project': 'Открыть проект',
    'Actions': 'Действия',
    'Project renamed.': 'Проект переименован.',
    'Project duplicated.': 'Проект продублирован.',
    'A project with this name already exists.':
        '\u041f\u0440\u043e\u0435\u043a\u0442 \u0441 \u0442\u0430\u043a\u0438\u043c \u0438\u043c\u0435\u043d\u0435\u043c \u0443\u0436\u0435 \u0441\u0443\u0449\u0435\u0441\u0442\u0432\u0443\u0435\u0442.',
    'Project name is empty.': 'Название проекта не может быть пустым.',
    'Description': 'Описание',
    'Description saved.': 'Описание сохранено.',
    'Project updated.': 'Проект обновлён.',
    'Shown in the README of the export.': 'Показывается в README при экспорте.',
    'Previous page': 'Предыдущая страница',
    'Next page': 'Следующая страница',
    'Choose a project': 'Выберите проект',
    'Search projects': 'Поиск проектов',
    'No projects found': 'Проекты не найдены',
    'All projects': 'Все проекты',
    'Owned by me': 'Мои проекты',
    'Shared with me': 'Доступные мне',
    'Home icon': 'Иконка главного экрана',
    'Icon shown on the home screen and in the editor header.': 'Иконка, отображаемая на главном экране и в заголовке редактора.',
    'All time': 'За всё время',
    'Last 24 hours': 'За 24 часа',
    'Last 7 days': 'За 7 дней',
    'Last 30 days': 'За 30 дней',
    'Create your first JavaFX application to start building scenes and generating Java sources.': 'Создайте первое JavaFX-приложение, чтобы начать строить сцены и генерировать Java-код.',
    'Open an existing project or start a new one.':
        'Откройте существующий проект или создайте новый.',

    // ------------------------------------------------------------- dialogs
    'New JavaFX project': 'Новый проект JavaFX',
    'Project name': 'Название проекта',
    'Java package': 'Java-пакет',
    'Main class': 'Главный класс',
    'Entry point of the generated application.': 'Точка входа сгенерированного приложения.',
    'Invalid Java package': 'Недопустимый Java-пакет',
    'Java file': 'Java-файл',
    'Invalid Java class name.': 'Недопустимое имя Java-класса: допустимы только идентификаторы, не являющиеся зарезервированными словами.',
    'Class name already in use.': 'Имя класса уже занято другим классом.',
    'Java file not found.': 'Java-файл не найден.',
    'Package cannot be empty.': 'Пакет не может быть пустым.',
    'Package must not start or end with a dot.':
        'Пакет не может начинаться или заканчиваться точкой.',
    'Package must not contain consecutive dots.':
        'Пакет не может содержать две точки подряд.',
    'Package must not contain spaces.': 'Пакет не может содержать пробелы.',
    'Each package segment must not be empty.':
        'Каждый сегмент пакета не может быть пустым.',
    'Each segment must start with a letter and contain only letters, digits and underscores.': 'Каждый сегмент должен начинаться с буквы и содержать только буквы, цифры и знаки подчёркивания.',
    'Segment cannot be a Java keyword.':
        'Сегмент не может быть зарезервированным словом Java.',
    'Package segment "{0}" is not a valid identifier.':
        '\u0421\u0435\u0433\u043c\u0435\u043d\u0442 \u043f\u0430\u043a\u0435\u0442\u0430 "{0}" \u043d\u0435 \u044f\u0432\u043b\u044f\u0435\u0442\u0441\u044f \u0434\u043e\u043f\u0443\u0441\u0442\u0438\u043c\u044b\u043c \u0438\u0434\u0435\u043d\u0442\u0438\u0444\u0438\u043a\u0430\u0442\u043e\u0440\u043e\u043c.',
    'Package segment "{0}" is a reserved Java keyword.':
        '\u0421\u0435\u0433\u043c\u0435\u043d\u0442 \u043f\u0430\u043a\u0435\u0442\u0430 "{0}" \u044f\u0432\u043b\u044f\u0435\u0442\u0441\u044f \u0437\u0430\u0440\u0435\u0437\u0435\u0440\u0432\u0438\u0440\u043e\u0432\u0430\u043d\u043d\u044b\u043c \u0441\u043b\u043e\u0432\u043e\u043c Java.',
    'Edit package name':
        '\u0418\u0437\u043c\u0435\u043d\u0438\u0442\u044c \u0438\u043c\u044f \u043f\u0430\u043a\u0435\u0442\u0430',
    'Set package':
        '\u0423\u043a\u0430\u0437\u0430\u0442\u044c \u043f\u0430\u043a\u0435\u0442',
    'Owner': 'Владелец',
    'You are the owner of this project.':
        'Вы являетесь владельцем этого проекта.',
    'Transfer ownership': 'Передать право владения',
    'New owner': 'Новый владелец',
    'Transfer': 'Передать',
    'Only the project owner can transfer ownership.': 'Только владелец проекта может передать право владения.',
    'Only the project owner can transfer the project.': 'Только владелец проекта может передать проект.',
    'The new owner must be a participant of the project.':
        'Новый владелец должен быть участником проекта.',
    'Ownership transferred to {0}.': 'Право владения передано {0}.',
    'Failed to transfer ownership.': 'Не удалось передать право владения.',
    'Publish version': 'Опубликовать версию',
    'Version published.': 'Версия опубликована.',
    'Publish project': 'Опубликовать проект',
    'Delete publication': 'Удалить публикацию',
    'Delete this publication from history?': 'Удалить эту публикацию из истории?',
    'Publication deleted.': 'Публикация удалена.',
    'Could not delete publication.': 'Не удалось удалить публикацию.',
    'Publication history': 'История публикаций',
    'No publications yet.': 'Публикаций пока нет.',
    'Publication': 'Публикация',
    'Not published': 'Не опубликован',
    'Publish again': 'Опубликовать снова',
    'Change icon': 'Изменить иконку',
    'Application icon': 'Иконка приложения',
    'Used for the exported/built app (window and exe icon).': 'Используется для экспортируемого/собранного приложения (иконка окна и exe).',
    'No custom icon selected. The default OS icon will be used.': 'Своя иконка не выбрана. Будет использоваться стандартная иконка ОС.',
    'Default icon': 'Иконка по умолчанию',
    'Choose icon': 'Выберите иконку',
    'Upload icon': 'Загрузить иконку',
    'Custom icon': 'Своя иконка',
    'Icon studio': 'Студия иконок',
    'Shape': 'Форма',
    'Circle': 'Круг',
    'Square': 'Квадрат',
    'Rounded': 'Скруглённый',
    'Background': 'Фон',
    'Symbol': 'Символ',
    'Symbol color': 'Цвет символа',
    'Symbol size': 'Размер символа',
    'Save icon': 'Сохранить иконку',
    'Create icon': 'Создать иконку',
    'Edit current icon': 'Редактировать текущую иконку',
    'Participant name tag': 'Именной тег участника',
    'Name tag': 'Именной тег',
    'e.g. Frontend developer': 'напр. Frontend-разработчик',
    'Add tag': 'Добавить тег',
    'Edit tag': 'Изменить тег',
    'Could not update the participant name.': 'Не удалось обновить имя участника.',
    'Participant name updated.': 'Имя участника обновлено.',
    'Edit main components': 'Редактировать основные компоненты',
    'Drawing': 'Рисование',
    'Brush color': 'Цвет кисти',
    'Brush size': 'Размер кисти',
    'Undo': 'Отменить',
    'Clear': 'Очистить',
    'Icon is too large (max 512 KB).': 'Иконка слишком большая (макс. 512 КБ).',
    'Published': 'Опубликован',
    'Project published.': 'Проект опубликован.',
    'Could not publish the project.': 'Не удалось опубликовать проект.',
    'Could not create the link.': 'Не удалось создать ссылку.',
    'Transfer project': 'Передать проект',
    'No other users available.': 'Нет доступных пользователей.',
    'Ownership transferred.': 'Права владельца переданы.',
    'The project belongs to {0}.': 'Проект принадлежит {0}.',
    'No participants available to transfer ownership to.':
        'Нет участников, которым можно передать право владения.',
    'Select the new owner:': 'Выберите нового владельца:',
    'Used for the generated Java sources.':
        'Используется для сгенерированных исходников Java.',
    'Description (optional)': 'Описание (необязательно)',
    'Cancel': 'Отмена',
    'Create': 'Создать',
    'Rename scene': 'Переименовать сцену',
    'Delete scene': 'Удалить сцену',
    'Close': 'Закрыть',
    'Show image': 'Показать изображение',
    'Expand': 'Развернуть',
    'OK': 'ОК',

    // ------------------------------------------------------------ code editor
    'Back to canvas': 'К холсту',
    'Reload': 'Перезагрузить',
    'Copy': 'Копировать',
    'Fix with AI': 'Исправить с помощью ИИ',
    'Edit model': 'Редактировать модель',
    'Delete model': 'Удалить модель',
    'Server URL (optional)': 'URL сервера (необязательно)',
    'Add model': 'Добавить модель',
    'Model name': '\u041d\u0430\u0437\u0432\u0430\u043d\u0438\u0435 \u043c\u043e\u0434\u0435\u043b\u0438',
    'Base URL (optional)': 'Base URL (\u043d\u0435\u043e\u0431\u044f\u0437\u0430\u0442\u0435\u043b\u044c\u043d\u043e)',
    'Manage models': '\u0423\u043f\u0440\u0430\u0432\u043b\u0435\u043d\u0438\u0435 \u043c\u043e\u0434\u0435\u043b\u044f\u043c\u0438',
    'Ollama models': '\u041c\u043e\u0434\u0435\u043b\u0438 Ollama',
    'Custom models': '\u041f\u043e\u043b\u044c\u0437\u043e\u0432\u0430\u0442\u0435\u043b\u044c\u0441\u043a\u0438\u0435 \u043c\u043e\u0434\u0435\u043b\u0438',
    'No custom models': '\u041d\u0435\u0442 \u043f\u043e\u043b\u044c\u0437\u043e\u0432\u0430\u0442\u0435\u043b\u044c\u0441\u043a\u0438\u0445 \u043c\u043e\u0434\u0435\u043b\u0435\u0439',
    'Done': '\u0413\u043e\u0442\u043e\u0432\u043e',
    'Ignored models': '\u0418\u0433\u043d\u043e\u0440\u0438\u0440\u0443\u0435\u043c\u044b\u0435 \u043c\u043e\u0434\u0435\u043b\u0438',
    'No ignored models': '\u041d\u0435\u0442 \u0438\u0433\u043d\u043e\u0440\u0438\u0440\u0443\u0435\u043c\u044b\u0445 \u043c\u043e\u0434\u0435\u043b\u0435\u0439',
    'Restore': '\u0412\u043e\u0441\u0441\u0442\u0430\u043d\u043e\u0432\u0438\u0442\u044c',
    'Add': 'Добавить',
    'AI chat': 'AI чат',
    'Project suggestions': 'Подсказки по проекту',
    'Refresh suggestions': 'Обновить подсказки',
    'Analyzing the project...': 'Анализирую проект...',
    'No suggestions yet.': 'Пока нет подсказок.',
    'Tap a suggestion to insert it into the input.':
        'Нажмите на подсказку, чтобы вставить её в поле ввода.',
    'Show AI chat right away': 'Показывать чат ИИ сразу',
    'Show the chat window instead of the button in the empty editor area.':
        'Показывать окно чата вместо кнопки в пустой области редактора.',
    'AI access settings': 'Доступ ИИ',
    'AI chat settings': 'Настройки чата ИИ',
    'Full project access': 'Полный доступ к проекту',
    'Full access': 'Полный доступ',
    'With confirmation': 'С подтверждением',
    'Edits with confirmation': 'Редактирование с подтверждением',
    'Choose how the assistant may change project documents.': 'Выберите, как ИИ может изменять документы проекта.',
    'Every change is applied only after you confirm it. Safer default.': 'Каждое изменение применяется только после подтверждения. Безопасный вариант по умолчанию.',
    'The assistant sees the project structure and applies changes without asking.': 'ИИ видит структуру проекта и применяет изменения без подтверждения.',
    'Apply changes?': 'Применить изменения?',
    'The assistant code will replace the content of the current document. Continue?': 'Код от ИИ заменит содержимое текущего документа. Продолжить?',
    'Send message with': 'Отправка сообщения',
    'Ctrl+Enter': 'Ctrl+Enter',
    'Enter inserts a new line. Ctrl+Enter sends the message.': 'Enter — новая строка. Ctrl+Enter — отправить сообщение.',
    'Enter': 'Enter',
    'Enter sends the message. Shift+Enter inserts a new line.': 'Enter — отправить сообщение. Shift+Enter — новая строка.',
    'Auto-translate replies': 'Автоперевод ответов',
    'Off': 'Выкл.',
    'To Russian': 'На русский',
    'To English': 'На английский',
    'Message AI... (Enter to send)': 'Сообщение ИИ... (Enter — отправить)',
    'Message AI... (Ctrl+Enter to send)': 'Сообщение ИИ... (Ctrl+Enter — отправить)',
    'Index project': 'Индексировать проект',
    'Indexing...': 'Индексация...',
    'Indexed': 'Проиндексирован',
    'Index project files for AI': 'Проиндексировать файлы проекта для ИИ',
    'Project is indexed. Click to re-index.': 'Проект проиндексирован. Нажмите для переиндексации.',
    'Project indexed for AI chat.': 'Проект проиндексирован для чата ИИ.',
    'System prompt': 'Системный промпт',
    'Reset to default': 'Сбросить по умолчанию',
    'System prompt for the assistant...': 'Системный промпт для ассистента...',
    'Edit message': 'Редактировать сообщение',
    'Message...': 'Сообщение...',
    'Reuse': 'Повторить',
    'Previous version': 'Предыдущая версия',
    'Next version': 'Следующая версия',
    'AI chats': 'AI чаты',
    'Generate test': 'Сгенерировать тест',
    'Run test': 'Запустить тест',
    'Running test...': 'Запуск теста...',
    'Test passed': 'Тест пройден',
    'Test failed': 'Тест не пройден',
    'Key reasons': 'Ключевые причины',
    'Fix error with AI': '\u0418\u0441\u043f\u0440\u0430\u0432\u0438\u0442\u044c \u043e\u0448\u0438\u0431\u043a\u0443 \u0441 \u043f\u043e\u043c\u043e\u0449\u044c\u044e \u0418\u0418',
    'Translate to Russian': 'Перевести на русский',
    'Translate to English': 'Перевести на английский',
    'Show original': 'Показать оригинал',
    'Translating...': 'Перевод...',
    'Translating to': 'Перевод на',
    'sec': 'с',
    'Translate': 'Перевести',
    'Open in full chat': 'Открыть в полном чате',
    'Open a file in the editor to apply the code.':
        'Откройте файл в редакторе, чтобы применить код.',
    'Applied to': 'Применено к',
    'Applied': 'Применено',
    'Quick commands': 'Быстрые команды',
    'Show help': 'Показать справку',
    'Create new chat': 'Создать новый чат',
    'Clear current chat': 'Очистить текущий чат',
    'The assistant code will be written to': 'Код ИИ будет записан в',
    'Continue?': 'Продолжить?',
    'Russian': 'Русский',
    'English': 'Английский',
    'German': 'Немецкий',
    'French': 'Французский',
    'Spanish': 'Испанский',
    'Italian': 'Итальянский',
    'Portuguese': 'Португальский',
    'Polish': 'Польский',
    'Ukrainian': 'Украинский',
    'Turkish': 'Турецкий',
    'Chinese': 'Китайский',
    'Japanese': 'Японский',
    'Korean': 'Корейский',
    'Arabic': 'Арабский',
    'Hindi': 'Хинди',
    'Copied to clipboard.': 'Скопировано в буфер обмена.',
    'Restore original script': 'Восстановить оригинальный скрипт',
    'Switch to Gradle': 'Перейти на Gradle',
    'Switch to pom.xml': 'Перейти на pom.xml',
    'Plugins': 'Плагины',
    'No plugins found.': 'Плагины не найдены.',
    'Add plugin': 'Добавить плагин',
    'Edit plugin': 'Редактировать плагин',
    'Plugin ID': 'ID плагина',
    'Plugin version': 'Версия плагина',
    'Add dependency': 'Добавить зависимость',
    'Edit dependency': 'Редактировать зависимость',
    'Group ID': 'Group ID',
    'Artifact ID': 'Artifact ID',
    'Version': 'Версия',
    'Scope': 'Scope',
    'Configuration': 'Конфигурация',
    'Dependency notation': 'Нотация зависимости',
    'Platform (BOM)': 'Платформа (BOM)',
    'Validating dependency...': 'Проверка зависимости...',
    'Dependency not found in Maven Central': 'Зависимость не найдена в Maven Central',
    'Dependency version not found in Maven Central': 'Версия зависимости не найдена в Maven Central',
    'Could not validate dependency': 'Не удалось проверить зависимость',
    'Group ID and Artifact ID are required': 'Необходимо указать Group ID и Artifact ID',
    'Invalid dependency coordinates': 'Некорректные координаты зависимости',
    'Validating plugin...': 'Проверка плагина...',
    'Plugin not found in Gradle Plugin Portal': 'Плагин не найден в Gradle Plugin Portal',
    'Plugin version not found in Gradle Plugin Portal': 'Версия плагина не найдена в Gradle Plugin Portal',
    'Could not validate plugin': 'Не удалось проверить плагин',
    'Plugin ID is required': 'Необходимо указать ID плагина',
    'Invalid plugin ID': 'Некорректный ID плагина',
    'New chat': 'Новый чат',
    'No chat selected': 'Чат не выбран',
    'Thinking...': 'Думаю...',
    'Message AI...': 'Сообщение ИИ...',
    'Attach image': 'Прикрепить изображение',
    'Attachments: images (PNG, JPG, WEBP, GIF)': 'Вложения: изображения (PNG, JPG, WEBP, GIF)',
    'Attachments: images not supported by this model': 'Вложения: изображения не поддерживаются этой моделью',
    'API key (optional)': 'Ключ API (необязательно)',
    'Leave empty if not required': 'Оставьте пустым, если не требуется',
    'Image is too large (max 6 MB).': 'Изображение слишком большое (макс. 6 МБ).',
    'Send': 'Отправить',
    'Tip: you can apply code blocks from replies to the editor.': 'Подсказка: блоки кода из ответов можно применить в редакторе.',
    'Apply': 'Применить',
    'Skip': 'Пропустить',
    'Skipped': 'Пропущено',
    'Continue': 'Продолжить',
    'Request cancelled': 'Запрос отменён',
    'Source copied to clipboard.': 'Исходник скопирован в буфер обмена.',
    'AI suggestion loaded. Review and Apply.':
        'Предложение ИИ загружено. Проверьте и нажмите «Применить».',
    'No issues found.': 'Ошибок нет.',
    'Checking...': 'Проверка...',
    'Compilation history': 'История компиляции',
    'No compilation results yet for this file.': 'Результатов проверки для этого файла пока нет.',
    'Check': 'Проверка',
    'latest': 'последняя',
    'Current issues': 'Текущие проблемы',
    'Check report': 'Отчёт о проверке',
    'Issues in this check': 'Проблемы в этой проверке',
    'Changes in this check': 'Изменения в этой проверке',
    'Introduced issues': 'Появившиеся проблемы',
    'Resolved issues': 'Устранённые проблемы',
    'No changes compared to previous check.': 'Нет изменений по сравнению с предыдущей проверкой.',
    'Diagnostics unchanged, but file content changed since the previous check.':
        'Диагностики не изменились, но содержимое файла изменилось с момента предыдущей проверки.',
    'File changes': 'Изменения в файле',
    'No file content changes compared to the previous check.':
        'Содержимое файла не изменилось по сравнению с предыдущей проверкой.',
    'File content snapshot is unavailable for this check.':
        'Снимок содержимого файла для этой проверки недоступен.',
    'File content snapshot is unavailable for the previous check.':
        'Снимок содержимого файла для предыдущей проверки недоступен.',
    'No previous check to compare.': 'Нет предыдущей проверки для сравнения.',
    'Compared to previous check': 'По сравнению с предыдущей проверкой',
    'Search checks': 'Поиск по проверкам',
    'All': 'Все',
    'Successful': 'Успешные',
    'With errors': 'С ошибками',
    'With warnings': 'С предупреждениями',
    'No checks match search or filters.': 'Нет проверок, соответствующих поиску или фильтрам.',
    'Select a file in the project tree to start editing.':
        'Выберите файл в дереве проекта, чтобы начать редактирование.',
    'No open files. Select a file in the project tree.':
        'Нет открытых файлов. Выберите файл в дереве проекта.',
    // Java/FXML checker messages (keys keep {0}… slots for the arguments).
    "';' expected": "Ожидается ';'.",
    "')' expected": "Ожидается ')'.",
    "'}' expected": "Ожидается '}'.",
    'Unclosed "{0}".': 'Незакрытый символ "{0}".',
    'Unexpected "{0}".': 'Лишний символ "{0}".',
    'Identifier expected.': 'Ожидается идентификатор.',
    'Statement expected.': 'Ожидается оператор.',
    'Class, interface, enum, or record expected.':
        'Ожидается class, interface, enum или record.',
    'Unclosed comment.': 'Незакрытый комментарий.',
    'Unclosed string literal.': 'Незакрытая строковая константа.',
    'Unclosed character literal.': 'Незакрытая символьная константа.',
    'Unclosed text block literal.': 'Незакрытый текстовый блок.',
    'Invalid number literal.': 'Некорректная числовая константа.',
    "Illegal character '{0}'.": "Недопустимый символ '{0}'.",
    "'while' expected.": "Ожидается 'while'.",
    "'try' without 'catch', 'finally' or resource declarations.":
        "'try' без 'catch', 'finally' или описания ресурсов.",
    'No "class" declaration found.': 'Объявление класса не найдено.',
    'Java source is empty.': 'Исходный код Java пуст.',
    'FXML source is empty.': 'Исходный код FXML пуст.',
    "Unused import '{0}'.": "Неиспользуемый импорт '{0}'.",
    "Package name '{0}' does not correspond to the file location '{1}'.":
        "Имя пакета '{0}' не соответствует расположению файла '{1}'.",
    'Package declaration is missing.': 'Отсутствует объявление пакета.',
    "Class '{0}' is public, should be declared in a file named {0}.java.":
        "Публичный класс '{0}' должен быть объявлен в файле {0}.java.",
    'Cannot apply invalid source.': 'Нельзя применить некорректный исходник.',
    'Java source applied.': 'Java-код применён.',
    'FXML applied.': 'FXML применён.',
    'Invalid FXML — not applied.': 'Некорректный FXML — не применён.',
    'Canvas': 'Холст',
    'Code': 'Код',

    // ---------------------------------------------------------------- ai fix
    'Model:': 'Модель:',
    'Extra instruction (optional)': 'Доп. инструкция (необязательно)',
    'Asking the local model…': 'Запрос к локальной модели…',
    'The corrected source will appear here.':
        'Здесь появится исправленный исходник.',
    'Fix': 'Исправить',
    'Apply to editor': 'Применить в редакторе',
    'Loading models…': 'Загрузка моделей…',
    'No models found. Is Ollama running?':
        'Модели не найдены. Запущена ли Ollama?',
    'AI result copied to clipboard.': 'Результат ИИ скопирован в буфер обмена.',

    // ------------------------------------------------------------- downloads
    'Download': 'Скачать',
    'Soon': 'Скоро',
    'Ready-made builds are served from the downloads/ folder. Unavailable platforms are marked “Soon”.': 'Готовые сборки раздаются из папки downloads/. Недоступные платформы помечены как «Скоро».',
    'Desktop': 'Десктоп',
    'Mobile': 'Мобильные',
    'Portable client for Windows 10/11 (x64)':
        'Портативный клиент для Windows 10/11 (x64)',
    'Build for Apple Silicon and Intel': 'Сборка для Apple Silicon и Intel',
    'Build for Linux (x64, tar.gz)': 'Сборка для Linux (x64, tar.gz)',
    'APK for phones and tablets': 'APK для телефонов и планшетов',
    'Build for iPhone and iPad (signed)':
        'Сборка для iPhone и iPad (с подписью)',

    // -------------------------------------------------------- color picker
    'Choose color': 'Выбор цвета',
    'Hex value': 'HEX-значение',

    // ------------------------------------------------------------ inspector
    'Select an element on the canvas to edit its properties.':
        'Выберите элемент на холсте, чтобы редактировать его свойства.',
    'no fx:id': 'без fx:id',
    'Move up': 'Вверх',
    'Move down': 'Вниз',
    'Font': 'Шрифт',
    'size': 'размер',
    'family': 'семейство',
    'Padding': 'Отступы',
    'All attributes': 'Все атрибуты',
    'name': 'имя',
    'package': 'пакет',
    'main class': 'главный класс',
    'Project updated': 'Проект обновлён',
    'value': 'значение',
    'Add attribute': 'Добавить атрибут',
    'Remove': 'Удалить',
    'Node': 'Узел',
    'Transform': 'Трансформация',
    'Content': 'Содержимое',
    'Behaviour': 'Поведение',
    'Value': 'Значение',
    'Geometry': 'Геометрия',
    'Appearance': 'Внешний вид',
    'Anchors': 'Привязки',
    'Constraints': 'Ограничения',
    'Grid': 'Сетка',
    'Properties': 'Свойства',
    'Add custom language': 'Добавить свой язык',
    'Edit custom language': 'Редактировать язык',
    'Language name': 'Название языка',
    'Custom alphabet (optional). Use comma-separated source and target letters to transliterate UI text.': 'Свой алфавит (необязательно). Укажите исходные и целевые буквы через запятую для транслитерации интерфейса.',
    'Source alphabet (comma-separated)': 'Исходный алфавит (через запятую)',
    'Your alphabet (comma-separated)': 'Ваш алфавит (через запятую)',
    'Phrase translations (optional)': 'Переводы фраз (необязательно)',
    'Publish for other users': 'Опубликовать для других пользователей',
    'Public languages are visible to other users. Private languages are only for you.': 'Публичные языки видны другим пользователям. Приватные — только вам.',
    'Public language': 'Публичный язык',
    'Private language': 'Личный язык',
    'Custom language': 'Свой язык',
    'Build info': 'Сборка',
    'App development history': 'История развития приложения',
    'No build history available.': 'История развития недоступна.',
    'Current': 'Текущая',
    'What changed in this version': 'Что изменилось в этой версии',
    'changes': 'изменений',
    'Build and export': 'Сборка и экспорт',
    'UI improvements': 'Улучшения интерфейса',
    'AI features': 'ИИ-функции',
    'New features': 'Новые возможности',
    'Stability fixes': 'Исправления и стабильность',
    'Project updates': 'Обновления проекта',
    'Account, avatar and password.': 'Аккаунт, аватар и пароль.',
    'Open AI chat': 'Открыть чат с ИИ',
    'Change screen view': 'Изменить вид экрана',
    'Customize the icon, hint text and colors shown in the empty editor area.': 'Настройте иконку, текст подсказки и цвета, которые показываются в пустой области редактора.',
    'Default': 'По умолчанию',
    'Tab': 'Вкладка',
    'Document': 'Документ',
    'Design': 'Дизайн',
    'Idea': 'Идея',
    'Rocket': 'Ракета',
    'Star': 'Звезда',
    'Layers': 'Слои',
    'AI': 'ИИ',
    'Icon': 'Иконка',
    'Hint text': 'Текст подсказки',
    'Text and icon color': 'Цвет текста и иконки',
    'Background color': 'Цвет фона',
    'Reset appearance': 'Сбросить оформление',
    'Use default': 'По умолчанию',
    'Saved icons': 'Сохранённые иконки',
    'Manage sections': 'Управление секциями',
    'Hide conditions': 'Условия скрытия',
    'Rules that hide sections automatically.': 'Правила автоматического скрытия секций.',
    'A section is hidden when any of its enabled conditions matches.': 'Секция скрывается, если срабатывает любое из включённых для неё условий.',
    'No hide conditions. Sections stay visible.': 'Условий скрытия нет. Секции остаются видимыми.',
    'Add condition': 'Добавить условие',
    'Hide if': 'Скрывать, если',
    'No FXML is open': 'Не открыт FXML',
    'No document is open': 'Не открыт ни один документ',
    'AI chat is full screen': 'Чат ИИ открыт на весь экран',
    'Always': 'Всегда',
    'Never': 'Никогда',
    'Enable condition': 'Включить условие',
    'Remove condition': 'Удалить условие',
    'Hide side sections when no FXML is open': 'Скрывать боковые секции, когда не открыт FXML',
    'Components and Outline are hidden on wide screens while only code is open. On by default.': 'Компоненты и Outline скрываются на широких экранах, пока открыт только код. По умолчанию включено.',
    'Choose which sections are visible for this project. Drag to reorder.': 'Выберите, какие разделы показывать для этого проекта. Перетаскивайте для изменения порядка.',
    'Drag sections on screen': 'Перетаскивать секции на экране',
    'Enable to drag and reorder sections directly in the editor.': 'Включите, чтобы перетаскивать и менять порядок секций прямо в редакторе.',
    'Drag section': 'Перетащите секцию',
    'Move to the other panel': 'Переместить на другую панель',
    'Left panel': 'Левая панель',
    'Right panel': 'Правая панель',
    'Drop a section here': 'Перетащите секцию сюда',
    'Drag to reorder, drag a title or ⇆ onto the other panel.': 'Перетаскивайте за ручку для порядка, за заголовок или ⇆ — на другую панель.',
    'No sections selected.': 'Разделы не выбраны.',
  };
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) =>
      locale.languageCode == 'en' || locale.languageCode == 'ru' || locale.languageCode.startsWith('custom_');

  @override
  Future<AppLocalizations> load(Locale locale) async =>
      AppLocalizations(locale, customMapping: AppLocalizations._customMapping);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => true;
}

/// Convenient access from any widget: `context.tr('Sign in')`.
extension AppLocalizationsX on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this);

  String tr(String key) => AppLocalizations.of(this).tr(key);
}
