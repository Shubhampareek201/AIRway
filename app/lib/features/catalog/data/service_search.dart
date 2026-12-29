import 'catalog_models.dart';

String _normalise(String text) =>
    text.toLowerCase().replaceAll(RegExp(r'[\s\-_]+'), ' ').trim();

class ServiceSearchEntry {
  ServiceSearchEntry(this.service, {bool includeDescription = false}) {
    names = [service.title, service.titleHi ?? ''].map(_normalise).toList();
    packages = _normalise([
      for (final variant in service.variants)
        if (variant.isActive) ...[variant.title, variant.titleHi ?? ''],
    ].join(' '));
    text = [ ...names, packages, if (includeDescription) _normalise(service.description ?? ''), _normalise('${service.categoryName} ${service.categoryRootName}')].join(' ');
  }
  final Service service;
  late final List<String> names;
  late final String packages, text;

  int _rank(String term) {
    if (names.contains(term)) return 0;
    if (names.any((name) => name.startsWith(term))) return 1;
    if (names.any((name) => name.contains(term))) return 2;
    return packages.contains(term) ? 3 : 4;
  }
}

List<Service> searchServices(List<ServiceSearchEntry> entries, String query) {
  final term = _normalise(query);
  if (term.isEmpty) return entries.map((entry) => entry.service).toList();
  final words = term.split(' ');
  final ranked = [
    for (final entry in entries)
      if (words.every(entry.text.contains)) (entry._rank(term), entry.service),
  ]..sort((a,b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) :
      a.$2.displayTitle.compareTo(b.$2.displayTitle));
  return [for (final match in ranked) match.$2];
}
