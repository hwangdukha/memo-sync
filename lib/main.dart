import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'src/background.dart';
import 'src/services.dart';
import 'ui/home_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final services = await Services.create();
  if (Platform.isAndroid) unawaited(registerBackgroundSync());
  runApp(MemoApp(services: services));
}

class MemoApp extends StatelessWidget {
  const MemoApp({super.key, required this.services});

  final Services services;

  static const _seed = Color(0xFF1F6FEB);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '메모 동기화',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: _seed)),
      darkTheme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: _seed, brightness: Brightness.dark)),
      home: HomePage(services: services),
    );
  }
}
