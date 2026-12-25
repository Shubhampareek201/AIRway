part of 'customer_home_screen.dart';

/// Automatic movement is optional and only runs on the visible Home route.
bool _canRotate(BuildContext context) =>
    TickerMode.of(context) &&
    !MediaQuery.disableAnimationsOf(context) &&
    !MediaQuery.accessibleNavigationOf(context) &&
    ModalRoute.isCurrentOf(context) == true &&
    WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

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
        style: const TextStyle(fontSize: 14, color: LocationLook.muted),
      ),
    )));
  }
}

class _Spotlight {
  const _Spotlight({
    required this.title, required this.label, required this.image,
    required this.action, required this.onTap, required this.busy,
  });

  final String title, label, action;
  final String? image;
  final VoidCallback onTap;
  final bool busy;
}

class _Spotlights extends StatefulWidget {
  const _Spotlights({super.key, required this.slides});
  final List<_Spotlight> slides;

  @override
  State<_Spotlights> createState() => _SpotlightsState();
}

class _SpotlightsState extends State<_Spotlights> {
  final _pages = PageController();
  Timer? _timer;
  int _index = 0;
  bool _paused = false;
  bool _touching = false;

  @override
  void initState() {
    super.initState();
    if (widget.slides.length > 1) {
      _timer = Timer.periodic(const Duration(seconds: 6), (_) {
        if (!mounted || _paused || _touching || !_pages.hasClients ||
            _pages.position.isScrollingNotifier.value || !_canRotate(context) ||
            widget.slides.any((s) => s.busy)) return;
        _pages.animateToPage(
          (_index + 1) % widget.slides.length,
          duration: const Duration(milliseconds: 460), curve: Curves.easeInOutCubic,
        );
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final many = widget.slides.length > 1;
    final size = MediaQuery.textScalerOf(context);
    final height = 86.0 + 2.35 * size.scale(24) + 1.45 * size.scale(13) + 1.3 * size.scale(10);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Column(children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: SizedBox(
            height: height,
            child: Stack(fit: StackFit.expand, children: [
              Listener(
                onPointerDown: (_) => _touching = true,
                onPointerCancel: (_) => _touching = false,
                onPointerUp: (_) => _touching = false,
                child: PageView.builder(
                  controller: _pages,
                  itemCount: widget.slides.length,
                  onPageChanged: (page) => setState(() => _index = page),
                  itemBuilder: (_, index) => _FeaturePhoto(slide: widget.slides[index]),
                ),
              ),
              if (many && !MediaQuery.disableAnimationsOf(context) &&
                  !MediaQuery.accessibleNavigationOf(context))
                Positioned(
                  right: 6, bottom: 5,
                  child: IconButton(
                    tooltip: _paused ? t('Play slides', 'स्लाइड चलाएँ') : t('Pause slides', 'स्लाइड रोकें'),
                    onPressed: () => setState(() => _paused = !_paused),
                    icon: CircleAvatar(
                      radius: 14, backgroundColor: const Color(0x800C231B),
                      child: Icon(_paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                          size: 18, color: Colors.white),
                    ),
                  ),
                ),
            ]),
          ),
        ),
        if (many)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              for (int i = 0; i < widget.slides.length; i++)
                if ((i - _index).abs() <= 3)
                  AnimatedContainer(
                    key: ValueKey(i), duration: LocationLook.motion(context, 250),
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    width: i == _index ? 20 : 6, height: 6,
                    decoration: BoxDecoration(
                      color: i == _index ? LocationLook.forest : const Color(0xFFCEDAD2),
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
            ]),
          ),
      ]),
    );
  }
}

class _FeaturePhoto extends StatelessWidget {
  const _FeaturePhoto({required this.slide});
  final _Spotlight slide;

  @override
  Widget build(BuildContext context) {
    final image = slide.image;
    return Semantics(
      button: true,
      child: Stack(fit: StackFit.expand, children: [
        const ColoredBox(color: LocationLook.forest),
        Positioned.fill(
          child: Align(alignment: Alignment.centerRight, child: FractionallySizedBox(
            widthFactor: .72, heightFactor: 1,
            child: _HomeImage(url: image, title: slide.title, hero: true),
          )),
        ),
        const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(
          colors: [LocationLook.forest, Color(0xF2163E32), Color(0xAC163E32), Color(0x00163E32)],
          stops: [0, .31, .57, .95],
        ))),
        FractionallySizedBox(
          widthFactor: .70, alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 0, 14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.auto_awesome_rounded, size: 14, color: LocationLook.honey),
                const SizedBox(width: 6),
                Expanded(child: Text(slide.label, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: LocationLook.honey, fontSize: 10,
                        fontWeight: FontWeight.w800, letterSpacing: 1.2, height: 1.2))),
              ]),
              Expanded(child: Align(
                alignment: Alignment.centerLeft,
                child: Text(slide.title, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800,
                      fontSize: 24, height: 1.12, letterSpacing: -.55)),
              )),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: LocationLook.honey, borderRadius: BorderRadius.circular(22),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 9),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Flexible(child: Text(slide.action, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: LocationLook.forest, height: 1.25,
                            fontSize: 13, fontWeight: FontWeight.w800))),
                    const SizedBox(width: 8),
                    if (slide.busy)
                      const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    else
                      const Icon(Icons.arrow_forward_rounded, size: 16, color: LocationLook.forest),
                  ]),
                ),
              ),
            ]),
          ),
        ),
        Material(color: Colors.transparent,
            child: InkWell(onTap: slide.busy ? null : slide.onTap)),
      ]),
    );
  }
}

typedef _Artwork = ({IconData icon, Color paper, Color ink});

_Artwork _artwork(String title) {
  final text = title.toLowerCase();
  if (text.contains('beauty') || text.contains('salon') || text.contains('spa ')) {
    return (icon: Icons.spa_rounded, paper: const Color(0xFFFFEAE4), ink: const Color(0xFF984C45));
  }
  if (text.contains('car wash') || text.contains('car-wash') || text.contains('vehicle')) {
    return (icon: Icons.directions_car_rounded, paper: const Color(0xFFE2EFFA), ink: const Color(0xFF335E84));
  }
  if (text.contains('clean') || text.contains('housekeep')) {
    return (icon: Icons.cleaning_services_rounded, paper: const Color(0xFFE2F1E7), ink: _Ui.green);
  }
  if (text.contains('electric') || text.contains('wiring') || text.contains('light')) {
    return (icon: Icons.electrical_services_rounded, paper: const Color(0xFFFFF0D0), ink: const Color(0xFF845219));
  }
  if (text.contains('plumb') || text.contains('water')) {
    return (icon: Icons.plumbing_rounded, paper: const Color(0xFFDEF2F1), ink: const Color(0xFF236A70));
  }
  if (text.contains('paint') || text.contains('decor')) {
    return (icon: Icons.format_paint_rounded, paper: const Color(0xFFEFE6FA), ink: const Color(0xFF645087));
  }
  if (text.contains('garden')) {
    return (icon: Icons.yard_rounded, paper: const Color(0xFFE6F1D5), ink: _Ui.green);
  }
  if (text.contains('move') || text.contains('shift')) {
    return (icon: Icons.local_shipping_rounded, paper: AirwayColors.cream, ink: AirwayColors.clay);
  }
  return (icon: Icons.home_repair_service_rounded, paper: _Ui.pale, ink: LocationLook.forest);
}

class _HomeImage extends StatelessWidget {
  const _HomeImage({required this.url, required this.title, this.hero = false});

  final String? url;
  final String title;
  final bool hero;

  @override
  Widget build(BuildContext context) {
    final art = _artwork(title);
    final fallback = ColoredBox(
      color: hero ? _Ui.green : art.paper,
      child: LayoutBuilder(builder: (_, bounds) {
        final side = math.min(bounds.maxWidth, bounds.maxHeight);
        final color = hero ? LocationLook.honey : art.ink;
        return Align(
          alignment: hero ? const Alignment(.82, -.12) : Alignment.center,
          child: SizedBox.square(
            dimension: side * .82,
            child: Stack(alignment: Alignment.center, children: [
              Transform.rotate(
                angle: -.35,
                child: Container(
                  width: side * .72, height: side * .60,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: hero ? .08 : .52),
                    borderRadius: BorderRadius.circular(side * .26),
                  ),
                ),
              ),
              Icon(art.icon, size: side * .48, color: color),
              Positioned(
                top: side * .02, right: side * .02,
                child: Icon(Icons.auto_awesome_rounded, size: side * .19, color: color),
              ),
              Positioned(
                left: side * .02, bottom: side * .10,
                child: Icon(Icons.circle, size: side * .065, color: color),
              ),
            ]),
          ),
        );
      }),
    );
    final source = url?.trim();
    if (source == null || source.isEmpty) return fallback;
    return Image.network(
      source, width: double.infinity, height: double.infinity,
      fit: BoxFit.cover, excludeFromSemantics: true,
      cacheWidth: hero ? 1080 : 480,
      frameBuilder: (_, child, frame, sync) => sync || frame != null ? child : fallback,
      errorBuilder: (_, __, ___) => fallback,
    );
  }
}

class _CategoryTile extends StatefulWidget {
  const _CategoryTile({required this.category, required this.onTap});
  final Category category;
  final VoidCallback onTap;

  @override
  State<_CategoryTile> createState() => _CategoryTileState();
}

class _CategoryTileState extends State<_CategoryTile> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final category = widget.category;
    return Semantics(
      button: true,
      child: AnimatedScale(
        duration: LocationLook.motion(context, 130),
        scale: _pressed ? .945 : 1,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onHighlightChanged: (value) => setState(() => _pressed = value),
            onTap: widget.onTap,
            child: Column(children: [
              AspectRatio(
                aspectRatio: 1.1,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(19),
                  child: _HomeImage(url: category.image, title: '${category.slug} ${category.title}'),
                ),
              ),
              const SizedBox(height: 8),
              Text(category.displayTitle, maxLines: 3, overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(color: _Ui.ink, fontWeight: FontWeight.w700, fontSize: 12, height: 1.25)),
            ]),
          ),
        ),
      ),
    );
  }
}

String? _serviceImage(Service service) {
  if (service.image?.isNotEmpty == true) return service.image;
  if (service.images.isNotEmpty) return service.images.first.image;
  return CatalogImageResolver.forService(
    title: service.title, categoryName: service.categoryName, audience: service.audience,
  );
}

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
      width: MediaQuery.sizeOf(context).width < 360 ? 158 : 182,
      child: Material(
        color: Colors.white, clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          side: const BorderSide(color: _Ui.line), borderRadius: BorderRadius.circular(20),
        ),
        child: InkWell(
          onTap: onOpen,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              height: 118,
              child: Stack(fit: StackFit.expand, children: [
                _HomeImage(url: _serviceImage(service), title: service.categoryRootName),
                Positioned(
                  right: 4, top: 4,
                  child: IconButton(
                    tooltip: saved ? t('Remove favourite', 'पसंदीदा से हटाएँ') :
                        t('Save service', 'सेवा सेव करें'),
                    onPressed: saving ? null : onSave,
                    icon: CircleAvatar(
                      radius: 17, backgroundColor: Colors.white,
                      child: saving
                          ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : Icon(saved ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                              size: 19, color: saved ? const Color(0xFFAB424E) : LocationLook.forest),
                    ),
                  ),
                ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                ConstrainedBox(
                  constraints: BoxConstraints(minHeight: MediaQuery.textScalerOf(context).scale(15) * 2.52),
                  child: Text(service.displayTitle, maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, height: 1.26)),
                ),
                const SizedBox(height: 10),
                Row(children: [
                  Expanded(child: Text(_servicePrice(service),
                      style: const TextStyle(color: _Ui.green, fontSize: 13, fontWeight: FontWeight.w800))),
                  const SizedBox(width: 5),
                  const CircleAvatar(
                    backgroundColor: _Ui.pale, radius: 14,
                    child: Icon(Icons.arrow_forward_rounded, color: LocationLook.forest, size: 17),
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
