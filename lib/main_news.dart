import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'core/design_system/editorial_font_licenses.dart';
import 'core/design_system/editorial_theme.dart';
import 'features/listening_edition/edition_repository.dart';
import 'features/listening_edition/edition_view_model.dart';
import 'features/listening_edition/news/news_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerEditorialFontLicenses();
  final repository = await EditionRepository.open();
  runApp(
    ProviderScope(
      overrides: [editionRepositoryProvider.overrideWithValue(repository)],
      child: const Newsroom(),
    ),
  );
}

class Newsroom extends ConsumerWidget {
  const Newsroom({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'ELP Newsroom',
    theme: EditorialTheme.light,
    darkTheme: EditorialTheme.dark,
    themeMode: ref.watch(editionProvider.select((s) => s.dark))
        ? ThemeMode.dark
        : ThemeMode.light,
    home: const NewsPage(),
  );
}
