import 'package:atmos_trs_system/utils/analytics_graphs_pdf.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a graph print builds a PDF from the chart numbers and recommendation lines', () async {
    final bytes = await buildAnalyticsGraphsPdf(
      AnalyticsGraphsPrint(
        scope: 'Oroquieta City',
        period: 'This Month',
        fileName: analyticsGraphFileName('Oroquieta City'),
        recommendations: const [
          AnalyticsGraphNote('Weekend peak', 'Staff Saturday and Sunday.'),
        ],
        charts: [
          AnalyticsGraphChart(
            title: 'Tourist arrivals',
            labels: [for (var day = 1; day <= 14; day++) '$day'],
            series: [
              AnalyticsGraphSeries('Visitors', [for (var day = 1; day <= 14; day++) day.toDouble()]),
            ],
          ),
          AnalyticsGraphChart(
            title: 'Age range',
            labels: const ['18-24', '25-34'],
            series: const [
              AnalyticsGraphSeries('Male', [4, 2]),
              AnalyticsGraphSeries('Female', [3, 5]),
            ],
          ),
          const AnalyticsGraphChart(
            title: 'Gender',
            labels: ['Male', 'Female'],
            series: [
              AnalyticsGraphSeries('Visitors', [0, 0]),
            ],
          ),
        ],
      ),
    );

    expect(bytes.length, greaterThan(800));
    expect(analyticsGraphFileName('Oroquieta City'), 'ATMOS-graphs-oroquieta_city.pdf');
  });
}
