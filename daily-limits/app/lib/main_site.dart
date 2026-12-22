// coverage:ignore-file
/// Entry point of the public browser version: the real screens over an
/// invented day, plus links to the two builders in `web/builder/`.
library;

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
      controller: DemoController(read: _getItem, write: _setItem),
      siteActions: [
        for (final (icon, label, page) in const [
          (Icons.edit_calendar, 'Edit the demo day', 'day'),
          (Icons.block, 'Block list builder', 'block'),
          (Icons.power_settings_new, 'Shutdown timer builder', 'timer'),
        ])
          IconButton(
            tooltip: label,
            icon: Icon(icon, semanticLabel: label),
            onPressed: () => _assign('builder/#$page'),
          ),
      ],
    ),
  ),
);
