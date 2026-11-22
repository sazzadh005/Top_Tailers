import '../models/catalog_query.dart';
import '../models/product.dart';

const Set<String> _stopWords = {
  'a', 'an', 'the', 'for', 'and', 'or', 'of', 'in', 'on', 'with', 'to', 'me', 'my', 'i', 'is', 'are',
  'want', 'need', 'looking', 'show', 'find', 'get', 'some', 'any',
};

/// Splits typed text into at most six distinct keywords, dropping filler words and single
/// letters (unless nothing else is left). Same rules as the SQL function `suggest_search`.
List<String> searchKeywords(String text) {
  final raw = text.trim().toLowerCase();
  final all = raw.split(RegExp(r'[^a-z0-9]+')).where((t) => t.isNotEmpty);
  final kept = <String>[];
  for (final t in all) {
    if (t.length >= 2 && !_stopWords.contains(t) && !kept.contains(t)) kept.add(t);
    if (kept.length == 6) break;
  }
  if (kept.isNotEmpty) return kept;
  final fallback = <String>[];
  for (final t in all) {
    if (!fallback.contains(t)) fallback.add(t);
    if (fallback.length == 6) break;
  }
  return fallback;
}

/// Demo-mode equivalent of the `suggest_search` RPC: keyword AND-match (partial words count),
/// falling back to the tier of products matching the most keywords, ranked by where they match.
SearchSuggestions suggestProducts(Iterable<Product> products, String text, {int limit = 8}) {
  final tokens = searchKeywords(text);
  if (tokens.isEmpty) return const SearchSuggestions();
  final scored = <(Product, int, int)>[];
  for (final p in products) {
    final name = p.productName.toLowerCase();
    final code = p.code.toLowerCase();
    final cat = p.category.toLowerCase();
    final variants = [...p.colors.map((c) => c.name), ...p.sizes].join(' ').toLowerCase();
    final hay = '$name $code $cat ${p.description.toLowerCase()} $variants';
    var matched = 0;
    var score = 0;
    for (final t in tokens) {
      if (!hay.contains(t)) continue;
      matched++;
      score += name.contains(t) || code.contains(t) ? 4 : (cat.contains(t) || variants.contains(t) ? 2 : 1);
    }
    if (matched > 0) scored.add((p, matched, score));
  }
  var best = 0;
  for (final e in scored) {
    if (e.$2 > best) best = e.$2;
  }
  final top = scored.where((e) => e.$2 == best).toList()
    ..sort((a, b) {
      final byScore = b.$3.compareTo(a.$3);
      if (byScore != 0) return byScore;
      final byPop = b.$1.popularity.compareTo(a.$1.popularity);
      return byPop != 0 ? byPop : a.$1.productName.toLowerCase().compareTo(b.$1.productName.toLowerCase());
    });
  final categories = {
    for (final p in products)
      if (tokens.every((t) => p.category.toLowerCase().contains(t))) p.category,
  }.toList()
    ..sort();
  return SearchSuggestions(products: [for (final e in top.take(limit)) e.$1], categories: categories);
}
