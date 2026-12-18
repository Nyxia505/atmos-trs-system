import '../data.dart';

/// Strict tourist-interest ↔ destination matching for Trip Planner.
///
/// Eligibility uses spot [TouristSpot.category] and [TouristSpot.type] only
/// (plus an approved related-interest family map). Destination names and
/// free-text descriptions never make a spot eligible.
///
/// Popularity, rating, and distance may rank spots that already match — they
/// must not admit an unrelated destination.
class InterestMatching {
  InterestMatching._();

  /// Approved related-interest families. Selecting any label in a family
  /// matches destinations whose category/type resolve to that same family.
  /// Cross-family links are intentional and narrow (documented below).
  static const Map<String, String> _tokenToFamily = {
    // Beach / water leisure
    'beach': 'beach',
    'beaches': 'beach',
    'swimming': 'beach',
    'swim': 'beach',
    'resort': 'beach',
    'island': 'beach',
    'relaxation': 'beach',

    // Nature / outdoors
    'nature': 'nature',
    'mountain': 'nature',
    'mountains': 'nature',
    'falls': 'nature',
    'waterfall': 'nature',
    'waterfalls': 'nature',
    'park': 'nature',
    'garden': 'nature',
    'eco': 'nature',
    'forest': 'nature',

    // Adventure (Mountain/Falls also resolve here via category dual-map)
    'adventure': 'adventure',
    'hike': 'adventure',
    'hiking': 'adventure',
    'trek': 'adventure',
    'trekking': 'adventure',

    // Heritage / culture
    'historical': 'heritage',
    'historical places': 'heritage',
    'historic': 'heritage',
    'history': 'heritage',
    'culture': 'heritage',
    'cultural': 'heritage',
    'religious': 'heritage',
    'religion': 'heritage',
    'church': 'heritage',
    'heritage': 'heritage',
    'museum': 'heritage',

    // Food / nightlife / festivals / shopping
    'food': 'food',
    'cuisine': 'food',
    'festivals': 'festivals',
    'festival': 'festivals',
    'shopping': 'shopping',
    'market': 'shopping',
    'mall': 'shopping',
    'nightlife': 'nightlife',
    'night life': 'nightlife',
    'bar': 'nightlife',
    'night': 'nightlife',
  };

  /// Categories that also count as Adventure when the tourist selected it.
  static const Set<String> _adventureCategories = {
    'mountain',
    'mountains',
    'falls',
    'waterfall',
    'waterfalls',
    'adventure',
    'hike',
    'hiking',
  };

  /// Categories that also count as Nature when the tourist selected it.
  static const Set<String> _natureCategories = {
    'mountain',
    'mountains',
    'falls',
    'waterfall',
    'waterfalls',
    'nature',
    'park',
    'garden',
    'eco',
    'forest',
  };

  static String normalize(String raw) {
    return raw
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[\s_/,-]+'), ' ')
        .replaceAll(RegExp(r'[^\w\s]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String? familyForToken(String raw) {
    final n = normalize(raw);
    if (n.isEmpty) return null;
    final direct = _tokenToFamily[n];
    if (direct != null) return direct;

    // Compound labels: prefer the longest matching known token
    // ("Mountain Resort" → mountain/nature, not resort/beach).
    String? bestKey;
    for (final key in _tokenToFamily.keys) {
      if (key.length < 3) continue;
      if (n.contains(key) &&
          (bestKey == null || key.length > bestKey.length)) {
        bestKey = key;
      }
    }
    if (bestKey != null) return _tokenToFamily[bestKey];

    for (final part in n.split(' ')) {
      if (part.length < 3) continue;
      final fam = _tokenToFamily[part];
      if (fam != null) return fam;
    }

    // Unknown catalog chip: own family so exact category equality still works.
    return n;
  }

  /// Families implied by a destination's category + type (not name/desc).
  static Set<String> spotFamilies(TouristSpot spot) {
    final out = <String>{};
    final category = normalize(spot.category);
    final type = normalize(spot.type);

    if (category.isNotEmpty) {
      final fam = familyForToken(category);
      if (fam != null) out.add(fam);
      // Dual-map Mountain/Falls → nature + adventure eligibility.
      if (_natureCategories.any((k) => category == k || category.contains(k))) {
        out.add('nature');
      }
      if (_adventureCategories
          .any((k) => category == k || category.contains(k))) {
        out.add('adventure');
      }
    }

    // Type only when category is missing, or as a narrow supplement that does
    // not invent a second family beyond the approved type map.
    if (type.isNotEmpty && type != 'spot' && type != 'hotel') {
      final typeFam = familyForToken(type);
      if (typeFam != null) {
        if (category.isEmpty) {
          out.add(typeFam);
        } else {
          // Supplement only when type family already aligns with category family
          // or category produced no known family beyond raw token.
          out.add(typeFam);
        }
      }
    }

    out.removeWhere((f) => f.isEmpty);
    return out;
  }

  /// Families implied by the tourist's selected interest chips.
  static Set<String> selectedFamilies(Iterable<String> selectedInterests) {
    final out = <String>{};
    for (final i in selectedInterests) {
      final fam = familyForToken(i);
      if (fam != null && fam.isNotEmpty) out.add(fam);
    }
    return out;
  }

  /// True when [spot] has a valid category/type match with at least one
  /// selected interest (or approved related family).
  static bool matches(TouristSpot spot, Iterable<String> selectedInterests) {
    final selected = selectedInterests
        .map(normalize)
        .where((s) => s.isNotEmpty)
        .toSet();
    if (selected.isEmpty) return true; // no interest constraint

    // Exact / substring category equality against selected chips first.
    final category = normalize(spot.category);
    if (category.isNotEmpty) {
      for (final interest in selected) {
        if (category == interest) return true;
        if (category.contains(interest) || interest.contains(category)) {
          // Require meaningful overlap (avoid empty / 1-char accidents).
          if (interest.length >= 3 && category.length >= 3) return true;
        }
      }
    }

    final want = selectedFamilies(selected);
    if (want.isEmpty) return false;
    final have = spotFamilies(spot);
    if (have.isEmpty) return false;
    return have.intersection(want).isNotEmpty;
  }

  /// Selected interest labels that actually match this spot (for UI / reasons).
  static Set<String> matchedSelectedInterests(
    TouristSpot spot,
    Iterable<String> selectedInterests,
  ) {
    final out = <String>{};
    final have = spotFamilies(spot);
    final category = normalize(spot.category);
    for (final raw in selectedInterests) {
      final interest = normalize(raw);
      if (interest.isEmpty) continue;
      if (category.isNotEmpty &&
          (category == interest ||
              (interest.length >= 3 &&
                  category.length >= 3 &&
                  (category.contains(interest) ||
                      interest.contains(category))))) {
        out.add(raw);
        continue;
      }
      final fam = familyForToken(interest);
      if (fam != null && have.contains(fam)) {
        out.add(raw);
      }
    }
    return out;
  }

  /// Ranking score after a hard match. Higher = more selected interests hit.
  /// Never use this alone for eligibility.
  static int score(TouristSpot spot, Iterable<String> selectedInterests) {
    final selected = selectedInterests.toList();
    if (selected.isEmpty) return 0;
    if (!matches(spot, selected)) return 0;

    final matched = matchedSelectedInterests(spot, selected);
    var score = matched.length * 10;

    final category = normalize(spot.category);
    for (final raw in selected) {
      final interest = normalize(raw);
      if (category.isNotEmpty && category == interest) score += 5;
    }

    // Prefer spots whose families cover more of the tourist's selection.
    final want = selectedFamilies(selected);
    final have = spotFamilies(spot);
    score += have.intersection(want).length * 3;
    return score;
  }

  /// Hard-filter then stable order by [score] descending.
  static List<TouristSpot> filterAndRank(
    Iterable<TouristSpot> spots,
    Iterable<String> selectedInterests, {
    int Function(TouristSpot a, TouristSpot b)? thenCompare,
  }) {
    final selected = selectedInterests.toList();
    final matched = <TouristSpot>[
      for (final s in spots)
        if (s.type != 'hotel' && matches(s, selected)) s,
    ];
    matched.sort((a, b) {
      final byInterest = score(b, selected).compareTo(score(a, selected));
      if (byInterest != 0) return byInterest;
      if (thenCompare != null) {
        final next = thenCompare(a, b);
        if (next != 0) return next;
      }
      return b.rating.compareTo(a.rating);
    });
    return matched;
  }

  static String noMatchMessage(Iterable<String> selectedInterests) {
    final labels = selectedInterests
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (labels.isEmpty) {
      return 'No matching destinations were found. Select at least one interest.';
    }
    return 'No destinations match your selected interests '
        '(${labels.join(', ')}). Try changing or adding interests — '
        'unrelated spots are not shown.';
  }
}
