import 'package:flutter/material.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';

import 'location_widgets.dart';

/// Controls live inside the map bounds; the address panel never covers the pin.
class LocationMap extends StatelessWidget {
  const LocationMap({
    super.key, required this.map, required this.ready, required this.slow,
    required this.moving, required this.locating, required this.pinOnly,
    required this.onSearch, required this.onSaved, required this.onLocate,
    required this.onZoom, required this.onReload,
  });

  final Widget map;
  final bool ready, slow, moving, locating, pinOnly;
  final VoidCallback onSearch, onSaved, onLocate, onReload;
  final ValueChanged<double> onZoom;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    return LayoutBuilder(builder: (context, size) {
      final tall = size.maxHeight > 360;
      final wide = size.maxWidth >= 370;
      return ColoredBox(
        color: LocationLook.soft,
        child: Stack(fit: StackFit.expand, children: [
          map,
          if (!ready)
            ColoredBox(
              color: LocationLook.soft,
              child: Center(child: slow
                  ? TextButton.icon(
                      icon: const Icon(Icons.refresh_rounded),
                      label: Text(t('Reload map', 'मैप फिर खोलें')),
                      onPressed: onReload,
                    )
                  : CircularProgressIndicator(
                      semanticsLabel: t('Loading map', 'मैप खुल रहा है'), strokeWidth: 3)),
            ),
          if (ready) ...[
            Center(child: IgnorePointer(child: _ServiceMarker(moving: moving))),
            if (size.maxHeight > 318 && size.maxWidth > 250)
              Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: _floating(Column(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(
                      tooltip: t('Zoom in', 'ज़ूम इन'),
                      onPressed: () => onZoom(1),
                      icon: const Icon(Icons.add_rounded),
                    ),
                    const SizedBox(width: 26, child: Divider(height: 1)),
                    IconButton(
                      tooltip: t('Zoom out', 'ज़ूम आउट'),
                      onPressed: () => onZoom(-1),
                      icon: const Icon(Icons.remove_rounded),
                    ),
                  ])),
                ),
              ),
            Positioned(
              bottom: 4, left: 6, right: 52,
              child: IgnorePointer(child: Align(
                alignment: Alignment.centerLeft,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: .9),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                    child: Text('OpenFreeMap · © OpenStreetMap contributors',
                        style: TextStyle(fontSize: 10, color: LocationLook.muted)),
                  ),
                ),
              )),
            ),
          ],
          Positioned(
            top: 12, left: 12, right: 12,
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 580),
                child: _floating(Row(children: [
                  if (Navigator.canPop(context))
                    BackButton(onPressed: () => Navigator.maybePop(context)),
                  Expanded(child: InkWell(
                    onTap: onSearch,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
                      child: Row(children: [
                        if (!Navigator.canPop(context) || wide) ...[
                          const Icon(Icons.search_rounded, size: 23),
                          const SizedBox(width: 10),
                        ],
                        Expanded(child: Text(
                          wide ? t('Search area, landmark or PIN', 'इलाका, जगह या पिन खोजें')
                              : t('Search places', 'जगह खोजें'),
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                        )),
                      ]),
                    ),
                  )),
                  if (!pinOnly) ...[
                    const SizedBox(height: 24, child: VerticalDivider(width: 1)),
                    IconButton(
                      onPressed: onSaved,
                      tooltip: t('Saved addresses', 'सेव किए गए पते'),
                      icon: const Icon(Icons.bookmark_border_rounded),
                    ),
                  ],
                ])),
              ),
            ),
          ),
          Positioned(
            bottom: tall ? 36 : 23, left: 12, right: 12,
            child: Align(
              alignment: tall ? Alignment.bottomCenter : Alignment.bottomLeft,
              child: _floating(
                TextButton.icon(
                  onPressed: locating ? null : onLocate,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    foregroundColor: LocationLook.forest,
                  ),
                  icon: locating
                      ? const SizedBox.square(dimension: 19, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.my_location_rounded, size: 20),
                  label: Text(locating
                      ? t('Locating…', 'लोकेशन ढूँढ रहे हैं…')
                      : tall ? t('Use current location', 'मौजूदा लोकेशन लें') : t('Locate me', 'मेरी लोकेशन'),
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
            ),
          ),
        ]),
      );
    });
  }

  Widget _floating(Widget child) => Material(
    color: Colors.white,
    shadowColor: const Color(0x55163E32),
    elevation: 7,
    borderRadius: BorderRadius.circular(18),
    clipBehavior: Clip.antiAlias,
    child: IconTheme(
      data: const IconThemeData(color: LocationLook.forest, size: 23),
      child: DefaultTextStyle(
        style: const TextStyle(color: LocationLook.forest), child: child,
      ),
    ),
  );
}

class _ServiceMarker extends StatelessWidget {
  const _ServiceMarker({required this.moving});
  final bool moving;

  @override
  Widget build(BuildContext context) {
    final motion = LocationLook.motion(context, 230);
    return Stack(alignment: Alignment.center, children: [
      AnimatedContainer(
        duration: motion,
        width: moving ? 15 : 29, height: moving ? 6 : 11,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(30),
          color: LocationLook.forest.withValues(alpha: moving ? .22 : .34),
        ),
      ),
      const DecoratedBox(
        decoration: BoxDecoration(shape: BoxShape.circle, color: LocationLook.forest),
        child: SizedBox.square(dimension: 6),
      ),
      Transform.translate(
        offset: const Offset(0, -29),
        child: AnimatedSlide(
          offset: moving ? const Offset(0, -.19) : Offset.zero,
          duration: motion, curve: Curves.easeOutCubic,
          child: const CustomPaint(size: Size(48, 58), painter: _PinPainter()),
        ),
      ),
    ]);
  }
}

class _PinPainter extends CustomPainter {
  const _PinPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(24, 58)
      ..cubicTo(18, 49, 1, 37, 1, 23)
      ..cubicTo(1, -7, 47, -7, 47, 23)
      ..cubicTo(47, 37, 30, 49, 24, 58)
      ..close();
    canvas.drawShadow(path, LocationLook.forest, 5, false);
    final brush = Paint()..color = LocationLook.forest;
    canvas.drawPath(path, brush);
    canvas.drawPath(path, Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2);
    canvas.drawCircle(const Offset(24, 23), 13, brush..color = AirwayColors.cream);
    canvas.drawCircle(const Offset(24, 23), 7, brush..color = LocationLook.honey);
    canvas.drawCircle(const Offset(24, 23), 3, brush..color = LocationLook.forest);
  }

  @override
  bool shouldRepaint(_PinPainter oldDelegate) => false;
}
