import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart' show debugPrint;

/// Remembers emails that already have a Firebase Auth account.
///
/// Auth itself returns one error for "no such email" and "wrong password",
/// and signed-out clients cannot read `users`. This collection stores only
/// `{registered: true}` under the lowercase email.
class LoginEmailRegistry {
  LoginEmailRegistry._();

  static const String collection = 'login_emails';

  static String idFor(String email) => email.trim().toLowerCase();

  /// `true` if this email has signed up, `false` if it has not, `null` if the
  /// check could not run.
  static Future<bool?> isRegistered(String email) async {
    final id = idFor(email);
    if (id.isEmpty || !id.contains('@')) return null;
    try {
      final doc = await FirebaseFirestore.instance
          .collection(collection)
          .doc(id)
          .get();
      return doc.exists;
    } catch (e) {
      debugPrint('[LoginEmailRegistry] lookup failed: $e');
      return null;
    }
  }

  /// Call after Auth create or a successful sign-in. Failures are ignored.
  static Future<void> markRegistered(String email) async {
    final id = idFor(email);
    if (id.isEmpty || !id.contains('@')) return;
    try {
      await FirebaseFirestore.instance.collection(collection).doc(id).set(
        const {'registered': true},
        SetOptions(merge: true),
      );
    } catch (e) {
      debugPrint('[LoginEmailRegistry] mark failed: $e');
    }
  }
}
