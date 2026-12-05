import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

const String kSpotCategoriesCollection = 'spot_categories';

String spotCategoryDocId(String label) {
  final slug = label
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
      .replaceAll(RegExp(r'_+'), '_')
      .replaceAll(RegExp(r'^_|_$'), '');
  return slug;
}

Future<List<String>> loadSpotCategoryNames() async {
  try {
    final snapshot = await FirebaseFirestore.instance
        .collection(kSpotCategoriesCollection)
        .limit(200)
        .get();
    final names = <String>[];
    for (final doc in snapshot.docs) {
      final name = '${doc.data()['name'] ?? ''}'.trim();
      if (name.isEmpty) continue;
      if (names.any((item) => item.toLowerCase() == name.toLowerCase())) {
        continue;
      }
      names.add(name);
    }
    return names;
  } catch (e) {
    debugPrint('loadSpotCategoryNames: $e');
    return const [];
  }
}

/// Saves a shared category when rules allow. Returns false if the write
/// did not land; the caller can still use the name on the current spot.
Future<bool> saveSpotCategoryName(String label) async {
  final name = label.trim().replaceAll(RegExp(r'\s+'), ' ');
  final id = spotCategoryDocId(name);
  final user = FirebaseAuth.instance.currentUser;
  if (name.length < 2 || name.length > 40 || id.length < 2 || user == null) {
    return false;
  }
  try {
    final ref = FirebaseFirestore.instance
        .collection(kSpotCategoriesCollection)
        .doc(id);
    final existing = await ref.get();
    if (existing.exists) return true;
    await ref.set({
      'name': name,
      'nameKey': id,
      'createdByUid': user.uid,
      'createdAt': FieldValue.serverTimestamp(),
    });
    return true;
  } catch (e) {
    debugPrint('saveSpotCategoryName: $e');
    return false;
  }
}

Future<void> deleteSpotCategoryName(String label) async {
  final id = spotCategoryDocId(label);
  if (id.length < 2) return;
  try {
    await FirebaseFirestore.instance
        .collection(kSpotCategoriesCollection)
        .doc(id)
        .delete();
  } catch (e) {
    debugPrint('deleteSpotCategoryName: $e');
  }
}
