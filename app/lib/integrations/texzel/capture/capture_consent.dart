import 'dart:async';

import 'package:flutter/material.dart';

/// What the person at the phone answered to the reminder of a start command.
enum ConsentAnswer { yes, no, none }

/// The reminder of the meeting rules (`consent_text`). The phone shows it before it records anything, and records only when the person says yes.
abstract class ConsentPrompt {
  /// [none] means that nobody answered in time (the app was not open, for example).
  Future<ConsentAnswer> ask(String text);
}

/// The default reminder, for a command that carries none.
const defaultConsentText = 'Tell everyone that this meeting is recorded.';

/// The reminder as a dialog on top of the app. It waits [wait] for an answer, then closes itself: a start command is only good for a short time.
class DialogConsentPrompt implements ConsentPrompt {
  DialogConsentPrompt(this.navigatorKey, {this.wait = const Duration(seconds: 50)});

  final GlobalKey<NavigatorState> navigatorKey;
  final Duration wait;

  @override
  Future<ConsentAnswer> ask(String text) async {
    final nav = navigatorKey.currentState;
    final context = navigatorKey.currentContext;
    if (nav == null || context == null) return ConsentAnswer.none;
    final route = DialogRoute<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        key: const Key('capture-consent'),
        backgroundColor: const Color(0xFF1A1D23),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        title: const Text('Record this meeting?', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        content: Text(text.isEmpty ? defaultConsentText : text, style: const TextStyle(fontSize: 14, height: 20 / 14)),
        actions: [
          TextButton(key: const Key('capture-consent-no'), onPressed: () => Navigator.of(context).pop(false), child: const Text('Do not record')),
          TextButton(key: const Key('capture-consent-yes'), onPressed: () => Navigator.of(context).pop(true), child: const Text('Record')),
        ],
      ),
    );
    final answer = nav.push<bool>(route);
    final result = await answer.timeout(wait, onTimeout: () {
      if (route.isActive) nav.removeRoute(route);
      return null;
    });
    return result == null ? ConsentAnswer.none : (result ? ConsentAnswer.yes : ConsentAnswer.no);
  }
}
