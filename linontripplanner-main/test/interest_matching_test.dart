import 'package:flutter_test/flutter_test.dart';
import 'package:trip_plan/algorithms/content_based_filtering.dart';
import 'package:trip_plan/algorithms/interest_matching.dart';
import 'package:trip_plan/data.dart';

TouristSpot _spot({
  required String name,
  required String category,
  String type = 'Nature',
  String location = 'Ozamiz City',
  String description = '',
  double rating = 4.0,
  int visitors = 0,
}) {
  return TouristSpot(
    name: name,
    priceRange: '100-500',
    imagePath: '',
    location: location,
    rating: rating,
    description: description,
    type: type,
    category: category,
    visitors: visitors,
    latitude: 8.15,
    longitude: 123.84,
  );
}

void main() {
  final beach = _spot(
    name: 'White Beach',
    category: 'Beach',
    type: 'Relaxation',
    visitors: 10,
  );
  final swimmingSpot = _spot(
    name: 'Lagoon Swim',
    category: 'Swimming',
    type: 'Relaxation',
  );
  final mountain = _spot(
    name: 'Mt Trail',
    category: 'Mountain',
    type: 'Nature',
  );
  final falls = _spot(
    name: 'Twin Falls',
    category: 'Falls',
    type: 'Nature',
  );
  final historical = _spot(
    name: 'Old Fort',
    category: 'Historical',
    type: 'Culture',
    rating: 5.0,
    visitors: 9999,
  );
  final cultural = _spot(
    name: 'Heritage Church',
    category: 'Cultural',
    type: 'Culture',
  );
  final adventure = _spot(
    name: 'Zip Line',
    category: 'Adventure',
    type: 'Adventure',
  );
  final emptyCategoryPopular = _spot(
    name: 'Mystery Spot With Beach In Name',
    category: '',
    type: 'Culture',
    description: 'famous beach vibes',
    rating: 5.0,
    visitors: 100000,
  );
  final untaggedNatureType = _spot(
    name: 'Green Park',
    category: '',
    type: 'Nature',
  );

  group('strict single interest', () {
    test('Beach only excludes Historical / Cultural / Adventure', () {
      final out = InterestMatching.filterAndRank(
        [
          beach,
          swimmingSpot,
          mountain,
          falls,
          historical,
          cultural,
          adventure,
          emptyCategoryPopular,
        ],
        {'Beach'},
      );
      // Swimming is an approved related interest for Beach.
      expect(out.map((s) => s.name).toSet(), {
        'White Beach',
        'Lagoon Swim',
      });
      expect(out.any((s) => s.category == 'Historical'), isFalse);
      expect(out.any((s) => s.category == 'Cultural'), isFalse);
      expect(out.any((s) => s.category == 'Adventure'), isFalse);
      expect(out.any((s) => s.name == emptyCategoryPopular.name), isFalse);
    });

    test('Nature only keeps Nature / Mountain / Falls, not Historical', () {
      final out = InterestMatching.filterAndRank(
        [beach, mountain, falls, historical, cultural, adventure],
        {'Nature'},
      );
      expect(out.map((s) => s.name).toSet(), {
        'Mt Trail',
        'Twin Falls',
        // Adventure category also maps dual? Adventure family != nature unless
        // category is mountain/falls. Zip Line category Adventure → adventure only.
      });
      expect(out.any((s) => s.name == 'Old Fort'), isFalse);
      expect(out.any((s) => s.name == 'White Beach'), isFalse);
      expect(out.any((s) => s.name == 'Zip Line'), isFalse);
    });

    test('Adventure only keeps Adventure / Mountain / Falls', () {
      final out = InterestMatching.filterAndRank(
        [beach, mountain, falls, historical, adventure],
        {'Adventure'},
      );
      expect(out.map((s) => s.name).toSet(), {
        'Mt Trail',
        'Twin Falls',
        'Zip Line',
      });
      expect(out.any((s) => s.name == 'Old Fort'), isFalse);
      expect(out.any((s) => s.name == 'White Beach'), isFalse);
    });

    test('Historical only keeps heritage family', () {
      final out = InterestMatching.filterAndRank(
        [beach, mountain, historical, cultural, adventure],
        {'Historical'},
      );
      expect(out.map((s) => s.name).toSet(), {
        'Old Fort',
        'Heritage Church',
      });
    });
  });

  group('multiple interests', () {
    test('Beach + Swimming includes beach family only', () {
      final out = InterestMatching.filterAndRank(
        [beach, swimmingSpot, historical, mountain],
        {'Beach', 'Swimming'},
      );
      expect(out.map((s) => s.name).toSet(), {
        'White Beach',
        'Lagoon Swim',
      });
    });

    test('Nature + Adventure includes both families', () {
      final out = InterestMatching.filterAndRank(
        [beach, mountain, falls, historical, adventure],
        {'Nature', 'Adventure'},
      );
      expect(out.map((s) => s.name).toSet(), {
        'Mt Trail',
        'Twin Falls',
        'Zip Line',
      });
      expect(out.any((s) => s.name == 'Old Fort'), isFalse);
    });

    test('Historical + Cultural keeps heritage only', () {
      final out = InterestMatching.filterAndRank(
        [beach, mountain, historical, cultural, adventure],
        {'Historical', 'Cultural'},
      );
      expect(out.map((s) => s.name).toSet(), {
        'Old Fort',
        'Heritage Church',
      });
    });

    test('prioritizes spots matching more selected interests', () {
      // Mountain matches Nature + Adventure; Zip Line matches Adventure only.
      final out = InterestMatching.filterAndRank(
        [adventure, mountain],
        {'Nature', 'Adventure'},
      );
      expect(out.first.name, 'Mt Trail');
      expect(
        InterestMatching.score(mountain, {'Nature', 'Adventure'}),
        greaterThan(InterestMatching.score(adventure, {'Nature', 'Adventure'})),
      );
    });
  });

  group('no false positives', () {
    test('popularity / rating / name text cannot admit unrelated spot', () {
      expect(
        InterestMatching.matches(emptyCategoryPopular, {'Beach'}),
        isFalse,
      );
      expect(
        InterestMatching.matches(historical, {'Beach', 'Swimming'}),
        isFalse,
      );
      final ranked = InterestMatching.filterAndRank(
        [emptyCategoryPopular, historical, beach],
        {'Beach'},
      );
      expect(ranked.map((s) => s.name), ['White Beach']);
    });

    test('empty category does not match every interest', () {
      // Name/description "beach" must not admit a Culture-typed spot.
      expect(InterestMatching.matches(emptyCategoryPopular, {'Beach'}), isFalse);
      // Empty category may still use approved type→family (Culture→heritage).
      expect(
        InterestMatching.matches(emptyCategoryPopular, {'Historical'}),
        isTrue,
      );
      expect(InterestMatching.matches(untaggedNatureType, {'Nature'}), isTrue);
      expect(InterestMatching.matches(untaggedNatureType, {'Beach'}), isFalse);
      expect(
        InterestMatching.matches(untaggedNatureType, {'Historical'}),
        isFalse,
      );
    });

    test('no matching destinations yields empty list + message', () {
      final out = InterestMatching.filterAndRank(
        [historical, cultural],
        {'Beach', 'Swimming'},
      );
      expect(out, isEmpty);
      expect(
        InterestMatching.noMatchMessage({'Beach', 'Swimming'}),
        contains('No destinations match'),
      );
    });

    test('Mountain Resort category does not become Beach via Resort token', () {
      final resortOnMountain = _spot(
        name: 'Ridge Resort',
        category: 'Mountain Resort',
        type: 'Nature',
      );
      expect(InterestMatching.matches(resortOnMountain, {'Nature'}), isTrue);
      expect(InterestMatching.matches(resortOnMountain, {'Beach'}), isFalse);
    });
  });

  group('CBF uses the same hard gate', () {
    test('Beach selection drops Historical even when highly similar soft tags', () {
      final out = ContentBasedFiltering.filter(
        spots: [beach, historical],
        selectedInterests: {'Beach'},
        interestWeights: {},
        minSimilarity: 0.0,
      );
      expect(out.map((s) => s.spot.name), ['White Beach']);
    });

    test('catalog Beach chip works with CBF (not only Beaches plural)', () {
      final out = ContentBasedFiltering.filter(
        spots: [beach, mountain],
        selectedInterests: {'Beach'},
        interestWeights: {},
        minSimilarity: 0.0,
      );
      expect(out.length, 1);
      expect(out.first.spot.name, 'White Beach');
    });
  });

  group('normalization', () {
    test('case and spacing are ignored', () {
      final weird = _spot(name: 'A', category: '  beach  ', type: 'Relaxation');
      expect(InterestMatching.matches(weird, {'Beach'}), isTrue);
      expect(InterestMatching.matches(weird, {'BEACH'}), isTrue);
    });
  });
}
