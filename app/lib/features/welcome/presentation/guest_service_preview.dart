import 'package:flutter/material.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/widgets/customer_ui.dart';
import 'package:airway/features/auth/presentation/login_screen.dart';
import 'package:airway/features/catalog/data/catalog_category_image_resolver.dart';
import 'package:airway/features/catalog/data/catalog_image_resolver.dart';

/// An informational preview of AIRway's launch categories. The customer
/// catalogue deliberately requires a saved address for coverage and prices.
/// Never use the worker catalogue or infer availability for a guest.
class GuestServicePreview extends StatelessWidget {
  const GuestServicePreview({super.key});

  void _signIn(BuildContext context) => Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => const LoginScreen()),
  );

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final categories = [
      ('car-wash', t('Car & bike wash', 'कार और बाइक की सफ़ाई'),
          t('Explore vehicle cleaning options.', 'वाहन सफ़ाई के विकल्प देखें।'), Icons.local_car_wash_outlined),
      ('beauty', t('Beauty & grooming', 'ब्यूटी और ग्रूमिंग'),
          t('Explore salon and personal care services.', 'सलून और व्यक्तिगत देखभाल के विकल्प देखें।'), Icons.spa_outlined),
      ('electrical', t('Electrical', 'इलेक्ट्रिकल'),
          t('Explore electrical service and inspection options.', 'इलेक्ट्रिकल सेवा और जाँच के विकल्प देखें।'), Icons.electrical_services_outlined),
      ('home-cleaning', t('Home cleaning', 'घर की सफ़ाई'),
          t('Explore cleaning options for your home.', 'घर की सफ़ाई के विकल्प देखें।'), Icons.cleaning_services_outlined),
    ];
    return Scaffold(
      appBar: CustomerUi.bar(t('Explore AIRway', 'AIRway की सेवाएँ देखें')),
      body: CustomerUi.frame(ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          Text(t('Service categories', 'सेवा की श्रेणियाँ'), style: CustomerUi.page),
          const SizedBox(height: 6),
          Text(t('Browse the launch categories without an account. Sign in and choose an address to see the services, packages, prices and appointments available to you.',
              'बिना खाते के श्रेणियाँ देखें। अपने लिए उपलब्ध सेवाएँ, पैकेज, कीमत और समय देखने के लिए लॉगिन कर पता चुनें।'), style: CustomerUi.detail),
          const SizedBox(height: 16),
          for (final category in categories)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: CustomerPanel(
                padding: EdgeInsets.zero,
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  ClipRRect(
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(17)),
                    child: SizedBox(height: 126, child: _photo(category.$1, category.$2, category.$4)),
                  ),
                  Padding(padding: const EdgeInsets.all(14), child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(category.$2, style: CustomerUi.heading),
                      const SizedBox(height: 4),
                      Text(category.$3, style: CustomerUi.detail),
                      const SizedBox(height: 8),
                      TextButton.icon(
                        onPressed: () => _signIn(context),
                        icon: const Icon(Icons.arrow_forward_rounded),
                        label: Text(t('Sign in to see available services', 'उपलब्ध सेवाएँ देखने के लिए लॉगिन करें')),
                      ),
                    ],
                  )),
                ]),
              ),
            ),
        ],
      )),
      bottomNavigationBar: SafeArea(top: false, child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: FilledButton(
          style: CustomerUi.primary,
          onPressed: () => _signIn(context),
          child: Text(t('Sign in or create an account', 'लॉगिन करें या खाता बनाएँ')),
        ),
      )),
    );
  }

  Widget _photo(String slug, String title, IconData icon) {
    final url = CatalogCategoryImageResolver.forCategory(slug: slug, title: title);
    Widget fallback() => ColoredBox(color: CustomerUi.wash,
        child: Center(child: Icon(icon, color: CustomerUi.accent, size: 42)));
    return url == null ? fallback() : CatalogImageResolver.photo(
      url, fit: BoxFit.cover, cacheWidth: 720,
      errorBuilder: (_, _, _) => fallback(),
    );
  }
}
