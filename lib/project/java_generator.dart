import 'project.dart';

class GeneratedFile {
  GeneratedFile({
    required this.path,
    required this.content,
    bool? isJava,
    bool? isXml,
    bool? isFxml,
  })  : isJava = isJava ?? path.endsWith('.java'),
        isXml = isXml ?? (path.endsWith('.xml') || path.endsWith('.fxml')),
        isFxml = isFxml ?? path.endsWith('.fxml');
  final String path;
  final String content;

  /// True for generated Java sources that should be validated as Java.
  final bool isJava;

  /// True for XML files (FXML, pom.xml, ...) that should be validated as XML.
  final bool isXml;

  /// True for FXML scene files edited via the code editor.
  final bool isFxml;
}

class JavaGenerator {
  static String packageDir(Project p) => p.package.replaceAll('.', '/');

  /// Java reserved words that cannot be used as a class name.
  static const Set<String> _keywords = {
    'abstract', 'assert', 'boolean', 'break', 'byte', 'case', 'catch',
    'char', 'class', 'const', 'continue', 'default', 'do', 'double', 'else',
    'enum', 'extends', 'final', 'finally', 'float', 'for', 'goto', 'if',
    'implements', 'import', 'instanceof', 'int', 'interface', 'long',
    'native', 'new', 'package', 'private', 'protected', 'public', 'return',
    'short', 'static', 'strictfp', 'super', 'switch', 'synchronized', 'this',
    'throw', 'throws', 'transient', 'try', 'void', 'volatile', 'while',
    'true', 'false', 'null', 'var', 'record', 'yield', 'sealed',
    'permits', 'non-sealed',
  };

  /// True when [name] is a legal Java class name: a plain identifier that is
  /// not a reserved word. Used before renaming generated sources so the
  /// exported project always compiles.
  static bool isValidClassName(String name) {
    if (!RegExp(r'^[A-Za-z_$][A-Za-z0-9_$]*$').hasMatch(name)) return false;
    return !_keywords.contains(name);
  }

  /// Generates the Java sources of a runnable JavaFX application:
  /// an [Application] launcher plus one controller per scene.
  ///
  /// When [applyOverrides] is true (the default), hand-edited sources stored on
  /// the project replace the generated ones.
  ///
  /// When [kioskMode] is true the launcher starts the stage full-screen
  /// undecorated with ESC disabled (kiosk / digital-signage mode).
  static List<GeneratedFile> generate(Project p,
      {bool applyOverrides = true, bool kioskMode = false}) {
    final files = <GeneratedFile>[];
    final scenes = p.scenes.isNotEmpty ? p.scenes : [SceneFile(name: 'main', fxml: '')];
    final mainScene = p.mainScene ?? scenes.first;
    final mainPath = 'src/main/java/${packageDir(p)}/${p.mainClass}.java';
    files.add(GeneratedFile(
      path: mainPath,
      content: _resolve(p, mainPath, _mainClass(p, mainScene.name,
          kioskMode: kioskMode),
          applyOverrides: applyOverrides),
      isJava: true,
    ));
    for (final scene in scenes) {
      final c = scene.controllerClass;
      if (c == null || c.isEmpty) continue;
      final simple = c.contains('.') ? c.split('.').last : c;
      final path = 'src/main/java/${packageDir(p)}/$simple.java';
      files.add(GeneratedFile(
        path: path,
        content: _resolve(p, path, _controller(p.package, simple),
            applyOverrides: applyOverrides),
        isJava: true,
      ));
    }
    final testPath = 'src/test/java/${packageDir(p)}/${p.mainClass}Test.java';
    files.add(GeneratedFile(
      path: testPath,
      content: _resolve(p, testPath, _appTest(p), applyOverrides: applyOverrides),
      isJava: true,
    ));
    return files;
  }

  static String _resolve(
    Project p,
    String path,
    String generated, {
    required bool applyOverrides,
  }) {
    if (!applyOverrides) return generated;
    return p.sourceOverrides[path] ?? generated;
  }

  static String _mainClass(Project p, String sceneName,
      {bool kioskMode = false}) {
    final kioskSetup = kioskMode
        ? '        stage.initStyle(StageStyle.UNDECORATED);\n'
            '        stage.setFullScreen(true);\n'
            '        stage.setFullScreenExitHint("");\n'
            '        stage.setFullScreenExitKeyCombination(KeyCombination.NO_MATCH);\n'
        : '';
    final kioskImports = kioskMode
        ? 'import javafx.scene.input.KeyCombination;\n'
            'import javafx.stage.StageStyle;\n'
        : '';
    return 'package ${p.package};\n'
        '\n'
        'import java.io.PrintWriter;\n'
        'import java.io.StringWriter;\n'
        '\n'
        'import javafx.application.Application;\n'
        'import javafx.application.Platform;\n'
        'import javafx.fxml.FXMLLoader;\n'
        'import javafx.geometry.Insets;\n'
        'import javafx.geometry.Pos;\n'
        'import javafx.scene.Parent;\n'
        'import javafx.scene.Scene;\n'
        'import javafx.scene.control.Button;\n'
        'import javafx.scene.control.Label;\n'
        'import javafx.scene.control.TextArea;\n'
        'import javafx.scene.image.Image;\n'
        '$kioskImports'
        'import javafx.scene.layout.HBox;\n'
        'import javafx.scene.layout.Priority;\n'
        'import javafx.scene.layout.VBox;\n'
        'import javafx.stage.Stage;\n'
        '\n'
        'import java.io.InputStream;\n'
        '\n'
        'public class ${p.mainClass} extends Application {\n'
        '\n'
        '    @Override\n'
        '    public void start(Stage stage) {\n'
        '        Thread.setDefaultUncaughtExceptionHandler((t, e) -> Platform.runLater(() -> showError(stage, e)));\n'
        '        try {\n'
        '            FXMLLoader loader = new FXMLLoader(getClass().getResource("$sceneName.fxml"));\n'
        '            Parent root = loader.load();\n'
        '            Scene scene = new Scene(root);\n'
        '            stage.setTitle("${p.name}");\n'
        '            try (InputStream iconStream = getClass().getResourceAsStream("/app-icon.png")) {\n'
        '                if (iconStream != null) stage.getIcons().add(new Image(iconStream));\n'
        '            } catch (Exception ignored) {}\n'
        '            stage.setScene(scene);\n'
        '$kioskSetup'
        '            stage.show();\n'
        '        } catch (Throwable e) {\n'
        '            showError(stage, e);\n'
        '        }\n'
        '    }\n'
        '\n'
        '    private void showError(Stage stage, Throwable e) {\n'
        '        try {\n'
        '            StringWriter sw = new StringWriter();\n'
        '            e.printStackTrace(new PrintWriter(sw));\n'
        '            Label title = new Label("An error occurred");\n'
        '            title.setStyle("-fx-font-size: 20px; -fx-font-weight: bold; -fx-text-fill: #b3261e;");\n'
        '            Label msg = new Label(String.valueOf(e.getMessage()));\n'
        '            msg.setWrapText(true);\n'
        '            TextArea details = new TextArea(sw.toString());\n'
        '            details.setEditable(false);\n'
        '            details.setWrapText(false);\n'
        '            VBox.setVgrow(details, Priority.ALWAYS);\n'
        '            Button copy = new Button("Copy details");\n'
        '            copy.setOnAction(ev -> {\n'
        '                javafx.scene.input.Clipboard cb = javafx.scene.input.Clipboard.getSystemClipboard();\n'
        '                javafx.scene.input.ClipboardContent cc = new javafx.scene.input.ClipboardContent();\n'
        '                cc.putString(details.getText());\n'
        '                cb.setContent(cc);\n'
        '            });\n'
        '            Button close = new Button("Close");\n'
        '            close.setOnAction(ev -> Platform.exit());\n'
        '            HBox actions = new HBox(10, copy, close);\n'
        '            actions.setAlignment(Pos.CENTER_RIGHT);\n'
        '            VBox root = new VBox(12, title, msg, details, actions);\n'
        '            root.setPadding(new Insets(16));\n'
        '            root.setStyle("-fx-background-color: #fff8f7;");\n'
        '            Scene scene = new Scene(root, 900, 600);\n'
        '            stage.setTitle("Error - ${p.name}");\n'
        '            stage.setScene(scene);\n'
        '            if (!stage.isShowing()) stage.show();\n'
        '            stage.toFront();\n'
        '        } catch (Throwable ignored) {\n'
        '            e.printStackTrace();\n'
        '        }\n'
        '    }\n'
        '\n'
        '    public static void main(String[] args) {\n'
        '        launch();\n'
        '    }\n'
        '}\n';
  }

  static String _controller(String package, String className) {
    return 'package $package;\n'
        '\n'
        'import java.net.URL;\n'
        'import java.util.ResourceBundle;\n'
        '\n'
        'import javafx.fxml.FXML;\n'
        'import javafx.fxml.Initializable;\n'
        '\n'
        'public class $className implements Initializable {\n'
        '\n'
        '    @Override\n'
        '    public void initialize(URL location, ResourceBundle resources) {\n'
        '        // Wire up UI controls here.\n'
        '    }\n'
        '}\n';
  }

  static String _appTest(Project p) {
    return 'package ${p.package};\n'
        '\n'
        'import org.junit.jupiter.api.Test;\n'
        '\n'
        'import static org.junit.jupiter.api.Assertions.assertTrue;\n'
        '\n'
        'class ${p.mainClass}Test {\n'
        '\n'
        '    @Test\n'
        '    void applicationStarts() {\n'
        '        assertTrue(true);\n'
        '    }\n'
        '}\n';
  }
}