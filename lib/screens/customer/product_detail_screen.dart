import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:provider/provider.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../models/product.dart';
import '../../providers/cart_provider.dart';
import '../../providers/catalog_provider.dart';
import '../../providers/feedback_provider.dart';
import '../../widgets/common.dart';
import '../../widgets/product_widgets.dart';
import '../../widgets/ui.dart';

class ProductDetailScreen extends StatefulWidget {
  const ProductDetailScreen({super.key, required this.productId});

  final String productId;

  @override
  State<ProductDetailScreen> createState() => _ProductDetailScreenState();
}

class _ProductDetailScreenState extends State<ProductDetailScreen> {
  final _pageController = PageController();
  int _page = 0;
  int _quantity = 1;
  String? _colorName;
  String? _size;
  String? _variantError;
  bool _requested = false;
  bool _descExpanded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final catalog = context.read<CatalogProvider>();
      final feedback = context.read<FeedbackProvider>();
      final product = await catalog.ensureProduct(widget.productId);
      if (!mounted) return;
      setState(() => _requested = true);
      if (product != null) {
        catalog.markViewed(product);
        feedback.loadForProduct(product.id);
      }
    });
  }

  void _goTo(int page) => _pageController.animateToPage(
        page,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );

  void _openViewer(Product product, int index, int count) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => _ImageViewer(
          product: product,
          colorName: _colorName,
          count: count,
          initialIndex: index,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  bool _validateVariants(Product p) {
    if (p.colors.isNotEmpty && _colorName == null) {
      setState(() => _variantError = 'Please choose a colour.');
      return false;
    }
    if (p.sizes.isNotEmpty && _size == null) {
      setState(() => _variantError = 'Please choose a size.');
      return false;
    }
    return true;
  }

  void _addToCart(Product p) {
    if (!_validateVariants(p)) return;
    final ok = context.read<CartProvider>().add(
          p,
          quantity: _quantity,
          colorName: _colorName,
          size: _size,
        );
    if (ok) {
      setState(() => _variantError = null);
      showAppSnack(context, '$_quantity x ${p.productName} added to cart');
    } else {
      showAppSnack(context, 'This item cannot be added right now.', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final product = context.watch<CatalogProvider>().byId(widget.productId);
    if (product == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Product')),
        body: _requested
            ? const EmptyState(
                icon: Icons.search_off,
                title: 'Product not found',
                message: 'This product is no longer available.',
              )
            : const Center(child: CircularProgressIndicator()),
      );
    }

    final textTheme = Theme.of(context).textTheme;
    final available = product.availability;
    final feedback = context.watch<FeedbackProvider>();
    final reviews = feedback.forProduct(product.id);
    final average = feedback.averageFor(product.id);
    final galleryCount = product.imagePaths.length + 3;
    final qtyLabel = product.isFabric ? 'Length (yards)' : 'Quantity';
    final lineTotal = product.effectivePriceMinor * _quantity;
    final wide = Breakpoints.isWide(context);
    final longDescription = product.description.length > 140;

    Widget sectionTitle(String text) => Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 8),
          child: Text(text,
              style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
        );

    final gallery = ConstrainedBox(
      constraints: BoxConstraints(maxHeight: wide ? 380 : 240),
      child: AspectRatio(
        aspectRatio: wide ? 1.2 : 1.6,
        child: Stack(
          children: [
            // Slide with a finger, a mouse drag or a trackpad; tap to open the full-screen viewer.
            ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(
                dragDevices: {
                  PointerDeviceKind.touch,
                  PointerDeviceKind.mouse,
                  PointerDeviceKind.trackpad,
                  PointerDeviceKind.stylus,
                },
              ),
              child: PageView.builder(
                controller: _pageController,
                itemCount: galleryCount,
                onPageChanged: (i) => setState(() => _page = i),
                itemBuilder: (context, index) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _openViewer(product, index, galleryCount),
                  child: ProductVisual(
                    product: product,
                    index: index,
                    colorName: _colorName,
                    borderRadius: 20,
                    iconSize: 56,
                  ),
                ),
              ),
            ),
            Positioned(left: 10, top: 10, child: DiscountBadge(product: product)),
            const Positioned(
              right: 10,
              top: 10,
              child: IgnorePointer(
                child: CircleAvatar(
                  radius: 14,
                  backgroundColor: Color(0x99000000),
                  child: Icon(Icons.zoom_out_map, size: 16, color: Colors.white),
                ),
              ),
            ),
            if (_page > 0)
              Positioned(
                left: 6,
                top: 0,
                bottom: 0,
                child: Center(child: _GalleryArrow(icon: Icons.chevron_left, label: 'Previous photo', onTap: () => _goTo(_page - 1))),
              ),
            if (_page < galleryCount - 1)
              Positioned(
                right: 6,
                top: 0,
                bottom: 0,
                child: Center(child: _GalleryArrow(icon: Icons.chevron_right, label: 'Next photo', onTap: () => _goTo(_page + 1))),
              ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 10,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < galleryCount; i++)
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      height: 6,
                      width: i == _page ? 18 : 6,
                      decoration: BoxDecoration(
                        color: i == _page ? Colors.white : Colors.white.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(product.productName,
            style: textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 2),
        Text('Product code ${product.code}',
            style: textTheme.bodySmall?.copyWith(color: AppColors.muted)),
        if (average != null) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              const Icon(Icons.star_rounded, color: AppColors.gold, size: 22),
              const SizedBox(width: 4),
              Text(average.toStringAsFixed(1),
                  style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
              const SizedBox(width: 6),
              Text('(${reviews.length})',
                  style: textTheme.bodySmall?.copyWith(color: AppColors.muted)),
            ],
          ),
        ],
        const SizedBox(height: 14),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _InfoTile(icon: categoryIcon(product.category), label: product.category),
            _InfoTile(
              icon: available ? Icons.check_circle_outline : Icons.remove_circle_outline,
              label: available ? 'In stock' : 'Out of stock',
              color: available ? AppColors.success : AppColors.danger,
            ),
            if (product.unit != 'piece')
              _InfoTile(icon: Icons.straighten, label: 'Per ${product.unit}'),
          ],
        ),
        const SizedBox(height: 16),
        PriceText(product: product, large: true, showUnit: true),
        if (product.hasDiscount)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              'You save ${formatMoney(product.discountAmountMinor)} per ${product.unit}',
              style: textTheme.bodySmall?.copyWith(
                  color: AppColors.success, fontWeight: FontWeight.w700),
            ),
          ),
        const Divider(height: 32),
        Text('Description',
            style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 6),
        Text(
          product.description,
          maxLines: (_descExpanded || !longDescription) ? null : 3,
          overflow: (_descExpanded || !longDescription)
              ? TextOverflow.visible
              : TextOverflow.ellipsis,
          style: textTheme.bodyLarge?.copyWith(height: 1.5, color: AppColors.muted),
        ),
        if (longDescription)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              onPressed: () => setState(() => _descExpanded = !_descExpanded),
              child: Text(_descExpanded ? 'Show less' : 'Read more'),
            ),
          ),
        if (product.colors.isNotEmpty) ...[
          sectionTitle('Colour${_colorName == null ? '' : ': $_colorName'}'),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final c in product.colors)
                _ColorChoice(
                  color: c,
                  selected: c.name == _colorName,
                  onTap: () => setState(() {
                    _colorName = c.name;
                    _variantError = null;
                  }),
                ),
            ],
          ),
        ],
        if (product.sizes.isNotEmpty) ...[
          sectionTitle('Size'),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final s in product.sizes)
                _SizeChoice(
                  label: s,
                  selected: s == _size,
                  onTap: () => setState(() {
                    _size = s;
                    _variantError = null;
                  }),
                ),
            ],
          ),
        ],
        if (_variantError != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_variantError!,
                style: textTheme.bodySmall?.copyWith(color: AppColors.danger)),
          ),
        if (available) ...[
          sectionTitle(qtyLabel),
          Align(
            alignment: Alignment.centerLeft,
            child: _QuantityStepper(
              quantity: _quantity,
              onChanged: (q) => setState(() => _quantity = q),
            ),
          ),
        ],
        if (product.requiresMeasurements) ...[
          const SizedBox(height: 16),
          const DemoNotice(
            message:
                'This service is made to measure. You will choose saved measurements, enter new ones for this order, or measure someone else at checkout.',
          ),
        ],
        if (product.specs.isNotEmpty) ...[
          sectionTitle(product.isFabric ? 'Fabric information' : 'Details'),
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Column(
                children: [
                  for (final e in product.specs.entries)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 100,
                            child: Text(e.key,
                                style: textTheme.bodyMedium
                                    ?.copyWith(color: AppColors.muted)),
                          ),
                          Expanded(child: Text(e.value)),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
        sectionTitle('Customer feedback'),
        if (reviews.isEmpty)
          Text('No feedback yet.',
              style: textTheme.bodyMedium?.copyWith(color: AppColors.muted))
        else
          for (final r in reviews.take(5))
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          StarRating(rating: r.rating.toDouble(), size: 14),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '${r.userName.split(' ').first}  |  ${formatShortDate(r.createdAt)}',
                              style: textTheme.bodySmall?.copyWith(color: AppColors.muted),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(r.comment),
                    ],
                  ),
                ),
              ),
            ),
      ],
    );

    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        title: const Text('Detail'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: WishlistButton(product: product),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: Padding(
                padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 4, wide ? 28 : 16, 0),
                child: wide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(flex: 5, child: gallery),
                          const SizedBox(width: 36),
                          Expanded(flex: 6, child: details),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          gallery,
                          const SizedBox(height: 18),
                          details,
                        ],
                      ),
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          boxShadow: [
            BoxShadow(color: Color(0x14000000), blurRadius: 16, offset: Offset(0, -4)),
          ],
        ),
        child: SafeArea(
          top: false,
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
                child: Row(
                  children: [
                    if (available)
                      Padding(
                        padding: const EdgeInsets.only(right: 20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Total',
                                style: textTheme.bodySmall?.copyWith(color: AppColors.muted)),
                            Text(
                              formatMoney(lineTotal),
                              style: textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.w800, color: AppColors.burgundy),
                            ),
                          ],
                        ),
                      ),
                    Expanded(
                      child: PrimaryButton(
                        label: available ? 'Add to Cart' : 'Out of Stock',
                        icon: available ? Icons.add_shopping_cart : null,
                        onPressed: available ? () => _addToCart(product) : null,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _InfoTile extends StatelessWidget {
  const _InfoTile({required this.icon, required this.label, this.color = AppColors.burgundy});

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 6),
          Text(label,
              style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 13)),
        ],
      ),
    );
  }
}

class _SizeChoice extends StatelessWidget {
  const _SizeChoice({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: 'Size $label',
      child: Material(
        color: selected ? const Color(0xFFFBEFE7) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: selected ? AppColors.burgundy : AppColors.border,
            width: selected ? 1.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          // Center(widthFactor: 1) keeps each button as wide as its label. A Container with
          // `alignment` would stretch to the full row, stacking the sizes one per line.
          child: Container(
            constraints: const BoxConstraints(minWidth: 56),
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Center(
              widthFactor: 1,
              child: Text(
                label,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: selected ? AppColors.burgundyDark : AppColors.ink,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ColorChoice extends StatelessWidget {
  const _ColorChoice({required this.color, required this.selected, required this.onTap});

  final FabricColor color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: color.name,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          height: 44,
          width: 44,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? AppColors.burgundy : AppColors.border,
              width: selected ? 2.5 : 1,
            ),
          ),
          child: Container(
            decoration: BoxDecoration(color: Color(color.argb), shape: BoxShape.circle),
            child: selected
                ? Icon(
                    Icons.check,
                    size: 18,
                    color: Color(color.argb).computeLuminance() < 0.45
                        ? Colors.white
                        : AppColors.ink,
                  )
                : null,
          ),
        ),
      ),
    );
  }
}

class _QuantityStepper extends StatelessWidget {
  const _QuantityStepper({required this.quantity, required this.onChanged});

  final int quantity;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: AppColors.border),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Decrease',
            visualDensity: VisualDensity.compact,
            onPressed: quantity > 1 ? () => onChanged(quantity - 1) : null,
            icon: const Icon(Icons.remove),
          ),
          SizedBox(
            width: 32,
            child: Text(
              '$quantity',
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
            ),
          ),
          IconButton(
            tooltip: 'Increase',
            visualDensity: VisualDensity.compact,
            onPressed: quantity < CartProvider.maxQuantity
                ? () => onChanged(quantity + 1)
                : null,
            icon: const Icon(Icons.add),
          ),
        ],
      ),
    );
  }
}

class _GalleryArrow extends StatelessWidget {
  const _GalleryArrow({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: const Color(0x66000000),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Icon(icon, color: Colors.white, size: 22),
          ),
        ),
      ),
    );
  }
}

/// Full-screen photo viewer: swipe (or drag / arrows) between photos, pinch or double-tap to zoom.
class _ImageViewer extends StatefulWidget {
  const _ImageViewer({
    required this.product,
    required this.colorName,
    required this.count,
    required this.initialIndex,
  });

  final Product product;
  final String? colorName;
  final int count;
  final int initialIndex;

  @override
  State<_ImageViewer> createState() => _ImageViewerState();
}

class _ImageViewerState extends State<_ImageViewer> {
  late final PageController _controller = PageController(initialPage: widget.initialIndex);
  late int _page = widget.initialIndex;
  bool _zoomed = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _goTo(int page) => _controller.animateToPage(
        page,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text('${_page + 1} / ${widget.count}'),
      ),
      body: Stack(
        children: [
          ScrollConfiguration(
            behavior: ScrollConfiguration.of(context).copyWith(
              dragDevices: {
                PointerDeviceKind.touch,
                PointerDeviceKind.mouse,
                PointerDeviceKind.trackpad,
                PointerDeviceKind.stylus,
              },
            ),
            child: PageView.builder(
              controller: _controller,
              itemCount: widget.count,
              // While a photo is zoomed in, dragging pans the photo instead of changing page.
              physics: _zoomed ? const NeverScrollableScrollPhysics() : null,
              onPageChanged: (i) => setState(() => _page = i),
              itemBuilder: (context, index) => _ZoomablePhoto(
                onZoomChanged: (z) {
                  if (z != _zoomed) setState(() => _zoomed = z);
                },
                child: ProductVisual(
                  product: widget.product,
                  index: index,
                  colorName: widget.colorName,
                  borderRadius: 0,
                  iconSize: 96,
                  fit: BoxFit.contain,
                ),
              ),
            ),
          ),
          if (_page > 0)
            Positioned(
              left: 8,
              top: 0,
              bottom: 0,
              child: Center(child: _GalleryArrow(icon: Icons.chevron_left, label: 'Previous photo', onTap: () => _goTo(_page - 1))),
            ),
          if (_page < widget.count - 1)
            Positioned(
              right: 8,
              top: 0,
              bottom: 0,
              child: Center(child: _GalleryArrow(icon: Icons.chevron_right, label: 'Next photo', onTap: () => _goTo(_page + 1))),
            ),
        ],
      ),
    );
  }
}

class _ZoomablePhoto extends StatefulWidget {
  const _ZoomablePhoto({required this.child, required this.onZoomChanged});

  final Widget child;
  final ValueChanged<bool> onZoomChanged;

  @override
  State<_ZoomablePhoto> createState() => _ZoomablePhotoState();
}

class _ZoomablePhotoState extends State<_ZoomablePhoto> {
  final _transform = TransformationController();
  Offset _tapAt = Offset.zero;

  @override
  void initState() {
    super.initState();
    _transform.addListener(() => widget.onZoomChanged(_transform.value.getMaxScaleOnAxis() > 1.01));
  }

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  void _toggleZoom() {
    if (_transform.value.getMaxScaleOnAxis() > 1.01) {
      _transform.value = Matrix4.identity();
    } else {
      const scale = 2.5;
      final x = -_tapAt.dx * (scale - 1);
      final y = -_tapAt.dy * (scale - 1);
      _transform.value = Matrix4(
        scale, 0, 0, 0, //
        0, scale, 0, 0,
        0, 0, 1, 0,
        x, y, 0, 1,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onDoubleTapDown: (d) => _tapAt = d.localPosition,
      onDoubleTap: _toggleZoom,
      child: InteractiveViewer(
        transformationController: _transform,
        minScale: 1,
        maxScale: 5,
        child: Center(child: widget.child),
      ),
    );
  }
}
