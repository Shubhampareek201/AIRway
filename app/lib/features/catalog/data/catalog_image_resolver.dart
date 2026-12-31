import 'package:flutter/widgets.dart';

/// Resolve only missing or inaccessible artwork. Match whole words so that
/// "carpet", "highlights", "women" and "makeup" do not select unrelated jobs.
abstract final class CatalogImageResolver {
  static String? forService({
    required String title,
    required String categoryName,
    String audience = 'all',
  }) {
    final name = _name(_normalize(title), _normalize(categoryName), audience.toLowerCase());
    return name == null ? null : 'assets/services/$name.webp';
  }

  static String _normalize(String value) =>
      value.toLowerCase().replaceAll(RegExp(r"[^a-z0-9]+"), " ").trim();

  static String? _name(String title, String category, String audience) {
    bool has(String terms) => terms.split('|').any((word) => ' $title '.contains(' $word '));
    bool under(String terms) => terms.split('|').any((word) => ' $category '.contains(' $word '));
    if (title.isEmpty) return null;
    if (has('headlight|headlights')) return 'headlights';
    if (has('engine bay|engine detailing')) return 'engine';
    if (has('interior car|car interior') || (has('interior') && under('car'))) return 'interior';
    if (has('ceramic coating|graphene coating|paint correction|paint protection|scratch reduction|rubbing') ||
        (has('wax|polish|polishing|coating') && (under('car|vehicle|detailing') || has('car|vehicle')))) return 'polish';
    if (has('monthly car|complete car|suv')) return 'suv';
    if (has('car wash|car cleaning|vehicle wash|exterior wash') || under('car wash|car cleaning')) return 'wash';
    if (has('threading|eyebrow|upper lip|lower lip')) return 'threading';
    if (has('wax|waxing') || under('waxing')) return 'wax';
    if (has('pedicure')) return 'pedicure';
    if (has('nail|nails|manicure|gel polish')) return 'nails';
    if (has('facial|bleaching|skin care|face cleanup|bleach')) return 'facial';
    if (has('makeup|make up')) return 'makeup';
    if (has('hairstyle|hairstyling|saree')) return 'styling';
    if (has('beard|shave|shaving')) return 'beard';
    if (has('hair colour|hair color|root touch up|grey hair|hair highlights')) return 'colour';
    if (has('massage|body spa')) return 'spa';
    if (has('hair|haircut|blow dry|keratin|barber') || under('hair services')) {
      if (has('women|female|ladies')) return 'hair-women';
      if (has('men|male|barber')) return 'hair-men';
      return audience == 'men' ? 'hair-men' : 'hair-women';
    }
    if (has('glass|window|windows')) return 'glass';
    if (has('grout|drain')) return 'grout';
    if (has('balcony|terrace')) return 'terrace';
    if (has('floor|marble|tile cleaning|mopping')) return 'floor';
    if (has('carpet|rug')) return 'carpet';
    if (has('sofa|upholstery')) return 'sofa';
    if (has('mattress')) return 'mattress';
    if (has('bedroom|bed cleaning')) return 'bedroom';
    if (has('garden|plant|lawn')) return 'garden';
    if (has('bathroom|toilet')) return 'bathroom';
    if (has('kitchen|chimney|fridge|refrigerator|microwave|oven')) return 'kitchen';
    if (has('move in|move out')) return 'moving';
    if (has('living room|dining room|room cleaning|house cleaning|home cleaning|furniture cleaning')) return 'room';
    if (has('exhaust fan')) return 'exhaust-fan';
    if (has('wall fan')) return 'wall-fan';
    if (has('decorative fan')) return 'decorative-fan';
    if (has('fan')) return 'ceiling-fan';
    if (has('tube light|tube lights')) return 'tube';
    if (has('chandelier|decorative light|decorative lights|decorative electrical')) return 'chandelier';
    if (has('wall light|wall lamp|outdoor light|outdoor lights|sconce')) return 'wall-light';
    if (has('panel light|ceiling light|strip light|strip lights|lighting')) return 'panel';
    if (has('bulb|led|smart light')) return 'bulb';
    if (has('doorbell|door bell')) return 'doorbell';
    if (has('smart switch')) return 'smart-switch';
    if (has('socket|switchboard|switch|plug|power point')) return 'switch';
    if (has('inverter|ups')) return 'inverter';
    if (has('battery')) return 'battery';
    if (has('geyser|water heater')) return 'heater';
    if (has('motor|water pump')) return 'pump';
    if (has('mcb|fuse|elcb|rccb')) return 'breaker';
    if (has('wiring|earthing|loose connection|new room electrical')) return 'wiring';
    if (has('power failure|voltage|electrical|short circuit|charging problem|electrician')) return 'meter';
    return null;
  }

  static ImageProvider provider(String source) => source.startsWith('assets/services/')
      ? AssetImage(source) : NetworkImage(source);

  static Widget photo(String source, {String? fallback, double? width, double? height,
      BoxFit fit = BoxFit.cover, int? cacheWidth, bool excludeFromSemantics = false,
      ImageFrameBuilder? frameBuilder, required ImageErrorWidgetBuilder errorBuilder}) {
    final asset = source.startsWith('assets/services/');
    return Image(
      image: ResizeImage.resizeIfNeeded(asset ? null : cacheWidth, null, provider(source)),
      width: width, height: height, fit: fit, frameBuilder: frameBuilder,
      excludeFromSemantics: excludeFromSemantics,
      errorBuilder: (context, error, trace) {
        if (!asset && fallback != null && fallback.startsWith('assets/services/')) {
          return Image.asset(fallback, width: width, height: height, fit: fit,
              excludeFromSemantics: excludeFromSemantics, errorBuilder: errorBuilder);
        }
        return errorBuilder(context, error, trace);
      },
    );
  }
}
