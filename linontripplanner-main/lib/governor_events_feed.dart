import 'catalog_publisher.dart';
import 'data.dart';

enum GovernorFeedPhase { upcoming, ongoing, expired }

GovernorFeedPhase governorFeedPhase(DateTime when, DateTime now) {
  return switch (governorBoardPhase(when, now)) {
    GovernorBoardPhase.upcoming => GovernorFeedPhase.upcoming,
    GovernorBoardPhase.ongoing => GovernorFeedPhase.ongoing,
    GovernorBoardPhase.expired => GovernorFeedPhase.expired,
  };
}

/// Upcoming first (soonest), then ongoing, then expired (most recently ended).
List<TourismNewsFeedItem> sortGovernorEventsFeed(
  List<TourismNewsFeedItem> items,
  DateTime now,
) {
  final copy = List<TourismNewsFeedItem>.from(items);
  copy.sort((a, b) {
    final phaseA = governorFeedPhase(a.sortDate, now);
    final phaseB = governorFeedPhase(b.sortDate, now);
    if (phaseA != phaseB) return phaseA.index.compareTo(phaseB.index);
    if (phaseA == GovernorFeedPhase.expired) {
      return b.sortDate.compareTo(a.sortDate);
    }
    return a.sortDate.compareTo(b.sortDate);
  });
  return copy;
}
