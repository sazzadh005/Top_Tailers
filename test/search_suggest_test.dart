import 'package:flutter_test/flutter_test.dart';
import 'package:top_tailers_/domain/search_suggest.dart';

import 'package:top_tailers_/models/catalog_query.dart';

import 'support.dart';

void main() {
  test('keywords drop filler words, single letters and duplicates', () {
    expect(searchKeywords('white cotton fabric for me'), ['white', 'cotton', 'fabric']);
    expect(searchKeywords("  Cotton, cotton! "), ['cotton']);
    expect(searchKeywords('a'), ['a']);
    expect(searchKeywords(''), isEmpty);
  });

  test('demo suggestions: partial, multi-keyword, no match', () async {
    final s = testServices();
    final all = (await s.catalog.searchProducts(const ProductQuery(pageSize: 100))).items;
    expect(suggestProducts(all, 'zzzqqq').isEmpty, isTrue);
    expect(suggestProducts(all, '').isEmpty, isTrue);
    final fabrics = suggestProducts(all, 'fabr');
    expect(fabrics.categories, contains('Fabrics'));
  });
}
