// coverage:ignore-file
/// Entry point of the public browser version: the real screens over an
/// invented day, plus links to the two builders in `web/builder/`.
library;

// The web compiler rejects tear-offs of JS externals.
// ignore_for_file: unnecessary_lambdas

import 'dart:js_interop';

import 'package:daily_limits/screens/home_screen.dart';
import 'package:daily_limits/site/demo_day.dart';
import 'package:design_system/design_system.dart';
import 'package:material_ui/material_ui.dart';

@JS('localStorage.getItem')
external String? _getItem(String key);

@JS('localStorage.setItem')
external void _setItem(String key, String value);

@JS('location.assign')
external void _assign(String url);

void main() => runApp(
  MaterialApp(
    title: 'Daily limits',
    debugShowCheckedModeBanner: false,
    theme: buildDarkTheme(),
    home: HomeScreen(
      controller: DemoController(
        read: (key) => _getItem(key),
        write: (key, value) => _setItem(key, value),
      ),
      siteActions: [
        for (final (icon, label, page) in const [
          (Icons.edit_calendar, 'Edit the demo day', 'day'),
          (Icons.block, 'Block list builder', 'block'),
          (Icons.power_settings_new, 'Shutdown timer builder', 'timer'),
        ])
          IconButton(
            tooltip: label,
            icon: Icon(icon),
            // A phone browser gets the compact 40 px button otherwise.
            style: IconButton.styleFrom(
              minimumSize: const Size.square(48),
              visualDensity: VisualDensity.standard,
            ),
            onPressed: () => _assign('builder/#$page'),
          ),
      ],
    ),
  ),
);
