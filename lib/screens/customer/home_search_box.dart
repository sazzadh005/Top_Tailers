import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../app/app_services.dart';
import '../../core/format.dart';
import '../../core/theme.dart';
import '../../models/catalog_query.dart';
import '../../models/product.dart';
import '../../widgets/app_image.dart';

enum _Phase { idle, loading, results, empty, error }

/// Homepage search field with live suggestions. Used ONLY on the home screen; every other
/// search field in the app is unchanged.
///
/// Typing (debounced) asks the backend for ranked suggestions; replies for an older query are
/// ignored. Arrow keys move through the suggestions, Enter opens the highlighted one (or runs the
/// normal shop search when none is highlighted) and Escape closes the list.
class HomeSearchBox extends StatefulWidget {
  const HomeSearchBox({
    super.key,
    required this.onSubmit,
    required this.onOpenProduct,
    required this.onOpenCategory,
    this.debounce = const Duration(milliseconds: 300),
  });

  /// Runs the normal shop search for the typed text.
  final ValueChanged<String> onSubmit;
  final ValueChanged<Product> onOpenProduct;
  final ValueChanged<String> onOpenCategory;
  final Duration debounce;

  @override
  State<HomeSearchBox> createState() => _HomeSearchBoxState();
}

const _darkFieldBorder = OutlineInputBorder(
  borderRadius: BorderRadius.all(Radius.circular(16)),
  borderSide: BorderSide.none,
);

class _HomeSearchBoxState extends State<HomeSearchBox> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  Timer? _timer;
  int _requestId = 0; // bumped on every keystroke; a reply for an older id is dropped
  _Phase _phase = _Phase.idle;
  SearchSuggestions _suggestions = const SearchSuggestions();
  int _active = -1;

  // One flat list of rows: categories first, then products.
  List<Object> get _rows => [..._suggestions.categories, ..._suggestions.products];

  @override
  void dispose() {
    _timer?.cancel();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChanged(String text) {
    _timer?.cancel();
    final id = ++_requestId;
    if (text.trim().isEmpty) {
      setState(() {
        _phase = _Phase.idle;
        _suggestions = const SearchSuggestions();
        _active = -1;
      });
      return;
    }
    setState(() {
      _phase = _Phase.loading;
      _active = -1;
    });
    _timer = Timer(widget.debounce, () => _fetch(text.trim(), id));
  }

  Future<void> _fetch(String text, int id) async {
    final catalog = context.read<AppServices>().catalog;
    try {
      final result = await catalog.suggestSearch(text);
      if (!mounted || id != _requestId) return; // stale reply
      setState(() {
        _suggestions = result;
        _phase = result.isEmpty ? _Phase.empty : _Phase.results;
        _active = -1;
      });
    } catch (_) {
      if (!mounted || id != _requestId) return;
      setState(() => _phase = _Phase.error);
    }
  }

  void _retry() {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    final id = ++_requestId;
    setState(() => _phase = _Phase.loading);
    _fetch(text, id);
  }

  void _close() {
    _requestId++; // drop anything still in flight
    _timer?.cancel();
    setState(() {
      _phase = _Phase.idle;
      _active = -1;
    });
  }

  void _choose(Object row) {
    final text = _controller.text.trim();
    _close();
    _focus.unfocus();
    if (row is Product) {
      _controller.clear();
      widget.onOpenProduct(row);
    } else if (row is String) {
      _controller.clear();
      widget.onOpenCategory(row);
    } else if (text.isNotEmpty) {
      _controller.clear();
      widget.onSubmit(text);
    }
  }

  void _submit() {
    final rows = _rows;
    if (_active >= 0 && _active < rows.length && _phase == _Phase.results) {
      _choose(rows[_active]);
      return;
    }
    final text = _controller.text.trim();
    _close();
    _focus.unfocus();
    _controller.clear();
    widget.onSubmit(text);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final count = _phase == _Phase.results ? _rows.length : 0;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown && count > 0) {
      setState(() => _active = (_active + 1) % count);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp && count > 0) {
      setState(() => _active = _active <= 0 ? count - 1 : _active - 1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape && _phase != _Phase.idle) {
      _close();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Focus(
                onKeyEvent: _onKey,
                child: TextField(
                  controller: _controller,
                  focusNode: _focus,
                  textInputAction: TextInputAction.search,
                  onChanged: _onChanged,
                  onSubmitted: (_) => _submit(),
                  cursorColor: Colors.white,
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    hintText: 'Search fabrics, shirts, services...',
                    hintStyle: const TextStyle(color: Color(0xFFA9A9A9)),
                    prefixIcon: const Icon(Icons.search, color: Color(0xFFD0D0D0)),
                    fillColor: const Color(0xFF3F3F3F),
                    border: _darkFieldBorder,
                    enabledBorder: _darkFieldBorder,
                    focusedBorder: _darkFieldBorder,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            IconButton(
              tooltip: 'Search',
              onPressed: _submit,
              icon: const Icon(Icons.arrow_forward),
              style: IconButton.styleFrom(
                backgroundColor: AppColors.burgundy,
                foregroundColor: Colors.white,
                minimumSize: const Size(56, 56),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              ),
            ),
          ],
        ),
        if (_phase != _Phase.idle) ...[const SizedBox(height: 8), _panel(context)],
      ],
    );
  }

  Widget _panel(BuildContext context) {
    Widget body;
    switch (_phase) {
      case _Phase.loading:
        body = const Padding(
          padding: EdgeInsets.all(16),
          child: Row(children: [
            SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 12),
            Text('Searching...'),
          ]),
        );
      case _Phase.empty:
        body = Padding(
          padding: const EdgeInsets.all(16),
          child: Text('No matches for "${_controller.text.trim()}". Try fewer or different words.'),
        );
      case _Phase.error:
        body = Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            const Icon(Icons.error_outline, color: AppColors.danger),
            const SizedBox(width: 10),
            const Expanded(child: Text('Could not load suggestions.')),
            TextButton(onPressed: _retry, child: const Text('Retry')),
          ]),
        );
      case _Phase.results:
        final rows = _rows;
        body = ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 360),
          child: ListView.builder(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 6),
            itemCount: rows.length + 1,
            itemBuilder: (context, i) {
              if (i == rows.length) {
                return ListTile(
                  dense: true,
                  leading: const Icon(Icons.search),
                  title: Text('Search the shop for "${_controller.text.trim()}"'),
                  onTap: () => _choose(_controller.text.trim()),
                );
              }
              final row = rows[i];
              final selected = i == _active;
              if (row is String) {
                return _tile(
                  selected: selected,
                  leading: const CircleAvatar(
                    radius: 20,
                    backgroundColor: AppColors.burgundy,
                    child: Icon(Icons.category_outlined, size: 18, color: Colors.white),
                  ),
                  title: row,
                  subtitle: 'Category',
                  onTap: () => _choose(row),
                );
              }
              final p = row as Product;
              return _tile(
                selected: selected,
                leading: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: SizedBox(
                    width: 40,
                    height: 40,
                    child: p.imagePaths.isEmpty
                        ? const ColoredBox(color: Color(0xFFEDE8E2), child: Icon(Icons.checkroom_outlined))
                        : AppImage(
                            source: p.imagePaths.first,
                            fallback: const ColoredBox(color: Color(0xFFEDE8E2)),
                          ),
                  ),
                ),
                title: p.productName,
                subtitle: '${p.code} · ${p.category}${p.availability ? '' : ' · Out of stock'}',
                trailing: formatMoney(p.effectivePriceMinor),
                onTap: () => _choose(p),
              );
            },
          ),
        );
      case _Phase.idle:
        body = const SizedBox.shrink();
    }
    return Material(
      color: Theme.of(context).colorScheme.surface,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: Semantics(liveRegion: true, child: body),
    );
  }

  Widget _tile({
    required bool selected,
    required Widget leading,
    required String title,
    required String subtitle,
    String? trailing,
    required VoidCallback onTap,
  }) {
    return Material(
      color: selected ? AppColors.burgundy.withValues(alpha: 0.10) : Colors.transparent,
      child: ListTile(
        dense: true,
        leading: leading,
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: trailing == null ? null : Text(trailing, style: const TextStyle(fontWeight: FontWeight.w700)),
        onTap: onTap,
      ),
    );
  }
}
