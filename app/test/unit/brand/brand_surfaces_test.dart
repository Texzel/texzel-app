import 'package:flutter_test/flutter_test.dart';
import 'package:omi/brand/brand.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_connector.dart';
import 'package:omi/integrations/texzel/watch/watch_rules.dart';

import '../../support/brand_swap.dart';

/// Swap test for the text surfaces that are not a page: with the test brand active they name it and no other name.
void main() {
  final other = RegExp('texzel', caseSensitive: false);

  test('the connector name and the words of the watch rules read the brand', () {
    useTestBrand();
    expect(TexzelServerConnector.connectorName, 'Zorbix server');
    expect(WatchRules.unsupportedReason('notes.txt'), 'Not an audio format Zorbix reads (.txt)');
    expect(WatchRules.unsupportedReason('notes'), isNot(matches(other)));
    expect(TexzelServerConnector.connectorName, isNot(matches(other)));
  });

  test('with no test brand, the shipped brand is read', () {
    expect(TexzelServerConnector.connectorName, '${Brand.current.name} server');
  });
}
