# Trip Planning Module — Research Objectives

Source manuscript (outside repo): `C:\Users\ADMIN\Desktop\TRIPPLAN-Manuscript.docx`  
§1.3 Statement of Objectives. No TO DESIGN / TO EVALUATE wording existed there;
several statements overlapped under “develop / implement / integrate.”

This file consolidates those into **three measurable objectives** aligned with the
implemented Trip Planner features (Most Visited from QR, province-wide Suggested
spots, smart itinerary / timeline UI), without inventing a second module.

---

## Manuscript statements (as written)

**General Objective**  
To develop TRIPPLAN, a Tourism Destination Planning and Management System for
the Province of Misamis Occidental that will provide tourists with comprehensive
destination information, personalized trip planning capabilities, event tracking
features, and community engagement tools.

**Specific Objectives (original)**  
1. To develop a centralized tourism database with a Smart Trip Planner that
   creates personalized itineraries based on user preferences, budget, and
   duration of stay.  
2. To implement an Event Tracker that provides real-time updates on local events
   and promotes tourist destinations, including emerging attractions.  
3. To integrate a Reviews and Community module for sharing experiences, ratings,
   and recommendations among tourists.

**Overlap note:** The general objective and specific #1 both say “to develop”
and both cover destination info + personalized trip planning. Specific #2–#3
are adjacent product surfaces (events, reviews) already in the app, not separate
research aims for the Trip Planning algorithm slice.

---

## Final objectives (Design / Develop / Evaluate)

### 1. TO DESIGN

**Objective:** Design the Trip Planning mobile interface and architecture so
tourists can explore province destinations, see Most Visited and Suggested
spots, and follow a day-organized timeline itinerary within the existing ATMOS
Trip Plan design system.

**Maps from manuscript:** UI/architecture half of the general objective and
specific #1 (centralized destination presentation + planner UX)—not a second
“to develop the whole system” statement.

**Measurable outcomes:**
- Home sections: Featured, Most Visited, Suggested Tourist Spots (name, image,
  municipality, visit/rating context).
- Itinerary UI by day with timeline separation of travel, visit, and meal/break.
- Reuses existing Flutter modules (`home_*`, trip wizard, `qr_checkins` parsers);
  no duplicate trip-planning module.

### 2. TO DEVELOP

**Objective:** Develop the Trip Planning algorithms and data pipeline: a
centralized destination catalog with Smart Trip Planner itineraries driven by
preferences, budget, and duration; Most Visited rankings from verified QR
check-ins; and province-wide Suggested destinations with realistic travel/stay
time management.

**Maps from manuscript:** Specific #1 (database + Smart Trip Planner) plus the
implementation content of the general objective for trip planning—merged so
“develop” is stated once. Event Tracker and Reviews remain product modules under
the same app but are not restated as separate develop-objectives for this slice.

**Measurable outcomes:**
- Most Visited from live `qr_checkins` (unique tourist + spot + day); updates on
  new valid check-ins; skips duplicates/invalid rows; no hardcoded ranks.
- Suggested spots use visit stats, ratings, interests, budget, and preferences
  across Misamis Occidental (not limited to Oroquieta City); addable to itinerary.
- Itinerary generation sequences stops logically; applies travel/stay estimates,
  soft opening windows, meal breaks; fits selected duration; supports customize /
  remove / rearrange.

### 3. TO EVALUATE

**Objective:** Evaluate the completed Trip Planning features against the
implemented algorithms and user workflows using the project’s evaluation
approach (functional verification of rankings, recommendations, schedules, and
related modules).

**Maps from manuscript:** Gap filled—the original §1.3 had no evaluation aim.

**Measurable outcomes:**
- Most Visited changes with live QR data.
- Suggested lists include destinations outside Oroquieta City when the catalog
  has them.
- Day schedules show non-overlapping arrive / stay / depart / travel blocks
  within selected trip duration.
- Existing modules (auth, catalog, events, reviews/ratings, My Trips, Featured)
  remain usable after the enhancements.

---

## Consolidation table

| Original / overlapping idea | Final objective |
|---|---|
| General “To develop TRIPPLAN…” (destination info + trip planning) | TO DESIGN (UX/architecture) + TO DEVELOP (planner algorithms)—split once |
| Specific #1 “To develop… database + Smart Trip Planner…” | TO DEVELOP (single develop objective) |
| Specific #2 Event Tracker / Specific #3 Reviews & Community | Kept as existing app modules; not duplicated as extra develop objectives for this slice |
| Missing evaluation statement | TO EVALUATE |
| Most Visited / Suggested / time management (implementation work) | TO DEVELOP |
| Timeline UI / Home sections | TO DESIGN |
