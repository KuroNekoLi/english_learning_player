/// Named navigation indices shared across the 4-tab shell and its sub-pages.
abstract final class ShellTab {
  // Primary 4 tabs
  static const today = 0;
  static const review = 1;
  static const programs = 2;
  static const me = 3;

  // Secondary sub-pages rendered inside the shell with a back bar
  static const library = 4;
  static const cloudCatalog = 5;
  static const account = 6;
  static const importSrt = 7;
  static const concordance = 8;

  static int parentFor(int index) =>
      index == concordance ? programs : me;

  static String parentLabel(int index) =>
      index == concordance ? '節目庫' : '我的';
}
