import 'package:airway/core/widgets/customer_ui.dart';
import 'package:airway/core/network/platform_io.dart';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/features/catalog/data/catalog_models.dart';
import 'package:airway/features/booking/presentation/customer_cart_screen.dart';
import 'package:airway/features/booking/presentation/customer_cart_badge.dart';
import 'package:airway/features/booking/data/booking_api.dart';
import 'package:airway/core/localization/airway_text.dart';

class _PackageSelection {
  final ServiceVariant? variant;
  final String notes;
  final int quantity;
  final List<Map<String, dynamic>> addonSelections;
  final Map<String, dynamic> formAnswers;
  final File? issuePhoto;
  final Map<String, File> formPhotos;

  const _PackageSelection.add(
    this.variant,
    this.notes, {
    this.quantity = 1,
    this.addonSelections = const [],
    this.formAnswers = const {},
    this.issuePhoto,
    this.formPhotos = const {},
  });
}


/// One package picker, validation and photo upload path for search and browse.
mixin ServiceSelection<T extends StatefulWidget> on State<T> {
  Map<String, dynamic> get selectionAnswers;

  List<ServiceVariant> matchingVariants(Service service) => service.variants.where((variant) {
      if (!variant.isActive) return false;
      if (variant.attributes.isEmpty) return true;
      return variant.attributes.entries.every((entry) =>
          selectionAnswers[entry.key]?.toString() == entry.value.toString());
    }).toList();

  Future<_PackageSelection?> _showPackageSheet(
    Service service,
    List<ServiceVariant> variants,
    ServiceVariant? initial,
  ) async {
    var packageNotes = '';
    final picker = ImagePicker();
    File? selectedPhoto;
    final selectedFormPhotos = <String, File>{};
    ServiceVariant? selectedVariant = initial ?? (variants.length == 1 ? variants.first : null);
    var quantity = 1;
    final selectedAddons = <int>{};
    final formAnswers = <String, dynamic>{};
    final fieldKeys = <String, GlobalKey>{};
    final packageSelectionKey = GlobalKey();
    final invalidFields = <String>{};
    final sheetScrollController = ScrollController();
    var validationAttempted = false;
    var variantValidationAttempted = false;

    bool isFieldMissing(CatalogFormField field) {
      if (!field.isRequired) return false;
      if (field.fieldType == 'photo') {
        return !selectedFormPhotos.containsKey(field.key);
      }
      final value = formAnswers[field.key];
      return value == null || value.toString().trim().isEmpty;
    }

    void updateFormAnswer(String fieldKey, dynamic value, StateSetter setSheetState) {
      setSheetState(() {
        if (value == null || value.toString().trim().isEmpty) {
          formAnswers.remove(fieldKey);
        } else {
          formAnswers[fieldKey] = value;
        }
        if (validationAttempted) {
          CatalogFormField? changedField;
          for (final item in service.formFields) {
            if (item.key == fieldKey) {
              changedField = item;
              break;
            }
          }
          if (changedField != null) {
            if (isFieldMissing(changedField)) {
              invalidFields.add(fieldKey);
            } else {
              invalidFields.remove(fieldKey);
            }
          }
        }
        final visibleKeys = service.formFields
            .where((field) => !selectionAnswers.containsKey(field.key))
            .where((field) => field.isVisibleFor({...selectionAnswers, ...formAnswers}))
            .map((field) => field.key)
            .toSet();
        final hiddenKeys = formAnswers.keys
            .where((key) => !visibleKeys.contains(key))
            .toList();
        for (final hiddenKey in hiddenKeys) {
          formAnswers.remove(hiddenKey);
          invalidFields.remove(hiddenKey);
          selectedFormPhotos.remove(hiddenKey);
        }
      });
    }

    try {
      return await showModalBottomSheet<_PackageSelection>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (sheetContext) => StatefulBuilder(
          builder: (context, setSheetState) {
            final t = AirwayText.tr;
            final typing = MediaQuery.viewInsetsOf(context).bottom > 0;
            final visibleFields = service.formFields
                .where((field) => !selectionAnswers.containsKey(field.key))
                .where((field) => field.isVisibleFor({...selectionAnswers, ...formAnswers}))
                .toList();
            final basePrice = selectedVariant?.price ?? 0.0;
            final addonsTotal = service.addons
                .where((addon) => selectedAddons.contains(addon.id))
                .fold<double>(0, (sum, addon) => sum + addon.price);
            final visitFee = service.bookingMode == 'inspection' ? service.visitFee : 0.0;
            final estimatedSubtotal = ((basePrice + addonsTotal) * quantity) + visitFee;
            final subtotal = estimatedSubtotal.toStringAsFixed(estimatedSubtotal % 1 == 0 ? 0 : 2);

            Widget buildFormField(CatalogFormField field) {
              final current = formAnswers[field.key]?.toString() ?? '';
              if (field.fieldType == 'select') {
                final options = field.options.map((option) {
                  if (option is Map) {
                    return {
                      'label': (option['label'] ?? option['value'] ?? '').toString(),
                      'value': (option['value'] ?? option['label'] ?? '').toString(),
                    };
                  }
                  return {'label': option.toString(), 'value': option.toString()};
                }).where((option) => option['value']!.isNotEmpty).toList();
                return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: DropdownButtonFormField<String>(
                    key: fieldKeys.putIfAbsent(field.key, () => GlobalKey()),
                    isExpanded: true,
                    initialValue: options.any((option) => option['value'] == current)
                        ? current
                        : null,
                    decoration: InputDecoration(
                      labelText: field.isRequired ? '${field.displayLabel} *' : field.displayLabel,
                      errorText: invalidFields.contains(field.key)
                          ? 'Please select ${field.displayLabel.toLowerCase()}'
                          : null,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    items: options.map((option) => DropdownMenuItem<String>(
                      value: option['value'],
                      child: Text(option['label']!),
                    )).toList(),
                    onChanged: (value) => updateFormAnswer(field.key, value, setSheetState),
                  ),
                );
              }
              if (field.fieldType == 'photo') {
                final photo = selectedFormPhotos[field.key];
                return Padding(
                  key: fieldKeys.putIfAbsent(field.key, () => GlobalKey()),
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        field.isRequired ? '${field.displayLabel} *' : field.displayLabel,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: invalidFields.contains(field.key) ? Colors.red.shade700 : AirwayColors.text,
                        ),
                      ),
                      const SizedBox(height: 7),
                      if (photo != null) ...[
                        Container(
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: invalidFields.contains(field.key) ? Colors.red.shade600 : Colors.transparent,
                              width: invalidFields.contains(field.key) ? 1.4 : 0,
                            ),
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: Container(
                              height: 150,
                              width: double.infinity,
                              color: AirwayColors.surfaceVariant,
                              alignment: Alignment.center,
                              child: Image(image: pickedImage(photo),
                                height: 150,
                                width: double.infinity,
                                fit: BoxFit.contain,
                              ),
                            ),
                          ),
                        ),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton.icon(
                            onPressed: () {
                              selectedFormPhotos.remove(field.key);
                              updateFormAnswer(field.key, null, setSheetState);
                            },
                            icon: const Icon(Icons.delete_outline),
                            label: Text(AirwayText.tr('Remove photo', 'फ़ोटो हटाएँ')),
                          ),
                        ),
                      ] else
                        Container(
                          padding: const EdgeInsets.all(5),
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: invalidFields.contains(field.key)
                                  ? Colors.red.shade600
                                  : Colors.transparent,
                              width: invalidFields.contains(field.key) ? 1.2 : 0,
                            ),
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: Row(children: [
                          Expanded(child: OutlinedButton.icon(
                            onPressed: () async {
                              final picked = await picker.pickImage(
                                source: ImageSource.camera, imageQuality: 82,
                                maxWidth: 1600, maxHeight: 1600,
                              );
                              if (picked != null && sheetContext.mounted) {
                                selectedFormPhotos[field.key] = pickedFile(picked);
                                updateFormAnswer(field.key, null, setSheetState);
                              }
                            },
                            icon: const Icon(Icons.camera_alt_outlined),
                            label: Text(AirwayText.tr('Camera', 'कैमरा')),
                          )),
                          const SizedBox(width: 8),
                          Expanded(child: OutlinedButton.icon(
                            onPressed: () async {
                              final picked = await picker.pickImage(
                                source: ImageSource.gallery, imageQuality: 82,
                                maxWidth: 1600, maxHeight: 1600,
                              );
                              if (picked != null && sheetContext.mounted) {
                                selectedFormPhotos[field.key] = pickedFile(picked);
                                updateFormAnswer(field.key, null, setSheetState);
                              }
                            },
                            icon: const Icon(Icons.photo_library_outlined),
                            label: Text(AirwayText.tr('Gallery', 'गैलरी')),
                          )),
                          ]),
                        ),
                      if (invalidFields.contains(field.key))
                        const Padding(
                          padding: EdgeInsets.only(top: 5),
                          child: Text(
                            'Please upload this required photo.',
                            style: TextStyle(color: Colors.red, fontSize: 12),
                          ),
                        ),
                    ],
                  ),
                );
              }
              return Padding(
                key: fieldKeys.putIfAbsent(field.key, () => GlobalKey()),
                padding: const EdgeInsets.only(bottom: 12),
                child: TextFormField(
                  key: ValueKey(field.key),
                  initialValue: current,
                  keyboardType: field.fieldType == 'number'
                      ? const TextInputType.numberWithOptions(decimal: true)
                      : TextInputType.text,
                  minLines: field.fieldType == 'textarea' ? 2 : 1,
                  maxLines: field.fieldType == 'textarea' ? 4 : 1,
                  readOnly: field.fieldType == 'date',
                  onTap: field.fieldType == 'date'
                      ? () async {
                          final picked = await showDatePicker(
                            context: sheetContext,
                            initialDate: DateTime.now(),
                            firstDate: DateTime.now(),
                            lastDate: DateTime.now().add(const Duration(days: 3650)),
                          );
                          if (picked != null && sheetContext.mounted) {
                            final value = '${picked.year.toString().padLeft(4, '0')}-'
                                '${picked.month.toString().padLeft(2, '0')}-'
                                '${picked.day.toString().padLeft(2, '0')}';
                            updateFormAnswer(field.key, value, setSheetState);
                          }
                        }
                      : null,
                  onChanged: (value) => updateFormAnswer(field.key, value.trim(), setSheetState),
                  decoration: InputDecoration(
                    labelText: field.isRequired ? '${field.displayLabel} *' : field.displayLabel,
                    hintText: field.fieldType == 'date' ? 'Select date' : null,
                    errorText: invalidFields.contains(field.key)
                        ? 'Please enter ${field.displayLabel.toLowerCase()}'
                        : null,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              );
            }

            return SafeArea(
              child: Container(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.90,
                ),
                padding: EdgeInsets.fromLTRB(
                  18, typing ? 4 : 12, 18, (typing ? 4 : 16) + MediaQuery.viewInsetsOf(context).bottom,
                ),
                decoration: const BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Center(child: Container(
                      width: 40, height: 4,
                      decoration: BoxDecoration(
                        color: AirwayColors.border,
                        borderRadius: BorderRadius.circular(8),
                      ),
                    )),
                    if (!typing) ...[
                    const SizedBox(height: 12),
                    Row(children: [
                      Expanded(child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(service.displayTitle, style: const TextStyle(
                            fontSize: 19, fontWeight: FontWeight.w900,
                            color: AirwayColors.text,
                          )),
                          const SizedBox(height: 4),
                          Text(
                            service.pricingType == 'per_unit'
                                ? t('Choose quantity and extras', 'मात्रा और अतिरिक्त सेवाएँ चुनें')
                                : variants.length > 1 ? t('Choose a package', 'एक पैकेज चुनें')
                                : t('Review service details', 'सेवा का विवरण देखें'),
                            style: const TextStyle(fontSize: 12, color: AirwayColors.textSecondary),
                          ),
                        ],
                      )),
                      IconButton(onPressed: () => Navigator.maybePop(sheetContext),
                          tooltip: AirwayText.tr('Close', 'बंद करें'), icon: const Icon(Icons.close_rounded)),
                    ]),
                    ],
                    const SizedBox(height: 12),
                    Flexible(key: const ValueKey('service-options'), child: SingleChildScrollView(
                      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                      controller: sheetScrollController,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (variants.isEmpty)
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: AirwayColors.primarySoft,
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Text(
                                service.pricingType == 'quote'
                                    ? t('Review the estimate after inspection.', 'जाँच के बाद अनुमान देखें।')
                                    : t('Review the final price in your cart.', 'अंतिम कीमत कार्ट में देखें।'),
                                style: const TextStyle(fontSize: 12, height: 1.4, color: AirwayColors.text),
                              ),
                            ),
                          if (variantValidationAttempted)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Text(
                                t('Select a package to continue.', 'आगे बढ़ने के लिए पैकेज चुनें।'),
                                style: const TextStyle(color: Colors.red, fontSize: 12, fontWeight: FontWeight.w600),
                              ),
                            ),
                          for (final variant in variants) ...[
                            KeyedSubtree(
                              key: variant == variants.first ? packageSelectionKey : null,
                              child: _buildPackageOption(
                                variant,
                                selected: selectedVariant?.id == variant.id,
                                description: variant.description?.trim() ?? '',
                                onTap: () => setSheetState(() {
                                  selectedVariant = variant;
                                  variantValidationAttempted = false;
                                }),
                              ),
                            ),
                            const SizedBox(height: 9),
                          ],
                          if (service.pricingType == 'per_unit') ...[
                            const SizedBox(height: 8),
                            Row(children: [
                              Expanded(child: Text(
                                'Quantity (${service.unitLabel.isEmpty ? 'units' : service.unitLabel})',
                                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: AirwayColors.text),
                              )),
                              IconButton(
                                onPressed: quantity > 1 ? () => setSheetState(() => quantity--) : null,
                                icon: const Icon(Icons.remove_circle_outline),
                              ),
                              Text('$quantity', style: const TextStyle(fontWeight: FontWeight.w900)),
                              IconButton(
                                onPressed: quantity < 10000 ? () => setSheetState(() => quantity++) : null,
                                icon: const Icon(Icons.add_circle_outline),
                              ),
                            ]),
                          ],
                          if (service.addons.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            Text(AirwayText.tr('Optional add-ons', 'वैकल्पिक अतिरिक्त सेवाएँ'), style: TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w800, color: AirwayColors.text,
                            )),
                            const SizedBox(height: 7),
                            for (final addon in service.addons) ...[
                              CheckboxListTile(
                                contentPadding: EdgeInsets.zero,
                                dense: true,
                                controlAffinity: ListTileControlAffinity.leading,
                                value: selectedAddons.contains(addon.id),
                                onChanged: (checked) => setSheetState(() {
                                  if (checked == true) {
                                    selectedAddons.add(addon.id);
                                  } else {
                                    selectedAddons.remove(addon.id);
                                  }
                                }),
                                title: Text(addon.displayTitle, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                                subtitle: addon.description?.isNotEmpty == true
                                    ? Text(addon.description!, style: const TextStyle(fontSize: 11))
                                    : null,
                                secondary: Text('₹${addon.price.toStringAsFixed(addon.price % 1 == 0 ? 0 : 2)}',
                                  style: const TextStyle(fontWeight: FontWeight.w800, color: AirwayColors.primary)),
                              ),
                            ],
                          ],
                          if (visibleFields.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            Text(AirwayText.tr('A few service details', 'सेवा से जुड़ी कुछ जानकारी'), style: TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w800, color: AirwayColors.text,
                            )),
                            const SizedBox(height: 8),
                            for (final field in visibleFields) buildFormField(field),
                          ],
                          const SizedBox(height: 5),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Text(AirwayText.tr('Anything we should know?', 'क्या हमें कुछ और जानना चाहिए?'),
                              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: AirwayColors.text)),
                          ),
                          const SizedBox(height: 7),
                          TextField(
                            key: const ValueKey('service-notes'),
                            onChanged: (value) => packageNotes = value,
                            minLines: 2,
                            maxLines: 4,
                            maxLength: 1000,
                            textCapitalization: TextCapitalization.sentences,
                            decoration: InputDecoration(
                              hintText: AirwayText.tr('Add a request or special instruction (optional)', 'कोई अनुरोध या विशेष निर्देश लिखें (वैकल्पिक)'),
                              hintStyle: const TextStyle(fontSize: 12, color: AirwayColors.textSecondary),
                              filled: true,
                              fillColor: AirwayColors.background,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(13),
                                borderSide: const BorderSide(color: AirwayColors.border),
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(13),
                                borderSide: const BorderSide(color: AirwayColors.border),
                              ),
                              contentPadding: const EdgeInsets.all(13),
                            ),
                          ),
                          if (service.categoryRootSlug.toLowerCase() == 'electrical') ...[
                            const SizedBox(height: 12),
                            Text(AirwayText.tr('Issue photo (optional)', 'समस्या की फ़ोटो (वैकल्पिक)'), style: TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w800, color: AirwayColors.text,
                            )),
                            const SizedBox(height: 7),
                            if (selectedPhoto != null) ...[
                              ClipRRect(
                                borderRadius: BorderRadius.circular(12),
                                child: Image(image: pickedImage(selectedPhoto!), height: 140, width: double.infinity, fit: BoxFit.cover),
                              ),
                              Align(
                                alignment: Alignment.centerRight,
                                child: TextButton.icon(
                                  onPressed: () => setSheetState(() => selectedPhoto = null),
                                  icon: const Icon(Icons.delete_outline),
                                  label: Text(AirwayText.tr('Remove photo', 'फ़ोटो हटाएँ')),
                                ),
                              ),
                            ] else
                              Row(children: [
                                Expanded(child: OutlinedButton.icon(
                                  onPressed: () async {
                                    final picked = await picker.pickImage(
                                      source: ImageSource.camera, imageQuality: 82,
                                      maxWidth: 1600, maxHeight: 1600,
                                    );
                                    if (picked != null) setSheetState(() => selectedPhoto = pickedFile(picked));
                                  },
                                  icon: const Icon(Icons.camera_alt_outlined),
                                  label: Text(AirwayText.tr('Camera', 'कैमरा')),
                                )),
                                const SizedBox(width: 8),
                                Expanded(child: OutlinedButton.icon(
                                  onPressed: () async {
                                    final picked = await picker.pickImage(
                                      source: ImageSource.gallery, imageQuality: 82,
                                      maxWidth: 1600, maxHeight: 1600,
                                    );
                                    if (picked != null) setSheetState(() => selectedPhoto = pickedFile(picked));
                                  },
                                  icon: const Icon(Icons.photo_library_outlined),
                                  label: Text(AirwayText.tr('Gallery', 'गैलरी')),
                                )),
                              ]),
                          ],
                          if (service.bookingMode == 'inspection' && service.visitFee > 0) ...[
                            const SizedBox(height: 10),
                            Text(AirwayText.tr('Inspection / visit charge: ₹${service.visitFee.toStringAsFixed(service.visitFee % 1 == 0 ? 0 : 2)} (charged once)', 'निरीक्षण / विज़िट शुल्क: ₹${service.visitFee.toStringAsFixed(service.visitFee % 1 == 0 ? 0 : 2)} (एक बार लिया जाएगा)'),
                              style: const TextStyle(fontSize: 12, color: AirwayColors.textSecondary)),
                          ],
                        ],
                      ),
                    )),
                    const SizedBox(height: 8),
                    if (!typing && service.pricingType != 'quote')
                      Padding(padding: const EdgeInsets.only(bottom: 10),
                        child: AnimatedSwitcher(
                          duration: CustomerUi.motion(context),
                          child: Text(variants.isNotEmpty && selectedVariant == null
                              ? t('Choose a package to see the subtotal', 'उप-योग देखने के लिए पैकेज चुनें')
                              : estimatedSubtotal > 0
                              ? t('Subtotal ₹$subtotal · Tax at checkout', 'उप-योग ₹$subtotal · टैक्स चेकआउट पर')
                              : t('Review the price in your cart', 'कीमत कार्ट में देखें'),
                            key: ValueKey((selectedVariant?.id, subtotal)), style: CustomerUi.title),
                        )),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: () {
                                final missingFields = visibleFields
                                    .where(isFieldMissing)
                                    .toList();
                                final missingVariant = variants.isNotEmpty && selectedVariant == null;
                                if (missingFields.isNotEmpty || missingVariant) {
                                  setSheetState(() {
                                    validationAttempted = true;
                                    variantValidationAttempted = missingVariant;
                                    invalidFields
                                      ..clear()
                                      ..addAll(missingFields.map((field) => field.key));
                                  });
                                  final firstKey = missingVariant
                                      ? packageSelectionKey
                                      : fieldKeys[missingFields.first.key];
                                  WidgetsBinding.instance.addPostFrameCallback((_) {
                                    final targetContext = firstKey?.currentContext;
                                    if (targetContext != null && sheetScrollController.hasClients) {
                                      Scrollable.ensureVisible(
                                        targetContext,
                                        alignment: 0.18,
                                        duration: CustomerUi.motion(targetContext, 280),
                                        curve: Curves.easeOutCubic,
                                      );
                                    }
                                  });
                                  return;
                                }
                                Navigator.pop(
                                  sheetContext,
                                  _PackageSelection.add(
                                    selectedVariant,
                                    packageNotes.trim(),
                                    quantity: quantity,
                                    addonSelections: selectedAddons.map((id) => {'id': id, 'quantity': 1}).toList(),
                                    formAnswers: Map<String, dynamic>.from(formAnswers),
                                    issuePhoto: selectedPhoto,
                                    formPhotos: Map<String, File>.from(selectedFormPhotos),
                                  ),
                                );
                              },
                        icon: const Icon(Icons.shopping_bag_outlined, size: 18),
                        label: Text(AirwayText.tr('Add to Cart', 'कार्ट में जोड़ें')),
                        style: FilledButton.styleFrom(
                          backgroundColor: AirwayColors.primary,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 15),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      );
    } finally {
      // The modal route has completed before this method resumes.
      // Dispose only the scroll controller; form fields own their internal state.
      sheetScrollController.dispose();
    }
  }

  Widget _buildPackageOption(
    ServiceVariant variant, {
    required bool selected,
    required String description,
    required VoidCallback onTap,
  }) {
    return Material(
      color: selected ? AirwayColors.primarySoft : Colors.white,
      borderRadius: BorderRadius.circular(15),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(15),
        child: AnimatedContainer(
          duration: CustomerUi.motion(context),
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(15),
            border: Border.all(
              color: selected ? AirwayColors.primary : AirwayColors.border,
              width: selected ? 1.7 : 1,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                color: AirwayColors.primary,
                size: 21,
              ),
              const SizedBox(width: 10),
              Expanded(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(variant.displayTitle, style: const TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w900, color: AirwayColors.text,
                  )),
                  const SizedBox(height: 4),
                  Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    Text(variant.price > 0 ? '₹${variant.price.toStringAsFixed(variant.price % 1 == 0 ? 0 : 2)}'
                        : AirwayText.tr('Price on request', 'अनुरोध पर कीमत'),
                        style: CustomerUi.heading.copyWith(color: CustomerUi.accent)),
                    if (variant.mrp > variant.price && variant.price > 0)
                      Text('₹${variant.mrp.toStringAsFixed(variant.mrp % 1 == 0 ? 0 : 2)}',
                          style: CustomerUi.detail.copyWith(decoration: TextDecoration.lineThrough)),
                    if (variant.durationMinutes != null && variant.durationMinutes! > 0)
                      Text(AirwayText.tr('${variant.durationMinutes} min', '${variant.durationMinutes} मिनट'),
                          style: CustomerUi.detail),
                  ]),
                  if (description.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(description, style: CustomerUi.detail),
                  ],
                  if (variant.includedTasks.isNotEmpty) ...[
                    const SizedBox(height: 7),
                    for (final task in variant.includedTasks)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          const Icon(Icons.check_rounded, size: 14, color: AirwayColors.primary),
                          const SizedBox(width: 5),
                          Expanded(child: Text(task, style: CustomerUi.detail)),
                        ]),
                      ),
                  ],

                ],
              )),
            ],
          ),
        ),
      ),
    );
  }

  int? addingService;

  Future<void> startSelection(Service service, {ServiceVariant? initial}) async {
    if (addingService != null || !service.isAvailable) return;
    setState(() => addingService = service.id);
    try {
      await _selectAndAdd(service, initial);
    } finally {
      if (mounted) setState(() => addingService = null);
    }
  }

  Future<void> _selectAndAdd(Service service, ServiceVariant? initial) async {
    // Every category uses one Admin-driven add popup. Electrical adds its
    // optional issue photo and inspection context inside the same experience.
    // Scheduling and address selection remain in shared checkout.

    final availableVariants = matchingVariants(service);
    if (service.variants.isNotEmpty && availableVariants.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('No package is available for this selection.', 'इस चयन के लिए कोई पैकेज उपलब्ध नहीं है।'))),
      );
      return;
    }

    final selection = await _showPackageSheet(service, availableVariants,
        availableVariants.where((v) => v.id == initial?.id).firstOrNull);
    if (!mounted || selection == null) return;
    try {
      final updatedCart = await BookingApi.addCartItem(
        serviceId: service.id,
        variantId: selection.variant?.id,
        quantity: selection.quantity,
        addonSelections: selection.addonSelections,
        formAnswers: selection.formAnswers,
        categoryAnswers: selectionAnswers,
        notes: selection.notes,
      );
      final addedItemId = int.tryParse(updatedCart['added_item_id']?.toString() ?? '');
      if (selection.issuePhoto != null || selection.formPhotos.isNotEmpty) {
        if (addedItemId == null) {
          throw Exception('The service was added but its photos could not be attached.');
        }
        try {
          if (selection.issuePhoto != null) {
            await BookingApi.uploadCartItemIssuePhoto(
              itemId: addedItemId,
              photo: selection.issuePhoto!,
            );
          }
          for (final entry in selection.formPhotos.entries) {
            await BookingApi.uploadCartItemFormPhoto(
              itemId: addedItemId,
              fieldKey: entry.key,
              photo: entry.value,
            );
          }
        } catch (_) {
          try {
            await BookingApi.deleteCartItem(addedItemId);
          } catch (_) {}
          rethrow;
        }
      }
      final latestCart = selection.issuePhoto == null && selection.formPhotos.isEmpty
          ? updatedCart
          : await BookingApi.getCart();
      CustomerCartState.updateFromCart(latestCart);
      if (!mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: Colors.transparent,
          elevation: 0,
          padding: EdgeInsets.zero,
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          duration: const Duration(seconds: 3),
          content: Container(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
            decoration: BoxDecoration(
              color: const Color(0xFF18352A),
              borderRadius: BorderRadius.circular(17),
              border: Border.all(color: AirwayColors.primary.withValues(alpha: 0.45)),
              boxShadow: const [
                BoxShadow(color: Color(0x26000000), blurRadius: 18, offset: Offset(0, 7)),
              ],
            ),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: AirwayColors.primary.withValues(alpha: 0.20),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.check_rounded, color: Colors.white, size: 21),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(AirwayText.tr('Added to cart', 'कार्ट में जोड़ दिया गया'), style: TextStyle(
                        color: Colors.white, fontSize: 13, fontWeight: FontWeight.w800,
                      )),
                      Text(service.displayTitle, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Color(0xFFDCE8DF), fontSize: 11)),
                    ],
                  ),
                ),
                TextButton(
                  onPressed: () {
                    ScaffoldMessenger.of(context).hideCurrentSnackBar();
                    Navigator.push<void>(
                      context,
                      MaterialPageRoute(builder: (_) => const CustomerCartScreen()),
                    );
                  },
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
                    minimumSize: Size.zero,
                  ),
                  child: Text(AirwayText.tr('VIEW CART', 'कार्ट देखें'), style: TextStyle(
                    fontSize: 10, fontWeight: FontWeight.w900, letterSpacing: 0.3,
                  )),
                ),
              ],
            ),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Could not confirm the change. Check your cart before retrying.', 'दोबारा कोशिश से पहले कार्ट जाँचें।'))),
      );
    }
  }
}
