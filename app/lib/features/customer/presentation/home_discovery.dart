part of 'customer_home_screen.dart';

/// Automatic movement is optional and only runs on the visible Home route.
bool _canRotate(BuildContext context) =>
    TickerMode.of(context) &&
    !MediaQuery.disableAnimationsOf(context) &&
    !MediaQuery.accessibleNavigationOf(context) &&
    ModalRoute.isCurrentOf(context) == true &&
    WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

/// The last page repeats the first so that the wrap is a forward slide too.
class _OfferSlider extends StatefulWidget {
  const _OfferSlider({
    super.key,
    required this.count,
    required this.busy,
    required this.itemBuilder,
  });

  final int count;
  final bool busy;
  final IndexedWidgetBuilder itemBuilder;

  @override
  State<_OfferSlider> createState() => _OfferSliderState();
}

class _OfferSliderState extends State<_OfferSlider> with WidgetsBindingObserver {
  final _pages = PageController(viewportFraction: .96, keepPage: false);
  Timer? _timer;
  int _index = 0;
  bool _paused = false;
  bool _touching = false;
  bool _visible = false;
  bool _automatic = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.of(context) && ModalRoute.isCurrentOf(context) == true;
    _automatic = widget.count > 1 &&
        !MediaQuery.disableAnimationsOf(context) &&
        !MediaQuery.accessibleNavigationOf(context);
    _schedule();
  }

  @override
  void didUpdateWidget(_OfferSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.busy != widget.busy) _schedule();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _schedule();
    } else {
      _timer?.cancel();
    }
  }

  void _schedule() {
    _timer?.cancel();
    if (!_visible || !_automatic || _paused || _touching || widget.busy ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    _timer = Timer(const Duration(seconds: 5), () {
      if (!mounted || !_pages.hasClients) return;
      if (_pages.position.isScrollingNotifier.value) return;
      _pages.nextPage(
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeInOutCubic,
      );
    });
  }

  void _touch(bool down) {
    _touching = down;
    _schedule();
  }

  bool _onScrollEnd(ScrollEndNotification notification) {
    if (notification.depth != 0) return false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pages.hasClients || _pages.position.isScrollingNotifier.value) return;
      if (_pages.page?.round() == widget.count) _pages.jumpToPage(0);
      _schedule();
    });
    return false;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    return Stack(fit: StackFit.expand, children: [
      Listener(
        onPointerDown: (_) => _touch(true),
        onPointerUp: (_) => _touch(false),
        onPointerCancel: (_) => _touch(false),
        child: NotificationListener<ScrollEndNotification>(
          onNotification: _onScrollEnd,
          child: PageView.builder(
            controller: _pages,
            itemCount: widget.count + (_automatic ? 1 : 0),
            itemBuilder: (context, page) {
              final card = widget.itemBuilder(context, page % widget.count);
              if (!_automatic) return card;
              return AnimatedBuilder(animation: _pages, child: RepaintBoundary(child: card),
                builder: (_, child) {
                  final offset = _pages.hasClients && _pages.position.hasContentDimensions
                      ? (_pages.page ?? page.toDouble()) - page : 0.0;
                  return Transform.translate(offset: Offset(offset.clamp(-1.0, 1.0) * 7, 0), child: child);
                });
            },
            onPageChanged: (page) => setState(() => _index = page % widget.count),
          ),
        ),
      ),
      if (widget.count > 1)
        Positioned(
          bottom: 10, left: 0, right: 0,
          child: IgnorePointer(
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              for (var i = 0; i < widget.count; i++)
                if ((i - _index).abs() <= 3)
                  AnimatedContainer(
                    key: ValueKey(i),
                    duration: LocationLook.motion(context, 220),
                    margin: const EdgeInsets.symmetric(horizontal: 2),
                    height: 4, width: i == _index ? 14 : 4,
                    decoration: BoxDecoration(
                      color: i == _index ? Colors.white : const Color(0x8CFFFFFF),
                      borderRadius: BorderRadius.circular(4),
                      boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 2)],
                    ),
                  ),
            ]),
          ),
        ),
      if (_automatic)
        Positioned(
          right: 9, bottom: 0,
          child: IconButton(
            tooltip: _paused ? t('Resume slides', 'स्लाइड चलाएँ') : t('Pause slides', 'स्लाइड रोकें'),
            onPressed: () {
              setState(() => _paused = !_paused);
              _schedule();
            },
            icon: CircleAvatar(
              backgroundColor: Colors.black45, radius: 12,
              child: Icon(_paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                  color: Colors.white, size: 15),
            ),
          ),
        ),
    ]);
  }
}

class _SearchHint extends StatefulWidget {
  const _SearchHint({required this.examples});
  final List<String> examples;

  @override
  State<_SearchHint> createState() => _SearchHintState();
}

class _SearchHintState extends State<_SearchHint> {
  int _index = 0;
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (mounted && widget.examples.length > 1 && _canRotate(context)) {
        setState(() => _index = (_index + 1) % widget.examples.length);
      }
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final example = widget.examples.isEmpty ? null : widget.examples[_index % widget.examples.length];
    return ExcludeSemantics(child: ClipRect(child: AnimatedSwitcher(
      duration: LocationLook.motion(context, 320),
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: SlideTransition(
          position: Tween<Offset>(begin: const Offset(0, .4), end: Offset.zero)
              .animate(CurvedAnimation(parent: animation, curve: Curves.easeOut)),
          child: child,
        ),
      ),
      layoutBuilder: (current, old) => Stack(alignment: Alignment.centerLeft,
          children: [...old, if (current != null) current]),
      child: Text(
        example == null ? t('Search services', 'सेवाएँ खोजें') :
            t('Search “$example”', '“$example” खोजें'),
        key: ValueKey(example), maxLines: 1, overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 13, color: _Ui.sub),
      ),
    )));
  }
}

IconData _serviceIcon(String title) {
  final text = title.toLowerCase();
  if (text.contains('beauty') || text.contains('salon') || text.contains('spa ')) {
    return Icons.spa_outlined;
  }
  if (text.contains('car wash') || text.contains('car-wash') || text.contains('vehicle')) {
    return Icons.directions_car_outlined;
  }
  if (text.contains('clean') || text.contains('housekeep')) return Icons.cleaning_services_outlined;
  if (text.contains('electric') || text.contains('wiring') || text.contains('light')) {
    return Icons.electrical_services_outlined;
  }
  if (text.contains('plumb') || text.contains('water')) return Icons.plumbing_outlined;
  if (text.contains('paint') || text.contains('decor')) return Icons.format_paint_outlined;
  if (text.contains('garden')) return Icons.yard_outlined;
  if (text.contains('move') || text.contains('shift')) return Icons.local_shipping_outlined;
  return Icons.home_repair_service_outlined;
}

class _HomeImage extends StatelessWidget {
  const _HomeImage({required this.url, required this.title, this.service});
  final Service? service;

  final String? url;
  final String title;

  @override
  Widget build(BuildContext context) {
    final fallback = ColoredBox(
      color: _Ui.soft,
      child: Center(
        child: Icon(_serviceIcon(title), size: 24, color: _Ui.sub),
      ),
    );
    final source = url?.trim();
    if (source == null || source.isEmpty) return fallback;
    return CatalogImageResolver.photo(
      source, fallback: service == null ? null : _localServiceImage(service!),
      width: double.infinity, height: double.infinity,
      fit: BoxFit.cover, excludeFromSemantics: true,
      cacheWidth: 480,
      frameBuilder: (_, child, frame, sync) => sync || frame != null ? child : fallback,
      errorBuilder: (_, __, ___) => fallback,
    );
  }
}

String? _categoryPhoto(Category category) {
  final image = category.image?.trim();
  if (image != null && image.isNotEmpty) return image;
  return CatalogCategoryImageResolver.forCategory(
    slug: category.slug,
    title: category.title,
  );
}

class _CategoryTile extends StatelessWidget {
  const _CategoryTile({required this.category, required this.onTap});

  final Category category;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const corners = BorderRadius.all(Radius.circular(11));
    return Semantics(
      button: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: corners,
          child: Column(children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 58),
              child: AspectRatio(
                aspectRatio: 1.08,
                child: Container(
                  clipBehavior: Clip.antiAlias,
                  decoration: const BoxDecoration(
                    color: _Ui.soft,
                    borderRadius: corners,
                  ),
                  foregroundDecoration: BoxDecoration(
                    border: Border.all(color: const Color(0x10000000)),
                    borderRadius: corners,
                  ),
                  child: _HomeImage(
                    url: _categoryPhoto(category),
                    title: '${category.slug} ${category.title}',
                  ),
                ),
              ),
            ),
            const SizedBox(height: 5),
            Text(
              category.displayTitle,
              maxLines: 3, overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Color(0xFF38453E), fontSize: 10.75, height: 1.25, fontWeight: FontWeight.w500,
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

String? _serviceImage(Service service) {
  if (service.image?.isNotEmpty == true) return service.image;
  if (service.images.isNotEmpty) return service.images.first.image;
  return _localServiceImage(service);
}

String? _localServiceImage(Service service) => CatalogImageResolver.forService(
  title: service.title, categoryName: service.categoryName, audience: service.audience,
);

String _servicePrice(Service service) {
  final t = AirwayText.tr;
  String amount(double value) => value.toStringAsFixed(value % 1 == 0 ? 0 : 2);
  double? lowest;
  for (final variant in service.variants) {
    if (!variant.isActive || variant.price <= 0) continue;
    if (lowest == null || variant.price < lowest) lowest = variant.price;
  }
  if (lowest != null) {
    final price = amount(lowest);
    return t('From ₹$price', '₹$price से');
  }
  if (service.visitFee > 0) {
    final price = amount(service.visitFee);
    return t('Visit ₹$price', 'विज़िट ₹$price');
  }
  return t('View details', 'विवरण देखें');
}

class _RecentService extends StatelessWidget {
  const _RecentService({required this.service, required this.opening, required this.onTap});

  final Service service;
  final bool opening;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const corners = BorderRadius.all(Radius.circular(14));
    return Material(
      color: _Ui.soft,
      borderRadius: corners,
      child: InkWell(
        onTap: opening ? null : onTap,
        borderRadius: corners,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 12, 8),
          child: Row(children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox.square(
                dimension: 46,
                child: _HomeImage(url: _serviceImage(service), title: service.categoryRootName, service: service),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  service.displayTitle,
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: _Ui.ink, fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 3),
                Text(
                  _servicePrice(service), maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: _Ui.green, fontSize: 11.5, fontWeight: FontWeight.w600),
                ),
              ],
            )),
            const SizedBox(width: 6),
            if (opening)
              const SizedBox.square(
                dimension: 16, child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              const Icon(Icons.chevron_right_rounded, size: 18, color: _Ui.green),
          ]),
        ),
      ),
    );
  }
}

class _PopularService extends StatelessWidget {
  const _PopularService({
    required this.service, required this.saved, required this.saving,
    required this.onSave, required this.onOpen,
  });

  final Service service;
  final bool saved, saving;
  final VoidCallback onSave, onOpen;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    return SizedBox(
      width: (MediaQuery.sizeOf(context).width * .415).clamp(140.0, 166.0).toDouble(),
      child: Material(
        color: Colors.white, clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          side: const BorderSide(color: _Ui.line), borderRadius: BorderRadius.circular(15),
        ),
        child: InkWell(
          onTap: onOpen,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              height: 98,
              child: Stack(fit: StackFit.expand, children: [
                _HomeImage(url: _serviceImage(service), title: service.categoryRootName, service: service),
                Positioned(
                  right: 0, top: 0,
                  child: IconButton(
                    tooltip: saved ? t('Remove favourite', 'पसंदीदा से हटाएँ') :
                        t('Save service', 'सेवा सेव करें'),
                    onPressed: saving ? null : onSave,
                    icon: CircleAvatar(
                      radius: 15, backgroundColor: Colors.white,
                      child: saving
                          ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : Icon(saved ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                              size: 17, color: saved ? _Ui.green : _Ui.ink),
                    ),
                  ),
                ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.all(10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                ConstrainedBox(
                  constraints: BoxConstraints(minHeight: MediaQuery.textScalerOf(context).scale(13) * 2.52),
                  child: Text(service.displayTitle, maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: _Ui.ink, fontSize: 13, fontWeight: FontWeight.w600, height: 1.26)),
                ),
                const SizedBox(height: 6),
                Row(children: [
                  Expanded(child: Text(_servicePrice(service),
                      style: const TextStyle(color: _Ui.green, fontSize: 12, fontWeight: FontWeight.w700))),
                  const SizedBox(width: 5),
                  const CircleAvatar(
                    backgroundColor: _Ui.pale, radius: 12,
                    child: Icon(Icons.arrow_forward_rounded, color: _Ui.green, size: 15),
                  ),
                ]),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
